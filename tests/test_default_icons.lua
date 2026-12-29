--[[--
Tests for default bundled icon auto-association, Mixed display mode,
In bar / Hidden split, short labels, and Special icons canonical home.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 1072 end,
        getHeight = function() return 1448 end,
    },
}
package.loaded["ui/uimanager"] = { show = noop, close = noop, setDirty = noop }
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/geometry"] = { new = function(_, o) return o or {} end }
package.loaded["ffi/blitbuffer"] = { COLOR_LIGHT_GRAY = 0, Color8 = function(v) return v end }
package.loaded["ui/widget/horizontalgroup"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/notification"] = { new = function(_, o) return o or {} end }
package.loaded["fontlist"] = {}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, field)
        if not T.fileExists(path) then
            return nil
        end
        if field == "mode" then
            return "file"
        end
        return { mode = "file" }
    end,
    dir = function() return function() return nil end end,
}
package.loaded["logger"] = { dbg = noop, info = noop, warn = noop, err = noop }
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}
package.loaded["floatingdictionary.modules/button_widgets"] = { PreviewButton = {} }
package.loaded["floatingdictionary.modules/overlay_widgets"] = { FloatingDictionaryButtonSettingsPopup = {} }
package.loaded["ui/event"] = { new = function(_, ...) return { ... } end }

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
    isTrue = function(_, k) return settings[k] == true end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
}

local function load(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = load

local C = load("modules/constants")
local ButtonSettings = load("modules/button_settings")
local AppearanceSettings = load("modules/appearance_settings")
local ExternalPlugins = load("modules/external_plugins")

local Plugin = {}
Plugin.__index = Plugin
ExternalPlugins.attach(Plugin)
ButtonSettings.attach(Plugin)
AppearanceSettings.attach(Plugin)

local ext_actions = {
    { id = "ext:xray_lookup", label = "X-Ray", short_label = "X-Ray", kind = "external_button", source_plugin = "X-Ray" },
    { id = "ext:assistant_term_xray", label = "Term X-Ray (AI)", short_label = "X-Ray", kind = "external_button", source_plugin = "AI Assistant" },
    { id = "ext:assistant_dictionary", label = "Dictionary (AI)", short_label = "AI", kind = "external_button", source_plugin = "AI Assistant" },
    { id = "ext:anki_export", label = "Anki", short_label = "Anki", kind = "external_button", source_plugin = "Anki" },
    { id = "ext:wordreference", label = "WordReference", short_label = "WR", kind = "external_button", source_plugin = "WordReference" },
    { id = "ext:save_with_meaning", label = "Save with meaning", short_label = "Save", kind = "external_button", source_plugin = "Vocabulary Builder" },
    { id = "ext:srs_forgot", label = "Forgot", short_label = "Forgot", kind = "external_button", source_plugin = "Vocabulary Builder" },
    { id = "ext:srs_got_it", label = "Got it", short_label = "Got it", kind = "external_button", source_plugin = "Vocabulary Builder" },
    { id = "ext:mystery_action", label = "Mystery", short_label = "Mystery", kind = "external_button", source_plugin = "Custom Plugin" },
}
local ext_by_id = {}
for _, a in ipairs(ext_actions) do ext_by_id[a.id] = a end

function Plugin:getExternalActions()
    self._ext_actions = ext_actions
    self._ext_actions_by_id = ext_by_id
    return ext_actions
end

local plugin = setmetatable({ path = T.plugin }, Plugin)

-- 1. Defaults: Button display = icons, Icon set = line
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_ICONS, "Button display defaults to icons")
T.check(plugin:getIconSet() == C.ICON_SET_LINE, "Icon set defaults to Editorial Line")

-- 2. Every native action in C.ACTIONS (except ACTION_EXTERNAL anchor) and
-- C.SMALL_MENU_ACTIONS has a valid default icon in BOTH Editorial Line and
-- Bold Duotone. ACTION_KINDLE_DICTIONARY stays text by default (v6.4.0).
local required_native_ids = {}
for _, action in ipairs(C.ACTIONS) do
    if action.id ~= C.ACTION_EXTERNAL then
        table.insert(required_native_ids, action.id)
    end
end
for _, action in ipairs(C.SMALL_MENU_ACTIONS) do
    table.insert(required_native_ids, action.id)
end
T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_KINDLE_DICTIONARY] == nil,
    "ACTION_KINDLE_DICTIONARY has no default bundled icon (text tab by default)")
T.check(plugin:getActionIconSpec(C.ACTION_KINDLE_DICTIONARY).icon_file == nil,
    "ACTION_KINDLE_DICTIONARY resolves to text by default")
for _, action_id in ipairs(required_native_ids) do
    local basename = C.DEFAULT_BUNDLE_ICONS[action_id]
    T.check(basename ~= nil, action_id .. ": mapped in DEFAULT_BUNDLE_ICONS")
    if basename then
        plugin:setIconSet(C.ICON_SET_LINE)
        local line_spec = plugin:getActionIconSpec(action_id)
        T.check(line_spec.icon_file ~= nil and line_spec.icon_file:find(basename .. ".svg", 1, true) ~= nil,
            action_id .. ": resolves Editorial Line " .. basename .. ".svg")

        plugin:setIconSet(C.ICON_SET_DUOTONE)
        local duo_spec = plugin:getActionIconSpec(action_id)
        T.check(duo_spec.icon_file ~= nil and duo_spec.icon_file:find(basename .. " (Duotone).svg", 1, true) ~= nil,
            action_id .. ": resolves Bold Duotone " .. basename .. " (Duotone).svg")
    end
end

-- 3. External plugin auto-matching (xray checked before assistant)
plugin:setIconSet(C.ICON_SET_LINE)
local expected_ext = {
    ["ext:xray_lookup"] = "X-Ray.svg",
    ["ext:assistant_term_xray"] = "X-Ray.svg",
    ["ext:assistant_dictionary"] = "AI.svg",
    ["ext:anki_export"] = "Anki.svg",
    ["ext:wordreference"] = "Translator.svg",
    ["ext:save_with_meaning"] = "Bookmark.svg",
    ["ext:srs_forgot"] = "Forgot.svg",
    ["ext:srs_got_it"] = "Got It.svg",
}
for id, expected in pairs(expected_ext) do
    local spec = plugin:getActionIconSpec(id)
    T.check(spec.icon_file ~= nil and spec.icon_file:find(expected, 1, true) ~= nil,
        id .. ": resolves " .. expected)
end
-- Bold Duotone variants for new Vocabulary Builder icons
plugin:setIconSet(C.ICON_SET_DUOTONE)
T.check(plugin:getActionIconSpec("ext:srs_forgot").icon_file:find("Forgot (Duotone).svg", 1, true) ~= nil,
    "ext:srs_forgot resolves Bold Duotone Forgot (Duotone).svg")
T.check(plugin:getActionIconSpec("ext:srs_got_it").icon_file:find("Got It (Duotone).svg", 1, true) ~= nil,
    "ext:srs_got_it resolves Bold Duotone Got It (Duotone).svg")
plugin:setIconSet(C.ICON_SET_LINE)

-- Verify bundled icon count in floatingdictionary-images/ (52 SVGs + logo.svg)
local count = 0
local p = io.popen('ls -1 "' .. T.plugin .. '/floatingdictionary-images"/*.svg')
if p then
    for line in p:lines() do
        if not line:find("logo%.svg$") then
            count = count + 1
        end
    end
    p:close()
end
T.check(count == 52, "floatingdictionary-images has 52 bundled button icon SVGs (got " .. count .. ")")

-- 3b. Unknown external buttons fall back naturally to initial letters, and
-- "Use icon" stays tappable (opens the icon picker directly)
T.check(plugin:getActionIconSpec("ext:mystery_action").text == "M",
    "unknown external button falls back to initial letter M")
local picker_opened_for
local orig_picker = plugin.showActionCustomIconPicker
plugin.showActionCustomIconPicker = function(_, action_id)
    picker_opened_for = action_id
end
local mystery_sub = plugin:genSingleButtonSubmenu("ext:mystery_action", function() return {} end, "Dictionary bar buttons")
local mystery_use_icon
for _, s in ipairs(mystery_sub) do
    if s.text == "Use icon" then mystery_use_icon = s end
end
T.check(mystery_use_icon ~= nil and mystery_use_icon.enabled_func == nil,
    "Use icon is never disabled for unknown external buttons")
T.check(mystery_use_icon.checked_func() == false,
    "Use icon is unchecked when no custom or default icon exists")
mystery_use_icon.callback(nil)
T.check(picker_opened_for == "ext:mystery_action",
    "tapping Use icon without any icon opens icon picker directly")
plugin.showActionCustomIconPicker = orig_picker

-- 4. Auto-switch to Mixed when forcing text on a single button in Icons mode
plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, C.DEFAULT_ICON_NONE_SENTINEL)
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED, "forcing text in Icons auto-switches to Mixed")
T.check(plugin:getButtonDisplayBase() == C.BUTTON_DISPLAY_ICONS, "Mixed base remembers Icons")
T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == nil, "sentinel is not treated as a file path")
T.check(plugin:isActionIconForcedText(C.ACTION_HIGHLIGHT) == true, "sentinel flags forced text override")
T.check(plugin:hasActionIconOverride(C.ACTION_HIGHLIGHT) == true, "sentinel counts as icon override")
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).text == "H", "forced text renders default initial")
T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Wikipedia.svg", 1, true) ~= nil,
    "non-overridden buttons stay icons in Mixed (base=icons)")

-- Icon set stays enabled in Mixed mode and updates non-overridden icons
local bi_mixed = plugin:genButtonsAndIconsMenu()
T.check(bi_mixed[2].enabled_func() == true, "Icon set stays enabled in Mixed mode")
plugin:setIconSet(C.ICON_SET_DUOTONE)
T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Wikipedia (Duotone).svg", 1, true) ~= nil,
    "Duotone applies to non-overridden icons in Mixed mode")
plugin:setIconSet(C.ICON_SET_LINE)

-- Global Icons clears text sentinel and restores icons everywhere
plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file:find("Highlight.svg", 1, true) ~= nil,
    "global Icons clears forced-text sentinel and restores default icon")

-- 5. Auto-switch to Mixed when assigning an icon while in Text mode
plugin:setActionCustomIcon(C.ACTION_WIKIPEDIA, "Anki.svg")
plugin:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).text == "W", "Text mode renders letter even with custom icon saved")
plugin:setActionCustomIcon(C.ACTION_SEARCH_BOOK, "Fulltext Search.svg")
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED, "picking an icon in Text auto-switches to Mixed")
T.check(plugin:getButtonDisplayBase() == C.BUTTON_DISPLAY_TEXT, "Mixed base remembers Text")
T.check(plugin:getActionIconSpec(C.ACTION_SEARCH_BOOK).icon_file:find("Fulltext Search.svg", 1, true) ~= nil,
    "overridden button renders icon in Mixed (base=text)")
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).text == "H",
    "un-overridden button stays text in Mixed (base=text)")
plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)
T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Anki.svg", 1, true) ~= nil,
    "switching back to Icons mode preserves saved custom icon")
plugin:setActionCustomIcon(C.ACTION_WIKIPEDIA, nil)
plugin:setActionCustomIcon(C.ACTION_SEARCH_BOOK, nil)

-- 6. External buttons default to hidden (under Hidden) until explicitly enabled
do
    local default_list = plugin:genVisibleActionsMenu()
    local sec = "in_bar"
    local saw_save_hidden, saw_ext_in_bar = false, false
    for idx = 2, #default_list do
        local row = default_list[idx]
        local txt = row.text or (row.text_func and row.text_func()) or ""
        if txt == "Hidden" then
            sec = "hidden"
        elseif txt:find("Save with meaning %(Vocabulary Builder%)", 1, false) then
            if sec == "hidden" then saw_save_hidden = true else saw_ext_in_bar = true end
        elseif txt:find("%(Vocabulary Builder%)", 1, false) or txt:find("WordReference", 1, true) then
            if sec == "in_bar" then saw_ext_in_bar = true end
        end
    end
    T.check(saw_save_hidden and not saw_ext_in_bar,
        "new external buttons default to hidden under Hidden section")
    T.check(plugin:isActionVisible("ext:save_with_meaning") == false,
        "unconfigured external button reports hidden")
    T.check(plugin:isActionVisible("ext:assistant_dictionary") == false,
        "unconfigured assistant_dictionary also defaults to hidden")

    -- Backwards compatibility: explicit true in SETTING_VISIBLE_ACTIONS stays active
    settings[C.SETTING_VISIBLE_ACTIONS] = { ["ext:wordreference"] = true }
    T.check(plugin:isActionVisible("ext:wordreference") == true,
        "explicit SETTING_VISIBLE_ACTIONS true keeps external button active")
    settings[C.SETTING_VISIBLE_ACTIONS] = nil

    -- Enable a couple of external buttons explicitly for the active-bar tests below
    plugin:setActionVisible("ext:save_with_meaning", true)
    plugin:setActionVisible("ext:srs_forgot", true)
    plugin:setActionVisible("ext:wordreference", true)
    T.check(plugin:isActionVisible("ext:save_with_meaning") == true,
        "explicitly enabled external button stays active")
end

-- 6b. Two-level Dictionary bar buttons menu: external toggle at top + numbered 1..N (no In bar header) + Hidden (unnumbered)
local list = plugin:genVisibleActionsMenu()
local section = "in_bar"
local in_bar_rows, hidden_rows = {}, {}
local found_highlight, found_edit_word
T.check(list[1].text == "Show buttons from other plugins" and list[1].separator == true,
    "Show buttons from other plugins sits at top of Popup buttons with separator")
for idx = 2, #list do
    local row = list[idx]
    local txt = row.text or (row.text_func and row.text_func()) or ""
    T.check(txt ~= "In bar", "In bar gray header removed to save 6-inch screen space")
    if txt == "Hidden" then
        section = "hidden"
    else
        T.check(not row.radio, "Popup buttons row does not use radio-select pattern")
        T.check(type(row.sub_item_table_func) == "function", "Popup buttons row opens direct submenu")
        if section == "in_bar" then
            table.insert(in_bar_rows, { row = row, txt = txt })
        elseif section == "hidden" then
            table.insert(hidden_rows, { row = row, txt = txt })
        end
        if txt:find("Highlight", 1, true) then found_highlight = row end
        if txt:find("Edit word", 1, true) then found_edit_word = row end
    end
end
T.check(#in_bar_rows == #plugin:getVisibleActions(), "In bar row count matches visible card buttons")
for i, entry in ipairs(in_bar_rows) do
    T.check(entry.txt:find("^" .. i .. "%. "), "In bar row " .. i .. " numbered sequentially")
    T.check(entry.txt:find("%[Ico%]") ~= nil or entry.txt:find("%[Txt:") ~= nil,
        "In bar row uses explicit [Ico] or [Txt:] badge")
end
T.check(#hidden_rows > 0, "Hidden section lists hidden buttons")
for _, entry in ipairs(hidden_rows) do
    T.check(entry.txt:find("^%d+%. ") == nil, "Hidden row is unnumbered: " .. entry.txt)
end
T.check(found_highlight ~= nil and found_edit_word ~= nil, "Both In bar and Hidden buttons present")

-- External buttons show source plugin name (without duplicating identical label)
local saw_save_src, saw_forgot_src, saw_wr_nodup = false, false, false
for _, entry in ipairs(in_bar_rows) do
    if entry.txt:find("Save with meaning %(Vocabulary Builder%)", 1, false) then saw_save_src = true end
    if entry.txt:find("Forgot %(Vocabulary Builder%)", 1, false) then saw_forgot_src = true end
    if entry.txt:find("WordReference %(Plugin%)$", 1, false) then saw_wr_nodup = true end
end
T.check(saw_save_src and saw_forgot_src, "In bar external buttons display source plugin name")
T.check(saw_wr_nodup, "WordReference uses (Plugin) suffix instead of duplicating identical name")

-- Hidden external button also shows source plugin name
plugin:setActionVisible("ext:save_with_meaning", false)
local list_after_hide = plugin:genVisibleActionsMenu()
local saw_hidden_src = false
for _, row in ipairs(list_after_hide) do
    local t = row.text_func and row.text_func() or ""
    if t:find("^%[Ico%] Save with meaning %(Vocabulary Builder%)$") then saw_hidden_src = true end
end
T.check(saw_hidden_src, "Hidden external button displays source plugin name")
plugin:setActionVisible("ext:save_with_meaning", true)

-- Real getExternalActions() infers source_plugin cleanly from id/key
do
    local tmp = {}
    ExternalPlugins.attach(tmp)
    tmp.discoverExternalButtons = function()
        return {
            { id = "save_with_meaning", text = "Save with meaning", callback = noop },
            { id = "custom_foo", text = "Foo", source_plugin = "My Dict Helper", callback = noop },
            { id = "xray_term", text = "X-Ray", callback = noop },
        }
    end
    local discovered = tmp:getExternalActions()
    T.check(discovered[1].source_plugin == "Vocabulary Builder",
        "getExternalActions infers Vocabulary Builder from save_with_meaning")
    T.check(discovered[2].source_plugin == "My Dict Helper",
        "getExternalActions preserves explicit source_plugin")
    T.check(discovered[3].source_plugin == "X-Ray",
        "getExternalActions infers X-Ray from xray_term")
end

-- In bar submenu: Shown, Use icon quick toggle, Icon, Text label (fallback), live Move up/down, Move to position...
local hl_sub = found_highlight.sub_item_table_func()
local saw_shown, saw_use_icon, saw_icon, saw_fallback_label, saw_up, saw_down, saw_jump = false, false, false, false, false, false, false
local use_icon_row
for _, s in ipairs(hl_sub) do
    local t = s.text or (s.text_func and s.text_func()) or ""
    if t == "Shown" then saw_shown = true end
    if t == "Use icon" then saw_use_icon = true; use_icon_row = s end
    if t:find("^Icon:") then saw_icon = true end
    if t:find("^Text label %(fallback%):") then saw_fallback_label = true end
    if t:find("^Move up %(%d+ of %d+%)$") then saw_up = true end
    if t:find("^Move down %(%d+ of %d+%)$") then saw_down = true end
    if t == "Move to position..." then saw_jump = true end
end
T.check(saw_shown and saw_use_icon and saw_icon and saw_fallback_label and saw_up and saw_down and saw_jump,
    "In bar submenu exposes Shown, Use icon, Icon, Text label (fallback), live Move up/down, Move to position...")
T.check(hl_sub[1].text == "Shown" and hl_sub[2].text == "Use icon",
    "Use icon sits immediately below Shown")

-- Use icon quick toggle flips Icons -> Mixed (text) -> icon back, and Text -> Mixed (__icon__ follows Icon set)
T.check(use_icon_row.checked_func() == true, "Use icon checked in Icons mode")
use_icon_row.callback(nil)
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED, "unchecking Use icon in Icons switches to Mixed")
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).text == "H", "unchecking Use icon shows letter H")
local hl_off_sub = found_highlight.sub_item_table_func()
local saw_none_label, saw_reset_when_off = false, false
for _, s in ipairs(hl_off_sub) do
    local t = s.text or (s.text_func and s.text_func()) or ""
    if t == "Icon: none" then saw_none_label = true end
    if t == "Reset icon to default" then saw_reset_when_off = true end
end
T.check(saw_none_label, "Icon status shows 'Icon: none' when Use icon is off")
T.check(not saw_reset_when_off, "Reset icon to default hidden when Use icon is off")

use_icon_row.callback(nil)
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file:find("Highlight.svg", 1, true) ~= nil,
    "re-checking Use icon restores bundled icon")

-- Text -> Use icon saves dynamic __icon__ sentinel so switching Icon set updates it live
plugin:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
T.check(use_icon_row.checked_func() == false, "Use icon unchecked in Text mode")
use_icon_row.callback(nil)
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED and plugin:getButtonDisplayBase() == C.BUTTON_DISPLAY_TEXT,
    "checking Use icon in Text switches to Mixed (base=text)")
T.check(plugin:isActionIconForcedBundle(C.ACTION_HIGHLIGHT) == true,
    "Use icon stores dynamic __icon__ sentinel instead of static filename")
T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == nil,
    "__icon__ sentinel is not returned as a custom icon file path")
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file:find("Highlight.svg", 1, true) ~= nil,
    "__icon__ resolves Editorial Line icon when Line set active")
plugin:setIconSet(C.ICON_SET_DUOTONE)
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file:find("Highlight (Duotone).svg", 1, true) ~= nil,
    "__icon__ dynamically switches to Bold Duotone when Icon set changes")
T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).text == "W",
    "un-overridden button stays text in Mixed (base=text)")
plugin:setIconSet(C.ICON_SET_LINE)

-- Reset icon to default appears ONLY when a real custom icon file is active
plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, "Anki.svg")
local hl_custom_sub = found_highlight.sub_item_table_func()
local saw_reset_custom = false
for _, s in ipairs(hl_custom_sub) do
    local t = s.text or (s.text_func and s.text_func()) or ""
    if t == "Reset icon to default" then saw_reset_custom = true end
end
T.check(saw_reset_custom, "Reset icon to default shown when custom icon file is active")
plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)
T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file:find("Anki.svg", 1, true) ~= nil,
    "global Icons preserves custom icon file")
plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, nil)

-- Hidden submenu: omits Move up / Move down / Move to position...
local ew_sub = found_edit_word.sub_item_table_func()
for _, s in ipairs(ew_sub) do
    local t = s.text or (s.text_func and s.text_func()) or ""
    T.check(not t:find("^Move up") and not t:find("^Move down") and t ~= "Move to position...",
        "Hidden button submenu omits Move up/down and Move to position...")
end

-- Text badge check in Text mode
plugin:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
local txt_list = plugin:genVisibleActionsMenu()
local saw_txt_badge = false
for _, row in ipairs(txt_list) do
    local t = row.text_func and row.text_func() or ""
    if t:find("%[Txt: H%] Highlight", 1, false) then saw_txt_badge = true end
end
T.check(saw_txt_badge, "Text mode row displays [Txt: H] badge")
plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)

-- Move down swaps strictly with adjacent shown button and updates live position labels
local visible_before = plugin:getVisibleActions()
local total_before = #visible_before
local first_id, second_id, last_id = visible_before[1].id, visible_before[2].id, visible_before[total_before].id
local first_sub = in_bar_rows[1].row.sub_item_table_func()
local up_row, down_row, jump_row
for _, s in ipairs(first_sub) do
    local t = s.text or (s.text_func and s.text_func()) or ""
    if t:find("^Move up") then up_row = s end
    if t:find("^Move down") then down_row = s end
    if t == "Move to position..." then jump_row = s end
end
T.check(up_row.text_func() == string.format("Move up (1 of %d)", total_before), "Move up shows live (1 of N)")
T.check(down_row.text_func() == string.format("Move down (1 of %d)", total_before), "Move down shows live (1 of N)")
local mock_tm = {
    item_table_stack = {
        { title = "Dictionary bar buttons" },
    },
    updated = 0,
    updateItems = function(self) self.updated = self.updated + 1 end,
}
down_row.callback(mock_tm)
local visible_after = plugin:getVisibleActions()
T.check(visible_after[1].id == second_id and visible_after[2].id == first_id,
    "Move down swaps first two In bar buttons directly")
T.check(up_row.text_func() == string.format("Move up (2 of %d)", total_before) and mock_tm.updated == 1,
    "Move up updates dynamically to (2 of N) after Move down")

-- Move to position... lists 1..N with (current) marker and shifts button directly in 1 tap
local jump_items = jump_row.sub_item_table_func()
T.check(#jump_items == total_before, "Move to position... lists all N visible slots")
T.check(jump_items[2].text_func():find("^2%. .+ %(current%)$") ~= nil and jump_items[2].checked_func() == true,
    "Move to position... marks current slot with (current) and checked radio")
local third_before_id = visible_after[3].id
local hidden_order_snapshot = {}
for idx, id in ipairs(plugin:getActionOrderSetting()) do
    if not plugin:isActionVisible(id) then hidden_order_snapshot[idx] = id end
end
local jump_tm = {
    item_table_stack = {
        { title = "Dictionary bar buttons" },
        { title = visible_after[2].label },
    },
    updated = 0,
    updateItems = function(self) self.updated = self.updated + 1 end,
}
jump_items[total_before].callback(jump_tm)
local visible_jumped = plugin:getVisibleActions()
T.check(visible_jumped[total_before].id == first_id,
    "Move to position... jumps button straight to last slot")
T.check(visible_jumped[2].id == third_before_id,
    "Move to position... shifts intermediate visible buttons up by 1")
T.check(jump_tm.updated == 1 and jump_tm.item_table_stack[1].title == "Dictionary bar buttons",
    "Move to position... refreshes both ancestor menu levels and self")
for idx, id in pairs(hidden_order_snapshot) do
    T.check(plugin:getActionOrderSetting()[idx] == id,
        "Move to position... leaves Hidden slot " .. tostring(idx) .. " untouched")
end
-- Move button back to original slot 1 using Move to position... so following tests see clean default order
local back_items = jump_row.sub_item_table_func()
back_items[1].callback(jump_tm)
T.check(plugin:getVisibleActions()[1].id == first_id and plugin:getVisibleActions()[total_before].id == last_id,
    "Move to position... jumps button back to slot 1 cleanly")

-- Move to position... omitted when <= 2 visible buttons
local saved_vis = {}
for _, a in ipairs(plugin:getVisibleActions()) do saved_vis[#saved_vis + 1] = a.id end
for i = 3, #saved_vis do plugin:setActionVisible(saved_vis[i], false) end
local two_sub = plugin:genSingleButtonSubmenu(saved_vis[1], function() return {} end, "Dictionary bar buttons")
local saw_jump_two = false
for _, s in ipairs(two_sub) do
    if s.text == "Move to position..." then saw_jump_two = true end
end
T.check(not saw_jump_two, "Move to position... omitted when <= 2 visible buttons")
for i = 3, #saved_vis do plugin:setActionVisible(saved_vis[i], true) end

-- 7. Menu reorganization: Buttons & Icons has 4 rows; Kindle & Close icons live inline in Appearance
local bi_menu = plugin:genButtonsAndIconsMenu()
local saw_display, saw_set, saw_bar_btns, saw_tab_icons, saw_folder = false, false, false, false, false
for _, row in ipairs(bi_menu) do
    local t = row.text or (row.text_func and row.text_func()) or ""
    if t:find("^Button display:") then saw_display = true end
    if t:find("^Icon set:") then saw_set = true end
    if t == "Dictionary bar buttons" then saw_bar_btns = true end
    if t == "Close & tab icons" then saw_tab_icons = true end
    if t:find("^Icons folder:") then saw_folder = true end
end
T.check(saw_display and saw_set and saw_bar_btns and not saw_tab_icons and not saw_folder,
    "Buttons & Icons exposes display, set, Dictionary bar buttons (no Close & tab icons or redundant Icons folder)")
T.check(#bi_menu == 3, "Buttons & Icons has 3 clean rows")
T.check(plugin.genSpecialIconsMenu == nil, "genSpecialIconsMenu removed")
T.check(plugin.genKindleOptionsMenu == nil, "genKindleOptionsMenu removed")

plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
plugin:setCardHeightRatio(0.70)
local app_has_hl, app_has_close_icon, app_has_kindle = false, false, false
for _, row in ipairs(plugin:genAppearanceMenu()) do
    local t = row.text or (row.text_func and row.text_func()) or ""
    if t == "Highlight styles" then app_has_hl = true end
    if t:find("Close button icon", 1, true) then app_has_close_icon = true end
    if t:find("Kindle", 1, true) or t:find("Dictionary tab icon", 1, true) then app_has_kindle = true end
end
T.check(not app_has_hl, "Highlight styles moved out of Appearance")
T.check(not app_has_close_icon, "Close button icon hidden in Appearance when card height < 85%")
T.check(not app_has_kindle, "Kindle options hidden in Appearance when style is Classic")

plugin:setPopupStyle(C.POPUP_STYLE_KINDLE)
plugin:setCardHeightRatio(0.85)
local app_kindle_has_close, app_kindle_has_layout, app_kindle_has_dict_tab = false, false, false
for _, row in ipairs(plugin:genAppearanceMenu()) do
    local t = row.text or (row.text_func and row.text_func()) or ""
    if t:find("Close button icon", 1, true) then app_kindle_has_close = true end
    if t == "Kindle layout" then app_kindle_has_layout = true end
    if t:find("Dictionary tab icon", 1, true) then app_kindle_has_dict_tab = true end
end
T.check(app_kindle_has_close, "Close button icon shown in Appearance when card height >= 85%")
T.check(app_kindle_has_layout and not app_kindle_has_dict_tab,
    "Kindle layout remains in Appearance while Dictionary tab icon moved to ButtonBarEditor")
plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
plugin:setCardHeightRatio(C.PANEL_MAX_HEIGHT_RATIO)

local ctx = plugin:genContextMenuSettingsMenu()
local ctx_has_old_buttons = false
for _, row in ipairs(ctx) do
    local t = row.text or (row.text_func and row.text_func()) or ""
    if t == "Buttons shown in preview" or t == "Other plugins" then ctx_has_old_buttons = true end
end
T.check(not ctx_has_old_buttons, "Selection & Small menu no longer contains popup card button menus")

-- 8. Static bundled icon paths in SETTING_ACTION_CUSTOM_ICONS follow Icon set
-- switches (Line <-> Duotone) while external user paths stay untouched.
do
    local bundled_dir = T.plugin .. "/floatingdictionary-images"
    local line_path = bundled_dir .. "/Arrow Right.svg"
    local duo_path = bundled_dir .. "/Arrow Right (Duotone).svg"
    local ext_dir = "/tmp/floatdict_ext_icons_test"
    os.execute('mkdir -p "' .. ext_dir .. '"')
    local ext_line = ext_dir .. "/Arrow Right.svg"
    local ext_duo = ext_dir .. "/Arrow Right (Duotone).svg"
    for _, path in ipairs({ ext_line, ext_duo }) do
        local f = assert(io.open(path, "w"))
        f:write("<svg/>")
        f:close()
    end

    -- Legacy absolute bundled path + bare bundled filename + external path
    settings[C.SETTING_ICON_SET] = C.ICON_SET_LINE
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = {
        [C.ACTION_NAV_NEXT] = line_path,
        [C.ACTION_WIKIPEDIA] = "Wikipedia.svg",
        [C.ACTION_TRANSLATE] = ext_line,
    }
    plugin.plugin_icon_cache = {}

    -- Direct resolution adapts bundled paths even before setIconSet runs
    settings[C.SETTING_ICON_SET] = C.ICON_SET_DUOTONE
    plugin.plugin_icon_cache = {}
    T.check(plugin:getActionIconSpec(C.ACTION_NAV_NEXT).icon_file == duo_path,
        "getActionIconSpec adapts legacy absolute bundled path to Duotone")
    T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Wikipedia (Duotone).svg", 1, true) ~= nil,
        "getActionIconSpec adapts bare bundled filename to Duotone")
    T.check(plugin:getActionIconSpec(C.ACTION_TRANSLATE).icon_file == ext_line,
        "getActionIconSpec leaves external user icon path untouched")

    -- setIconSet migrates saved bundled entries in place and switches back to Line
    settings[C.SETTING_ICON_SET] = C.ICON_SET_LINE
    plugin:setIconSet(C.ICON_SET_DUOTONE)
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_NAV_NEXT] == duo_path,
        "setIconSet(duotone) adapts saved absolute bundled path")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_WIKIPEDIA] == "Wikipedia (Duotone).svg",
        "setIconSet(duotone) adapts saved bare bundled filename")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_TRANSLATE] == ext_line,
        "setIconSet(duotone) leaves external user icon untouched")

    plugin:setIconSet(C.ICON_SET_LINE)
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_NAV_NEXT] == line_path,
        "setIconSet(line) restores Editorial Line bundled path")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_WIKIPEDIA] == "Wikipedia.svg",
        "setIconSet(line) restores Editorial Line bare bundled filename")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_TRANSLATE] == ext_line,
        "setIconSet(line) leaves external user icon untouched")

    settings[C.SETTING_ACTION_CUSTOM_ICONS] = nil
    os.execute('rm -rf "' .. ext_dir .. '"')
end

-- 8b. Exhaustive v6.4.1 legacy filename migration (all 44 entries) across
-- bare names, relative paths, Kindle absolute paths, and Kobo absolute paths.
do
    local aliases = ButtonSettings.LEGACY_BUNDLE_ICON_ALIASES
    local alias_count = 0
    local bundled_dir = T.plugin .. "/floatingdictionary-images"
    local sorted_old = {}
    for old_name in pairs(aliases) do
        alias_count = alias_count + 1
        table.insert(sorted_old, old_name)
    end
    table.sort(sorted_old)
    T.check(alias_count == 44, "LEGACY_BUNDLE_ICON_ALIASES has all 44 v6.4.1 bundled SVGs")

    local prefixes = {
        "",
        "plugins/FloatDict.koplugin/floatingdictionary-images/",
        "/mnt/us/koreader/plugins/FloatDict.koplugin/floatingdictionary-images/",
        "/mnt/onboard/.adds/koreader/plugins/FloatDict.koplugin/floatingdictionary-images/",
    }
    for _, old_name in ipairs(sorted_old) do
        local new_name = aliases[old_name]
        local expected_path = bundled_dir .. "/" .. new_name
        T.check(T.fileExists(expected_path), "migrated SVG exists on disk: " .. new_name)
        for _, prefix in ipairs(prefixes) do
            settings[C.SETTING_ACTION_CUSTOM_ICONS] = {
                [C.ACTION_HIGHLIGHT] = prefix .. old_name,
            }
            local resolved = plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT)
            T.check(resolved == expected_path,
                "legacy migrate " .. prefix .. old_name .. " -> " .. new_name)
            T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_HIGHLIGHT] == new_name,
                "legacy migrate persists bare name " .. new_name)
        end
    end

    -- External user paths sharing a legacy filename stay untouched (never migrated)
    local ext_legacy = "/tmp/floatdict_user_custom_icons/RESALTADOR.svg"
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = { [C.ACTION_HIGHLIGHT] = ext_legacy }
    T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == nil,
        "missing external user path with legacy filename is not migrated")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_HIGHLIGHT] == ext_legacy,
        "external user path value stays untouched in settings")
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = nil
end

-- 9. Duotone SVG gray fills (#cccccc from v6.4.0) stay intact through
-- resolveIconFile while currentColor in external SVGs becomes #000000.
do
    local stub_mods = {
        "ui/widget/container/centercontainer",
        "ui/widget/container/framecontainer",
        "ui/gesturerange",
        "ui/widget/horizontalspan",
        "ui/widget/iconwidget",
        "ui/widget/container/inputcontainer",
        "ui/size",
        "ui/widget/textwidget",
    }
    local saved_mods = {}
    for _, name in ipairs(stub_mods) do
        saved_mods[name] = package.loaded[name]
        if package.loaded[name] == nil then
            if name == "ui/widget/container/inputcontainer" then
                package.loaded[name] = { extend = function(_, o) return o or {} end }
            elseif name == "ui/size" then
                package.loaded[name] = { padding = { button = 5 }, border = { thin = 1 } }
            else
                package.loaded[name] = { new = function(_, o) return o or {} end }
            end
        end
    end

    local ButtonWidgets = dofile(T.plugin .. "/modules/button_widgets.lua")
    local resolveIconFile = ButtonWidgets.resolveIconFile

    -- Real bundled Duotone SVGs keep their original v6.4.0 #cccccc fill untouched
    for _, fname in ipairs({ "History (Duotone).svg", "Translate (Duotone).svg" }) do
        local duo_svg = T.plugin .. "/floatingdictionary-images/" .. fname
        local resolved_duo = resolveIconFile(duo_svg)
        T.check(resolved_duo == duo_svg, "resolveIconFile leaves " .. fname .. " path untouched")
        local f_duo = assert(io.open(resolved_duo, "rb"))
        local duo_raw = f_duo:read("*a")
        f_duo:close()
        T.check(duo_raw:find("#cccccc", 1, true) ~= nil,
            "resolved " .. fname .. " preserves v6.4.0 #cccccc gray fill")
        T.check(duo_raw:find("#000000", 1, true) ~= nil,
            "resolved " .. fname .. " preserves #000000 stroke/detail")
    end

    -- External SVG with currentColor converts only currentColor to #000000, preserving #cccccc fill
    os.execute('mkdir -p "/tmp/floatdict-svg"')
    local ext_svg = "/tmp/floatdict_currentcolor_duotone_test.svg"
    local f_out = assert(io.open(ext_svg, "wb"))
    f_out:write('<svg><circle fill="#cccccc"/><path stroke="currentColor"/></svg>')
    f_out:close()
    local resolved_ext = resolveIconFile(ext_svg)
    T.check(resolved_ext ~= ext_svg, "resolveIconFile writes cached copy for external currentColor SVG")
    local f_ext = assert(io.open(resolved_ext, "rb"))
    local ext_raw = f_ext:read("*a")
    f_ext:close()
    T.check(not ext_raw:lower():find("currentcolor", 1, true),
        "external SVG currentColor is replaced")
    T.check(ext_raw:find('stroke="#000000"', 1, true) ~= nil,
        "external SVG currentColor becomes #000000")
    T.check(ext_raw:find('fill="#cccccc"', 1, true) ~= nil,
        "external SVG preserves explicit #cccccc gray fill")
    os.remove(ext_svg)
    if resolved_ext ~= ext_svg then
        os.remove(resolved_ext)
    end

    for _, name in ipairs(stub_mods) do
        package.loaded[name] = saved_mods[name]
    end
end

-- 10. Icon set = Custom folder: auto-match (case-insensitive, spaces/hyphens/underscores),
-- fallback to Editorial Line, manual override priority, and auto-open folder chooser.
do
    local lfs = package.loaded["libs/libkoreader-lfs"]
    local orig_attr, orig_dir = lfs.attributes, lfs.dir

    local custom_dir = "/tmp/floatdict_custom_set_test"
    os.execute('rm -rf "' .. custom_dir .. '" && mkdir -p "' .. custom_dir .. '"')
    local files = {
        "highlight.svg",
        "arrow-left.svg",
        "fulltext_search.png",
        "arrow_right.png",
        "Arrow Right.svg",
        "x_ray.svg",
        "manual-override.svg",
    }
    for _, name in ipairs(files) do
        local f = assert(io.open(custom_dir .. "/" .. name, "wb"))
        f:write("<svg/>")
        f:close()
    end

    lfs.attributes = function(path, field)
        local mode = nil
        if path == custom_dir then
            mode = "directory"
        elseif path:sub(1, #custom_dir + 1) == custom_dir .. "/" then
            local name = path:sub(#custom_dir + 2)
            for _, f in ipairs(files) do
                if f == name then
                    mode = "file"
                    break
                end
            end
        end
        if not mode then
            return orig_attr(path, field)
        end
        if field == "mode" then
            return mode
        end
        return { mode = mode }
    end
    lfs.dir = function(path)
        if path ~= custom_dir then
            return function() return nil end
        end
        local i = 0
        return function()
            i = i + 1
            return files[i]
        end
    end

    -- Menu exposes 3 Icon set options + Custom folder path row below a separator
    settings[C.SETTING_CUSTOM_ICONS_DIR] = nil
    settings[C.SETTING_ICON_SET] = C.ICON_SET_LINE
    local bi_items = plugin:genButtonsAndIconsMenu()
    local display_row, icon_set_row
    for _, row in ipairs(bi_items) do
        local t = row.text_func and row.text_func() or ""
        if t:find("^Button display:") then display_row = row end
        if t:find("^Icon set:") then icon_set_row = row end
    end
    T.check(display_row and display_row.text_func() == "Button display: Icons",
        "Button display does not repeat Icon set in parentheses")
    local mixed_opt = display_row.sub_item_table[3]
    T.check(mixed_opt and mixed_opt.text == "Mixed" and type(mixed_opt.help_text) == "string" and mixed_opt.help_text ~= "",
        "Mixed option exposes explanatory help_text")
    T.check(icon_set_row ~= nil and #icon_set_row.sub_item_table == 4,
        "Icon set submenu exposes 3 sets + Custom folder path row")
    local custom_opt = icon_set_row.sub_item_table[3]
    local path_opt = icon_set_row.sub_item_table[4]
    T.check(custom_opt.text == "Custom folder" and custom_opt.separator == true,
        "3rd Icon set option is Custom folder with separator before path row")
    T.check(path_opt.text_func() == "Custom folder path: not set",
        "Custom folder path shows 'not set' when no external folder chosen")
    T.check(path_opt.enabled_func() == false,
        "Custom folder path is disabled while Icon set is not Custom folder")

    -- Rejecting floatingdictionary-images/ shows InfoMessage and does not activate Custom folder
    local info_msgs = {}
    local orig_info = package.loaded["ui/widget/infomessage"]
    local orig_ui = package.loaded["ui/uimanager"]
    package.loaded["ui/widget/infomessage"] = { new = function(_, o) return o end }
    local orig_show = orig_ui.show
    orig_ui.show = function(_, w)
        if w and w.text then table.insert(info_msgs, w.text) end
    end
    local orig_chooser = plugin.showCustomIconsFolderChooser
    plugin.showCustomIconsFolderChooser = function(_, _, on_confirm)
        if on_confirm then
            on_confirm(T.plugin .. "/floatingdictionary-images")
        end
    end
    custom_opt.callback(nil)
    orig_ui.show = orig_show
    package.loaded["ui/widget/infomessage"] = orig_info
    T.check(#info_msgs == 1 and info_msgs[1]:find("Use Editorial Line or Bold Duotone", 1, true) ~= nil,
        "picking floatingdictionary-images/ shows InfoMessage")
    T.check(plugin:getIconSet() == C.ICON_SET_LINE and plugin:getCustomIconsDirOverride() == nil,
        "picking floatingdictionary-images/ does not activate Custom folder")

    -- Canceling folder chooser keeps previous Icon set intact (no Custom folder + Default)
    local chooser_opened = 0
    plugin.showCustomIconsFolderChooser = function(_, _, _, on_cancel)
        chooser_opened = chooser_opened + 1
        if on_cancel then
            on_cancel()
        end
    end
    custom_opt.callback(nil)
    T.check(chooser_opened == 1, "selecting Custom folder without override opens folder chooser")
    T.check(plugin:getIconSet() == C.ICON_SET_LINE, "canceling chooser leaves previous Icon set unchanged")
    T.check(plugin:getCustomIconsDirOverride() == nil, "canceling chooser leaves custom folder unset")

    -- Confirming folder chooser persists override and switches Icon set to custom
    plugin.showCustomIconsFolderChooser = function(_, _, on_confirm)
        chooser_opened = chooser_opened + 1
        if on_confirm then
            on_confirm(custom_dir)
        end
    end
    local tm_updates = 0
    custom_opt.callback({ updateItems = function() tm_updates = tm_updates + 1 end })
    T.check(chooser_opened == 2, "confirming Custom folder chooser completes selection")
    T.check(plugin:getIconSet() == C.ICON_SET_CUSTOM, "Icon set persists as custom")
    T.check(plugin:getCustomIconsDirOverride() == custom_dir, "chosen folder saved as custom icons dir")
    T.check(tm_updates == 1, "confirming folder chooser updates Icon set submenu items")
    T.check(path_opt.enabled_func() == true,
        "Custom folder path is enabled once Custom folder is active")
    T.check(display_row.text_func() == "Button display: Icons",
        "Button display stays clean without repeating Custom folder")
    T.check(icon_set_row.text_func() == "Icon set: Custom folder",
        "Buttons & Icons row reflects Icon set: Custom folder")
    T.check(path_opt.text_func():find("floatdict_custom_set_test", 1, true) ~= nil,
        "Custom folder path row reflects selected directory")

    -- Custom folder path row itself also opens folder chooser
    path_opt.callback(nil)
    T.check(chooser_opened == 3, "Custom folder path row opens folder chooser")
    plugin.showCustomIconsFolderChooser = orig_chooser

    -- Auto-match: case-insensitive, spaces/hyphens/underscores, .svg preferred over .png
    T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file == custom_dir .. "/highlight.svg",
        "Custom folder matches highlight.svg (case-insensitive)")
    T.check(plugin:getActionIconSpec(C.ACTION_NAV_PREV).icon_file == custom_dir .. "/arrow-left.svg",
        "Custom folder matches arrow-left.svg (hyphen)")
    T.check(plugin:getActionIconSpec(C.ACTION_SEARCH_BOOK).icon_file == custom_dir .. "/fulltext_search.png",
        "Custom folder matches fulltext_search.png (underscore + PNG)")
    T.check(plugin:getActionIconSpec(C.ACTION_NAV_NEXT).icon_file == custom_dir .. "/Arrow Right.svg",
        "Custom folder prefers .svg over .png on normalized match collision")
    T.check(plugin:getActionIconSpec("ext:xray_lookup").icon_file == custom_dir .. "/x_ray.svg",
        "Custom folder matches external button x_ray.svg")

    -- Fallback to bundled Editorial Line when icon missing in custom folder
    T.check(plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Wikipedia.svg", 1, true) ~= nil
        and plugin:getActionIconSpec(C.ACTION_WIKIPEDIA).icon_file:find("Duotone", 1, true) == nil,
        "missing icon in custom folder falls back to bundled Editorial Line SVG")

    -- Explicit manual per-button override beats custom folder auto-match
    local hl_default_sub = plugin:genSingleButtonSubmenu(C.ACTION_HIGHLIGHT, function() return {} end, "Dictionary bar buttons")
    local hl_default_status = ""
    for _, s in ipairs(hl_default_sub) do
        local t = s.text_func and s.text_func() or ""
        if t:find("^Icon:") then hl_default_status = t end
    end
    T.check(hl_default_status == "Icon: default (highlight.svg)",
        "auto-matched set icon shows 'Icon: default (<file>)'")

    local manual_path = custom_dir .. "/manual-override.svg"
    plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, manual_path)
    T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file == manual_path,
        "manual per-button override takes precedence over Custom folder auto-match")
    local hl_custom_set_sub = plugin:genSingleButtonSubmenu(C.ACTION_HIGHLIGHT, function() return {} end, "Dictionary bar buttons")
    local saw_custom_label, saw_use_set_default = false, false
    for _, s in ipairs(hl_custom_set_sub) do
        local t = s.text or (s.text_func and s.text_func()) or ""
        if t == "Icon: manual-override.svg (custom)" then saw_custom_label = true end
        if t == "Use set default" then saw_use_set_default = true end
    end
    T.check(saw_custom_label, "manual override status shows '(custom)'")
    T.check(saw_use_set_default, "Custom folder mode labels reset row 'Use set default'")

    -- Bundled Duotone override is also preserved in Custom folder mode
    local duo_override = T.plugin .. "/floatingdictionary-images/Highlight (Duotone).svg"
    plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, duo_override)
    T.check(plugin:getActionIconSpec(C.ACTION_HIGHLIGHT).icon_file == duo_override,
        "manual bundled Duotone override stays Duotone in Custom folder mode")

    -- Cleanup
    plugin:setActionCustomIcon(C.ACTION_HIGHLIGHT, nil)
    plugin:setCustomIconsDirOverride(nil)
    plugin:setLastBrowsedIconsDir(nil)
    plugin:setIconSet(C.ICON_SET_LINE)
    lfs.attributes, lfs.dir = orig_attr, orig_dir
    os.execute('rm -rf "' .. custom_dir .. '"')
end

-- 11. Dead legacy menu removed
T.check(plugin.genActionCustomIconMenu == nil, "genActionCustomIconMenu removed")

-- 12. Nearby-word arrows and result-navigation arrows stay distinct across sets and SVG files
do
    local function readAll(path)
        local f = assert(io.open(path, "rb"))
        local data = f:read("*a")
        f:close()
        return data
    end

    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_NAV_PREV] == "Arrow Left", "nav_prev defaults to Arrow Left")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_NAV_NEXT] == "Arrow Right", "nav_next defaults to Arrow Right")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_WORD_PREV] == "Arrow Up", "word_prev defaults to Arrow Up")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_WORD_NEXT] == "Arrow Down", "word_next defaults to Arrow Down")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_WORD_NEXT] ~= C.DEFAULT_BUNDLE_ICONS[C.ACTION_NAV_NEXT],
        "word_next and nav_next never share the same default icon basename")

    local saved_icons = settings[C.SETTING_ACTION_CUSTOM_ICONS]
    local saved_set = settings[C.SETTING_ICON_SET]
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = {}
    plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)

    for _, pair in ipairs({
        { C.ICON_SET_LINE, "Arrow Up.svg", "Arrow Down.svg", "Arrow Left.svg", "Arrow Right.svg" },
        { C.ICON_SET_DUOTONE, "Arrow Up (Duotone).svg", "Arrow Down (Duotone).svg", "Arrow Left (Duotone).svg", "Arrow Right (Duotone).svg" },
    }) do
        local set_id, up_name, down_name, left_name, right_name = pair[1], pair[2], pair[3], pair[4], pair[5]
        plugin:setIconSet(set_id)
        local up_spec = plugin:getActionIconSpec(C.ACTION_WORD_PREV)
        local down_spec = plugin:getActionIconSpec(C.ACTION_WORD_NEXT)
        local left_spec = plugin:getActionIconSpec(C.ACTION_NAV_PREV)
        local right_spec = plugin:getActionIconSpec(C.ACTION_NAV_NEXT)

        T.check(up_spec.icon_file and up_spec.icon_file:sub(-#up_name) == up_name,
            set_id .. ": word_prev resolves to " .. up_name)
        T.check(down_spec.icon_file and down_spec.icon_file:sub(-#down_name) == down_name,
            set_id .. ": word_next resolves to " .. down_name)
        T.check(left_spec.icon_file and left_spec.icon_file:sub(-#left_name) == left_name,
            set_id .. ": nav_prev resolves to " .. left_name)
        T.check(right_spec.icon_file and right_spec.icon_file:sub(-#right_name) == right_name,
            set_id .. ": nav_next resolves to " .. right_name)
        T.check(down_spec.icon_file ~= right_spec.icon_file,
            set_id .. ": word_next and nav_next resolve to distinct SVG files")
        T.check(readAll(down_spec.icon_file) ~= readAll(right_spec.icon_file),
            set_id .. ": word_next and nav_next SVG contents differ")
        T.check(readAll(up_spec.icon_file) ~= readAll(down_spec.icon_file),
            set_id .. ": word_prev and word_next SVG contents differ")
    end

    local aliases = ButtonSettings.LEGACY_BUNDLE_ICON_ALIASES
    T.check(aliases["FLECHA ABAJO.svg"] == "Arrow Down.svg", "legacy alias preserves Arrow Down")
    T.check(aliases["FLECHA ABAJO (Duotone).svg"] == "Arrow Down (Duotone).svg", "legacy alias preserves Arrow Down (Duotone)")
    T.check(aliases["FLECHA DERECHA.svg"] == "Arrow Right.svg", "legacy alias preserves Arrow Right")
    T.check(aliases["FLECHA DERECHA (Duotone).svg"] == "Arrow Right (Duotone).svg", "legacy alias preserves Arrow Right (Duotone)")

    settings[C.SETTING_ACTION_CUSTOM_ICONS] = saved_icons
    settings[C.SETTING_ICON_SET] = saved_set
    plugin.plugin_icon_cache = {}
end

-- Add Note and Settings actions are registered in C.ACTIONS (hidden by default)
-- and Add Note is not duplicated in Small Menu candidates.
do
    local note_action = C.ACTION_BY_ID[C.SMALL_MENU_ACTION_ADD_NOTE]
    local settings_action = C.ACTION_BY_ID[C.ACTION_SETTINGS]
    T.check(note_action ~= nil and note_action.default_hidden == true,
        "Add Note is registered in C.ACTIONS with default_hidden=true")
    T.check(settings_action ~= nil and settings_action.default_hidden == true,
        "Settings is registered in C.ACTIONS with default_hidden=true")
    T.check(plugin:isActionVisible(C.SMALL_MENU_ACTION_ADD_NOTE) == false,
        "Add Note is hidden by default in dictionary bar")
    T.check(plugin:isActionVisible(C.ACTION_SETTINGS) == false,
        "Settings is hidden by default in dictionary bar")

    local sm_note_count = 0
    for _, item in ipairs(plugin:genSmallMenuButtonsMenu()) do
        if item and item.text and item.text:find("Add Note", 1, true) then
            sm_note_count = sm_note_count + 1
        end
    end
    T.check(sm_note_count <= 1, "Add Note is not duplicated in small menu candidates")
end

-- Legacy icon coexistence on disk (after OTA/dev zip extract without cleanup),
-- eager migrateLegacyBundledIcons() including hidden/virtual ids, and
-- getAvailableCustomIcons() duplicate filtering (FAT32 vs ext4 + symlink).
do
    local tmp_root = "/tmp/floatdict_legacy_dedup_test"
    local tmp_plugin = tmp_root .. "/FloatDict.koplugin"
    local tmp_icons = tmp_plugin .. "/floatingdictionary-images"
    local tmp_symlink_plugin = tmp_root .. "/symlink_plugin"
    local tmp_ext = tmp_root .. "/ext_icons"
    os.execute('rm -rf "' .. tmp_root .. '" && mkdir -p "' .. tmp_icons .. '" "' .. tmp_ext .. '"')
    os.execute('ln -s "' .. tmp_plugin .. '" "' .. tmp_symlink_plugin .. '"')

    local function touch(path, body)
        local f = assert(io.open(path, "w"))
        f:write(body or "<svg/>")
        f:close()
    end

    touch(tmp_icons .. "/Highlight.svg", "<svg id='en'/>")
    touch(tmp_icons .. "/RESALTADOR.svg", "<svg id='es'/>")
    touch(tmp_icons .. "/Translate (Duotone).svg", "<svg fill='#cccccc'/>")
    touch(tmp_icons .. "/TRADUCIR (Duotone).svg", "<svg fill='#ffffff'/>")
    touch(tmp_icons .. "/Edit.svg", "<svg id='edit-en'/>")
    touch(tmp_icons .. "/LAPIZ.svg", "<svg id='edit-es'/>")
    touch(tmp_icons .. "/Close.svg", "<svg id='close-en'/>")
    touch(tmp_icons .. "/Dictionary.svg", "<svg id='dict-en'/>")
    touch(tmp_icons .. "/DICCIONARIO.svg", "<svg id='dict-es'/>")
    touch(tmp_icons .. "/Bookmark.svg", "<svg id='bm-en'/>")
    touch(tmp_icons .. "/MARCADOR.svg", "<svg id='bm-es'/>")
    touch(tmp_icons .. "/AI.svg", "<svg id='ai'/>")
    touch(tmp_icons .. "/ANKI.svg", "<svg id='anki-single'/>")
    touch(tmp_icons .. "/MyCustom.svg", "<svg id='user'/>")
    touch(tmp_icons .. "/logo.svg", "<svg id='logo'/>")

    touch(tmp_ext .. "/RESALTADOR.svg", "<svg id='ext-es'/>")
    touch(tmp_ext .. "/Highlight.svg", "<svg id='ext-en'/>")

    local saved_path = plugin.path
    local saved_icons = settings[C.SETTING_ACTION_CUSTOM_ICONS]
    local saved_flush = G_reader_settings.flush
    local lfs_stub = package.loaded["libs/libkoreader-lfs"]
    local saved_lfs_dir = lfs_stub.dir
    local util_stub = package.loaded["ffi/util"]
    local saved_realpath = util_stub.realpath
    lfs_stub.dir = function(d)
        local list = {}
        local p = io.popen('ls -1a "' .. d .. '" 2>/dev/null')
        if p then
            for line in p:lines() do
                list[#list + 1] = line
            end
            p:close()
        end
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end
    util_stub.realpath = function(path)
        local p = io.popen('readlink -f "' .. path .. '" 2>/dev/null')
        if not p then return nil end
        local out = p:read("*l")
        p:close()
        return out
    end
    local flush_count = 0
    G_reader_settings.flush = function() flush_count = flush_count + 1 end
    plugin.path = tmp_plugin

    -- 1. getActionCustomIcon migrates immediately even while legacy SVG exists on disk
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = {
        [C.ACTION_HIGHLIGHT] = "RESALTADOR.svg",
        [C.ACTION_TRANSLATE] = "TRADUCIR (Duotone).svg",
        [C.ACTION_WIKIPEDIA] = tmp_ext .. "/RESALTADOR.svg",
    }
    T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == tmp_icons .. "/Highlight.svg",
        "getActionCustomIcon prefers Highlight.svg even while RESALTADOR.svg exists")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_HIGHLIGHT] == "Highlight.svg",
        "getActionCustomIcon persists Highlight.svg")
    T.check(plugin:getActionCustomIcon(C.ACTION_TRANSLATE) == tmp_icons .. "/Translate (Duotone).svg",
        "getActionCustomIcon migrates TRADUCIR (Duotone).svg to fixed Translate (Duotone).svg")
    T.check(plugin:getActionCustomIcon(C.ACTION_WIKIPEDIA) == tmp_ext .. "/RESALTADOR.svg",
        "getActionCustomIcon leaves existing external RESALTADOR.svg untouched")

    -- 2. migrateLegacyBundledIcons migrates visible, hidden, and virtual ids and flushes once
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = {
        [C.ACTION_EDIT_WORD] = "LAPIZ.svg",
        [C.ACTION_CLOSE] = tmp_icons .. "/MARCADOR.svg",
        [C.ACTION_KINDLE_DICTIONARY] = "plugins/FloatDict.koplugin/floatingdictionary-images/DICCIONARIO.svg",
        [C.ACTION_HIGHLIGHT] = C.DEFAULT_ICON_NONE_SENTINEL,
        [C.ACTION_TRANSLATE] = C.DEFAULT_ICON_USE_BUNDLE_SENTINEL,
        [C.ACTION_WIKIPEDIA] = tmp_ext .. "/RESALTADOR.svg",
    }
    flush_count = 0
    T.check(plugin:migrateLegacyBundledIcons() == true, "migrateLegacyBundledIcons reports changes")
    T.check(flush_count == 1, "migrateLegacyBundledIcons flushes once on change")
    local migrated = settings[C.SETTING_ACTION_CUSTOM_ICONS]
    T.check(migrated[C.ACTION_EDIT_WORD] == "Edit.svg", "hidden action migrated")
    T.check(migrated[C.ACTION_CLOSE] == "Bookmark.svg", "virtual ACTION_CLOSE migrated")
    T.check(migrated[C.ACTION_KINDLE_DICTIONARY] == "Dictionary.svg", "virtual ACTION_KINDLE_DICTIONARY migrated")
    T.check(migrated[C.ACTION_HIGHLIGHT] == C.DEFAULT_ICON_NONE_SENTINEL, "none sentinel untouched")
    T.check(migrated[C.ACTION_TRANSLATE] == C.DEFAULT_ICON_USE_BUNDLE_SENTINEL, "bundle sentinel untouched")
    T.check(migrated[C.ACTION_WIKIPEDIA] == tmp_ext .. "/RESALTADOR.svg", "external path untouched")
    T.check(plugin:migrateLegacyBundledIcons() == false, "second migrateLegacyBundledIcons is a no-op")
    T.check(flush_count == 1, "migrateLegacyBundledIcons does not flush when unchanged")

    -- 3. getAvailableCustomIcons hides only obsolete duplicates in default dir
    local function toSet(list)
        local s = {}
        for _, v in ipairs(list) do s[v] = true end
        return s
    end
    local listed = toSet(plugin:getAvailableCustomIcons(tmp_icons))
    T.check(listed["Highlight.svg"] == true, "keeps Highlight.svg")
    T.check(listed["RESALTADOR.svg"] == nil, "hides duplicate RESALTADOR.svg")
    T.check(listed["Translate (Duotone).svg"] == true, "keeps Translate (Duotone).svg")
    T.check(listed["TRADUCIR (Duotone).svg"] == nil, "hides duplicate TRADUCIR (Duotone).svg")
    T.check(listed["AI.svg"] == true, "keeps identity AI.svg")
    T.check(listed["ANKI.svg"] == true, "keeps single FAT32-style ANKI.svg when Anki.svg is absent")
    T.check(listed["MyCustom.svg"] == true, "keeps user custom file MyCustom.svg in default dir")
    T.check(listed["logo.svg"] == nil, "still excludes logo.svg")

    -- Adding separate Anki.svg (case-sensitive fs) hides duplicate ANKI.svg
    touch(tmp_icons .. "/Anki.svg", "<svg id='anki-en'/>")
    local listed_cs = toSet(plugin:getAvailableCustomIcons(tmp_icons))
    T.check(listed_cs["Anki.svg"] == true, "keeps Anki.svg")
    T.check(listed_cs["ANKI.svg"] == nil, "hides ANKI.svg when Anki.svg exists separately")

    -- Symlinked default dir still filters duplicates
    local listed_sym = toSet(plugin:getAvailableCustomIcons(tmp_symlink_plugin .. "/floatingdictionary-images"))
    T.check(listed_sym["RESALTADOR.svg"] == nil and listed_sym["Highlight.svg"] == true,
        "symlinked default dir still hides legacy duplicates")

    -- External custom folder never filters Spanish filenames
    local listed_ext = toSet(plugin:getAvailableCustomIcons(tmp_ext))
    T.check(listed_ext["RESALTADOR.svg"] == true and listed_ext["Highlight.svg"] == true,
        "external custom folder preserves both RESALTADOR.svg and Highlight.svg")

    plugin.path = saved_path
    settings[C.SETTING_ACTION_CUSTOM_ICONS] = saved_icons
    G_reader_settings.flush = saved_flush
    lfs_stub.dir = saved_lfs_dir
    util_stub.realpath = saved_realpath
    plugin.plugin_icon_cache = {}
    os.execute('rm -rf "' .. tmp_root .. '"')
end

T.finish("test_default_icons")
