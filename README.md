# cmdpalette.koplugin

Command palette plugin for [KOReader](https://github.com/koreader/koreader):
one searchable dialog to run **any** KOReader menu action — no more digging
through nested touch menus.

Works on any KOReader platform, tested on PocketBook Verse Pro (PB634).

![Command palette on PocketBook PB634](docs/screenshot.png)
![Filtering for "night" with matched chars highlighted](docs/screenshot-filtering.png)

## Related

- **[debugtools.koplugin](https://github.com/so1e1/debugtools.koplugin)** —
  a single toggle for Wi-Fi + HTTP inspector + SSH, the debugging companion
  to this plugin. Separate repo, own README.

## Compatible devices

Tested on:

- PocketBook Verse Pro (PB634) — full workflow: opening, filtering,
  running commands, virtual keyboard hide, bottom-right corner gesture.

## Install

1. Download `cmdpalette.koplugin.zip` from
   [releases](https://github.com/so1e1/koreader-command-palette/releases)
   and unpack it (or clone this repo).
2. Copy the `cmdpalette.koplugin` folder to `applications/koreader/plugins/`
   on your KOReader device (Kindle: `koreader/plugins/`,
   Kobo: `.adds/koreader/plugins/`).
3. Restart KOReader.

## Use

- Menu → Tools → **Command palette** (location: `more_tools`), the default
  **tap the bottom-right corner** gesture, or `Ctrl+P` on devices with a
  keyboard.
- Type to filter; results update as you type (0.5 s debounce, Enter applies
  instantly); tap a result to run it.
- Keyboard: ↑/↓ move the selection, Enter runs the selected result,
  PgUp/PgDown page the list, Escape (or the ✕ button) closes.
- Assignable to gestures: the action is registered as
  **Open command palette** (`cmdpalette_open`) in the gesture dispatcher.
  Ships with a default: **tap the bottom-right corner** (reader and
  file manager). The default is only applied when that gesture is free and
  `cmdpalette_open` is not assigned anywhere; change it in
  Tools → Gesture manager. (A tap is used as the default because
  double-tap gestures are disabled by KOReader's default settings.)

## Features

- Harvests every executable menu action of the current context
  (reader **and** file manager) and drops setting variants — choice
  (radio) entries, file-extension toggles, in-setting "About …" help —
  leaving ~1,000 actual commands; the menu breadcrumb path is shown as
  secondary text under each result.
- Live filtering as you type (`Menu:switchItemTable`, no widget rebuild
  → fewer e-ink refreshes).
- [fzy](https://github.com/swarn/fzy-lua) fuzzy matching (vendored,
  pure Lua, MIT): substring hits rank first, word-boundary and consecutive
  matches are favored (type `tbm` → "Toggle bookmark"). Matching runs
  against the item titles only — breadcrumbs stay out of the results.
- Every matched character is highlighted in the result titles — including
  sparse subsequence matches — via TextBoxWidget's own per-char highlight
  machinery.
- Dynamic line wrapping for long titles (item height follows the text,
  10-line cap as a safety net).
- Opens with an empty query every time.
- Result list capped (30) to stay e-ink friendly.
- **Frecency ranking (zoxide-style)**: commands you run often *and*
  recently float to the top when the query is empty. Usage history is
  kept per menu path in the device settings; recency decays over a week
  (`boost = ln(1 + uses) × 2 / (1 + age_days / 7)`), so what matters
  most is what you run lately — just like zoxide.
- A **Hide KB** button next to the ✕ dismisses the on-screen keyboard
  (useful on touch-only devices where the keyboard covers half the
  results); tapping the input again brings it back.

## Development

```
vendor/koreader/        # shallow clone of KOReader (API reference + emulator)
main.lua                # plugin entry, menu + dispatcher registration
palette.lua             # UI: InputDialog + live results Menu
matcher.lua             # pure scoring/filter logic (unit-tested)
tests/test_matcher.lua  # LuaUnit suite: luajit tests/test_matcher.lua
```

Tooling (no root required):

- `make lint` — selene over the plugin sources
- `make fmt` / `make fmt-check` — StyLua (`call_parentheses = "Input"`,
  to keep the codebase's `Foo:new{...}` style)
- `make check` — fmt-check + lint
- `make test` — matcher unit tests (LuaUnit, vendored in `tests/`, zero
  deps, BSD)
- `make install MOUNT=/path/to/reader` — copy to a USB-mounted KOReader

Run in the desktop emulator for fast iteration: `cd vendor/koreader && ./kodev run`.

This repo is included in [koreader/contrib](https://github.com/koreader/contrib)
as a git submodule (`cmdpalette.koplugin`).

## Performance

Measured on a PocketBook e-ink reader (single-core ARM @ ~1 GHz, 512 MB RAM,
LuaJIT 2.1) with `require("ui/time")` inside the running UI loop; numbers vary
roughly ±15 % between runs, and the first run after a cold start is slower.

The palette harvests every executable menu action of the current context
(~1,800 raw entries) and drops setting variants — choice (radio) entries,
file-extension toggles, in-setting "About …" help — leaving ~970 actual
commands. Fuzzy filter, whole-word query:

| Stage | Time |
|---|---|
| Baseline (DP matrix computed twice per match) | 92 ms |
| Single DP pass (positions() returns the score) | 56 ms |
| Byte-wise fzy + pre-lowered keys + original-case bonuses | 43 ms |
| Variant filtering shrinks the pool to ~970 | 26 ms |

The prefix survivor cache narrows the pool as the query grows: `book` scores
the full ~970-entry pool (46 hits), `bookm` 21 survivors. Opening the palette
(incl. lazy `tab_item_table` build and frecency sort):

| Stage | Time |
|---|---|
| First open (cold harvest + sort) | ~155 ms |
| Reopen (cached harvest + memoized order) | ~130 ms |

Static priority weighting and frecency boost add ~10 ms per open; the empty
query order is memoized and rebuilt only after a command is run.

To reproduce: enable the `dev_cmdpalette_debug` KOReader setting — each palette
open appends stage timings (`collect`, `boost`, `widgets`, `first_filter`,
`total`) to `/tmp/pal_bench.log`. The flag is off by default and inert on
devices.

## License

MIT
