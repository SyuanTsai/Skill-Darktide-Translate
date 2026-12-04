-- SPDX-FileCopyrightText: 2026 SyuanTsai
-- SPDX-License-Identifier: Apache-2.0

-- Group by actual function identity; addresses from tostring are not stable.
local names = {}
for name, value in pairs(string) do
    assert(type(name) == "string" and name:match("^[%a_][%w_]*$"), "unexpected string library name")
    assert(type(value) == "function", "unexpected string library value: " .. name)
    names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs(names) do
    local group = {}
    for _, other in ipairs(names) do
        if string[name] == string[other] then group[#group + 1] = other end
    end
    io.write(name, "\t", table.concat(group, ","), "\n")
end
