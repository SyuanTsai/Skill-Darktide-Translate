-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Exercise the driver's unmodified hook with real LuaJIT events. Record the
-- event and function at each snapshot check, not merely the final result.
local file = assert(io.open(assert(arg[1]), "rb"))
local driver = file:read("*a")
file:close()
local first = assert(driver:find("    local function executionHook(event)", 1, true))
local suffix = "end; registerInternalFunction(executionHook)"
local last = assert(driver:find(suffix, first, true))
local hook = driver:sub(first, last + #suffix - 1)
local ownerFirst = assert(driver:find("    local function inheritGuestOwner(fn)", 1, true))
local ownerSuffix = "end; registerInternalFunction(inheritGuestOwner)"
local ownerLast = assert(driver:find(ownerSuffix, ownerFirst, true))
local owner = driver:sub(ownerFirst, ownerLast + #ownerSuffix - 1)
local empiricalCount, officialCount = driver:match("local remaining = verifyPureCalls and (%d+) or (%d+)")
local mask, interval = driver:match('debug%.sethook%(executionHook, "([^"]+)", (%d+)%)')
assert(mask == "crl", "the production hook must receive return events with a count")
assert(tonumber(officialCount) * tonumber(interval) == 50000000,
    "the official instruction budget must remain 50 million")
assert(tonumber(empiricalCount) * tonumber(interval) == 500000000,
    "the private empirical instruction budget must remain 500 million")

local setup = [[
local driverInternalFunctions, trustedBuiltins, gameFunctionOwners, mainFunctions = {}, {}, {}, {}
local mainChunkOwner = {}
local chunkSourceOwners = { ["@hook-boundary-test"] = "game" }
local lastGuestModule, lastGuestFunction, activeGameModule = nil, nil, "game"
local traceGameCalls, gameCallDepth, gameCallPreviousPure = false, 0, {}
local anyGameTaint, verifyPureCalls, verifyingPureCall = false, false, false
local gameModuleTaint, gameTaintedExportFunctions, gameModuleLoading, pureRules = {}, {}, {}, {}
local verificationEvidence = {pureCalls=0}
local remaining = 5000
local checks, names = {}, {}
local function registerInternalFunction(fn) driverInternalFunctions[fn] = true; return fn end
local function budget() error("unexpected budget") end
local function fail() error("unexpected violation") end
local function isCallTimePure() return false end
local function assertGameSnapshotsIntact()
    local _, event = debug.getlocal(2, 1)
    local i, current = 1
    while true do
        local name, value = debug.getlocal(2, i)
        if not name then break end
        if name == "current" then current = value; break end
        i = i + 1
    end
    checks[#checks + 1] = {event=event, name=current and names[current.func]}
end
registerInternalFunction(assertGameSnapshotsIntact)
]]
local check = [[
local a = function() local x=1; return x end
local b = function() local x=2; return x end
local outer = function() local x=a(); local y=b(); local z=a(); return x+y+z end
names[a], names[b], names[outer] = "a", "b", "outer"
gameFunctionOwners[a], gameFunctionOwners[b], gameFunctionOwners[outer] = "game", "game", "game"
local function sample(mask)
    checks, gameCallDepth = {}, 0
    jit.off()
    debug.sethook(executionHook, mask, 10000)
    traceGameCalls = true
    local value = outer()
    traceGameCalls = false
    debug.sethook()
    assert(value == 4)
    local returns = {}
    for _, item in ipairs(checks) do
        if item.event == "return" or item.event == "tail return" then
            returns[#returns + 1] = item.name
        end
    end
    return returns, checks, gameCallDepth
end
registerInternalFunction(sample)
local old = sample("cr")
local fixed, checked, depth = sample("crl")
assert(#old < 3, "count + cr unexpectedly delivered every return")
assert(#fixed == 3 and table.concat(fixed, ",") == "a,b,a",
    "count + crl did not check every nested return: " .. table.concat(fixed, ",") ..
    " checks=" .. #checked .. " depth=" .. depth)
print("hook returns: cr=" .. #old .. ", crl=" .. table.concat(fixed, ","))
]]
assert(load(setup .. owner .. "\n" .. hook .. "\n" .. check, "@hook-boundary-test", "t"))()
