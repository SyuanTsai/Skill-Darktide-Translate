-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0

-- Visit every reachable standard-library table once, breadth first. Sorting
-- keys makes the shortest path chosen for aliased tables deterministic.
local seen, queue = {[_G] = true}, {{value=_G, path="_G"}}
local index = 1
while queue[index] do
    local item = queue[index]
    index = index + 1
    local keys = {}
    for key in next, item.value do
        local kind = type(key)
        assert(kind == "string" or kind == "number" or kind == "boolean", "unsupported library table key: " .. kind)
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b)
        local ak, bk = type(a), type(b)
        if ak ~= bk then return ak < bk end
        if ak == "boolean" then return not a and b end
        return a < b
    end)
    for _, key in ipairs(keys) do
        local value = rawget(item.value, key)
        local suffix = type(key) == "string" and key or ("[" .. tostring(key) .. "]")
        local path = item.path == "_G" and suffix or item.path .. "." .. suffix
        if type(value) == "function" then
            local info = assert(debug.getinfo(value, "S"))
            if info.what == "Lua" then
                assert(not path:find("[\t\r\n]") and not info.source:find("[\t\r\n]"), "invalid inventory field")
                io.write(path, "\t", item.path, "\t", info.source, "\t", tostring(info.linedefined), "\n")
            end
        elseif type(value) == "table" and not seen[value] then
            seen[value] = true
            queue[#queue + 1] = {value=value, path=path}
        end
    end
end
