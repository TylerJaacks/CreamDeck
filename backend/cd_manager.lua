--- Preflight, bounded discovery and recoverable filesystem transactions.
---
--- Installers run against a staging directory. A journal is published before
--- game files change, so a restart can restore both files and the previous
--- install record.
local utils = require("utils")
local json = require("cd_json")
local log = require("cd_log")
local paths = require("cd_paths")
local state = require("cd_state")
local unlocker = require("cd_unlocker")

local M = {}

M.MODULES = unlocker.BY_KEY
M.JOURNAL = ".creamdeck-transaction"

-- Every file name an unlocker may own, sorted.
M.NAMES = {}
local NAME_SET = {}
do
    local function add(name)
        if not NAME_SET[name] then
            NAME_SET[name] = true
            M.NAMES[#M.NAMES + 1] = name
        end
    end
    for _, pair in ipairs(unlocker.API) do
        add(pair[1])
        add(pair[2])
    end
    for _, module in ipairs(unlocker.LIST) do
        add(module.config)
        add(module.proxy_state)
        for _, name in ipairs(module.PROXY_DLL_NAMES) do add(name .. ".dll") end
    end
    table.sort(M.NAMES)
end

-- DLL name -> backup name, and the reverse.
local API_DLLS, API_BACKUPS = {}, {}
for _, pair in ipairs(unlocker.API) do
    API_DLLS[pair[1]] = pair[2]
    API_BACKUPS[pair[2]] = pair[1]
end
local CONFIGS = {}
for _, module in ipairs(unlocker.LIST) do CONFIGS[module.config] = true end

local OperationError = {}
OperationError.__index = OperationError
OperationError.__tostring = function(self) return self.code end

--- Raise an expected refusal; `code` is what the frontend translates.
function M.fail(code)
    error(setmetatable({ code = code }, OperationError), 0)
end

function M.is_operation_error(value)
    return type(value) == "table" and getmetatable(value) == OperationError
end

local function sorted_keys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

local function same_map(first, second)
    for key, value in pairs(first) do
        if second[key] ~= value then return false end
    end
    for key in pairs(second) do
        if first[key] == nil then return false end
    end
    return true
end

--- { name = sha256 } of every unlocker-related file present in `directory`.
function M.snapshot(directory)
    local result = {}
    for _, name in ipairs(M.NAMES) do
        local path = paths.join(directory, name)
        if paths.is_symlink(path) or (paths.exists(path) and not paths.is_file(path)) then
            M.fail("file_conflict")
        end
        if paths.is_file(path) then result[name] = paths.digest(path) end
    end
    return result
end

-- The fallback scan stops at whichever limit it reaches first.
M.SCAN_DEPTH = 8
M.SCAN_DIRECTORIES = 4096
M.SCAN_SECONDS = 2.0
-- Asset folders that never hold the Steamworks DLL but can be huge.
local SKIPPED_FOLDERS = {
    content = true, paks = true, streamingassets = true, movies = true, localization = true,
    managed = true, monobleedingedge = true, shadercache = true, __pycache__ = true,
}

local function subfolders(path)
    local names = {}
    for _, entry in ipairs(paths.list(path)) do
        if entry.name:sub(1, 1) ~= "." and entry.is_directory and not entry.is_symlink then
            names[#names + 1] = entry.name
        end
    end
    table.sort(names)
    return names
end

-- base/parts when every step is a real folder, never a symlink.
local function real_folder(base, parts)
    local path = base
    for _, part in ipairs(parts) do
        path = paths.join(path, part)
        if paths.is_symlink(path) or not paths.is_dir(path) then return nil end
    end
    return path
end

local function steam_sdk_version(name)
    local digits = name:gsub("%D", "")
    return tonumber(digits) or -1
end

--- Known Steamworks DLL locations, most likely first.
---
--- Unreal Engine 4/5 loads the DLL from its Steamworks third-party folder (newest
--- SDK first); Unity keeps native plugins under <Name>_Data/Plugins; older Unreal
--- builds and most other engines keep it next to the executable.
function M.likely_folders(base)
    local top = subfolders(base)
    local found, seen = {}, {}
    local function add(...)
        local parts = { ... }
        local key = table.concat(parts, "/")
        if not seen[key] then
            seen[key] = true
            found[#found + 1] = parts
        end
    end
    local steamworks = { "Engine", "Binaries", "ThirdParty", "Steamworks" }
    local sdk = real_folder(base, steamworks)
    if sdk then
        local versions = subfolders(sdk)
        table.sort(versions, function(a, b)
            local first, second = steam_sdk_version(a), steam_sdk_version(b)
            if first ~= second then return first > second end
            return a > b
        end)
        for _, version in ipairs(versions) do
            add("Engine", "Binaries", "ThirdParty", "Steamworks", version, "Win64")
            add("Engine", "Binaries", "ThirdParty", "Steamworks", version, "Win32")
        end
    end
    for _, name in ipairs(top) do
        if name:sub(-5) == "_Data" then
            add(name, "Plugins", "x86_64")
            add(name, "Plugins", "x86")
            add(name, "Plugins")
        end
    end
    for _, name in ipairs(top) do
        add(name, "Binaries", "Win64")
        add(name, "Binaries", "Win32")
    end
    add("Binaries", "Win64")
    add("Binaries", "Win32")
    add()
    if real_folder(base, { "lib" }) then
        for _, name in ipairs(subfolders(paths.join(base, "lib"))) do add("lib", name) end
        add("lib")
    end
    return found
end

--- Find folders holding a Steamworks DLL: known locations first, then a bounded scan.
---
--- The breadth-first scan only runs when no known location matches. It visits
--- shallow folders first and stops at SCAN_DEPTH, SCAN_DIRECTORIES or SCAN_SECONDS.
function M.candidates(root)
    local base = paths.resolve(root)
    if not base then M.fail("invalid_target") end
    local found, checked = json.array({}), {}

    local function check(path)
        checked[paths.comparable(path)] = true
        M.recover(path)
        if unlocker.steamworks_present(path) then
            found[#found + 1] = { path = paths.relative_to(path, base) or ".",
                bitness = unlocker.is_64_bit(path) and 64 or 32, detected = true }
        end
    end

    for _, parts in ipairs(M.likely_folders(base)) do
        local path = real_folder(base, parts)
        if path then check(path) end
    end
    if #found == 0 then
        local deadline = paths.now() + M.SCAN_SECONDS
        local queue, head, tail, visited = { { base, 0 } }, 1, 1, 0
        while head <= tail and visited < M.SCAN_DIRECTORIES and paths.now() < deadline do
            local path, depth = queue[head][1], queue[head][2]
            queue[head] = nil
            head = head + 1
            visited = visited + 1
            if not checked[paths.comparable(path)] then check(path) end
            if depth < M.SCAN_DEPTH then
                for _, name in ipairs(subfolders(path)) do
                    if not SKIPPED_FOLDERS[name:lower()] then
                        tail = tail + 1
                        queue[tail] = { paths.join(path, name), depth + 1 }
                    end
                end
            end
        end
    end
    local has_root = false
    for _, option in ipairs(found) do
        if option.path == "." then has_root = true end
    end
    if not has_root then
        found[#found + 1] = { path = ".", bitness = unlocker.is_64_bit(base) and 64 or 32, detected = false }
    end
    return found
end

local function has_parent_step(parts)
    for _, part in ipairs(parts) do
        if part == ".." then return true end
    end
    return false
end

--- Accept the ways people copy a DLL location, and return a plain relative path.
---
--- Either separator, a leading install-folder name, an absolute path inside the
--- installation and a trailing DLL file name all point at the same directory.
function M.relative_target(root, supplied)
    if type(supplied) ~= "string" then M.fail("invalid_target") end
    local text = supplied:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^[\"']+", ""):gsub("[\"']+$", ""):gsub("\\", "/")
    local resolved_root = paths.resolve(root) or root
    if paths.is_absolute(text) then
        local inside = paths.relative_to(text, root) or paths.relative_to(text, resolved_root)
        if not inside then M.fail("invalid_target") end
        text = inside
    end
    local parts = {}
    for part in text:gmatch("[^/]+") do
        if part ~= "." then parts[#parts + 1] = part end
    end
    if parts[1] and paths.comparable(parts[1]) == paths.comparable(paths.basename(resolved_root))
        and not paths.exists(paths.join(root, parts[1])) then
        table.remove(parts, 1)
    end
    if #parts > 0 and not has_parent_step(parts) and paths.is_file(paths.join(root, unpack(parts))) then
        table.remove(parts)
    end
    return #parts > 0 and table.concat(parts, "/") or "."
end

--- The real folder for `relative` inside the installation at `root`.
function M.target(root, relative)
    local base = paths.resolve(root)
    relative = relative or "."
    if not base or type(relative) ~= "string" or paths.is_absolute(relative) then M.fail("invalid_target") end
    local parts = paths.split(relative)
    if has_parent_step(parts) then M.fail("invalid_target") end
    local current = base
    for _, part in ipairs(parts) do
        if part ~= "." then
            current = paths.join(current, part)
            if paths.is_symlink(current) then M.fail("invalid_target") end
        end
    end
    local resolved = paths.resolve(current)
    if not resolved or not paths.relative_to(resolved, base) or not paths.is_dir(resolved) then
        M.fail("invalid_target")
    end
    return resolved
end

local function has_files(record)
    return type(record) == "table" and type(record.files) == "table" and next(record.files) ~= nil
end

--- How the files in `directory` compare with the record: "clean", "external",
--- "legacy", "healthy" or "modified", plus the names that differ.
function M.integrity(directory, record)
    local changed = json.array({})
    if not record or not record.installed then
        return (unlocker.currently_installed(directory) and "external" or "clean"), changed
    end
    if not has_files(record) then return "legacy", changed end
    local actual = M.snapshot(directory)
    for _, name in ipairs(sorted_keys(record.files)) do
        if actual[name] ~= record.files[name] then changed[#changed + 1] = name end
    end
    -- Also flag a second installation placed beside our own files.
    for _, module in ipairs(unlocker.LIST) do
        if actual[module.config] and not record.files[module.config] then changed[#changed + 1] = module.config end
    end
    return (#changed > 0 and "modified" or "healthy"), changed
end

--- Adopt an old record only when bundled bytes prove the DLL ownership.
function M.legacy_files(directory, record)
    local module = M.MODULES[record.unlocker]
    if not module then M.fail("legacy_install") end
    local actual = M.snapshot(directory)
    local names, pairs_to_prove = {}, {}
    local api32, api64 = module.bundled()
    if record.proxy then
        local proxy = record.proxy_dll
        if type(proxy) ~= "string" or not module.is_proxy_name(proxy) then M.fail("legacy_install") end
        pairs_to_prove[#pairs_to_prove + 1] = { proxy .. ".dll", unlocker.is_64_bit(directory) and api64 or api32 }
        names[module.proxy_state] = true
    else
        for index, pair in ipairs(unlocker.API) do
            local name, backup = pair[1], pair[2]
            if actual[backup] then
                -- A matching original means Steam already restored this DLL.
                if actual[name] ~= actual[backup] then
                    pairs_to_prove[#pairs_to_prove + 1] = { name, index == 1 and api32 or api64 }
                end
                names[backup] = true
            end
        end
    end
    if #pairs_to_prove == 0 and next(names) == nil then M.fail("legacy_install") end
    for _, pair in ipairs(pairs_to_prove) do
        local name, source = pair[1], pair[2]
        if not actual[name] or not source or actual[name] ~= source.digest then M.fail("legacy_install") end
        names[name] = true
    end
    names[module.config] = true
    local files = {}
    for name in pairs(names) do
        if actual[name] then files[name] = actual[name] end
    end
    return files
end

local function writable(directory)
    local probe = paths.join(directory, ".creamdeck-write-test-" .. utils.uuid():sub(1, 8))
    local ok = pcall(paths.write, probe, "")
    pcall(paths.remove, probe)
    return ok
end

--- Refuse an installation that cannot work, before anything is touched.
function M.validate(directory, key, proxy, proxy_dll)
    local module = M.MODULES[key]
    if not module then M.fail("invalid_unlocker") end
    if proxy and not module.is_proxy_name(proxy_dll) then M.fail("invalid_proxy") end
    local api32, api64 = module.bundled()
    if not api32 or not api64 then M.fail("missing_resource") end
    if not paths.is_file(paths.join(directory, unlocker.API32)) and not paths.is_file(paths.join(directory, unlocker.API64)) then
        M.fail("target_not_found")
    end
    if not writable(directory) then M.fail("not_writable") end
    return { bitness = unlocker.is_64_bit(directory) and 64 or 32, proxy = proxy and true or false }
end

--- Refuse to overwrite a file this installation would create but does not own.
function M.check_collisions(directory, key, proxy, proxy_dll, owned)
    local module = M.MODULES[key]
    local names = { module.config }
    if proxy then
        names[#names + 1] = proxy_dll .. ".dll"
    else
        names[#names + 1] = unlocker.API32_BACKUP
        names[#names + 1] = unlocker.API64_BACKUP
    end
    for _, name in ipairs(names) do
        if not (owned and owned[name]) and paths.lexists(paths.join(directory, name)) then M.fail("file_conflict") end
    end
end

local function restore_files(directory, journal, record)
    for _, name in ipairs(record.changed) do
        if not NAME_SET[name] then M.fail("file_conflict") end
        local destination = paths.join(directory, name)
        if paths.is_symlink(destination) then M.fail("file_conflict") end
        local skip = false
        if paths.is_file(destination) then
            local current = paths.digest(destination)
            if current ~= record.before[name] and current ~= record.after[name] then
                log.warning("Recovery preserved externally changed file: " .. destination)
                skip = true
            end
        end
        if not skip then
            local saved = paths.join(journal, "before", name)
            if paths.is_file(saved) then
                local temporary = paths.join(journal, "restore")
                paths.copy(saved, temporary)
                paths.replace(temporary, destination)
            elseif paths.exists(destination) then
                paths.remove(destination)
            end
        end
    end
end

local function strip_nulls(value)
    if type(value) ~= "table" or value == json.null then return value end
    for key, item in pairs(value) do
        if item == json.null then value[key] = nil else strip_nulls(item) end
    end
    return value
end

local function read_journal(journal)
    local record = json.decode(paths.read(paths.join(journal, "journal.json")), true)
    if type(record) ~= "table" or type(record.app_id) ~= "string" or not record.app_id:match("^%d+$")
        or not json.is_array(record.changed) or type(record.before) ~= "table" or type(record.after) ~= "table"
        or record.state == nil then
        error("Invalid recovery journal", 0)
    end
    for _, name in ipairs(record.changed) do
        if type(name) ~= "string" or not NAME_SET[name] then error("Invalid recovery journal", 0) end
    end
    if record.state == json.null then
        record.state = nil
    else
        strip_nulls(record.state)
        if not state.valid_state(record.state) then error("Invalid recovery journal", 0) end
    end
    return record
end

--- Roll back an operation that a crash or restart interrupted, if there is one.
function M.recover(directory)
    local journal = paths.join(directory, M.JOURNAL)
    if not paths.lexists(journal) then return end
    if paths.is_symlink(journal) then M.fail("file_conflict") end
    local ok, record = pcall(read_journal, journal)
    if not ok then M.fail("recovery_failed") end
    restore_files(directory, journal, record)
    state.restore(record.app_id, record.state)
    paths.remove_tree(journal)
end

--- Run `mutate(stage)` on a copy of the unlocker files, then publish the result.
--- `commit(after)` records the new state; any failure rolls everything back.
function M.transaction(app_id, directory, mutate, commit)
    M.recover(directory)
    local before = M.snapshot(directory)
    local old_state = state.get_state(app_id)
    local id = utils.uuid():sub(1, 8)
    local stage = paths.join(directory, ".creamdeck-stage-" .. id)
    local journal = paths.join(directory, M.JOURNAL)
    local after, changed

    local staged, problem = pcall(function()
        paths.mkdirs(stage)
        for name in pairs(before) do paths.copy(paths.join(directory, name), paths.join(stage, name)) end
        mutate(stage)
        after = M.snapshot(stage)
        local names = {}
        for name in pairs(before) do names[name] = true end
        for name in pairs(after) do names[name] = true end
        changed = json.array({})
        for _, name in ipairs(sorted_keys(names)) do
            if before[name] ~= after[name] then changed[#changed + 1] = name end
        end
        -- Detect external edits made while the staged operation was running.
        if not same_map(M.snapshot(directory), before) then M.fail("file_conflict") end
        local backup = paths.join(stage, "before")
        paths.mkdirs(backup)
        for _, name in ipairs(changed) do
            if before[name] then paths.copy(paths.join(directory, name), paths.join(backup, name)) end
        end
        paths.write(paths.join(stage, "journal.json"), json.encode({
            app_id = app_id, state = old_state or json.null, changed = changed, before = before, after = after,
        }, 2))
        paths.rename(stage, journal)
    end)
    if not staged then
        paths.remove_tree(stage)
        error(problem, 0)
    end

    local committed = paths.join(directory, ".creamdeck-committed-" .. id)
    local applied, failure = pcall(function()
        for _, name in ipairs(changed) do
            local destination = paths.join(directory, name)
            if after[name] then
                paths.replace(paths.join(journal, name), destination)
            else
                paths.remove(destination)
            end
        end
        commit(after)
        paths.rename(journal, committed)
    end)
    if not applied then
        M.recover(directory)
        error(failure, 0)
    end
    -- The journal disappearing is the commit point. A crash before this rolls
    -- back on the next page load; a crash after it keeps the new state.
    paths.remove_tree(committed)
end

local function role(name)
    if API_DLLS[name] then return "dll" end
    if API_BACKUPS[name] then return "backup" end
    if CONFIGS[name] then return "config" end
    if name:sub(-4) == ".dll" then return "proxy" end
    return "record"
end

--- The Steamworks DLLs present in `directory`.
function M.present_api_dlls(directory)
    local found = json.array({})
    for _, name in ipairs(sorted_keys(API_DLLS)) do
        if paths.is_file(paths.join(directory, name)) then found[#found + 1] = name end
    end
    return found
end

--- Names of every unlocker-related file present, for read-only display.
function M.unlocker_files(directory)
    local found = json.array({})
    for _, name in ipairs(M.NAMES) do
        if paths.is_file(paths.join(directory, name)) then found[#found + 1] = name end
    end
    return found
end

--- Describe what uninstall would do with each recorded file, without changing anything.
---
--- Mirrors clean_owned: unchanged files are removed, an unchanged backup is
--- moved back over our unchanged DLL, and anything modified is kept.
function M.file_report(directory, record)
    local rows = json.array({})
    local expected = record.files
    if not has_files(record) then
        local ok, adopted = pcall(M.legacy_files, directory, record)
        if not ok then
            if M.is_operation_error(adopted) then return rows end
            error(adopted, 0)
        end
        expected = adopted
    end
    local actual = M.snapshot(directory)
    local backups_ok = true
    for backup in pairs(API_BACKUPS) do
        if expected[backup] and actual[backup] ~= expected[backup] then backups_ok = false end
    end
    for _, name in ipairs(sorted_keys(expected)) do
        local status = actual[name] == expected[name] and "same" or actual[name] == nil and "missing" or "modified"
        local kind = role(name)
        local action
        if not backups_ok then
            action = "blocked"
        elseif kind == "backup" then
            local dll = API_BACKUPS[name]
            action = (actual[dll] == nil or actual[dll] == expected[dll]) and "restore" or "delete"
        elseif kind == "dll" and expected[API_DLLS[name]] then
            action = status ~= "modified" and "restore" or "keep"
        else
            action = status == "missing" and "none" or status == "same" and "delete" or "keep"
        end
        rows[#rows + 1] = { name = name, role = kind, status = status, action = action }
    end
    -- A second installation beside our own files is reported but never touched.
    for _, name in ipairs(sorted_keys(CONFIGS)) do
        if not expected[name] and actual[name] then
            rows[#rows + 1] = { name = name, role = "config", status = "foreign", action = "keep" }
        end
    end
    return rows
end

--- Remove the files the record owns. Modified files are kept (and returned);
--- an original DLL is restored only over our own unchanged DLL.
function M.clean_owned(directory, record)
    if not has_files(record) then M.fail("legacy_install") end
    local expected = record.files
    local actual = M.snapshot(directory)
    local preserved, handled = json.array({}), {}
    for _, pair in ipairs(unlocker.API) do
        local name, backup = pair[1], pair[2]
        if expected[backup] then
            if actual[backup] ~= expected[backup] then M.fail("backup_changed") end
            if actual[name] == nil or actual[name] == expected[name] then
                paths.replace(paths.join(directory, backup), paths.join(directory, name))
            else
                -- Steam has replaced the DLL; its current copy takes precedence.
                preserved[#preserved + 1] = name
                paths.remove(paths.join(directory, backup))
            end
            handled[name], handled[backup] = true, true
        end
    end
    for _, name in ipairs(sorted_keys(expected)) do
        if not handled[name] and actual[name] then
            if actual[name] == expected[name] then
                paths.remove(paths.join(directory, name))
            else
                preserved[#preserved + 1] = name
            end
        end
    end
    return preserved
end

return M
