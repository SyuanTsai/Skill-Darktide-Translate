-- Synthetic test dependency. This models the pure string-composition API shape.
local InputUtils = {}
local calls = 0
InputUtils.apply_color_to_input_text = function(text, color)
    calls = calls + 1
    return "[" .. calls .. "]" .. text
end
return InputUtils
