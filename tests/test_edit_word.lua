--[[--
Regression tests for the optional "Edit word" action:
  1. Registered in constants with default_hidden = true (off by default).
  2. Not included in default small-menu buttons.
  3. runAction opens InputDialog pre-filled with the word without closing
     existing cards; Cancel leaves lookup untouched; empty input is ignored;
     Search closes the dialog and triggers lookupSelectedWord with edited text.
  4. runSmallMenuAction closes the small menu and opens the same dialog.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local shown_widgets = {}
local closed_widgets = {}
local last_dialog = nil

package.loaded["ui/uimanager"] = {
    show = function(_, widget)
        table.insert(shown_widgets, widget)
    end,
    close = function(_, widget)
        table.insert(closed_widgets, widget)
    end,
    scheduleIn = function() end,
}

package.loaded["ui/widget/inputdialog"] = {
    new = function(_, opts)
        local text = opts.input or ""
        local dlg = {
            title = opts.title,
            input = opts.input,
            input_hint = opts.input_hint,
            buttons = opts.buttons,
            keyboard_shown = false,
            setInputText = function(_, v) text = v end,
            getInputText = function() return text end,
            onShowKeyboard = function(self) self.keyboard_shown = true end,
        }
        last_dialog = dlg
        return dlg
    end,
}

local noop = function() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
}

local C = dofile(T.plugin .. "/modules/constants.lua")
local ButtonSettings = dofile(T.plugin .. "/modules/button_settings.lua")
local Actions = dofile(T.plugin .. "/modules/actions.lua")

local Plugin = {}
Plugin.__index = Plugin
ButtonSettings.attach(Plugin)
Actions.attach(Plugin)

local function newPlugin()
    return setmetatable({}, Plugin)
end

-- 1. Registered and hidden by default
local spec = C.ACTION_BY_ID[C.ACTION_EDIT_WORD]
T.check(spec ~= nil, "ACTION_EDIT_WORD is registered in ACTION_BY_ID")
T.check(spec and spec.default_hidden == true, "ACTION_EDIT_WORD is hidden by default")

local plugin = newPlugin()
T.check(plugin:isActionVisible(C.ACTION_EDIT_WORD) == false,
    "isActionVisible returns false by default")
plugin:setActionVisible(C.ACTION_EDIT_WORD, true)
T.check(plugin:isActionVisible(C.ACTION_EDIT_WORD) == true,
    "isActionVisible returns true after enabling")

-- 2. Not part of default small-menu buttons
local in_small_defaults = false
for _, id in ipairs(C.SMALL_MENU_DEFAULT_BUTTONS) do
    if id == C.ACTION_EDIT_WORD then
        in_small_defaults = true
    end
end
T.check(not in_small_defaults, "ACTION_EDIT_WORD is not in SMALL_MENU_DEFAULT_BUTTONS")

-- 3. runAction opens InputDialog without closing existing cards
local close_all_calls = 0
local lookup_calls = {}
plugin.closeAllCards = function()
    close_all_calls = close_all_calls + 1
end
plugin.lookupSelectedWord = function(_, dict_self, text)
    table.insert(lookup_calls, { dict_self = dict_self, text = text })
    return true
end

local fake_dict = { id = "dict" }
shown_widgets, closed_widgets, last_dialog = {}, {}, nil

plugin:runAction(C.ACTION_EDIT_WORD, fake_dict, "  caf\xC3\xA9  ", noop)
T.check(close_all_calls == 0, "runAction(ACTION_EDIT_WORD) does not close cards")
T.check(last_dialog ~= nil, "InputDialog was created")
T.check(last_dialog.input == "caf\xC3\xA9", "InputDialog is pre-filled with trimmed word")
T.check(last_dialog.keyboard_shown == true, "keyboard is shown on open")
T.check(#shown_widgets == 1 and shown_widgets[1] == last_dialog, "dialog was shown via UIManager")

local cancel_btn = last_dialog.buttons[1][1]
local search_btn = last_dialog.buttons[1][2]

-- 3a. Empty/whitespace input does not submit or close
last_dialog:setInputText("   ")
search_btn.callback()
T.check(#closed_widgets == 0, "empty input does not close dialog")
T.check(#lookup_calls == 0, "empty input does not trigger lookup")

-- 3b. Cancel closes dialog without triggering lookup
cancel_btn.callback()
T.check(#closed_widgets == 1 and closed_widgets[1] == last_dialog, "Cancel closes dialog")
T.check(#lookup_calls == 0, "Cancel does not trigger lookup")

-- 3c. Valid edit closes dialog and calls lookupSelectedWord
shown_widgets, closed_widgets, last_dialog = {}, {}, nil
plugin:runAction(C.ACTION_EDIT_WORD, fake_dict, "caf\xC3\xA9", noop)
last_dialog:setInputText("  cafe  ")
last_dialog.buttons[1][2].callback()
T.check(#closed_widgets == 1 and closed_widgets[1] == last_dialog, "Search closes dialog")
T.check(#lookup_calls == 1, "Search triggers lookupSelectedWord once")
T.check(lookup_calls[1].dict_self == fake_dict, "dict_self is forwarded")
T.check(lookup_calls[1].text == "cafe", "edited word is trimmed and forwarded")

-- 4. Small menu dispatch closes the action menu and opens the dialog
local action_menu_closed = 0
plugin.closeActionMenu = function()
    action_menu_closed = action_menu_closed + 1
end
shown_widgets, closed_widgets, last_dialog = {}, {}, nil
plugin:runSmallMenuAction(C.ACTION_EDIT_WORD, fake_dict, "\xCF\x80\xCE\xB1\xCF\x84\xCE\xAE\xCF\x81", nil, noop)
T.check(action_menu_closed == 1, "runSmallMenuAction closes the small menu")
T.check(last_dialog ~= nil and last_dialog.input == "\xCF\x80\xCE\xB1\xCF\x84\xCE\xAE\xCF\x81",
    "runSmallMenuAction opens InputDialog with original word")

T.finish("test_edit_word")
