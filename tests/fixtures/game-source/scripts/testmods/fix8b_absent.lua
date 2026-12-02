-- Synthetic load-time dependency on an absent engine global.
local absent = rawget(_G, "Pad1")
local devices = {keyboard={value=absent}}
return {
    late_absent = function() return rawget(_G, "Pad1") end,
    devices = devices,
    read_device = function() return devices.keyboard.value end,
    independent = function() return "safe" end,
}
