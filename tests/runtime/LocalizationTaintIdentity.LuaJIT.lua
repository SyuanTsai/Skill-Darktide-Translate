-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Exercise the driver's actual two walkers in isolation.  The extracted code is
-- not modified; both guest factories use the historical @localization chunk
-- name to prove the walkers identify internal functions by identity alone.
local input = assert(io.open(assert(arg[1]), "rb"))
local driver = input:read("*a")
input:close()
local function extract(name)
    local first = assert(driver:find("    local function " .. name .. "(", 1, true), "missing " .. name)
    local last = "end; registerInternalFunction(" .. name .. ")"
    local finish = assert(driver:find(last, first, true), "missing end of " .. name)
    return driver:sub(first, finish + #last - 1)
end

local setup = [[
local driverInternalFunctions, gameWrapperTargets = {}, {}
local gameTaintedTables, gameTaintedFunctionScalars, protected = {}, {}, {}
local function registerInternalFunction(fn) driverInternalFunctions[fn] = true; return fn end
local function budget() error("unexpected traversal budget") end
]]
local checks = [[
for _, origin in ipairs({"main", "game"}) do
    local source = "local value={origin='" .. origin .. "'}; return function() return value.origin end,value"
    local factory = assert(load(source, "@localization", "t"))
    local guest, data = factory()
    markAbsentDependency(guest, "Pad1", {}, 0)
    assert(gameTaintedTables[data] == "Pad1", origin .. ": mark did not traverse guest")
    gameTaintedTables[data] = nil
    markAbsentDependency(data, "Pad1", {}, 0)
    assert(findAbsentDependency(guest, {}, 0) == "Pad1", origin .. ": find did not traverse guest")

    local wrapper = registerInternalFunction(function() return guest() end)
    gameWrapperTargets[wrapper] = guest
    assert(findAbsentDependency(wrapper, {}, 0) == "Pad1", origin .. ": wrapper target was skipped")
    gameTaintedTables[data] = nil
    markAbsentDependency(wrapper, "Pad1", {}, 0)
    assert(gameTaintedTables[data] == "Pad1", origin .. ": wrapper target was not marked")
end
local helperFactory = assert(load("local data={}; return function() return data end,data", "@localization", "t"))
local helper, internalData = helperFactory()
driverInternalFunctions[helper] = true
markAbsentDependency(helper, "Pad1", {}, 0)
assert(gameTaintedTables[internalData] == nil, "driver helper leaked bookkeeping into taint")
markAbsentDependency(internalData, "Pad1", {}, 0)
assert(findAbsentDependency(helper, {}, 0) == nil, "driver helper bookkeeping was inspected")
print("identity walkers: main/game mark/find, wrappers and registered helpers passed")
]]
local chunk = assert(load(setup .. extract("markAbsentDependency") .. "\n" ..
    extract("findAbsentDependency") .. "\n" .. checks, "@identity-walk-test", "t"))
chunk()
