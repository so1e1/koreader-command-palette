-- Command palette UI: full-screen modal — search line on top, results below.

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local Input = require("device").input
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconButton = require("ui/widget/iconbutton")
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
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local matcher = require("matcher")
local TextBoxWidget = require("ui/widget/textboxwidget")

local Palette = {}

-- While the palette is open, menu items keep a moderate side padding
-- (KOReader's default Size.padding.fullscreen is ~15px scaled).
local saved_fullscreen_padding = nil
local item_side_padding = Screen:scaleBySize(16)

-- Depth cap mirroring TouchMenu:search (its menu max depth is 6).
local MAX_MENU_DEPTH = 10
-- Keep the result list small: e-ink repaints are slow.
local MAX_RESULTS = 30
-- The currently open full-screen modal, if any.
local active_modal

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
                    table.insert(out, { text = text, path = breadcrumb, callback = item.callback })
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
function Palette.collect_entries(menu_items)
    local entries = {}
    if menu_items then
        harvest(menu_items, nil, 0, entries)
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
    -- moderate side padding for our items while the palette is open
    saved_fullscreen_padding = Size.padding.fullscreen
    Size.padding.fullscreen = item_side_padding
    local logger = require("logger")
    local entries = Palette.collect_entries(menu_items)
    logger.dbg("cmdpalette: harvested entries=", #entries)
    if #entries == 0 then
        UIManager:show(InfoMessage:new({ text = _("No menu actions found for this context.") }))
        return
    end

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local current_first -- top filtered entry, executed by Enter
    local modal = nil -- assigned below, referenced by closures
    local results_menu
    local input_text -- assigned below, referenced by its own closures

    local function run_entry(e)
        modal:onClose()
        e.callback()
    end

    local function build_result_items(filtered, query)
        local items = {}
        for i, e in ipairs(filtered) do
            local items_entry = {
                text = e.text,
                callback = function()
                    run_entry(e)
                end,
                -- consumed by apply_match_highlights (via Menu.updateItems)
                _search_term = query ~= "" and query or nil,
            }
            if e.path and e.path ~= e.text then
                -- right-aligned small text; only the direct parent, a long
                -- breadcrumb would overflow single_line and crash makeLine
                items_entry.mandatory = e.path:match("([^›]+)%s*$")
            end
            table.insert(items, items_entry)
            if i >= MAX_RESULTS then
                break
            end
        end
        return items
    end

    local last_filter_query = nil
    local debounce_action = nil -- pending debounced filter task
    local function update_results(query)
        local filtered = matcher.filter(query, entries, MAX_RESULTS)
        current_first = filtered[1]
        last_filter_query = query
        local items = build_result_items(filtered, query)
        results_menu:switchItemTable(_("Results"), items)
    end

    results_menu = Menu:new({
        no_title = true,
        is_popout = false, -- square corners; fullscreen modal has no "outside"
        width = screen_w,
        height = screen_h - Screen:scaleBySize(48),
        -- dynamic wrap: item height follows its text; cap is a safety net
        single_line = false,
        items_max_lines = 10,
        items_per_page = 10,
        items_font_size = Menu.getItemFontSize(10),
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
        local term_by_text = {}
        for _, item in ipairs(menu.item_table) do
            if item._search_term then
                term_by_text[item.text] = item._search_term
            end
        end
        local boxes = {}
        collect_textboxes(menu.item_group, boxes)
        for _, twb in ipairs(boxes) do
            local term = term_by_text[twb.text]
            if term then
                twb.search_term = term
                twb.highlight_text_selection = true
                -- normally set by TextBoxWidget:findText, which we bypass
                twb._search_lower = Utf8Proc.lowercase(term, false)
                twb._search_char_len = #util.splitToChars(term)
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

    input_text = InputText:new({
        text = "",
        hint = _("Type to filter…"),
        width = screen_w - 2 * Size.padding.large - Screen:scaleBySize(36),
        face = Font:getFace("smallinfofont"),
        focused = true,
        scroll = false,
        parent = modal,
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
    for _, method in ipairs({ "addChars", "delChar", "delNextChar" }) do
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
        -- a highlighted result wins over "top result" and filtering
        local focused_item = results_menu:getFocusItem()
        if focused_item and focused_item.entry then
            run_entry(focused_item.entry)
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
    input_text.enter_callback = on_enter

    local frame = FrameContainer:new({
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        VerticalGroup:new({
            align = "left",
            VerticalSpan:new({ width = Size.padding.small }),
            HorizontalGroup:new({
                HorizontalSpan:new({ width = Size.padding.large }),
                input_text,
                IconButton:new({
                    icon = "close",
                    width = Screen:scaleBySize(32),
                    height = Screen:scaleBySize(32),
                    callback = function()
                        modal:onClose()
                    end,
                }),
            }),
            results_menu,
        }),
    })
    frame.dimen = Geom:new({ w = screen_w, h = screen_h })

    modal = InputContainer:new({
        dimen = Geom:new({ w = screen_w, h = screen_h }),
        name = "cmdpalette_modal",
    })
    modal.key_events = {
        Close = { Input.group.Back },
        PaletteNextPage = { Input.group.PgFwd },
        PalettePrevPage = { Input.group.PgBack },
    }
    -- InputText:onFocus calls parent:getFocusableWidgetXY when focused;
    -- we have a single fixed input line, so satisfy the contract with no-ops
    function modal:onSwitchFocus(inputbox)
        self._current_input = inputbox
    end
    function modal:getFocusableWidgetXY(inputbox)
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

    function modal.onPaletteNextPage()
        results_menu:onNextPage()
        return true
    end
    function modal.onPalettePrevPage()
        require("logger").info("cmdpalette: modal PrevPage")
        results_menu:onPrevPage()
        return true
    end
    function modal.onClose()
        if debounce_action then
            UIManager:unschedule(debounce_action)
            debounce_action = nil
        end
        Size.padding.fullscreen = saved_fullscreen_padding
        saved_fullscreen_padding = nil
        UIManager:close(modal)
        return true
    end
    function modal.onCloseWidget()
        active_modal = nil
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
    update_results(query)

    active_modal = modal
    UIManager:show(modal)
    -- Virtual keyboard only on touch-only devices; with a physical
    -- keyboard the input field is focused and receives keys directly.
    local Device = require("device")
    if not Device:hasKeyboard() then
        input_text:onShowKeyboard()
    end
    input_text:focus()
end

return Palette
