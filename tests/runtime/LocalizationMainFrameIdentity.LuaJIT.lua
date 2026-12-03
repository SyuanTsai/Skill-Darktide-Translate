-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Probe the driver's actual walkers with host-created main frames. Guests
-- cannot create chunks, so the unregistered frame is injected only here.
local file = assert(io.open(assert(arg[1]), "rb"))
local driver = file:read("*a")
file:close()
local function extract(first, suffix)
    local start = assert(driver:find(first, 1, true))
    local finish = assert(driver:find(suffix, start, true))
    return driver:sub(start, finish + #suffix - 1)
end
local resolver = extract("    local function inheritGuestOwner(fn)", "end; registerInternalFunction(inheritGuestOwner)")
local reader = extract("    local function currentReadModule()", "end; registerInternalFunction(currentReadModule)")
local hook = extract("    local function executionHook(event)", "end; registerInternalFunction(executionHook)")
local setup = [[
local realDebug = debug
local frames = {}
local debug = {getinfo=function(target, options)
    if type(target) == "number" then return frames[target] end
    return realDebug.getinfo(target, options)
end}
local driverInternalFunctions, trustedBuiltins, gameFunctionOwners, mainFunctions = {}, {}, {}, {}
local mainChunkOwner = {}
local chunkSourceOwners = {["@game:inner"]="inner", ["@game:outer"]="outer", ["@localization:main"]=mainChunkOwner}
local activeGameModule, lastGuestModule, lastGuestFunction = "fallback", nil, nil
local remaining, traceGameCalls = 5000, false
local function registerInternalFunction(fn) driverInternalFunctions[fn] = true; return fn end
local function fail(code, key) error(code .. ":" .. key, 0) end
local function budget() error("unexpected budget") end
local internal = function() end
driverInternalFunctions[internal] = true
local bindings = {require=internal, rawget=function() end}
]]
local checks = [[
local registered = assert(load("return 1", "@game:inner", "t"))
local unknown = assert(load("return 2", "@game:inner", "t"))
local main = assert(load("return 3", "@localization:main", "t"))
local outer = assert(load("return function() end", "@game:outer", "t"))()
assert(realDebug.getinfo(unknown, "S").what == "main")
gameFunctionOwners[registered], gameFunctionOwners[outer], mainFunctions[main] = "inner", "outer", true
local function frame(fn) return {func=fn, what=realDebug.getinfo(fn, "S").what} end

frames = {[2]=frame(unknown), [3]=frame(outer)}
assert(currentReadModule() == "outer" and not gameFunctionOwners[unknown], "reader trusted an unregistered main frame")
frames = {[2]=frame(registered)}
assert(currentReadModule() == "inner", "reader missed registered game main frame")
frames = {[2]=frame(main)}
assert(currentReadModule() == nil, "reader missed registered main-owned frame")

frames = {[2]=frame(registered)}
executionHook("call")
assert(lastGuestModule == "inner" and lastGuestFunction == registered, "hook missed registered chunk call")
frames = {[2]=frame(unknown)}
executionHook("call")
assert(lastGuestFunction == registered and not gameFunctionOwners[unknown], "hook trusted an unregistered chunk call")
for _, event in ipairs({"return", "tail return"}) do
    frames = {[2]=frame(outer), [3]=frame(unknown), [4]=frame(registered)}
    executionHook(event)
    assert(lastGuestModule == "inner" and lastGuestFunction == registered and not gameFunctionOwners[unknown], "hook caller walk trusted unknown main: " .. event)
    frames = {[2]=frame(internal), [3]=frame(unknown), [4]=frame(main)}
    executionHook(event)
    assert(lastGuestModule == nil and lastGuestFunction == main and not gameFunctionOwners[unknown], "hook binding return trusted unknown main: " .. event)
    local otherInternal = function() end
    driverInternalFunctions[otherInternal] = true
    frames = {[2]=frame(otherInternal), [3]=frame(unknown)}
    lastGuestModule, lastGuestFunction = "outer", outer
    executionHook(event)
    assert(lastGuestModule == "outer" and lastGuestFunction == outer and not gameFunctionOwners[unknown], "hook immediate caller trusted unknown main: " .. event)
    frames[3] = frame(registered)
    executionHook(event)
    assert(lastGuestModule == "inner" and lastGuestFunction == registered, "hook immediate caller missed registered main: " .. event)
end
print("main frames: registered accepted, unregistered identity skipped by reader and hook")
]]
assert(load(setup .. resolver .. "\n" .. reader .. "\n" .. hook .. "\n" .. checks, "@main-frame-probe", "t"))()
