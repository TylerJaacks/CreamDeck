local json = require("cd_json")
local sha256 = require("cd_sha256")
local vdf = require("cd_vdf")
local update = require("cd_update")
local shim = require("shim")

test("sha256 matches the standard vectors", function()
    equal(sha256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    equal(sha256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    equal(sha256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    equal(sha256.hex(string.rep("a", 1000000)), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    -- Lengths around the padding boundary.
    equal(sha256.hex(string.rep("x", 55)), vim.fn.sha256(string.rep("x", 55)))
    equal(sha256.hex(string.rep("x", 56)), vim.fn.sha256(string.rep("x", 56)))
    equal(sha256.hex(string.rep("x", 64)), vim.fn.sha256(string.rep("x", 64)))
end)

test("sha256 of a bundled binary matches an independent implementation", function()
    local data = shim.read(shim.repository .. "/resources/CreamAPI/steam_api.dll")
    local path = shim.repository .. "/resources/CreamAPI/steam_api.dll"
    local expected = vim.fn.system({ "sha256sum", path }):match("%x+")
    truthy(expected and #expected == 64, "sha256sum is needed for this test")
    equal(sha256.hex(data), expected)
end)

test("json keeps arrays, objects and nulls apart", function()
    local text = '{"a":[],"b":{},"c":null,"d":[1,null,"x"],"e":"\\u00e9\\ud83d\\ude00\\n","f":-1.5e2,"g":true}'
    local value = json.decode(text)
    truthy(json.is_array(value.a))
    truthy(not json.is_array(value.b))
    equal(value.c, nil)
    equal(value.d[2], json.null)
    equal(value.e, "é😀\n")
    equal(value.f, -150)
    equal(json.encode(value), '{"a":[],"b":{},"d":[1,null,"x"],"e":"é😀\\n","f":-150,"g":true}')
    equal(json.decode(text, true).c, json.null)
    equal(json.encode({ list = json.array({}), map = {} }, 2), '{\n  "list": [],\n  "map": {}\n}')
    equal(json.encode({ id = 3489700000 }), '{"id":3489700000}')
    equal(json.encode("a\1\"\\"), '"a\\u0001\\"\\\\"')
end)

test("json rejects malformed documents", function()
    for _, text in ipairs({ "", "{", '{"a":}', "[1,]", '{"a":1} x', '"open', "nul", '{"a" 1}' }) do
        local value, problem = json.try_decode(text)
        equal(value, nil, text)
        truthy(problem, text)
    end
end)

test("vdf parses library and manifest documents", function()
    local folders = vdf.parse([["libraryfolders"
{
	"0"
	{
		"path"		"C:\\Program Files (x86)\\Steam"
		"apps" { "228980" "1" }
	}
	// a comment
	"1" { "path" "/run/media/deck/SD" }
}]])
    equal(vdf.get_child(folders, "LibraryFolders", "0", "PATH"), "C:\\Program Files (x86)\\Steam")
    equal(vdf.get_child(folders, "libraryfolders", "1", "path"), "/run/media/deck/SD")
    equal(vdf.get_child(folders, "libraryfolders", "9", "path"), nil)
    equal(vdf.parse('"AppState" { "name" "x"'), {})
    equal(vdf.parse(string.rep('"a" {', 5000)), {})
end)

test("versions compare numerically and test builds stay with testers", function()
    truthy(update.newer("1.0.10", "1.0.9"))
    truthy(not update.newer("1.0.9", "1.0.9"))
    truthy(not update.newer("1.0.8", "1.0.9"))
    truthy(update.newer("v1.1", "1.0.9"))
    truthy(not update.newer("1.0.10-test", "1.0.9"))
    truthy(update.newer("1.0.10-test2", "1.0.10-test"))
    truthy(update.newer("1.0.10-test10", "1.0.10-test2"))
    truthy(update.newer("1.0.10", "1.0.10-test"))
    truthy(not update.newer(nil, "1.0.9"))
    truthy(not update.newer("garbage", "1.0.9"))
    equal(update.canonical("v1.20"), "1.2.0")
    equal(update.canonical("1.2"), "1.2.0")
    equal(update.canonical(" V1.0.7-test "), "1.0.7-test")
    equal(update.canonical("1..2"), nil)
    equal({ update.newest({ "v1.0.2", "v1.0.10-test", "v1.0.9", "junk" }) }, { "1.0.10-test", "1.0.9" })
end)

test("the update check asks at most daily and retries failures hourly", function()
    shim.fresh_data()
    local calls, tags = 0, { "v1.0.9", "v1.1.0" }
    local original = update.fetch_tags
    update.fetch_tags = function()
        calls = calls + 1
        if not tags then error("offline", 0) end
        return tags
    end
    equal(update.latest_version(false, 1000, "1.0.9"), "1.1.0")
    equal(update.latest_version(false, 1000 + 3600, "1.0.9"), "1.1.0")
    equal(calls, 1)
    tags = nil
    equal(update.latest_version(false, 1000 + 86400, "1.0.9"), nil)
    equal(update.latest_version(false, 1000 + 86400 + 60, "1.0.9"), nil)
    equal(calls, 2)
    tags = { "v1.2.0" }
    equal(update.latest_version(false, 1000 + 86400 + 3600, "1.0.9"), "1.2.0")
    equal(calls, 3)
    update.fetch_tags = original
end)
