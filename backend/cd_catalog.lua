--- A game's DLC list, from two public sources that are combined:
---
---   * api.steamcmd.net, a public HTTP mirror of SteamCMD's appinfo (port of
---     CreamInstaller's SteamCMD.WebAPI.cs). It knows which DLC ship their own
---     depot, but for an anonymous login it can omit ownership-only expansions.
---   * the Steam store page API, whose "dlc" id list is public storefront data.
---
--- Millennium's backend answers one call at a time, so DLC names are looked up
--- within a time budget per call. A page that still misses names reports
--- `names_pending`; asking again continues where the last call stopped.
local http = require("http")
local json = require("cd_json")
local log = require("cd_log")
local paths = require("cd_paths")
local vdf = require("cd_vdf")

local M = {}

M.WEBAPI_URL = "https://api.steamcmd.net/v1/info/%s"
M.STORE_URL = "https://store.steampowered.com/api/appdetails?appids=%s&filters=basic"
-- How long a successful cached response is trusted before asking again.
M.COOLDOWN_GAME_SECONDS = 600
M.COOLDOWN_DLC_SECONDS = 1200
M.PAGE_SECONDS = 600
M.CATALOG_VERSION = 2
-- Seconds one call may spend looking up DLC names.
M.NAME_BUDGET_SECONDS = 8
M.USER_AGENT = "CreamDeck"

--- GET `url` and decode its JSON body; nil and a reason on any failure. Replaced by the tests.
function M.fetch_json(url, timeout)
    local response, problem = http.get(url, { timeout = timeout, user_agent = M.USER_AGENT,
        headers = { Accept = "application/json" } })
    if not response then return nil, tostring(problem) end
    if response.status ~= 200 then return nil, "HTTP " .. tostring(response.status) end
    local value, invalid = json.try_decode(response.body or "")
    if value == nil then return nil, invalid or "empty response" end
    return value
end

local function age(path)
    local written = paths.mtime(path)
    return written and paths.now() - written or nil
end

local function read_cache(path)
    if not paths.is_file(path) then return nil end
    local text = paths.try_read(path)
    local value = text and json.try_decode(text)
    if value == nil then pcall(paths.remove, path) end
    return value
end

local function webapi_cache(app_id)
    return paths.join(paths.cache_dir("appinfo"), app_id .. ".cmd.json")
end

local function store_cache(app_id)
    return paths.join(paths.cache_dir("storeapi"), app_id .. ".dlc.json")
end

local function page_cache(app_id)
    return paths.join(paths.cache_dir("appinfo"), app_id .. ".page.json")
end

local function fetch_webapi(app_id, timeout)
    local body, problem = M.fetch_json(M.WEBAPI_URL:format(app_id), timeout)
    if type(body) ~= "table" then
        log.info("[SteamCMD WebAPI] Query failed for " .. app_id .. ": " .. tostring(problem))
        return nil
    end
    if body.status ~= "success" then
        log.info("[SteamCMD WebAPI] Status not success for " .. app_id .. ": " .. tostring(body.status))
        return nil
    end
    local data = type(body.data) == "table" and body.data[app_id] or nil
    if type(data) ~= "table" or type(data.common) ~= "table" or not data.common.name or data.common.name == "" then
        log.info("[SteamCMD WebAPI] Empty data for " .. app_id)
        return nil
    end
    return data
end

--- The appinfo of one app (a table with common/depots/extended), or nil when
--- both the live query and any cached copy failed.
function M.query(app_id, is_dlc, force, timeout)
    local cache = webapi_cache(app_id)
    local cooldown = is_dlc and M.COOLDOWN_DLC_SECONDS or M.COOLDOWN_GAME_SECONDS
    local cached_age = paths.is_file(cache) and age(cache) or nil
    if force or cached_age == nil or cached_age >= cooldown then
        local data = fetch_webapi(app_id, timeout or 15)
        if data then
            local ok, problem = pcall(paths.write_atomic, cache, json.encode(data))
            if not ok then log.info("[SteamCMD WebAPI] Failed to cache response for " .. app_id .. ": " .. tostring(problem)) end
            return data
        end
    end
    local cached = read_cache(cache)
    return type(cached) == "table" and cached or nil
end

local function fetch_store(app_id)
    local body, problem = M.fetch_json(M.STORE_URL:format(app_id), 15)
    if type(body) ~= "table" then
        log.info("[Store API] Query failed for " .. app_id .. ": " .. tostring(problem))
        return nil
    end
    local entry = body[app_id]
    if type(entry) ~= "table" or not entry.success then
        log.info("[Store API] No success entry for " .. app_id)
        return nil
    end
    local ids = json.array({})
    local listed = type(entry.data) == "table" and entry.data.dlc or nil
    if type(listed) == "table" then
        for _, id in ipairs(listed) do
            if type(id) == "number" then ids[#ids + 1] = string.format("%d", id) else ids[#ids + 1] = tostring(id) end
        end
    end
    return ids
end

--- The DLC app ids on the game's store page, or nil when the query failed and
--- there is no usable cache.
function M.store_dlc_ids(app_id, force)
    local cache = store_cache(app_id)
    local cached_age = paths.is_file(cache) and age(cache) or nil
    if force or cached_age == nil or cached_age >= M.COOLDOWN_GAME_SECONDS then
        local ids = fetch_store(app_id)
        if ids then
            local ok, problem = pcall(paths.write_atomic, cache, json.encode(ids))
            if not ok then log.info("[Store API] Failed to cache response for " .. app_id .. ": " .. tostring(problem)) end
            return ids
        end
    end
    local cached = read_cache(cache)
    return type(cached) == "table" and cached or nil
end

local function positive_id(value)
    local text = type(value) == "number" and string.format("%d", value) or tostring(value or "")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text:match("^%d+$") and tonumber(text) > 0 then return text end
    return nil
end

-- DLC ids that have a depot of their own in the base game's depot list: they
-- ship content files, which an unlocker never downloads.
local function depot_dlc_ids(app_data)
    local ids = {}
    local depots = vdf.get_child(app_data, "depots")
    if type(depots) == "table" then
        for key, depot in pairs(depots) do
            if type(key) == "string" and key:match("^%d+$") and type(depot) == "table" then
                local id = positive_id(vdf.get_child(depot, "dlcappid"))
                if id then ids[id] = true end
            end
        end
    end
    return ids
end

local function extract_dlc_ids(app_data)
    local ids = depot_dlc_ids(app_data)
    local listed = vdf.get_child(app_data, "extended", "listofdlc")
    if type(listed) == "string" then
        for token in listed:gmatch("[^,]+") do
            local id = positive_id(token)
            if id then ids[id] = true end
        end
    end
    return ids
end

-- An anonymous query without a license returns only the public part of an app.
local function partial(app_data)
    return app_data._missing_token and true or tostring(app_data.public_only) == "1"
end

-- Lookups that failed recently are not repeated on every continuation.
local failed_names = {}

local function cached_name(dlc_id)
    local data = read_cache(webapi_cache(dlc_id))
    local name = vdf.get_child(data, "common", "name")
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

--- Everything known about a game's DLC, or nil when no source answered.
--- @return table|nil info { dlcs, updated_at, stale, names_pending }
function M.app_info(app_id, force)
    -- A depot list can contain just a soundtrack even though the game has
    -- ownership-only expansions. Always supplement it with the store catalog.
    local app_data = M.query(app_id, false, force)
    local store_ids = M.store_dlc_ids(app_id, force)
    if not app_data and not store_ids then return nil end
    app_data = app_data or {}

    local ids = extract_dlc_ids(app_data)
    local depots = vdf.get_child(app_data, "depots")
    local depots_known = type(depots) == "table" and next(depots) ~= nil
    local with_depot = depots_known and depot_dlc_ids(app_data) or {}
    local source = webapi_cache(app_id)
    local updated_at = paths.is_file(source) and paths.mtime(source) or paths.now()

    if not store_ids and (next(ids) == nil or (not vdf.get_child(app_data, "extended", "listofdlc") and partial(app_data))) then
        -- Do not publish an explicitly partial anonymous response as a complete catalog.
        return nil
    end
    if store_ids then
        for _, id in ipairs(store_ids) do
            local valid = positive_id(id)
            if valid then ids[valid] = true end
        end
        local written = paths.is_file(store_cache(app_id)) and paths.mtime(store_cache(app_id)) or nil
        if written then updated_at = math.min(updated_at, written) end
    end
    local complete_depots = depots_known and not partial(app_data)

    local sorted = {}
    for id in pairs(ids) do sorted[#sorted + 1] = id end
    table.sort(sorted, function(a, b) return tonumber(a) < tonumber(b) end)

    local deadline = paths.now() + M.NAME_BUDGET_SECONDS
    local dlcs, pending = json.array({}), 0
    for _, id in ipairs(sorted) do
        local name = cached_name(id)
        if not name then
            local failed = failed_names[id]
            if failed and paths.now() - failed < M.COOLDOWN_GAME_SECONDS then
                name = id
            elseif paths.now() >= deadline then
                name = id
                pending = pending + 1
            else
                -- A DLC entry's own "common" section comes through even when the
                -- mirror cannot see the base game's depots.
                local data = M.query(id, true, false, 4)
                name = vdf.get_child(data, "common", "name")
                if type(name) ~= "string" or name == "" then
                    failed_names[id] = paths.now()
                    name = id
                end
            end
        end
        local has_depot = json.null
        if with_depot[id] then has_depot = true elseif complete_depots then has_depot = false end
        dlcs[#dlcs + 1] = { id = id, name = name, has_depot = has_depot }
    end
    return { dlcs = dlcs, updated_at = updated_at, stale = paths.now() - updated_at >= M.PAGE_SECONDS,
        names_pending = pending }
end

--- The last catalog saved for a game, or an empty table.
function M.cached_page(app_id)
    if type(app_id) ~= "string" or not app_id:match("^%d+$") then return {} end
    local path = page_cache(app_id)
    local text = paths.is_file(path) and paths.try_read(path) or nil
    local value = text and json.try_decode(text, true)
    if type(value) ~= "table" or not json.is_array(value.dlcs) or type(value.updated_at) ~= "number" then return {} end
    for _, dlc in ipairs(value.dlcs) do
        if type(dlc) ~= "table" or type(dlc.id) ~= "string" or type(dlc.name) ~= "string"
            or (dlc.has_depot ~= true and dlc.has_depot ~= false and dlc.has_depot ~= json.null and dlc.has_depot ~= nil) then
            return {}
        end
    end
    return value
end

local function with(base, extra)
    local result = {}
    for key, value in pairs(base) do result[key] = value end
    for key, value in pairs(extra) do result[key] = value end
    return result
end

--- The DLC page of a game: a fresh cached copy, else a new query.
function M.get_page(app_id, force)
    local cached = M.cached_page(app_id)
    local pending = tonumber(cached.names_pending) or 0
    if next(cached) and cached.catalog_version == M.CATALOG_VERSION and not force and pending == 0
        and paths.now() - cached.updated_at < M.PAGE_SECONDS then
        return with(cached, { success = true, cached = true })
    end
    local ok, result = pcall(function()
        local info = M.app_info(app_id, force)
        if not info then error("No app information", 0) end
        local page = { dlcs = info.dlcs, updated_at = info.updated_at, catalog_version = M.CATALOG_VERSION,
            names_pending = info.names_pending }
        paths.write_atomic(page_cache(app_id), json.encode(page, 2))
        if info.stale then
            return with(page, { success = false, cached = true, error_code = "catalog_unavailable",
                error = "Steam returned only stale data" })
        end
        return with(page, { success = true, cached = false })
    end)
    if ok then return result end
    log.warning("DLC refresh failed for " .. app_id .. ": " .. tostring(result))
    local fallback = M.cached_page(app_id)
    return with(fallback, { success = false, cached = next(fallback) ~= nil, error_code = "catalog_unavailable",
        error = tostring(result) })
end

return M
