--[[--
Command palette for KOReader.

Fast, searchable access to any KOReader menu action: type a query,
get a live-filtered list of executable menu entries, tap to run.

@module koplugin.cmdpalette
--]]

local Dispatcher = require("dispatcher") -- luacheck:ignore
local InputContainer = require("ui/widget/container/inputcontainer")
local _ = require("gettext")

local palette = require("palette")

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
