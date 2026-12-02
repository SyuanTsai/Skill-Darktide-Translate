-- Synthetic propagation of data from a module that read an absent device.
local provider = require("scripts/testmods/fix8b_absent")
local copied = {nested = provider.devices}
return {data = copied, read = function() return copied.nested.keyboard end}
