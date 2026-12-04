-- Synthetic module that consults an absent device only when called.
return { read = function() return rawget(_G, "Pad1") end }
