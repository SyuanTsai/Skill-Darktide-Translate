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
    local sideloads = {}
    while true do
        local path = io.read("*l")
        if not path then break end
        sideloads[unhex(path)] = unhex(assert(io.read("*l")))
    end
    local env, calls, globals, units, bindings = {}, {}, {}, {}, {}
    local loadedSideloads, seenSideloads = {}, {}
    local recorded = setmetatable({}, {__mode="k"})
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
    local meta = {__metatable=false}
    for _, op in ipairs({"__tostring","__len","__index","__newindex","__lt","__le","__add",
        "__sub","__mul","__div","__mod","__pow","__unm"}) do meta[op] = unsupported end
    local function node(data)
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
    local function execute(src)
        if src:byte(1) == 27 then fail("execution_bytecode") end
        local f = load(src, "@localization", "t")
        if not f then fail("execution_invalid_source") end
        setfenv(f, env)
        return f()
    end
    local function collect(t, path, dest, depth)
        if depth > 64 then budget() end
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
                if type(v) == "number" then v = string.format("%.17g", v) end
                local key = path .. "." .. k
                if nodes[v] then langs[k] = '{"$sym":' .. encode(v, key, 0) .. '}'
                elseif type(v) == "string" then langs[k] = literal(v, key)
                else fail("execution_unsupported_value", key) end
                account(#langs[k] + #key + 8)
            else
                if type(v) ~= "table" then fail("execution_unsupported_value", path .. k) end
                local sep = (depth == 0 or numeric) and "" or "."
                collect(v, path .. sep .. k, dest, depth + 1)
            end
        end
        if leaf then
            local value = object(langs)
            if dest[path] and dest[path] ~= value then fail("execution_key_collision", path) end
            dest[path] = value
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
            collect(tbl, "global/", globals, 0)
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
    bindings.type = function(v) return nodes[v] and "string" or type(v) end
    -- LuaJIT 5.1 ignores __len on tables. The token pass lowers #x to
    -- this private left operand raised to x (power is right-associative).
    bindings.__localization_length = setmetatable({}, {__pow=function(_, v)
        if nodes[v] then unsupported() end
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
    for _, name in ipairs({"next","rawget","rawequal","unpack","tonumber"}) do
        bindings[name] = guarded(name, _G[name])
    end
    local function iterator(name, factory)
        return guarded(name, function(t)
            local step, state, first = factory(t)
            return guarded(name, step), state, first
        end)
    end
    bindings.pairs = iterator("pairs", pairs)
    bindings.ipairs = iterator("ipairs", ipairs)
    bindings.getmetatable = function(t)
        if type(t) ~= "table" then fail("execution_unsupported_call", "getmetatable:" .. type(t)) end
        return getmetatable(t)
    end
    bindings.setmetatable = function(t, mt)
        if type(t) ~= "table" then
            fail("execution_unsupported_call", "setmetatable:" .. type(t))
        end
        if type(mt) == "table" and rawget(mt, "__mode") ~= nil then
            fail("execution_unsupported_call", "setmetatable:__mode")
        end
        return setmetatable(t, mt)
    end
    bindings.getmetatable = guarded("getmetatable", bindings.getmetatable)
    bindings.setmetatable = guarded("setmetatable", bindings.setmetatable)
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
            if safeStringValues[k] then return safeStringValues[k] end
            fail("execution_unsupported_call", "string." .. tostring(k))
        end,
        __newindex=function(_, k) fail("execution_global_write", "string." .. tostring(k)) end })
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
        safeTableValues[k] = guarded("table." .. k, function(...)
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
    bindings.require = function(path, ...)
        checkArgument("require", "string", path, ...)
        local api = modules[path]
        if not api then fail("execution_unsupported_require", path) end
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
    if audit then
        local function write(t, k, v)
            if type(t) ~= "table" or not recorded[t] or getmetatable(t) ~= nil then
                fail("execution_unsupported_value", "assignment_target")
            end
            local seen = recorded[t]
            if seen[k] and not same(rawget(t, k), v) then collisions[t] = tostring(k) end
            seen[k] = true
            t[k] = v
        end
        bindings.__localization_constructor = function(fields)
            local t = {}
            recorded[t] = {}
            for _, field in ipairs(fields) do write(t, field[1], field[2]) end
            return t
        end
        bindings.__localization_writer = function(t)
            return setmetatable({}, { __metatable=false, __newindex=function(_, k, v) write(t, k, v) end })
        end
    end
    setmetatable(env, { __metatable=false,
        __index=function(_, k)
            if bindings[k] == nil then fail("execution_unbound_global", k) end
            return bindings[k]
        end,
        __newindex=function(_, k) fail("execution_global_write", k) end })
    jit.off()
    local remaining = 5000
    debug.sethook(function()
        remaining = remaining - 1
        if remaining <= 0 then budget() end
    end, "", 10000)
    collect(execute(source), "return/", units, 0)
    local result = '{"calls":[' .. table.concat(calls, ",") .. '],"globalStrings":' .. object(globals) ..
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
