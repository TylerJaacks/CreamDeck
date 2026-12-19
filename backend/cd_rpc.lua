--- Everything the frontend can ask for. Each method takes plain JSON values and
--- returns one; expected refusals come back as { success = false, error_code },
--- which the frontend translates.
local millennium = require("millennium")
local catalog = require("cd_catalog")
local json = require("cd_json")
local library = require("cd_library")
local log = require("cd_log")
local manager = require("cd_manager")
local state = require("cd_state")
local unlocker = require("cd_unlocker")
local update = require("cd_update")

local M = {}

local version

--- The plugin's version, from the package.json bundled with it.
function M.version()
    if not version then
        local ok, text = pcall(millennium.assets.read, "package.json")
        local package = ok and type(text) == "string" and json.try_decode(text) or nil
        version = type(package) == "table" and type(package.version) == "string" and package.version or "0.0.0"
    end
    return version
end

-- Runs `action`; an error becomes the failed result the frontend translates.
-- Only unexpected errors are logged here, with their traceback.
local function attempt(action)
    local ok, result = xpcall(action, function(problem)
        if manager.is_operation_error(problem) then return problem end
        return { unexpected = tostring(problem), trace = debug.traceback("", 2) }
    end)
    if ok then return result end
    if manager.is_operation_error(result) then
        return { success = false, error_code = result.code, error = result.code }
    end
    log.error("Unexpected error: " .. result.unexpected .. result.trace)
    return { success = false, error_code = "operation_failed", error = result.unexpected }
end

local function is_app_id(value)
    return type(value) == "string" and value:match("^%d+$") ~= nil
end

-- "app 632360 (Name)" for a user-action line; just the app id when the manifest can't be read.
local function game_label(app_id)
    local ok, game = pcall(function() return is_app_id(app_id) and library.find_game(app_id) or nil end)
    if ok and game then return "app " .. app_id .. " (" .. game.name .. ")" end
    return "app " .. tostring(app_id)
end

local function installed_record(app_id)
    local record = is_app_id(app_id) and state.get_state(app_id) or nil
    return record and record.installed and record or nil
end

local function recorded_directory(record)
    local directory = record and record.target_directory
    return directory and directory ~= "" and directory or "."
end

-- The game, the folder its unlocker files live in, the install record and that
-- folder's path relative to the game. Finishes an interrupted operation first.
local function locate(app_id, relative)
    if not is_app_id(app_id) then manager.fail("game_not_found") end
    local game = library.find_game(app_id)
    if not game then manager.fail("game_not_found") end
    local record = state.get_state(app_id)
    if record and record.installed and not manager.MODULES[record.unlocker] then manager.fail("unsupported_install") end
    local selected = relative
    if selected == nil then selected = recorded_directory(record) end
    selected = manager.relative_target(game.game_directory, selected)
    local directory = manager.target(game.game_directory, selected)
    manager.recover(directory)
    record = state.get_state(app_id)
    if record and record.installed and not manager.MODULES[record.unlocker] then manager.fail("unsupported_install") end
    return game, directory, record, selected
end

-- The folder an uninstalled game left behind, known by the recorded files.
--
-- Steam's manifest is gone, so the folder is found by content: an unclaimed
-- folder whose unlocker files all match the record. Anything less certain (no
-- match, or more than one) yields nil and no file is touched.
local function find_leftover(record)
    local matches = {}
    for _, folder in ipairs(library.leftover_directories()) do
        local ok, directory = pcall(function()
            local candidate = manager.target(folder, recorded_directory(record))
            return manager.integrity(candidate, record) == "healthy" and candidate or nil
        end)
        if ok and directory then
            matches[#matches + 1] = directory
        elseif not ok and not manager.is_operation_error(directory) then
            error(directory, 0)
        end
    end
    return #matches == 1 and matches[1] or nil
end

local function require_installable(status)
    if status ~= "healthy" and status ~= "clean" then
        manager.fail(status == "legacy" and "legacy_install" or "integrity_conflict")
    end
end

-- Local state and maintenance remain available without a network.
function M.get_game_page(app_id, target_directory)
    local page = attempt(function()
        local game, directory, record, relative = locate(app_id, target_directory)
        local options = manager.candidates(game.game_directory)
        -- Discovery can recover a transaction in a nested target too.
        game, directory, record, relative = locate(app_id, target_directory)
        local detected = json.array({})
        local known = false
        for _, option in ipairs(options) do
            if option.detected then
                detected[#detected + 1] = option
                if option.path == relative then known = true end
            end
        end
        if not (record and record.installed) and target_directory == nil and #detected > 0 and not known then
            relative = detected[1].path
            directory = manager.target(game.game_directory, relative)
        end
        local status, changed = manager.integrity(directory, record)
        local disk = unlocker.currently_installed(directory)
        local installed = record and record.installed and record.unlocker or nil
        local integrity_error = json.null
        if status == "legacy" and disk == nil then
            state.mark_uninstalled(app_id)
            installed = nil
            status = "clean"
        elseif status == "modified" or status == "external" or status == "legacy" then
            local detail = #changed > 0 and table.concat(changed, ", ") or status
            integrity_error = (installed and unlocker.label(installed) or "Nothing") .. " / "
                .. (disk and unlocker.label(disk) or "Nothing") .. ": " .. detail
        end
        local cached = catalog.cached_page(app_id)
        return {
            found = true,
            name = game.name,
            game_directory = game.game_directory,
            dlcs = cached.dlcs or json.array({}),
            dlc_updated_at = cached.updated_at or json.null,
            dlc_cached = next(cached) ~= nil,
            enabled_dlc_ids = record and record.enabled_dlc_ids or json.array({}),
            unlockers = unlocker.describe(directory),
            selected_unlocker = installed or "creamapi",
            installed = installed ~= nil,
            proxy_dll = record and record.proxy and record.proxy_dll or json.null,
            integrity_error = integrity_error,
            file_status = status,
            changed_files = changed,
            target_directory = relative,
            targets = detected,
            resource_version = record and record.resource_version or json.null,
            has_record = record ~= nil,
            files = installed and manager.file_report(directory, record) or json.array({}),
            external_files = status == "external" and manager.unlocker_files(directory) or json.array({}),
            api_dlls = manager.present_api_dlls(directory),
        }
    end)
    if page.found == nil then page.found = false end
    return page
end

local function dlc_page(app_id, force)
    return attempt(function()
        if not is_app_id(app_id) or not library.find_game(app_id) then manager.fail("game_not_found") end
        return catalog.get_page(app_id, force)
    end)
end

-- Only a forced refresh comes from the user pressing Refresh; the page load
-- itself is not a user action.
function M.get_dlc_page(app_id, force)
    if not force then return dlc_page(app_id, false) end
    return log.user_action(function() return "Refresh the DLC list for " .. game_label(app_id) end,
        function() return dlc_page(app_id, true) end)
end

function M.diagnose_install(app_id, key, proxy, proxy_dll, target_directory)
    return attempt(function()
        local _, directory, record = locate(app_id, target_directory or ".")
        local result = manager.validate(directory, key, proxy, proxy_dll)
        require_installable((manager.integrity(directory, record)))
        manager.check_collisions(directory, key, proxy, proxy_dll, record and record.installed and record.files or nil)
        result.success = true
        return result
    end)
end

local function describe_install(app_id, key, enabled_dlc_ids, proxy, proxy_dll, target_directory)
    local verb = installed_record(app_id) and "Reinstall" or "Install"
    local mode = proxy and ("proxy " .. tostring(proxy_dll) .. ".dll") or "replacing steam_api"
    local where = (target_directory == nil or target_directory == "." or target_directory == "") and ""
        or (" in " .. tostring(target_directory))
    local count = type(enabled_dlc_ids) == "table" and #enabled_dlc_ids or 0
    return string.format("%s %s (%s, %d DLC enabled)%s for %s", verb, unlocker.label(key), mode, count, where,
        game_label(app_id))
end

function M.install_dlc_unlocker(app_id, key, enabled_dlc_ids, proxy, proxy_dll, target_directory)
    proxy = proxy and true or false
    proxy_dll = proxy_dll or "winmm"
    return log.user_action(function()
        return describe_install(app_id, key, enabled_dlc_ids, proxy, proxy_dll, target_directory)
    end, function()
        return attempt(function()
            local _, directory, record, relative = locate(app_id, target_directory or ".")
            manager.validate(directory, key, proxy, proxy_dll)
            require_installable((manager.integrity(directory, record)))
            if record and record.installed and recorded_directory(record) ~= relative then
                manager.fail("integrity_conflict")
            end
            local cached = catalog.cached_page(app_id)
            if next(cached) == nil then manager.fail("catalog_unavailable") end
            if not json.is_array(enabled_dlc_ids) then manager.fail("invalid_selection") end
            local known, enabled = {}, {}
            local all_ids = {}
            for _, dlc in ipairs(cached.dlcs) do
                known[dlc.id] = true
                all_ids[#all_ids + 1] = dlc.id
            end
            for _, id in ipairs(enabled_dlc_ids) do
                if not is_app_id(id) or not known[id] then manager.fail("invalid_selection") end
                enabled[id] = true
            end
            local names = {}
            for _, dlc in ipairs(cached.dlcs) do
                if enabled[dlc.id] then names[#names + 1] = { dlc.id, (dlc.name:gsub("[\r\n]", " ")) } end
            end
            local module = manager.MODULES[key]
            local owned = {}

            local function mutate(stage)
                if record and record.installed then manager.clean_owned(stage, record) end
                local clean = manager.snapshot(stage)
                manager.check_collisions(stage, key, proxy, proxy_dll)
                if key == "smokeapi" then
                    if proxy then module.proxy_install(stage, proxy_dll, all_ids, enabled_dlc_ids)
                    else module.install(stage, all_ids, enabled_dlc_ids) end
                else
                    if proxy then module.proxy_install(stage, proxy_dll, app_id, names)
                    else module.install(stage, app_id, names) end
                end
                for name, value in pairs(manager.snapshot(stage)) do
                    if clean[name] ~= value then owned[name] = value end
                end
            end

            manager.transaction(app_id, directory, mutate, function()
                state.set_installed(app_id, key, enabled_dlc_ids, proxy, proxy and proxy_dll or nil, relative, owned,
                    M.version())
            end)
            return { success = true }
        end)
    end)
end

local function remove(app_id)
    return attempt(function()
        local _, directory, record = locate(app_id)
        if not record or not record.installed then manager.fail("legacy_install") end
        if type(record.files) ~= "table" or next(record.files) == nil then
            local adopted = {}
            for key, value in pairs(record) do adopted[key] = value end
            adopted.files = manager.legacy_files(directory, record)
            record = adopted
        end
        local preserved = json.array({})
        manager.transaction(app_id, directory, function(stage)
            for _, name in ipairs(manager.clean_owned(stage, record)) do preserved[#preserved + 1] = name end
        end, function() state.mark_uninstalled(app_id) end)
        return { success = true, preserved_files = preserved }
    end)
end

function M.uninstall_dlc_unlocker(app_id)
    return log.user_action(function()
        local record = installed_record(app_id)
        return "Uninstall " .. (record and unlocker.label(record.unlocker) or "unlocker") .. " from " .. game_label(app_id)
    end, function() return remove(app_id) end)
end

function M.force_cleanup(app_id)
    return log.user_action(function() return "Force cleanup of unlocker files for " .. game_label(app_id) end,
        function() return remove(app_id) end)
end

--- Forget a game Steam no longer has, deleting its unlocker files when the
--- folder is still there and they are unchanged.
function M.remove_leftover(app_id)
    return log.user_action(function() return "Remove the leftovers of uninstalled app " .. tostring(app_id) end, function()
        return attempt(function()
            if not is_app_id(app_id) then manager.fail("game_not_found") end
            if library.find_game(app_id) then manager.fail("game_in_library") end
            local record = state.get_state(app_id)
            local directory
            if record and record.installed and type(record.files) == "table" and next(record.files) then
                directory = find_leftover(record)
            end
            if not directory then
                state.restore(app_id, nil)
                return { success = true, files_removed = false }
            end
            manager.transaction(app_id, directory, function(stage) manager.clean_owned(stage, record) end,
                function() state.restore(app_id, nil) end)
            return { success = true, files_removed = true }
        end)
    end)
end

--- Read-only summary of recorded installations; never recovers or hashes.
function M.list_installed_games()
    return attempt(function()
        local games = json.array({})
        for app_id, record in pairs(state.all_states()) do
            if record.installed then
                local game = library.find_game(app_id)
                games[#games + 1] = { app_id = app_id, name = game and game.name or json.null,
                    unlocker = record.unlocker, proxy = record.proxy, dlc_count = #record.enabled_dlc_ids }
            end
        end
        local function name(game) return game.name == json.null and "" or game.name:lower() end
        table.sort(games, function(a, b)
            if name(a) ~= name(b) then return name(a) < name(b) end
            return a.app_id < b.app_id
        end)
        return { success = true, games = games }
    end)
end

function M.get_log(limit)
    local entries = log.read(math.max(1, math.min(math.floor(tonumber(limit) or 500), 2000)))
    return json.array(entries)
end

function M.clear_log()
    return log.user_action(function() return "Clear the log" end, function() log.clear() end)
end

function M.get_log_export_directory()
    return log.export_directory()
end

function M.export_log(directory)
    return log.user_action(function()
        return "Export the log to " .. ((directory and directory ~= "") and directory or "~/Downloads")
    end, function() return log.export(directory) end)
end

function M.log_frontend(level, message)
    log.frontend(level, message)
end

function M.get_update_info(force)
    local current = M.version()
    local ok, latest = pcall(update.latest_version, force and true or false, nil, current)
    if not ok then
        log.info("Update check failed: " .. tostring(latest))
        latest = nil
    end
    return { current = current, latest = update.newer(latest, current) and latest or json.null,
        os = update.os_version(), platform = update.platform }
end

local METHODS = {
    "get_game_page", "get_dlc_page", "diagnose_install", "install_dlc_unlocker", "uninstall_dlc_unlocker",
    "force_cleanup", "remove_leftover", "list_installed_games", "get_log", "clear_log",
    "get_log_export_directory", "export_log", "log_frontend", "get_update_info",
}
local CALLABLE = {}
for _, name in ipairs(METHODS) do CALLABLE[name] = M[name] end

--- The single entry point the frontend calls: a method name and its arguments
--- as a JSON array. Answers {"ok":true,"value":...} or {"ok":false,"error":"..."}.
function M.dispatch(method, payload)
    local ok, result = xpcall(function()
        local handler = CALLABLE[method]
        if not handler then error("Unknown method: " .. tostring(method), 0) end
        local arguments = json.decode(payload or "[]", true)
        if not json.is_array(arguments) then error("Arguments must be a JSON array", 0) end
        local count = #arguments
        for index = 1, count do
            if arguments[index] == json.null then arguments[index] = nil end
        end
        return handler(unpack(arguments, 1, count))
    end, function(problem)
        if type(problem) == "string" then return problem end
        return tostring(problem)
    end)
    if ok then return json.encode({ ok = true, value = result }) end
    return json.encode({ ok = false, error = result })
end

return M
