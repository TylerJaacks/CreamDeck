--- Daily check for a newer CreamDeck release, plus host facts for bug reports.
---
--- The result is cached in the plugin's data folder so the GitHub API is queried
--- at most once a day. A failed check is never fatal: callers then only show the
--- current version.
local http = require("http")
local json = require("cd_json")
local log = require("cd_log")
local paths = require("cd_paths")

local M = {}

-- The newest releases, test builds (pre-releases) included: GitHub's "latest" leaves those out.
M.RELEASES_URL = "https://api.github.com/repos/TylerJaacks/CreamDeck/releases?per_page=30"
M.CHECK_INTERVAL = 24 * 60 * 60
-- Retry a failed check after an hour instead of on every page open.
M.FAILURE_INTERVAL = 60 * 60

local function cache_path()
    return paths.join(paths.data_dir(), "update_check.json")
end

--- A version as "x.y.z" or, for a test build, "x.y.z-label"; nil when it is not one.
---
--- Release tags should be "vx.y.z", but a mistyped tag still counts: the "v" may
--- be missing and "1.2" or "1.20" (a dropped dot) both mean 1.2.0.
function M.canonical(version)
    if type(version) ~= "string" then return nil end
    local text = version:gsub("^%s+", ""):gsub("%s+$", "")
    local digits, rest = text:match("^[vV]?%s*(%d[%d%.]*)(.*)$")
    if not digits then return nil end
    local label
    if rest ~= "" then
        label = rest:match("^%-([0-9A-Za-z][0-9A-Za-z%.%-]*)$")
        if not label then return nil end
    end
    local words = {}
    for word in (digits .. "."):gmatch("(.-)%.") do
        if not word:match("^%d+$") then return nil end
        words[#words + 1] = word
    end
    if #words == 2 and #words[2] > 1 then
        words = { words[1], words[2]:sub(1, -2), words[2]:sub(-1) }
    end
    while #words < 3 do words[#words + 1] = "0" end
    for index, word in ipairs(words) do words[index] = string.format("%d", tonumber(word)) end
    return table.concat(words, ".") .. (label and ("-" .. label) or "")
end

-- Sort key: the numbers, then a test build before the release of the same
-- number, then test labels with their numbers compared as numbers
-- ("test" < "test2" < "test10").
local function parse(version)
    local canonical = M.canonical(version)
    if not canonical then return nil end
    local number, label = canonical:match("^([^%-]*)%-?(.*)$")
    local parts = {}
    for part in number:gmatch("%d+") do parts[#parts + 1] = tonumber(part) end
    while #parts > 1 and parts[#parts] == 0 do parts[#parts] = nil end
    local words = {}
    local position = 1
    while position <= #label do
        local run = label:match("^%d+", position)
        if run then
            words[#words + 1] = { 0, tonumber(run) }
        else
            run = label:match("^%D+", position)
            words[#words + 1] = { 1, run:lower() }
        end
        position = position + #run
    end
    return { parts = parts, release = label == "", words = words }
end

-- Negative, zero or positive, as `first` sorts before, with or after `second`.
local function compare(first, second)
    for index = 1, math.max(#first.parts, #second.parts) do
        local a, b = first.parts[index], second.parts[index]
        if a == nil then return -1 end
        if b == nil then return 1 end
        if a ~= b then return a < b and -1 or 1 end
    end
    if first.release ~= second.release then return first.release and 1 or -1 end
    for index = 1, math.max(#first.words, #second.words) do
        local a, b = first.words[index], second.words[index]
        if a == nil then return -1 end
        if b == nil then return 1 end
        if a[1] ~= b[1] then return a[1] < b[1] and -1 or 1 end
        if a[2] ~= b[2] then return a[2] < b[2] and -1 or 1 end
    end
    return 0
end

--- Whether `latest` is worth offering to someone on `current`.
---
--- A test build is offered only to those already testing: an installed release
--- never points at a test build, whatever its number.
function M.newer(latest, current)
    local first, second = parse(latest or ""), parse(current)
    if not first or not second or (not first.release and second.release) then return false end
    return compare(first, second) > 0
end

--- The newest of `tags` overall and the newest release among them (nil when none).
function M.newest(tags)
    local latest, release
    for _, tag in ipairs(tags) do
        local version = M.canonical(tag)
        local key = version and parse(version)
        if key then
            if not latest or compare(key, parse(latest)) > 0 then latest = version end
            if key.release and (not release or compare(key, parse(release)) > 0) then release = version end
        end
    end
    return latest, release
end

--- The tag names GitHub lists, newest release and newest version. Replaced by the tests.
function M.fetch_tags()
    local response, problem = http.get(M.RELEASES_URL, { timeout = 8, user_agent = "CreamDeck-update-check",
        headers = { Accept = "application/vnd.github+json" } })
    if not response then error(tostring(problem), 0) end
    if response.status ~= 200 then error("HTTP " .. tostring(response.status), 0) end
    local data = json.decode(response.body or "")
    if not json.is_array(data) then error("Unexpected release list", 0) end
    local tags = {}
    for _, item in ipairs(data) do
        if type(item) == "table" and not item.draft and type(item.tag_name) == "string" then
            tags[#tags + 1] = item.tag_name
        end
    end
    return tags
end

local function read_cache()
    local text = paths.try_read(cache_path())
    local value = text and json.try_decode(text)
    if type(value) == "table" and not json.is_array(value) then return value end
    return {}
end

--- The newest version worth comparing with `current`, or nil when it is unknown:
--- a test build looks at every published version, a release only at releases.
function M.latest_version(force, now, current)
    now = now or paths.now()
    local cache = read_cache()
    local checked = type(cache.checked_at) == "number" and cache.checked_at or nil
    local latest, release = M.canonical(cache.latest), M.canonical(cache.release)
    local interval = latest and M.CHECK_INTERVAL or M.FAILURE_INTERVAL
    if force or not checked or now - checked < 0 or now - checked >= interval then
        local ok, tags = pcall(M.fetch_tags)
        if ok then
            latest, release = M.newest(tags)
            if not latest then ok, tags = false, "No release tag" end
        end
        if not ok then
            log.info("Update check failed: " .. tostring(tags))
            paths.write_atomic(cache_path(), json.encode({ checked_at = now }, 2))
            return nil
        end
        paths.write_atomic(cache_path(), json.encode({ checked_at = now, latest = latest, release = release }, 2))
    end
    if (M.canonical(current) or ""):find("-", 1, true) then return latest end
    return release
end

M.platform = paths.is_windows and "windows" or "linux"

--- A short operating system description, e.g. "SteamOS 3.6.19" or "Windows".
function M.os_version()
    if paths.is_windows then return "Windows" end
    local text = paths.try_read("/etc/os-release")
    if not text then return "Linux" end
    local fields = {}
    for line in text:gmatch("[^\r\n]+") do
        local key, value = line:match("^([^=]+)=(.*)$")
        if key then fields[key] = value:gsub("^%s+", ""):gsub("%s+$", ""):gsub('^"', ""):gsub('"$', "") end
    end
    local name = fields.NAME or ""
    local version = fields.VERSION_ID or fields.BUILD_ID or ""
    local described = (name .. " " .. version):gsub("^%s+", ""):gsub("%s+$", "")
    if described ~= "" then return described end
    return fields.PRETTY_NAME or "Linux"
end

return M
