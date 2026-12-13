# koreader-cmdpalette

Command palette plugin for [KOReader](https://github.com/koreader/koreader):
one searchable dialog to run **any** KOReader menu action — no more digging
through nested touch menus.

Works on any KOReader platform, tested on PocketBook Verse Pro (PB634).
No root / jailbreak required.

## Install

1. Grab `cmdpalette.koplugin` from releases (or clone this repo).
2. Copy the folder to `applications/koreader/plugins/` on your KOReader device
   (Kindle: `koreader/plugins/`, Kobo: `.adds/koreader/plugins/`).
3. Restart KOReader.

## Use

- Menu → Tools → **Command palette** (location: `more_tools`).
- Type to filter; tap a result to run it.
- Assignable to gestures: the action is registered as
  **Open command palette** (`cmdpalette_open`) in the gesture dispatcher.

## Features

- Harvests every executable menu entry of the current context
  (reader **and** file manager), with breadcrumb path shown per result.
- Live filtering as you type (`edited_callback` + `Menu:switchItemTable`,
  no widget rebuild → fewer e-ink refreshes).
- Subsequence matching (type `tbm` → "Toggle bookmark"), substring hits
  ranked first; breadcrumbs are searchable too.
- Remembers the last query between launches.
- Result list capped (30) to stay e-ink friendly.

## Development

```
vendor/koreader/        # shallow clone of KOReader (API reference + emulator)
plugins/cmdpalette.koplugin/
  main.lua              # plugin entry, menu + dispatcher registration
  palette.lua           # UI: InputDialog + live results Menu
  matcher.lua           # pure scoring/filter logic (unit-tested)
tests/test_matcher.lua  # luajit tests/test_matcher.lua
```

Tooling (no root required):

- `make lint` — luacheck (KOReader's canonical linter, `std = luajit`)
- `make fmt` / `make fmt-check` — StyLua (`call_parentheses = "Input"`,
  to keep the codebase's `Foo:new{...}` style)
- `make test` — matcher unit tests on LuaJIT
- `make install MOUNT=/path/to/reader` — copy to a USB-mounted KOReader

Run in the desktop emulator for fast iteration: `cd vendor/koreader && ./kodev run`.

## License

MIT
