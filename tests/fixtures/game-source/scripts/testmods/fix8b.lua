-- Synthetic test module; this file contains no game-source code.
require("scripts/foundation/utilities/error")
return {
    split = function()
        local items = string.split("a|b", "|")
        local count = #items
        items[2] = "changed"
        return tostring(count) .. ":" .. items[1] .. ":" .. items[2]
    end,
    split_table = function() return string.split("a|b", "|") end,
    callback = function() return type(fassert(function() end)) end,
    fill = function(info) info.main = "keyboard_a"; return info end,
    read_missing_stub = function() return Application.user_setting and "present" or "absent" end,
    call_missing_stub = function() return Application.user_setting() end,
}
