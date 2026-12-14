--[[--
Command palette for KOReader.

Fast, searchable access to any KOReader menu action: type a query,
get a live-filtered list of executable menu entries, tap to run.

@module koplugin.cmdpalette
--]]

local Dispatcher = require("dispatcher") -- luacheck:ignore
local DataStorage = require("datastorage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local palette = require("palette")

-- Default gesture trigger, applied only when the gesture is free and the
-- user has not assigned cmdpalette_open anywhere. Changeable in
-- Gesture manager afterwards. A corner tap is used because double-tap
-- gestures are disabled by KOReader's default settings.
local GES_TRIGGER = "tap_right_bottom_corner"

local function ensure_default_gesture()
    -- One-shot: once the default has been applied, never touch the
    -- user's gesture settings again (an unassigned action stays
    -- unassigned — that is a deliberate user choice).
    if G_reader_settings:isTrue("cmdpalette_default_gesture_applied") then
        return
    end
    local path = DataStorage:getSettingsDir() .. "/gestures.lua"
    if lfs.attributes(path, "mode") ~= "file" then
        return
    end
    local settings = LuaSettings:open(path)
    local data = settings.data
    if not data.gesture_reader and not data.gesture_fm then
        return
    end
    for _, mode in pairs({ data.gesture_reader, data.gesture_fm }) do
        for _, actions in pairs(mode) do
            if type(actions) == "table" and actions.cmdpalette_open then
                -- already assigned somewhere by the user
                G_reader_settings:saveSetting("cmdpalette_default_gesture_applied", true)
                return
            end
        end
    end
    local added = false
    for _, mode in pairs({ data.gesture_reader, data.gesture_fm }) do
        if mode[GES_TRIGGER] == nil then
            mode[GES_TRIGGER] = { cmdpalette_open = true }
            added = true
        end
    end
    -- Whether we applied the default, or the trigger gesture is taken by
    -- the user's own assignments (we must not steal it), mark the default
    -- as handled so we never touch gesture settings again.
    G_reader_settings:saveSetting("cmdpalette_default_gesture_applied", true)
    if added then
        settings:flush()
    end
end

local CommandPalette = InputContainer:extend({
    name = "cmdpalette",
    is_doc_only = false,
    key_events = {
        CmdPaletteOpen = { { "Ctrl", "P" } },
    },
})

function CommandPalette:onDispatcherRegisterActions()
    Dispatcher:registerAction("cmdpalette_open", {
        category = "none",
        event = "CmdPaletteOpen",
        title = _("Open command palette"),
        general = true,
    })
end

function CommandPalette:registerKeyEvents() end

function CommandPalette:init()
    ensure_default_gesture()
    self:registerKeyEvents()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    -- DEV only: remote mobdebug attach + auto-open self-test.
    -- Enabled by the `dev_cmdpalette_debug` setting (emulator), inert on devices.
    if G_reader_settings:isTrue("dev_cmdpalette_debug") then
        require("lib.mobdebug").start()
        local UIManager = require("ui/uimanager")
        UIManager:scheduleIn(2, function()
            require("logger").info("cmdpalette: self-test opening")
            self:onCmdPaletteOpen()
        end)
    end
end

function CommandPalette:addToMainMenu(menu_items)
    menu_items.cmdpalette = {
        text = _("Command palette"),
        sorting_hint = "more_tools",
        help_text = _(
            "Default gesture: tap the bottom-right corner. "
                .. "Assign it to any gesture in Tools → Gesture manager."
        ),
        callback = function()
            self:onCmdPaletteOpen()
        end,
    }
end

function CommandPalette:onCmdPaletteOpen()
    local logger = require("logger")
    logger.dbg("cmdpalette: handler entered, menu=", self.ui and self.ui.menu)
    local menu = self.ui and self.ui.menu
    logger.dbg(
        "cmdpalette: open tab_built=",
        menu and (menu.tab_item_table ~= nil),
        " has_set=",
        menu and (menu.setUpdateItemTable ~= nil)
    )
    -- menu_items is filled lazily on first menu open (setUpdateItemTable);
    -- build it now so the palette sees the full tree without the user
    -- having opened the menu first.
    if menu and menu.tab_item_table == nil and menu.setUpdateItemTable then
        menu:setUpdateItemTable()
    end
    logger.dbg(
        "cmdpalette: after build tab_item_table=",
        menu and (menu.tab_item_table ~= nil),
        " menu=",
        menu and menu.name
    )
    -- menu.tab_item_table is the array tree (harvestable); menu_items is a hash registry
    palette.open(menu and (menu.tab_item_table or menu.menu_items))
    return true
end

return CommandPalette
