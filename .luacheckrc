-- Lint config for the cmdpalette plugin, aligned with KOReader's own
-- .luacheckrc (vendor/koreader/.luacheckrc): luajit std, no self nagging.
unused_args = false
std = "luajit"
self = false

globals = {
    "G_reader_settings",
    "G_defaults",
    "table.pack",
    "table.unpack",
}

read_globals = {
    "_ENV",
}

exclude_files = {
    "lib/mobdebug.lua", -- vendored mobdebug
    "tests/luaunit.lua", -- vendored LuaUnit (BSD): third-party code, not our lint style
    "vendor/", -- vendored KOReader core copy, linted upstream
}

-- Test suite: LuaUnit discovers Test* tables in _G.
files["tests/test_matcher.lua"] = {
    globals = { "TestMatcher" },
}
