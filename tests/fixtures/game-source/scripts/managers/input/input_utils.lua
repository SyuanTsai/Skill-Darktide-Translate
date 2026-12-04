-- Synthetic test dependency. This models the pure string-composition API shape.
local InputUtils = {}
local calls = 0
InputUtils.sequence = function()
    calls = calls + 1
    return calls
end
InputUtils.apply_color_to_input_text = function(text, color)
    return "[1]" .. text
end
return InputUtils
