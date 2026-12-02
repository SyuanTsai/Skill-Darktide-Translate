-- Synthetic data and functions for exercising the game-data boundary.
local suite = { list = {}, map = { alpha = "A", beta = "B", gamma = "C" }, state = { value = 1 } }
local hidden = { value = 1 }
for i = 1, 600 do suite.list[i] = "item" .. i end
suite.alias = suite.list
suite.get_list = function() return suite.list end
suite.table_key = function() local value = {}; value[{}] = true; return value end
suite.make = function(index) return { index, { index } } end
suite.format = function(name, value)
    local original = value[2][1]
    value[1] = -1
    value[2][1] = -1
    return name .. ":" .. tostring(original)
end
suite.format_readonly = function(name, value)
    return name .. ":" .. tostring(value[2][1])
end
suite.mutate = function() suite.state.value = 2 end
suite.get_hidden = function() return hidden end
suite.mutate_hidden = function() hidden.value = 2 end
suite.rebind_hidden = function() hidden = { value = 1 } end
suite.replace_state = function() suite.state = { value = 1 } end
suite.replace_color = function() Color = { list = { "red", "blue" } } end
suite.order = function()
    local result = {}
    for k, v in pairs(suite.map) do result[#result + 1] = k .. v end
    return table.concat(result, ",")
end
return suite
