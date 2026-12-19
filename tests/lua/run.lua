--- Runs every tests/lua/*_test.lua under Neovim's LuaJIT:  nvim -l tests/lua/run.lua [filter]
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local shim = require("shim")

local filter = arg and arg[1]
local passed, failures = 0, {}

--- Register and run one test. A failure is reported with its traceback.
function test(name, body)
    if filter and not name:find(filter, 1, true) then return end
    shim.respond, shim.requests, shim.assets = {}, {}, {}
    local ok, problem = xpcall(body, debug.traceback)
    shim.cleanup()
    if ok then
        passed = passed + 1
    else
        failures[#failures + 1] = name .. "\n" .. tostring(problem)
        io.stdout:write("FAIL " .. name .. "\n")
    end
end

local function show(value)
    if type(value) == "table" then return vim.inspect(value) end
    return tostring(value)
end

function equal(actual, expected, message)
    if not vim.deep_equal(actual, expected) then
        error((message and message .. ": " or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
    end
end

function truthy(value, message)
    if not value then error(message or "expected a true value", 2) end
end

--- Runs `body` and returns what it raised; fails when it raises nothing.
function raises(body)
    local ok, problem = pcall(body)
    if ok then error("expected an error", 2) end
    return problem
end

local files = vim.fn.sort(vim.fn.glob(here .. "/*_test.lua", false, true))
for _, file in ipairs(files) do dofile(file) end

for _, failure in ipairs(failures) do io.stdout:write("\n" .. failure .. "\n") end
io.stdout:write(string.format("\n%d passed, %d failed\n", passed, #failures))
os.exit(#failures == 0 and 0 or 1)
