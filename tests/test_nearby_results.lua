--[[--
Regression tests for:
  1. Utils.mergeNearbyResults preserving other dictionaries when stepping to
     a nearby word (Previous/Next word) inside one dictionary.
  2. FloatingDictionaryPopup:isHtmlWidgetOverflowing detecting overflow on
     shrunk ScrollHtmlWidget instances so short entries never force swiping.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local function noop() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

-- Minimal Screen stub required by modules/utils.lua and modules/popup_widget.lua.
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 1072 end,
        getHeight = function() return 1448 end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}

-- Minimal InputContainer stub with :extend() so popup_widget.lua loads.
local InputContainer = {}
function InputContainer:extend(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end
package.loaded["ui/widget/container/inputcontainer"] = InputContainer

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local U = package.loaded["floatingdictionary._require"]("modules/utils")
local Popup = package.loaded["floatingdictionary._require"]("modules/popup_widget")

-- 1. Replaces only target_dict and keeps every other dictionary in place.
T.case("mergeNearbyResults keeps other dictionaries in place", function()
    local existing = {
        { dict = "DictA", word = "apple" },
        { dict = "DictB", word = "apple" },
        { dict = "DictC", word = "apple" },
    }
    local merged = U.mergeNearbyResults(existing, "DictB", {
        { dict = "DictB", word = "apricot" },
    })
    T.eq(#merged, 3, "merged keeps all 3 dictionaries")
    T.eq(merged[1].dict, "DictA")
    T.eq(merged[1].word, "apple")
    T.eq(merged[2].dict, "DictB")
    T.eq(merged[2].word, "apricot")
    T.eq(merged[3].dict, "DictC")
    T.eq(merged[3].word, "apple")
end)

-- 2. Collapses multiple old entries for target_dict into the new entries.
T.case("mergeNearbyResults collapses duplicate old entries for target_dict", function()
    local existing = {
        { dict = "DictA", word = "apple", def = "1" },
        { dict = "DictA", word = "apple", def = "2" },
        { dict = "DictB", word = "apple" },
    }
    local merged = U.mergeNearbyResults(existing, "DictA", {
        { dict = "DictA", word = "apply", def = "only" },
    })
    T.eq(#merged, 2, "old duplicate entries for DictA replaced")
    T.eq(merged[1].word, "apply")
    T.eq(merged[2].dict, "DictB")
end)

-- 3. Appends when target_dict was absent; returns existing if new_results empty.
T.case("mergeNearbyResults appends absent target_dict and keeps existing on empty", function()
    local existing = { { dict = "DictA", word = "apple" } }
    local merged = U.mergeNearbyResults(existing, "DictZ", {
        { dict = "DictZ", word = "zebra" },
    })
    T.eq(#merged, 2)
    T.eq(merged[2].dict, "DictZ")

    local unchanged = U.mergeNearbyResults(existing, "DictA", {})
    T.eq(#unchanged, 1)
    T.eq(unchanged[1].word, "apple")
end)

-- 4. Empty existing falls back to new_results.
T.case("mergeNearbyResults falls back to new_results when existing is empty", function()
    local fresh = U.mergeNearbyResults({}, "DictA", { { dict = "DictA", word = "a" } })
    T.eq(#fresh, 1)
    T.eq(fresh[1].word, "a")
end)

-- 5. isHtmlWidgetOverflowing detects multi-page ScrollHtmlWidget cleanly.
T.case("isHtmlWidgetOverflowing detects multi-page ScrollHtmlWidget", function()
    T.eq(Popup:isHtmlWidgetOverflowing(nil), false)
    T.eq(Popup:isHtmlWidgetOverflowing({}), false)
    T.eq(Popup:isHtmlWidgetOverflowing({
        htmlbox_widget = { getPageCount = function() return 1 end },
    }), false)
    T.eq(Popup:isHtmlWidgetOverflowing({
        htmlbox_widget = { getPageCount = function() return 2 end },
    }), true)
    T.eq(Popup:isHtmlWidgetOverflowing({
        htmlbox_widget = { page_count = 1 },
    }), false)
    T.eq(Popup:isHtmlWidgetOverflowing({
        htmlbox_widget = { page_count = 3 },
    }), true)
end)

T.finish("test_nearby_results")
