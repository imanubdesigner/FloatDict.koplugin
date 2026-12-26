--[[--
Tests for popup font size presets (issue #24):
  1. POPUP_FONT_SIZES includes 14 and 18 in ascending order with +2 steps across 12..20.
  2. getPopupFontSize / setPopupFontSize accept and persist 14 and 18 and fall back to default on invalid values.
  3. showPopupFontSizeDialog passes value_table and the matching value_index, and persists spin.value.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
local shown_spin = nil
package.loaded["ui/uimanager"] = {
    show = function(_, w) shown_spin = w end,
    close = noop,
    setDirty = noop,
}
package.loaded["ui/widget/spinwidget"] = {
    new = function(_, opts) return opts end,
}
package.loaded["device"] = {
    screen = { scaleBySize = function(_, n) return n * 2 end },
}
table.insert(package.loaders, function()
    return function() return setmetatable({}, { __index = function() return noop end }) end
end)

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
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
local plugin = {}
load("modules/appearance_settings").attach(plugin)

local expected = { 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 34, 38, 44 }
T.check(#C.POPUP_FONT_SIZES == #expected, "POPUP_FONT_SIZES has 13 entries")
for i, size in ipairs(expected) do
    T.check(C.POPUP_FONT_SIZES[i] == size, "POPUP_FONT_SIZES[" .. i .. "] == " .. size)
    if i > 1 then
        T.check(C.POPUP_FONT_SIZES[i] > C.POPUP_FONT_SIZES[i - 1], "strictly ascending at index " .. i)
    end
end

T.check(plugin:getPopupFontSize() == C.POPUP_FONT_SIZE_DEFAULT, "unset setting returns default (20)")

for _, pair in ipairs({ { 14, 2 }, { 18, 4 } }) do
    local size, expected_index = pair[1], pair[2]
    T.check(plugin:setPopupFontSize(size) == size, "setPopupFontSize returns " .. size)
    T.check(plugin:getPopupFontSize() == size, "getPopupFontSize returns persisted " .. size)
    T.check(plugin:getInterfaceFontSize() == size * 2, "getInterfaceFontSize scales " .. size)

    local updates = 0
    local tm = { updateItems = function() updates = updates + 1 end }
    shown_spin = nil
    plugin:showPopupFontSizeDialog(tm)
    T.check(shown_spin ~= nil, "SpinWidget shown for " .. size)
    T.check(shown_spin.value_table == C.POPUP_FONT_SIZES, "SpinWidget uses C.POPUP_FONT_SIZES")
    T.check(shown_spin.value_index == expected_index, "SpinWidget value_index for " .. size .. " is " .. expected_index)
    shown_spin.callback({ value = 20 })
    T.check(plugin:getPopupFontSize() == 20 and updates == 1, "callback persists value and refreshes menu")
end

for _, invalid in ipairs({ 15, 99, "18" }) do
    settings[C.SETTING_POPUP_FONT_SIZE] = invalid
    T.check(plugin:getPopupFontSize() == C.POPUP_FONT_SIZE_DEFAULT,
        "invalid saved value falls back to default: " .. tostring(invalid))
    T.check(plugin:setPopupFontSize(invalid) == C.POPUP_FONT_SIZE_DEFAULT,
        "setPopupFontSize falls back to default: " .. tostring(invalid))
end

T.finish("test_popup_font_size")
