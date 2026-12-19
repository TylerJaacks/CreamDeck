--- JSON with explicit arrays and nulls.
---
--- Millennium's bundled cjson cannot tell an empty list from an empty object and
--- turns null into a userdata. The install record and the unlocker configs need
--- both distinctions exact, so this module owns the format:
---   * a decoded array carries a marker, so `[]` stays `[]` when written back;
---   * `json.null` stands for an explicit null (object keys holding null are
---     dropped on decode unless `keep_null` is set).
local M = {}

local ARRAY = {}
ARRAY.__index = ARRAY

M.null = setmetatable({}, { __tostring = function() return "null" end })

--- Mark a table as a JSON array (also when it is empty).
function M.array(value)
    return setmetatable(value or {}, ARRAY)
end

function M.is_array(value)
    return type(value) == "table" and getmetatable(value) == ARRAY
end

local ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function quote(text)
    return '"' .. text:gsub('[%c"\\]', function(character)
        return ESCAPES[character] or string.format("\\u%04x", character:byte())
    end) .. '"'
end

local function number(value)
    if value ~= value or value == math.huge or value == -math.huge then
        error("JSON cannot hold " .. tostring(value))
    end
    if value == math.floor(value) and math.abs(value) < 2 ^ 53 then
        return string.format("%d", value)
    end
    return string.format("%.17g", value)
end

local function is_list(value)
    if getmetatable(value) == ARRAY then return true end
    return value[1] ~= nil
end

local function encode(value, indent, depth, seen)
    local kind = type(value)
    if value == nil or value == M.null then return "null" end
    if kind == "boolean" then return value and "true" or "false" end
    if kind == "number" then return number(value) end
    if kind == "string" then return quote(value) end
    if kind ~= "table" then error("JSON cannot hold a " .. kind) end
    if seen[value] then error("JSON cannot hold a cycle") end
    seen[value] = true
    local newline, pad, inner, colon = "", "", "", ":"
    if indent then
        newline = "\n"
        pad = string.rep(" ", indent * depth)
        inner = string.rep(" ", indent * (depth + 1))
        colon = ": "
    end
    local parts = {}
    local open, close
    if is_list(value) then
        open, close = "[", "]"
        for index = 1, #value do
            parts[index] = inner .. encode(value[index], indent, depth + 1, seen)
        end
    else
        open, close = "{", "}"
        local keys = {}
        for key in pairs(value) do
            if type(key) ~= "string" then error("JSON object keys must be strings") end
            keys[#keys + 1] = key
        end
        table.sort(keys)
        for index, key in ipairs(keys) do
            parts[index] = inner .. quote(key) .. colon .. encode(value[key], indent, depth + 1, seen)
        end
    end
    seen[value] = nil
    if #parts == 0 then return open .. close end
    return open .. newline .. table.concat(parts, "," .. newline) .. newline .. pad .. close
end

--- @param value any
--- @param indent? integer spaces per level; compact when omitted
function M.encode(value, indent)
    return encode(value, indent, 0, {})
end

local function utf8(code)
    if code < 0x80 then return string.char(code) end
    if code < 0x800 then
        return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
    end
    if code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

local UNESCAPES = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
local MAX_DEPTH = 200

local function decoder(text, keep_null)
    local position = 1
    local value

    local function fail(message)
        error("Invalid JSON at " .. position .. ": " .. message, 0)
    end

    local function skip()
        position = text:find("[^ \t\r\n]", position) or #text + 1
    end

    local function string_value()
        position = position + 1
        local parts = {}
        while true do
            local stop = text:find('["\\]', position)
            if not stop then fail("unterminated string") end
            parts[#parts + 1] = text:sub(position, stop - 1)
            if text:sub(stop, stop) == '"' then
                position = stop + 1
                return table.concat(parts)
            end
            local escape = text:sub(stop + 1, stop + 1)
            if escape == "u" then
                local code = tonumber(text:sub(stop + 2, stop + 5), 16)
                if not code or #text < stop + 5 then fail("bad unicode escape") end
                position = stop + 6
                if code >= 0xD800 and code < 0xDC00 and text:sub(position, position + 1) == "\\u" then
                    local low = tonumber(text:sub(position + 2, position + 5), 16)
                    if low and low >= 0xDC00 and low < 0xE000 then
                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                        position = position + 6
                    end
                end
                parts[#parts + 1] = utf8(code)
            elseif UNESCAPES[escape] then
                parts[#parts + 1] = UNESCAPES[escape]
                position = stop + 2
            else
                fail("bad escape")
            end
        end
    end

    function value(depth)
        if depth > MAX_DEPTH then fail("nested too deeply") end
        skip()
        local character = text:sub(position, position)
        if character == "{" then
            local object = {}
            position = position + 1
            skip()
            if text:sub(position, position) == "}" then
                position = position + 1
                return object
            end
            while true do
                skip()
                if text:sub(position, position) ~= '"' then fail("expected a key") end
                local key = string_value()
                skip()
                if text:sub(position, position) ~= ":" then fail("expected ':'") end
                position = position + 1
                local item = value(depth + 1)
                if item ~= M.null or keep_null then object[key] = item end
                skip()
                local separator = text:sub(position, position)
                position = position + 1
                if separator == "}" then return object end
                if separator ~= "," then fail("expected ',' or '}'") end
            end
        elseif character == "[" then
            local list = M.array({})
            position = position + 1
            skip()
            if text:sub(position, position) == "]" then
                position = position + 1
                return list
            end
            while true do
                list[#list + 1] = value(depth + 1)
                skip()
                local separator = text:sub(position, position)
                position = position + 1
                if separator == "]" then return list end
                if separator ~= "," then fail("expected ',' or ']'") end
            end
        elseif character == '"' then
            return string_value()
        elseif text:sub(position, position + 3) == "true" then
            position = position + 4
            return true
        elseif text:sub(position, position + 4) == "false" then
            position = position + 5
            return false
        elseif text:sub(position, position + 3) == "null" then
            position = position + 4
            return M.null
        end
        local literal = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", position)
        local parsed = literal and tonumber(literal)
        if not parsed then fail("unexpected character") end
        position = position + #literal
        return parsed
    end

    local result = value(0)
    skip()
    if position <= #text then fail("trailing characters") end
    return result
end

--- Decode `text`; raises a string error when it is not valid JSON.
--- A top-level null decodes to nil.
--- @param keep_null? boolean keep object keys whose value is null, as `json.null`
function M.decode(text, keep_null)
    if type(text) ~= "string" then error("Invalid JSON: not a string", 0) end
    local result = decoder(text, keep_null)
    if result == M.null and not keep_null then return nil end
    return result
end

--- Decode without raising: the value, or nil and the error message.
function M.try_decode(text, keep_null)
    local ok, result = pcall(M.decode, text, keep_null)
    if ok then return result end
    return nil, result
end

return M
