--- Stand-ins for Millennium's Lua modules, so the backend runs under Neovim's
--- LuaJIT (`nvim -l`). Only what the backend uses is implemented, with the
--- return shapes Millennium documents.
local uv = vim.uv or vim.loop
local repository = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

package.path = repository .. "/backend/?.lua;" .. repository .. "/tests/lua/?.lua;" .. package.path

local shim = { repository = repository, steam = nil, assets = {}, requests = {} }

local fs = {}

function fs.exists(path) return uv.fs_stat(path) ~= nil end
function fs.is_directory(path) local stat = uv.fs_stat(path) return stat ~= nil and stat.type == "directory" end
function fs.is_file(path) local stat = uv.fs_stat(path) return stat ~= nil and stat.type == "file" end
function fs.is_symlink(path) local stat = uv.fs_lstat(path) return stat ~= nil and stat.type == "link" end

function fs.create_directories(path)
    if fs.is_directory(path) then return false end
    if vim.fn.mkdir(path, "p") == 1 then return true end
    return nil, "cannot create " .. path
end
fs.create_directory = fs.create_directories

function fs.remove(path)
    local stat = uv.fs_lstat(path)
    if not stat then return false end
    local ok, problem
    if stat.type == "directory" then ok, problem = uv.fs_rmdir(path) else ok, problem = uv.fs_unlink(path) end
    if ok then return true end
    return nil, problem
end

function fs.remove_all(path)
    if not uv.fs_lstat(path) then return 0 end
    if vim.fn.delete(path, "rf") == 0 then return 1 end
    return nil, "cannot delete " .. path
end

function fs.list(path)
    local handle, problem = uv.fs_scandir(path)
    if not handle then return nil, problem end
    local entries = {}
    while true do
        local name = uv.fs_scandir_next(handle)
        if not name then break end
        local full = path .. "/" .. name
        local link = uv.fs_lstat(full)
        entries[#entries + 1] = { name = name, path = full, is_directory = fs.is_directory(full),
            is_file = fs.is_file(full), is_symlink = link ~= nil and link.type == "link" }
    end
    return entries
end

function fs.rename(from, to)
    local ok, problem = uv.fs_rename(from, to)
    if ok then return true end
    return nil, problem
end

function fs.file_size(path)
    local stat = uv.fs_stat(path)
    if stat then return stat.size end
    return nil, "no such file"
end

function fs.last_write_time(path)
    local stat = uv.fs_stat(path)
    if stat then return stat.mtime.sec end
    return nil, "no such file"
end

function fs.canonical(path)
    local resolved, problem = uv.fs_realpath(path)
    if resolved then return resolved end
    return nil, problem
end

local utils = {}

function utils.time()
    local seconds, microseconds = uv.gettimeofday()
    return seconds + microseconds / 1e6
end

local counter = 0
function utils.uuid()
    counter = counter + 1
    return string.format("%08x-0000-4000-8000-%012x", math.random(0, 0x7fffffff), counter)
end

local millennium = { assets = {}, config = {} }
function millennium.ready() return true end
function millennium.version() return "v0.0.0-test" end
function millennium.steam_path() return shim.steam or (repository .. "/does-not-exist") end
function millennium.assets.read(path)
    if shim.assets[path] ~= nil then return shim.assets[path] or nil end
    local file = io.open(repository .. "/" .. path, "rb")
    if not file then return nil end
    local data = file:read("*a")
    file:close()
    return data
end

local logger = { lines = {} }
function logger:info(message) self.lines[#self.lines + 1] = "INFO " .. message end
function logger:warn(message) self.lines[#self.lines + 1] = "WARN " .. message end
function logger:error(message) self.lines[#self.lines + 1] = "ERROR " .. message end

--- Tests answer requests by URL: shim.respond["https://..."] = { status = 200, body = "..." }.
shim.respond = {}
local http = {}
function http.get(url, options)
    shim.requests[#shim.requests + 1] = { url = url, options = options }
    local answer = shim.respond[url]
    if type(answer) == "function" then answer = answer(url, options) end
    if not answer then return nil, "offline" end
    return answer
end

package.preload["fs"] = function() return fs end
package.preload["utils"] = function() return utils end
package.preload["millennium"] = function() return millennium end
package.preload["logger"] = function() return logger end
package.preload["http"] = function() return http end

shim.logger = logger

--- A fresh empty folder that is removed by `shim.cleanup`.
local temporary = {}
function shim.tempdir()
    local path = vim.fn.tempname()
    vim.fn.mkdir(path, "p")
    path = uv.fs_realpath(path)
    temporary[#temporary + 1] = path
    return path
end

function shim.cleanup()
    for _, path in ipairs(temporary) do vim.fn.delete(path, "rf") end
    temporary = {}
end

function shim.write(path, data)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local file = assert(io.open(path, "wb"))
    file:write(data)
    file:close()
end

function shim.read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data = file:read("*a")
    file:close()
    return data
end

--- Point CreamDeck's data folder at a new temporary one and return it.
function shim.fresh_data()
    local path = shim.tempdir()
    require("cd_paths").data_override = path
    return path
end

return shim
