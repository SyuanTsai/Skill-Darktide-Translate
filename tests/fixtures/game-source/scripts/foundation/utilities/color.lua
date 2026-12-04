-- Synthetic test dependency. It models a data-only color list and array branch.
require("scripts/foundation/utilities/error")
Color = { list = { "red", "blue" } }
Color.red = function(alpha, as_array)
    if as_array then return { 255, 0, 0, alpha } end
    return Application.create_color()
end
Color.blue = function(alpha, as_array)
    if as_array then return { 0, 0, 255, alpha } end
    return Application.create_color()
end
return Color
