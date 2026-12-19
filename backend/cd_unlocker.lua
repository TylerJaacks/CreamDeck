--- The two unlockers, ported from CreamInstaller's Resources/CreamAPI.cs and
--- Resources/SmokeAPI.cs. Both replace (or proxy) the same steam_api(64).dll and
--- are mutually exclusive; they differ in their bundled DLLs and config format.
---
--- The DLLs are the plugin's own bundled assets (resources/<Name>/), read out of
--- the plugin package. Nothing is downloaded at run time.
local millennium = require("millennium")
local json = require("cd_json")
local paths = require("cd_paths")
local sha256 = require("cd_sha256")

local M = {}

M.API32, M.API32_BACKUP = "steam_api.dll", "steam_api_o.dll"
M.API64, M.API64_BACKUP = "steam_api64.dll", "steam_api64_o.dll"
--- { dll name, backup name } per bitness, 32-bit first.
M.API = { { M.API32, M.API32_BACKUP }, { M.API64, M.API64_BACKUP } }

--- No PE header parsing, just "does this folder have a steam_api64.dll (or a
--- backup of one)". Defaults to 64-bit when there's no signal either way.
function M.is_64_bit(directory)
    if paths.is_file(paths.join(directory, M.API64)) or paths.is_file(paths.join(directory, M.API64_BACKUP)) then
        return true
    end
    if paths.is_file(paths.join(directory, M.API32)) or paths.is_file(paths.join(directory, M.API32_BACKUP)) then
        return false
    end
    return true
end

function M.steamworks_present(directory)
    for _, pair in ipairs(M.API) do
        if paths.is_file(paths.join(directory, pair[1])) or paths.is_file(paths.join(directory, pair[2])) then
            return true
        end
    end
    return false
end

-- Bundled DLLs by asset path: { data, digest }.
local bundled = {}

--- Reads a bundled file; replaced by the tests.
function M.read_asset(path)
    return millennium.assets.read(path)
end

--- Drop the bundled DLLs read so far; used by the tests.
function M.forget_assets()
    bundled = {}
end

local function asset(folder, name)
    local path = "resources/" .. folder .. "/" .. name
    local entry = bundled[path]
    if not entry then
        local data = M.read_asset(path)
        if type(data) ~= "string" or #data == 0 then return nil end
        entry = { data = data, digest = sha256.hex(data) }
        bundled[path] = entry
    end
    return entry
end

local function unlocker(definition)
    local self = definition
    self.PROXY_DLL_NAMES = { "winmm", "winhttp", "version" }

    --- The bundled 32- and 64-bit DLLs as { data, digest }; nil where one is missing.
    function self.bundled()
        return asset(self.folder, M.API32), asset(self.folder, M.API64)
    end

    function self.is_proxy_name(name)
        for _, known in ipairs(self.PROXY_DLL_NAMES) do
            if known == name then return true end
        end
        return false
    end

    local function install_api(directory, name, backup, source)
        local target, saved = paths.join(directory, name), paths.join(directory, backup)
        if paths.is_file(target) and not paths.is_file(saved) then paths.rename(target, saved) end
        if paths.is_file(saved) then paths.write(target, source.data) end
    end

    --- Replace steam_api(64).dll, keeping the original as steam_api(64)_o.dll.
    function self.install(directory, ...)
        local api32, api64 = self.bundled()
        install_api(directory, M.API32, M.API32_BACKUP, api32)
        install_api(directory, M.API64, M.API64_BACKUP, api64)
        self.write_config(directory, ...)
    end

    --- Drop the unlocker in under a system DLL's name, leaving steam_api untouched.
    function self.proxy_install(directory, proxy_dll, ...)
        if not self.is_proxy_name(proxy_dll) then error("Unknown proxy DLL: " .. tostring(proxy_dll), 0) end
        local api32, api64 = self.bundled()
        local source = M.is_64_bit(directory) and api64 or api32
        local target = paths.join(directory, proxy_dll .. ".dll")
        local state_path = paths.join(directory, self.proxy_state)
        if paths.is_file(target) and not paths.is_file(state_path) then
            error("A non-" .. self.label .. " " .. proxy_dll .. ".dll already exists in this directory", 0)
        end
        -- Remove any previous proxy install under a different filename first.
        local previous = self.active_proxy_dll(directory)
        if previous and previous ~= proxy_dll then
            local previous_path = paths.join(directory, previous .. ".dll")
            if paths.is_file(previous_path) then paths.remove(previous_path) end
        end
        paths.write(target, source.data)
        paths.write(state_path, json.encode({ proxy_dll = proxy_dll }))
        self.write_config(directory, ...)
    end

    --- The proxy DLL name this unlocker recorded in `directory`, else nil.
    function self.active_proxy_dll(directory)
        local text = paths.try_read(paths.join(directory, self.proxy_state))
        local state = text and json.try_decode(text)
        local value = type(state) == "table" and state.proxy_dll or nil
        if type(value) == "string" and self.is_proxy_name(value) then return value end
        return nil
    end

    --- Both unlockers back the original DLL up under the same name, so the config
    --- file (or the proxy record) is the one marker unique to each.
    function self.is_installed(directory)
        return paths.is_file(paths.join(directory, self.config)) or paths.is_file(paths.join(directory, self.proxy_state))
    end

    return self
end

M.creamapi = unlocker({
    key = "creamapi", label = "CreamAPI", folder = "CreamAPI",
    config = "cream_api.ini", proxy_state = ".dlc_unlocker_creamapi_proxy.json",
})

--- cream_api.ini lists only the *enabled* DLC, as `id=name` pairs.
--- @param app_id string
--- @param enabled { [1]: string, [2]: string }[] id and name of each enabled DLC
function M.creamapi.write_config(directory, app_id, enabled)
    -- Match CreamInstaller's WriteConfig defaults. The steam_misc section is
    -- required for the bundled CreamAPI 5.3 build to read its configuration.
    local lines = {
        "[steam]", "AppId=" .. app_id, "unlockall=false",
        "orgapi=steam_api_o.dll", "orgapi64=steam_api64_o.dll",
        "extraprotection=false", "forceoffline=false", "",
        "[steam_misc]", "disableuserinterface=false", "", "[dlc]",
    }
    for _, dlc in ipairs(enabled) do lines[#lines + 1] = dlc[1] .. "=" .. dlc[2] end
    paths.write(paths.join(directory, M.creamapi.config), table.concat(lines, "\n") .. "\n")
end

M.smokeapi = unlocker({
    key = "smokeapi", label = "SmokeAPI", folder = "SmokeAPI",
    config = "SmokeAPI.config.json", proxy_state = ".dlc_unlocker_proxy.json",
})

--- SmokeAPI unlocks everything by default, so its config lists the *disabled* DLC.
--- @param all_ids string[]
--- @param enabled_ids string[]
function M.smokeapi.write_config(directory, all_ids, enabled_ids)
    local enabled, locked = {}, {}
    for _, id in ipairs(enabled_ids) do enabled[id] = true end
    for _, id in ipairs(all_ids) do
        if not enabled[id] then locked[id] = "locked" end
    end
    paths.write(paths.join(directory, M.smokeapi.config), json.encode({
        ["$version"] = 4,
        logging = false,
        log_steam_http = false,
        default_app_status = "unlocked",
        override_app_status = {},
        override_dlc_status = locked,
        auto_inject_inventory = true,
        extra_inventory_items = json.array({}),
        extra_dlcs = {},
    }, 2))
end

--- In display order; new installations default to CreamAPI.
M.LIST = { M.smokeapi, M.creamapi }
M.BY_KEY = { smokeapi = M.smokeapi, creamapi = M.creamapi }

function M.label(key)
    local found = M.BY_KEY[key]
    return found and found.label or tostring(key)
end

--- Every unlocker with `detected` (a Steamworks DLL is here) and `installed`.
function M.describe(directory)
    local detected = M.steamworks_present(directory)
    local result = json.array({})
    for _, entry in ipairs(M.LIST) do
        result[#result + 1] = { key = entry.key, label = entry.label, detected = detected,
            installed = entry.is_installed(directory) }
    end
    return result
end

--- The key of the unlocker whose files are in `directory`, else nil.
function M.currently_installed(directory)
    for _, entry in ipairs(M.LIST) do
        if entry.is_installed(directory) then return entry.key end
    end
    return nil
end

return M
