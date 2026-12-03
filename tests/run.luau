--!nocheck
-- lune only. runs byeol outside roblox and checks it:
--   lune run tests/run                 the tests
--   lune run tests/run bench           the tests, then a speed run
--   lune run tests/run bench <path>    same, racing another copy
--
-- lune has no `game`, runservice, `task` global or memory categories, so the
-- source gets loaded with fake versions of those. modulescripts and folders are
-- just tables that answer IsA, Name, GetChildren and so on.

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local lune_task = require("@lune/task")

------------------------------------------------------------------ stand-ins
-- Everything else the module reads from its environment: Lune's own.
local BUILTINS = {
	assert = assert,
	error = error,
	math = math,
	next = next,
	pcall = pcall,
	print = print,
	select = select,
	setmetatable = setmetatable,
	string = string,
	table = table,
	tostring = tostring,
	vector = vector,
	xpcall = xpcall,
}
local function signal()
	local s = { handlers = {} }
	function s:Connect(fn)
		local entry = { fn = fn }
		table.insert(self.handlers, entry)
		local connection = {}
		function connection:Disconnect()
			local i = table.find(s.handlers, entry)
			if i then
				table.remove(s.handlers, i)
			end
		end
		return connection
	end
	function s:Fire(...)
		for _, entry in table.clone(self.handlers) do
			entry.fn(...)
		end
	end
	return s
end

local function make_world()
	local world = {
		spawned_errors = {},
		categories = {},
		profile_depth = 0,
		profile_labels = 0,
		render_binds = {},
		clock = 0,
	}
	local rs = {
		Heartbeat = signal(),
		PreSimulation = signal(),
		PostSimulation = signal(),
		PreAnimation = signal(),
		PreRender = signal(),
		RenderStepped = signal(),
		Stepped = signal(),
	}
	function rs:IsClient()
		return true
	end
	function rs:BindToRenderStep(name, priority, fn)
		world.render_binds[name] = { priority = priority, fn = fn }
	end
	function rs:UnbindFromRenderStep(name)
		world.render_binds[name] = nil
	end
	function rs:BindToSimulation(fn, _frequency)
		return rs.PreSimulation:Connect(fn)
	end
	world.run_service = rs

	local fake_task = {
		-- Errors raised in a spawned thread are kept, as Roblox would show them.
		spawn = function(fn, ...)
			local ok, err = pcall(fn, ...)
			if not ok then
				table.insert(world.spawned_errors, tostring(err))
			end
		end,
		wait = lune_task.wait,
	}
	local fake_debug = {
		traceback = debug.traceback,
		setmemorycategory = function(name)
			table.insert(world.categories, name)
		end,
		resetmemorycategory = function()
			table.insert(world.categories, "<reset>")
		end,
		profilebegin = function()
			world.profile_depth += 1
			world.profile_labels += 1
		end,
		profileend = function()
			world.profile_depth -= 1
		end,
	}
	local fake_os = {
		clock = function()
			return world.clock
		end,
	}
	local enum_step = { __enum = true }
	world.step_60 = { __enum_item = true, EnumType = enum_step }
	local function fake_typeof(value)
		if type(value) == "table" then
			if value.__instance then
				return "Instance"
			elseif value.__enum_item then
				return "EnumItem"
			end
		end
		return type(value)
	end
	-- Instances are userdata in Roblox, not tables.
	local function fake_type(value)
		if type(value) == "table" and (value.__instance or value.__enum_item) then
			return "userdata"
		end
		return type(value)
	end
	world.paths = {}
	local function fake_require(value)
		if type(value) == "string" then
			local found = world.paths[value]
			if found == nil then
				error(`no module at {value}`)
			end
			return found
		end
		if value.fails then
			error(value.fails)
		end
		return value.value
	end
	world.env = setmetatable({
		game = {
			GetService = function(_, name)
				assert(name == "RunService", "only RunService")
				return rs
			end,
		},
		task = fake_task,
		debug = fake_debug,
		os = fake_os,
		typeof = fake_typeof,
		type = fake_type,
		require = fake_require,
		Enum = { StepFrequency = enum_step },
	}, { __index = BUILTINS })
	return world
end

local function module_script(name, value, parent)
	local m = { __instance = true, Name = name, value = value, parent = parent }
	function m:IsA(class)
		return class == "ModuleScript" or class == "Instance"
	end
	function m:GetFullName()
		return (if parent then parent:GetFullName() .. "." else "") .. name
	end
	function m:GetChildren()
		return {}
	end
	return m
end

local function folder(name, children)
	local f = { __instance = true, Name = name, children = children }
	function f:IsA(class)
		return class == "Folder" or class == "Instance"
	end
	function f:GetFullName()
		return name
	end
	function f:GetChildren()
		return table.clone(children)
	end
	function f:GetDescendants()
		local out = {}
		local function walk(list)
			for _, child in list do
				table.insert(out, child)
				if child.children then
					walk(child.children)
				end
			end
		end
		walk(children)
		return out
	end
	return f
end

local function load(path, world)
	local source = fs.readFile(path)
	local chunk = luau.load(source, { debugName = path, environment = world.env })
	return chunk()
end

------------------------------------------------------------------ tests
-- `lune run tests/run against <path>` tests another copy (the original).
local SOURCE = if process.args[1] == "against" then process.args[2] else "src/init.luau"
local passed, failed = 0, 0

local function test(name, fn)
	local world = make_world()
	local ok, err = pcall(fn, load(SOURCE, world), world)
	if ok then
		passed += 1
		print(`  ✓ {name}`)
	else
		failed += 1
		print(`  ✗ {name}\n      {err}`)
	end
end

local function equal(a, b, what)
	if a ~= b then
		error(`{what or "value"}: expected {tostring(b)}, got {tostring(a)}`, 2)
	end
end

print("byeol")

test("loadSequence keeps the order given and names modules", function(B)
	local a, b, c = { id = "a" }, { id = "b" }, { id = "c" }
	local loaded, errors = B.loadSequence({ module_script("Zed", a), module_script("Alpha", b), c })
	equal(#loaded, 3)
	equal(loaded[1], a)
	equal(loaded[2], b)
	equal(loaded[3], c)
	equal(errors, nil)
end)

test("a module that fails to load is reported and skipped", function(B, world)
	local ok = { id = "ok" }
	local broken = module_script("Broken", nil)
	broken.fails = "boom"
	local loaded, errors = B.loadSequence({ broken, module_script("Fine", ok) })
	equal(#loaded, 1)
	equal(loaded[1], ok)
	assert(errors and errors.Broken and string.find(errors.Broken, "boom"), "error recorded")
	equal(#world.spawned_errors, 1, "reported once")
	local _, errors2 = B.loadSequence({ module_script("Number", 5) })
	assert(errors2 and string.find(errors2.Number, "table"), "non-table refused")
end)

test("a load's result goes straight into run, in order, with arguments", function(B)
	local calls = {}
	local function m(name)
		return {
			init = function(...)
				table.insert(calls, { name, select("#", ...), (...) })
			end,
		}
	end
	local loaded = B.loadSequence({ m("first"), m("second") })
	local ran = B.run(loaded, ".init", "x", nil)
	equal(#ran, 2)
	equal(calls[1][1], "first")
	equal(calls[2][1], "second")
	equal(calls[1][2], 2, "both arguments, the nil too")
	equal(calls[1][3], "x")
end)

test("':' and no prefix pass the module as self, '.' doesn't", function(B)
	local seen = {}
	local m = {}
	function m.start(self, value)
		table.insert(seen, { self, value })
	end
	B.run({ m }, ":start", 1)
	B.run({ m }, "start", 2)
	B.run({ m }, ".start", 3)
	equal(seen[1][1], m)
	equal(seen[2][1], m)
	equal(seen[3][1], 3, "no self: the argument comes first")
end)

test("one module's error doesn't stop the rest of a run", function(B, world)
	local after = false
	local loaded, errors = B.run({
		{
			init = function()
				error("nope")
			end,
		},
		{
			init = function()
				after = true
			end,
		},
	}, ".init")
	assert(after, "the next module still ran")
	equal(#loaded, 1)
	local key = next(errors)
	assert(string.find(key, "unnamed"), "named")
	equal(#world.spawned_errors, 1)
end)

test("unnamed modules that both fail keep both errors", function(B)
	local _, errors = B.run({
		{
			init = function()
				error("one")
			end,
		},
		{
			init = function()
				error("two")
			end,
		},
	}, ".init")
	local count = 0
	for _ in errors do
		count += 1
	end
	equal(count, 2)
end)

test("runAsync keeps order, runConcurrent calls everyone", function(B)
	local order = {}
	local mods = {}
	for i = 1, 5 do
		mods[i] = {
			start = function()
				table.insert(order, i)
			end,
		}
	end
	B.runAsync(mods, ".start")
	equal(table.concat(order, ","), "1,2,3,4,5")
	order = {}
	B.runConcurrent(mods, ".start")
	equal(#order, 5)
end)

test("method names with nothing after the prefix are refused", function(B)
	for _, name in { ".", ":", "" } do
		local ok = pcall(B.run, { {} }, name)
		assert(not ok, `'{name}' refused`)
	end
end)

test("folders give their child modules sorted by name, once", function(B)
	local b = module_script("B", { id = "b" })
	local a = module_script("A", { id = "a" })
	local f = folder("Services", { b, a })
	local loaded = B.loadSequence({ f, a })
	equal(#loaded, 2)
	equal(loaded[1].id, "a")
	equal(loaded[2].id, "b")
end)

test("loadChildren loads direct child modules only, and filters by name", function(B)
	local inner = module_script("Inner", { id = "inner" })
	local root = folder("Root", {
		module_script("CameraController", { id = "camera" }),
		module_script("InputController", { id = "input" }),
		module_script("Helpers", { id = "helpers" }),
		folder("Nested", { inner }),
	})
	local loaded = B.loadChildren(root)
	equal(#loaded, 3, "the nested folder's module isn't a child")
	local controllers = B.loadChildren(root, B.byName("Controller$"))
	equal(#controllers, 2)
	equal(controllers[1].id, "camera")
	local all = B.loadDescendants(root)
	equal(#all, 4)
end)

test("bindToHeartbeat runs every module each frame, and an error skips only that one", function(B, world)
	local counts = { 0, 0, 0 }
	local stop = B.bindToHeartbeat({
		{
			tick = function(_, dt)
				counts[1] += dt
			end,
		},
		{
			tick = function()
				counts[2] += 1
				error("frame")
			end,
		},
		{
			tick = function()
				counts[3] += 1
			end,
		},
		{ other = function() end },
	}, "tick")
	world.run_service.Heartbeat:Fire(2)
	world.run_service.Heartbeat:Fire(2)
	equal(counts[1], 4)
	equal(counts[2], 2)
	equal(counts[3], 2, "the module after the failing one still ran")
	equal(#world.spawned_errors, 2)
	stop()
	world.run_service.Heartbeat:Fire(2)
	equal(counts[1], 4, "stopped")
end)

test("a module that yields and then errors gets blamed, not the next one", function(B, world)
	local first = true
	local fast_runs = 0
	B.bindToHeartbeat({
		module_script("Slow", {
			tick = function()
				if first then
					first = false
					coroutine.yield()
					error("late")
				end
			end,
		}),
		module_script("Fast", {
			tick = function()
				fast_runs += 1
			end,
		}),
	}, ".tick")
	-- frame 1 stops inside Slow, frame 2 runs while it's waiting
	local frame = coroutine.create(function()
		world.run_service.Heartbeat:Fire(0)
	end)
	coroutine.resume(frame)
	world.run_service.Heartbeat:Fire(0)
	coroutine.resume(frame)
	equal(#world.spawned_errors, 1)
	assert(string.find(world.spawned_errors[1], "Slow.tick errored", 1, true), "blames Slow")
	equal(fast_runs, 2, "Fast still ran in both frames")
end)

test("memory categories are set per module and reset after", function(B, world)
	B.bindToHeartbeat({ { tick = function() end }, { tick = function() end } }, ".tick")
	world.run_service.Heartbeat:Fire(0)
	local last = world.categories[#world.categories]
	equal(last, "<reset>")
	B.setMemoryTracking(false)
	local before = #world.categories
	world.run_service.Heartbeat:Fire(0)
	equal(#world.categories, before, "none while off")
end)

test("profiler labels open and close, even when a module fails", function(B, world)
	B.setProfiling(true)
	B.bindToHeartbeat(
		{ { tick = function() end }, {
			tick = function()
				error("x")
			end,
		}, { tick = function() end } },
		".tick"
	)
	world.run_service.Heartbeat:Fire(0)
	equal(world.profile_labels, 3)
	equal(world.profile_depth, 0, "every label closed")
end)

test("the other runservice binds fire too", function(B, world)
	local hits = {}
	local function counter(name)
		return {
			tick = function()
				hits[name] = (hits[name] or 0) + 1
			end,
		}
	end
	B.bindToPostSimulation({ counter("post") }, ".tick")
	B.bindToPreAnimation({ counter("anim") }, ".tick")
	B.bindToPreRender({ counter("render") }, ".tick")
	world.run_service.PostSimulation:Fire(0)
	world.run_service.PreAnimation:Fire(0)
	world.run_service.PreRender:Fire(0)
	equal(hits.post, 1)
	equal(hits.anim, 1)
	equal(hits.render, 1)
end)

test("errors say which module broke", function(B, world)
	B.run({
		module_script("Combat", {
			init = function()
				error("oops")
			end,
		}),
	}, ".init")
	local message = world.spawned_errors[1]
	assert(message and string.find(message, "Combat.init errored", 1, true), "names the module")
	assert(string.find(message, "oops", 1, true), "keeps the error")
end)

test("bindToRenderStep with a priority binds and unbinds by name", function(B, world)
	local stop = B.bindToRenderStep({ { draw = function() end } }, ".draw", 100)
	local name = next(world.render_binds)
	assert(name and string.find(name, "draw"), "bound")
	equal(world.render_binds[name].priority, 100)
	stop()
	equal(next(world.render_binds), nil)
end)

test("bindToPreSimulation with a frequency uses BindToSimulation", function(B, world)
	local runs = 0
	B.bindToPreSimulation({ {
		step = function()
			runs += 1
		end,
	} }, ".step", world.step_60)
	world.run_service.PreSimulation:Fire(1 / 60)
	equal(runs, 1)
end)

test("bindTo takes a custom signal or a subscribe function, and refuses neither", function(B)
	local custom = signal()
	local hits = 0
	local stop = B.bindTo({ {
		go = function()
			hits += 1
		end,
	} }, ".go", custom)
	custom:Fire()
	equal(hits, 1)
	stop()
	custom:Fire()
	equal(hits, 1)
	local subscribed = nil
	B.bindTo({ {
		go = function()
			hits += 10
		end,
	} }, ".go", function(run)
		subscribed = run
		return function() end
	end)
	subscribed()
	equal(hits, 11)
	local ok, err = pcall(B.bindTo, { { go = function() end } }, ".go", {})
	assert(not ok and string.find(err, "Connect"), "a clear error")
end)

test("bindToInterval fires on schedule without drift, once after a hitch", function(B, world)
	local fired = {}
	-- '.': no self, so the time since the last call comes first.
	B.bindToInterval({ {
		tick = function(dt)
			table.insert(fired, dt)
		end,
	} }, ".tick", 1)
	for _, t in { 0.5, 1.0, 1.7, 2.05, 5.5, 6.0 } do
		world.clock = t
		world.run_service.Heartbeat:Fire()
	end
	-- Due at 1, 2, then 3 (but the next frame is 5.5: once), then 6.
	equal(#fired, 4)
	equal(fired[1], 1)
	equal(fired[3], 5.5 - 2.05)
	assert(not pcall(B.bindToInterval, {}, ".tick", 0), "zero refused")
	assert(not pcall(B.bindToInterval, {}, ".tick", math.huge), "infinity refused")
	assert(not pcall(B.bindToInterval, {}, ".tick", 0 / 0), "nan refused")
end)

test("cleanup handles lists of tasks", function(B, world)
	local stop = B.bindTo({ { go = function() end } }, ".go", function()
		local undone = 0
		world.undone = function()
			return undone
		end
		return {
			function()
				undone += 1
			end,
			{
				Destroy = function()
					undone += 1
				end,
			},
		}
	end)
	stop()
	equal(world.undone(), 2)
end)

test("calling stop twice doesn't break anything", function(B, world)
	local hits = 0
	local stop = B.bindToHeartbeat({ {
		tick = function()
			hits += 1
		end,
	} }, ".tick")
	world.run_service.Heartbeat:Fire(0)
	stop()
	stop()
	world.run_service.Heartbeat:Fire(0)
	equal(hits, 1)
end)

print(`\n{passed} passed, {failed} failed`)
if failed > 0 then
	process.exit(1)
end

------------------------------------------------------------------ bench
if process.args[1] ~= "bench" then
	return
end

local ORIGINAL = process.args[2]
SOURCE = "src/init.luau"
local function bench(path, label, memory)
	local world = make_world()
	-- The real calls are engine calls; here they do nothing, for a fair race.
	world.env.debug.setmemorycategory = function() end
	world.env.debug.resetmemorycategory = function() end
	local B = load(path, world)
	if memory == false then
		B.setMemoryTracking(false)
	end
	local modules = {}
	for i = 1, 20 do
		modules[i] = {
			tick = function(_, dt)
				return dt
			end,
		}
	end
	B.bindToHeartbeat(modules, "tick")
	local fire = world.run_service.Heartbeat
	local frames = 200000
	for _ = 1, 1000 do
		fire:Fire(1 / 60)
	end
	local start = os.clock()
	for _ = 1, frames do
		fire:Fire(1 / 60)
	end
	local per = (os.clock() - start) / frames
	print(string.format("%-28s %6.3f µs a frame for 20 modules (%.0f ns a module)", label, per * 1e6, per / 20 * 1e9))

	-- loadDescendants over a big tree: 2000 instances, 40 modules.
	local children = {}
	for i = 1, 40 do
		local parts = {}
		for j = 1, 49 do
			local part = folder(`part{j}`, {})
			part.IsA = function(_, class)
				return class == "Part" or class == "Instance"
			end
			table.insert(parts, part)
		end
		table.insert(children, folder(`group{i}`, parts))
		table.insert(children, module_script(`Module{i}`, { id = i }))
	end
	local root = folder("Root", children)
	local loads = 200
	local t0 = os.clock()
	for _ = 1, loads do
		B.loadDescendants(root)
	end
	print(string.format("%-28s %6.3f ms per loadDescendants (2,000 instances)", "", (os.clock() - t0) / loads * 1e3))
end
print("\nbench (Lune, stand-in RunService)")
if ORIGINAL then
	bench(ORIGINAL, "other copy")
end
bench(SOURCE, "byeol")
bench(SOURCE, "byeol, memory tracking off", false)
