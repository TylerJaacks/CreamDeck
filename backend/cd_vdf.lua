--- Minimal parser for Valve's KeyValues (VDF) text format, just enough to read
--- libraryfolders.vdf and appmanifest_*.acf. Not a general-purpose VDF library.
local M = {}

local MAX_DEPTH = 200

local function skip(text, i)
    local n = #text
    while i <= n do
        local c = text:sub(i, i)
        if c == " " or c == "\t" or c == "\r" or c == "\n" then
            i = i + 1
        elseif c == "/" and text:sub(i + 1, i + 1) == "/" then
            i = text:find("[\r\n]", i) or n + 1
        else
            break
        end
    end
    return i
end

local function read_string(text, i)
    local n = #text
    local first = text:sub(i, i)
    if i > n or first == "{" or first == "}" then error("Expected a VDF string", 0) end
    if first == '"' then
        i = i + 1
        local parts = {}
        while true do
            local stop = text:find('["\\]', i)
            if not stop then error("Unterminated VDF string", 0) end
            parts[#parts + 1] = text:sub(i, stop - 1)
            if text:sub(stop, stop) == '"' then return table.concat(parts), stop + 1 end
            if stop + 1 > n then error("Unterminated VDF string", 0) end
            parts[#parts + 1] = text:sub(stop + 1, stop + 1)
            i = stop + 2
        end
    end
    -- Unquoted token (rare in these files, but be lenient).
    local stop = text:find('[ \t\r\n{}"]', i) or n + 1
    return text:sub(i, stop - 1), stop
end

local function parse_object(text, i, depth)
    if depth > MAX_DEPTH then error("VDF nested too deeply", 0) end
    local n = #text
    local object = {}
    while true do
        i = skip(text, i)
        if i > n then error("Unterminated VDF object", 0) end
        if text:sub(i, i) == "}" then return object, i + 1 end
        local key, value
        key, i = read_string(text, i)
        i = skip(text, i)
        if i > n then error("Missing VDF value", 0) end
        if text:sub(i, i) == "{" then
            value, i = parse_object(text, i + 1, depth + 1)
        else
            value, i = read_string(text, i)
        end
        object[key] = value
    end
end

local function parse(text)
    local n = #text
    local result = {}
    local i = skip(text, 1)
    while i <= n do
        local key, value
        key, i = read_string(text, i)
        i = skip(text, i)
        if i <= n and text:sub(i, i) == "{" then
            value, i = parse_object(text, i + 1, 1)
        else
            value, i = read_string(text, i)
        end
        result[key] = value
        i = skip(text, i)
    end
    return result
end

--- Parse a VDF document into { rootKey = {...} }; an empty table on failure.
function M.parse(text)
    local ok, result = pcall(parse, text)
    if ok then return result end
    return {}
end

--- Case-insensitive nested lookup; nil when any step is missing.
function M.get_child(object, ...)
    local current = object
    for _, key in ipairs({ ... }) do
        if type(current) ~= "table" then return nil end
        local wanted, match = key:lower(), nil
        for name, value in pairs(current) do
            if type(name) == "string" and name:lower() == wanted then
                match = value
                break
            end
        end
        current = match
    end
    return current
end

return M
