# changelog

## 0.1.1

small fix :D the new luau type solver was yelling at byeol, now it isnt

- passes the new luau type solver now, no behaviour changes

## 0.1.0

first release :D

- load modules in order with `loadSequence`, `loadChildren` and `loadDescendants`
- `run`, `runAsync` and `runConcurrent` to call a method on all of them
- bind methods to heartbeat, render step, simulation, intervals or any signal
- memory tracking and microprofiler labels you can turn on and off
