--[[--
Tests for Minimal mode (Appearance > Minimal mode):
  1. Off by default, and the toggle persists.
  2. The payload keeps the word and definition but drops the dictionary name
     and the "n/m" counter, in every popup style and for every result kind.
  3. The Highlight / Add Note small menu does not open next to a definition,
     but still opens when there is none, or when Minimal mode is off.
The card layout itself is covered in test_popup_layout.lua.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
local scheduled = {}
package.loaded["ui/uimanager"] = {
    show = noop, close = noop, setDirty = noop,
    scheduleIn = function(_, _, fn) table.insert(scheduled, fn) end,
}
package.loaded["device"] = {
    screen = { scaleBySize = function(_, n) return n end },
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
local Styles = load("modules/styles")
Styles.getDocFontFamily = function() return "serif" end
Styles.getDocFontFace = function() return {}, false end

local plugin = {}
load("modules/appearance_settings").attach(plugin)
load("modules/preview").attach(plugin)
load("modules/reader_patches").attach(plugin)

-- 1. setting
T.check(plugin:isMinimalModeEnabled() == false, "off by default")
local item
for _, entry in ipairs(plugin:genAppearanceMenu()) do
    if entry.text == "Minimal mode" then
        item = entry
    end
end
T.check(item ~= nil, "Appearance menu offers Minimal mode")
item.callback()
T.check(item.checked_func() == true, "menu entry turns it on")
item.callback()
T.check(item.checked_func() == false, "menu entry turns it off again")

-- 2. payload
local result = { word = "ephemeral", dict = "Oxford Test", definition = "lasting briefly" }
for _, style in ipairs(Styles.POPUP_STYLES) do
    plugin:setPopupStyle(style.id)

    plugin:setMinimalModeEnabled(false)
    local full = plugin:buildPreviewPayload("ephemeral", result, 1, 3)
    T.check(T.contains(full.html_body, "Oxford Test"), style.id .. ": dictionary name shown normally")
    T.check(T.contains(full.html_body .. (full.header_counter or ""), "1/3"), style.id .. ": counter shown normally")

    plugin:setMinimalModeEnabled(true)
    local p = plugin:buildPreviewPayload("ephemeral", result, 1, 3)
    T.check(p.minimal == true, style.id .. ": payload flagged minimal")
    T.check(T.contains(p.html_body .. (p.header_word or ""), "ephemeral"), style.id .. ": word kept")
    T.check(T.contains(p.html_body, "lasting briefly"), style.id .. ": definition kept")
    T.check(not T.contains(p.html_body, "Oxford Test"), style.id .. ": no dictionary name")
    T.check(not T.contains(p.html_body .. (p.header_counter or ""), "1/3"), style.id .. ": no counter")
    T.check(not T.contains(p.html_body, "floatdict://"), style.id .. ": no dictionary picker link")
end

-- 3. small menu
local menus, previews = 0, 0
plugin.ui = { dictionary = { showDict = noop } }
plugin.showFloatingActionMenuForSelection = function() menus = menus + 1 end
plugin.showPreview = function() previews = previews + 1 end
plugin.isPreviewEnabled = function() return settings.preview ~= false end
plugin.rememberSelection = noop
plugin.maybeAutoSaveLookup = noop
plugin:patchDictionary()

local function lookup(results)
    menus, previews, scheduled = 0, 0, {}
    plugin.ui.dictionary:showDict("ephemeral", results)
    for _, fn in ipairs(scheduled) do fn() end
end

plugin:setMinimalModeEnabled(true)
lookup({ result })
T.check(menus == 0 and previews == 1, "minimal: definition card opens without the small menu")
lookup({ { no_result = true } })
T.check(menus == 1, "minimal: small menu still opens when nothing was found")
lookup(nil)
T.check(menus == 1, "minimal: small menu still opens without results")
settings.preview = false
lookup({ result })
T.check(menus == 1, "minimal: small menu still opens when the card is disabled")
settings.preview = nil
plugin:setMinimalModeEnabled(false)
lookup({ result })
T.check(menus == 1 and previews == 1, "normal mode: small menu opens next to the card")

T.finish("test_minimal_mode")
