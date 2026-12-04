-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Exercise the driver's actual owner resolver with host-created functions.
-- The unregistered source cannot be created by sandboxed guest code.
local input = assert(io.open(assert(arg[1]), "rb"))
local driver = input:read("*a")
input:close()
local first = assert(driver:find("    local function inheritGuestOwner(", 1, true))
local last = "end; registerInternalFunction(inheritGuestOwner)"
local finish = assert(driver:find(last, first, true))
local resolver = driver:sub(first, finish + #last - 1)
local setup = [[
local driverInternalFunctions, trustedBuiltins, gameFunctionOwners, mainFunctions = {}, {[table.remove]=true}, {}, {}
local mainChunkSource = "@localization:main"
local mainChunkOwner = {}
local chunkSourceOwners = { ["@game:1"] = "a/b", ["@game:10"] = "a/b.lua", [mainChunkSource] = mainChunkOwner }
local activeGameModule = "a/b"
local function registerInternalFunction(fn) driverInternalFunctions[fn] = true; return fn end
local function fail(code, key) error(code .. ":" .. key, 0) end
]]
local checks = [[
local function closure(source)
    return assert(load("return function() return 1 end", source, "t"))()
end
local unknown = closure("@game:unknown")
local ok, err = pcall(inheritGuestOwner, unknown, 1)
assert(not ok and err == "execution_invalid_binding:guest_function_source", "unknown chunk did not fail closed: " .. tostring(err))
local builtinSource = assert(debug.getinfo(table.remove, "S")).source
local impostor = closure(builtinSource)
assert(debug.getinfo(impostor, "S").source == builtinSource and impostor ~= table.remove)
ok, err = pcall(inheritGuestOwner, impostor)
assert(not ok and err == "execution_invalid_binding:guest_function_source", "builtin source impersonation passed: " .. tostring(err))
assert(inheritGuestOwner(table.remove) == nil and not gameFunctionOwners[table.remove] and not mainFunctions[table.remove])
local a, b, main = closure("@game:1"), closure("@game:10"), closure("@localization:main")
assert(inheritGuestOwner(a, 1) == "a/b")
assert(inheritGuestOwner(b, 1) == "a/b.lua")
assert(inheritGuestOwner(main, 1) == nil and mainFunctions[main])
local internal = closure("@game:unknown")
driverInternalFunctions[internal] = true
assert(inheritGuestOwner(internal, 1) == nil and not gameFunctionOwners[internal] and not mainFunctions[internal])
print("chunk owners: unregistered rejected, distinct sources and internal identity passed")
]]
assert(load(setup .. resolver .. "\n" .. checks, "@chunk-owner-test", "t"))()
