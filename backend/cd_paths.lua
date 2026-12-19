--- Paths, files and the plugin's own folders, the same on Windows and Linux.
---
--- File contents go through Lua's `io` (binary safe); everything else uses
--- Millennium's `fs` module. Relative paths inside a game are always written
--- with "/" so an install record reads the same on every platform.
local fs = require("fs")
local millennium = require("millennium")
local utils = require("utils")
local sha256 = require("cd_sha256")

local M = {}

M.is_windows = package.config:sub(1, 1) == "\\"
M.separator = M.is_windows and "\\" or "/"

function M.now()
    return utils.time()
end

--- Join path parts with the platform separator; empty parts and "." are skipped.
function M.join(first, ...)
    local path = first
    for _, part in ipairs({ ... }) do
        if part ~= nil and part ~= "" and part ~= "." then
            local last = path:sub(-1)
            if last == "/" or last == "\\" then
                path = path .. part
            else
                path = path .. M.separator .. part
            end
        end
    end
    return path
end

--- "a/b\\c" -> { "a", "b", "c" }
function M.split(path)
    local parts = {}
    for part in path:gmatch("[^/\\]+") do parts[#parts + 1] = part end
    return parts
end

function M.basename(path)
    return path:match("([^/\\]+)[/\\]*$") or path
end

function M.dirname(path)
    local trimmed = path:gsub("[/\\]+$", "")
    local parent = trimmed:match("^(.*)[/\\][^/\\]+$")
    if parent == nil then return "." end
    if parent == "" or parent:match("^%a:$") then return parent .. M.separator end
    return parent
end

function M.is_absolute(path)
    return path:sub(1, 1) == "/" or path:sub(1, 1) == "\\" or path:match("^%a:[/\\]") ~= nil
        or path:match("^%a:$") ~= nil
end

function M.exists(path) return fs.exists(path) end
function M.is_file(path) return fs.is_file(path) end
function M.is_dir(path) return fs.is_directory(path) end
function M.is_symlink(path) return fs.is_symlink(path) end

--- True for anything at `path`, a dangling symlink included.
function M.lexists(path)
    return fs.exists(path) or fs.is_symlink(path)
end

--- The absolute path with symlinks resolved, or nil when it cannot be resolved.
function M.resolve(path)
    local resolved = fs.canonical(path)
    if not resolved or resolved == "" then return nil end
    if #resolved > 1 and not resolved:match("^%a:[/\\]$") then
        resolved = resolved:gsub("[/\\]+$", "")
    end
    return resolved
end

--- Paths compare without case on Windows, and with either separator.
function M.comparable(path)
    if not M.is_windows then return path end
    return (path:gsub("/", "\\"):lower())
end

--- The part of `path` below `base` as "a/b" ("." when they are equal), or nil
--- when `path` is not inside `base`.
function M.relative_to(path, base)
    local full, root = M.comparable(path), M.comparable(base)
    root = root:gsub("[/\\]+$", "")
    if full == root then return "." end
    local prefix = root .. M.separator
    if not M.is_windows then prefix = root .. "/" end
    if full:sub(1, #prefix) ~= prefix then return nil end
    return table.concat(M.split(path:sub(#prefix + 1)), "/")
end

function M.mkdirs(path)
    if fs.is_directory(path) then return true end
    local ok, problem = fs.create_directories(path)
    if ok == nil and not fs.is_directory(path) then
        error("Cannot create folder " .. path .. ": " .. tostring(problem), 0)
    end
    return true
end

--- Directory entries as { name, path, is_directory, is_file, is_symlink }; empty on error.
function M.list(path)
    local entries = fs.list(path)
    if type(entries) ~= "table" then return {} end
    return entries
end

function M.size(path)
    return fs.file_size(path)
end

function M.mtime(path)
    return fs.last_write_time(path)
end

-- Digests are cached by size and write time: SmokeAPI's DLLs are megabytes and
-- one page load compares the same files several times.
local digests = {}

function M.forget(path)
    digests[path] = nil
end

--- The whole file as a string; raises when it cannot be read.
function M.read(path)
    local file, problem = io.open(path, "rb")
    if not file then error("Cannot read " .. path .. ": " .. tostring(problem), 0) end
    local data = file:read("*a")
    file:close()
    if data == nil then error("Cannot read " .. path, 0) end
    return data
end

--- The whole file, or nil when it cannot be read.
function M.try_read(path)
    local ok, data = pcall(M.read, path)
    if ok then return data end
    return nil
end

function M.write(path, data)
    M.forget(path)
    local file, problem = io.open(path, "wb")
    if not file then error("Cannot write " .. path .. ": " .. tostring(problem), 0) end
    local ok, failure = file:write(data)
    file:close()
    M.forget(path)
    if not ok then error("Cannot write " .. path .. ": " .. tostring(failure), 0) end
end

function M.append(path, data)
    local file, problem = io.open(path, "ab")
    if not file then error("Cannot write " .. path .. ": " .. tostring(problem), 0) end
    file:write(data)
    file:close()
end

function M.remove(path)
    M.forget(path)
    local ok, problem = fs.remove(path)
    if ok == nil then error("Cannot delete " .. path .. ": " .. tostring(problem), 0) end
end

--- Delete a folder and everything in it. Never raises.
function M.remove_tree(path)
    pcall(fs.remove_all, path)
end

--- Move `from` over `to`, replacing it.
function M.replace(from, to)
    M.forget(from)
    M.forget(to)
    if fs.rename(from, to) then return end
    -- Some platforms refuse to rename over an existing file.
    if fs.is_file(to) then
        fs.remove(to)
        if fs.rename(from, to) then return end
    end
    error("Cannot move " .. from .. " to " .. to, 0)
end

--- Rename to a name that must not exist yet.
function M.rename(from, to)
    M.forget(from)
    M.forget(to)
    local ok, problem = fs.rename(from, to)
    if not ok then error("Cannot rename " .. from .. ": " .. tostring(problem), 0) end
end

function M.copy(from, to)
    M.write(to, M.read(from))
end

--- Replace `path` in one step, so a crash never leaves half a file.
function M.write_atomic(path, data)
    M.mkdirs(M.dirname(path))
    local temporary = path .. ".tmp-" .. utils.uuid():sub(1, 8)
    local ok, problem = pcall(function()
        M.write(temporary, data)
        M.replace(temporary, path)
    end)
    if not ok then
        pcall(fs.remove, temporary)
        error(problem, 0)
    end
end

--- SHA-256 of a file's contents.
function M.digest(path)
    local size, written = fs.file_size(path), fs.last_write_time(path)
    local cached = digests[path]
    if cached and size and written and cached.size == size and cached.written == written then
        return cached.value
    end
    local value = sha256.hex(M.read(path))
    -- A file written this very second may change again without a new time stamp.
    if size and written and M.now() - written >= 2 then
        digests[path] = { size = size, written = written, value = value }
    end
    return value
end

--- Tests point these at temporary folders.
M.home_override = nil
M.data_override = nil

function M.home()
    if M.home_override then return M.home_override end
    local home = os.getenv(M.is_windows and "USERPROFILE" or "HOME")
    if home and home ~= "" then return home end
    return M.is_windows and "C:\\" or "/"
end

--- Where CreamDeck keeps its record, caches and log.
function M.data_dir()
    if M.data_override then return M.data_override end
    if M.is_windows then
        return M.join(millennium.steam_path(), "millennium", "config", "creamdeck")
    end
    local config = os.getenv("XDG_CONFIG_HOME")
    if not config or config == "" then config = M.join(M.home(), ".config") end
    return M.join(config, "millennium", "creamdeck")
end

function M.cache_dir(name)
    local path = M.join(M.data_dir(), "cache", name)
    M.mkdirs(path)
    return path
end

function M.log_dir()
    return M.join(M.data_dir(), "logs")
end

return M
