-- Synthetic module for post-load freezing and native table-observation tests.
require("scripts/foundation/utilities/error")

local state = {"first", "second", alpha = 1, beta = 2}
local stateMeta = {tag = "original"}
setmetatable(state, stateMeta)
local suite = {state = state}

suite.observe = function()
    local pairsOrder, nextOrder, ipairsOrder = "", "", ""
    for key, value in pairs(state) do pairsOrder = pairsOrder .. tostring(key) .. ":" .. tostring(value) .. ";" end
    local key, value = next(state)
    while key ~= nil do
        nextOrder = nextOrder .. tostring(key) .. ":" .. tostring(value) .. ";"
        key, value = next(state, key)
    end
    for index, item in ipairs(state) do ipairsOrder = ipairsOrder .. index .. ":" .. item .. ";" end
    return pairsOrder .. "|" .. nextOrder .. "|" .. ipairsOrder .. "|" .. #state .. "|" ..
        rawget(state, 1) .. "|" .. tostring(state == suite.state) .. "|" .. tostring(rawequal(state, suite.state))
end
suite.before = suite.observe()
suite.restore = function() state.alpha = 9; state.alpha = 1 end
suite.set = function(value) state.alpha = value end
suite.peek = function() return state.alpha end
suite.peek_after_set = function()
    state.alpha = 9
    local observed = suite.peek()
    state.alpha = 1
    return observed
end
suite.same_value = function() state.alpha = 1 end
suite.new_key = function() state.extra = true; state.extra = nil end
suite.add_key = function() state.extra = true end
suite.remove_key = function() state.extra = nil end
suite.peek_extra = function() return state.extra end
suite.add_remove_with_call = function()
    state.extra = true
    local observed = suite.peek_extra()
    state.extra = nil
    return observed
end
suite.set_nested = function() state.alpha = 9 end
suite.nested_return_restore = function()
    pcall(suite.set_nested)
    state.alpha = 1
end
suite.raw_set = function() rawset(state, "alpha", 9) end
suite.raw_set_string = function() rawset(string, "split", function() end) end
suite.raw_set_global = function() rawset(_G, "fassert", function() end) end
suite.replace_metatable = function() setmetatable(state, {}) end
suite.change_metatable = function() stateMeta.tag = "changed"; stateMeta.tag = "original" end
suite.change_metatable_persistent = function() stateMeta.tag = "changed" end
suite.replace_string = function() string.split = function() return {} end end
suite.replace_global = function() fassert = function() end end

return suite
