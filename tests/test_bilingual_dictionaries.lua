--[[--
Unit tests for Monolingual vs Bilingual dictionary separation (Option 1)
and the Pinned (0) checkbox UX micro-fix:
  1. Pinned (0) checkbox: unchecked + disabled when #pinned == 0; enabled +
     checked by default once >= 1 dict pinned; explicit opt-out preserved.
  2. Bilingual global storage (`floatingdictionary_bilingual_dicts`,
     `floatingdictionary_bilingual_fallback`), Dictionary menu counter,
     tabless `showBilingualDictionariesPopup`, and `[Bilingual]` tags in
     `Dictionaries` (`★ This book` and `Global order`).
  3. `partitionBilingualResults()` downstream of `preferred_dictionaries` ->
     `rank_map` -> native order, preserving X-Ray in primary and bypassing
     separation during `_floatingdictionary_preset_lookup_active`.
  4. `FastDict.tryPrimaryMorphFallback()`: when exact lookup hits only a
     bilingual dict (inflected form), stems primary dicts and prepends found
     monolingual lemma hits before existing bilingual entries.
  5. Auto-fallback ON vs OFF (compact "No monolingual definition found." card
     with 1-tap reveal instead of KOReader full-screen Not Found) + 0-primary
     pool handling.
  6. Card UX across Classic / Kobo / Kobo Compact / Kindle: inline meta links
     (`floatdict://bilingual` <-> `floatdict://primary`), `ButtonDialog` row,
     optional `ACTION_BILINGUAL` button/tab (default hidden), zero Kobo Compact
     header crowding & zero forced Kindle tab, unpinning last monolingual dict.
  7. Cascade per-frame `showing_bilingual` state + breadcrumb restoration.
  8. `stepNearbyWord` preserving bilingual vs monolingual view on target dict.
  9. `Minimal mode` reachability (monolingual first, bilingual after via swipe).
 10. `getResolvedLookupWord` primary-first, `showReviewPopup` orthogonal
     All/Pinned + bilingual split, `pickFallbackWord` primary-first, and
     Flashcards monolingual-first with 1-tap bilingual chip.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local settings_store = {}
G_reader_settings = {
    readSetting = function(_, k) return settings_store[k] end,
    saveSetting = function(_, k, v) settings_store[k] = v end,
    delSetting = function(_, k) settings_store[k] = nil end,
    isTrue = function(_, k) return settings_store[k] == true end,
    nilOrTrue = function(_, k) return settings_store[k] ~= false end,
    flush = function() end,
}

local shown_widgets = {}
local closed_widgets = {}
local dirty_calls = {}
local last_button_dialog = nil
local created_popups = {}
local created_texts = {}
local tapped_callbacks = {}

local Geom = {}
Geom.__index = Geom
function Geom:new(o)
    o = o or {}
    return setmetatable({ x = o.x or 0, y = o.y or 0, w = o.w or 0, h = o.h or 0 }, self)
end
function Geom:notIntersectWith(other)
    return self.x < other.x or self.x >= other.x + other.w
        or self.y < other.y or self.y >= other.y + other.h
end

local Blitbuffer = {
    COLOR_BLACK = { color8 = 0 },
    COLOR_WHITE = { color8 = 255 },
    COLOR_DARK_GRAY = { color8 = 85 },
    COLOR_GRAY = { color8 = 128 },
    COLOR_GRAY_9 = { color8 = 153 },
    COLOR_GRAY_E = { color8 = 238 },
    COLOR_LIGHT_GRAY = { color8 = 204 },
    isColor8 = function() return true end,
    Color8 = function(v) return { color8 = v } end,
}

package.loaded["device"] = {
    screen = {
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
        scaleBySize = function(_, v) return v end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
package.loaded["ffi/blitbuffer"] = Blitbuffer
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (tostring(fmt):gsub("%%(%d+)", function(n)
            return tostring(args[tonumber(n)] or "")
        end))
    end,
    runInSubProcess = function() return nil end,
    isSubProcessDone = function() return true end,
}
package.loaded["util"] = {
    makePath = function() end,
    splitFilePathName = function(p) return "", p end,
}
package.loaded["ui/geometry"] = Geom
package.loaded["ui/gesturerange"] = { new = function(_, o) return o end }
package.loaded["ui/size"] = { border = { thin = 1, default = 2 }, padding = { default = 5 } }
package.loaded["ui/font"] = {
    getFace = function(_, name, size) return { name = name, size = size } end,
}
package.loaded["ui/widget/container/inputcontainer"] = {
    extend = function(self, o)
        o = o or {}
        o.__index = o
        return setmetatable(o, { __index = self })
    end,
    new = function(self, o)
        o = setmetatable(o or {}, { __index = self })
        if o.init then o:init() end
        return o
    end,
    getSize = function(self)
        return self.dimen or { w = 100, h = 24 }
    end,
}
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        local w = {
            text = o.text or "",
            bold = o.bold,
            fgcolor = o.fgcolor,
            getSize = function(self) return { w = math.min(#self.text * 8, o.max_width or 999), h = 20 } end,
            paintTo = function() end,
            free = function() end,
        }
        created_texts[#created_texts + 1] = w.text
        return w
    end,
}
package.loaded["ui/widget/textboxwidget"] = {
    new = function(_, o)
        created_texts[#created_texts + 1] = o.text or ""
        return {
            text = o.text or "",
            getSize = function() return { w = o.width or 200, h = 40 } end,
            paintTo = function() end,
            free = function() end,
        }
    end,
}
package.loaded["ui/widget/container/framecontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 80, h = 26 } end
        return o
    end,
}
package.loaded["ui/widget/container/centercontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 80, h = 44 } end
        return o
    end,
}
package.loaded["ui/widget/container/leftcontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 80, h = 44 } end
        return o
    end,
}
package.loaded["ui/widget/container/rightcontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 80, h = 44 } end
        return o
    end,
}
package.loaded["ui/widget/container/scrollablecontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 200, h = 100 } end
        return o
    end,
}
package.loaded["ui/widget/horizontalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 160, h = 44 } end
        return o
    end,
}
package.loaded["ui/widget/verticalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 300, h = 200 } end
        return o
    end,
}
package.loaded["ui/widget/horizontalspan"] = {
    new = function(_, o)
        return { width = o and o.width or 0, getSize = function(self) return { w = self.width, h = 1 } end }
    end,
}
package.loaded["ui/widget/verticalspan"] = {
    new = function(_, o)
        return { width = o and o.width or 0, getSize = function(self) return { w = 1, h = self.width } end }
    end,
}
package.loaded["ui/widget/linewidget"] = {
    new = function(_, o)
        return { getSize = function() return { w = o and o.dimen and o.dimen.w or 100, h = 1 } end }
    end,
}
package.loaded["ui/widget/confirmbox"] = { new = function(_, o) return o end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o end }
package.loaded["ui/widget/infomessage"] = { new = function(_, o) return o end }
package.loaded["ui/widget/notification"] = { new = function(_, o) return o end }
package.loaded["ui/widget/overlapgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 300, h = 200 } end
        return o
    end,
}
package.loaded["ui/widget/container/widgetcontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function(self) return self.dimen or { w = 100, h = 24 } end
        return o
    end,
}
package.loaded["datetime"] = { secondsToClock = function() return "0:00" end }
package.loaded["docsettings"] = { getSidecarDir = function(_, p) return p end }
package.loaded["dump"] = function(t) return tostring(t) end
package.loaded["ui/rendertext"] = {
    sizeUtf8Text = function(_, _, _, text) return { x = #(text or "") * 8, y_top = 12, y_bottom = 4 } end,
}
package.loaded["ui/widget/uimanager"] = nil
package.loaded["ui/uimanager"] = {
    show = function(_, w)
        shown_widgets[#shown_widgets + 1] = w
        if w and w.onShow then w:onShow() end
    end,
    close = function(_, w)
        closed_widgets[#closed_widgets + 1] = w
        if w and w.onCloseWidget then w:onCloseWidget() end
    end,
    setDirty = function(_, w, mode)
        dirty_calls[#dirty_calls + 1] = { widget = w, mode = mode }
    end,
    nextTick = function(_, fn) if fn then fn() end end,
    scheduleIn = function() end,
    _window_stack = {},
}
package.loaded["ui/widget/buttondialog"] = {
    new = function(_, o)
        last_button_dialog = o
        return o
    end,
}
package.loaded["fontlist"] = { fontlist = {} }
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o end }
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }
package.loaded["datastorage"] = {
    getDataDir = function() return "/tmp/nonexistent_fd_bilingual_test" end,
    getSettingsDir = function() return "/tmp/nonexistent_fd_bilingual_settings" end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function() return nil end,
    dir = function() error("no dir") end,
}
package.loaded["gettext"] = function(s) return s end

local popup_stub = {
    new = function(_, opts)
        local p = { opts = opts, free = function() end }
        created_popups[#created_popups + 1] = p
        return p
    end,
}
local anim_stub = {
    animateShow = function(w) package.loaded["ui/uimanager"]:show(w) end,
    animateClose = function(w) package.loaded["ui/uimanager"]:close(w) end,
}

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary.modules/popup_widget"] = popup_stub
package.loaded["floatingdictionary.modules/animation"] = anim_stub
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local C = package.loaded["floatingdictionary._require"]("modules/constants")
local Dictionaries = package.loaded["floatingdictionary._require"]("modules/dictionaries")
local FastDict = package.loaded["floatingdictionary._require"]("modules/fastdict")
local Preview = package.loaded["floatingdictionary._require"]("modules/preview")
local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
local WordReview = package.loaded["floatingdictionary._require"]("wordreview")

local function makeDocSettings(initial)
    local store = {}
    if type(initial) == "table" then
        for k, v in pairs(initial) do store[k] = v end
    end
    return {
        store = store,
        readSetting = function(self, k) return self.store[k] end,
        saveSetting = function(self, k, v) self.store[k] = v end,
        nilOrTrue = function(self, k) return self.store[k] ~= false end,
        flush = function() end,
    }
end

local function makePlugin(opts)
    opts = opts or {}
    local p = {
        ui = opts.ui or {},
        popup_stack = {},
        cascade_history = {},
        _notifications = {},
        notify = function(self, msg)
            self._notifications[#self._notifications + 1] = msg
            return true
        end,
        getFontFamilyOverride = function() return nil end,
        getPopupFontSize = function() return C.POPUP_FONT_SIZE_DEFAULT end,
        getPopupStyle = function(self) return self._style or C.POPUP_STYLE_CLASSIC end,
        isMinimalModeEnabled = function(self) return self._minimal == true end,
        isPinCloseRightEnabled = function() return false end,
        isCardHeightFixed = function() return false end,
        getCardHeightRatio = function() return 0.38 end,
        getPopupPositionMode = function() return C.POPUP_POSITION_SCREEN_EDGE end,
        getPopupBorderThickness = function() return 1 end,
        getPopupBorderColor = function() return Blitbuffer.COLOR_BLACK end,
        getInterfaceFontSize = function() return 20 end,
        getActionCustomIcon = function() return nil end,
        getActionCustomLabel = function() return nil end,
        getActionIconSpec = function(_, id) return { text = id } end,
        getVisibleActions = function(self) return self._visible_actions or {} end,
        isActionVisible = function(self, id)
            local map = self._action_visible
            if map and map[id] ~= nil then return map[id] end
            local act = C.ACTION_BY_ID[id]
            return not (act and act.default_hidden)
        end,
        setActionVisible = function(self, id, flag)
            self._action_visible = self._action_visible or {}
            self._action_visible[id] = flag and true or false
        end,
        isKindleTabIconsEnabled = function() return false end,
        getKindleTopBarHeight = function() return 40 end,
        getKindleBottomBarHeight = function() return 46 end,
        getSearchText = function(_, w, r) return (r and r.word) or w end,
        isFastDictEnabled = function() return true end,
        isBreadcrumbsEnabled = function() return true end,
        scheduleClearOriginalHighlight = function() end,
        keepActionMenuOnTop = function() end,
    }
    Dictionaries.attach(p)
    Preview.attach(p)
    AppearanceSettings.attach(p)
    local installed = opts.installed or { "Daijirin", "JMdict", "RAE", "ES-EN" }
    function p:getInstalledDictionaryNames()
        local copy = {}
        for i, v in ipairs(installed) do copy[i] = v end
        return copy
    end
    return p
end

local function resetSettings()
    for k in pairs(settings_store) do settings_store[k] = nil end
    shown_widgets = {}
    closed_widgets = {}
    dirty_calls = {}
    last_button_dialog = nil
    created_popups = {}
    created_texts = {}
    tapped_callbacks = {}
end

-- ============================================================================
-- 1. Micro-fix: Pinned (0) checkbox is unchecked + disabled, becomes checked on 1st pin
-- ============================================================================
do
    resetSettings()
    local ds = makeDocSettings({})
    local p = makePlugin({
        ui = { doc_settings = ds, dictionary = { enabled_dict_names = { "Daijirin", "JMdict" } } },
        installed = { "Daijirin", "JMdict" },
    })

    local pop = p:showDictionariesPopup(nil, "book")
    local rows0 = pop:getRowsList()
    T.eq(rows0[1].id, "__pinned_only__", "row 1 is Use only pinned dictionaries")
    T.eq(rows0[1].checked, false, "Pinned (0): checkbox is UNCHECKED")
    T.eq(rows0[1].enabled, false, "Pinned (0): checkbox is DISABLED")
    T.eq(rows0[1].on_toggle, nil, "Pinned (0): checkbox has no toggle callback")

    -- Pin first dictionary -> enabled AND checked (default ON)
    p:togglePinnedDictionary("Daijirin")
    local rows1 = pop:getRowsList()
    T.eq(rows1[1].enabled, true, "Pinned (1): checkbox becomes ENABLED")
    T.eq(rows1[1].checked, true, "Pinned (1): checkbox becomes CHECKED by default")

    -- Explicit opt-out -> unpin all -> re-pin -> explicit opt-out preserved
    rows1[1].on_toggle(pop)
    T.eq(p:isPinnedDictionariesOnlyEnabled(), false, "explicit opt-out saved as false")
    p:clearPinnedDictionaries()
    local rows_cleared = pop:getRowsList()
    T.eq(rows_cleared[1].checked, false, "after clear: unchecked")
    T.eq(rows_cleared[1].enabled, false, "after clear: disabled")
    p:togglePinnedDictionary("Daijirin")
    local rows_repin = pop:getRowsList()
    T.eq(rows_repin[1].enabled, true, "after re-pin: enabled")
    T.eq(rows_repin[1].checked, false, "after re-pin: explicit opt-out preserved as false")
end

-- ============================================================================
-- 2. Storage, Dictionary menu entry, Bilingual modal & [Bilingual] tags
-- ============================================================================
do
    resetSettings()
    local ds = makeDocSettings({ preferred_dictionaries = { "Daijirin", "JMdict" } })
    local p = makePlugin({
        ui = { doc_settings = ds, dictionary = { enabled_dict_names = { "Daijirin", "JMdict", "ES-EN" } } },
        installed = { "Daijirin", "JMdict", "ES-EN" },
    })

    T.eq(p:getBilingualDictionariesCount(), 0, "bilingual count defaults to 0")
    T.eq(p:isBilingualFallbackEnabled(), true, "auto-fallback defaults to true")

    local menu = p:genDictionaryMenu()
    T.eq(menu[2].text_func(), "Bilingual dictionaries", "menu label without count when 0")

    local tm_updates = 0
    menu[2].callback({ updateItems = function() tm_updates = tm_updates + 1 end })
    local bpop = shown_widgets[#shown_widgets]
    T.check(bpop ~= nil and bpop.title == "Bilingual dictionaries", "opens Bilingual dictionaries modal")
    T.eq(bpop.has_tabs, false, "Bilingual dictionaries modal has no tab bar")

    local brows = bpop:getRowsList()
    T.eq(brows[1].id, "__bilingual_fallback__", "row 1 is auto-fallback toggle")
    T.eq(brows[1].checked, true, "auto-fallback toggle starts checked")
    T.eq(brows[2].id, "__bilingual_toolbar_button__", "row 2 is toolbar button toggle")
    T.eq(brows[2].checked, false, "toolbar button toggle starts unchecked (default_hidden)")
    T.eq(brows[3].id, "__bilingual_inline_link__", "row 3 is inline link toggle")
    T.eq(brows[3].checked, true, "inline link toggle starts checked")
    T.eq(brows[3].separator_dark, true, "options block separated cleanly from dictionary list")

    -- Toggle auto-fallback OFF and back ON
    brows[1].on_toggle(bpop)
    T.eq(p:isBilingualFallbackEnabled(), false, "auto-fallback toggles OFF")
    brows[1].on_toggle(bpop)
    T.eq(p:isBilingualFallbackEnabled(), true, "auto-fallback toggles back ON")

    -- Toggle toolbar button and inline link independently (no side-effects)
    brows[2].on_toggle(bpop)
    T.eq(p:isActionVisible(C.ACTION_BILINGUAL), true, "toolbar button toggle enables ACTION_BILINGUAL")
    T.eq(p:isBilingualInlineLinkEnabled(), true, "enabling toolbar button leaves inline link independent")
    brows[3].on_toggle(bpop)
    T.eq(p:isBilingualInlineLinkEnabled(), false, "inline link toggles OFF independently")
    T.eq(p:isActionVisible(C.ACTION_BILINGUAL), true, "toggling inline link leaves toolbar button untouched")
    brows[2].on_toggle(bpop)
    brows[3].on_toggle(bpop)
    T.eq(p:isActionVisible(C.ACTION_BILINGUAL), false, "toolbar button toggles back OFF")
    T.eq(p:isBilingualInlineLinkEnabled(), true, "inline link toggles back ON")

    -- Mark JMdict and ES-EN as bilingual
    for _, row in ipairs(brows) do
        if row.id == "JMdict" or row.id == "ES-EN" then
            row.on_toggle(bpop)
        end
    end
    T.eq(p:getBilingualDictionariesCount(), 2, "2 dictionaries marked bilingual")
    T.eq(p:isDictionaryBilingual("JMdict"), true, "JMdict marked bilingual")
    T.eq(p:isDictionaryBilingual("Daijirin"), false, "Daijirin stays primary")
    T.eq(menu[2].text_func(), "Bilingual dictionaries: 2", "menu label displays live count")
    T.eq(bpop.footer_left.enabled_func(), true, "Clear bilingual enabled when > 0")

    -- Verify [Bilingual] tag in both tabs of Dictionaries modal
    local dpop = p:showDictionariesPopup(nil, "book")
    local book_rows = dpop:getRowsList()
    local saw_pinned_bi, saw_avail_bi, saw_mono_plain = false, false, false
    for _, r in ipairs(book_rows) do
        if r.id == "JMdict" and r.kind == "selected" and r.label:find("%[Bilingual%]") then
            saw_pinned_bi = true
        elseif r.id == "ES-EN" and r.kind == "available" and r.label:find("%[Bilingual%]") then
            saw_avail_bi = true
        elseif r.id == "Daijirin" and r.kind == "selected" and not r.label:find("%[Bilingual%]") then
            saw_mono_plain = true
        end
    end
    T.check(saw_pinned_bi, "This book tab shows [Bilingual] tag on pinned bilingual dict")
    T.check(saw_avail_bi, "This book tab shows [Bilingual] tag on available bilingual dict")
    T.check(saw_mono_plain, "This book tab leaves monolingual dict without [Bilingual] tag")

    dpop:setActiveTab("global")
    local global_rows = dpop:getRowsList()
    local saw_global_bi = false
    for _, r in ipairs(global_rows) do
        if r.id == "JMdict" and r.label:find("%[Bilingual%]") then
            saw_global_bi = true
        end
    end
    T.check(saw_global_bi, "Global order tab shows [Bilingual] tag on marked dict")

    -- Clear bilingual works
    bpop.footer_left.on_tap(bpop)
    T.eq(p:getBilingualDictionariesCount(), 0, "Clear bilingual resets count to 0")
    T.eq(bpop.footer_left.enabled_func(), false, "Clear bilingual disabled at 0")
end

-- ============================================================================
-- 3. Partitioning downstream of precedence + preset bypass + X-Ray in primary
-- ============================================================================
do
    resetSettings()
    local raw = {
        { dict = "X-Ray", word = "Hero", definition = "entity", _is_xray = true },
        { dict = "JMdict", word = "食べる", definition = "to eat" },
        { dict = "Daijirin", word = "食べる", definition = "食物を口に入れて…" },
        { dict = "ES-EN", word = "食べる", definition = "comer" },
    }
    local ordered = Preview.buildPreviewResults(
        raw, false, { ["ES-EN"] = 1, Daijirin = 2 }, C.XRAY_POSITION_FIRST, { "JMdict", "Daijirin" }, false
    )
    local primary, bilingual = Preview.partitionBilingualResults(ordered, { JMdict = true, ["ES-EN"] = true })
    T.eq(#primary, 2, "primary bucket has X-Ray + Daijirin")
    T.eq(primary[1].result.dict, "X-Ray", "X-Ray stays first in primary")
    T.eq(primary[2].result.dict, "Daijirin", "Daijirin in primary")
    T.eq(#bilingual, 2, "bilingual bucket has JMdict + ES-EN")
    T.eq(bilingual[1].result.dict, "JMdict", "pinned JMdict stays ahead of ES-EN in bilingual bucket")
    T.eq(bilingual[2].result.dict, "ES-EN", "rank_map ES-EN follows pinned JMdict")

    -- Preset lookup bypasses separation completely
    local p = makePlugin({
        ui = { dictionary = { enabled_dict_names = { "Daijirin", "JMdict" } } },
    })
    p:toggleBilingualDictionary("JMdict")
    local preset_rd = { _floatingdictionary_preset_lookup_active = true, enabled_dict_names = { "JMdict", "Daijirin" } }
    created_popups = {}
    p:showPreview(preset_rd, "食べる", {
        { dict = "JMdict", word = "食べる", definition = "to eat" },
        { dict = "Daijirin", word = "食べる", definition = "mono def" },
    })
    local pop = created_popups[#created_popups]
    T.eq(pop.opts.result_count, 2, "preset lookup bypasses bilingual separation")
    T.check(pop.opts.toggle_bilingual_callback == nil, "preset lookup has no bilingual toggle")
end

-- ============================================================================
-- 4. tryPrimaryMorphFallback: bilingual hit does not block primary stemming
-- ============================================================================
do
    resetSettings()
    local queried_calls = {}
    local fake_engine = {
        dicts = {
            { bookname = "RAE", info = { lang = "es" } },
            { bookname = "ES-EN", info = { lang = "es-en" } },
        },
        by_name = {
            RAE = { bookname = "RAE", info = { lang = "es" } },
            ["ES-EN"] = { bookname = "ES-EN", info = { lang = "es-en" } },
        },
        lookup_words = function(_, words, dict_names)
            queried_calls[#queried_calls + 1] = { word = words[1], dicts = dict_names }
            if words[1] == "comer" then
                for _, d in ipairs(dict_names or {}) do
                    if d == "RAE" then
                        return { { { dict = "RAE", word = "comer", definition = "Ingerir alimento." } } }
                    end
                end
            end
            return { {} }
        end,
    }
    local rd = { ui = { doc_props = { language = "es" } } }
    local initial_results = {
        { { dict = "ES-EN", word = "comiendo", definition = "eating" } },
    }
    local merged, matched = FastDict.tryPrimaryMorphFallback(
        rd, fake_engine, { "comiendo" }, { "RAE", "ES-EN" }, initial_results, { ["ES-EN"] = true }
    )
    T.eq(matched, "comer", "primary morph fallback stems comiendo -> comer")
    T.eq(#merged[1], 2, "merged result keeps both primary lemma hit and original bilingual hit")
    T.eq(merged[1][1].dict, "RAE", "monolingual lemma hit prepended first")
    T.eq(merged[1][2].dict, "ES-EN", "original bilingual hit preserved second")
    -- Verify stemming queried ONLY primary dict RAE (not ES-EN)
    for _, call in ipairs(queried_calls) do
        T.eq(#call.dicts, 1, "primary morph queries only primary dicts")
        T.eq(call.dicts[1], "RAE", "primary morph targets RAE")
    end

    -- When a primary dict already hit, tryPrimaryMorphFallback is a no-op
    queried_calls = {}
    local already_primary = {
        {
            { dict = "RAE", word = "comer", definition = "Ingerir." },
            { dict = "ES-EN", word = "comer", definition = "to eat" },
        },
    }
    local res2, matched2 = FastDict.tryPrimaryMorphFallback(
        rd, fake_engine, { "comer" }, { "RAE", "ES-EN" }, already_primary, { ["ES-EN"] = true }
    )
    T.eq(matched2, nil, "no primary morph when primary already matched")
    T.eq(#queried_calls, 0, "zero extra engine lookups when primary already matched")
    T.eq(#res2[1], 2, "results untouched")

    -- Preset active bypasses primary morph
    rd._floatingdictionary_preset_lookup_active = true
    local res3, matched3 = FastDict.tryPrimaryMorphFallback(
        rd, fake_engine, { "comiendo" }, { "RAE", "ES-EN" },
        { { { dict = "ES-EN", word = "comiendo", definition = "eating" } } },
        { ["ES-EN"] = true }
    )
    T.eq(matched3, nil, "preset active skips primary morph fallback")
    T.eq(#res3[1], 1, "preset results untouched")
end

-- ============================================================================
-- 5. Auto-fallback ON vs OFF + 0-primary pool handling
-- ============================================================================
do
    resetSettings()
    local rd = { enabled_dict_names = { "Daijirin", "JMdict", "JEDict" } }
    local p = makePlugin({
        ui = { dictionary = rd },
        installed = { "Daijirin", "JMdict", "JEDict" },
    })
    p:toggleBilingualDictionary("JMdict")
    p:toggleBilingualDictionary("JEDict")

    -- 5a. Auto-fallback ON (default): primary missed -> shows bilingual with badge
    created_popups = {}
    p:showPreview(rd, "raro", {
        { dict = "JMdict", word = "raro", definition = "rare (1)" },
        { dict = "JEDict", word = "raro", definition = "rare (2)" },
    })
    local pop_on = created_popups[#created_popups]
    T.eq(pop_on.opts.result_count, 2, "auto-fallback ON shows both bilingual hits")
    T.check(pop_on.opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "auto-fallback ON labels meta with Bilingual: JMdict")
    T.check(pop_on.opts.html_body:find("floatdict://primary", 1, true) == nil,
        "auto-fallback ON omits dead Monolingual (0) link")

    -- 5b. Auto-fallback OFF: shows compact placeholder with 1-tap reveal
    p:setBilingualFallbackEnabled(false)
    created_popups = {}
    p:showPreview(rd, "raro", {
        { dict = "JMdict", word = "raro", definition = "rare (1)" },
        { dict = "JEDict", word = "raro", definition = "rare (2)" },
    })
    local pop_off = created_popups[#created_popups]
    T.eq(pop_off.opts.result_count, 1, "auto-fallback OFF shows single compact placeholder card")
    T.check(pop_off.opts.html_body:find("No monolingual definition found.", 1, true) ~= nil,
        "auto-fallback OFF displays No monolingual definition found.")
    T.check(pop_off.opts.html_body:find('href="floatdict://bilingual"', 1, true) ~= nil,
        "auto-fallback OFF includes floatdict://bilingual reveal link")
    T.check(type(pop_off.opts.toggle_bilingual_callback) == "function",
        "auto-fallback OFF wires toggle_bilingual_callback")

    -- Tapping reveal switches to the 2 bilingual entries in-place
    pop_off.opts.toggle_bilingual_callback(true)
    local pop_revealed = created_popups[#created_popups]
    T.eq(pop_revealed.opts.result_count, 2, "revealing bilingual shows all 2 bilingual hits")
    T.check(pop_revealed.opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "revealed card displays Bilingual: JMdict")

    -- 5c. 0 primary dicts in pool + auto-fallback OFF -> shows bilingual directly
    local rd_bi_only = { enabled_dict_names = { "JMdict", "JEDict" } }
    p.ui.dictionary = rd_bi_only
    created_popups = {}
    p:showPreview(rd_bi_only, "raro", {
        { dict = "JMdict", word = "raro", definition = "rare (1)" },
    })
    local pop_bi_only = created_popups[#created_popups]
    T.check(pop_bi_only.opts.html_body:find("No monolingual definition found.", 1, true) == nil,
        "0-primary pool never shows bogus empty monolingual placeholder")
    T.check(pop_bi_only.opts.html_body:find("rare (1)", 1, true) ~= nil,
        "0-primary pool displays bilingual definition immediately")
end

-- ============================================================================
-- 6. Card UX across all 4 styles + ButtonDialog + ACTION_BILINGUAL + Unpin
-- ============================================================================
do
    resetSettings()
    local ds = makeDocSettings({ preferred_dictionaries = { "Daijirin", "JMdict" } })
    local rd = { enabled_dict_names = { "Daijirin", "JMdict" } }
    local p = makePlugin({
        ui = { doc_settings = ds, dictionary = rd },
        installed = { "Daijirin", "JMdict" },
    })
    p:toggleBilingualDictionary("JMdict")

    local two_results = {
        { dict = "Daijirin", word = "本", definition = "書物。" },
        { dict = "JMdict", word = "本", definition = "book" },
    }

    for _, style_id in ipairs({
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }) do
        p:setPopupStyle(style_id)
        p._visible_actions = {}
        created_popups = {}
        p:showPreview(rd, "本", two_results)
        local pop = created_popups[#created_popups]
        T.eq(pop.opts.result_count, 1, style_id .. ": initial view shows only primary count")
        T.check(pop.opts.html_body:find('href="floatdict://bilingual"', 1, true) ~= nil,
            style_id .. ": meta contains floatdict://bilingual link")
        T.check(pop.opts.html_body:find("Bilingual (1)", 1, true) ~= nil,
            style_id .. ": meta shows Bilingual (1)")
        if style_id == C.POPUP_STYLE_KOBO_COMPACT then
            T.eq(pop.opts.header_word, "本", "Kobo Compact keeps clean headword without bilingual pill")
            T.eq(pop.opts.header_counter, nil, "Kobo Compact omits counter on single primary result")
        elseif style_id == C.POPUP_STYLE_KINDLE then
            T.eq(#pop.opts.kindle_tabs, 1, "Kindle adds zero forced bilingual tab by default")
        end

        -- Flip to bilingual and back
        pop.opts.toggle_bilingual_callback(true)
        local pop_bi = created_popups[#created_popups]
        T.check(pop_bi.opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
            style_id .. ": bilingual view badges meta with Bilingual: JMdict")
        T.check(pop_bi.opts.html_body:find('href="floatdict://primary"', 1, true) ~= nil,
            style_id .. ": bilingual view offers floatdict://primary link")
        T.check(pop_bi.opts.html_body:find("Monolingual (1)", 1, true) ~= nil,
            style_id .. ": bilingual view shows Monolingual (1)")

        pop_bi.opts.toggle_bilingual_callback(false)
        local pop_back = created_popups[#created_popups]
        T.check(pop_back.opts.html_body:find("Daijirin", 1, true) ~= nil
            and pop_back.opts.html_body:find("Bilingual (1)", 1, true) ~= nil,
            style_id .. ": toggling back restores monolingual view cleanly")
    end

    -- ButtonDialog (floatdict://dicts) includes Show bilingual (1) row + Pin/Unpin
    p:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    created_popups = {}
    p:showPreview(rd, "本", two_results)
    local pop_menu = created_popups[#created_popups]
    last_button_dialog = nil
    pop_menu.opts.open_results_menu_callback()
    T.check(last_button_dialog ~= nil, "floatdict://dicts opens ButtonDialog")
    local bi_row_btn, unpin_btn
    for _, row in ipairs(last_button_dialog.buttons) do
        if row[1] and row[1].text == "Show bilingual (1)" then bi_row_btn = row[1] end
        if row[1] and row[1].text and row[1].text:find("Unpin", 1, true) then unpin_btn = row[1] end
    end
    T.check(bi_row_btn ~= nil, "ButtonDialog includes Show bilingual (1) row")
    T.check(unpin_btn ~= nil, "ButtonDialog keeps Unpin row")
    bi_row_btn.callback()
    T.check(created_popups[#created_popups].opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "tapping ButtonDialog Show bilingual flips card in-place")

    -- Unpinning the last monolingual dict falls back to bilingual instead of closing
    p:showPreview(rd, "本", two_results)
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    for _, row in ipairs(last_button_dialog.buttons) do
        if row[1] and row[1].text and row[1].text:find("Unpin", 1, true) then
            row[1].callback()
            break
        end
    end
    T.check(#p.popup_stack == 1, "unpinning last monolingual dict keeps card open on remaining bilingual pin")
    T.check(created_popups[#created_popups].opts.html_body:find("JMdict", 1, true) ~= nil,
        "card falls back to remaining pinned JMdict")

    -- Optional ACTION_BILINGUAL in bar (Classic) and tab row (Kindle)
    p:togglePinnedDictionary("Daijirin")
    p._visible_actions = { C.ACTION_BY_ID[C.ACTION_BILINGUAL] }
    p:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    created_popups = {}
    p:showPreview(rd, "本", two_results)
    local act_bi = created_popups[#created_popups].opts.actions[1]
    T.check(act_bi ~= nil and act_bi.id == C.ACTION_BILINGUAL and act_bi.keep_open == true,
        "ACTION_BILINGUAL wired in footer with keep_open = true")
    T.check(not act_bi.spec.disabled, "ACTION_BILINGUAL enabled when bilingual hits exist")
    act_bi.callback()
    T.check(created_popups[#created_popups].opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "ACTION_BILINGUAL callback toggles bilingual view in-place")

    -- Kindle tab row includes optional ACTION_BILINGUAL when enabled
    p:setPopupStyle(C.POPUP_STYLE_KINDLE)
    created_popups = {}
    p:showPreview(rd, "本", two_results)
    local ktabs = created_popups[#created_popups].opts.kindle_tabs
    T.eq(#ktabs, 2, "Kindle adds Bilingual tab only when explicitly enabled in visible actions")
    T.eq(ktabs[2].label, "Bilingual", "Kindle tab shows Bilingual label in primary view")
    ktabs[2].callback()
    local ktabs_after = created_popups[#created_popups].opts.kindle_tabs
    T.eq(ktabs_after[2].label, "Monolingual", "Kindle tab flips label to Monolingual in bilingual view")

    -- Disabling inline link hides floatdict://bilingual & floatdict://primary in meta
    -- while keeping ButtonDialog + ACTION_BILINGUAL + empty-monolingual CTA working
    p:setPopupStyle(C.POPUP_STYLE_KOBO_COMPACT)
    p:setBilingualInlineLinkEnabled(false)
    created_popups = {}
    p:showPreview(rd, "本", two_results)
    local hidden_html = created_popups[#created_popups].opts.html_body
    T.check(hidden_html:find("floatdict://bilingual", 1, true) == nil,
        "inline link OFF hides floatdict://bilingual in definition meta")
    T.check(created_popups[#created_popups].opts.actions[1].id == C.ACTION_BILINGUAL,
        "ACTION_BILINGUAL button still works when inline link is OFF")
    created_popups[#created_popups].opts.actions[1].callback()
    local hidden_bi_html = created_popups[#created_popups].opts.html_body
    T.check(hidden_bi_html:find("Bilingual: JMdict", 1, true) ~= nil
        and hidden_bi_html:find("floatdict://primary", 1, true) == nil,
        "inline link OFF also hides floatdict://primary after toggling to bilingual")

    -- Empty monolingual state still shows recovery CTA when auto-fallback is OFF
    p:setBilingualFallbackEnabled(false)
    created_popups = {}
    p:showPreview(rd, "未知", { { dict = "JMdict", word = "未知", definition = "unknown" } })
    T.check(created_popups[#created_popups].opts.html_body:find("floatdict://bilingual", 1, true) ~= nil,
        "empty monolingual card keeps Show bilingual recovery CTA even with inline link OFF")
    p:setBilingualFallbackEnabled(true)

    -- Word to review respects inline link toggle and wires ACTION_BILINGUAL in footer
    created_popups = {}
    p:showReviewPopup({ word = "本", context = "" }, two_results, { word_review = true })
    local rev_pop = created_popups[#created_popups]
    T.check(rev_pop.opts.html_body:find("floatdict://bilingual", 1, true) == nil,
        "Word Review respects inline link OFF")
    local rev_bi_btn = nil
    for _, a in ipairs(rev_pop.opts.actions or {}) do
        if a.id == C.ACTION_BILINGUAL then rev_bi_btn = a break end
    end
    T.check(rev_bi_btn ~= nil and not rev_bi_btn.spec.disabled,
        "Word Review footer wires ACTION_BILINGUAL when enabled in toolbar")
    rev_bi_btn.callback()
    T.check(created_popups[#created_popups].opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "Word Review ACTION_BILINGUAL button toggles bilingual view in-place")
    p:setBilingualInlineLinkEnabled(true)
end

-- ============================================================================
-- 7. Cascade per-frame state & breadcrumb restoration
-- ============================================================================
do
    resetSettings()
    local rd = { enabled_dict_names = { "Daijirin", "JMdict" } }
    local p = makePlugin({ ui = { dictionary = rd } })
    p:toggleBilingualDictionary("JMdict")

    -- Frame 1: flip to bilingual
    created_popups = {}
    p:showPreview(rd, "食べる", {
        { dict = "Daijirin", word = "食べる", definition = "mono 1" },
        { dict = "JMdict", word = "食べる", definition = "eat" },
    })
    created_popups[#created_popups].opts.toggle_bilingual_callback(true)
    T.check(created_popups[#created_popups].opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "frame 1 switched to bilingual")

    -- Frame 2 (cascade): starts fresh in monolingual
    p.pending_cascade_step = true
    p:showPreview(rd, "食物", {
        { dict = "Daijirin", word = "食物", definition = "mono 2" },
        { dict = "JMdict", word = "食物", definition = "food" },
    }, nil, "cascade_link")
    local pop_f2 = created_popups[#created_popups]
    T.check(pop_f2.opts.html_body:find("mono 2", 1, true) ~= nil
        and pop_f2.opts.html_body:find("Bilingual (1)", 1, true) ~= nil,
        "cascade frame 2 starts fresh in monolingual")

    -- Breadcrumb back to frame 1 restores frame 1's bilingual state
    p:onBreadcrumbSelect(1)
    local pop_f1_restored = created_popups[#created_popups]
    T.check(pop_f1_restored.opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil
        and pop_f1_restored.opts.html_body:find("eat", 1, true) ~= nil,
        "breadcrumb back restores frame 1 bilingual state")
end

-- ============================================================================
-- 8. stepNearbyWord preserves bilingual vs monolingual view
-- ============================================================================
do
    resetSettings()
    local rd = { enabled_dict_names = { "Daijirin", "JMdict" } }
    local p = makePlugin({ ui = { dictionary = rd } })
    p:toggleBilingualDictionary("JMdict")
    p._visible_actions = { C.ACTION_BY_ID[C.ACTION_WORD_NEXT] }

    function p:getNearbyDictionaryWords(_, res)
        if res.dict == "JMdict" then
            return { dict = "JMdict", next_words = { "本屋" } }
        end
        return { dict = "Daijirin", next_words = { "本屋" } }
    end
    function p:lookupWordInFastDict(_, dict_name, w)
        return { { dict = dict_name, word = w, definition = "next def in " .. dict_name } }
    end

    created_popups = {}
    p:showPreview(rd, "本", {
        { dict = "Daijirin", word = "本", definition = "mono def" },
        { dict = "JMdict", word = "本", definition = "book" },
    })
    -- Flip to bilingual (JMdict), then tap Next word
    created_popups[#created_popups].opts.toggle_bilingual_callback(true)
    local next_btn = created_popups[#created_popups].opts.actions[1]
    T.check(next_btn ~= nil and not next_btn.spec.disabled, "Next word action enabled on bilingual card")
    next_btn.callback()
    local pop_next = created_popups[#created_popups]
    T.check(pop_next.opts.html_body:find("next def in JMdict", 1, true) ~= nil
        and pop_next.opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "stepNearbyWord from bilingual stays on bilingual target dict")
end

-- ============================================================================
-- 9. Minimal mode keeps bilingual reachable via swipe after monolingual
-- ============================================================================
do
    resetSettings()
    local rd = { enabled_dict_names = { "JMdict", "Daijirin" } }
    local p = makePlugin({ ui = { dictionary = rd } })
    p:setMinimalModeEnabled(true)
    p:toggleBilingualDictionary("JMdict")

    created_popups = {}
    p:showPreview(rd, "本", {
        { dict = "JMdict", word = "本", definition = "book" },
        { dict = "Daijirin", word = "本", definition = "書物。" },
    })
    local pop1 = created_popups[#created_popups]
    T.eq(pop1.opts.result_count, 2, "Minimal mode exposes both entries in swipe sequence")
    T.check(pop1.opts.html_body:find("書物。", 1, true) ~= nil,
        "Minimal mode shows monolingual first even when bilingual was first in raw results")
    pop1.opts.next_callback()
    local pop2 = created_popups[#created_popups]
    T.check(pop2.opts.html_body:find("book", 1, true) ~= nil,
        "Minimal mode swipe next reaches bilingual entry cleanly")
end

-- ============================================================================
-- 10. getResolvedLookupWord, showReviewPopup, pickFallbackWord & Flashcards
-- ============================================================================
do
    resetSettings()
    local ds = makeDocSettings({ preferred_dictionaries = { "JMdict", "Daijirin" } })
    local rd = { enabled_dict_names = { "JMdict", "Daijirin" } }
    local p = makePlugin({
        ui = { doc_settings = ds, dictionary = rd },
        installed = { "Daijirin", "JMdict" },
    })
    p:toggleBilingualDictionary("JMdict")

    -- 10a. getResolvedLookupWord picks primary headword before bilingual headword
    local resolved = p:getResolvedLookupWord("comiendo", {
        { dict = "JMdict", word = "comiendo", definition = "eating" },
        { dict = "Daijirin", word = "comer", definition = "Ingerir." },
    })
    T.eq(resolved, "comer", "getResolvedLookupWord resolves primary headword before bilingual")

    -- 10b. showReviewPopup keeps All/Pinned scope orthogonal to Monolingual/Bilingual
    created_popups = {}
    p:showReviewPopup("本", {
        { dict = "JMdict", word = "本", definition = "book" },
        { dict = "Daijirin", word = "本", definition = "書物。" },
    }, { pinned_only = false })
    local rpop = created_popups[#created_popups]
    T.eq(rpop.opts.result_count, 1, "showReviewPopup shows monolingual first")
    T.check(rpop.opts.html_body:find('href="floatdict://bilingual"', 1, true) ~= nil,
        "showReviewPopup adds floatdict://bilingual inline link")
    last_button_dialog = nil
    rpop.opts.open_results_menu_callback()
    local has_bi_switch, has_pin_switch = false, false
    for _, row in ipairs(last_button_dialog.buttons) do
        if row[1] and row[1].text == "Show bilingual (1)" then has_bi_switch = true end
        if row[1] and row[1].text and row[1].text:find("pinned dictionaries", 1, true) then has_pin_switch = true end
    end
    T.check(has_bi_switch and has_pin_switch,
        "showReviewPopup ButtonDialog keeps bilingual toggle orthogonal to All/Pinned scope")
    rpop.opts.toggle_bilingual_callback(true)
    T.check(created_popups[#created_popups].opts.html_body:find("Bilingual: JMdict", 1, true) ~= nil,
        "showReviewPopup toggles to bilingual in-place")

    -- 10c. pickFallbackWord prioritizes primary dicts before bilingual dicts
    local tmp_dir = os.tmpname()
    os.remove(tmp_dir)
    assert(os.execute('mkdir -p "' .. tmp_dir .. '"'))
    local function writeMiniDict(fname, bookname, word)
        local ifo = assert(io.open(tmp_dir .. "/" .. fname .. ".ifo", "wb"))
        ifo:write("StarDict's dict ifo file\nversion=2.4.2\nwordcount=1\nidxfilesize="
            .. (#word + 1 + 8) .. "\nbookname=" .. bookname .. "\nsametypesequence=m\n")
        ifo:close()
        local idx = assert(io.open(tmp_dir .. "/" .. fname .. ".idx", "wb"))
        idx:write(word .. "\0\0\0\0\0\0\0\0\1")
        idx:close()
    end
    writeMiniDict("bi", "JMdict", "english_bilingual_word")
    writeMiniDict("mono", "Daijirin", "monolingual_lemma")
    local orig_lfs = package.loaded["libs/libkoreader-lfs"]
    local real_ok, real_lfs = pcall(require, "lfs")
    -- Minimal dir/attributes wrapper over tmp_dir for pickFallbackWord
    package.loaded["libs/libkoreader-lfs"].attributes = function(path, field)
        local f = io.open(path, "rb")
        if f then
            f:close()
            return field == "mode" and "file" or { mode = "file" }
        end
        if path == tmp_dir then
            return field == "mode" and "directory" or { mode = "directory" }
        end
        return nil
    end
    package.loaded["libs/libkoreader-lfs"].dir = function(path)
        local entries = path == tmp_dir and { ".", "..", "bi.ifo", "bi.idx", "mono.ifo", "mono.idx" } or {}
        local i = 0
        return function()
            i = i + 1
            return entries[i]
        end
    end
    p.ui.dictionary.data_dir = tmp_dir
    local picked = WordReview:pickFallbackWord(p)
    T.check(picked ~= nil and picked.word == "monolingual_lemma",
        "pickFallbackWord samples primary dictionary even when bilingual is pinned first")
    os.execute('rm -rf "' .. tmp_dir .. '"')
    package.loaded["libs/libkoreader-lfs"] = orig_lfs
    local _ = real_ok or real_lfs

    -- 10d. Flashcards definition view: scope chip left, language chip right,
    -- both always reflect CURRENT state with uniform e-ink chip styling
    p.ui.dictionary.startSdcv = function()
        return {
            { dict = "JMdict", word = "本", definition = "<p>book</p>" },
            { dict = "Daijirin", word = "本", definition = "<p>書物。</p>" },
        }
    end
    created_texts = {}
    shown_widgets = {}
    WordReview:showFlashcardsScreen(p, {
        { word = "本", context = "本を読む。", mastered = false },
    })
    local fc = shown_widgets[#shown_widgets]
    T.check(fc ~= nil, "Flashcards screen opened")

    local function findTappableByText(node, target)
        if type(node) ~= "table" then return nil end
        local function containsText(n)
            if type(n) ~= "table" then return false end
            if n.text == target then return true end
            for _, v in ipairs(n) do
                if containsText(v) then return true end
            end
            for k, v in pairs(n) do
                if k ~= "__index" and type(v) == "table" and containsText(v) then return true end
            end
            return false
        end
        if type(node.onTap) == "function" and containsText(node) then
            return node
        end
        for _, v in ipairs(node) do
            local found = findTappableByText(v, target)
            if found then return found end
        end
        for k, v in pairs(node) do
            if k ~= "__index" and type(v) == "table" then
                local found = findTappableByText(v, target)
                if found then return found end
            end
        end
        return nil
    end

    local function getChipStyle(chip_node)
        local center = chip_node and chip_node[1]
        local frame = center and center[1]
        local tw = frame and frame[1]
        return frame, tw
    end

    local function indexOfText(list, target)
        for i, txt in ipairs(list) do
            if txt == target then return i end
        end
        return nil
    end

    local see_def = findTappableByText(fc, "See Definition")
    T.check(see_def ~= nil, "Flashcards has See Definition button")
    created_texts = {}
    see_def:onTap()

    local saw_mono_body = false
    for _, txt in ipairs(created_texts) do
        if txt:find("書物。", 1, true) then saw_mono_body = true end
    end
    T.check(saw_mono_body, "Flashcards reveals monolingual definition first")

    local pin_action_idx = indexOfText(created_texts, "→ ★ Pinned")
    local bi_action_idx = indexOfText(created_texts, "→ Bilingual (1)")
    T.check(pin_action_idx ~= nil and bi_action_idx ~= nil,
        "Flashcards shows future-action chips '→ ★ Pinned' and '→ Bilingual (1)'")
    T.check(pin_action_idx < bi_action_idx,
        "Flashcards places scope chip ('→ ★ Pinned') to the left of language chip ('→ Bilingual (1)')")
    T.eq(indexOfText(created_texts, "→ Monolingual (1)"), nil,
        "Flashcards does not show '→ Monolingual (1)' while viewing monolingual")

    local fc_def = shown_widgets[#shown_widgets]
    local scope_chip = findTappableByText(fc_def, "→ ★ Pinned")
    local lang_chip = findTappableByText(fc_def, "→ Bilingual (1)")
    T.check(scope_chip ~= nil and lang_chip ~= nil, "both Flashcards chips are tappable")

    local scope_frame, scope_tw = getChipStyle(scope_chip)
    local lang_frame, lang_tw = getChipStyle(lang_chip)
    T.check(
        scope_frame and lang_frame
            and scope_frame.background == Blitbuffer.COLOR_WHITE
            and lang_frame.background == Blitbuffer.COLOR_WHITE
            and scope_frame.color == Blitbuffer.COLOR_BLACK
            and lang_frame.color == Blitbuffer.COLOR_BLACK
            and scope_tw.fgcolor == Blitbuffer.COLOR_BLACK
            and lang_tw.fgcolor == Blitbuffer.COLOR_BLACK
            and scope_tw.bold == false and lang_tw.bold == false,
        "Flashcards scope and language chips share uniform e-ink outlined style"
    )

    -- Tap language chip ("→ Bilingual (1)") -> switches to bilingual and chip updates to "→ Monolingual (1)"
    created_texts = {}
    lang_chip:onTap()
    local saw_bi_body = false
    for _, txt in ipairs(created_texts) do
        if txt == "book" then saw_bi_body = true end
    end
    T.check(saw_bi_body, "Flashcards flips to bilingual definition on tap")
    local pin_idx_bi = indexOfText(created_texts, "→ ★ Pinned")
    local mono_action_idx = indexOfText(created_texts, "→ Monolingual (1)")
    T.check(pin_idx_bi ~= nil and mono_action_idx ~= nil and pin_idx_bi < mono_action_idx,
        "Flashcards keeps scope chip left and updates language chip to future action '→ Monolingual (1)'")

    local fc_bi = shown_widgets[#shown_widgets]
    local mono_chip = findTappableByText(fc_bi, "→ Monolingual (1)")
    T.check(mono_chip ~= nil, "Flashcards '→ Monolingual (1)' chip is tappable")
    local mono_frame, mono_tw = getChipStyle(mono_chip)
    T.check(
        mono_frame and mono_frame.background == Blitbuffer.COLOR_WHITE
            and mono_tw and mono_tw.fgcolor == Blitbuffer.COLOR_BLACK
            and mono_tw.bold == false,
        "Flashcards '→ Monolingual (1)' chip keeps uniform e-ink outlined style"
    )

    -- Tap "→ Monolingual (1)" -> returns to monolingual view and chip reads "→ Bilingual (1)"
    created_texts = {}
    mono_chip:onTap()
    T.check(indexOfText(created_texts, "→ Bilingual (1)") ~= nil,
        "tapping '→ Monolingual (1)' returns to monolingual and restores '→ Bilingual (1)' chip")

    -- Tap scope chip ("→ ★ Pinned") -> switches to pinned-only so left chip reads "→ All"
    local fc_back = shown_widgets[#shown_widgets]
    local pin_chip_back = findTappableByText(fc_back, "→ ★ Pinned")
    created_texts = {}
    pin_chip_back:onTap()
    local all_action_idx = indexOfText(created_texts, "→ All")
    local bi_pin_idx = indexOfText(created_texts, "→ Bilingual (1)")
    T.check(all_action_idx ~= nil and bi_pin_idx ~= nil and all_action_idx < bi_pin_idx,
        "tapping '→ ★ Pinned' updates left chip to '→ All' while keeping '→ Bilingual (1)' on the right")
    local fc_pinned = shown_widgets[#shown_widgets]
    local all_frame, all_tw = getChipStyle(findTappableByText(fc_pinned, "→ All"))
    T.check(
        all_frame and all_frame.background == Blitbuffer.COLOR_WHITE
            and all_tw and all_tw.fgcolor == Blitbuffer.COLOR_BLACK
            and all_tw.bold == false,
        "Flashcards '→ All' chip uses same uniform e-ink outlined style as '→ ★ Pinned'"
    )
    WordReview:setPinnedOnlyEnabled(false)

    -- 10e. Flashcards with auto-fallback OFF and 0 monolingual hits shows future-action "→ Bilingual (1)" chip
    p:setBilingualFallbackEnabled(false)
    p.ui.dictionary.startSdcv = function()
        return {
            { dict = "JMdict", word = "本", definition = "<p>book</p>" },
        }
    end
    shown_widgets = {}
    WordReview:showFlashcardsScreen(p, {
        { word = "本", context = "本を読む。", mastered = false },
    })
    created_texts = {}
    findTappableByText(shown_widgets[#shown_widgets], "See Definition"):onTap()
    local empty_bi_chip = findTappableByText(shown_widgets[#shown_widgets], "→ Bilingual (1)")
    T.check(empty_bi_chip ~= nil,
        "Flashcards 0-monolingual placeholder shows future-action '→ Bilingual (1)' chip")
    created_texts = {}
    empty_bi_chip:onTap()
    T.check(indexOfText(created_texts, "book") ~= nil,
        "tapping '→ Bilingual (1)' on 0-monolingual placeholder reveals bilingual definition")
    T.eq(indexOfText(created_texts, "→ Monolingual"), nil,
        "after revealing bilingual with 0 monolingual hits, dead '→ Monolingual' chip is hidden")
end

T.finish("test_bilingual_dictionaries")
