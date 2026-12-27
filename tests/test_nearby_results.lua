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

-- 6. Navigating to result N/M disables word_next when lookupWordInFastDict
--    cannot resolve next_word, and enables + steps when it resolves.
T.case("showResult disables word_prev/word_next when stepNearbyWord cannot resolve", function()
    local C = package.loaded["floatingdictionary._require"]("modules/constants")
    local orig_uimanager = package.loaded["ui/uimanager"]
    local orig_popup_new = Popup.new

    local shown_popups = {}
    package.loaded["ui/uimanager"] = {
        show = function(_, w) table.insert(shown_popups, w) end,
        close = noop,
        setDirty = noop,
        nextTick = noop,
        scheduleIn = noop,
    }
    Popup.new = function(_, opts)
        local obj = setmetatable({}, { __index = Popup })
        for k, v in pairs(opts or {}) do
            obj[k] = v
        end
        obj.close = noop
        return obj
    end

    local preview_mod = dofile(PLUGIN_DIR .. "modules/preview.lua")
    local nearby_calls = {}
    local lookup_calls = {}

    local results = {
        { dict = "Dict1", word = "scoppiare", definition = "def 1" },
        { dict = "Dict2", word = "scoppiare", definition = "def 2" },
        { dict = "Dict3", word = "scoppiare", definition = "def 3" },
        { dict = "Dict4", word = "scoppiare", definition = "def 4" },
        { dict = "Dict5", word = "scoppiare", definition = "def 5" },
    }
    local nearby_by_dict = {
        ["Dict1:scoppiare"] = { dict = "Dict1", prev_word = "scoppio", next_word = "scoppiato" },
        ["Dict4:scoppiare"] = { dict = "Dict4", prev_word = "scoppia", next_word = "scoppiato" },
        ["Dict4:scoppia"] = { dict = "Dict4", prev_word = "scopare", next_word = "scoppiare" },
    }
    local resolved_by_dict = {
        Dict1 = {
            scoppio = { { dict = "Dict1", word = "scoppio", definition = "prev 1" } },
            scoppiato = { { dict = "Dict1", word = "scoppiato", definition = "next 1" } },
        },
        Dict4 = {
            scoppia = { { dict = "Dict4", word = "scoppia", definition = "prev 4" } },
            scoppiare = { { dict = "Dict4", word = "scoppiare", definition = "def 4" } },
            -- scoppiato intentionally unresolvable (e.g. .idx collation mismatch or read failure)
        },
    }

    local owner = {
        path = PLUGIN_DIR,
        popup_stack = {},
        cascade_history = {
            {
                word = "scoppiare",
                results = results,
                dict_self = {},
            },
        },
        getDictionaryRankMap = function() return nil end,
        getInterfaceFontSize = function() return 20 end,
        getCardHeightRatio = function() return 0.4 end,
        isCardHeightFixed = function() return false end,
        getPopupBorderThickness = function() return 2 end,
        getPopupBorderColor = function() return 0 end,
        getPopupPositionMode = function() return C.POPUP_POSITION_SCREEN_EDGE end,
        getActionCustomIcon = function() return nil end,
        getActionIconSpec = function(_, id) return { id = id, text = id } end,
        getSearchText = function(_, w) return w end,
        getVisibleActions = function()
            return {
                { id = C.ACTION_WORD_PREV, kind = "word_prev", label = "Previous word" },
                { id = C.ACTION_WORD_NEXT, kind = "word_next", label = "Next word" },
                { id = C.ACTION_NAV_PREV, kind = "nav_prev", label = "Prev dict" },
                { id = C.ACTION_NAV_NEXT, kind = "nav_next", label = "Next dict" },
            }
        end,
        getNearbyDictionaryWords = function(_, _, res, w)
            table.insert(nearby_calls, res.dict)
            return nearby_by_dict[res.dict .. ":" .. tostring(res.word or w)]
        end,
        lookupWordInFastDict = function(_, _, dict_name, target_word)
            table.insert(lookup_calls, dict_name .. ":" .. tostring(target_word))
            local bucket = resolved_by_dict[dict_name]
            return bucket and bucket[target_word] or nil
        end,
        closeAllCards = noop,
        popCard = noop,
    }
    preview_mod.attach(owner)
    owner.buildPreviewPayload = function(_, w, r, idx, count)
        return {
            html_body = r.definition or "",
            header_word = w,
            header_counter = string.format(" · %d/%d", idx, count),
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            minimal = false,
        }
    end

    owner:renderCascadeFrame(false, false)
    local p1 = owner.current_popup
    T.eq(p1.header_counter, " · 1/5", "initial popup opens on 1/5")
    T.eq(p1.actions[1].spec.disabled, false, "word_prev enabled on 1/5 when resolvable")
    T.eq(p1.actions[2].spec.disabled, false, "word_next enabled on 1/5 when resolvable")

    -- Step to result 4/5 via nav_next (three times: 1 -> 2 -> 3 -> 4).
    p1.actions[4].callback()
    owner.current_popup.actions[4].callback()
    owner.current_popup.actions[4].callback()
    local p4 = owner.current_popup
    T.eq(p4.header_counter, " · 4/5", "navigated to 4/5")
    T.eq(nearby_calls[#nearby_calls], "Dict4", "getNearbyDictionaryWords queries current result Dict4")
    T.eq(p4.actions[1].spec.disabled, false, "word_prev enabled on 4/5 when prev_word resolves")
    T.eq(p4.actions[2].spec.disabled, true, "word_next disabled on 4/5 when lookupWordInFastDict returns nil")

    -- Tapping word_prev reuses prefetched results (no duplicate lookup) and updates popup.
    local lookups_before_step = #lookup_calls
    p4.actions[1].callback()
    local p_stepped = owner.current_popup
    T.eq(p_stepped.header_word, "scoppia", "word_prev navigates popup to scoppia")
    T.eq(p_stepped.header_counter, " · 4/5", "word_prev stays on Dict4 (4/5)")
    local found_dup = false
    for i = lookups_before_step + 1, #lookup_calls do
        if lookup_calls[i] == "Dict4:scoppia" then
            found_dup = true
        end
    end
    T.eq(found_dup, false, "stepNearbyWord reuses prefetched results without redundant lookup")

    -- Also guard empty-string candidates: "" is truthy in Lua but unresolvable.
    nearby_by_dict["Dict4:scoppiare"] = { dict = "Dict4", prev_word = "", next_word = "" }
    owner.cascade_history[1].results = results
    owner:renderCascadeFrame(false, false)
    owner.current_popup.actions[4].callback()
    owner.current_popup.actions[4].callback()
    owner.current_popup.actions[4].callback()
    local p_empty = owner.current_popup
    T.eq(p_empty.actions[1].spec.disabled, true, "empty prev_word disables word_prev")
    T.eq(p_empty.actions[2].spec.disabled, true, "empty next_word disables word_next")

    Popup.new = orig_popup_new
    package.loaded["ui/uimanager"] = orig_uimanager
end)

-- 7. Lemmatized lookup ('passeggera' -> 'passeggiare', 1/4 in Wiktionary IT):
--    - bounce-back-only next_word disables word_next instead of staying black
--    - mixed [bounce-back, real entry] drops the bounce-back and opens the real lemma at 1/4
--    - next_words skips a bounce-back candidate and advances to the first distinct lemma
T.case("showResult skips .syn bounce-backs on lemmatized lookup (passeggera -> passeggiare)", function()
    local C = package.loaded["floatingdictionary._require"]("modules/constants")
    local orig_uimanager = package.loaded["ui/uimanager"]
    local orig_popup_new = Popup.new

    package.loaded["ui/uimanager"] = {
        show = noop,
        close = noop,
        setDirty = noop,
        nextTick = noop,
        scheduleIn = noop,
    }
    Popup.new = function(_, opts)
        local obj = setmetatable({}, { __index = Popup })
        for k, v in pairs(opts or {}) do
            obj[k] = v
        end
        obj.close = noop
        return obj
    end

    local preview_mod = dofile(PLUGIN_DIR .. "modules/preview.lua")
    local base_results = {
        { dict = "Wiktionary IT", word = "passeggiare", definition = "def passeggiare" },
        { dict = "Dict2", word = "passeggera", definition = "def 2" },
        { dict = "Dict3", word = "passeggera", definition = "def 3" },
        { dict = "Dict4", word = "passeggera", definition = "def 4" },
    }
    local nearby_spec
    local lookup_table

    local owner = {
        path = PLUGIN_DIR,
        popup_stack = {},
        cascade_history = {
            {
                word = "passeggera",
                results = base_results,
                dict_self = {},
            },
        },
        getDictionaryRankMap = function() return nil end,
        getInterfaceFontSize = function() return 20 end,
        getCardHeightRatio = function() return 0.4 end,
        isCardHeightFixed = function() return false end,
        getPopupBorderThickness = function() return 2 end,
        getPopupBorderColor = function() return 0 end,
        getPopupPositionMode = function() return C.POPUP_POSITION_SCREEN_EDGE end,
        getActionCustomIcon = function() return nil end,
        getActionIconSpec = function(_, id) return { id = id, text = id } end,
        getSearchText = function(_, w) return w end,
        getVisibleActions = function()
            return {
                { id = C.ACTION_WORD_PREV, kind = "word_prev", label = "Previous word" },
                { id = C.ACTION_WORD_NEXT, kind = "word_next", label = "Next word" },
                { id = C.ACTION_NAV_PREV, kind = "nav_prev", label = "Prev dict" },
                { id = C.ACTION_NAV_NEXT, kind = "nav_next", label = "Next dict" },
            }
        end,
        getNearbyDictionaryWords = function()
            return nearby_spec
        end,
        lookupWordInFastDict = function(_, _, dict_name, target_word)
            return lookup_table[dict_name .. ":" .. tostring(target_word)]
        end,
        closeAllCards = noop,
        popCard = noop,
    }
    preview_mod.attach(owner)
    owner.buildPreviewPayload = function(_, w, r, idx, count)
        return {
            html_body = r.definition or "",
            header_word = (r and r.word) or w,
            header_counter = string.format(" · %d/%d", idx, count),
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            minimal = false,
        }
    end

    -- Case A: next_word resolves only back to 'passeggiare' (same lemma via .syn).
    nearby_spec = {
        dict = "Wiktionary IT",
        prev_word = "passeggiata",
        next_word = "passeggiato",
    }
    lookup_table = {
        ["Wiktionary IT:passeggiata"] = {
            { dict = "Wiktionary IT", word = "passeggiata", definition = "def passeggiata" },
        },
        ["Wiktionary IT:passeggiato"] = {
            { dict = "Wiktionary IT", word = "passeggiare", definition = "def passeggiare" },
        },
    }
    owner:renderCascadeFrame(false, false)
    local pa = owner.current_popup
    T.eq(pa.header_word, "passeggiare", "displays lemmatized headword")
    T.eq(pa.header_counter, " · 1/4", "shows 1/4")
    T.eq(pa.actions[1].spec.disabled, false, "word_prev enabled when passeggiata resolves")
    T.eq(pa.actions[2].spec.disabled, true, "word_next disabled when next_word bounces back to passeggiare")

    -- Case B: lookupWordInFastDict returns [bounce-back 'passeggiare', real 'passeggiato'].
    lookup_table["Wiktionary IT:passeggiato"] = {
        { dict = "Wiktionary IT", word = "passeggiare", definition = "def passeggiare" },
        { dict = "Wiktionary IT", word = "passeggiato", definition = "def passeggiato" },
    }
    owner:renderCascadeFrame(false, false)
    local pb = owner.current_popup
    T.eq(pb.actions[2].spec.disabled, false, "word_next enabled when distinct entry accompanies bounce-back")
    pb.actions[2].callback()
    T.eq(owner.current_popup.header_word, "passeggiato", "word_next skips bounce-back and opens passeggiato")
    T.eq(owner.current_popup.header_counter, " · 1/4", "counter stays 1/4 after dropping bounce-back")

    -- Case C: next_words advances past a bounce-back candidate to the first distinct lemma.
    owner.cascade_history[1].word = "passeggera"
    owner.cascade_history[1].results = base_results
    nearby_spec = {
        dict = "Wiktionary IT",
        prev_words = { "passeggiata" },
        next_words = { "passeggiato", "passeggino" },
    }
    lookup_table["Wiktionary IT:passeggiato"] = {
        { dict = "Wiktionary IT", word = "passeggiare", definition = "def passeggiare" },
    }
    lookup_table["Wiktionary IT:passeggino"] = {
        { dict = "Wiktionary IT", word = "passeggino", definition = "def passeggino" },
    }
    owner:renderCascadeFrame(false, false)
    local pc = owner.current_popup
    T.eq(pc.actions[2].spec.disabled, false, "word_next enabled via next_words fallback")
    pc.actions[2].callback()
    T.eq(owner.current_popup.header_word, "passeggino", "word_next jumps to first distinct lemma passeggino")
    T.eq(owner.current_popup.header_counter, " · 1/4", "counter stays 1/4")

    Popup.new = orig_popup_new
    package.loaded["ui/uimanager"] = orig_uimanager
end)

T.finish("test_nearby_results")
