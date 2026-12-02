-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Trusted driver. The wrapper sends hex-encoded bytes so Windows text-mode
-- pipes cannot change CRLF or treat a source byte as EOF.
local modules = {
    ["scripts/utilities/ui/text"] = { localize_to_upper = "TextUtils.localize_to_upper" },
}
local limit = 4 * 1024 * 1024
local violation
local function fail(code, key)
    if not violation then
        violation = { code = code, key = type(key) == "string" and key:sub(1, 1024) or "" }
    end
    error("execution stopped", 0)
end
local function budget() fail("execution_budget_exceeded") end
local function unhex(line)
    return (line:gsub("..", function(pair) return string.char(tonumber(pair, 16)) end))
end
local function quote(s)
    return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
        return string.format("\\u%04x", string.byte(c))
    end) .. '"'
end
local function sorted(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end
local function object(t)
    local parts = {}
    for _, k in ipairs(sorted(t)) do parts[#parts + 1] = quote(k) .. ":" .. t[k] end
    return "{" .. table.concat(parts, ",") .. "}"
end
local function run()
    local audit = io.read("*l") == "audit"
    local selfModIdentity = assert(io.read("*l"))
    local selfMod = selfModIdentity ~= "-" and unhex(selfModIdentity) or nil
    local source = unhex(assert(io.read("*l")))
    local gameEnabledLine = assert(io.read("*l"))
    if gameEnabledLine ~= "0" and gameEnabledLine ~= "1" then fail("execution_invalid_binding") end
    local gameEnabled = gameEnabledLine == "1"
    local gameSourceCommit = unhex(assert(io.read("*l")))
    local function readCount()
        local value = tonumber(assert(io.read("*l")))
        if not value or value < 0 or value > 1024 or value % 1 ~= 0 then fail("execution_invalid_binding") end
        return value
    end
    local function readList()
        local values = {}
        for _ = 1, readCount() do values[#values + 1] = unhex(assert(io.read("*l"))) end
        return values
    end
    local preloadPaths = readList()
    local globalNames = readList()
    local exportGlobalNames = readList()
    local stringExtensionNames = readList()
    local exportStringExtensionNames = readList()
    local stubGlobalNames = readList()
    local stubMemberWriteNames = readList()
    local absentEngineGlobalNames = readList()
    local strictMissingMemberNames = readList()
    local exportSourcePaths = {}
    for _ = 1, readCount() do
        local name = unhex(assert(io.read("*l")))
        local path = unhex(assert(io.read("*l")))
        if exportSourcePaths[name] then fail("execution_invalid_binding", name) end
        exportSourcePaths[name] = path
    end
    local allowedGamePaths = {}
    for _, path in ipairs(readList()) do
        if allowedGamePaths[path] then fail("execution_invalid_binding", path) end
        allowedGamePaths[path] = true
    end
    local gameFiles = {}
    for _ = 1, readCount() do
        local path = unhex(assert(io.read("*l")))
        local sha256 = assert(io.read("*l"))
        local bytes = unhex(assert(io.read("*l")))
        if not allowedGamePaths[path] or gameFiles[path] or #sha256 ~= 64 or not sha256:match("^%x+$") then
            fail("execution_invalid_binding", path)
        end
        gameFiles[path] = {source=bytes, sha256=sha256}
    end
    if gameEnabled then
        for path in pairs(allowedGamePaths) do if not gameFiles[path] then fail("execution_invalid_binding", path) end end
        for _, path in ipairs(preloadPaths) do if not allowedGamePaths[path] then fail("execution_invalid_binding", path) end end
    elseif next(gameFiles) ~= nil then fail("execution_invalid_binding") end
    local sideloads = {}
    for _ = 1, readCount() do
        local path = unhex(assert(io.read("*l")))
        if sideloads[path] then fail("execution_invalid_binding", path) end
        sideloads[path] = unhex(assert(io.read("*l")))
    end
    local env, calls, globals, units, bindings = {}, {}, {}, {}, {}
    local constructionGlobals, constructionUnits = {}, {}
    local generatedKeyWrites = {}
    local loadedSideloads, seenSideloads = {}, {}
    local loadedGameFiles, seenGameFiles = {}, {}
    local gameModuleCache, gameModuleLoaded, gameModuleLoading = {}, {}, {}
    local gameGlobals, gameWriteOwners, gameGlobalAllow, gameGlobalExportAllow = {}, {}, {}, {}
    local stringExtensionAllow, stringExtensionExportAllow, gameStringExtensions, stubGlobalAllow = {}, {}, {}, {}
    local stubMemberWriteAllow = {}
    local absentEngineGlobalAllow = {}
    local strictMissingMemberAllow = {}
    for _, name in ipairs(globalNames) do gameGlobalAllow[name] = true end
    for _, name in ipairs(exportGlobalNames) do
        if not gameGlobalAllow[name] then fail("execution_invalid_binding", name) end
        gameGlobalExportAllow[name] = true
    end
    for _, name in ipairs(stringExtensionNames) do stringExtensionAllow[name] = true end
    for _, name in ipairs(exportStringExtensionNames) do
        if not stringExtensionAllow[name] then fail("execution_invalid_binding", name) end
        stringExtensionExportAllow[name] = true
    end
    for name, path in pairs(exportSourcePaths) do
        local prefix, member = "global", name:match("^global%.([A-Za-z_][A-Za-z0-9_]*)$")
        if not member then prefix, member = "string", name:match("^string%.([A-Za-z_][A-Za-z0-9_]*)$") end
        if not prefix or (prefix == "global" and not gameGlobalExportAllow[member]) or
            (prefix == "string" and not stringExtensionExportAllow[member]) or not allowedGamePaths[path] then
            fail("execution_invalid_binding", name)
        end
        local isPreload = false
        for _, preload in ipairs(preloadPaths) do if preload == path then isPreload = true end end
        if not isPreload then fail("execution_invalid_binding", name) end
    end
    for name in pairs(gameGlobalExportAllow) do if not exportSourcePaths["global." .. name] then fail("execution_invalid_binding", name) end end
    for name in pairs(stringExtensionExportAllow) do if not exportSourcePaths["string." .. name] then fail("execution_invalid_binding", name) end end
    for _, name in ipairs(stubGlobalNames) do stubGlobalAllow[name] = true end
    local previousAbsentEngineGlobal
    for _, name in ipairs(absentEngineGlobalNames) do
        if not name:match("^[A-Za-z_][A-Za-z0-9_]*$") or absentEngineGlobalAllow[name] or
            gameGlobalAllow[name] or gameGlobalExportAllow[name] or stubGlobalAllow[name] or
            (previousAbsentEngineGlobal and previousAbsentEngineGlobal >= name) then
            fail("execution_invalid_binding", name)
        end
        absentEngineGlobalAllow[name] = true
        previousAbsentEngineGlobal = name
    end
    for _, name in ipairs(stubMemberWriteNames) do
        local stub = name:match("^([A-Za-z_][A-Za-z0-9_]*)%.[A-Za-z_][A-Za-z0-9_]*$")
        if not stub or not stubGlobalAllow[stub] or stubMemberWriteAllow[name] then
            fail("execution_invalid_binding", name)
        end
        stubMemberWriteAllow[name] = true
    end
    for _, name in ipairs(strictMissingMemberNames) do
        local globalName = name:match("^global%.([A-Za-z_][A-Za-z0-9_]*)$")
        if not globalName or not gameGlobalExportAllow[globalName] or strictMissingMemberAllow[name] then
            fail("execution_invalid_binding", name)
        end
        strictMissingMemberAllow[name] = true
    end
    local activeGameModule
    local readOnlyGlobalView
    local mainGlobalAccess = false
    local hiddenStubViews = setmetatable({}, {__mode="k"})
    local function recordGameModuleWrite(ownerKey, target, member, value)
        target[member] = value
        gameWriteOwners[ownerKey] = activeGameModule
    end
    local gameFunctionWrappers = setmetatable({}, {__mode="k"})
    local gameFunctionOwners = setmetatable({}, {__mode="k"})
    local gameProxies = setmetatable({}, {__mode="k"})
    local gameProxyRecords = setmetatable({}, {__mode="k"})
    local gameSnapshotRoots, gameSnapshotRootKeys = {}, setmetatable({}, {__mode="k"})
    local recorded = setmetatable({}, {__mode="k"})
    local initialValues = setmetatable({}, {__mode="k"})
    local generatedWrites = setmetatable({}, {__mode="k"})
    local rewrittenLocaleValues = setmetatable({}, {__mode="k"})
    local collisions = setmetatable({}, {__mode="k"})
    local unobserved = setmetatable({}, {__mode="k"})
    local outputSize = 0
    local function account(n)
        outputSize = outputSize + n
        if outputSize > limit then budget() end
    end
    local protected = setmetatable({}, {__mode="k"})
    local nodes = {}
    local symbolCount = 0
    local function unsupported() fail("execution_unsupported_value") end
    local function pack(...) return {n=select("#", ...), ...} end
    local unpackValues = unpack or table.unpack
    local meta = {__metatable=false}
    for _, op in ipairs({"__tostring","__len","__index","__newindex","__lt","__le","__add",
        "__sub","__mul","__div","__mod","__pow","__unm"}) do meta[op] = unsupported end
    local function node(data)
        if activeGameModule then fail("execution_symbol_in_game_module", activeGameModule) end
        -- Retain every handle through the run and charge its bookkeeping to the budget.
        account(64)
        symbolCount = symbolCount + 1
        local handle = setmetatable({}, meta)
        nodes[handle] = data
        protected[handle] = true
        return handle
    end
    local function literal(value, key)
        if value:find("\239\128\128", 1, true) or value:find("\239\128\129", 1, true) then
            fail("execution_unsupported_value", key)
        end
        return quote(value)
    end
    local function encode(value, key, depth)
        if depth > 24 then budget() end
        local data = nodes[value]
        local json
        if not data then json = literal(value, key)
        elseif data.kind == "call" then
            json = '{"kind":"call","name":' .. quote(data.name) .. ',"args":[' .. literal(data.args[1], key) .. ']}'
        else
            json = '{"kind":"concat","parts":[' .. encode(data.parts[1], key, depth + 1) .. ',' ..
                encode(data.parts[2], key, depth + 1) .. ']}'
        end
        account(#json)
        return json
    end
    meta.__concat = function(a, b)
        local function part(v)
            if nodes[v] or type(v) == "string" then return v end
            if type(v) == "number" then return tostring(v) end
            unsupported()
        end
        return node({kind="concat", parts={part(a), part(b)}})
    end
    meta.__eq = function(a, b) return encode(a, "", 0) == encode(b, "", 0) end
    local function encodeLanguageValue(value, key)
        if nodes[value] then return '{"$sym":' .. encode(value, key, 0) .. '}' end
        if hiddenStubViews[value] then fail("execution_unbound_global", hiddenStubViews[value]) end
        local kind = type(value)
        if kind == "string" then return '{"type":"string","value":' .. literal(value, key) .. '}' end
        if kind == "number" then
            return '{"type":"number","value":' .. quote(string.format("%.17g", value)) .. '}'
        end
        if kind == "boolean" then return '{"type":"boolean","value":' .. tostring(value) .. '}' end
        fail("execution_unsupported_value", key)
    end
    local function same(a, b)
        return rawequal(a, b) or (nodes[a] and nodes[b] and a == b)
    end
    local function record(name, id)
        local call = name .. "(" .. id .. ")"
        account(#call + 4)
        calls[#calls + 1] = quote(call)
    end
    local function checkArgument(name, expected, value, ...)
        local actual = nodes[value] and "symbol" or type(value)
        if actual ~= expected or select("#", ...) > 0 then
            fail("execution_unsupported_call", name)
        end
    end
    local function symbolicCall(name, id)
        record(name, id)
        return node({kind="call", name=name, args={id}})
    end
    local function symbolic(name)
        return function(id, ...)
            checkArgument(name, "string", id, ...)
            return symbolicCall(name, id)
        end
    end
    local function execute(src, gameModulePath)
        if src:byte(1) == 27 then fail("execution_bytecode") end
        local f = load(src, "@localization", "t")
        if not f then fail("execution_invalid_source") end
        setfenv(f, env)
        local previousGameModule = activeGameModule
        activeGameModule = gameModulePath
        local result = pack(pcall(f))
        activeGameModule = previousGameModule
        if not result[1] then
            local errorPath = gameModulePath or previousGameModule
            if errorPath then fail("execution_game_error", errorPath) end
            error(result[2], 0)
        end
        return unpackValues(result, 2, result.n)
    end
    local function collect(t, path, dest, constructionDest, depth)
        if depth > 64 then budget() end
        if hiddenStubViews[t] then fail("execution_unbound_global", hiddenStubViews[t]) end
        if gameProxyRecords[t] then fail("execution_unsupported_value", path) end
        if type(t) ~= "table" then fail("execution_unsupported_value", path) end
        if audit and not recorded[t] then fail("execution_unsupported_value", path) end
        if collisions[t] then fail("execution_key_collision", path .. "." .. collisions[t]) end
        if unobserved[t] then fail("execution_unsupported_call", unobserved[t]) end
        if getmetatable(t) ~= nil then fail("execution_unsupported_value", path) end
        local langs = {}
        local leaf = rawget(t, "en") ~= nil or rawget(t, "zh-tw") ~= nil
        for k, v in next, t do
            local numeric = type(k) == "number" and not leaf
            if numeric then k = "[" .. string.format("%.17g", k) .. "]"
            elseif type(k) ~= "string" or k == "" or k:find("[.%[%]:%c]") then
                fail("execution_unsupported_value", path)
            end
            if leaf then
                local key = path .. "." .. k
                langs[k] = encodeLanguageValue(v, key)
                account(#langs[k] + #key + 8)
            else
                if type(v) ~= "table" then fail("execution_unsupported_value", path .. k) end
                local sep = (depth == 0 or numeric) and "" or "."
                if generatedWrites[t] and generatedWrites[t][k] then
                    generatedKeyWrites[path .. sep .. k] = true
                end
                collect(v, path .. sep .. k, dest, constructionDest, depth + 1)
            end
        end
        if leaf then
            local value = object(langs)
            if dest[path] and dest[path] ~= value then fail("execution_key_collision", path) end
            dest[path] = value
            local initial = {}
            local fields = initialValues[t]
            if fields then
                for k, v in next, fields do
                    if type(k) == "string" and (k == "en" or k == "zh-tw") then
                        initial[k] = encodeLanguageValue(v, path .. "." .. k)
                    end
                end
            end
            constructionDest[path] = object(initial)
        elseif depth > 0 and not next(t) then
            fail("execution_unsupported_value", path)
        end
    end
    local mod
    local function modMethod(name, expected, fn)
        return function(receiver, value, ...)
            if not rawequal(receiver, mod) then fail("execution_unsupported_call", name) end
            checkArgument(name, expected, value, ...)
            return fn(value)
        end
    end
    local modValues = {
        localize = modMethod("mod:localize", "string", function(id)
            return symbolicCall("mod:localize", id)
        end),
        add_global_localize_strings = modMethod("mod:add_global_localize_strings", "table", function(tbl)
            record("mod:add_global_localize_strings", "")
            collect(tbl, "global/", globals, constructionGlobals, 0)
        end),
        io_dofile = modMethod("mod:io_dofile", "string", function(path)
            if not sideloads[path] then fail("execution_unbound_sideload", path) end
            record("mod:io_dofile", path)
            if not seenSideloads[path] then
                seenSideloads[path] = true
                loadedSideloads[#loadedSideloads + 1] = quote(path)
            end
            return execute(sideloads[path])
        end),
    }
    mod = setmetatable({}, { __metatable = false,
        __index = function(_, k)
            if modValues[k] ~= nil then return modValues[k] end
            fail("execution_unsupported_call", "mod:" .. tostring(k))
        end,
        __newindex = function(_, k) fail("execution_global_write", "mod:" .. tostring(k)) end })
    local wrapGameFunction, copyGameModuleValue
    local function gameChildPath(path, key)
        if type(key) == "string" then return path .. "." .. key end
        if type(key) == "number" then return path .. "[" .. string.format("%.17g", key) .. "]" end
        if type(key) == "boolean" then return path .. "[" .. tostring(key) .. "]" end
        return path .. "[" .. type(key) .. "]"
    end
    local function proxyMember(record, key, value)
        return copyGameModuleValue(value, record.owner, gameChildPath(record.label, key), false)
    end
    local function validateGameKey(record, key)
        local kind = type(key)
        if kind ~= "string" and kind ~= "number" and kind ~= "boolean" then
            fail("execution_unsupported_value", record.label)
        end
    end
    for _, name in ipairs({"select","tostring","error","assert"}) do
        bindings[name] = _G[name]
    end
    local function checkProtectedResult(ok, ...)
        if not ok and symbolCount > 0 then
            fail("execution_unsupported_value", "pcall_error")
        end
        return ok, ...
    end
    bindings.pcall = function(...) return checkProtectedResult(pcall(...)) end
    bindings.type = function(v)
        if hiddenStubViews[v] then fail("execution_unbound_global", hiddenStubViews[v]) end
        return nodes[v] and "string" or type(v)
    end
    -- LuaJIT 5.1 ignores __len on tables. The token pass lowers #x to
    -- this private left operand raised to x (power is right-associative).
    bindings.__localization_length = setmetatable({}, {__pow=function(_, v)
        if nodes[v] then unsupported() end
        if gameProxyRecords[v] then return #gameProxyRecords[v].source end
        return #v
    end})
    local function guarded(name, fn)
        return function(...)
            for i = 1, select("#", ...) do
                if protected[select(i, ...)] then fail("execution_unsupported_call", name) end
            end
            return fn(...)
        end
    end
    bindings.tonumber = guarded("tonumber", tonumber)
    bindings.rawequal = function(...)
        for i = 1, select("#", ...) do
            local value = select(i, ...)
            if protected[value] and (i > 2 or not gameProxyRecords[value]) then
                fail("execution_unsupported_call", "rawequal")
            end
        end
        return rawequal(...)
    end
    bindings.next = function(t, key, ...)
        local record = gameProxyRecords[t]
        if record then
            if protected[key] then fail("execution_unsupported_call", "next") end
            for i = 1, select("#", ...) do
                if protected[select(i, ...)] then fail("execution_unsupported_call", "next") end
            end
            local nextKey, value = next(record.source, key)
            if nextKey ~= nil then
                validateGameKey(record, nextKey)
                return nextKey, proxyMember(record, nextKey, value)
            end
            return nil
        end
        return guarded("next", next)(t, key, ...)
    end
    bindings.unpack = function(t, first, last, ...)
        local record = gameProxyRecords[t]
        if not record then return guarded("unpack", unpackValues)(t, first, last, ...) end
        if protected[first] or protected[last] then fail("execution_unsupported_call", "unpack") end
        for i = 1, select("#", ...) do
            if protected[select(i, ...)] then fail("execution_unsupported_call", "unpack") end
        end
        local values = pack(unpackValues(record.source, first, last))
        local offset = first or 1
        for i = 1, values.n do values[i] = proxyMember(record, offset + i - 1, values[i]) end
        return unpackValues(values, 1, values.n)
    end
    bindings.rawget = function(...)
        local target = select(1, ...)
        local record = gameProxyRecords[target]
        if record then
            local key = select(2, ...)
            if protected[key] then fail("execution_unsupported_call", "rawget") end
            return proxyMember(record, key, rawget(record.source, key))
        end
        if target == readOnlyGlobalView then
            if not activeGameModule or select("#", ...) ~= 2 then
                fail("execution_unsupported_call", "rawget")
            end
            local key = select(2, ...)
            if type(key) ~= "string" then fail("execution_unsupported_call", "rawget") end
            if absentEngineGlobalAllow[key] then return nil end
            return readOnlyGlobalView[key]
        end
        for i = 1, select("#", ...) do
            if protected[select(i, ...)] then fail("execution_unsupported_call", "rawget") end
        end
        return _G.rawget(...)
    end
    local function iterator(name, factory)
        return function(t)
            local record = gameProxyRecords[t]
            if record then
                local step, state, first = factory(record.source)
                return function(_, key)
                    if protected[key] then fail("execution_unsupported_call", name) end
                    local nextKey, value = step(state, key)
                    if nextKey ~= nil then
                        validateGameKey(record, nextKey)
                        return nextKey, proxyMember(record, nextKey, value)
                    end
                end, t, first
            end
            if protected[t] then fail("execution_unsupported_call", name) end
            local step, state, first = factory(t)
            return guarded(name, step), state, first
        end
    end
    bindings.pairs = iterator("pairs", pairs)
    bindings.ipairs = iterator("ipairs", ipairs)
    bindings.getmetatable = function(t)
        if gameProxyRecords[t] then fail("execution_unsupported_call", "getmetatable") end
        if type(t) ~= "table" then fail("execution_unsupported_call", "getmetatable:" .. type(t)) end
        return getmetatable(t)
    end
    bindings.setmetatable = function(t, mt)
        if gameProxyRecords[t] then fail("execution_game_data_mutated", gameProxyRecords[t].label) end
        if type(t) ~= "table" then
            fail("execution_unsupported_call", "setmetatable:" .. type(t))
        end
        if type(mt) == "table" and rawget(mt, "__mode") ~= nil then
            fail("execution_unsupported_call", "setmetatable:__mode")
        end
        return setmetatable(t, mt)
    end
    local getGuestMetatable, setGuestMetatable = bindings.getmetatable, bindings.setmetatable
    bindings.getmetatable = function(t, ...)
        if gameProxyRecords[t] then return getGuestMetatable(t) end
        return guarded("getmetatable", getGuestMetatable)(t, ...)
    end
    bindings.setmetatable = function(t, mt, ...)
        if gameProxyRecords[t] then return setGuestMetatable(t, mt) end
        return guarded("setmetatable", setGuestMetatable)(t, mt, ...)
    end
    local function getStrictMissingExport(owner, label)
        if strictMissingMemberAllow[label] then return label end
        for exportName in pairs(strictMissingMemberAllow) do
            if exportSourcePaths[exportName] == owner then return exportName end
        end
        return nil
    end
    local function registerGameSnapshot(source, label, owner, getCurrent)
        if type(source) ~= "table" then return end
        local labels = gameSnapshotRootKeys[source]
        if not labels then labels = {}; gameSnapshotRootKeys[source] = labels end
        if labels[label] then return end
        labels[label] = true
        local copies, originals = {}, {}
        local function capture(value, path, depth)
            if depth > 64 then budget() end
            if nodes[value] then unsupported() end
            local kind = type(value)
            if kind ~= "table" then
                if kind == "function" or kind == "nil" or kind == "string" or kind == "number" or kind == "boolean" then
                    return value
                end
                fail("execution_unsupported_value", path)
            end
            if copies[value] then return copies[value] end
            local copy = {}
            copies[value], originals[copy] = copy, value
            for key, child in next, value do
                local keyType = type(key)
                if keyType ~= "string" and keyType ~= "number" and keyType ~= "boolean" then
                    fail("execution_unsupported_value", path)
                end
                copy[key] = capture(child, gameChildPath(path, key), depth + 1)
            end
            return copy
        end
        gameSnapshotRoots[#gameSnapshotRoots + 1] = {
            source=source, snapshot=capture(source, label, 0), originals=originals,
            label=label, owner=owner, getCurrent=getCurrent
        }
    end
    copyGameModuleValue = function(value, owner, label, isRoot, depth, strictExportRoot)
        if nodes[value] then unsupported() end
        local kind = type(value)
        if kind == "function" then
            return wrapGameFunction(value, owner)
        end
        if kind ~= "table" then
            if kind == "nil" or kind == "string" or kind == "number" or kind == "boolean" then return value end
            fail("execution_unsupported_value", label)
        end
        -- Function results can expose game-owned tables that are not reachable
        -- from an exported root. Capture each such source only once as well.
        if isRoot and not strictExportRoot then registerGameSnapshot(value, label, owner) end
        local proxy = gameProxies[value]
        local record = proxy and gameProxyRecords[proxy]
        if not proxy then
            record = {source=value, owner=owner, label=label}
            proxy = setmetatable({}, {__metatable=false,
                __index=function(_, key)
                    local child = rawget(record.source, key)
                    if child == nil and record.strictName then
                        local keyType = type(key)
                        local member = keyType == "string" and key or
                            (keyType == "number" and string.format("%.17g", key) or
                                (keyType == "boolean" and (key and "true" or "false") or keyType))
                        fail("execution_game_missing_member", record.strictName .. "." .. member)
                    end
                    return proxyMember(record, key, child)
                end,
                __newindex=function(_, key)
                    fail("execution_game_data_mutated", gameChildPath(record.label, key))
                end})
            gameProxies[value], gameProxyRecords[proxy], protected[proxy] = proxy, record, true
        end
        if isRoot and strictExportRoot then
            record.strictName = record.strictName or getStrictMissingExport(owner, label)
        end
        return proxy
    end
    local function copyGameModuleArgument(value, copied, active, depth, gameData)
        depth = depth or 0
        if nodes[value] then fail("execution_symbol_to_game_function") end
        local proxy = gameProxyRecords[value]
        if proxy then value, gameData = proxy.source, true end
        local kind = type(value)
        if kind == "function" then fail("execution_game_callback_rejected") end
        if kind == "nil" or kind == "boolean" or kind == "number" or kind == "string" then return value end
        if kind ~= "table" or (not gameData and getmetatable(value) ~= nil) or depth > 64 then
            fail("execution_game_callback_rejected")
        end
        if active[value] then fail("execution_game_callback_rejected") end
        if copied[value] then return copied[value] end
        local result = {}
        copied[value] = result
        active[value] = true
        for key, child in next, value do
            if nodes[key] then fail("execution_symbol_to_game_function") end
            local keyType = type(key)
            if keyType == "function" then fail("execution_game_callback_rejected") end
            if keyType ~= "string" and keyType ~= "number" and keyType ~= "boolean" then
                fail("execution_game_callback_rejected")
            end
            result[key] = copyGameModuleArgument(child, copied, active, depth + 1, gameData)
        end
        active[value] = nil
        return result
    end
    local assertGameSnapshotsIntact
    wrapGameFunction = function(fn, owner)
        local wrapped = gameFunctionWrappers[fn]
        if wrapped then return wrapped end
        gameFunctionOwners[fn] = owner
        wrapped = function(...)
            local args = pack(...)
            local copiedArgs = {n=args.n}
            local copied, active = {}, {}
            for index = 1, args.n do copiedArgs[index] = copyGameModuleArgument(args[index], copied, active, 0) end
            local previousGameModule = activeGameModule
            activeGameModule = owner
            local result = pack(pcall(fn, unpackValues(copiedArgs, 1, copiedArgs.n)))
            activeGameModule = previousGameModule
            if not result[1] then fail("execution_game_error", owner) end
            local output = {n=result.n - 1}
            for index = 2, result.n do
                output[index - 1] = copyGameModuleValue(result[index], owner, owner, true, 0, false)
            end
            return unpackValues(output, 1, output.n)
        end
        gameFunctionWrappers[fn] = wrapped
        return wrapped
    end
    local function gameSnapshotDifference(snapshot, current, originals, path, seen, depth)
        if depth > 64 then budget() end
        if type(snapshot) ~= type(current) then return path end
        if type(snapshot) ~= "table" then
            if not rawequal(snapshot, current) then return path end
            return nil
        end
        if not rawequal(originals[snapshot], current) then return path end
        if seen[snapshot] == current then return nil end
        seen[snapshot] = current
        for key, value in next, snapshot do
            local nextPath = gameChildPath(path, key)
            local currentValue = rawget(current, key)
            if currentValue == nil then return nextPath end
            local difference = gameSnapshotDifference(value, currentValue, originals, nextPath, seen, depth + 1)
            if difference then return difference end
        end
        for key in next, current do if rawget(snapshot, key) == nil then
            return gameChildPath(path, key)
        end end
        return nil
    end
    assertGameSnapshotsIntact = function()
        for _, root in ipairs(gameSnapshotRoots) do
            local current = root.source
            if root.getCurrent then current = root.getCurrent() end
            local path = gameSnapshotDifference(root.snapshot, current, root.originals, root.label, {}, 0)
            if path then fail("execution_game_data_mutated", path) end
        end
    end
    -- Protect primitive string method lookup, which bypasses env.string.
    string.dump = nil
    local safeStringValues = {}
    for k, fn in pairs(string) do
        safeStringValues[k] = function(...)
            for i = 1, select("#", ...) do
                if nodes[select(i, ...)] then unsupported() end
            end
            return fn(...)
        end
    end
    local safeString = setmetatable({}, { __metatable=false,
        __index=function(_, k)
            if activeGameModule and stringExtensionAllow[k] then
                local extension = gameStringExtensions[k]
                if extension then return wrapGameFunction(extension.fn, extension.owner) end
            end
            if not activeGameModule and stringExtensionExportAllow[k] then
                local extension = gameStringExtensions[k]
                if not gameEnabled or not extension then
                    fail("execution_game_source_unavailable", exportSourcePaths["string." .. tostring(k)])
                end
                return wrapGameFunction(extension.fn, extension.owner)
            end
            if safeStringValues[k] then return safeStringValues[k] end
            fail("execution_unsupported_call", "string." .. tostring(k))
        end,
        __newindex=function(_, k, v)
            if activeGameModule and stringExtensionAllow[k] then
                if type(v) ~= "function" then fail("execution_global_write", "string." .. tostring(k)) end
                gameStringExtensions[k] = { fn=v, owner=activeGameModule }
                return
            end
            fail("execution_global_write", "string." .. tostring(k))
        end })
    getmetatable("").__index = safeString
    bindings.string = safeString
    local safeMathValues = {}
    for k,v in pairs(math) do if k ~= "random" and k ~= "randomseed" then safeMathValues[k] = v end end
    bindings.math = setmetatable({}, { __metatable=false,
        __index=function(_, k)
            if safeMathValues[k] ~= nil then return safeMathValues[k] end
            fail("execution_unsupported_call", "math." .. tostring(k))
        end,
        __newindex=function(_, k) fail("execution_global_write", "math." .. tostring(k)) end })
    local safeTableValues = {}
    local mutators = {insert=true, remove=true, move=true, sort=true, clear=true, setn=true}
    for k,v in pairs(table) do
        local original = guarded("table." .. k, function(...)
            if not audit or not mutators[k] then return v(...) end
            local t = k == "move" and select(5, ...) or select(1, ...)
            if not recorded[t] then return v(...) end
            local argc = select("#", ...)
            if k == "insert" and (argc == 2 or (argc == 3 and select(2, ...) == #t + 1)) then
                local index = #t + 1
                local value = select(argc, ...)
                if recorded[t][index] and not same(rawget(t, index), value) then
                    collisions[t] = tostring(index)
                end
                recorded[t][index] = true
            else
                -- Native reordering can write intermediate values. It is fine
                -- for helper tables, but cannot certify a published table.
                unobserved[t] = "table." .. k
            end
            return v(...)
        end)
        safeTableValues[k] = function(...)
            local target = select(1, ...)
            local destination = k == "move" and (select(5, ...) or target) or target
            if mutators[k] and gameProxyRecords[destination] then
                fail("execution_game_data_mutated", gameProxyRecords[destination].label)
            end
            local record = gameProxyRecords[target]
            if k == "concat" and record then
                local args = pack(...)
                for i = 2, args.n do
                    if protected[args[i]] then fail("execution_unsupported_call", "table.concat") end
                end
                args[1] = record.source
                return v(unpackValues(args, 1, args.n))
            end
            return original(...)
        end
    end
    bindings.table = setmetatable({}, { __metatable=false,
        __index=function(_, k)
            if safeTableValues[k] ~= nil then return safeTableValues[k] end
            fail("execution_unsupported_call", "table." .. tostring(k))
        end,
        __newindex=function(_, k) fail("execution_global_write", "table." .. tostring(k)) end })
    bindings.Localize = symbolic("Localize")
    for _, proxy in ipairs({mod, bindings.table, bindings.math, safeString}) do protected[proxy] = true end
    bindings.get_mod = function(name, ...)
        checkArgument("get_mod", "string", name, ...)
        if name ~= selfMod then fail("execution_unsupported_call", "get_mod:" .. name) end
        record("get_mod", name)
        return mod
    end
    local loaded = {}
    local function resolveGameSourcePath(path)
        if path:sub(-4) == ".lua" then return path end
        return path .. ".lua"
    end
    local function loadGameModule(filePath, requestedPath, isRequire)
        if not gameEnabled or not allowedGamePaths[filePath] or not gameFiles[filePath] then
            fail("execution_game_source_unavailable", filePath)
        end
        if gameModuleLoading[filePath] then
            if activeGameModule then fail("execution_game_error", activeGameModule) end
            fail("execution_unsupported_require", requestedPath)
        end
        if gameModuleLoaded[filePath] then return gameModuleCache[filePath] end
        if isRequire then record("require", requestedPath) end
        gameModuleLoading[filePath] = true
        if not seenGameFiles[filePath] then
            seenGameFiles[filePath] = true
            local file = gameFiles[filePath]
            loadedGameFiles[#loadedGameFiles + 1] = '{"path":' .. quote(filePath) .. ',"sha256":' .. quote(file.sha256) .. '}'
        end
        local exports = execute(gameFiles[filePath].source, filePath)
        gameModuleLoading[filePath] = nil
        if exports == nil then exports = true end
        gameModuleCache[filePath] = exports
        gameModuleLoaded[filePath] = true
        registerGameSnapshot(exports, filePath, filePath)
        return exports
    end
    bindings.require = function(path, ...)
        checkArgument("require", "string", path, ...)
        local api = modules[path]
        if api then
            record("require", path)
            if not loaded[path] then
                local exports = {}
                for member, name in pairs(api) do exports[member] = symbolic(name) end
                loaded[path] = setmetatable({}, {__metatable=false,
                    __index=function(_, k)
                        if exports[k] ~= nil then return exports[k] end
                        fail("execution_unsupported_call", path .. "." .. tostring(k))
                    end,
                    __newindex=function(_, k) fail("execution_global_write", path .. "." .. tostring(k)) end})
                protected[loaded[path]] = true
            end
            return loaded[path]
        end
        local filePath = resolveGameSourcePath(path)
        if allowedGamePaths[filePath] then
            local exports = loadGameModule(filePath, path, true)
            if activeGameModule then return exports end
            return copyGameModuleValue(exports, filePath, filePath, true, 0, true)
        end
        fail("execution_unsupported_require", path)
    end
    if audit then
        local function write(t, k, v, constructor)
            if gameProxyRecords[t] then
                fail("execution_game_data_mutated", gameChildPath(gameProxyRecords[t].label, k))
            end
            if type(t) ~= "table" or not recorded[t] or getmetatable(t) ~= nil then
                fail("execution_unsupported_value", "assignment_target")
            end
            local seen = recorded[t]
            if not constructor and type(v) == "table" and not (k == "zh-tw" and nodes[v]) and
                initialValues[t] and initialValues[t][k] ~= nil then
                fail("execution_unit_without_static_location", tostring(k))
            end
            if seen[k] and not same(rawget(t, k), v) then
                local original = initialValues[t] and initialValues[t][k]
                local constructorValues = initialValues[t]
                local isLocalizationRow = constructorValues and
                    (constructorValues.en ~= nil or constructorValues["zh-tw"] ~= nil)
                local previousValue = rawget(t, k)
                local isLocaleRewrite = not constructor and isLocalizationRow and original ~= nil and
                    (type(previousValue) == "string" or (k == "zh-tw" and nodes[previousValue])) and
                    (type(v) == "string" or (k == "zh-tw" and nodes[v]))
                if isLocaleRewrite and not (rewrittenLocaleValues[t] and rewrittenLocaleValues[t][k]) then
                    rewrittenLocaleValues[t] = rewrittenLocaleValues[t] or {}
                    rewrittenLocaleValues[t][k] = true
                else
                    collisions[t] = tostring(k)
                end
            end
            if constructor and (not initialValues[t] or initialValues[t][k] == nil) then
                initialValues[t] = initialValues[t] or {}
                initialValues[t][k] = v
            elseif not constructor then
                generatedWrites[t] = generatedWrites[t] or {}
                generatedWrites[t][k] = true
            end
            seen[k] = true
            t[k] = v
        end
        bindings.__localization_constructor = function(fields)
            local t = {}
            recorded[t] = {}
            for _, field in ipairs(fields) do write(t, field[1], field[2], true) end
            return t
        end
        bindings.__localization_writer = function(t)
            return setmetatable({}, { __metatable=false, __newindex=function(_, k, v) write(t, k, v) end })
        end
    end
    local stubGlobals, blockedStubGlobals = {}, {}
    for name in pairs(stubGlobalAllow) do
        local members = {}
        stubGlobals[name] = setmetatable({}, {__metatable=false,
            __index=function(_, member)
                if not activeGameModule then fail("execution_unbound_global", name .. "." .. tostring(member)) end
                local value = members[member]
                if value ~= nil then
                    return wrapGameFunction(value, gameWriteOwners[name .. "." .. tostring(member)] or activeGameModule)
                end
                return function() fail("execution_unsupported_call", name .. "." .. tostring(member)) end
            end,
            __newindex=function(_, member, value)
                local path = name .. "." .. tostring(member)
                if not activeGameModule or type(member) ~= "string" or not stubMemberWriteAllow[path] or
                    type(value) ~= "function" or members[member] ~= nil then
                    fail("execution_global_write", path)
                end
                recordGameModuleWrite(path, members, member, value)
            end})
        local blockedView = setmetatable({}, {__metatable=false,
            __index=function(_, member) fail("execution_unbound_global", name .. "." .. tostring(member)) end,
            __newindex=function(_, member) fail("execution_global_write", name .. "." .. tostring(member)) end})
        blockedStubGlobals[name] = blockedView
        hiddenStubViews[blockedView] = name
        protected[blockedView] = true
    end
    local function moduleSettings(moduleName, value, ...)
        if not activeGameModule or type(moduleName) ~= "string" or type(value) ~= "table" or select("#", ...) ~= 0 then
            fail("execution_unsupported_call", "settings")
        end
        return value
    end
    readOnlyGlobalView = setmetatable({}, { __metatable=false,
        __index=function(_, k)
            if not activeGameModule then fail("execution_unbound_global", "_G." .. tostring(k)) end
            return env[k]
        end,
        __newindex=function(_, k) fail("execution_global_write", "_G." .. tostring(k)) end })
    protected[readOnlyGlobalView] = true
    -- This sentinel never writes. It only diagnoses rawset attempts on game proxies;
    -- rawset remains unavailable for every other guest value and in game modules.
    local function rejectGuestRawset(target, key)
        local record = gameProxyRecords[target]
        if record then fail("execution_game_data_mutated", gameChildPath(record.label, key)) end
        fail("execution_unbound_global", "rawset")
    end
    setmetatable(env, { __metatable=false,
        __index=function(_, k)
            if bindings[k] ~= nil then return bindings[k] end
            if k == "rawset" and not activeGameModule then return rejectGuestRawset end
            if k == "_G" then
                if not activeGameModule then mainGlobalAccess = true end
                return readOnlyGlobalView
            end
            if stubGlobalAllow[k] then
                if activeGameModule then return stubGlobals[k] end
                return blockedStubGlobals[k]
            end
            if activeGameModule and k == "settings" then return moduleSettings end
            if activeGameModule and gameGlobalAllow[k] then
                local value = gameGlobals[k]
                if type(value) == "function" then return wrapGameFunction(value, gameWriteOwners[k] or activeGameModule) end
                return value
            end
            if not activeGameModule and gameGlobalExportAllow[k] then
                local sourcePath = exportSourcePaths["global." .. tostring(k)]
                local value = gameGlobals[k]
                if not gameEnabled or value == nil then fail("execution_game_source_unavailable", sourcePath) end
                return copyGameModuleValue(value, gameWriteOwners[k] or sourcePath, "global." .. tostring(k), true, 0, true)
            end
            fail("execution_unbound_global", k)
        end,
        __newindex=function(_, k, v)
            if activeGameModule and gameGlobalAllow[k] then
                recordGameModuleWrite(k, gameGlobals, k, v)
                return
            end
            fail("execution_global_write", k)
        end })
    jit.off()
    local remaining = 5000
    debug.sethook(function()
        remaining = remaining - 1
        if remaining <= 0 then budget() end
    end, "", 10000)
    if gameEnabled then
        for _, path in ipairs(preloadPaths) do loadGameModule(path, path, false) end
        for name in pairs(gameGlobalExportAllow) do
            local value = gameGlobals[name]
            local globalName = name
            if value ~= nil then
                registerGameSnapshot(value, "global." .. name, gameWriteOwners[name], function() return gameGlobals[globalName] end)
            end
        end
    end
    local mainOutput = execute(source)
    if mainGlobalAccess then fail("execution_unbound_global", "_G") end
    assertGameSnapshotsIntact()
    collect(mainOutput, "return/", units, constructionUnits, 0)
    local generatedPaths = sorted(generatedKeyWrites)
    local generatedJson = {}
    for _, path in ipairs(generatedPaths) do generatedJson[#generatedJson + 1] = quote(path) end
    local result = '{"calls":[' .. table.concat(calls, ",") .. '],"constructionGlobalStrings":' .. object(constructionGlobals) ..
        ',"constructionUnits":' .. object(constructionUnits) .. ',"gameSource":{"commit":' .. quote(gameSourceCommit) .. ',"files":[' ..
        table.concat(loadedGameFiles, ",") .. ']},"generatedKeyWrites":[' .. table.concat(generatedJson, ",") .. '],"globalStrings":' .. object(globals) ..
        ',"loadedSideloads":[' .. table.concat(loadedSideloads, ",") .. '],"symbolCount":' .. tostring(symbolCount) ..
        ',"units":' .. object(units) .. '}'
    if #result > limit then budget() end
    return result
end
local ok, result = pcall(run)
debug.sethook()
if violation or not ok then
    violation = violation or {code="execution_unsupported_value", key=""}
    io.write('{"code":', quote(violation.code), ',"key":', quote(violation.key), '}')
    os.exit(2)
end
io.write(result)
