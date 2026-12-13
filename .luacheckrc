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
    "plugins/cmdpalette.koplugin/lib/*.lua", -- vendored mobdebug
}
