-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0
-- Trusted driver. The wrapper sends hex-encoded bytes so Windows text-mode
-- pipes cannot change CRLF or treat a source byte as EOF.
local modules = {
    ["scripts/utilities/ui/text"] = { localize_to_upper = "TextUtils.localize_to_upper" },
}
local limit = 4 * 1024 * 1024
-- This set holds only functions created by this driver. Internal-function
-- identity comes from registration, not from a chunk name.
local driverInternalFunctions = setmetatable({}, {__mode="k"})
local function registerInternalFunction(fn)
    driverInternalFunctions[fn] = true
    return fn
end
driverInternalFunctions[registerInternalFunction] = true
-- The pinned LuaJIT implements these native library members in Lua bytecode.
-- Their identities are recorded before guest code runs. They are not
-- driver helpers; owner resolution is the only place that handles them.
local trustedBuiltins = {}
for _, fn in pairs({math.deg, math.rad, string.len, table.foreach, table.foreachi,
                    table.getn, table.move, table.remove}) do
    trustedBuiltins[fn] = true
end
local violation
local verificationEvidence
local verifyingPureCall = false
local function fail(code, key)
    if not violation then
        if verificationEvidence and verifyingPureCall then
            if code == "execution_game_data_mutated" then verificationEvidence.pureMutations = verificationEvidence.pureMutations + 1 end
            if code == "execution_absent_engine_global" then verificationEvidence.pureTaintedTouches = verificationEvidence.pureTaintedTouches + 1 end
        end
        violation = { code = code, key = type(key) == "string" and key:sub(1, 1024) or "" }
    end
    error("execution stopped", 0)
end; registerInternalFunction(fail)
local function budget() fail("execution_budget_exceeded") end; registerInternalFunction(budget)
local function unhex(line)
    return (line:gsub("..", registerInternalFunction(function(pair) return string.char(tonumber(pair, 16)) end)))
end; registerInternalFunction(unhex)
local function quote(s)
    return '"' .. s:gsub('[%z\1-\31\\"]', registerInternalFunction(function(c)
        return string.format("\\u%04x", string.byte(c))
    end)) .. '"'
end; registerInternalFunction(quote)
-- run() is at LuaJIT's limit of 200 active locals, so these per-run records
-- live at chunk level (the driver runs once per process).
-- Setting IDs read through the rule 4 templates; output as a sorted multiset.
local settingReads = {}
local settingReadSeen = {}
-- Constant-key duplicates inside one table constructor whose values are both
-- tables (audit run only). The host accepts a reported path only for a
-- scanner-proven duplicate unit and otherwise fails closed.
local constructorDuplicates = setmetatable({}, {__mode="k"})
local constructorDuplicatePaths = {}
local function quotedSorted(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v end
    table.sort(out)
    for i, v in ipairs(out) do out[i] = quote(v) end
    return table.concat(out, ",")
end; registerInternalFunction(quotedSorted)
local function sorted(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end; registerInternalFunction(sorted)
local function object(t)
    local parts = {}
    for _, k in ipairs(sorted(t)) do parts[#parts + 1] = quote(k) .. ":" .. t[k] end
    return "{" .. table.concat(parts, ",") .. "}"
end; registerInternalFunction(object)
local function evidenceJson()
    return '{"pureCalls":' .. tostring(verificationEvidence.pureCalls) ..
        ',"pureMutations":' .. tostring(verificationEvidence.pureMutations) ..
        ',"pureTaintedTouches":' .. tostring(verificationEvidence.pureTaintedTouches) .. '}'
end; registerInternalFunction(evidenceJson)
-- run() is at LuaJIT's 200-local limit, so the run mode lives at file level.
-- raw-desc is a raw run whose apply_colours snapshot iterates descending.
local snapshotOrder = { descending = false }
local function readRunMode(mode)
    if mode ~= "raw" and mode ~= "raw-desc" and mode ~= "audit" then fail("execution_invalid_binding") end
    snapshotOrder.descending = mode == "raw-desc"
    return mode == "audit"
end; registerInternalFunction(readRunMode)
local function descendingOrder(a, b) return a > b end; registerInternalFunction(descendingOrder)
local function run()
    local audit = readRunMode(io.read("*l"))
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
    end; registerInternalFunction(readCount)
    local function readList()
        local values = {}
        for _ = 1, readCount() do values[#values + 1] = unhex(assert(io.read("*l"))) end
        return values
    end; registerInternalFunction(readList)
    local preloadPaths = readList()
    local globalNames = readList()
    local exportGlobalNames = readList()
    local stringExtensionNames = readList()
    local exportStringExtensionNames = readList()
    local stubGlobalNames = readList()
    local stubMemberWriteNames = readList()
    local absentEngineGlobalNames = readList()
    local strictMissingMemberNames = readList()
    local verifyPureLine = assert(io.read("*l"))
    if verifyPureLine ~= "0" and verifyPureLine ~= "1" then fail("execution_invalid_binding") end
    local verifyPureCalls = verifyPureLine == "1"
    if verifyPureCalls then verificationEvidence = {pureCalls=0, pureMutations=0, pureTaintedTouches=0} end
    local pureRules = {}
    for _ = 1, readCount() do
        local name = unhex(assert(io.read("*l")))
        local path = unhex(assert(io.read("*l")))
        local sha256 = assert(io.read("*l"))
        if (name ~= "Color.<list-member>" and name ~= "InputUtils.apply_color_to_input_text" and
            name ~= "string.split" and name ~= "string.trim") or
            #sha256 ~= 64 or not sha256:match("^[0-9a-f]+$") then fail("execution_invalid_binding", name) end
        pureRules[path] = pureRules[path] or {}
        if pureRules[path][name] then fail("execution_invalid_binding", name) end
        pureRules[path][name] = sha256
    end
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
    local pureHashesMatch = true
    for path, rules in pairs(pureRules) do
        for name, sha256 in pairs(rules) do
            if not allowedGamePaths[path] or (gameEnabled and gameFiles[path].sha256 ~= sha256) or
                (name == "Color.<list-member>" and exportSourcePaths["global.Color"] ~= path) or
                (name == "InputUtils.apply_color_to_input_text" and path ~= "scripts/managers/input/input_utils.lua") or
                ((name == "string.split" or name == "string.trim") and exportSourcePaths[name] ~= path) then
                pureHashesMatch = false
            end
        end
    end
    if not pureHashesMatch then pureRules = {} end
    local sideloads = {}
    for _ = 1, readCount() do
        local path = unhex(assert(io.read("*l")))
        if sideloads[path] then fail("execution_invalid_binding", path) end
        sideloads[path] = unhex(assert(io.read("*l")))
    end
    -- Host environment for a scanner-proven native sidecar loader: the active
    -- locale and the exact sidecar paths the host verified absent on this side.
    local hostLocales = readList()
    if #hostLocales > 1 or (hostLocales[1] and not (hostLocales[1]:match("^%l%l$") or hostLocales[1]:match("^%l%l%-%l%l$"))) then
        fail("execution_invalid_binding", "locale")
    end
    local hostLocale = hostLocales[1]
    local hostAbsentFiles = {}
    for _, path in ipairs(readList()) do
        if hostAbsentFiles[path] or path:sub(1, 10) ~= "./../mods/" or path:sub(-4) ~= ".lua" or
            path:sub(10):find("/%.%.?/") or path:sub(10):find("/%.%.?$") or not path:sub(10):match("^[%w_%./%-]+$") then
            fail("execution_invalid_binding", path)
        end
        hostAbsentFiles[path] = true
    end
    -- Game localization IDs from the scanner-proven Markers game-pickup helper.
    local gameTextIds = {}
    for _, id in ipairs(readList()) do
        if gameTextIds[id] or not id:match("^loc_[a-z0-9_]+$") then fail("execution_invalid_binding", id) end
        gameTextIds[id] = true
    end
    -- Game font names and types the host extracted from the hash-verified pinned
    -- scripts/managers/ui/ui_fonts_definitions.lua (members of its `fonts` table).
    local fontDefinitionList = readList()
    local fontDefinitions = nil
    if #fontDefinitionList > 0 then
        if #fontDefinitionList % 2 ~= 0 or not gameEnabled then fail("execution_invalid_binding", "fonts") end
        fontDefinitions = {}
        for i = 1, #fontDefinitionList, 2 do
            local name, kind = fontDefinitionList[i], fontDefinitionList[i + 1]
            if fontDefinitions[name] or not name:match("^[a-z][a-z0-9_]*$") or (kind ~= "serif" and kind ~= "sans_serif") then
                fail("execution_invalid_binding", name)
            end
            fontDefinitions[name] = kind
        end
    end
    local env, calls, globals, units, bindings = {}, {}, {}, {}, {}
    local constructionGlobals, constructionUnits = {}, {}
    local generatedKeyWrites = {}
    local loadedSideloads, seenSideloads = {}, {}
    local loadedGameFiles, seenGameFiles = {}, {}
    local gameModuleCache, gameModuleLoaded, gameModuleLoading = {}, {}, {}
    local gameGlobals, gameWriteOwners, gameGlobalAllow, gameGlobalExportAllow = {}, {}, {}, {}
    local stringExtensionAllow, stringExtensionExportAllow, gameStringExtensions, stubGlobalAllow = {}, {}, {}, {}
    local stubMemberValues = {}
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
    local mainStubAccess
    local gameModuleTaint = {}
    local gameModuleReads = {}
    local gameModuleDependents = {}
    local gameModulePostLoadReads = {}
    local gameTaintedTables = setmetatable({}, {__mode="k"})
    local gameTaintedFunctionScalars = setmetatable({}, {__mode="k"})
    local gameTaintedExportFunctions = setmetatable({}, {__mode="k"})
    local gameWrapperTargets = setmetatable({}, {__mode="k"})
    local anyGameTaint = false
    local protected = setmetatable({}, {__mode="k"})
    local function checkAbsentGameTaint(value)
        local name = type(value) == "table" and gameTaintedTables[value] or nil
        if name then fail("execution_absent_engine_global", name) end
    end; registerInternalFunction(checkAbsentGameTaint)
    -- A nil result has no value provenance, so the tables
    -- reachable from the observing module, including closure upvalues, are tainted.
    local function markAbsentDependency(value, name, seen, depth)
        if depth > 64 then budget() end
        local kind = type(value)
        if kind ~= "table" and kind ~= "function" then return end
        if kind == "table" and protected[value] then return end
        if seen[value] then return end
        seen[value] = true
        if kind == "function" then
            local target = gameWrapperTargets[value]
            if target then return markAbsentDependency(target, name, seen, depth + 1) end
            if driverInternalFunctions[value] then return end
        end
        if kind == "table" then
            gameTaintedTables[value] = gameTaintedTables[value] or name
            for key, child in next, value do
                markAbsentDependency(key, name, seen, depth + 1)
                markAbsentDependency(child, name, seen, depth + 1)
            end
            local mt = debug.getmetatable(value)
            if mt then markAbsentDependency(mt, name, seen, depth + 1) end
        else
            local info = debug.getinfo(value, "S")
            if not info or info.what == "C" then return end
            local index = 1
            while true do
                local upname, child = debug.getupvalue(value, index)
                if not upname then break end
                local childType = type(child)
                if childType == "table" or childType == "function" then
                    markAbsentDependency(child, name, seen, depth + 1)
                else
                    gameTaintedFunctionScalars[value] = gameTaintedFunctionScalars[value] or name
                end
                index = index + 1
            end
        end
    end; registerInternalFunction(markAbsentDependency)
    local function findAbsentDependency(value, seen, depth)
        if depth > 64 then budget() end
        local kind = type(value)
        if kind ~= "table" and kind ~= "function" then return nil end
        if kind == "table" and protected[value] then return nil end
        if seen[value] then return nil end
        seen[value] = true
        if kind == "function" then
            local target = gameWrapperTargets[value]
            if target then return findAbsentDependency(target, seen, depth + 1) end
            if driverInternalFunctions[value] then return nil end
        end
        if kind == "table" then
            if gameTaintedTables[value] then return gameTaintedTables[value] end
            for key, child in next, value do
                local found = findAbsentDependency(key, seen, depth + 1) or findAbsentDependency(child, seen, depth + 1)
                if found then return found end
            end
            local mt = debug.getmetatable(value)
            if mt then return findAbsentDependency(mt, seen, depth + 1) end
            return nil
        end
        if gameTaintedFunctionScalars[value] then return gameTaintedFunctionScalars[value] end
        local info = debug.getinfo(value, "S")
        if not info or info.what == "C" then return nil end
        local index = 1
        while true do
            local upname, child = debug.getupvalue(value, index)
            if not upname then break end
            local found = findAbsentDependency(child, seen, depth + 1)
            if found then return found end
            index = index + 1
        end
        return nil
    end; registerInternalFunction(findAbsentDependency)
    -- A function can be exported by more than one module. The original
    -- wrapper identity is kept, and a tainted export fails through every alias.
    local function markTaintedExportFunctions(value, name, seen, depth)
        if depth > 64 then budget() end
        local kind = type(value)
        if kind == "function" then
            local target = gameWrapperTargets[value]
            if target then return markTaintedExportFunctions(target, name, seen, depth + 1) end
            if driverInternalFunctions[value] then return end
            gameTaintedExportFunctions[value] = gameTaintedExportFunctions[value] or name
            return
        end
        if kind ~= "table" or protected[value] or seen[value] then return end
        seen[value] = true
        for _, child in next, value do markTaintedExportFunctions(child, name, seen, depth + 1) end
    end; registerInternalFunction(markTaintedExportFunctions)
    local function recordGameModuleDependency(owner, reader)
        if not owner or not reader or owner == reader then return end
        local dependents = gameModuleDependents[owner]
        if not dependents then dependents = {}; gameModuleDependents[owner] = dependents end
        dependents[reader] = true
    end; registerInternalFunction(recordGameModuleDependency)
    local function taintGameModule(owner, name)
        if gameModuleTaint[owner] then return end
        if gameModulePostLoadReads[owner] then fail("execution_absent_engine_global", name) end
        gameModuleTaint[owner] = name
        anyGameTaint = true
        if gameModuleLoaded[owner] then
            -- A reader can finish loading before its writer observes an absent
            -- global. The reader's already-built output is then marked as well.
            local seen, exportedSeen = {}, {}
            local exports = gameModuleCache[owner]
            markAbsentDependency(exports, name, seen, 0)
            markTaintedExportFunctions(exports, name, exportedSeen, 0)
            for value in pairs(gameModuleReads[owner] or {}) do
                markAbsentDependency(value, name, seen, 0)
            end
            for _, extension in pairs(gameStringExtensions) do
                if extension.owner == owner then
                    markAbsentDependency(extension.fn, name, seen, 0)
                    markTaintedExportFunctions(extension.fn, name, exportedSeen, 0)
                end
            end
            for path, writer in pairs(gameWriteOwners) do
                if writer == owner then
                    local value = gameGlobals[path]
                    if value == nil then
                        local stub, member = path:match("^([^.]+)%.(.+)$")
                        local members = stub and stubMemberValues[stub]
                        if members then value = members[member] end
                    end
                    markAbsentDependency(value, name, seen, 0)
                    markTaintedExportFunctions(value, name, exportedSeen, 0)
                end
            end
        end
        for dependent in pairs(gameModuleDependents[owner] or {}) do taintGameModule(dependent, name) end
    end; registerInternalFunction(taintGameModule)
    local hiddenStubViews = setmetatable({}, {__mode="k"})
    local function recordGameModuleWrite(ownerKey, target, member, value)
        target[member] = value
        gameWriteOwners[ownerKey] = activeGameModule
    end; registerInternalFunction(recordGameModuleWrite)
    local gameFunctionWrappers = setmetatable({}, {__mode="k"})
    local gameFunctionOwners = setmetatable({}, {__mode="k"})
    local mainFunctions = setmetatable({}, {__mode="k"})
    -- Guest code has no access to chunk creation or environments. Names are
    -- generated here and matched exactly, independent of guest paths.
    local mainChunkSource = "@localization:main"
    local mainChunkOwner = {}
    local chunkSourceOwners = {[mainChunkSource] = mainChunkOwner}
    local moduleChunkSources = {}
    local nextGameChunkId = 0
    local assertGameSnapshotsIntact, setGameCallHook
    local gameCallDepth, traceGameCalls = 0, false
    local gameCallPreviousPure = {}
    local lastGuestModule, lastGuestFunction
    local function inheritGuestOwner(fn)
        if driverInternalFunctions[fn] or trustedBuiltins[fn] then return nil end
        local owner = gameFunctionOwners[fn]
        if owner or mainFunctions[fn] then return owner end
        local info = debug.getinfo(fn, "S")
        local source = info and info.source
        owner = source and chunkSourceOwners[source]
        if owner == mainChunkOwner then mainFunctions[fn] = true; return nil end
        if not owner then fail("execution_invalid_binding", "guest_function_source") end
        gameFunctionOwners[fn] = owner
        return owner
    end; registerInternalFunction(inheritGuestOwner)
    local function currentReadModule()
        -- Hook state can outlive a tail-returned guest frame. Main-chunk reads
        -- start without that state: they do not inherit it, even if a later hook has not cleared it.
        if not activeGameModule then return nil end
        if lastGuestModule then return lastGuestModule end
        local level = 2
        while true do
            local info = debug.getinfo(level, "Sf")
            if not info then return activeGameModule end
            if (info.what == "Lua" or (info.what == "main" and
                (gameFunctionOwners[info.func] or mainFunctions[info.func]))) and
                not driverInternalFunctions[info.func] then
                local owner = inheritGuestOwner(info.func)
                if owner or mainFunctions[info.func] then return owner end
            end
            level = level + 1
        end
    end; registerInternalFunction(currentReadModule)
    -- A guest tail call can discard its frame before a bytecode builtin
    -- returns. The binding boundary restores the remaining guest caller;
    -- inheritGuestOwner still fails closed for any other function (not driver-registered, not a trusted builtin) whose chunk source is not registered.
    local function restoreGuestCallerAfterBuiltin()
        if not activeGameModule then return end
        local level = 2
        while true do
            local info = debug.getinfo(level, "Sf")
            if not info then return end
            if (info.what == "Lua" or (info.what == "main" and
                (gameFunctionOwners[info.func] or mainFunctions[info.func]))) and
                not driverInternalFunctions[info.func] then
                local owner = inheritGuestOwner(info.func)
                if owner or mainFunctions[info.func] then
                    lastGuestModule, lastGuestFunction = owner, info.func
                    return
                end
            end
            level = level + 1
        end
    end; registerInternalFunction(restoreGuestCallerAfterBuiltin)
    -- Both cache sides are weak, so unreachable returned tables can be collected.
    local gameProxies = setmetatable({}, {__mode="kv"})
    local gameProxyRecords = setmetatable({}, {__mode="k"})
    local gameArgumentProxyCopies = setmetatable({}, {__mode="k"})
    local function checkProxyArguments(...)
        for i = 1, select("#", ...) do
            local record = gameProxyRecords[select(i, ...)]
            if record then checkAbsentGameTaint(record.source) end
        end
    end; registerInternalFunction(checkProxyArguments)
    local gameSnapshotRoots, gameSnapshotRootKeys = {}, setmetatable({}, {__mode="k"})
    local gameSnapshotPaths = setmetatable({}, {__mode="k"})
    local gameScalarSnapshotNodes, gameIdentitySnapshotNodes = {}, {}
    local gameSnapshotFunctions = setmetatable({}, {__mode="k"})
    local gameFunctionSnapshotNodes = {}
    local gameSnapshotSources = setmetatable({}, {__mode="v"})
    local gameSnapshotSerial = 0
    local recorded = setmetatable({}, {__mode="k"})
    local initialValues = setmetatable({}, {__mode="k"})
    local generatedWrites = setmetatable({}, {__mode="k"})
    local rewrittenLocaleValues = setmetatable({}, {__mode="k"})
    -- A table with several collisions reports its smallest colliding key, so it
    -- fails the same way whatever order pairs() visits them in. The comparison
    -- is inlined at each site because run() is at LuaJIT's active-local limit.
    local collisions = setmetatable({}, {__mode="k"})
    local unobserved = setmetatable({}, {__mode="k"})
    local outputSize = 0
    local function account(n)
        outputSize = outputSize + n
        if outputSize > limit then budget() end
    end; registerInternalFunction(account)
    local nodes = {}
    local symbolCount = 0
    local function unsupported(...) checkProxyArguments(...); fail("execution_unsupported_value") end; registerInternalFunction(unsupported)
    local function pack(...) return {n=select("#", ...), ...} end; registerInternalFunction(pack)
    local unpackValues = unpack or table.unpack
    local meta = {__metatable=false}
    for _, op in ipairs({"__tostring","__len","__index","__newindex","__lt","__le","__add",
        "__sub","__mul","__div","__mod","__pow","__unm"}) do meta[op] = unsupported end
    -- gameTexts: game-text nodes and their IDs; gameTextFirstChars: string.sub(gameText, 1, 1) results.
    local gameTexts, gameTextFirstChars = setmetatable({}, {__mode="k"}), setmetatable({}, {__mode="k"})
    local function node(data)
        if activeGameModule then fail("execution_symbol_in_game_module", activeGameModule) end
        -- Retain every handle through the run and charge its bookkeeping to the budget.
        account(64)
        symbolCount = symbolCount + 1
        local handle = setmetatable({}, meta)
        nodes[handle] = data
        protected[handle] = true
        return handle
    end; registerInternalFunction(node)
    local function literal(value, key)
        if value:find("\239\128\128", 1, true) or value:find("\239\128\129", 1, true) then
            fail("execution_unsupported_value", key)
        end
        return quote(value)
    end; registerInternalFunction(literal)
    local function encode(value, key, depth)
        if depth > 24 then budget() end
        local data = nodes[value]
        local json
        if not data then json = literal(value, key)
        elseif data.kind == "first_char" then fail("execution_unsupported_value", key)
        elseif data.kind == "call" then
            json = '{"kind":"call","name":' .. quote(data.name) .. ',"args":[' .. literal(data.args[1], key) .. ']}'
        else
            json = '{"kind":"concat","parts":[' .. encode(data.parts[1], key, depth + 1) .. ',' ..
                encode(data.parts[2], key, depth + 1) .. ']}'
        end
        account(#json)
        return json
    end; registerInternalFunction(encode)
    meta.__concat = registerInternalFunction(function(a, b)
        checkProxyArguments(a, b)
        local function part(v)
            if gameTextFirstChars[v] then unsupported() end
            if nodes[v] or type(v) == "string" then return v end
            if type(v) == "number" then return tostring(v) end
            unsupported()
        end; registerInternalFunction(part)
        return node({kind="concat", parts={part(a), part(b)}})
    end)
    meta.__eq = registerInternalFunction(function(a, b)
        checkProxyArguments(a, b)
        return encode(a, "", 0) == encode(b, "", 0)
    end)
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
    end; registerInternalFunction(encodeLanguageValue)
    local function same(a, b)
        return rawequal(a, b) or (nodes[a] and nodes[b] and a == b)
    end; registerInternalFunction(same)
    local function record(name, id)
        local call = name .. "(" .. id .. ")"
        account(#call + 4)
        calls[#calls + 1] = quote(call)
    end; registerInternalFunction(record)
    local function checkArgument(name, expected, value, ...)
        checkProxyArguments(value, ...)
        local actual = nodes[value] and "symbol" or type(value)
        if actual ~= expected or select("#", ...) > 0 then
            fail("execution_unsupported_call", name)
        end
    end; registerInternalFunction(checkArgument)
    local function symbolicCall(name, id)
        record(name, id)
        return node({kind="call", name=name, args={id}})
    end; registerInternalFunction(symbolicCall)
    local function symbolic(name)
        return registerInternalFunction(function(id, ...)
            checkArgument(name, "string", id, ...)
            return symbolicCall(name, id)
        end)
    end; registerInternalFunction(symbolic)
    local function execute(src, gameModulePath)
        if src:byte(1) == 27 then fail("execution_bytecode") end
        local chunkSource = mainChunkSource
        if gameModulePath then
            chunkSource = moduleChunkSources[gameModulePath]
            if not chunkSource then
                nextGameChunkId = nextGameChunkId + 1
                chunkSource = "@game:" .. tostring(nextGameChunkId)
                moduleChunkSources[gameModulePath] = chunkSource
                chunkSourceOwners[chunkSource] = gameModulePath
            end
        end
        local f = load(src, chunkSource, "t")
        if not f then fail("execution_invalid_source") end
        if gameModulePath then gameFunctionOwners[f] = gameModulePath else mainFunctions[f] = true end
        setfenv(f, env)
        local previousGameModule = activeGameModule
        -- LuaJIT can omit a return event for a tail call or an error unwind.
        local previousGuestModule, previousGuestFunction = lastGuestModule, lastGuestFunction
        activeGameModule = gameModulePath
        lastGuestModule, lastGuestFunction = gameModulePath, f
        local result = pack(pcall(f))
        lastGuestModule, lastGuestFunction = previousGuestModule, previousGuestFunction
        activeGameModule = previousGameModule
        if not result[1] then
            local errorPath = gameModulePath or previousGameModule
            if errorPath then fail("execution_game_error", errorPath) end
            error(result[2], 0)
        end
        return unpackValues(result, 2, result.n)
    end; registerInternalFunction(execute)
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
        if constructorDuplicates[t] then
            if leaf then fail("execution_key_collision", path) end
            for k in next, constructorDuplicates[t] do
                constructorDuplicatePaths[#constructorDuplicatePaths + 1] = path .. (depth == 0 and "" or ".") .. k
            end
        end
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
    end; registerInternalFunction(collect)
    local mod
    local function modMethod(name, expected, fn)
        return registerInternalFunction(function(receiver, value, ...)
            checkProxyArguments(receiver, value, ...)
            if not rawequal(receiver, mod) then fail("execution_unsupported_call", name) end
            checkArgument(name, expected, value, ...)
            return fn(value)
        end)
    end; registerInternalFunction(modMethod)
    local modValues = {
        localize = modMethod("mod:localize", "string", registerInternalFunction(function(id)
            return symbolicCall("mod:localize", id)
        end)),
        add_global_localize_strings = modMethod("mod:add_global_localize_strings", "table", registerInternalFunction(function(tbl)
            record("mod:add_global_localize_strings", "")
            collect(tbl, "global/", globals, constructionGlobals, 0)
        end)),
        io_dofile = modMethod("mod:io_dofile", "string", registerInternalFunction(function(path)
            if not sideloads[path] then fail("execution_unbound_sideload", path) end
            record("mod:io_dofile", path)
            if not seenSideloads[path] then
                seenSideloads[path] = true
                loadedSideloads[#loadedSideloads + 1] = quote(path)
            end
            return execute(sideloads[path])
        end)),
    }
    -- DMF logging methods print and return nothing. The message and format
    -- arguments must be plain non-symbolic values; they never reach the output.
    for _, logName in ipairs({"info", "echo", "warning", "error", "debug", "notify"}) do
        local callName = "mod:" .. logName
        modValues[logName] = registerInternalFunction(function(receiver, message, ...)
            checkProxyArguments(receiver, message, ...)
            if not rawequal(receiver, mod) then fail("execution_unsupported_call", callName) end
            local arguments = pack(message, ...)
            if type(message) ~= "string" or nodes[message] then fail("execution_unsupported_call", callName) end
            for index = 2, arguments.n do
                local value = arguments[index]
                local kind = type(value)
                if nodes[value] or (kind ~= "string" and kind ~= "number" and kind ~= "boolean" and kind ~= "nil") then
                    fail("execution_unsupported_call", callName)
                end
            end
            record(callName, "")
        end)
    end
    -- DMF load order (dmf_mod_manager.lua new_mod: localization, then data, then
    -- script) means the localization file runs before mod_data and mod_script can
    -- set MOD fields. A read of a field the guest never wrote is therefore nil,
    -- unless the name belongs to the DMFMod class (every DMFMod member attached
    -- by the DMF sources pinned in assets/dmf-source-pin.json, the class()
    -- members new/delete/super, and set_internal_data). Those names, and names
    -- starting with "_" (DMF instance data), still fail closed.
    -- tests/DmfReservedNames.Local.Cases.ps1 keeps this list equal to the pin.
    local dmfReservedModNames = {}
    for _, reserved in ipairs({
        "add_global_localize_strings", "add_require_path", "chat_whisper", "command", "command_disable",
        "command_enable", "command_remove", "debug", "disable_all_commands", "disable_all_hooks", "dofile", "dtf", "dump",
        "dump_to_file", "echo", "echo_localized", "enable_all_commands", "enable_all_hooks", "error", "get",
        "get_description", "get_internal_data", "get_metadata", "get_name", "get_readable_name",
        "get_require_store", "handle_transition", "hook", "hook_disable", "hook_enable", "hook_origin",
        "hook_require", "hook_safe", "info", "init", "io_dofile", "io_dofile_unsafe", "io_exec",
        "io_exec_unsafe", "io_exec_unsafe_with_return", "io_exec_with_return", "io_read_content",
        "io_read_content_to_table", "is_enabled", "load_package", "localize", "notify", "original_require",
        "package_status", "pcall", "persistent_table", "register_hud_element", "register_view",
        "remove_all_commands", "remove_require_path", "set", "set_internal_data", "unload_package", "warning",
        "new", "delete", "super",
    }) do dmfReservedModNames[reserved] = true end
    -- Guest-owned MOD fields: only identifier-shaped string keys that are not
    -- driver methods. Reads before any write follow the DMF load-order rule.
    local modFields = {}
    local function writeModField(k, v)
        checkProxyArguments(k, v)
        if type(k) ~= "string" or modValues[k] ~= nil or v == nil or not k:match("^[A-Za-z_][A-Za-z0-9_]*$") then
            fail("execution_global_write", "mod:" .. tostring(k))
        end
        modFields[k] = v
    end; registerInternalFunction(writeModField)
    mod = setmetatable({}, { __metatable = false,
        __index = registerInternalFunction(function(_, k)
            checkProxyArguments(k)
            if modValues[k] ~= nil then return modValues[k] end
            if type(k) == "string" and modFields[k] ~= nil then return modFields[k] end
            if type(k) == "string" and k:match("^[A-Za-z][A-Za-z0-9_]*$") and not dmfReservedModNames[k] then
                record("mod:unset_field", k)
                return nil
            end
            fail("execution_unsupported_call", "mod:" .. tostring(k))
        end),
        __newindex = registerInternalFunction(function(_, k, v) writeModField(k, v) end) })
    local wrapGameFunction, copyGameModuleValue, isCallTimePure
    local function gameChildPath(path, key)
        if type(key) == "string" then return path .. "." .. key end
        if type(key) == "number" then return path .. "[" .. string.format("%.17g", key) .. "]" end
        if type(key) == "boolean" then return path .. "[" .. tostring(key) .. "]" end
        return path .. "[" .. type(key) .. "]"
    end; registerInternalFunction(gameChildPath)
    local function proxyMember(record, key, value)
        return copyGameModuleValue(value, record.owner, gameChildPath(record.label, key), false)
    end; registerInternalFunction(proxyMember)
    local function validateGameKey(record, key)
        local kind = type(key)
        if kind ~= "string" and kind ~= "number" and kind ~= "boolean" then
            fail("execution_unsupported_value", record.label)
        end
    end; registerInternalFunction(validateGameKey)
    for _, name in ipairs({"select","tostring","error","assert"}) do
        local original = _G[name]
        bindings[name] = registerInternalFunction(function(...) checkProxyArguments(...); return original(...) end)
    end
    local function checkProtectedResult(ok, ...)
        if not ok and symbolCount > 0 then
            fail("execution_unsupported_value", "pcall_error")
        end
        return ok, ...
    end; registerInternalFunction(checkProtectedResult)
    bindings.pcall = registerInternalFunction(function(...)
        checkProxyArguments(...)
        local savedDepth, savedTrace, savedPure = gameCallDepth, traceGameCalls, verifyingPureCall
        local savedGuestModule, savedGuestFunction = lastGuestModule, lastGuestFunction
        local savedPreviousPure = {}
        if savedTrace then
            for depth, value in pairs(gameCallPreviousPure) do savedPreviousPure[depth] = value end
        end
        local result = pack(pcall(...))
        if not result[1] then
            lastGuestModule, lastGuestFunction = savedGuestModule, savedGuestFunction
        end
        if not result[1] and (traceGameCalls or savedTrace) then
            -- LuaJIT emits no return hooks for frames discarded by an error.
            -- The comparison runs before guest code can restore a temporary mutation,
            -- and the entire trace is restored even when the comparison fails.
            local intact = pack(pcall(assertGameSnapshotsIntact))
            gameCallDepth, traceGameCalls, verifyingPureCall = savedDepth, savedTrace, savedPure
            gameCallPreviousPure = savedPreviousPure
            if not intact[1] then error(intact[2], 0) end
        end
        return checkProtectedResult(unpackValues(result, 1, result.n))
    end)
    bindings.type = registerInternalFunction(function(v, ...)
        checkProxyArguments(v, ...)
        if hiddenStubViews[v] then fail("execution_unbound_global", hiddenStubViews[v]) end
        return nodes[v] and "string" or type(v)
    end)
    -- LuaJIT 5.1 ignores __len on tables. The token pass lowers #x to
    -- this private left operand raised to x (power is right-associative).
    bindings.__localization_length = setmetatable({}, {__pow=registerInternalFunction(function(_, v)
        if nodes[v] then unsupported() end
        if hiddenStubViews[v] then fail("execution_unbound_global", hiddenStubViews[v]) end
        if gameProxyRecords[v] then checkAbsentGameTaint(gameProxyRecords[v].source); return #gameProxyRecords[v].source end
        return #v
    end)})
    -- Rule 4 (Markers settings): the host rewrites only scanner-proven settings
    -- templates to call these, and rejects sources that name them. A user
    -- setting is an opaque token that supports nothing but the template branch;
    -- the branch is evaluated in the representative all-unset (nil) world.
    local settingTokens = setmetatable({}, {__mode="k"})
    local function settingUsed() fail("execution_setting_value_used", "mod:get") end
    registerInternalFunction(settingUsed)
    local settingMeta = {__metatable=false}
    for _, event in ipairs({"__index", "__newindex", "__call", "__concat", "__eq", "__lt", "__le", "__len",
        "__unm", "__add", "__sub", "__mul", "__div", "__mod", "__pow", "__tostring"}) do
        settingMeta[event] = settingUsed
    end
    bindings.__localization_setting = registerInternalFunction(function(id, ...)
        if select("#", ...) > 0 or type(id) ~= "string" or nodes[id] or not id:match("^[A-Za-z0-9_]+$") then
            fail("execution_unsupported_call", "mod:get")
        end
        -- Not a call record: apply_colours reads settings in pairs(loc) order,
        -- which LuaJIT's per-state string hash seed varies between runs, and
        -- Markers adds loc keys during that traversal, so a key may be visited
        -- again. The sorted set of distinct IDs read is output instead, so
        -- every run must read the same IDs.
        if not settingReadSeen[id] then
            settingReadSeen[id] = true
            settingReads[#settingReads + 1] = id
        end
        local token = setmetatable({}, settingMeta)
        settingTokens[token] = id
        protected[token] = true
        return token
    end)
    -- Rule 4: the outer pairs(loc) of the proven apply_colours template. Markers
    -- adds border rows to loc during that traversal, which Lua leaves undefined
    -- and LuaJIT's per-state string hash seed resolves differently between runs
    -- (a key may be skipped or visited again). The host runs it over a sorted
    -- snapshot of the string keys present when the loop starts; a key whose
    -- value became nil is skipped and an added key is not visited. One raw run
    -- sorts descending and the other ascending; their outputs must be equal, so
    -- the rows cannot depend on the traversal order.
    bindings.__localization_setting_pairs = registerInternalFunction(function(t, ...)
        if select("#", ...) > 0 or type(t) ~= "table" or gameProxyRecords[t] or protected[t] or nodes[t] or
            hiddenStubViews[t] or getmetatable(t) ~= nil then
            fail("execution_unsupported_call", "setting_pairs")
        end
        local keys = {}
        for k in next, t do
            if type(k) ~= "string" or nodes[k] then fail("execution_unsupported_call", "setting_pairs") end
            keys[#keys + 1] = k
        end
        if snapshotOrder.descending then
            table.sort(keys, descendingOrder)
        else
            table.sort(keys)
        end
        local index = 0
        return registerInternalFunction(function()
            while true do
                index = index + 1
                local key = keys[index]
                if key == nil then return nil end
                local value = rawget(t, key)
                if value ~= nil then return key, value end
            end
        end)
    end)
    bindings.__localization_setting_branch = registerInternalFunction(function(op, ...)
        local count = select("#", ...)
        if not ((op == "truthy" and count == 1) or (op == "ne_false" and count == 1) or (op == "all_ne_nil" and count == 3)) then
            fail("execution_unsupported_call", "setting_branch")
        end
        for i = 1, count do
            if not settingTokens[select(i, ...)] then fail("execution_unsupported_call", "setting_branch") end
        end
        return op == "ne_false"
    end)
    local function guarded(name, fn)
        return registerInternalFunction(function(...)
            checkProxyArguments(...)
            for i = 1, select("#", ...) do
                if protected[select(i, ...)] then fail("execution_unsupported_call", name) end
            end
            return fn(...)
        end)
    end; registerInternalFunction(guarded)
    bindings.tonumber = guarded("tonumber", tonumber)
    bindings.rawequal = registerInternalFunction(function(...)
        checkProxyArguments(...)
        for i = 1, select("#", ...) do
            local value = select(i, ...)
            if gameProxyRecords[value] then checkAbsentGameTaint(gameProxyRecords[value].source) end
            if protected[value] and (i > 2 or not gameProxyRecords[value]) then
                fail("execution_unsupported_call", "rawequal")
            end
        end
        return rawequal(...)
    end)
    bindings.next = registerInternalFunction(function(t, key, ...)
        checkProxyArguments(t, key, ...)
        local record = gameProxyRecords[t]
        if record then
            checkAbsentGameTaint(record.source)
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
    end)
    bindings.unpack = registerInternalFunction(function(t, first, last, ...)
        checkProxyArguments(t, first, last, ...)
        local record = gameProxyRecords[t]
        if not record then return guarded("unpack", unpackValues)(t, first, last, ...) end
        checkAbsentGameTaint(record.source)
        if protected[first] or protected[last] then fail("execution_unsupported_call", "unpack") end
        for i = 1, select("#", ...) do
            if protected[select(i, ...)] then fail("execution_unsupported_call", "unpack") end
        end
        local values = pack(unpackValues(record.source, first, last))
        local offset = first or 1
        for i = 1, values.n do values[i] = proxyMember(record, offset + i - 1, values[i]) end
        return unpackValues(values, 1, values.n)
    end)
    bindings.rawget = registerInternalFunction(function(...)
        checkProxyArguments(...)
        local target = select(1, ...)
        local record = gameProxyRecords[target]
        if record then
            checkAbsentGameTaint(record.source)
            local key = select(2, ...)
            if protected[key] then fail("execution_unsupported_call", "rawget") end
            return proxyMember(record, key, rawget(record.source, key))
        end
        if target == readOnlyGlobalView then
            local key = select(2, ...)
            if select("#", ...) == 2 and type(key) == "string" and absentEngineGlobalAllow[key] then
                -- A Lua tail call can remove the guest frame before this
                -- binding starts; the call hook retains its actual owner.
                local reader = activeGameModule and currentReadModule() or nil
                if not reader or not gameModuleLoading[reader] then
                    fail("execution_absent_engine_global", key)
                end
                taintGameModule(reader, key)
                return nil
            end
            if not activeGameModule or select("#", ...) ~= 2 then
                fail("execution_unsupported_call", "rawget")
            end
            if type(key) ~= "string" then fail("execution_unsupported_call", "rawget") end
            return readOnlyGlobalView[key]
        end
        for i = 1, select("#", ...) do
            if protected[select(i, ...)] then fail("execution_unsupported_call", "rawget") end
        end
        return _G.rawget(...)
    end)
    local function iterator(name, factory)
        return registerInternalFunction(function(t, ...)
            checkProxyArguments(t, ...)
            local record = gameProxyRecords[t]
            if record then
                checkAbsentGameTaint(record.source)
                local step, state, first = factory(record.source)
                return registerInternalFunction(function(_, key, ...)
                    checkProxyArguments(_, key, ...)
                    checkAbsentGameTaint(record.source)
                    if protected[key] then fail("execution_unsupported_call", name) end
                    local nextKey, value = step(state, key)
                    if nextKey ~= nil then
                        validateGameKey(record, nextKey)
                        return nextKey, proxyMember(record, nextKey, value)
                    end
                end), t, first
            end
            if protected[t] then fail("execution_unsupported_call", name) end
            local step, state, first = factory(t)
            return guarded(name, step), state, first
        end)
    end; registerInternalFunction(iterator)
    bindings.pairs = iterator("pairs", pairs)
    bindings.ipairs = iterator("ipairs", ipairs)
    bindings.getmetatable = registerInternalFunction(function(t)
        if gameProxyRecords[t] then fail("execution_unsupported_call", "getmetatable") end
        if type(t) ~= "table" then fail("execution_unsupported_call", "getmetatable:" .. type(t)) end
        return getmetatable(t)
    end)
    bindings.setmetatable = registerInternalFunction(function(t, mt)
        if gameProxyRecords[t] then fail("execution_game_data_mutated", gameProxyRecords[t].label) end
        if type(t) ~= "table" then
            fail("execution_unsupported_call", "setmetatable:" .. type(t))
        end
        if type(mt) == "table" and rawget(mt, "__mode") ~= nil then
            fail("execution_unsupported_call", "setmetatable:__mode")
        end
        return setmetatable(t, mt)
    end)
    local getGuestMetatable, setGuestMetatable = bindings.getmetatable, bindings.setmetatable
    bindings.getmetatable = registerInternalFunction(function(t, ...)
        checkProxyArguments(t, ...)
        if gameProxyRecords[t] then return getGuestMetatable(t) end
        return guarded("getmetatable", getGuestMetatable)(t, ...)
    end)
    bindings.setmetatable = registerInternalFunction(function(t, mt, ...)
        checkProxyArguments(t, mt, ...)
        if gameProxyRecords[t] then return setGuestMetatable(t, mt) end
        return guarded("setmetatable", setGuestMetatable)(t, mt, ...)
    end)
    local function getStrictMissingExport(owner, label)
        if strictMissingMemberAllow[label] then return label end
        for exportName in pairs(strictMissingMemberAllow) do
            if exportSourcePaths[exportName] == owner then return exportName end
        end
        return nil
    end; registerInternalFunction(getStrictMissingExport)
    local function registerGameSnapshot(source, label, owner, getCurrent)
        if type(source) ~= "table" and type(source) ~= "function" then return end
        local labels = gameSnapshotRootKeys[source]
        if not labels then labels = {}; gameSnapshotRootKeys[source] = labels end
        if labels[label] then return end
        labels[label] = true
        local function capture(value, path, depth)
            if depth > 64 then budget() end
            if nodes[value] then unsupported() end
            local kind = type(value)
            if kind == "function" then
                if gameSnapshotFunctions[value] then return end
                local target = gameWrapperTargets[value]
                if target then return capture(target, path, depth + 1) end
                if driverInternalFunctions[value] then return end
                local info = debug.getinfo(value, "S")
                if not info or info.what == "C" then return end
                inheritGuestOwner(value)
                gameSnapshotFunctions[value] = true
                local index = 1
                while true do
                    local name, child = debug.getupvalue(value, index)
                    if not name then break end
                    local childKind = type(child)
                    if childKind == "table" or childKind == "function" then
                        gameFunctionSnapshotNodes[#gameFunctionSnapshotNodes + 1] = {
                            fn=value, index=index, original=child, label=label .. ".<upvalue:" .. name .. ">"
                        }
                        if childKind ~= "table" or not protected[child] then capture(child, label, depth + 1) end
                    end
                    index = index + 1
                end
                return
            end
            if kind ~= "table" then
                if kind == "nil" or kind == "string" or kind == "number" or kind == "boolean" then
                    return
                end
                fail("execution_unsupported_value", path)
            end
            if gameSnapshotPaths[value] then return end
            gameSnapshotPaths[value] = path
            local values = {}
            local mt = debug.getmetatable(value)
            gameSnapshotSerial = gameSnapshotSerial + 1
            gameSnapshotSources[gameSnapshotSerial] = value
            local snapshotNode = {slot=gameSnapshotSerial, values=values, metatable=mt, label=path, count=0, tableValues=false}
            if mt ~= nil then capture(mt, path .. ".<metatable>", depth + 1) end
            for key, child in next, value do
                local keyType = type(key)
                if keyType ~= "string" and keyType ~= "number" and keyType ~= "boolean" then
                    fail("execution_unsupported_value", path)
                end
                values[key] = child
                snapshotNode.count = snapshotNode.count + 1
                if type(child) == "table" then
                    snapshotNode.tableValues = true
                    capture(child, gameChildPath(path, key), depth + 1)
                elseif type(child) == "function" then
                    capture(child, gameChildPath(path, key), depth + 1)
                elseif type(child) ~= "string" and type(child) ~= "number" and type(child) ~= "boolean" then
                    fail("execution_unsupported_value", gameChildPath(path, key))
                end
            end
            local list = snapshotNode.tableValues and gameIdentitySnapshotNodes or gameScalarSnapshotNodes
            list[#list + 1] = snapshotNode
        end; registerInternalFunction(capture)
        capture(source, label, 0)
        if getCurrent then
            gameSnapshotRoots[#gameSnapshotRoots + 1] = {
                source=source, label=label, owner=owner, getCurrent=getCurrent
            }
        end
    end; registerInternalFunction(registerGameSnapshot)
    copyGameModuleValue = registerInternalFunction(function(value, owner, label, isRoot, depth, strictExportRoot)
        if nodes[value] then unsupported() end
        if not activeGameModule and type(value) == "table" and not (isRoot and strictExportRoot) then
            checkAbsentGameTaint(value)
        end
        if gameProxyRecords[value] then return value end
        local kind = type(value)
        if kind == "function" then
            if not activeGameModule and not gameSnapshotFunctions[value] then registerGameSnapshot(value, label, owner) end
            return wrapGameFunction(value, owner, label)
        end
        if kind ~= "table" then
            if kind == "nil" or kind == "string" or kind == "number" or kind == "boolean" then return value end
            fail("execution_unsupported_value", label)
        end
        -- Function results can expose game-owned tables that are not reachable
        -- from an exported root. Each such source is captured once as well.
        if isRoot and not strictExportRoot then registerGameSnapshot(value, label, owner) end
        local proxy = gameProxies[value]
        local record = proxy and gameProxyRecords[proxy]
        if not proxy then
            record = {source=value, owner=owner, label=label}
            proxy = setmetatable({}, {__metatable=false,
                __index=registerInternalFunction(function(_, key)
                    checkProxyArguments(key)
                    local child = rawget(record.source, key)
                    if type(child) ~= "function" or not isCallTimePure(child, record.owner) then
                        checkAbsentGameTaint(record.source)
                    end
                    if child == nil and record.strictName then
                        local keyType = type(key)
                        local member = keyType == "string" and key or
                            (keyType == "number" and string.format("%.17g", key) or
                                (keyType == "boolean" and (key and "true" or "false") or keyType))
                        fail("execution_game_missing_member", record.strictName .. "." .. member)
                    end
                    return proxyMember(record, key, child)
                end),
                __newindex=registerInternalFunction(function(_, key, value)
                    checkProxyArguments(key, value)
                    fail("execution_game_data_mutated", gameChildPath(record.label, key))
                end)})
            gameProxies[value], gameProxyRecords[proxy], protected[proxy] = proxy, record, true
        end
        if isRoot and strictExportRoot then
            record.strictName = record.strictName or getStrictMissingExport(owner, label)
        end
        return proxy
    end)
    local function copyGameModuleArgument(value, copied, active, depth, gameData, baselines)
        depth = depth or 0
        if nodes[value] then fail("execution_symbol_to_game_function") end
        local proxy = gameProxyRecords[value]
        if proxy then
            checkAbsentGameTaint(proxy.source)
            value, gameData = proxy.source, proxy.label
        end
        local kind = type(value)
        if kind == "function" then fail("execution_game_callback_rejected") end
        if kind == "nil" or kind == "boolean" or kind == "number" or kind == "string" then return value end
        if kind ~= "table" or (not gameData and getmetatable(value) ~= nil) or depth > 64 then
            fail("execution_game_callback_rejected")
        end
        if active[value] then fail("execution_game_callback_rejected") end
        if copied[value] then
            if gameData then gameArgumentProxyCopies[copied[value]] = gameData end
            return copied[value]
        end
        local result = {}
        copied[value] = result
        if gameData then gameArgumentProxyCopies[result] = gameData end
        active[value] = true
        for key, child in next, value do
            if nodes[key] then fail("execution_symbol_to_game_function") end
            local keyType = type(key)
            if keyType == "function" then fail("execution_game_callback_rejected") end
            if keyType ~= "string" and keyType ~= "number" and keyType ~= "boolean" then
                fail("execution_game_callback_rejected")
            end
            result[key] = copyGameModuleArgument(child, copied, active, depth + 1, gameData, baselines)
        end
        active[value] = nil
        -- Proxied game tables are copied too. A game-side write to any such
        -- copy would otherwise go unrecorded, like a guest-owned write.
        local baseline = {}
        for key, child in next, result do baseline[key] = child end
        baselines[result] = baseline
        return result
    end; registerInternalFunction(copyGameModuleArgument)
    local gameCallsUntilCollection = 64
    local pureColorFunctions
    local function matchesCallTimePure(fn, owner)
        local rules = pureRules[owner]
        if not rules then return false end
        if rules["Color.<list-member>"] then
            if not pureColorFunctions then
                local colors = gameGlobals.Color
                local names = type(colors) == "table" and rawget(colors, "list") or nil
                -- Other preloads can perform listed-function lookups before
                -- Color exists, or while its defining module is still loading.
                if type(names) ~= "table" then return false end
                local candidates = setmetatable({}, {__mode="k"})
                for _, name in ipairs(names) do
                    if type(name) == "string" then
                        local candidate = rawget(colors, name)
                        if type(candidate) == "function" then candidates[candidate] = true end
                    end
                end
                if gameModuleLoading[owner] then return candidates[fn] == true end
                pureColorFunctions = candidates
            end
            return pureColorFunctions[fn] == true
        end
        if rules["InputUtils.apply_color_to_input_text"] then
            local exports = gameModuleCache[owner]
            return type(exports) == "table" and rawequal(rawget(exports, "apply_color_to_input_text"), fn)
        end
        for _, member in ipairs({"split", "trim"}) do
            local extension = gameStringExtensions[member]
            if rules["string." .. member] and extension and extension.owner == owner and rawequal(extension.fn, fn) then
                return true
            end
        end
        return false
    end; registerInternalFunction(matchesCallTimePure)
    isCallTimePure = registerInternalFunction(function(fn, owner)
        if type(fn) ~= "function" then return false end
        while gameWrapperTargets[fn] do fn = gameWrapperTargets[fn] end
        if matchesCallTimePure(fn, owner) then return true end
        local originalOwner = gameFunctionOwners[fn]
        if originalOwner ~= owner and matchesCallTimePure(fn, originalOwner) then return true end
        -- A listed function can be re-exported or written by another module.
        -- Matching uses the original function identity, not the last writer's path.
        for path in pairs(pureRules) do
            if path ~= owner and path ~= originalOwner and matchesCallTimePure(fn, path) then return true end
        end
        return false
    end)
    local function checkTaintedRead(value, owner, reader)
        local fn = type(value) == "function" and value or nil
        if fn and isCallTimePure(fn, owner) then return end
        reader = reader or currentReadModule()
        if reader and gameModuleLoading[reader] then
            recordGameModuleDependency(owner, reader)
        end
        while fn and gameWrapperTargets[fn] do fn = gameWrapperTargets[fn] end
        local dependency = anyGameTaint and (gameModuleTaint[owner] or (fn and gameTaintedExportFunctions[fn])) or nil
        if dependency then
            if reader and gameModuleLoading[reader] then
                taintGameModule(reader, dependency)
            else
                fail("execution_absent_engine_global", dependency)
            end
        elseif owner and (not reader or not gameModuleLoading[reader]) then
            -- The writer can itself become tainted later through a nested load.
            gameModulePostLoadReads[owner] = true
        end
    end; registerInternalFunction(checkTaintedRead)
    wrapGameFunction = registerInternalFunction(function(fn, owner, label)
        -- Game-to-game reads may already hold the canonical wrapper.
        if gameWrapperTargets[fn] then return fn end
        local wrapped = gameFunctionWrappers[fn]
        if wrapped then return wrapped end
        inheritGuestOwner(fn)
        wrapped = registerInternalFunction(function(...)
            -- The reader is restored even when LuaJIT discarded a guest frame.
            local previousGuestModule, previousGuestFunction = lastGuestModule, lastGuestFunction
            local args = pack(...)
            local previousGameModule = activeGameModule
            if previousGameModule then
                local reader = currentReadModule()
                if anyGameTaint then
                    local dependency = (not isCallTimePure(fn, owner) and
                        (gameModuleTaint[owner] or gameTaintedExportFunctions[fn])) or
                        findAbsentDependency(fn, {}, 0)
                    if dependency then
                        if reader and gameModuleLoading[reader] then
                            taintGameModule(reader, dependency)
                        else
                            fail("execution_absent_engine_global", dependency)
                        end
                    end
                end
                activeGameModule = owner
                local result = pack(pcall(fn, unpackValues(args, 1, args.n)))
                lastGuestModule, lastGuestFunction = previousGuestModule, previousGuestFunction
                activeGameModule = previousGameModule
                if not result[1] then fail("execution_game_error", owner) end
                return unpackValues(result, 2, result.n)
            end
            gameCallsUntilCollection = gameCallsUntilCollection - 1
            if gameCallsUntilCollection == 0 then
                collectgarbage("collect")
                gameCallsUntilCollection = 64
            end
            local copiedArgs = {n=args.n}
            local copied, active, baselines = {}, {}, {}
            for index = 1, args.n do copiedArgs[index] = copyGameModuleArgument(args[index], copied, active, 0, false, baselines) end
            local pure = isCallTimePure(fn, owner)
            local exportedTaint = gameModuleTaint[owner] or gameTaintedExportFunctions[fn]
            if not pure and exportedTaint then
                fail("execution_absent_engine_global", exportedTaint)
            end
            if pure and verifyPureCalls then
                verificationEvidence.pureCalls = verificationEvidence.pureCalls + 1
                verifyingPureCall = true
            end
            if anyGameTaint and (not pure or verifyPureCalls) then
                local dependency = findAbsentDependency(fn, {}, 0)
                if dependency then fail("execution_absent_engine_global", dependency) end
            end
            if not pure or verifyPureCalls then assertGameSnapshotsIntact() end
            activeGameModule = owner
            if not pure or verifyPureCalls then setGameCallHook(true) end
            local result = pack(pcall(fn, unpackValues(copiedArgs, 1, copiedArgs.n)))
            lastGuestModule, lastGuestFunction = previousGuestModule, previousGuestFunction
            if not pure or verifyPureCalls then setGameCallHook(false) end
            activeGameModule = previousGameModule
            if not pure or verifyPureCalls then assertGameSnapshotsIntact() end
            if pure and verifyPureCalls then verifyingPureCall = false end
            -- Aliases, returned arguments, and newly inserted nested tables make
            -- a general copy-back unsound, so any changed copied argument is a blocker.
            for argument, baseline in next, baselines do
                if getmetatable(argument) ~= nil then fail("execution_game_argument_mutated", label or owner) end
                for key, value in next, baseline do
                    if not rawequal(rawget(argument, key), value) then
                        fail("execution_game_argument_mutated", label or owner)
                    end
                end
                for key, value in next, argument do
                    if not rawequal(rawget(baseline, key), value) then
                        fail("execution_game_argument_mutated", label or owner)
                    end
                end
            end
            if not result[1] then fail("execution_game_error", owner) end
            local output = {n=result.n - 1}
            for index = 2, result.n do
                output[index - 1] = copyGameModuleValue(result[index], owner, owner, true, 0, false)
            end
            return unpackValues(output, 1, output.n)
        end)
        gameWrapperTargets[wrapped] = fn
        gameFunctionWrappers[fn] = wrapped
        return wrapped
    end)
    local getSnapshotMetatable, getSnapshotUpvalue = debug.getmetatable, debug.getupvalue
    assertGameSnapshotsIntact = registerInternalFunction(function()
        for index = 1, #gameSnapshotRoots do
            local root = gameSnapshotRoots[index]
            if not rawequal(root.source, root.getCurrent()) then
                fail("execution_game_data_mutated", root.label)
            end
        end
        for index = 1, #gameFunctionSnapshotNodes do
            local node = gameFunctionSnapshotNodes[index]
            local name, value = getSnapshotUpvalue(node.fn, node.index)
            if name == nil or not rawequal(value, node.original) then
                fail("execution_game_data_mutated", node.label)
            end
        end
        local index = 1
        while index <= #gameScalarSnapshotNodes do
            local node = gameScalarSnapshotNodes[index]
            local source, values = gameSnapshotSources[node.slot], node.values
            if source == nil then
                gameScalarSnapshotNodes[index] = gameScalarSnapshotNodes[#gameScalarSnapshotNodes]
                gameScalarSnapshotNodes[#gameScalarSnapshotNodes] = nil
            else
            if not rawequal(node.metatable, getSnapshotMetatable(source)) then
                fail("execution_game_data_mutated", node.label .. ".<metatable>")
            end
            local count = 0
            for key, value in next, source do
                if value ~= values[key] then
                    fail("execution_game_data_mutated", gameChildPath(node.label, key))
                end
                count = count + 1
            end
            if count ~= node.count then
                for key in next, values do
                    if rawget(source, key) == nil then
                        fail("execution_game_data_mutated", gameChildPath(node.label, key))
                    end
                end
                fail("execution_game_data_mutated", node.label)
            end
            index = index + 1
            end
        end
        index = 1
        while index <= #gameIdentitySnapshotNodes do
            local node = gameIdentitySnapshotNodes[index]
            local source, values = gameSnapshotSources[node.slot], node.values
            if source == nil then
                gameIdentitySnapshotNodes[index] = gameIdentitySnapshotNodes[#gameIdentitySnapshotNodes]
                gameIdentitySnapshotNodes[#gameIdentitySnapshotNodes] = nil
            else
            if not rawequal(node.metatable, getSnapshotMetatable(source)) then
                fail("execution_game_data_mutated", node.label .. ".<metatable>")
            end
            local count = 0
            for key, value in next, source do
                if not rawequal(value, values[key]) then
                    fail("execution_game_data_mutated", gameChildPath(node.label, key))
                end
                count = count + 1
            end
            if count ~= node.count then
                for key in next, values do
                    if rawget(source, key) == nil then
                        fail("execution_game_data_mutated", gameChildPath(node.label, key))
                    end
                end
                fail("execution_game_data_mutated", node.label)
            end
            index = index + 1
            end
        end
    end)
    -- Protect primitive string method lookup, which bypasses env.string.
    string.dump = nil
    local safeStringValues = {}
    local rawGmatch = string.gmatch
    -- string.format with a symbolic argument: only a plain-string format whose
    -- directives are exactly %s (one per argument) and %%, with string, symbolic
    -- or integer arguments. %s of a string is the string itself and of an integer
    -- its tostring, so the result is the same concatenation as with real strings.
    local function symbolicFormat(fmt, ...)
        local count = select("#", ...)
        if type(fmt) ~= "string" or nodes[fmt] then unsupported() end
        local pieces, literal, position, used = {}, {}, 1, 0
        while position <= #fmt do
            local c = string.sub(fmt, position, position)
            if c ~= "%" then
                literal[#literal + 1] = c
                position = position + 1
            else
                local d = string.sub(fmt, position + 1, position + 1)
                if d == "%" then
                    literal[#literal + 1] = "%"
                elseif d == "s" then
                    used = used + 1
                    if used > count then unsupported() end
                    local arg = select(used, ...)
                    if nodes[arg] then
                        if #literal > 0 then pieces[#pieces + 1] = table.concat(literal); literal = {} end
                        pieces[#pieces + 1] = arg
                    elseif type(arg) == "string" then
                        literal[#literal + 1] = arg
                    else
                        if type(arg) ~= "number" or arg % 1 ~= 0 or arg ~= arg or arg >= 2^53 or arg <= -2^53 then unsupported() end
                        literal[#literal + 1] = tostring(arg)
                    end
                else
                    unsupported()
                end
                position = position + 2
            end
        end
        if used ~= count then unsupported() end
        if #literal > 0 then pieces[#pieces + 1] = table.concat(literal) end
        if #pieces == 0 then return "" end
        local result = pieces[#pieces]
        for i = #pieces - 1, 1, -1 do result = pieces[i] .. result end
        return result
    end; registerInternalFunction(symbolicFormat)
    for k, fn in pairs(string) do
        safeStringValues[k] = registerInternalFunction(function(...)
            checkProxyArguments(...)
            if k == "format" then
                for i = 2, select("#", ...) do
                    if nodes[select(i, ...)] then return symbolicFormat(...) end
                end
            end
            if k == "sub" and select("#", ...) == 3 and gameTexts[(...)] and select(2, ...) == 1 and select(3, ...) == 1 then
                -- First character of a game text: only comparable with "<" (never equal).
                local first = node({kind="first_char"})
                gameTextFirstChars[first] = gameTexts[(...)]
                return first
            end
            for i = 1, select("#", ...) do
                if nodes[select(i, ...)] then unsupported() end
            end
            if fn == rawGmatch then
                local step = fn(...)
                return registerInternalFunction(function(...)
                    checkProxyArguments(...)
                    return step(...)
                end)
            end
            if activeGameModule and k == "len" then
                local result = pack(fn(...))
                restoreGuestCallerAfterBuiltin()
                return unpackValues(result, 1, result.n)
            end
            return fn(...)
        end)
    end
    local safeString = setmetatable({}, { __metatable=false,
        __index=registerInternalFunction(function(_, k)
            checkProxyArguments(k)
            if activeGameModule and stringExtensionAllow[k] then
                local extension = gameStringExtensions[k]
                if extension then
                    checkTaintedRead(extension.fn, extension.owner)
                    return wrapGameFunction(extension.fn, extension.owner, "string." .. tostring(k))
                end
            end
            if not activeGameModule and stringExtensionExportAllow[k] then
                local extension = gameStringExtensions[k]
                if not gameEnabled or not extension then
                    fail("execution_game_source_unavailable", exportSourcePaths["string." .. tostring(k)])
                end
                checkTaintedRead(extension.fn, extension.owner)
                return wrapGameFunction(extension.fn, extension.owner, "string." .. tostring(k))
            end
            if safeStringValues[k] then return safeStringValues[k] end
            fail("execution_unsupported_call", "string." .. tostring(k))
        end),
        __newindex=registerInternalFunction(function(_, k, v)
            checkProxyArguments(k, v)
            if activeGameModule and stringExtensionAllow[k] then
                if not gameModuleLoading[activeGameModule] then
                    fail("execution_game_data_mutated", "string." .. tostring(k))
                end
                if type(v) ~= "function" then fail("execution_global_write", "string." .. tostring(k)) end
                gameStringExtensions[k] = { fn=v, owner=activeGameModule }
                return
            end
            fail("execution_global_write", "string." .. tostring(k))
        end) })
    getmetatable("").__index = safeString
    bindings.string = safeString
    local safeMathValues = {}
    for k,v in pairs(math) do
        if k ~= "random" and k ~= "randomseed" then
            safeMathValues[k] = type(v) == "function" and registerInternalFunction(function(...)
                checkProxyArguments(...)
                if activeGameModule and (k == "deg" or k == "rad") then
                    local result = pack(v(...))
                    restoreGuestCallerAfterBuiltin()
                    return unpackValues(result, 1, result.n)
                end
                return v(...)
            end) or v
        end
    end
    bindings.math = setmetatable({}, { __metatable=false,
        __index=registerInternalFunction(function(_, k)
            checkProxyArguments(k)
            if safeMathValues[k] ~= nil then return safeMathValues[k] end
            fail("execution_unsupported_call", "math." .. tostring(k))
        end),
        __newindex=registerInternalFunction(function(_, k, v)
            checkProxyArguments(k, v)
            fail("execution_global_write", "math." .. tostring(k))
        end) })
    local safeTableValues = {}
    local mutators = {insert=true, remove=true, move=true, sort=true, clear=true, setn=true}
    local proxyCopyMutators = {remove=true, move=true}
    local bytecodeTableBuiltins = {foreach=true, foreachi=true, getn=true, move=true, remove=true}
    for k,v in pairs(table) do
        local original = guarded("table." .. k, registerInternalFunction(function(...)
            if not audit or not mutators[k] then return v(...) end
            local t = k == "move" and select(5, ...) or select(1, ...)
            if not recorded[t] then return v(...) end
            local argc = select("#", ...)
            if k == "insert" and (argc == 2 or (argc == 3 and select(2, ...) == #t + 1)) then
                local index = #t + 1
                local value = select(argc, ...)
                if recorded[t][index] and not same(rawget(t, index), value) then
                    local key = tostring(index)
                    if collisions[t] == nil or key < collisions[t] then collisions[t] = key end
                end
                recorded[t][index] = true
            else
                -- Native reordering can write intermediate values. It is fine
                -- for helper tables, but cannot certify a published table.
                unobserved[t] = "table." .. k
            end
            return v(...)
        end))
        safeTableValues[k] = registerInternalFunction(function(...)
            checkProxyArguments(...)
            local target = select(1, ...)
            local destination = k == "move" and (select(5, ...) or target) or target
            if mutators[k] and gameProxyRecords[destination] then
                fail("execution_game_data_mutated", gameProxyRecords[destination].label)
            end
            -- These LuaJIT bytecode mutators can run inside a game call.
            -- A copy originating in a game proxy remains protected at the
            -- write boundary; ordinary argument copies keep their old checks.
            if proxyCopyMutators[k] and gameArgumentProxyCopies[destination] then
                fail("execution_game_data_mutated", gameArgumentProxyCopies[destination])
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
            if activeGameModule and bytecodeTableBuiltins[k] then
                local result = pack(original(...))
                restoreGuestCallerAfterBuiltin()
                return unpackValues(result, 1, result.n)
            end
            return original(...)
        end)
    end
    bindings.table = setmetatable({}, { __metatable=false,
        __index=registerInternalFunction(function(_, k)
            checkProxyArguments(k)
            if safeTableValues[k] ~= nil then return safeTableValues[k] end
            fail("execution_unsupported_call", "table." .. tostring(k))
        end),
        __newindex=registerInternalFunction(function(_, k, v)
            checkProxyArguments(k, v)
            fail("execution_global_write", "table." .. tostring(k))
        end) })
    bindings.Localize = symbolic("Localize")
    for _, proxy in ipairs({mod, bindings.table, bindings.math, safeString}) do protected[proxy] = true end
    -- Main-chunk host globals. Managers exposes only localization:language(),
    -- returning the host-bound locale; Mods exposes only lua.io.open(path, "r")
    -- for a host-verified absent path, which returns nil as the real probe does.
    local hostGlobals = {}
    local function sealedView(label, members)
        local view = setmetatable({}, { __metatable = false,
            __index = registerInternalFunction(function(_, k)
                checkProxyArguments(k)
                if type(k) == "string" and members[k] ~= nil then return members[k] end
                fail("execution_unbound_global", label .. "." .. tostring(k))
            end),
            __newindex = registerInternalFunction(function(_, k, v)
                checkProxyArguments(k, v)
                fail("execution_global_write", label .. "." .. tostring(k))
            end) })
        protected[view] = true
        return view
    end; registerInternalFunction(sealedView)
    if hostLocale or next(gameTextIds) ~= nil then
        local localizationMembers = {}
        local localization = sealedView("Managers.localization", localizationMembers)
        if hostLocale then
            localizationMembers.language = registerInternalFunction(function(receiver, ...)
                checkProxyArguments(receiver, ...)
                if not rawequal(receiver, localization) or select("#", ...) > 0 then
                    fail("execution_unsupported_call", "Managers.localization:language")
                end
                record("Managers.localization:language", "")
                return hostLocale
            end)
        end
        if next(gameTextIds) ~= nil then
            -- The game's own active-language text for a bound game localization ID.
            -- Assumption (documented): the game has an entry for every bound ID, so
            -- the text is non-empty, differs from its ID and does not start with "<".
            localizationMembers.localize = registerInternalFunction(function(receiver, id, ...)
                checkProxyArguments(receiver, id, ...)
                if not rawequal(receiver, localization) or select("#", ...) > 0 or nodes[id] or
                    type(id) ~= "string" or not gameTextIds[id] then
                    fail("execution_unsupported_call", "Managers.localization:localize")
                end
                local text = symbolicCall("Managers.localization:localize", id)
                gameTexts[text] = id
                return text
            end)
        end
        hostGlobals.Managers = sealedView("Managers", { localization = localization })
    end
    if next(hostAbsentFiles) ~= nil then
        local open = registerInternalFunction(function(path, mode, ...)
            checkProxyArguments(path, mode, ...)
            if nodes[path] or type(path) ~= "string" or nodes[mode] or mode ~= "r" or select("#", ...) > 0 then
                fail("execution_unsupported_call", "Mods.lua.io.open")
            end
            if not hostAbsentFiles[path] then fail("execution_unsupported_call", "Mods.lua.io.open:" .. path) end
            record("Mods.lua.io.open", path)
            return nil
        end)
        local ioView = sealedView("Mods.lua.io", { open = open })
        hostGlobals.Mods = sealedView("Mods", { lua = sealedView("Mods.lua", { io = ioView }) })
    end
    bindings.get_mod = registerInternalFunction(function(name, ...)
        checkArgument("get_mod", "string", name, ...)
        if name ~= selfMod then fail("execution_unsupported_call", "get_mod:" .. name) end
        record("get_mod", name)
        return mod
    end)
    local loaded = {}
    local function resolveGameSourcePath(path)
        if path:sub(-4) == ".lua" then return path end
        return path .. ".lua"
    end; registerInternalFunction(resolveGameSourcePath)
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
        local absent = gameModuleTaint[filePath]
        local seen = {}
        local exportedSeen = {}
        if absent then
            markAbsentDependency(exports, absent, seen, 0)
            markTaintedExportFunctions(exports, absent, exportedSeen, 0)
            for value in pairs(gameModuleReads[filePath] or {}) do
                markAbsentDependency(value, absent, seen, 0)
            end
        end
        for name, extension in pairs(gameStringExtensions) do
            if extension.owner == filePath then
                if absent then
                    markAbsentDependency(extension.fn, absent, seen, 0)
                    markTaintedExportFunctions(extension.fn, absent, exportedSeen, 0)
                end
                local member = name
                registerGameSnapshot(extension.fn, "string." .. name, filePath, registerInternalFunction(function()
                    local current = gameStringExtensions[member]
                    return current and current.fn
                end))
            end
        end
        for name, owner in pairs(gameWriteOwners) do
            if owner == filePath then
                local value = gameGlobals[name]
                local getter, label
                if value ~= nil then
                    local globalName = name
                    label = "global." .. name
                    getter = registerInternalFunction(function() return gameGlobals[globalName] end)
                else
                    local stub, member = name:match("^([^.]+)%.(.+)$")
                    local members = stub and stubMemberValues[stub]
                    if members then
                        value, label = members[member], name
                        getter = registerInternalFunction(function() return members[member] end)
                    end
                end
                if value ~= nil then
                    if absent then
                        markAbsentDependency(value, absent, seen, 0)
                        markTaintedExportFunctions(value, absent, exportedSeen, 0)
                    end
                    registerGameSnapshot(value, label, filePath, getter)
                end
            end
        end
        gameModuleCache[filePath] = exports
        gameModuleLoaded[filePath] = true
        registerGameSnapshot(exports, filePath, filePath)
        return exports
    end; registerInternalFunction(loadGameModule)
    bindings.require = registerInternalFunction(function(path, ...)
        checkArgument("require", "string", path, ...)
        if fontDefinitions and not activeGameModule and
            (path == "scripts/managers/ui/ui_fonts_definitions" or path == "scripts/managers/ui/ui_fonts_definitions.lua") then
            -- Only the `fonts` member of the pinned data module is available:
            -- a fresh plain table of font name -> FONT_TYPES value, where
            -- table.enum("serif", "sans_serif") maps each type to its own name.
            record("require", path)
            local cacheKey = "scripts/managers/ui/ui_fonts_definitions"
            if not loaded[cacheKey] then
                local fonts = {}
                for name, kind in pairs(fontDefinitions) do fonts[name] = kind end
                loaded[cacheKey] = setmetatable({}, {__metatable=false,
                    __index=registerInternalFunction(function(_, k)
                        checkProxyArguments(k)
                        if k == "fonts" then return fonts end
                        fail("execution_unsupported_call", "FontDefinitions." .. tostring(k))
                    end),
                    __newindex=registerInternalFunction(function(_, k, v)
                        checkProxyArguments(k, v)
                        fail("execution_global_write", "FontDefinitions." .. tostring(k))
                    end)})
                protected[loaded[cacheKey]] = true
            end
            return loaded[cacheKey]
        end
        local api = modules[path]
        if api then
            record("require", path)
            if not loaded[path] then
                local exports = {}
                for member, name in pairs(api) do exports[member] = symbolic(name) end
                loaded[path] = setmetatable({}, {__metatable=false,
                    __index=registerInternalFunction(function(_, k)
                        checkProxyArguments(k)
                        if exports[k] ~= nil then return exports[k] end
                        fail("execution_unsupported_call", path .. "." .. tostring(k))
                    end),
                    __newindex=registerInternalFunction(function(_, k, v)
                        checkProxyArguments(k, v)
                        fail("execution_global_write", path .. "." .. tostring(k))
                    end)})
                protected[loaded[path]] = true
            end
            return loaded[path]
        end
        local filePath = resolveGameSourcePath(path)
        if allowedGamePaths[filePath] then
            local reader = activeGameModule and currentReadModule() or nil
            local exports = loadGameModule(filePath, path, true)
            if type(exports) ~= "table" then checkTaintedRead(exports, filePath, reader) end
            if reader then
                local dependency = gameModuleTaint[filePath] or (type(exports) == "table" and gameTaintedTables[exports])
                local pure = type(exports) == "function" and isCallTimePure(exports, filePath)
                if pure then dependency = nil end
                if gameModuleLoading[reader] then
                    if not pure then recordGameModuleDependency(filePath, reader) end
                    if type(exports) == "table" or type(exports) == "function" then
                        gameModuleReads[reader] = gameModuleReads[reader] or {}
                        gameModuleReads[reader][exports] = true
                    end
                    if dependency then taintGameModule(reader, dependency) end
                elseif dependency then
                    fail("execution_absent_engine_global", dependency)
                elseif not pure then
                    gameModulePostLoadReads[filePath] = true
                end
                return exports
            end
            return copyGameModuleValue(exports, filePath, filePath, true, 0, true)
        end
        fail("execution_unsupported_require", path)
    end)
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
            if constructor and seen[k] and type(k) == "string" and type(v) == "table" and type(rawget(t, k)) == "table" then
                -- The later table replaces the earlier one, as in the raw run;
                -- the host compares both runs' rows.
                constructorDuplicates[t] = constructorDuplicates[t] or {}
                constructorDuplicates[t][k] = true
            elseif seen[k] and not same(rawget(t, k), v) then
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
                    local key = tostring(k)
                    if collisions[t] == nil or key < collisions[t] then collisions[t] = key end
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
        end; registerInternalFunction(write)
        -- Observation guards inserted by the host's audit pass. A symbolic value has no
        -- game string identity, so it must never decide an equality or select a table slot.
        local function observe(value, where)
            if nodes[value] then fail("execution_symbol_observation_unsupported", where) end
        end; registerInternalFunction(observe)
        -- Documented game-text observations: a game text never equals "" or its own
        -- ID, and its first character never equals "<". Everything else on a
        -- symbolic value stays unsupported.
        local function gameTextEqual(a, b)
            if gameTexts[a] and not nodes[b] and (b == "" or b == gameTexts[a]) then return false end
            if gameTextFirstChars[a] and not nodes[b] and b == "<" then return false end
            return nil
        end; registerInternalFunction(gameTextEqual)
        local function observedEqual(a, b, where)
            local known = gameTextEqual(a, b)
            if known == nil then known = gameTextEqual(b, a) end
            if known ~= nil then return known end
            observe(a, where); observe(b, where)
            return a == b
        end; registerInternalFunction(observedEqual)
        bindings.__localization_eq = registerInternalFunction(function(a, b, where)
            return observedEqual(a, b, where)
        end)
        bindings.__localization_ne = registerInternalFunction(function(a, b, where)
            return not observedEqual(a, b, where)
        end)
        bindings.__localization_key = registerInternalFunction(function(key, where)
            observe(key, where)
            return key
        end)
        bindings.__localization_constructor = registerInternalFunction(function(fields)
            local t = {}
            recorded[t] = {}
            for _, field in ipairs(fields) do write(t, field[1], field[2], true) end
            return t
        end)
        bindings.__localization_writer = registerInternalFunction(function(t)
            -- Audit-mode rewrites every field assignment; MOD fields keep the same rules as raw mode.
            if rawequal(t, mod) then
                return setmetatable({}, { __metatable=false, __newindex=registerInternalFunction(function(_, k, v) writeModField(k, v) end) })
            end
            return setmetatable({}, { __metatable=false, __newindex=registerInternalFunction(function(_, k, v) write(t, k, v) end) })
        end)
    end
    local stubGlobals, blockedStubGlobals, stubViewNames = {}, {}, {}
    for name in pairs(stubGlobalAllow) do
        local members = {}
        stubMemberValues[name] = members
        stubGlobals[name] = setmetatable({}, {__metatable=false,
            __index=registerInternalFunction(function(_, member)
                checkProxyArguments(member)
                if not activeGameModule then fail("execution_unbound_global", name .. "." .. tostring(member)) end
                local value = members[member]
                if value ~= nil then
                    local owner = gameWriteOwners[name .. "." .. tostring(member)] or activeGameModule
                    checkTaintedRead(value, owner)
                    return wrapGameFunction(value, owner)
                end
                fail("execution_unsupported_call", name .. "." .. tostring(member))
            end),
            __newindex=registerInternalFunction(function(_, member, value)
                checkProxyArguments(member, value)
                local path = name .. "." .. tostring(member)
                if activeGameModule and not gameModuleLoading[activeGameModule] then
                    fail("execution_game_data_mutated", path)
                end
                if not activeGameModule or type(member) ~= "string" or not stubMemberWriteAllow[path] or
                    type(value) ~= "function" or members[member] ~= nil then
                    fail("execution_global_write", path)
                end
                recordGameModuleWrite(path, members, member, value)
            end)})
        stubViewNames[stubGlobals[name]] = name
        local blockedView = setmetatable({}, {__metatable=false,
            __index=registerInternalFunction(function(_, member)
                checkProxyArguments(member)
                local path = name .. "." .. tostring(member)
                checkTaintedRead(members[member], gameWriteOwners[path])
                fail("execution_unbound_global", path)
            end),
            __newindex=registerInternalFunction(function(_, member, value)
                checkProxyArguments(member, value)
                fail("execution_global_write", name .. "." .. tostring(member))
            end)})
        blockedStubGlobals[name] = blockedView
        hiddenStubViews[blockedView] = name
        protected[blockedView] = true
    end
    local function moduleSettings(moduleName, value, ...)
        checkProxyArguments(moduleName, value, ...)
        if not activeGameModule or type(moduleName) ~= "string" or type(value) ~= "table" or select("#", ...) ~= 0 then
            fail("execution_unsupported_call", "settings")
        end
        return value
    end; registerInternalFunction(moduleSettings)
    readOnlyGlobalView = setmetatable({}, { __metatable=false,
        __index=registerInternalFunction(function(_, k)
            checkProxyArguments(k)
            if absentEngineGlobalAllow[k] and (not activeGameModule or not gameModuleLoading[activeGameModule]) then
                fail("execution_absent_engine_global", k)
            end
            if not activeGameModule then fail("execution_unbound_global", "_G." .. tostring(k)) end
            return env[k]
        end),
        __newindex=registerInternalFunction(function(_, k, v)
            checkProxyArguments(k, v)
            fail("execution_global_write", "_G." .. tostring(k))
        end) })
    protected[readOnlyGlobalView] = true
    -- Raw writes to protected game data are reported and not performed.
    local function rejectGuestRawset(target, key, ...)
        checkProxyArguments(target, key, ...)
        local record = gameProxyRecords[target]
        if record then fail("execution_game_data_mutated", gameChildPath(record.label, key)) end
        if activeGameModule and not gameModuleLoading[activeGameModule] then
            if target == safeString then fail("execution_game_data_mutated", "string." .. tostring(key)) end
            if target == env or target == readOnlyGlobalView then fail("execution_game_data_mutated", "global." .. tostring(key)) end
            if stubViewNames[target] then fail("execution_game_data_mutated", stubViewNames[target] .. "." .. tostring(key)) end
            if gameSnapshotPaths[target] then fail("execution_game_data_mutated", gameChildPath(gameSnapshotPaths[target], key)) end
        end
        fail("execution_unbound_global", "rawset")
    end; registerInternalFunction(rejectGuestRawset)
    local function loadingRawset(...)
        checkProxyArguments(...)
        local target, key, value = ...
        if not activeGameModule or not gameModuleLoading[activeGameModule] then
            return rejectGuestRawset(target, key)
        end
        if select("#", ...) ~= 3 then fail("execution_unbound_global", "rawset") end
        if target == readOnlyGlobalView and type(key) == "string" and gameGlobalAllow[key] then
            env[key] = value
            return target
        end
        if target == safeString or stubViewNames[target] then
            target[key] = value
            return target
        end
        fail("execution_unbound_global", "rawset")
    end; registerInternalFunction(loadingRawset)
    setmetatable(env, { __metatable=false,
        __index=registerInternalFunction(function(_, k)
            if bindings[k] ~= nil then return bindings[k] end
            if k == "rawset" then
                if activeGameModule and gameModuleLoading[activeGameModule] then return loadingRawset end
                return rejectGuestRawset
            end
            if k == "_G" then
                if not activeGameModule then mainGlobalAccess = true end
                return readOnlyGlobalView
            end
            if stubGlobalAllow[k] then
                if activeGameModule then return stubGlobals[k] end
                mainStubAccess = mainStubAccess or k
                return blockedStubGlobals[k]
            end
            if absentEngineGlobalAllow[k] then
                fail("execution_absent_engine_global", k)
            end
            if activeGameModule and k == "settings" then return moduleSettings end
            if activeGameModule and gameGlobalAllow[k] then
                local value = gameGlobals[k]
                local owner = gameWriteOwners[k]
                checkTaintedRead(value, owner)
                local reader = currentReadModule()
                if reader and gameModuleLoading[reader] then
                    if type(value) == "table" or type(value) == "function" then
                        gameModuleReads[reader] = gameModuleReads[reader] or {}
                        gameModuleReads[reader][value] = true
                        local pure = type(value) == "function" and isCallTimePure(value, owner)
                        local dependency = anyGameTaint and not pure and findAbsentDependency(value, {}, 0) or nil
                        if dependency then taintGameModule(reader, dependency) end
                    end
                else
                    checkAbsentGameTaint(value)
                end
                if type(value) == "function" then return wrapGameFunction(value, owner or activeGameModule) end
                return value
            end
            if not activeGameModule and gameGlobalExportAllow[k] then
                local sourcePath = exportSourcePaths["global." .. tostring(k)]
                local value = gameGlobals[k]
                checkTaintedRead(value, gameWriteOwners[k])
                if not gameEnabled or value == nil then fail("execution_game_source_unavailable", sourcePath) end
                checkAbsentGameTaint(value)
                return copyGameModuleValue(value, gameWriteOwners[k] or sourcePath, "global." .. tostring(k), true, 0, true)
            end
            if not activeGameModule and type(k) == "string" and hostGlobals[k] ~= nil then return hostGlobals[k] end
            fail("execution_unbound_global", k)
        end),
        __newindex=registerInternalFunction(function(_, k, v)
            checkProxyArguments(k, v)
            if activeGameModule and gameGlobalAllow[k] then
                if not gameModuleLoading[activeGameModule] then
                    fail("execution_game_data_mutated", "global." .. tostring(k))
                end
                recordGameModuleWrite(k, gameGlobals, k, v)
                return
            end
            fail("execution_global_write", k)
        end) })
    jit.off()
    -- Empirical runs add full checks around each declared pure call.
    -- The host fails closed (execution_invalid_binding) if this test-only mode reaches a workset proof or output revalidation.
    local remaining = verifyPureCalls and 50000 or 5000
    local function executionHook(event)
        if event == "line" then return end
        if event == "count" then
            remaining = remaining - 1
            if remaining <= 0 then budget() end
            return
        end
        local current = debug.getinfo(2, "Sf")
        if current and (current.what == "Lua" or (current.what == "main" and
            (gameFunctionOwners[current.func] or mainFunctions[current.func]))) and not trustedBuiltins[current.func] then
            if event == "call" and not driverInternalFunctions[current.func] then
                lastGuestModule = inheritGuestOwner(current.func)
                lastGuestFunction = current.func
            elseif (event == "return" or event == "tail return") and
                (not driverInternalFunctions[current.func] or current.func == bindings.require or current.func == bindings.rawget) then
                local level = 3
                lastGuestModule = nil
                lastGuestFunction = nil
                while true do
                    local caller = debug.getinfo(level, "Sf")
                    if not caller then break end
                    if (caller.what == "Lua" or (caller.what == "main" and
                        (gameFunctionOwners[caller.func] or mainFunctions[caller.func]))) and
                        not driverInternalFunctions[caller.func] and not trustedBuiltins[caller.func] then
                        lastGuestModule = inheritGuestOwner(caller.func)
                        lastGuestFunction = caller.func
                        break
                    end
                    level = level + 1
                end
            elseif event == "return" or event == "tail return" then
                -- A tail-returned metamethod can discard the guest frame
                -- without a separate guest return event in LuaJIT.
                local caller = debug.getinfo(3, "Sf")
                if caller and (caller.what == "Lua" or (caller.what == "main" and
                    (gameFunctionOwners[caller.func] or mainFunctions[caller.func]))) and
                    not driverInternalFunctions[caller.func] and not trustedBuiltins[caller.func] then
                    lastGuestModule = inheritGuestOwner(caller.func)
                    lastGuestFunction = caller.func
                end
            end
        end
        if not traceGameCalls then return end
        local info = current
        if not info or info.what ~= "Lua" or driverInternalFunctions[info.func] then return end
        if event == "call" and gameCallDepth > 0 and anyGameTaint then
            local owner = gameFunctionOwners[info.func]
            local dependency = owner and (gameModuleTaint[owner] or gameTaintedExportFunctions[info.func])
            if dependency and not gameModuleLoading[owner] and not isCallTimePure(info.func, owner) then
                fail("execution_absent_engine_global", dependency)
            end
        end
        local pure = false
        if verifyPureCalls then
            for path in pairs(pureRules) do
                if isCallTimePure(info.func, path) then pure = true; break end
            end
        end
        if event == "call" then
            if gameCallDepth > 0 and pure and verifyPureCalls then
                gameCallPreviousPure[gameCallDepth + 1] = verifyingPureCall and 1 or -1
                verifyingPureCall = true
                verificationEvidence.pureCalls = verificationEvidence.pureCalls + 1
            end
            if gameCallDepth > 0 then assertGameSnapshotsIntact() end
            gameCallDepth = gameCallDepth + 1
        elseif event == "return" or event == "tail return" then
            if gameCallDepth > 1 then assertGameSnapshotsIntact() end
            local previousPure = gameCallPreviousPure[gameCallDepth]
            if previousPure then
                verifyingPureCall = previousPure == 1
                gameCallPreviousPure[gameCallDepth] = nil
            end
            if gameCallDepth > 0 then gameCallDepth = gameCallDepth - 1 end
        end
    end; registerInternalFunction(executionHook)
    setGameCallHook = registerInternalFunction(function(enabled)
        gameCallDepth = 0
        traceGameCalls = enabled
    end)
    -- LuaJIT with a nonzero count omits return events unless line tracing is
    -- enabled as well. Line events are skipped; the count budget still applies.
    debug.sethook(executionHook, "crl", 10000)
    if gameEnabled then
        for _, path in ipairs(preloadPaths) do loadGameModule(path, path, false) end
        for name in pairs(gameGlobalExportAllow) do
            local value = gameGlobals[name]
            local globalName = name
            if value ~= nil then
                registerGameSnapshot(value, "global." .. name, gameWriteOwners[name], registerInternalFunction(function() return gameGlobals[globalName] end))
            end
        end
    end
    local mainOutput = execute(source)
    if mainGlobalAccess then fail("execution_unbound_global", "_G") end
    if mainStubAccess then fail("execution_unbound_global", mainStubAccess) end
    assertGameSnapshotsIntact()
    collect(mainOutput, "return/", units, constructionUnits, 0)
    local generatedPaths = sorted(generatedKeyWrites)
    local generatedJson = {}
    for _, path in ipairs(generatedPaths) do generatedJson[#generatedJson + 1] = quote(path) end
    -- Calls are a sorted multiset: a loop over pairs() records them in hash
    -- order, which varies between processes; rows still must match exactly.
    table.sort(calls)
    local result = '{"calls":[' .. table.concat(calls, ",") .. '],"constructionGlobalStrings":' .. object(constructionGlobals) ..
        ',"constructionUnits":' .. object(constructionUnits) .. ',"constructorDuplicates":[' .. quotedSorted(constructorDuplicatePaths) ..
        '],"gameSource":{"commit":' .. quote(gameSourceCommit) .. ',"files":[' ..
        table.concat(loadedGameFiles, ",") .. ']},"generatedKeyWrites":[' .. table.concat(generatedJson, ",") .. '],"globalStrings":' .. object(globals) ..
        ',"loadedSideloads":[' .. table.concat(loadedSideloads, ",") .. '],"settingReads":[' .. quotedSorted(settingReads) .. '],"symbolCount":' .. tostring(symbolCount) ..
        ',"units":' .. object(units) .. '}'
    if verifyPureCalls then
        result = result:sub(1, -2) .. ',"selfTestEvidence":' .. evidenceJson() .. '}'
    end
    if #result > limit then budget() end
    return result
end; registerInternalFunction(run)
local ok, result = pcall(run)
debug.sethook()
if violation or not ok then
    violation = violation or {code="execution_unsupported_value", key=""}
    io.write('{"code":', quote(violation.code), ',"key":', quote(violation.key))
    if verificationEvidence then io.write(',"selfTestEvidence":', evidenceJson()) end
    io.write('}')
    os.exit(2)
end
io.write(result)
