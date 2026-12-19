--- Finds one installed game by app id, across every Steam library folder.
--- Port of CreamInstaller's SteamLibrary.cs, scoped to a single app: the game is
--- already chosen from the library context menu, so nothing scans the library.
local millennium = require("millennium")
local paths = require("cd_paths")
local vdf = require("cd_vdf")

local M = {}

local function steam_roots()
    local roots = {}
    local ok, steam = pcall(millennium.steam_path)
    if ok and type(steam) == "string" and steam ~= "" then roots[#roots + 1] = steam end
    if not paths.is_windows then
        local home = paths.home()
        roots[#roots + 1] = paths.join(home, ".local", "share", "Steam")
        roots[#roots + 1] = paths.join(home, ".steam", "steam")
        roots[#roots + 1] = paths.join(home, ".steam", "root")
    end
    return roots
end

local function steam_root()
    for _, candidate in ipairs(steam_roots()) do
        if paths.is_dir(paths.join(candidate, "steamapps")) then return candidate end
    end
    return nil
end

--- Every steamapps folder: the default one plus any additional Steam library.
function M.library_folders()
    local root = steam_root()
    if not root then return {} end
    local folders, seen = {}, {}
    local function add(path)
        local key = paths.comparable(path)
        if paths.is_dir(path) and not seen[key] then
            seen[key] = true
            folders[#folders + 1] = path
        end
    end
    local default = paths.join(root, "steamapps")
    add(default)
    local text = paths.try_read(paths.join(default, "libraryfolders.vdf"))
    local listed = text and vdf.get_child(vdf.parse(text), "libraryfolders")
    if type(listed) == "table" then
        local keys = {}
        for key, entry in pairs(listed) do
            if key:match("^%d+$") and type(entry) == "table" then keys[#keys + 1] = key end
        end
        table.sort(keys, function(a, b) return tonumber(a) < tonumber(b) end)
        for _, key in ipairs(keys) do
            local raw = vdf.get_child(listed[key], "path")
            if type(raw) == "string" and raw ~= "" then add(paths.join(raw, "steamapps")) end
        end
    end
    return folders
end

--- Folders under `common` that no app manifest claims: what Steam leaves behind
--- when an uninstalled game still had files Steam didn't put there.
---
--- A library with a manifest that can't be read is skipped as a whole, so a
--- folder is never called a leftover only because its manifest is damaged.
function M.leftover_directories()
    local found = {}
    for _, library in ipairs(M.library_folders()) do
        local claimed, readable = {}, true
        for _, entry in ipairs(paths.list(library)) do
            if entry.name:match("^appmanifest_.*%.acf$") then
                local text = paths.try_read(entry.path)
                local install_dir = text and vdf.get_child(vdf.parse(text), "AppState", "installdir")
                if type(install_dir) ~= "string" or install_dir == "" then
                    readable = false
                    break
                end
                claimed[paths.comparable(install_dir)] = true
            end
        end
        if readable then
            for _, entry in ipairs(paths.list(paths.join(library, "common"))) do
                if entry.is_directory and not entry.is_symlink and not claimed[paths.comparable(entry.name)] then
                    found[#found + 1] = entry.path
                end
            end
        end
    end
    table.sort(found)
    return found
end

--- { app_id, name, branch, build_id, game_directory } for an installed game, else nil.
function M.find_game(app_id)
    for _, library in ipairs(M.library_folders()) do
        local text = paths.try_read(paths.join(library, "appmanifest_" .. app_id .. ".acf"))
        local state = text and vdf.get_child(vdf.parse(text), "AppState")
        if type(state) == "table" then
            local install_dir = vdf.get_child(state, "installdir")
            local name = vdf.get_child(state, "name")
            local build_id = vdf.get_child(state, "buildid")
            if type(install_dir) == "string" and install_dir ~= "" and type(name) == "string" and name ~= ""
                and type(build_id) == "string" and build_id ~= "" then
                local branch = vdf.get_child(state, "UserConfig", "BetaKey")
                if type(branch) ~= "string" or branch == "" then branch = vdf.get_child(state, "MountedConfig", "BetaKey") end
                if type(branch) ~= "string" or branch == "" then branch = "public" end
                local directory = paths.join(library, "common", install_dir)
                if paths.is_dir(directory) then
                    return {
                        app_id = app_id,
                        name = name,
                        branch = branch,
                        build_id = tonumber(build_id:match("^%d+$")) or 0,
                        game_directory = directory,
                    }
                end
            end
        end
    end
    return nil
end

return M
