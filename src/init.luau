--!strict
--!optimize 2
-- byeol (별, star) ✨
-- loads your modules in whatever order you want, calls a method on each one,
-- and hooks methods up to runservice events, intervals or any signal.
-- if one module errors the rest keep going :)
--
-- method names: ".name" calls module.name(...), ":name" or "name" calls module:name(...)

-- grabbed lazily so this also loads in lune (the tests need that)
local run_service_cache: RunService? = nil
local function run_service(): RunService
	if run_service_cache == nil then
		run_service_cache = game:GetService("RunService")
	end
	return run_service_cache :: RunService
end

local track_memory = true
local profile_modules = false
local render_count = 0
local unnamed_count = 0
const names: { [any]: string } = setmetatable({}, { __mode = "k" }) :: any

export type Module = { [string]: any }
export type ModuleList = { Module }
-- loose on purpose so a load's result goes straight into run without a cast
export type Modules = { any }
export type ErrorMap = { [string]: string }
export type Filter = (module: ModuleScript) -> boolean
export type Stop = () -> ()
export type Event = RBXScriptSignal | { [string]: any } | ((run: (...any) -> ()) -> any)

-- xpcall handler. hands back just the message and keeps the full stack in
-- `last_stack`, which gets read right after the xpcall (nothing yields in between)
local last_stack = ""
local function catch(err: any): string
	const message = tostring(err)
	last_stack = debug.traceback(message, 2)
	return message
end

-- throws from a fresh thread so it shows up red in output but nothing stops
local function complain(text: string)
	task.spawn(error, "[byeol] " .. text, 0)
end

-- whatever a binding hands back gets stopped through the first one of these it has
const STOPPERS = { "Disconnect", "disconnect", "Destroy", "destroy" }

local function stop_thing(thing: any)
	const kind = typeof(thing)
	if kind == "function" then
		thing()
		return
	elseif kind == "RBXScriptConnection" then
		thing:Disconnect()
		return
	elseif kind == "Instance" then
		thing:Destroy()
		return
	elseif kind ~= "table" then
		return
	end
	for _, key in STOPPERS do
		const method = thing[key]
		if type(method) == "function" then
			-- the new solver loses track of `any` after a type() check, so spell it out
			(method :: (any) -> ())(thing)
			return
		end
	end
	-- no stop method on it, so it's a list of things to stop
	for _, inner in thing do
		stop_thing(inner)
	end
end

-- tables passed in directly don't have a script name, so they get a number
local function name_of(module: any): string
	const known = names[module]
	if known then
		return known
	end
	unnamed_count += 1
	const made_up = `unnamed{unnamed_count}`
	names[module] = made_up
	return made_up
end

-- tables pass through, modulescripts get required. nil if it breaks
local function load_module(value: any, errors: ErrorMap?): Module?
	if type(value) == "table" then
		return value
	end
	if typeof(value) ~= "Instance" or not (value :: Instance):IsA("ModuleScript") then
		return nil
	end

	const name: string = value.Name
	if track_memory then
		debug.setmemorycategory(name)
	end
	local ok, result = pcall(require, value)
	if track_memory then
		debug.resetmemorycategory()
	end
	if ok and type(result) ~= "table" then
		ok, result = false, `must return a table; got {type(result)}`
	end

	if not ok then
		const message = tostring(result)
		if errors then
			errors[name] = message
		end
		complain(`couldn't load {name}\n{message}`)
		return nil
	end
	names[result] = name
	return result
end

-- the modulescripts in `instances`, sorted by name (then full path on ties).
-- reads each name once instead of on every comparison
local function sorted_modules(instances: { Instance }, predicate: Filter?): { ModuleScript }
	const found: { ModuleScript } = {}
	const keys: { [Instance]: string } = {}
	for _, item in instances do
		if item:IsA("ModuleScript") and (predicate == nil or predicate(item :: ModuleScript)) then
			table.insert(found, item :: ModuleScript)
			keys[item] = item.Name
		end
	end
	table.sort(found, function(a: ModuleScript, b: ModuleScript): boolean
		const ka, kb = keys[a], keys[b]
		if ka ~= kb then
			return ka < kb
		end
		return a:GetFullName() < b:GetFullName()
	end)
	return found
end

-- turns folders into their child modules and skips repeats, keeps order
local function resolve(modules: Modules): { any }
	const queue: { any } = {}
	const seen: { [any]: true } = {}
	local function add(thing: any)
		if not seen[thing] then
			seen[thing] = true
			queue[#queue + 1] = thing
		end
	end
	for _, entry in modules do
		if typeof(entry) ~= "Instance" or (entry :: Instance):IsA("ModuleScript") then
			add(entry)
		else
			for _, child in sorted_modules((entry :: Instance):GetChildren()) do
				add(child)
			end
		end
	end
	return queue
end

local function load_all(values: { any }): (ModuleList, ErrorMap?)
	const loaded = table.create(#values) :: ModuleList
	const errors: ErrorMap = {}
	for _, value in values do
		const module = load_module(value, errors)
		if module then
			table.insert(loaded, module)
		end
	end
	return loaded, if next(errors) then errors else nil
end

-- ".tick" -> "tick", no self. ":tick" or "tick" -> "tick", with self
local function parse(method_name: string): (string, boolean)
	const dot, name = string.match(method_name, "^([.:]?)(.*)$")
	if name == nil or name == "" then
		error(`[byeol] "{method_name}" isn't a method name`, 3)
	end
	return name :: string, dot ~= "."
end

type Mode = "sync" | "async" | "concurrent"

local function dispatch(modules: Modules, method_name: string, args: { [number]: any, n: number }, mode: Mode)
	const name, with_self = parse(method_name)
	const queue = resolve(modules)
	const loaded: ModuleList = {}
	const errors: ErrorMap = {}

	local function execute(value: any)
		const module = load_module(value, errors)
		const fn = if module then module[name] else nil
		if type(fn) ~= "function" then
			return
		end
		const identity = name_of(module)
		if track_memory then
			debug.setmemorycategory(identity)
		end
		local ok, message
		if with_self then
			ok, message = xpcall(fn, catch, module, table.unpack(args, 1, args.n))
		else
			ok, message = xpcall(fn, catch, table.unpack(args, 1, args.n))
		end
		if track_memory then
			debug.resetmemorycategory()
		end
		if ok then
			table.insert(loaded, module :: Module)
		else
			errors[identity] = message
			complain(`{identity}.{name} errored\n{last_stack}`)
		end
	end

	if mode == "sync" then
		for _, value in queue do
			execute(value)
		end
	elseif mode == "async" then
		task.spawn(function()
			for _, value in queue do
				execute(value)
			end
		end)
	else
		for _, value in queue do
			task.spawn(execute, value)
		end
	end
	return loaded, if next(errors) then errors else nil
end

-- builds the function a binding runs every frame. the whole frame is one
-- xpcall, and if a module errors it just picks up from the next one.
-- there's a separate loop per setting so the hot path has no extra checks
local function runner(modules: Modules, method_name: string): ((...any) -> ())?
	const name, with_self = parse(method_name)
	const selves: ModuleList = {}
	const fns: { (...any) -> ...any } = {}
	const ids: { string } = {}
	local count = 0
	for _, value in resolve(modules) do
		const module = load_module(value)
		const fn = if module then module[name] else nil
		if type(fn) == "function" then
			count += 1
			selves[count], fns[count], ids[count] = module :: Module, fn, name_of(module)
		end
	end
	if count == 0 then
		return nil
	end

	local cursor = 0

	local function plain_self(start: number, ...: any)
		for i = start, count do
			cursor = i
			fns[i](selves[i], ...)
		end
	end

	local function plain(start: number, ...: any)
		for i = start, count do
			cursor = i
			fns[i](...)
		end
	end

	local function instrumented(start: number, ...: any)
		const memory, profiling = track_memory, profile_modules
		for i = start, count do
			cursor = i
			if memory then
				debug.setmemorycategory(ids[i])
			end
			if profiling then
				debug.profilebegin(ids[i])
			end
			if with_self then
				fns[i](selves[i], ...)
			else
				fns[i](...)
			end
			if profiling then
				debug.profileend()
			end
		end
	end

	-- default setting (memory on, profiling off) gets its own loop too
	local function tracked_self(start: number, ...: any)
		for i = start, count do
			cursor = i
			debug.setmemorycategory(ids[i])
			fns[i](selves[i], ...)
		end
	end

	local function tracked(start: number, ...: any)
		for i = start, count do
			cursor = i
			debug.setmemorycategory(ids[i])
			fns[i](...)
		end
	end

	const fast = if with_self then plain_self else plain
	const fast_tracked = if with_self then tracked_self else tracked

	-- used when an earlier frame is still stuck in a yield. that frame needs
	-- `cursor` left alone, so this one protects each module separately instead
	local function one_by_one(...: any)
		for i = 1, count do
			if track_memory then
				debug.setmemorycategory(ids[i])
			end
			local ok
			if with_self then
				ok = xpcall(fns[i], catch, selves[i], ...)
			else
				ok = xpcall(fns[i], catch, ...)
			end
			if not ok then
				complain(`{ids[i]}.{name} errored\n{last_stack}`)
			end
		end
		if track_memory then
			debug.resetmemorycategory()
		end
	end

	local running = 0

	return function(...: any)
		if running > 0 then
			one_by_one(...)
			return
		end
		running += 1
		const memory, profiling = track_memory, profile_modules
		const body = if profiling then instrumented elseif memory then fast_tracked else fast
		local start = 1
		while true do
			if xpcall(body, catch, start, ...) then
				break
			end
			if profiling then
				debug.profileend() -- the broken module's label is still open
			end
			complain(`{ids[cursor]}.{name} errored\n{last_stack}`)
			start = cursor + 1
			if start > count then
				break
			end
		end
		if memory then
			debug.resetmemorycategory()
		end
		running -= 1
	end
end

local function noop() end

local function bind(modules: Modules, method_name: string, subscribe: ((...any) -> ()) -> any): Stop
	const run = runner(modules, method_name)
	if run == nil then
		return noop
	end
	const bound = subscribe(run)
	return function()
		stop_thing(bound)
	end
end

local function bind_event(modules: Modules, method_name: string, event_name: string): Stop
	const event = (run_service() :: any)[event_name]
	if event == nil then
		error(`[byeol] runservice doesn't have an event called {event_name}`, 3)
	end
	return bind(modules, method_name, function(run)
		return event:Connect(run)
	end)
end

local Byeol = {}

Byeol.version = "0.1.0"

-- per-module memory categories in the dev console. on by default,
-- turning it off makes bindings a good bit faster
function Byeol.setMemoryTracking(enabled: boolean)
	track_memory = enabled
end

-- one microprofiler label per module per call. off by default
function Byeol.setProfiling(enabled: boolean)
	profile_modules = enabled
end

-- matches module names against a lua pattern, like byName("Service$")
function Byeol.byName(pattern: string): Filter
	return function(module: ModuleScript): boolean
		return string.match(module.Name, pattern) ~= nil
	end
end

-- direct child modules only, sorted by name. yields while requiring
function Byeol.loadChildren(parent: Instance, predicate: Filter?): (ModuleList, ErrorMap?)
	return load_all(sorted_modules(parent:GetChildren(), predicate))
end

-- every descendant module, sorted by name. yields while requiring
function Byeol.loadDescendants(parent: Instance, predicate: Filter?): (ModuleList, ErrorMap?)
	return load_all(sorted_modules(parent:GetDescendants(), predicate))
end

-- exactly the order you give it. folders give their child modules sorted by name
function Byeol.loadSequence(modules: Modules): (ModuleList, ErrorMap?)
	return load_all(resolve(modules))
end

-- in order, each one finishes before the next starts. yields.
-- gives back the modules that didn't error so you can pass them to the next stage
function Byeol.run(modules: Modules, methodName: string, ...: any): (ModuleList, ErrorMap?)
	return dispatch(modules, methodName, table.pack(...), "sync")
end

-- in order, but in a new thread so it doesn't yield
function Byeol.runAsync(modules: Modules, methodName: string, ...: any)
	dispatch(modules, methodName, table.pack(...), "async")
end

-- everyone at once, each in their own thread
function Byeol.runConcurrent(modules: Modules, methodName: string, ...: any)
	dispatch(modules, methodName, table.pack(...), "concurrent")
end

-- any signal with Connect/connect, or a function that takes the per-frame
-- function and gives back whatever needs cleaning up
function Byeol.bindTo(modules: Modules, methodName: string, event: Event): Stop
	if type(event) == "function" then
		return bind(modules, methodName, event :: any)
	end
	const signal: any = event
	const hook = signal.Connect or signal.connect
	if type(hook) ~= "function" then
		error("[byeol] bindTo wants something with a Connect (or connect) method, or a function", 2)
	end
	return bind(modules, methodName, function(run)
		return (hook :: (any, any) -> any)(signal, run)
	end)
end

-- every `interval` seconds with no drift (heartbeat by default), passes the
-- time since last call. after a lag spike it runs once, not a bunch of times
function Byeol.bindToInterval(modules: Modules, methodName: string, interval: number, signal: RBXScriptSignal?): Stop
	if not (interval > 0 and interval < math.huge) then
		error(`[byeol] interval has to be a positive number of seconds, got {interval}`, 2)
	end
	const service = run_service()
	if signal == service.Stepped then
		error("[byeol] stepped won't work for intervals, use PreSimulation", 2)
	end
	return bind(modules, methodName, function(run)
		local due = os.clock() + interval
		local previous = due - interval
		return ((signal or service.Heartbeat) :: RBXScriptSignal):Connect(function()
			const now = os.clock()
			if now < due then
				return
			end
			-- skip every deadline we already blew past so a lag spike only fires once,
			-- and stay lined up with the original schedule so it never drifts
			due += interval * ((now - due) // interval + 1)
			const elapsed = now - previous
			previous = now
			run(elapsed)
		end)
	end)
end

function Byeol.bindToHeartbeat(modules: Modules, methodName: string): Stop
	return bind_event(modules, methodName, "Heartbeat")
end

-- renderstepped, or BindToRenderStep if you give a priority. client only
function Byeol.bindToRenderStep(modules: Modules, methodName: string, priority: number?): Stop
	const service = run_service()
	assert(service:IsClient(), "[byeol] bindToRenderStep only works on the client")
	if priority == nil then
		return bind_event(modules, methodName, "RenderStepped")
	end
	render_count += 1
	const bind_name = `byeol/{render_count}/{methodName}`
	return bind(modules, methodName, function(run)
		service:BindToRenderStep(bind_name, priority, run)
		return function()
			service:UnbindFromRenderStep(bind_name)
		end
	end)
end

-- presimulation, or BindToSimulation if you give a frequency
function Byeol.bindToPreSimulation(modules: Modules, methodName: string, frequency: Enum.StepFrequency?): Stop
	if frequency == nil then
		return bind_event(modules, methodName, "PreSimulation")
	end
	return bind(modules, methodName, function(run)
		return run_service():BindToSimulation(run, frequency)
	end)
end

function Byeol.bindToPostSimulation(modules: Modules, methodName: string): Stop
	return bind_event(modules, methodName, "PostSimulation")
end

function Byeol.bindToPreAnimation(modules: Modules, methodName: string): Stop
	return bind_event(modules, methodName, "PreAnimation")
end

-- client only
function Byeol.bindToPreRender(modules: Modules, methodName: string): Stop
	assert(run_service():IsClient(), "[byeol] bindToPreRender only works on the client")
	return bind_event(modules, methodName, "PreRender")
end

return Byeol
