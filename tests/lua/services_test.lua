local shim = require("shim")
local json = require("cd_json")
local catalog = require("cd_catalog")
local log = require("cd_log")
local paths = require("cd_paths")
local rpc = require("cd_rpc")

local function ok(body) return { status = 200, body = json.encode(body) } end
local function webapi(id) return "https://api.steamcmd.net/v1/info/" .. id end
local STORE = "https://store.steampowered.com/api/appdetails?appids=10&filters=basic"

local function app(name, extra)
    local data = { common = { name = name } }
    for key, value in pairs(extra or {}) do data[key] = value end
    return data
end

test("the catalog combines the depot list with the store page", function()
    shim.fresh_data()
    shim.respond[webapi("10")] = ok({ status = "success", data = { ["10"] = app("Game", {
        extended = { listofdlc = "20, 30" },
        depots = { ["11"] = { dlcappid = "20" }, ["12"] = { name = "base" }, branches = { public = { buildid = "7" } } },
    }) } })
    shim.respond[STORE] = ok({ ["10"] = { success = true, data = { dlc = json.array({ 30, 40 }) } } })
    shim.respond[webapi("20")] = ok({ status = "success", data = { ["20"] = app("Twenty") } })
    shim.respond[webapi("30")] = ok({ status = "success", data = { ["30"] = app("Thirty") } })
    local page = catalog.get_page("10", false)
    equal(page.success, true)
    equal(page.cached, false)
    equal(page.names_pending, 0)
    equal(page.dlcs, { { id = "20", name = "Twenty", has_depot = true }, { id = "30", name = "Thirty", has_depot = false },
        { id = "40", name = "40", has_depot = false } })
    -- A second look inside ten minutes costs no request.
    local asked = #shim.requests
    equal(catalog.get_page("10", false).cached, true)
    equal(#shim.requests, asked)
    equal(#catalog.cached_page("10").dlcs, 3)
end)

test("a partial anonymous answer is not published as a complete catalog", function()
    shim.fresh_data()
    shim.respond[webapi("10")] = ok({ status = "success", data = { ["10"] = app("Game", { _missing_token = true }) } })
    local page = catalog.get_page("10", false)
    equal(page.success, false)
    equal(page.error_code, "catalog_unavailable")
    equal(page.cached, false)
    -- The store page alone is enough, but depots are then unknown.
    shim.respond[STORE] = ok({ ["10"] = { success = true, data = { dlc = json.array({ 20 }) } } })
    page = catalog.get_page("10", true)
    equal(page.success, true)
    equal(page.dlcs, { { id = "20", name = "20", has_depot = json.null } })
end)

test("names beyond the time budget are reported as pending and picked up next time", function()
    shim.fresh_data()
    shim.respond[webapi("10")] = ok({ status = "success", data = { ["10"] = app("Game", { extended = { listofdlc = "21,22" } }) } })
    shim.respond[webapi("21")] = ok({ status = "success", data = { ["21"] = app("One") } })
    shim.respond[webapi("22")] = ok({ status = "success", data = { ["22"] = app("Two") } })
    local budget = catalog.NAME_BUDGET_SECONDS
    catalog.NAME_BUDGET_SECONDS = -1
    local page = catalog.get_page("10", false)
    equal(page.names_pending, 2)
    equal(page.dlcs[1].name, "21")
    catalog.NAME_BUDGET_SECONDS = budget
    page = catalog.get_page("10", false)
    equal(page.names_pending, 0)
    equal({ page.dlcs[1].name, page.dlcs[2].name }, { "One", "Two" })
end)

test("offline, the saved catalog is returned with a failure", function()
    shim.fresh_data()
    equal(catalog.get_page("10", false), { success = false, cached = false, error_code = "catalog_unavailable", error = "No app information" })
end)

test("the log redacts homes and secrets, folds tracebacks and exports", function()
    shim.fresh_data()
    local home = shim.tempdir()
    paths.home_override = home
    equal(log.redact("/home/deck/x and C:\\Users\\Someone\\y and " .. home .. "/z"), "~/x and ~\\y and ~/z")
    equal(log.redact("GET https://example.com/a?key=1&b=2 done"), "GET https://example.com/a?*** done")
    equal(log.redact("sent Bearer abc.def"), "sent Bearer ***")
    equal(log.redact("api_key=abc123, 'token': 'xyz'"), "api_key=***, 'token': '***'")
    equal(log.redact("monkey business"), "monkey business")

    log.info("first")
    log.error("boom\nstack line 1\nstack line 2")
    log.frontend("warning", "seen by user")
    log.frontend("info", "[user] did a thing: done")
    local entries = rpc.get_log(10)
    equal(#entries, 4)
    equal({ entries[1].level, entries[1].message }, { "INFO", "first" })
    equal(entries[2].message, "boom\nstack line 1\nstack line 2")
    equal({ entries[3].level, entries[3].message }, { "WARNING", "[frontend] seen by user" })
    equal(entries[4].message, "[user] did a thing: done")
    equal(#rpc.get_log(1), 1)

    equal(rpc.get_log_export_directory(), home)
    local exported = rpc.export_log("")
    truthy(exported:match("^~/Downloads/creamdeck%-log%-%d+%-%d+%.log$"), exported)
    truthy(shim.read(home .. exported:sub(2)):find("INFO first", 1, true))
    equal(raises(function() log.export("relative") end), "Not a folder: relative")
    rpc.clear_log()
    equal(#rpc.get_log(10), 1) -- the "Clear the log" action itself
    paths.home_override = nil
end)

test("the log rotates by size", function()
    shim.fresh_data()
    local limit = log.MAX_BYTES
    log.MAX_BYTES = 200
    for index = 1, 12 do log.info("entry " .. index .. " " .. string.rep("x", 40)) end
    log.MAX_BYTES = limit
    truthy(paths.is_file(log.path() .. ".1"))
    truthy(paths.is_file(log.path() .. ".2"))
    truthy(not paths.is_file(log.path() .. ".5"))
end)

test("update info reports the bundled version and the platform", function()
    shim.fresh_data()
    local info = json.decode(rpc.dispatch("get_update_info", "[false]"), true).value
    truthy(info.current:match("^%d+%.%d+%.%d+"), info.current)
    equal(info.latest, json.null)
    truthy(info.platform == "windows" or info.platform == "linux")
end)
