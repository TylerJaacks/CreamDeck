local shim = require("shim")
local json = require("cd_json")
local catalog = require("cd_catalog")
local manager = require("cd_manager")
local paths = require("cd_paths")
local rpc = require("cd_rpc")
local state = require("cd_state")
local unlocker = require("cd_unlocker")

local ORIGINAL64 = "original 64-bit steam api"
local DLCS = { { id = "20", name = "First\nDLC", has_depot = true }, { id = "30", name = "Second", has_depot = false },
    { id = "40", name = "Third" } }

-- A Steam library with one installed game (app 10) and a saved DLC catalog.
local function library(files)
    local data = shim.fresh_data()
    local steam = shim.tempdir()
    shim.steam = steam
    local game = steam .. "/steamapps/common/Game"
    shim.write(steam .. "/steamapps/libraryfolders.vdf", '"libraryfolders" { "0" { "path" "' .. steam:gsub("\\", "\\\\") .. '" } }')
    shim.write(steam .. "/steamapps/appmanifest_10.acf",
        '"AppState" { "appid" "10" "name" "The Game" "buildid" "7" "installdir" "Game" }')
    for name, content in pairs(files or { ["steam_api64.dll"] = ORIGINAL64 }) do shim.write(game .. "/" .. name, content) end
    vim.fn.mkdir(game, "p")
    shim.write(data .. "/cache/appinfo/10.page.json",
        json.encode({ dlcs = json.array(DLCS), updated_at = 100, catalog_version = 2 }))
    unlocker.forget_assets()
    shim.assets = {
        ["resources/CreamAPI/steam_api.dll"] = "cream 32", ["resources/CreamAPI/steam_api64.dll"] = "cream 64",
        ["resources/SmokeAPI/steam_api.dll"] = "smoke 32", ["resources/SmokeAPI/steam_api64.dll"] = "smoke 64",
        ["package.json"] = '{"version":"9.9.9"}',
    }
    return game
end

local function call(method, ...)
    local arguments = json.array({ ... })
    for index = 1, select("#", ...) do
        if arguments[index] == nil then arguments[index] = json.null end
    end
    local answer = json.decode(rpc.dispatch(method, json.encode(arguments)), true)
    truthy(answer.ok, tostring(answer.error))
    return answer.value
end

local function names(directory)
    local found = {}
    for _, entry in ipairs(paths.list(directory)) do found[#found + 1] = entry.name end
    table.sort(found)
    return found
end

test("a fresh game page finds the game and offers CreamAPI", function()
    library()
    local page = call("get_game_page", "10", nil)
    equal(page.found, true)
    equal(page.name, "The Game")
    equal(page.installed, false)
    equal(page.file_status, "clean")
    equal(page.selected_unlocker, "creamapi")
    equal(page.target_directory, ".")
    equal(page.api_dlls, { "steam_api64.dll" })
    equal(page.targets, { { path = ".", bitness = 64, detected = true } })
    equal(#page.dlcs, 3)
    equal(page.dlc_cached, true)
    equal(page.has_record, false)
    equal(page.proxy_dll, json.null)
    truthy(json.is_array(page.enabled_dlc_ids) and #page.enabled_dlc_ids == 0)
    equal(call("get_game_page", "11", nil), { found = false, success = false, error_code = "game_not_found", error = "game_not_found" })
end)

test("CreamAPI installs over steam_api64, records its files, and uninstalls cleanly", function()
    local game = library()
    equal(call("install_dlc_unlocker", "10", "creamapi", json.array({ "20", "40" }), false, "winmm", "."), { success = true })
    equal(names(game), { "cream_api.ini", "steam_api64.dll", "steam_api64_o.dll" })
    equal(shim.read(game .. "/steam_api64.dll"), "cream 64")
    equal(shim.read(game .. "/steam_api64_o.dll"), ORIGINAL64)
    local config = shim.read(game .. "/cream_api.ini")
    truthy(config:find("[steam]\nAppId=10\nunlockall=false\n", 1, true))
    truthy(config:find("[steam_misc]\ndisableuserinterface=false\n\n[dlc]\n20=First DLC\n40=Third\n", 1, true), config)

    local record = state.get_state("10")
    equal(record.installed, true)
    equal(record.unlocker, "creamapi")
    equal(record.proxy, false)
    equal(record.resource_version, "9.9.9")
    equal(record.target_directory, ".")
    equal(vim.tbl_keys(record.files) and #vim.tbl_keys(record.files), 3)

    local page = call("get_game_page", "10", nil)
    equal(page.installed, true)
    equal(page.file_status, "healthy")
    equal(page.enabled_dlc_ids, { "20", "40" })
    local actions = {}
    for _, row in ipairs(page.files) do actions[row.name] = row.role .. "/" .. row.status .. "/" .. row.action end
    equal(actions, { ["cream_api.ini"] = "config/same/delete", ["steam_api64.dll"] = "dll/same/restore",
        ["steam_api64_o.dll"] = "backup/same/restore" })
    equal(call("list_installed_games").games, { { app_id = "10", name = "The Game", unlocker = "creamapi", proxy = false, dlc_count = 2 } })

    equal(call("uninstall_dlc_unlocker", "10"), { success = true, preserved_files = {} })
    equal(names(game), { "steam_api64.dll" })
    equal(shim.read(game .. "/steam_api64.dll"), ORIGINAL64)
    equal(state.get_state("10").installed, false)
    equal(state.get_state("10").enabled_dlc_ids, { "20", "40" })
    equal(call("get_game_page", "10", nil).file_status, "clean")
end)

test("SmokeAPI proxy mode leaves steam_api alone and lists the disabled DLC", function()
    local game = library({ ["steam_api.dll"] = "original 32" })
    equal(call("install_dlc_unlocker", "10", "smokeapi", json.array({ "30" }), true, "version", "."), { success = true })
    equal(names(game), { ".dlc_unlocker_proxy.json", "SmokeAPI.config.json", "steam_api.dll", "version.dll" })
    equal(shim.read(game .. "/steam_api.dll"), "original 32")
    equal(shim.read(game .. "/version.dll"), "smoke 32")
    local config = json.decode(shim.read(game .. "/SmokeAPI.config.json"))
    equal(config.override_dlc_status, { ["20"] = "locked", ["40"] = "locked" })
    equal(config["$version"], 4)
    truthy(json.is_array(config.extra_inventory_items))
    truthy(not json.is_array(config.extra_dlcs))
    local page = call("get_game_page", "10", nil)
    equal(page.proxy_dll, "version")
    equal(page.file_status, "healthy")

    -- Changing the DLC selection reinstalls in place.
    equal(call("install_dlc_unlocker", "10", "smokeapi", json.array({ "20", "30", "40" }), true, "winmm", "."), { success = true })
    equal(names(game), { ".dlc_unlocker_proxy.json", "SmokeAPI.config.json", "steam_api.dll", "winmm.dll" })
    equal(call("uninstall_dlc_unlocker", "10").success, true)
    equal(names(game), { "steam_api.dll" })
end)

test("refusals come back as error codes and change nothing", function()
    local game = library()
    local function refused(...) return call("install_dlc_unlocker", ...).error_code end
    equal(refused("10", "nope", json.array({}), false, "winmm", "."), "invalid_unlocker")
    equal(refused("10", "creamapi", json.array({}), true, "dxgi", "."), "invalid_proxy")
    equal(refused("10", "creamapi", json.array({ "99" }), false, "winmm", "."), "invalid_selection")
    equal(refused("10", "creamapi", json.array({}), false, "winmm", "../other"), "invalid_target")
    equal(refused("10", "creamapi", json.array({}), false, "winmm", "missing"), "invalid_target")
    shim.write(game .. "/winmm.dll", "someone else's mod")
    equal(refused("10", "creamapi", json.array({}), true, "winmm", "."), "file_conflict")
    equal(names(game), { "steam_api64.dll", "winmm.dll" })
    equal(state.get_state("10"), nil)
    unlocker.forget_assets()
    shim.assets["resources/CreamAPI/steam_api.dll"] = false
    equal(refused("10", "creamapi", json.array({}), false, "winmm", "."), "missing_resource")
    equal(call("uninstall_dlc_unlocker", "10").error_code, "legacy_install")
end)

test("a game update is kept on uninstall and files of another tool are reported", function()
    local game = library()
    call("install_dlc_unlocker", "10", "creamapi", json.array({ "20" }), false, "winmm", ".")
    -- Steam replaced the DLL; someone also dropped a SmokeAPI config beside it.
    shim.write(game .. "/steam_api64.dll", "updated by steam")
    shim.write(game .. "/SmokeAPI.config.json", "{}")
    local page = call("get_game_page", "10", nil)
    equal(page.file_status, "modified")
    equal(page.changed_files, { "steam_api64.dll", "SmokeAPI.config.json" })
    truthy(page.integrity_error:find("CreamAPI / ", 1, true))
    equal(call("install_dlc_unlocker", "10", "creamapi", json.array({ "20" }), false, "winmm", ".").error_code, "integrity_conflict")
    equal(call("uninstall_dlc_unlocker", "10"), { success = true, preserved_files = { "steam_api64.dll" } })
    equal(names(game), { "SmokeAPI.config.json", "steam_api64.dll" })
    equal(shim.read(game .. "/steam_api64.dll"), "updated by steam")
    equal(call("get_game_page", "10", nil).file_status, "external")
end)

test("a failed stage or commit restores the previous files and record", function()
    local game = library()
    state.set_installed("10", "smokeapi", json.array({ "20" }))
    local before = state.get_state("10")
    for _, where in ipairs({ "stage", "commit" }) do
        local problem = raises(function()
            manager.transaction("10", game, function(stage)
                shim.write(stage .. "/steam_api64.dll", "new install")
                shim.write(stage .. "/SmokeAPI.config.json", "{}")
                if where == "stage" then error("disk full", 0) end
            end, function()
                state.mark_uninstalled("10")
                error("settings unavailable", 0)
            end)
        end)
        equal(problem, where == "stage" and "disk full" or "settings unavailable")
        equal(names(game), { "steam_api64.dll" })
        equal(shim.read(game .. "/steam_api64.dll"), ORIGINAL64)
        equal(state.get_state("10"), before)
    end
end)

test("an interrupted operation is rolled back on the next page load", function()
    local game = library()
    call("install_dlc_unlocker", "10", "creamapi", json.array({ "20" }), false, "winmm", ".")
    local installed = state.get_state("10")
    -- Simulate a crash in the middle of an uninstall: the journal is published,
    -- some files are already changed and the record already says "uninstalled".
    local journal = game .. "/" .. manager.JOURNAL
    local snapshot = manager.snapshot(game)
    for name in pairs(snapshot) do shim.write(journal .. "/before/" .. name, shim.read(game .. "/" .. name)) end
    shim.write(journal .. "/journal.json", json.encode({ app_id = "10", state = installed,
        changed = json.array({ "cream_api.ini", "steam_api64.dll", "steam_api64_o.dll" }), before = snapshot,
        after = { ["steam_api64.dll"] = snapshot["steam_api64_o.dll"] } }))
    vim.fn.delete(game .. "/cream_api.ini")
    vim.fn.delete(game .. "/steam_api64_o.dll")
    state.mark_uninstalled("10")

    local page = call("get_game_page", "10", nil)
    equal(page.installed, true)
    equal(page.file_status, "healthy")
    equal(names(game), { "cream_api.ini", "steam_api64.dll", "steam_api64_o.dll" })
    equal(state.get_state("10"), installed)

    shim.write(journal .. "/journal.json", "not json")
    equal(call("get_game_page", "10", nil).error_code, "recovery_failed")
end)

test("locations are found in known folders and accepted in the ways people paste them", function()
    local game = library({ ["Game/Binaries/Win64/steam_api64.dll"] = "x", ["Game_Data/Plugins/x86/steam_api.dll"] = "y",
        ["readme.txt"] = "" })
    local found = manager.candidates(game)
    equal(found, { { path = "Game_Data/Plugins/x86", bitness = 32, detected = true },
        { path = "Game/Binaries/Win64", bitness = 64, detected = true }, { path = ".", bitness = 64, detected = false } })
    equal(call("get_game_page", "10", nil).target_directory, "Game_Data/Plugins/x86")
    equal(manager.relative_target(game, "Game\\Binaries\\Win64"), "Game/Binaries/Win64")
    equal(manager.relative_target(game, ' "Game/Binaries/Win64/steam_api64.dll" '), "Game/Binaries/Win64")
    equal(manager.relative_target(game, game .. "/Game/Binaries/Win64"), "Game/Binaries/Win64")
    equal(manager.relative_target(game, game), ".")
    equal(manager.relative_target(game, "./"), ".")
    equal(raises(function() manager.relative_target(game, shim.tempdir()) end).code, "invalid_target")
    equal(call("get_game_page", "10", game .. "\\Game\\Binaries\\Win64").target_directory, "Game/Binaries/Win64")
end)

test("the fallback scan is breadth first and skips asset folders", function()
    local game = library({ ["a/b/c/steam_api64.dll"] = "deep", ["Content/steam_api64.dll"] = "skipped", ["x.txt"] = "" })
    equal(manager.candidates(game), { { path = "a/b/c", bitness = 64, detected = true }, { path = ".", bitness = 64, detected = false } })
end)

test("leftovers of an uninstalled game are removed only when the files still match", function()
    local game = library()
    call("install_dlc_unlocker", "10", "creamapi", json.array({ "20" }), false, "winmm", ".")
    equal(call("remove_leftover", "10").error_code, "game_in_library")
    vim.fn.delete(shim.steam .. "/steamapps/appmanifest_10.acf")
    equal(call("list_installed_games").games[1].name, json.null)
    equal(call("remove_leftover", "10"), { success = true, files_removed = true })
    equal(names(game), { "steam_api64.dll" })
    equal(shim.read(game .. "/steam_api64.dll"), ORIGINAL64)
    equal(state.get_state("10"), nil)
    equal(call("remove_leftover", "10"), { success = true, files_removed = false })
end)

test("an install without a saved catalog is refused", function()
    library()
    vim.fn.delete(paths.join(paths.cache_dir("appinfo"), "10.page.json"))
    equal(call("install_dlc_unlocker", "10", "creamapi", json.array({}), false, "winmm", ".").error_code, "catalog_unavailable")
    equal(catalog.cached_page("10"), {})
end)

test("unknown methods and bad arguments are reported, not raised", function()
    equal(json.decode(rpc.dispatch("nope", "[]")), { ok = false, error = "Unknown method: nope" })
    equal(json.decode(rpc.dispatch("get_log", "{")).ok, false)
end)
