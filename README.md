# byeol

byeol (별) is korean for star. it's a small module loader / scheduler for roblox

hii, also this is my first ever public repo so be nice :sob:

basically you give it your modules, it loads them in the order you want, then you can call init/start/whatever on all of them or hook stuff up to heartbeat and renderstep. if one module errors it just reports it and keeps going so one broken script doesn't take down your whole game

btw tests not done by me 😔 i didnt feel like doing at all

## example

```luau
local Byeol = require(ReplicatedStorage.Packages.Byeol)

local services: Byeol.ModuleList, errors: Byeol.ErrorMap? = Byeol.loadSequence({
	ServerScriptService.Services.Data,
	ServerScriptService.Services.Combat,
})

Byeol.run(services, ".init")
Byeol.runAsync(services, ".start")

local stop: Byeol.Stop = Byeol.bindToHeartbeat(services, ".tick")

-- or grab everything in a folder that ends in Controller
local onlyControllers: Byeol.Filter = Byeol.byName("Controller$")
local controllers = Byeol.loadChildren(ReplicatedStorage.Controllers, onlyControllers)
```

the types are `Module`, `ModuleList`, `Modules`, `ErrorMap`, `Filter`, `Stop` and `Event`

`".init"` calls `module.init()`. if you want self use `":init"` (or just `"init"`)

## what's in it

loading:
- `loadSequence(list)` loads in the exact order you give. if you put a folder in there you get its modules sorted by name
- `loadChildren(parent)` / `loadDescendants(parent)` load everything, sorted by name. you can pass `Byeol.byName("Service$")` to filter

running:
- `run` goes one by one and waits for each
- `runAsync` same thing but in a new thread
- `runConcurrent` runs them all at once

run gives you back the modules that didn't error, so you can just pass that into the next run

binding (these all give you back a function to stop it):
- `bindToHeartbeat`, `bindToRenderStep`, `bindToPreSimulation`, `bindToPostSimulation`, `bindToPreAnimation`, `bindToPreRender`
- `bindToInterval(modules, method, seconds)` for stuff that runs every x seconds. it passes how long it's been since the last run
- `bindTo(modules, method, signal)` for any other signal

settings:
- `setMemoryTracking(false)` turns off the memory categories in the dev console. makes bindings noticeably faster if you don't need them
- `setProfiling(true)` puts a microprofiler label on each module

## interval example

```luau
function DataService.autosave(elapsed: number)
	print(`saving, it's been {elapsed} seconds`)
end

-- saves everyone's data every 30 seconds
Byeol.bindToInterval({ DataService }, ".autosave", 30)
```

## tests

```bash
rokit install
lune run tests/run
lune run tests/run bench
```

## install

grab `byeol.rbxm` from [releases](../../releases) and drop it in ReplicatedStorage. or copy `src/init.luau` into a modulescript called Byeol, or submodule it and point rojo at `src`

not on wally or pesde yet

made by haeneomi 🌅
