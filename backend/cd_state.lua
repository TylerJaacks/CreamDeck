--- The plugin's own on-disk record of "what's installed and which DLC are
--- enabled" per game. This JSON file is the source of truth the RPCs read from,
--- instead of re-parsing each unlocker's own config format on every page load.
---
--- Since this is *our* record of what *we* did, it can drift from what's actually
--- on disk (Steam's "verify game files", manual edits, an install by another
--- tool). The manager cross-checks it against the files and surfaces a mismatch
--- rather than silently trusting either side.
local json = require("cd_json")
local log = require("cd_log")
local paths = require("cd_paths")

local M = {}

local function store_path()
    return paths.join(paths.data_dir(), "install_state.json")
end

local function optional(value, kind)
    return value == nil or type(value) == kind
end

function M.valid_state(value)
    if type(value) ~= "table" then return false end
    if type(value.installed) ~= "boolean" or type(value.unlocker) ~= "string" or type(value.proxy) ~= "boolean" then
        return false
    end
    if not optional(value.proxy_dll, "string") or not optional(value.target_directory, "string")
        or not optional(value.resource_version, "string") then
        return false
    end
    if not json.is_array(value.enabled_dlc_ids) then return false end
    for _, id in ipairs(value.enabled_dlc_ids) do
        if type(id) ~= "string" then return false end
    end
    if value.files ~= nil then
        if type(value.files) ~= "table" or json.is_array(value.files) then return false end
        for name, hash in pairs(value.files) do
            if type(name) ~= "string" or type(hash) ~= "string" then return false end
        end
    end
    return true
end

local function load()
    local path = store_path()
    if not paths.is_file(path) then return {} end
    local ok, data = pcall(function()
        local decoded = json.decode(paths.read(path))
        if type(decoded) ~= "table" or json.is_array(decoded) then error("Invalid install state", 0) end
        for app_id, state in pairs(decoded) do
            if type(app_id) ~= "string" or not M.valid_state(state) then error("Invalid install state", 0) end
        end
        return decoded
    end)
    if ok then return data end
    -- Keep the evidence instead of silently overwriting a damaged record.
    if paths.is_file(path) then
        pcall(paths.replace, path, string.format("%s.corrupt-%d", path, os.time()))
    end
    log.warning("Preserved damaged install state: " .. tostring(data))
    return {}
end

local function save(data)
    paths.write_atomic(store_path(), json.encode(data, 2))
end

function M.get_state(app_id)
    return load()[app_id]
end

function M.all_states()
    return load()
end

--- Put back (or, with nil, remove) the whole record of one game.
function M.restore(app_id, state)
    local data = load()
    data[app_id] = state
    save(data)
end

function M.set_installed(app_id, unlocker, enabled_dlc_ids, proxy, proxy_dll, target_directory, files, resource_version)
    M.restore(app_id, {
        installed = true,
        unlocker = unlocker,
        proxy = proxy and true or false,
        proxy_dll = proxy_dll,
        enabled_dlc_ids = json.array(enabled_dlc_ids),
        target_directory = target_directory or "",
        files = files or {},
        resource_version = resource_version or "",
    })
end

--- Flips installed to false but keeps the rest of the record (unlocker choice,
--- DLC selection), so re-opening Install after an Uninstall starts from what was
--- last configured instead of blank defaults.
function M.mark_uninstalled(app_id)
    local data = load()
    if data[app_id] then
        data[app_id].installed = false
        save(data)
    end
end

return M
