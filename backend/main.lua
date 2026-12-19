--- CreamDeck's Millennium backend: the entry point and its one RPC function.
local millennium = require("millennium")
local log = require("cd_log")
local rpc = require("cd_rpc")

---@ffi
--- Every backend call goes through here. JSON in and JSON out keeps lists,
--- nested tables and nulls exact, whatever the bridge does with other types.
---@param method string the name of a method in cd_rpc
---@param payload string its arguments, as a JSON array
---@return string result `{"ok":true,"value":...}` or `{"ok":false,"error":"..."}`
function creamdeck_rpc(method, payload)
    return rpc.dispatch(method, payload)
end

local function on_load()
    -- Millennium waits for ready(); a logging problem must not hold it up.
    pcall(log.info, "CreamDeck v" .. rpc.version() .. " started (Millennium " .. tostring(millennium.version()) .. ")")
    millennium.ready()
end

local function on_frontend_loaded()
end

local function on_unload()
    pcall(log.info, "plugin unloaded")
end

return {
    on_load = on_load,
    on_frontend_loaded = on_frontend_loaded,
    on_unload = on_unload,
}
