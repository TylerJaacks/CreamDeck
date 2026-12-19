--- One persistent, redacted log file for everything the plugin logs.
---
--- Every entry goes to Millennium's own logger and to `<data>/logs/creamdeck.log`.
--- The file rotates by size and is never reset on start. Home directories become
--- `~` and secrets are masked before anything reaches the disk, so the file can
--- be exported and attached to a bug report as it is.
local logger = require("logger")
local paths = require("cd_paths")

local M = {}

M.NAME = "creamdeck"
M.MAX_BYTES = 2 * 1024 * 1024
M.BACKUP_COUNT = 4
-- The viewer reads only the newest part of the current file.
M.TAIL_BYTES = 256 * 1024
M.FRONTEND_MESSAGE_LIMIT = 4000
M.USER_TAG = "[user]"

local function insensitive(word)
    return (word:gsub("%a", function(letter)
        return "[" .. letter:lower() .. letter:upper() .. "]"
    end))
end

local SECRET_WORDS = { "key", "token", "secret", "password", "passwd", "authorization", "cookie", "signature" }
local SECRET_PATTERNS = {}
for index, word in ipairs(SECRET_WORDS) do
    SECRET_PATTERNS[index] = "%f[%w_%-]([%w_%-]*" .. insensitive(word) .. ")([\"']?%s*[:=]%s*[\"']?)([^%s\"'&,;%)%}%]]+)"
end
local BEARER_PATTERNS = {
    "%f[%w](" .. insensitive("bearer") .. ")%s+[%w_%.~+/=%-]+",
    "%f[%w](" .. insensitive("basic") .. ")%s+[%w_%.~+/=%-]+",
}

local function plain(text)
    return (text:gsub("%p", "%%%0"))
end

--- Replace home directories with ~ and mask secrets and URL query strings.
function M.redact(text)
    local home = paths.home()
    if #home > 3 then
        text = text:gsub(plain(home), "~")
        text = text:gsub(plain((home:gsub("\\", "/"))), "~")
    end
    text = text:gsub("/var/home/[^/%s'\"]+", "~")
    text = text:gsub("/home/[^/%s'\"]+", "~")
    text = text:gsub("%a:[/\\]+[Uu]sers[/\\]+[^/\\%s'\"]+", "~")
    text = text:gsub("(https?://[^%s?#'\"]+)%?[^%s'\"#]*", "%1?***")
    for _, pattern in ipairs(BEARER_PATTERNS) do text = text:gsub(pattern, "%1 ***") end
    for _, pattern in ipairs(SECRET_PATTERNS) do text = text:gsub(pattern, "%1%2***") end
    return text
end

function M.path()
    return paths.join(paths.log_dir(), M.NAME .. ".log")
end

local function rotate(path)
    local size = paths.size(path)
    if not size or size < M.MAX_BYTES then return end
    for index = M.BACKUP_COUNT - 1, 1, -1 do
        local from = path .. "." .. index
        if paths.is_file(from) then pcall(paths.replace, from, path .. "." .. (index + 1)) end
    end
    pcall(paths.replace, path, path .. ".1")
end

local function write(level, message)
    local text = M.redact(tostring(message))
    pcall(function()
        local path = M.path()
        paths.mkdirs(paths.log_dir())
        rotate(path)
        paths.append(path, os.date("%Y-%m-%d %H:%M:%S") .. " " .. level .. " " .. text .. "\n")
    end)
    return text
end

function M.info(message) logger:info(write("INFO", message)) end
function M.warning(message) logger:warn(write("WARNING", message)) end
function M.error(message) logger:error(write("ERROR", message)) end

--- Record what the frontend saw, tagged so it reads apart from backend entries.
--- A user action the frontend carried out itself keeps its own [user] tag.
function M.frontend(level, message)
    local record = level == "error" and M.error or level == "warning" and M.warning or M.info
    local text = tostring(message):sub(1, M.FRONTEND_MESSAGE_LIMIT)
    if text:sub(1, #M.USER_TAG + 1) == M.USER_TAG .. " " then
        record(text)
    else
        record("[frontend] " .. text)
    end
end

-- The reason of a result that reports failure without raising, else nil.
local function failure(result)
    if type(result) == "table" and (result.ok == false or result.success == false) then
        return tostring(result.message or result.error or "no reason given")
    end
    return nil
end

--- Run an RPC that a user action starts: the log gets one line saying what the
--- user did and how it ended. `describe` returns the action in plain words.
--- Reads and polls are not user actions and stay out of the log.
function M.user_action(describe, run)
    local described, action = pcall(describe)
    if not described then action = "action" end
    local ok, result = xpcall(run, debug.traceback)
    if not ok then
        M.error(M.USER_TAG .. " " .. action .. ": failed: " .. tostring(result))
        error(result, 0)
    end
    local reason = failure(result)
    if reason == nil then
        M.info(M.USER_TAG .. " " .. action .. ": done")
    else
        M.warning(M.USER_TAG .. " " .. action .. ": failed: " .. reason)
    end
    return result
end

--- The newest entries, oldest first. Lines without a timestamp (tracebacks)
--- belong to the entry above them.
function M.read(limit)
    local file = io.open(M.path(), "rb")
    if not file then return {} end
    local size = file:seek("end") or 0
    file:seek("set", math.max(0, size - M.TAIL_BYTES))
    local text = file:read("*a") or ""
    file:close()
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    if size > M.TAIL_BYTES and #lines > 0 then table.remove(lines, 1) end -- cut in the middle
    local entries = {}
    for _, line in ipairs(lines) do
        local time, level, message = line:match("^(%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d) (%u+) (.*)$")
        if time then
            entries[#entries + 1] = { time = time, level = level, message = message }
        elseif #entries > 0 and line ~= "" then
            entries[#entries].message = entries[#entries].message .. "\n" .. line
        end
    end
    limit = math.max(1, math.floor(tonumber(limit) or 500))
    local newest = {}
    for index = math.max(1, #entries - limit + 1), #entries do newest[#newest + 1] = entries[index] end
    return newest
end

--- Empty the log and its rotated copies.
function M.clear()
    local path = M.path()
    for index = 1, M.BACKUP_COUNT do pcall(paths.remove, path .. "." .. index) end
    pcall(paths.write, path, "")
end

--- The folder the export picker opens in: ~/Downloads, or home without it.
function M.export_directory()
    local downloads = paths.join(paths.home(), "Downloads")
    return paths.is_dir(downloads) and downloads or paths.home()
end

--- Write the whole log, oldest first, into `folder` (~/Downloads when none is
--- given) and return its path with ~ for the home directory.
function M.export(folder)
    local home = paths.home()
    local directory
    if folder and folder ~= "" then
        if not paths.is_absolute(folder) or not paths.is_dir(folder) then
            error("Not a folder: " .. tostring(folder), 0)
        end
        directory = folder
    else
        directory = paths.join(home, "Downloads")
        paths.mkdirs(directory)
    end
    local target = paths.join(directory, M.NAME .. "-log-" .. os.date("%Y%m%d-%H%M%S") .. ".log")
    local parts = {}
    local path = M.path()
    for index = M.BACKUP_COUNT, 0, -1 do
        local text = paths.try_read(index == 0 and path or path .. "." .. index)
        -- Older files may predate a redaction rule.
        if text then parts[#parts + 1] = M.redact(text) end
    end
    paths.write(target, table.concat(parts))
    local relative = paths.relative_to(target, home)
    if relative then return "~/" .. relative end
    return (target:gsub("\\", "/"))
end

return M
