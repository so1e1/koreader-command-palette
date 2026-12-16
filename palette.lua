-- Command palette UI: full-screen modal — search line on top, results below.

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local Input = require("device").input
local Device = require("device")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconButton = require("ui/widget/iconbutton")
local Button = require("ui/widget/button")
local RightContainer = require("ui/widget/container/rightcontainer")
local LineWidget = require("ui/widget/linewidget")
local FocusManager = require("ui/widget/focusmanager")
local InputContainer = require("ui/widget/container/inputcontainer")
local InfoMessage = require("ui/widget/infomessage")
local InputText = require("ui/widget/inputtext")
local Menu = require("ui/widget/menu")
local Screen = require("device").screen
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local util = require("util")
local T = require("ffi/util").template
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local matcher = require("matcher")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")

local Palette = {}

-- Per-character highlight of fzy-matched chars in result items: reuse the
-- widget's own selection machinery (getX/getNonXtextHighlightRects) so even
-- non-substring (subsequence) match positions get highlight rectangles.
-- Gated on an instance field, so every other TextBoxWidget is unaffected.
if not TextBoxWidget._cmdpalette_render_patched then
    TextBoxWidget._cmdpalette_render_patched = true
    local orig_render_text = TextBoxWidget._renderText
    TextBoxWidget._renderText = function(self, start_row_idx, end_row_idx)
        -- render the text first: per-char glyph metrics only exist after it
        orig_render_text(self, start_row_idx, end_row_idx)
        if not self.cmdpalette_match_ranges then
            return
        end
        local rects = {}
        local end_line = math.min(
            self.virtual_line_num + (self.lines_per_page or 0) - 1,
            #self.vertical_string_list
        )
        for _, range in ipairs(self.cmdpalette_match_ranges) do
            local range_rects
            if self.use_xtext then
                range_rects =
                    self:getXtextHighlightRects(range[1], range[2], self.virtual_line_num, end_line)
            else
                range_rects = self:getNonXtextHighlightRects(
                    range[1],
                    range[2],
                    self.virtual_line_num,
                    end_line
                )
            end
            for _, rect in ipairs(range_rects) do
                rects[#rects + 1] = rect
            end
        end
        -- paint over the rendered text, same way _renderText paints
        -- self.highlight_rects
        for _, rect in ipairs(rects) do
            self._bb:darkenRect(rect.x, rect.y, rect.w, rect.h, self.highlight_lighten_factor)
        end
    end
end

-- Depth cap mirroring TouchMenu:search (its menu max depth is 6).
local MAX_MENU_DEPTH = 10
-- Keep the result list small: e-ink repaints are slow.
local MAX_RESULTS = 60
-- The currently open full-screen modal, if any.
local active_modal
-- Harvest cache, invalidated when the menu tree root changes (see
-- Palette.open) and after a command runs (usage → new frecency order).
local cache = { source = nil, entries = nil, sorted = nil }

local function entry_text(item)
    if item.text_func then
        local ok, t = pcall(item.text_func)
        if ok then
            return t
        end
        return nil
    end
    return item.text
end

local function entry_enabled(item)
    if item.enabled == false then
        return false
    end
    if item.enabled_func then
        local ok, v = pcall(item.enabled_func)
        if ok and v == false then
            return false
        end
    end
    return true
end

--- Walk a menu_items tree and collect executable leaves.
-- @treturn array of { text, path, callback }
local function harvest(item_table, breadcrumb, depth, out)
    if depth > MAX_MENU_DEPTH then
        return
    end
    for _, item in ipairs(item_table) do
        if type(item) == "table" and not item.ignored_by_menu_search then
            local text = entry_text(item)
            if text then
                local path = breadcrumb and (breadcrumb .. " › " .. text) or text
                if item.callback and entry_enabled(item) then
                    -- The palette lists commands, not setting variants:
                    --  * radio items are choice entries ("./docsettings",
                    --    "Abkhaz (ab)") — meaningless outside their parent
                    --    menu; structural flag, locale-independent
                    --  * file-extension toggles under "Associate file
                    --    extensions" read as garbage out of context
                    --  * "About <feature>" items are in-setting documentation,
                    --    reachable from the setting itself; a bare "About"
                    --    (Help, per-module) stays. The last two match en-US
                    --    menu texts: on localized KOReader they simply remain.
                    local keep = not item.radio
                        and not (breadcrumb
                            and breadcrumb:find("Associate file extensions", 1, true))
                        and not text:find("^About ")
                    if keep then
                        local e = {
                            text = text,
                            path = breadcrumb,
                            callback = item.callback,
                            _item = item,
                            -- pre-lowered text for the filter; Utf8Proc handles
                            -- non-ASCII (string.lower is ASCII-only)
                            _lower = Utf8Proc.lowercase(text),
                        }
                        table.insert(out, e)
                    end
                end
                local sub = item.sub_item_table
                if item.sub_item_table_func then
                    local ok, t = pcall(item.sub_item_table_func)
                    sub = ok and t or nil
                end
                if sub == nil and type(item[1]) == "table" then
                    -- MenuSorter nodes keep their children in the item's own array part
                    sub = item
                end
                if type(sub) == "table" and not sub.ignored_by_menu_search then
                    harvest(sub, path, depth + 1, out)
                end
            elseif type(item[1]) == "table" then
                -- section without text (MenuSorter wrapper): recurse into children
                harvest(item, breadcrumb, depth + 1, out)
            end
        end
    end
end

--- Collect executable entries from a menu_items tree.
--
-- Every entry gets a `_static_priority`:
--   * popular commands get a small positive head start (see
--     DEFAULT_PRIORITIES), so an empty query shows useful actions
--     before the long tail of settings;
--   * choice sub-trees (dictionary download lists, translation language
--     pickers, file extension association) and "setting: value" items
--     get negative priorities — they are reachable by typing, they just
--     do not deserve top-60 slots with an empty query;
--   * anything else defaults to 0.
--
-- Static priority contributes 10x less than usage history (see
-- matcher.filter): one actual use outranks any built-in promotion.
-- Per-command overrides/additions: settings key `cmdpalette_priorities`,
-- a map of entry key ("path › text" / "text") → number, added at full
-- weight so the user can push a command anywhere they want.

local DEFAULT_PRIORITIES = {
    -- navigation
    ["Table of contents"] = 10,
    ["Bookmarks"] = 10,
    ["Book map"] = 9,
    ["Go to page"] = 9,
    ["Skim document"] = 9,
    ["Fulltext search"] = 9,
    ["Dictionary lookup"] = 9,
    -- display / light
    ["Night mode"] = 8,
    ["Frontlight"] = 8,
    -- common actions
    ["Favorites"] = 7,
    ["Autoturn"] = 7,
    ["Book information"] = 6,
    ["Vocabulary builder"] = 6,
    ["Dictionary lookup history"] = 5,
    -- plugins / sync
    ["News downloader (RSS/Atom) > Sync news feeds"] = 5,
    ["News downloader (RSS/Atom) > Go to news folder"] = 5,
    ["Wallabag > Download new articles from server"] = 5,
    ["Calibre > Connect"] = 5,
    -- system
    ["Network > Wi-Fi connection"] = 5,
    ["Network > SSH server > SSH server"] = 4,
    ["Exit > Restart KOReader"] = 4,
    ["Exit > Reboot the device"] = 3,
    ["Exit > Power off"] = 3,
}

-- Choice subtrees: hundreds of one-shot "pick a value" leaves that are
-- useful to type for, never to browse. Strongly demoted.
local DEMOTED_PREFIXES = {
    "Settings > Dictionary settings > Download dictionaries",
    "Settings > Translation settings > Translate from:",
    "Settings > Translation settings > Translate to:",
    "Device > Associate file extensions",
    "Language",
    "Device > Keyboard > Keyboard layouts:",
}

local function entry_key(e)
    return (e.path and e.path .. " › " .. e.text) or e.text
end

local function static_priority(path, text)
    local key = path and (path .. " › " .. text) or text
    local user = G_reader_settings:readSetting("cmdpalette_priorities")
    if user and user[key] ~= nil then
        return user[key]
    end
    local default = DEFAULT_PRIORITIES[key]
    if default then
        return default
    end
    -- "setting: value" items browse worse than they search
    if text:find(": ") then
        return -5
    end
    if path then
        for _, prefix in ipairs(DEMOTED_PREFIXES) do
            if path:sub(1, #prefix) == prefix then
                return -30
            end
        end
    end
    return 0
end

function Palette.collect_entries(menu_items)
    local entries = {}
    if menu_items then
        harvest(menu_items, nil, 0, entries)
    end
    for _, e in ipairs(entries) do
        e._static_priority = static_priority(e.path, e.text)
    end
    return entries
end

--- Open the full-screen palette over a menu_items tree.
-- @param menu_items root table (e.g. self.ui.menu.tab_item_table)
-- @param on_close optional callback invoked when the palette is dismissed
function Palette.open(menu_items, on_close)
    if active_modal then
        return
    end
    -- Kernel-practice cache: the core builds menu.tab_item_table once and
    -- keeps it (setUpdateItemTable on explicit events); harvest the palette
    -- list from that same table only when the root reference changes
    -- (menu rebuild, mode switch, restart). Cached entries share the
    -- core's strings and callbacks — no data duplication.
    if not cache.entries or cache.source ~= menu_items then
        cache.entries = Palette.collect_entries(menu_items)
        cache.source = menu_items
        cache.sorted = nil
    end
    local entries = cache.entries
    -- TouchMenu practice: text_func items (e.g. state labels) are evaluated
    -- on every display, so refresh cached texts instead of snapshotting them.
    local text_changed = false
    for _, e in ipairs(entries) do
        local item = e._item
        if item and item.text_func then
            local t = entry_text(item)
            if t and t ~= e.text then
                e.text = t
                e._lower = Utf8Proc.lowercase(t)
                text_changed = true
            end
        end
    end
    if text_changed then
        cache.sorted = nil -- frecency keys follow the (possibly new) texts
    end
    -- bench instrumentation, only with G_reader_settings dev_cmdpalette_debug=true
    local bench
    if G_reader_settings:isTrue("dev_cmdpalette_debug") then
        -- uses KOReader's own time helpers (frontend/ui/time.lua), monotonic clock
        local time_mod = require("ui/time")
        local _bench_f = io.open("/tmp/pal_bench.log", "a")
        local _t = time_mod.now()
        if _bench_f then
            _bench_f:write("=== open ===\n")
        end
        bench = function(stage)
            if _bench_f then
                _bench_f:write(string.format("%s=%.0fms\n", stage, time_mod.to_ms(time_mod.since(_t))))
                _bench_f:flush()
                _t = time_mod.now()
            end
        end
    else
        bench = function() end
    end
    bench("collect")
    -- zoxide-style frecency: frequently/recently used items rank higher
    local usage = G_reader_settings:readSetting("cmdpalette_usage") or {}
    local now = os.time()
    for _, e in ipairs(entries) do
        e._freq_boost = matcher.boost(usage[entry_key(e)], now)
    end
    bench("boost")
    if #entries == 0 then
        UIManager:show(InfoMessage:new({ text = _("No menu actions found for this context.") }))
        return
    end

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    -- header row (close button) height, needed by the results menu sizing
    local header_height = Screen:scaleBySize(32) + 2 * Size.padding.small
    local current_first -- top filtered entry, executed by Enter
    local modal = nil -- assigned below, referenced by closures
    local results_menu
    local input_text -- assigned below, referenced by its own closures

    local function run_entry(e)
        -- frecency bookkeeping: bump count/last-use, persist in settings
        local key = entry_key(e)
        local u = usage[key] or { c = 0, t = 0 }
        u.c = u.c + 1
        u.t = os.time()
        usage[key] = u
        G_reader_settings:saveSetting("cmdpalette_usage", usage)
        -- usage changed → frecency order changes on the next open
        cache.sorted = nil
        modal:onClose()
        -- Some menu callbacks assume a TouchMenu context and may error on
        -- nil arguments; a foreign bug must not take KOReader down.
        local ok, err = pcall(e.callback)
        if not ok then
            require("logger").err("cmdpalette: command failed:", err)
            UIManager:show(InfoMessage:new({
                text = T(_("Command failed: %1"), tostring(err)),
                timeout = 5,
            }))
        end
    end

    local function build_result_items(filtered)
        local content_width = screen_w - 2 * Size.padding.fullscreen
        local items = {}
        for i, e in ipairs(filtered) do
            -- fzy matched byte offsets -> 1-based char positions, merged
            -- into [start, end] ranges for per-range highlight rects.
            local match_ranges
            if e._match_indices then
                match_ranges = {}
                for _, byte_idx in ipairs(e._match_indices) do
                    local char_idx = #util.splitToChars(e.text:sub(1, byte_idx - 1)) + 1
                    local last = match_ranges[#match_ranges]
                    if last and char_idx == last[2] + 1 then
                        last[2] = char_idx
                    else
                        match_ranges[#match_ranges + 1] = { char_idx, char_idx }
                    end
                end
            end
            local items_entry = {
                text = e.text,
                callback = function()
                    run_entry(e)
                end,
                -- original harvested entry, used by on_enter so Enter runs
                -- run_entry once (item.callback would recurse through it)
                _entry = e,
                -- consumed by apply_match_highlights (via Menu.updateItems)
                _matched_ranges = match_ranges,
            }
            if e.path and e.path ~= e.text then
                -- right-aligned small text; only the direct parent, a long
                -- breadcrumb would overflow single_line and crash makeLine
                local parent = e.path:match("([^›]+)%s*$")
                -- a too-wide mandatory starves the item text (available_width
                -- <= 0 crashes TextBoxWidget makeLine) - drop such labels
                local m = TextWidget:new {
                    text = parent,
                    face = Font:getFace("infont"),
                }
                local mw = m:getWidth()
                m:free()
                if mw < content_width - 2 * Size.padding.fullscreen then
                    items_entry.mandatory = parent
                end
            end
            table.insert(items, items_entry)
            if i >= MAX_RESULTS then
                break
            end
        end
        return items
    end

    local last_filter_query = nil
    -- Full match list of the previous text query; when the next query is a
    -- strict extension of it (fzf practice), only survivors are re-scored.
    local last_matches = nil
    local debounce_action = nil -- pending debounced filter task
    local function update_results(query)
        local filtered
        if query == "" then
            -- Transitioning from a text query: match highlights from the
            -- old query linger on entries (the cached sorted list is reused,
            -- so sort_all's reset does not run). Clear them once per
            -- transition; matches outside the shown window may also carry
            -- stale indices, so walk the full entry list.
            if last_filter_query ~= "" then
                for _, e in ipairs(entries) do
                    e._match_indices = nil
                end
            end
            -- Empty query: no fuzzy pass, just the memoized frecency order
            -- (rebuilt after commands run, which changes the order).
            if not cache.sorted then
                cache.sorted = matcher.sort_all(entries)
            end
            filtered = cache.sorted
        else
            -- Strict extension of the previous query: any item that failed
            -- the previous query cannot match this one, so score survivors
            -- only (fzf's prefix cache). Full list, untruncated — build_
            -- result_items applies MAX_RESULTS on display.
            local pool = entries
            if last_matches
                and last_filter_query ~= ""
                and #query > #last_filter_query
                and query:sub(1, #last_filter_query) == last_filter_query
            then
                pool = last_matches
            end
            filtered = matcher.filter(query, pool)
            last_matches = filtered
        end
        current_first = filtered[1]
        last_filter_query = query
        local items = build_result_items(filtered)
        results_menu:switchItemTable(_("Results"), items)
    end

    results_menu = Menu:new({
        no_title = true,
        is_popout = false, -- square corners; fullscreen modal has no "outside"
        width = screen_w,
        height = screen_h - Screen:scaleBySize(48) - header_height,
        -- dynamic wrap: item height follows its text; cap is a safety net
        single_line = false,
        items_max_lines = 10,
        items_per_page = 10,
        items_font_size = Menu.getItemFontSize(10),
        -- moderate side padding for our items only (left; right stays
        -- KOReader's default ~15px, visually identical)
        items_padding = Screen:scaleBySize(16),
        is_enable_shortcut = false,
        show_parent = modal,
    })
    -- query letters must reach the input field, not execute items
    results_menu.key_events.SelectByShortCut = nil

    -- Highlight matched query characters in result items using TextBoxWidget's
    -- built-in search-term machinery (the same mechanism as in-document search):
    -- a search_term with no exact occurrence simply highlights nothing, so
    -- sparse fzy subsequence matches degrade gracefully to no highlight.
    local function collect_textboxes(widget, out)
        if not widget then
            return
        end
        if getmetatable(widget) == TextBoxWidget then
            table.insert(out, widget)
            return
        end
        for i = 1, #widget do
            collect_textboxes(widget[i], out)
        end
    end
    local function apply_match_highlights(menu)
        local ranges_by_text = {}
        for _, item in ipairs(menu.item_table) do
            if item._matched_ranges then
                ranges_by_text[item.text] = item._matched_ranges
            end
        end
        local boxes = {}
        collect_textboxes(menu.item_group, boxes)
        for _, twb in ipairs(boxes) do
            local ranges = ranges_by_text[twb.text]
            if ranges then
                twb.cmdpalette_match_ranges = ranges
                -- fields were set after init/update already rendered; rerender
                twb:update()
            end
        end
    end
    local orig_update_items = results_menu.updateItems
    results_menu.updateItems = function(self, select_number, no_recalculate_dimen)
        orig_update_items(self, select_number, no_recalculate_dimen)
        apply_match_highlights(self)
    end

    -- Symmetric input field: wrap InputText in our own FrameContainer, so the
    -- outer geometry is explicit: field occupies screen_w - 2*padding.large,
    -- its frame (border+padding) eats into that from the text width.
    local input_border = Size.border.thick
    local input_padding = Size.padding.small
    local input_outer_width = screen_w - 2 * Size.padding.large
    input_text = InputText:new({
        text = "",
        hint = _("Type to filter…"),
        width = input_outer_width - 2 * (input_border + input_padding),
        face = Font:getFace("smallinfofont"),
        focused = true,
        scroll = false,
        margin = 0,
        padding = 0,
        bordersize = 0, -- our wrapper frame draws the border
        parent = modal,
    })
    local input_frame = FrameContainer:new({
        bordersize = input_border,
        padding = input_padding,
        margin = 0,
        color = Blitbuffer.COLOR_DARK_GRAY,
        background = Blitbuffer.COLOR_WHITE,
        input_text,
    })
    -- InputText has no change-callback (edited_callback belongs to InputDialog),
    -- so wrap the text-mutating methods and run the debounced filter on change.
    local function on_input_changed()
        local q = Utf8Proc.lowercase(input_text.text)
        if q == last_filter_query then
            return
        end
        if debounce_action then
            UIManager:unschedule(debounce_action)
        end
        debounce_action = function()
            debounce_action = nil
            update_results(q)
        end
        UIManager:scheduleIn(0.5, debounce_action)
    end
    for _, method in ipairs({ "addChars", "delChar", "delNextChar", "setText" }) do
        local orig = InputText[method]
        input_text[method] = function(self, ...)
            orig(self, ...)
            on_input_changed()
        end
    end
    local function on_enter()
        local q = Utf8Proc.lowercase(input_text.text)
        if debounce_action then
            UIManager:unschedule(debounce_action)
            debounce_action = nil
        end
        -- a highlighted result wins over "top result" and filtering.
        -- getFocusItem returns the MenuItemWidget, which wraps our item
        -- as .entry; our item stores the original harvested entry as
        -- _entry. Running through item.callback would recurse into
        -- run_entry again — run the original entry directly.
        local fi = results_menu:getFocusItem()
        local focused_item = type(fi) == "table" and (fi.entry or fi) or nil
        if focused_item and focused_item._entry then
            run_entry(focused_item._entry)
            return
        end
        if q ~= last_filter_query then
            -- Enter applies the filter immediately
            update_results(q)
        elseif current_first then
            -- repeated Enter runs the top filtered result
            run_entry(current_first)
        end
    end
    -- Enter is handled in the input_text:onKeyPress override below (the
    -- InputText "Press" default inserts a newline and defers enter_callback).

    -- Close button lives in its own header row, visually separated from the
    -- input: same-row placement read as "clear input" while it closes the
    -- whole palette.
    local close_button = IconButton:new({
        icon = "close",
        width = Screen:scaleBySize(40),
        height = Screen:scaleBySize(40),
        -- Enlarge the tap target (~7 mm): on e-ink devices the bare icon is
        -- too small for a finger, and it sits in the top corner where the
        -- thumb reach is worst. IconButton padding widens the tap zone
        -- without growing the drawn icon.
        padding = Screen:scaleBySize(20),
        callback = function()
            modal:onClose()
        end,
    })
    -- Text label reads unambiguously on e-ink; the core VirtualKeyboard has
    -- no built-in hide key, so this is the only affordance users get.
    local keyboard_button = Button:new({
        text = _("Hide KB"),
        callback = function()
            input_text:onCloseKeyboard()
        end,
    })
    local header = RightContainer:new({
        dimen = Geom:new({ w = screen_w, h = header_height }),
        HorizontalGroup:new({
            keyboard_button,
            HorizontalSpan:new({ width = Screen:scaleBySize(8) }),
            close_button,
        }),
    })

    local frame = FrameContainer:new({
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        VerticalGroup:new({
            align = "left",
            header,
            LineWidget:new({
                dimen = Geom:new({ w = screen_w, h = Size.line.thin }),
                background = Blitbuffer.COLOR_GRAY,
                style = "solid",
                orientation = "horiz",
            }),
            VerticalSpan:new({ width = Size.padding.small }),
            HorizontalGroup:new({
                HorizontalSpan:new({ width = Size.padding.large }),
                input_frame,
            }),
            results_menu,
        }),
    })
    frame.dimen = Geom:new({ w = screen_w, h = screen_h })

    modal = InputContainer:new({
        dimen = Geom:new({ w = screen_w, h = screen_h }),
        name = "cmdpalette_modal",
    })
    -- Like InputDialog (inputdialog.lua:125): while the virtual keyboard is
    -- shown it sits on top of the window stack, and unconsumed taps are only
    -- offered to is_always_active widgets — without this flag the palette
    -- (close button, results) would go dead while the keyboard is open.
    modal.is_always_active = true
    modal.key_events = {
        Close = { Input.group.Back },
        PaletteNextPage = { Input.group.PgFwd },
        PalettePrevPage = { Input.group.PgBack },
    }
    -- InputText:onFocus calls parent:getFocusableWidgetXY when focused;
    -- we have a single fixed input line, so satisfy the contract with no-ops
    function modal:onSwitchFocus(inputbox)
        if self._current_input and self._current_input ~= inputbox then
            self._current_input:unfocus()
        end
        self._current_input = inputbox
        inputbox:focus()
        -- Mirror MultiInputDialog:onSwitchFocus: tapping an input line brings
        -- up the virtual keyboard (unless the user has a hardware keyboard and
        -- chose to hide the virtual one).
        if
            (Device:hasKeyboard() or Device:hasScreenKB())
            and G_reader_settings:nilOrFalse("virtual_keyboard_enabled")
        then
            return
        end
        self:onShowKeyboard()
    end
    function modal:getFocusableWidgetXY(_inputbox)
        return input_text.dimen
    end
    function modal:onShowKeyboard()
        if self._current_input then
            self._current_input:onShowKeyboard()
            self._current_input:focus()
        end
    end
    function modal:onCloseKeyboard()
        if self._current_input then
            self._current_input:onCloseKeyboard()
            self._current_input:unfocus()
        end
    end
    -- InputText:onKeyPress swallows every key when focused (PgFwd/Back
    -- included), so give navigation keys back to the modal first.
    local input_on_key_press = InputText.onKeyPress
    function input_text:onKeyPress(key)
        if key["RPgFwd"] or key["LPgFwd"] then
            return modal:onPaletteNextPage()
        elseif key["RPgBack"] or key["LPgBack"] then
            return modal:onPalettePrevPage()
        elseif key["Back"] then
            return modal:onClose()
        elseif key["Press"] then
            -- Enter: run the focused/top result ourselves and consume the
            -- event. Default InputText behaviour would insert a newline and
            -- fire enter_callback 0.3 s later, and the event would also
            -- reach the results Menu, which runs the focused item again.
            on_enter()
            return true
        elseif key["Down"] then
            -- move selection into the results list, then walk it
            if not results_menu:getFocusItem() then
                results_menu:moveFocusTo(1, 1, FocusManager.FORCED_FOCUS)
            else
                results_menu:onFocusMove({ 0, 1 })
            end
            return true
        elseif key["Up"] then
            results_menu:onFocusMove({ 0, -1 })
            return true
        end
        return input_on_key_press(self, key)
    end

    -- Keep the results list tappable above the virtual keyboard: on
    -- touch-only devices the keyboard covers the lower half of the
    -- screen, so shrink the menu while it is shown and restore after.
    -- Bottom inset (~thumb zone): the last items must not sit flush with
    -- the screen edge — with a hand-wrapped reader the thumb slips off the
    -- bezel when the tap row borders the edge.
    local bottom_inset = Screen:scaleBySize(64)
    local base_menu_height = screen_h - bottom_inset - header_height
    local min_menu_height = Screen:scaleBySize(150)
    local function relayout_results()
        local kb = input_text.keyboard
        local kb_h = 0
        if kb and kb.visible and kb.dimen and kb.dimen.h then
            kb_h = kb.dimen.h
        end
        results_menu.height = math.max(base_menu_height - kb_h, min_menu_height)
        results_menu.dimen.h = results_menu.height
        results_menu.inner_dimen.h = results_menu.height - 2 * results_menu.border_size
        results_menu:_recalculateDimen()
        results_menu:updateItems()
    end
    local orig_show_kbd = InputText.onShowKeyboard
    local orig_close_kbd = InputText.onCloseKeyboard
    function input_text:onShowKeyboard(...)
        orig_show_kbd(self, ...)
        relayout_results()
    end
    function input_text:onCloseKeyboard(...)
        orig_close_kbd(self, ...)
        relayout_results()
    end

    function modal.onPaletteNextPage()
        results_menu:onNextPage()
        return true
    end
    function modal.onPalettePrevPage()
        results_menu:onPrevPage()
        return true
    end
    function modal.onClose()
        if debounce_action then
            UIManager:unschedule(debounce_action)
            debounce_action = nil
        end
        UIManager:close(modal)
        return true
    end
    function modal.onCloseWidget()
        active_modal = nil
        -- don't leave the virtual keyboard hovering over the reader
        input_text:onCloseKeyboard()
        if on_close then
            on_close()
        end
        UIManager:setDirty(nil, function()
            return "flashui", Geom:new({ w = screen_w, h = screen_h })
        end)
    end
    modal[1] = WidgetContainer:new({
        align = "top",
        dimen = Geom:new({ w = screen_w, h = screen_h }),
        frame,
    })
    results_menu.show_parent = modal
    input_text.parent = modal -- set after modal exists (nil at construction)

    local query = Utf8Proc.lowercase(input_text.text)
    bench("widgets")
    update_results(query)
    bench("first_filter")
    bench("total")

    active_modal = modal
    UIManager:show(modal)
    -- No auto-shown virtual keyboard: on touch-only devices it covers the
    -- results list and makes items untappable. The user taps the input
    -- field to summon it (InputText's own tap handler shows it), and hides
    -- it with the keyboard's own dismiss control when the list is needed.
    input_text:focus()
end

return Palette
