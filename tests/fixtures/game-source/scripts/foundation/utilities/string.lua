-- Synthetic test dependency. This models only the API shape consumed by tests.
string.split = function(value, separator)
    local output = {}
    local start = 1
    while true do
        local first, last = value:find(separator, start, true)
        if not first then
            output[#output + 1] = value:sub(start)
            break
        end
        output[#output + 1] = value:sub(start, first - 1)
        start = last + 1
    end
    return output
end

string.trim = function(value)
    return (value:gsub("^%s*(.-)%s*$", "%1"))
end

string.pad_right = function(value)
    return value .. " "
end

return {}
