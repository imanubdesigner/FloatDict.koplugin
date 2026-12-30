--[[--
Unit tests for per-book pinned dictionaries (KOReader native
`preferred_dictionaries` in `doc_settings`):
  1. `buildPreviewResults()` gives `preferred_dictionaries` absolute precedence
     over custom FloatDict `Dictionary order` (`rank_map`), preserves multi-pin
     order, and coexists with X-Ray positioning.
  2. Pin/unpin/reorder/clear persistence via `doc_settings:readSetting` /
     `saveSetting` + `flush()`, plus `rd:updateSdcvDictNamesOptions()` sync.
  3. Safe fallback when `rd:updateSdcvDictNamesOptions` is absent (manual
     `rd.preferred_dictionaries` update + `buildPreviewResults` reorder).
  4. Safe handling when `self.ui.doc_settings` is `nil` (`is_doc_only = false`).
  5. Contextual card UX: `floatdict://dicts` enabled when `preview_count == 1`,
     monochrome `★` indicator in card metadata and menu, explicit accessible
     Pin/Unpin action in `showDictionaryResultsMenu()`, in-place card update
     with non-blocking notification feedback.
  6. Dictionary settings menu entry (`Pinned dictionaries (this book)`) using
     `ReorderListPopup`, including globally disabled installed dictionaries.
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

-- Minimal UI/KOReader stubs for exercising preview, card_renderer,
-- appearance_settings, and ReorderListPopup hermetically.
local shown_widgets = {}
local closed_widgets = {}
local dirty_calls = {}
local last_button_dialog = nil
local created_popups = {}
local animate_show_calls = 0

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
            fgcolor = o.fgcolor,
            getSize = function(self) return { w = math.min(#self.text * 8, o.max_width or 999), h = 20 } end,
            paintTo = function() end,
            free = function() end,
        }
        return w
    end,
}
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
package.loaded["logger"] = {
    dbg = function() end,
    info = function() end,
    warn = function() end,
    err = function() end,
}
package.loaded["datastorage"] = {
    getDataDir = function() return "/tmp/nonexistent_fd_test" end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function() return nil end,
    dir = function() error("no dir") end,
}
package.loaded["gettext"] = function(s) return s end

-- Stub FloatingDictionaryPopup so renderCascadeFrame can run end-to-end.
local popup_stub = {
    new = function(_, opts)
        local p = { opts = opts, free = function() end }
        created_popups[#created_popups + 1] = p
        return p
    end,
}
local anim_stub = {
    animateShow = function(w)
        animate_show_calls = animate_show_calls + 1
        package.loaded["ui/uimanager"]:show(w)
    end,
    animateClose = function(w)
        package.loaded["ui/uimanager"]:close(w)
    end,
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
local ReaderPatches = package.loaded["floatingdictionary._require"]("modules/reader_patches")
local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
local Styles = package.loaded["floatingdictionary._require"]("modules/styles")

local function makeDocSettings(initial)
    local store = {}
    if type(initial) == "table" then
        for k, v in pairs(initial) do store[k] = v end
    end
    return {
        store = store,
        flushes = 0,
        saves = 0,
        readSetting = function(self, k) return self.store[k] end,
        saveSetting = function(self, k, v)
            self.saves = self.saves + 1
            self.store[k] = v
        end,
        flush = function(self)
            self.flushes = self.flushes + 1
        end,
    }
end

local function makePlugin(opts)
    opts = opts or {}
    local notifications = {}
    local p = {
        ui = opts.ui or {},
        popup_stack = {},
        cascade_history = {},
        _notifications = notifications,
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
        getVisibleActions = function() return {} end,
        isKindleTabIconsEnabled = function() return false end,
        getKindleTopBarHeight = function() return 40 end,
        getKindleBottomBarHeight = function() return 46 end,
        getSearchText = function(_, w, r) return (r and r.word) or w end,
        isFastDictEnabled = function() return true end,
        scheduleClearOriginalHighlight = function() end,
    }
    Dictionaries.attach(p)
    Preview.attach(p)
    AppearanceSettings.attach(p)
    local installed = opts.installed or { "Alpha", "Beta", "Gamma", "Disabled Specialist" }
    function p:getInstalledDictionaryNames()
        local copy = {}
        for i, v in ipairs(installed) do copy[i] = v end
        return copy
    end
    return p
end

-- ============================================================================
-- 1. Priority ordering: preferred_dictionaries overrides custom Dictionary order
-- ============================================================================
do
    local raw = {
        { dict = "Alpha", word = "word", definition = "def alpha" },
        { dict = "Beta", word = "word", definition = "def beta" },
        { dict = "Gamma", word = "word", definition = "def gamma" },
        { dict = "Delta", word = "word", definition = "def delta" },
    }
    local custom_rank = { Alpha = 1, Beta = 2, Gamma = 3, Delta = 4 }

    -- Single pinned dict beats rank 1
    local out1 = Preview.buildPreviewResults(raw, false, custom_rank, nil, { "Delta" })
    T.eq(out1[1].result.dict, "Delta", "pinned dict beats custom rank 1")
    T.eq(out1[2].result.dict, "Alpha", "remaining dicts keep custom rank order (2)")
    T.eq(out1[3].result.dict, "Beta", "remaining dicts keep custom rank order (3)")
    T.eq(out1[4].result.dict, "Gamma", "remaining dicts keep custom rank order (4)")

    -- Multiple pinned dicts follow exact preferred_dictionaries order even when
    -- custom rank_map orders them oppositely
    local out2 = Preview.buildPreviewResults(raw, false, custom_rank, nil, { "Gamma", "Beta" })
    T.eq(out2[1].result.dict, "Gamma", "multi-pin preserves preferred_dictionaries[1]")
    T.eq(out2[2].result.dict, "Beta", "multi-pin preserves preferred_dictionaries[2]")
    T.eq(out2[3].result.dict, "Alpha", "unpinned rank 1 follows pinned entries")
    T.eq(out2[4].result.dict, "Delta", "unpinned rank 4 last")

    -- Multiple entries from the same pinned dictionary preserve relative order
    local multi_hit = {
        { dict = "Alpha", word = "run", definition = "alpha def" },
        { dict = "Beta", word = "run (n)", definition = "beta noun" },
        { dict = "Beta", word = "run (v)", definition = "beta verb" },
    }
    local out_multi = Preview.buildPreviewResults(multi_hit, false, { Alpha = 1, Beta = 2 }, nil, { "Beta" })
    T.eq(out_multi[1].result.word, "run (n)", "same pinned dict keeps first entry first")
    T.eq(out_multi[2].result.word, "run (v)", "same pinned dict keeps second entry second")
    T.eq(out_multi[3].result.dict, "Alpha", "non-pinned dict follows")

    -- X-Ray positioning coexists with preferred_dictionaries
    local with_xray = {
        { dict = "Alpha", word = "ring", definition = "a band" },
        { dict = "X-Ray", word = "One Ring", definition = "entity", _is_xray = true },
        { dict = "Beta", word = "ring", definition = "a circle" },
    }
    local xr_first = Preview.buildPreviewResults(with_xray, false, { Alpha = 1, Beta = 2 }, C.XRAY_POSITION_FIRST, { "Beta" })
    T.eq(xr_first[1].result._is_xray, true, "XRAY_POSITION_FIRST stays before pinned dict")
    T.eq(xr_first[2].result.dict, "Beta", "pinned dict stays ahead of custom rank 1")
    T.eq(xr_first[3].result.dict, "Alpha", "unpinned dict follows")

    local xr_last = Preview.buildPreviewResults(with_xray, false, { Alpha = 1, Beta = 2 }, C.XRAY_POSITION_LAST, { "Beta" })
    T.eq(xr_last[1].result.dict, "Beta", "pinned dict first with XRAY_POSITION_LAST")
    T.eq(xr_last[2].result.dict, "Alpha", "unpinned dict second with XRAY_POSITION_LAST")
    T.eq(xr_last[3].result._is_xray, true, "XRAY_POSITION_LAST stays last")

    -- getResolvedLookupWord respects preferred_dictionaries
    settings_store = { [C.SETTING_DICTIONARY_ORDER] = { "Alpha", "Beta" } }
    local ds = makeDocSettings({ preferred_dictionaries = { "Beta" } })
    local p = makePlugin({ ui = { doc_settings = ds } })
    local resolved = p:getResolvedLookupWord("running", {
        { dict = "Alpha", word = "run_alpha", definition = "a" },
        { dict = "Beta", word = "run_beta", definition = "b" },
    })
    T.eq(resolved, "run_beta", "getResolvedLookupWord uses pinned dictionary headword first")
end

-- ============================================================================
-- 2. Persistence on doc_settings + rd:updateSdcvDictNamesOptions() sync
-- ============================================================================
do
    local ds = makeDocSettings()
    local sync_calls = 0
    local seen_during_sync = nil
    local rd = {
        enabled_dict_names = { "Alpha", "Beta" },
        preferred_dictionaries = {},
        updateSdcvDictNamesOptions = function(self)
            sync_calls = sync_calls + 1
            seen_during_sync = {}
            for i, v in ipairs(self.preferred_dictionaries or {}) do
                seen_during_sync[i] = v
            end
        end,
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd } })

    T.eq(p:hasDocumentSettings(), true, "hasDocumentSettings true when doc_settings present")
    T.eq(#p:getPinnedDictionaries(), 0, "no pinned dicts initially")
    T.eq(p:isDictionaryPinned("Beta"), false, "Beta initially unpinned")

    -- Pin Beta
    local ok1, pinned1 = p:togglePinnedDictionary("Beta")
    T.eq(ok1, true, "pin Beta succeeded")
    T.eq(pinned1, true, "pin Beta returns is_pinned=true")
    T.eq(ds.flushes, 1, "doc_settings:flush() called after pin")
    T.eq(sync_calls, 1, "updateSdcvDictNamesOptions called after pin")
    T.eq(seen_during_sync[1], "Beta", "rd.preferred_dictionaries already updated before updateSdcvDictNamesOptions")
    T.eq(ds.store.preferred_dictionaries[1], "Beta", "persisted to doc_settings preferred_dictionaries")
    T.eq(p:isDictionaryPinned("Beta"), true, "Beta reported pinned")

    -- Pin Alpha (appended after Beta)
    local ok2, pinned2 = p:togglePinnedDictionary("Alpha")
    T.eq(ok2, true)
    T.eq(pinned2, true)
    T.eq(ds.flushes, 2, "flush called on second pin")
    local list = p:getPinnedDictionaries()
    T.eq(#list, 2)
    T.eq(list[1], "Beta")
    T.eq(list[2], "Alpha")

    -- Mutating returned array does not mutate persisted storage
    list[1] = "HACKED"
    T.eq(p:getPinnedDictionaries()[1], "Beta", "getPinnedDictionaries returns defensive copy")

    -- Reorder Alpha up above Beta
    T.eq(p:movePinnedDictionary("Alpha", -1), true, "movePinnedDictionary up succeeds")
    T.eq(ds.flushes, 3, "flush called on reorder")
    local reordered = p:getPinnedDictionaries()
    T.eq(reordered[1], "Alpha", "Alpha moved to index 1")
    T.eq(reordered[2], "Beta", "Beta moved to index 2")
    T.eq(p:movePinnedDictionary("Alpha", -1), false, "move up at index 1 is safe no-op")

    -- Unpin Alpha -> Beta remains
    local ok3, pinned3 = p:togglePinnedDictionary("Alpha")
    T.eq(ok3, true)
    T.eq(pinned3, false, "unpin returns is_pinned=false")
    T.eq(ds.flushes, 4)
    T.eq(#p:getPinnedDictionaries(), 1)
    T.eq(p:getPinnedDictionaries()[1], "Beta")

    -- Unpin last dict -> saved as nil cleanly, rd.preferred_dictionaries = {}
    local ok4, pinned4 = p:togglePinnedDictionary("Beta")
    T.eq(ok4, true)
    T.eq(pinned4, false)
    T.eq(ds.flushes, 5)
    T.eq(ds.store.preferred_dictionaries, nil, "unpinning last dict clears preferred_dictionaries key")
    T.eq(#rd.preferred_dictionaries, 0, "rd.preferred_dictionaries reset to empty table")
end

-- ============================================================================
-- 3. Safe fallback when rd:updateSdcvDictNamesOptions is missing
-- ============================================================================
do
    local ds = makeDocSettings()
    local rd_no_method = {
        enabled_dict_names = { "Alpha", "Gamma" },
        -- intentionally no updateSdcvDictNamesOptions
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd_no_method } })

    local ok, pinned = p:togglePinnedDictionary("Gamma")
    T.eq(ok, true, "toggle succeeds without updateSdcvDictNamesOptions")
    T.eq(pinned, true)
    T.check(type(rd_no_method.preferred_dictionaries) == "table"
        and rd_no_method.preferred_dictionaries[1] == "Gamma",
        "fallback manually updates rd.preferred_dictionaries")

    local ordered = Preview.buildPreviewResults(
        {
            { dict = "Alpha", word = "cat", definition = "a" },
            { dict = "Gamma", word = "cat", definition = "g" },
        },
        false,
        { Alpha = 1, Gamma = 2 },
        nil,
        p:getPinnedDictionaries()
    )
    T.eq(ordered[1].result.dict, "Gamma", "fallback reorders via buildPreviewResults")
end

-- ============================================================================
-- 4. Safe handling when self.ui.doc_settings is nil (is_doc_only = false)
-- ============================================================================
do
    local p_docless = makePlugin({ ui = { dictionary = { enabled_dict_names = { "Alpha" } } } })
    T.eq(p_docless:hasDocumentSettings(), false, "hasDocumentSettings false when doc_settings nil")
    T.eq(#p_docless:getPinnedDictionaries(), 0, "getPinnedDictionaries returns empty table when doc_settings nil")
    T.eq(p_docless:isDictionaryPinned("Alpha"), false, "isDictionaryPinned false when doc_settings nil")
    T.eq(p_docless:setPinnedDictionaries({ "Alpha" }), false, "setPinnedDictionaries returns false safely")
    local ok, is_p = p_docless:togglePinnedDictionary("Alpha")
    T.eq(ok, false, "togglePinnedDictionary returns false safely")
    T.eq(is_p, false)
    T.eq(p_docless:movePinnedDictionary("Alpha", -1), false, "movePinnedDictionary returns false safely")
    T.eq(p_docless:clearPinnedDictionaries(), false, "clearPinnedDictionaries returns false safely")
    T.eq(p_docless:showPinnedDictionariesPopup(), nil, "showPinnedDictionariesPopup returns nil safely")

    local docless_menu = p_docless:genDictionaryMenu()
    T.eq(#docless_menu, 4, "genDictionaryMenu shows Dictionary order, Bilingual dictionaries, FastDict, and X-Ray when no book is open")
    T.eq(docless_menu[1].text_func(), "Dictionary order", "docless menu entry uses Dictionary order label")
    T.eq(docless_menu[2].text_func(), "Bilingual dictionaries", "second entry is Bilingual dictionaries")
    T.eq(docless_menu[2].separator, true, "Bilingual dictionaries carries separator before FastDict")

    -- Docless showDictionariesPopup opens without tab bar in Global order mode
    shown_widgets = {}
    local docless_pop = p_docless:showDictionariesPopup()
    T.check(docless_pop ~= nil and docless_pop.title == "Dictionary order",
        "docless showDictionariesPopup opens Dictionary order modal")
    T.eq(docless_pop.has_tabs, false, "docless modal hides segmented tab bar")
    T.eq(docless_pop.footer_left.text, "Reset global order", "docless modal exposes Reset global order")

    -- Even with nil ui entirely
    local p_nil_ui = makePlugin({})
    p_nil_ui.ui = nil
    T.eq(p_nil_ui:hasDocumentSettings(), false)
    T.eq(#p_nil_ui:getPinnedDictionaries(), 0)
    T.eq(p_nil_ui:togglePinnedDictionary("Alpha"), false)
end

-- ============================================================================
-- 5. Contextual card UX: floatdict://dicts with preview_count == 1, ★ badge,
--    explicit Pin/Unpin action in showDictionaryResultsMenu(), in-place refresh
-- ============================================================================
do
    settings_store = { [C.SETTING_DICTIONARY_ORDER] = { "Alpha", "Beta" } }
    local ds = makeDocSettings()
    local sync_calls = 0
    local rd = {
        enabled_dict_names = { "Alpha", "Beta" },
        updateSdcvDictNamesOptions = function() sync_calls = sync_calls + 1 end,
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd } })

    -- Single result payload enables floatdict://dicts without showing "1/1" counter
    local single_res = { dict = "Alpha", word = "solitude", definition = "being alone" }
    for _, style in ipairs(Styles.POPUP_STYLES) do
        p:setPopupStyle(style.id)
        local payload = p:buildPreviewPayload("solitude", single_res, 1, 1)
        T.check(T.contains(payload.html_body, 'href="floatdict://dicts"'),
            style.id .. ": floatdict://dicts enabled when preview_count == 1")
        T.check(not T.contains(payload.html_body .. (payload.header_counter or ""), "1/1"),
            style.id .. ": no 1/1 counter noise on single result")
        T.check(not T.contains(payload.html_body, "\xE2\x98\x85"),
            style.id .. ": no star badge when unpinned")
    end

    -- Pinning adds monochrome ★ indicator in card metadata across all styles
    p:togglePinnedDictionary("Alpha")
    for _, style in ipairs(Styles.POPUP_STYLES) do
        p:setPopupStyle(style.id)
        local payload = p:buildPreviewPayload("solitude", single_res, 1, 1)
        T.check(T.contains(payload.html_body, "\xE2\x98\x85 Alpha"),
            style.id .. ": monochrome star prefix shown on pinned dict metadata")
    end

    -- Reset pins and test full renderCascadeFrame + showDictionaryResultsMenu
    p:clearPinnedDictionaries()
    p:setPopupStyle(C.POPUP_STYLE_KINDLE)
    created_popups = {}
    last_button_dialog = nil
    animate_show_calls = 0
    p._notifications = {}

    -- 5a. Single result (preview_count == 1) wires open_results_menu_callback + Kindle Dictionary tab
    p:showPreview(rd, "solitude", { single_res }, nil, nil, nil)
    local pop1 = created_popups[#created_popups]
    T.check(pop1 ~= nil and type(pop1.opts.open_results_menu_callback) == "function",
        "open_results_menu_callback wired when preview_count == 1")
    T.check(pop1.opts.kindle_tabs and type(pop1.opts.kindle_tabs[1].callback) == "function",
        "Kindle Dictionary tab clickable when preview_count == 1")

    -- Open menu on single result -> offers explicit Pin for this book button
    pop1.opts.open_results_menu_callback()
    T.check(last_button_dialog ~= nil, "showDictionaryResultsMenu opens ButtonDialog for preview_count == 1")
    for _, row in ipairs(last_button_dialog.buttons) do
        T.check(#row > 0, "showDictionaryResultsMenu has no empty separator row (avoids double line)")
    end
    local pin_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Pin for this book", 1, true) then
                pin_btn = btn
            end
        end
    end
    T.check(pin_btn ~= nil, "explicit 'Pin for this book' button present in menu")
    T.check((pin_btn.padding_v or 0) >= 10, "Pin button uses >=10dp vertical padding for >=44dp touch target")

    -- Tap Pin -> persists, updates card in-place (no new animateShow), emits notification
    local anim_before = animate_show_calls
    local popups_before = #created_popups
    pin_btn.callback()
    T.eq(p:isDictionaryPinned("Alpha"), true, "tapping Pin button pins Alpha")
    T.eq(animate_show_calls, anim_before, "toggle updates card in-place without full-screen show animation")
    T.eq(#created_popups, popups_before + 1, "card rebuilt in-place")
    T.check(T.contains(created_popups[#created_popups].opts.html_body, "\xE2\x98\x85 Alpha"),
        "rebuilt card immediately displays ★ badge")
    T.check(#p._notifications == 1 and p._notifications[1]:find("Alpha", 1, true) ~= nil,
        "lightweight notification shown after pinning")

    -- Re-open menu -> shows ★ on Alpha row and explicit Unpin button
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    local saw_star_row = false
    local unpin_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text == "\xE2\x98\x85 Alpha" then saw_star_row = true end
            if btn.text and btn.text:find("Unpin", 1, true) then unpin_btn = btn end
        end
    end
    T.check(saw_star_row, "pinned dictionary shows ★ prefix in results menu")
    T.check(unpin_btn ~= nil, "explicit 'Unpin' button shown for already-pinned dictionary")

    -- 5b. Multi-result: switch to Beta (index 2), pin Beta with default exclusive mode ->
    -- Alpha is excluded in-place so Beta becomes the sole result (no 1/2 counter).
    p:clearPinnedDictionaries()
    p:setPinnedDictionariesOnlyEnabled(true)
    p:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    p._notifications = {}
    created_popups = {}
    p:showPreview(rd, "test", {
        { dict = "Alpha", word = "test", definition = "alpha" },
        { dict = "Beta", word = "test", definition = "beta" },
    }, nil, nil, nil)
    -- Initially Alpha is index 1 (custom order Alpha=1, Beta=2)
    T.check(T.contains(created_popups[#created_popups].opts.html_body, "Alpha"),
        "multi-result starts on Alpha (custom order #1)")
    -- Advance to Beta (index 2)
    created_popups[#created_popups].opts.next_callback()
    T.check(T.contains(created_popups[#created_popups].opts.html_body, "Beta"),
        "next_callback switches to Beta")
    -- Open menu and tap Pin for this book on Beta
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    local pin_beta_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Pin for this book", 1, true) then
                pin_beta_btn = btn
            end
        end
    end
    T.check(pin_beta_btn ~= nil, "Pin button offered for Beta")
    pin_beta_btn.callback()
    local after_pin_excl = created_popups[#created_popups].opts.html_body
    T.check(T.contains(after_pin_excl, "\xE2\x98\x85 Beta") and not T.contains(after_pin_excl, "1/2"),
        "pinning Beta in default exclusive mode keeps only ★ Beta in-place")

    -- Opt-out (pinned_only = false): Beta is 1/2 and Alpha follows at 2/2
    p:clearPinnedDictionaries()
    p:setPinnedDictionariesOnlyEnabled(false)
    created_popups = {}
    p:showPreview(rd, "test", {
        { dict = "Alpha", word = "test", definition = "alpha" },
        { dict = "Beta", word = "test", definition = "beta" },
    }, nil, nil, nil)
    created_popups[#created_popups].opts.next_callback()
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    pin_beta_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Pin for this book", 1, true) then
                pin_beta_btn = btn
            end
        end
    end
    pin_beta_btn.callback()
    local after_pin_html = created_popups[#created_popups].opts.html_body
    T.check(T.contains(after_pin_html, "\xE2\x98\x85 Beta") and T.contains(after_pin_html, "1/2"),
        "pinning Beta with opt-out moves it to position 1/2 in-place with ★ badge")

    -- Edge case: unpinning the only matching pinned dict while another non-matching
    -- pinned dict remains closes the card cleanly instead of rendering an empty card.
    p:setPinnedDictionariesOnlyEnabled(true)
    p:setPinnedDictionaries({ "Alpha", "Disabled Specialist" })
    created_popups = {}
    p:showPreview(rd, "solitude", { single_res }, nil, nil, nil)
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    local unpin_alpha_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Unpin", 1, true) then
                unpin_alpha_btn = btn
            end
        end
    end
    T.check(unpin_alpha_btn ~= nil, "Unpin button offered on Alpha")
    local popups_before_unpin = #created_popups
    unpin_alpha_btn.callback()
    T.eq(#created_popups, popups_before_unpin,
        "unpinning sole matching dict while another pin stays closes card cleanly without empty rebuild")
    T.eq(#p.popup_stack, 0, "popup_stack emptied cleanly on popCard")

    -- 5c. Docless showDictionaryResultsMenu safely omits Pin button without crashing
    local p_no_ds = makePlugin({ ui = { dictionary = rd } })
    created_popups = {}
    last_button_dialog = nil
    p_no_ds:showPreview(rd, "solitude", { single_res }, nil, nil, nil)
    created_popups[#created_popups].opts.open_results_menu_callback()
    T.check(last_button_dialog ~= nil, "docless menu still opens cleanly")
    local has_pin_in_docless = false
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and (btn.text:find("Pin for this book", 1, true) or btn.text:find("Unpin", 1, true)) then
                has_pin_in_docless = true
            end
        end
    end
    T.eq(has_pin_in_docless, false, "docless results menu omits Pin/Unpin action safely")

    -- 5d. X-Ray entry does not get Pin/Unpin button
    p:clearPinnedDictionaries()
    last_button_dialog = nil
    p:showPreview(rd, "Gandalf", {
        { dict = "X-Ray", word = "Gandalf", definition = "wizard", _is_xray = true },
        { dict = "Alpha", word = "Gandalf", definition = "entry" },
    }, nil, nil, nil)
    created_popups[#created_popups].opts.open_results_menu_callback()
    local has_pin_on_xray = false
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and (btn.text:find("Pin for this book", 1, true) or btn.text:find("Unpin", 1, true)) then
                has_pin_on_xray = true
            end
        end
    end
    T.eq(has_pin_on_xray, false, "X-Ray entry never shows Pin/Unpin action")
end

-- ============================================================================
-- 6. Unified Dictionary menu entry + 2-tab ReorderListPopup (2A)
-- ============================================================================
do
    settings_store = {}
    local ds = makeDocSettings()
    local sync_calls = 0
    local rd = {
        -- Note: "Disabled Specialist" is NOT in enabled_dict_names (globally disabled)
        enabled_dict_names = { "Alpha", "Beta" },
        updateSdcvDictNamesOptions = function() sync_calls = sync_calls + 1 end,
    }
    local p = makePlugin({
        ui = { doc_settings = ds, dictionary = rd },
        installed = { "Alpha", "Beta", "Disabled Specialist" },
    })

    local menu = p:genDictionaryMenu()
    T.eq(#menu, 4, "Dictionary menu includes Dictionaries & order, Bilingual dictionaries, FastDict, and X-Ray")
    T.eq(menu[1].text_func(), "Dictionaries & order", "Unified row label when 0 pinned")
    T.eq(menu[2].separator, true, "Bilingual dictionaries carries separator before FastDict")

    local tm_updates = 0
    local fake_tm = { updateItems = function() tm_updates = tm_updates + 1 end }
    shown_widgets = {}
    dirty_calls = {}
    menu[1].callback(fake_tm)
    local pop = shown_widgets[1]
    T.check(pop ~= nil and pop.title == "Dictionaries",
        "Unified menu row opens Dictionaries modal")
    T.eq(pop.has_tabs, true, "Book-open modal renders 2-tab segmented control")
    T.eq(pop.active_tab, "book", "Book-open modal always opens on 'This book' tab")
    T.eq(pop:getActiveTab().text_func(), "\xE2\x98\x85 This book", "This book tab label when 0 pinned")

    local rows = pop:getRowsList()
    -- First row is the opt-out checkbox "Use only pinned dictionaries", unchecked and disabled when 0 pinned
    T.eq(rows[1].kind, "available", "exclusive toggle rendered as checkbox row")
    T.eq(rows[1].label, "Use only pinned dictionaries", "exclusive toggle label")
    T.eq(rows[1].checked, false, "exclusive toggle is unchecked when 0 dictionaries are pinned")
    T.eq(rows[1].enabled, false, "exclusive toggle is disabled when 0 dictionaries are pinned")
    T.eq(rows[1].on_toggle, nil, "disabled exclusive toggle has no on_toggle callback when 0 pinned")
    T.eq(rows[1].separator_dark, true, "exclusive toggle visually separated from Pinned list")
    T.eq(pop:getActiveTab().hint_func(), "All active dictionaries are used until you pin one below.",
        "dynamic hint explains all active dictionaries are used when 0 pinned")

    -- Tapping disabled row 1 in ReorderListPopup does nothing (no hitbox registered)
    local row1_y = pop.pad + pop.header_h + 6 + pop.tab_h + pop.tab_gap + pop.hint_h + pop.hint_gap + math.floor(pop.row_h / 2)
    pop:onTap(nil, { pos = Geom:new({ x = pop.ox + pop.pad + 20, y = pop.oy + row1_y }) })
    T.eq(p:isPinnedDictionariesOnlyEnabled(), true, "tapping disabled exclusive row does not toggle setting")

    local found_disabled_row = nil
    for _, r in ipairs(rows) do
        if r.kind == "available" and r.id == "Disabled Specialist" then
            found_disabled_row = r
        end
    end
    T.check(found_disabled_row ~= nil,
        "ReorderListPopup lists globally disabled installed dictionaries as pinnable")

    -- Pin the globally disabled dictionary via available row on_toggle
    dirty_calls = {}
    found_disabled_row.on_toggle(pop)
    T.eq(p:getPinnedDictionaries()[1], "Disabled Specialist",
        "toggling available row pins globally disabled dictionary")
    T.eq(sync_calls, 1, "pinning from popup syncs with ReaderDictionary")
    T.eq(#dirty_calls, 1, "popup repaints in-place via setDirty")
    T.eq(menu[1].text_func(), "Dictionaries & order (1 pinned)",
        "menu row displays live pinned count")
    T.eq(pop:getActiveTab().text_func(), "\xE2\x98\x85 This book (1)",
        "This book tab updates live pinned count")

    -- Once >= 1 dictionary is pinned, exclusive toggle becomes enabled (default true preserved)
    local rows_after_pin = pop:getRowsList()
    T.eq(rows_after_pin[1].enabled, true, "exclusive toggle enabled once >= 1 dictionary is pinned")
    T.eq(rows_after_pin[1].checked, true, "exclusive toggle preserves default ON after first pin")
    T.check(type(rows_after_pin[1].on_toggle) == "function", "exclusive toggle has on_toggle callback when >= 1 pinned")
    T.eq(pop:getActiveTab().hint_func(), "Only pinned dictionaries are used for this book.",
        "dynamic hint reflects exclusive mode once >= 1 dictionary is pinned")

    -- Toggling opt-out OFF updates doc_settings, flushes, updates hint, repaints in-place
    local flushes_before_toggle = ds.flushes
    dirty_calls = {}
    rows_after_pin[1].on_toggle(pop)
    T.eq(p:isPinnedDictionariesOnlyEnabled(), false, "opt-out disables exclusive mode for this book")
    T.eq(ds.store[C.SETTING_PINNED_DICTS_ONLY], false, "opt-out persisted in doc_settings")
    T.eq(ds.flushes, flushes_before_toggle + 1, "opt-out flushes doc_settings")
    T.eq(#dirty_calls, 1, "opt-out toggle repaints popup in-place")
    T.eq(pop:getActiveTab().hint_func(), "Pinned dictionaries appear first; others follow.",
        "dynamic hint switches to priority-only wording when OFF")

    -- Toggle back ON
    pop:getRowsList()[1].on_toggle(pop)
    T.eq(p:isPinnedDictionariesOnlyEnabled(), true, "re-enabling exclusive mode works")

    -- Pin Alpha too, then reorder Alpha above Disabled Specialist
    local rows2 = pop:getRowsList()
    for _, r in ipairs(rows2) do
        if r.kind == "available" and r.id == "Alpha" then
            r.on_toggle(pop)
            break
        end
    end
    T.eq(#p:getPinnedDictionaries(), 2)
    local rows3 = pop:getRowsList()
    local alpha_sel = nil
    for _, r in ipairs(rows3) do
        if r.kind == "selected" and r.id == "Alpha" then
            alpha_sel = r
        end
    end
    T.check(alpha_sel ~= nil and alpha_sel.can_up == true, "second pinned row can move up")
    alpha_sel.on_up(pop)
    T.eq(p:getPinnedDictionaries()[1], "Alpha", "inline ↑ reorders pinned dictionaries")
    T.eq(p:getPinnedDictionaries()[2], "Disabled Specialist")

    -- Switch to Global order tab: informative ★ badge on pinned rows, contextual hint,
    -- independent Reset global order footer, and global reorder does not alter book pins
    dirty_calls = {}
    pop:setActiveTab("global")
    T.eq(pop.active_tab, "global", "setActiveTab switches to Global order tab")
    T.eq(#dirty_calls, 1, "tab switch repaints in-place via setDirty")
    T.eq(pop:getActiveTab().hint_func(),
        "Fallback order for all books (overridden by this book's pins).",
        "Global order hint clarifies override when exclusive pins are active")
    local global_rows = pop:getRowsList()
    T.eq(global_rows[1].label, "1. \xE2\x98\x85 Alpha", "Global order marks pinned dict with informative ★")
    T.eq(global_rows[2].label, "2. Beta", "Unpinned dict has no ★ in Global order")
    T.eq(global_rows[3].label, "3. \xE2\x98\x85 Disabled Specialist", "Second pinned dict marked with ★")
    T.eq(pop:getActiveTab().footer_left.text, "Reset global order", "Global tab shows Reset global order")
    T.eq(pop:getActiveTab().footer_left.enabled_func(), false, "Reset global order disabled before custom reorder")

    -- Reorder Beta up in Global order -> enables Reset global order without touching book pins
    global_rows[2].on_up(pop)
    T.eq(p:getDictionaryOrderSetting()[1], "Beta", "Global order moved Beta to #1")
    T.eq(p:getPinnedDictionaries()[1], "Alpha", "Global reorder leaves book pins untouched")
    T.eq(pop:getActiveTab().footer_left.enabled_func(), true, "Reset global order enabled after custom reorder")

    -- Reset global order clears global setting only (book pins remain intact)
    pop:getActiveTab().footer_left.on_tap(pop)
    T.eq(p:hasCustomDictionaryOrder(), false, "Reset global order clears SETTING_DICTIONARY_ORDER")
    T.eq(#p:getPinnedDictionaries(), 2, "Reset global order does not clear book pins")

    -- Switch back to This book tab and clear book pins
    pop:setActiveTab("book")
    T.eq(pop:getActiveTab().footer_left.text, "Clear book pins", "This book tab shows Clear book pins")
    T.eq(pop:getActiveTab().footer_left.enabled_func(), true, "Clear book pins enabled when pinned > 0")
    pop:getActiveTab().footer_left.on_tap(pop)
    T.eq(#p:getPinnedDictionaries(), 0, "Clear book pins removes all pinned dictionaries")
    T.eq(pop:getActiveTab().footer_left.enabled_func(), false, "Clear book pins disabled when pinned == 0")

    -- Closing popup refreshes touchmenu
    pop:onClose()
    T.eq(tm_updates, 1, "closing unified Dictionaries popup refreshes menu")
end

-- ============================================================================
-- 7. Exclusive-by-default filtering & opt-out across buildPreviewResults,
--    getActiveDictionaryNames, FastDict/rawSdcv, and showDict
-- ============================================================================
do
    local raw = {
        { dict = "Wikizionario Italiano-Italiano", word = "solstizio", definition = "wiki def" },
        { dict = "Lo Zingarelli", word = "solstizio", definition = "zingarelli def" },
        { dict = "reader.dict IT", word = "solstizio", definition = "reader def" },
        { dict = "Sinonimi e Contrari (Perini)", word = "solstizio", definition = "perini def" },
    }
    local pinned = { "Lo Zingarelli", "Sinonimi e Contrari (Perini)" }

    -- 7a. buildPreviewResults with pinned_only = true excludes non-pinned dicts
    local excl = Preview.buildPreviewResults(raw, false, { ["reader.dict IT"] = 1 }, nil, pinned, true)
    T.eq(#excl, 2, "pinned_only excludes non-pinned dictionaries")
    T.eq(excl[1].result.dict, "Lo Zingarelli", "pinned_only keeps pinned[1] first")
    T.eq(excl[2].result.dict, "Sinonimi e Contrari (Perini)", "pinned_only keeps pinned[2] second")

    -- Edge case: when no pinned dict matched, pinned_only must NOT re-inject an
    -- excluded dictionary via the results[1] fallback
    local only_unpinned = {
        { dict = "Wikizionario Italiano-Italiano", word = "foo", definition = "wiki only" },
    }
    local excl_miss = Preview.buildPreviewResults(only_unpinned, false, nil, nil, pinned, true)
    T.eq(#excl_miss, 0, "pinned_only never leaks excluded dict via results[1] fallback")

    -- X-Ray stays intact alongside pinned_only
    local with_xray = {
        { dict = "Wikizionario Italiano-Italiano", word = "sol", definition = "wiki" },
        { dict = "X-Ray", word = "Sol", definition = "entity", _is_xray = true },
        { dict = "Lo Zingarelli", word = "sol", definition = "zing" },
    }
    local excl_xr = Preview.buildPreviewResults(with_xray, false, nil, C.XRAY_POSITION_FIRST, { "Lo Zingarelli" }, true)
    T.eq(#excl_xr, 2, "pinned_only keeps X-Ray and pinned dict while dropping Wikizionario")
    T.eq(excl_xr[1].result._is_xray, true)
    T.eq(excl_xr[2].result.dict, "Lo Zingarelli")

    -- 0 pinned dicts with pinned_only = true falls back to all global dicts untouched
    local no_pin = Preview.buildPreviewResults(raw, false, nil, nil, {}, true)
    T.eq(#no_pin, 4, "empty pinned list keeps all global dictionaries")

    -- 7b. getActiveDictionaryNames + FastDict.resolveExclusivePinnedDictNames
    settings_store = { [C.SETTING_ENABLED] = true }
    local ds = makeDocSettings({
        preferred_dictionaries = { "Lo Zingarelli", "Sinonimi e Contrari (Perini)" },
    })
    local rd = {
        ui = { doc_settings = ds },
        enabled_dict_names = {
            "Lo Zingarelli",
            "Sinonimi e Contrari (Perini)",
            "Wikizionario Italiano-Italiano",
            "reader.dict IT",
        },
        doc_disabled_dicts = {},
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd } })

    -- Active dictionary list is strictly the pinned list by default
    local active_excl = p:getActiveDictionaryNames(rd)
    T.eq(#active_excl, 2, "getActiveDictionaryNames returns only pinned dicts by default")
    T.eq(active_excl[1], "Lo Zingarelli")
    T.eq(active_excl[2], "Sinonimi e Contrari (Perini)")

    -- resolveExclusivePinnedDictNames intercepts default lookups (nil, rd.enabled_dict_names,
    -- or filtered copy) and leaves explicit/preset/disabled/opt-out lookups untouched
    local r_nil = FastDict.resolveExclusivePinnedDictNames(rd, nil)
    T.check(r_nil ~= nil and #r_nil == 2 and r_nil[1] == "Lo Zingarelli",
        "rawSdcv filter intercepts dict_names == nil")
    local r_same = FastDict.resolveExclusivePinnedDictNames(rd, rd.enabled_dict_names)
    T.check(r_same ~= nil and #r_same == 2,
        "rawSdcv filter intercepts dict_names == rd.enabled_dict_names")
    local r_copy = FastDict.resolveExclusivePinnedDictNames(rd, {
        "Lo Zingarelli", "Sinonimi e Contrari (Perini)", "Wikizionario Italiano-Italiano", "reader.dict IT",
    })
    T.check(r_copy ~= nil and #r_copy == 2,
        "rawSdcv filter intercepts copied enabled_dict_names list")
    local r_explicit = FastDict.resolveExclusivePinnedDictNames(rd, { "English-Spanish" })
    T.eq(r_explicit, nil, "rawSdcv filter never overrides explicit custom dictionary list")

    rd._floatingdictionary_preset_lookup_active = true
    T.eq(FastDict.resolveExclusivePinnedDictNames(rd, nil), nil,
        "rawSdcv filter yields to explicit Search with preset")
    rd._floatingdictionary_preset_lookup_active = nil

    rd._floatingdictionary_explicit_dict_lookup = true
    T.eq(FastDict.resolveExclusivePinnedDictNames(rd, nil), nil,
        "rawSdcv filter yields to lookupInDictionaryList explicit flag")
    rd._floatingdictionary_explicit_dict_lookup = nil

    settings_store[C.SETTING_ENABLED] = false
    T.eq(FastDict.resolveExclusivePinnedDictNames(rd, nil), nil,
        "rawSdcv filter inactive when Floating Dictionary master toggle is OFF")
    settings_store[C.SETTING_ENABLED] = true

    -- Opt-out disables exclusive filtering across both getActiveDictionaryNames and rawSdcv
    p:setPinnedDictionariesOnlyEnabled(false)
    T.eq(#p:getActiveDictionaryNames(rd), 4, "opt-out restores all globally enabled dicts")
    T.eq(FastDict.resolveExclusivePinnedDictNames(rd, nil), nil,
        "opt-out disables rawSdcv exclusive filtering")

    -- Re-enable exclusive mode and verify live rawSdcv hook passes pinned list to orig_rawSdcv
    p:setPinnedDictionariesOnlyEnabled(true)
    local captured_sdcv_dicts = nil
    local FakeRDClass = {}
    function FakeRDClass:rawSdcv(words, dict_names)
        captured_sdcv_dicts = dict_names
        return false, { {} }
    end
    rd.class = FakeRDClass
    settings_store[C.SETTING_FASTDICT_ENABLED] = false
    FastDict.attach(p)
    p:patchFastDict()
    FakeRDClass.rawSdcv(rd, { "solstizio" }, nil, false, nil)
    T.check(type(captured_sdcv_dicts) == "table" and #captured_sdcv_dicts == 2
        and captured_sdcv_dicts[1] == "Lo Zingarelli"
        and captured_sdcv_dicts[2] == "Sinonimi e Contrari (Perini)",
        "patched rawSdcv passes only pinned dictionaries to sdcv fallback")

    -- 7c. showDict defense-in-depth drops non-pinned results (and honors preset flag)
    local orig_show_called = 0
    local shown_in_preview = nil
    local dict_for_patch = {
        showDict = function() orig_show_called = orig_show_called + 1 end,
    }
    local p_patch = makePlugin({ ui = { doc_settings = ds, dictionary = dict_for_patch } })
    ReaderPatches.attach(p_patch)
    p_patch.isPreviewEnabled = function() return true end
    p_patch.isSmallMenuEnabled = function() return false end
    p_patch.rememberSelection = function() end
    p_patch.maybeAutoSaveLookup = function() end
    p_patch.showPreview = function(_, _, _, res) shown_in_preview = res; return true end
    p_patch:patchDictionary()

    dict_for_patch:showDict("solstizio", raw, nil, nil, nil)
    T.eq(orig_show_called, 0, "showDict opens floating preview for matching pinned dicts")
    T.eq(#shown_in_preview, 2, "showDict strips Wikizionario and reader.dict IT before preview")
    T.eq(shown_in_preview[1].dict, "Lo Zingarelli")
    T.eq(shown_in_preview[2].dict, "Sinonimi e Contrari (Perini)")

    -- If only excluded dicts matched, showDict does NOT display them in preview
    shown_in_preview = nil
    dict_for_patch:showDict("foo", only_unpinned, nil, nil, nil)
    T.eq(shown_in_preview, nil, "showDict never displays excluded dict when pinned dicts missed")
    T.eq(orig_show_called, 1, "showDict falls back to native not-found when pinned dicts missed")

    -- Search with preset bypasses exclusive filter in showDict
    dict_for_patch._floatingdictionary_preset_lookup_active = true
    dict_for_patch:showDict("foo", only_unpinned, nil, nil, nil)
    T.check(shown_in_preview ~= nil and #shown_in_preview == 1
        and shown_in_preview[1].dict == "Wikizionario Italiano-Italiano",
        "showDict preserves results from explicit Search with preset")
    dict_for_patch._floatingdictionary_preset_lookup_active = nil
end

-- ============================================================================
-- 8. Word Review scope (1A + P1): default All with pinned first, explicit
--    toggle in showReviewPopup results menu, and empty-pinned recovery
-- ============================================================================
do
    settings_store = { [C.SETTING_ENABLED] = true }
    local ds = makeDocSettings({
        preferred_dictionaries = { "Disabled Specialist", "Lo Zingarelli" },
    })
    local lookup_calls = {}
    local rd = {
        ui = { doc_settings = ds },
        -- Note: "Disabled Specialist" is NOT in enabled_dict_names
        enabled_dict_names = { "Wikizionario", "Lo Zingarelli", "English-Italian" },
        doc_disabled_dicts = {},
        startSdcv = function(self_rd, word, dicts)
            lookup_calls[#lookup_calls + 1] = {
                word = word,
                dicts = dicts,
                explicit = self_rd._floatingdictionary_explicit_dict_lookup,
            }
            if word == "serendipity" then
                local out = {}
                for _, d in ipairs(dicts) do
                    if d == "English-Italian" then
                        out[#out + 1] = { dict = "English-Italian", word = "serendipity", definition = "caso fortunato" }
                    end
                end
                return out
            end
            local out = {}
            for _, d in ipairs(dicts) do
                if d == "Lo Zingarelli" then
                    out[#out + 1] = { dict = "Lo Zingarelli", word = word, definition = "def zingarelli" }
                elseif d == "Wikizionario" then
                    out[#out + 1] = { dict = "Wikizionario", word = word, definition = "def wiki" }
                end
            end
            return out
        end,
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd } })

    -- 8a. getWordReviewDictionaryNames merges pinned first + all active (including globally disabled pinned)
    local wr_all = p:getWordReviewDictionaryNames(rd, false)
    T.eq(#wr_all, 4, "Word Review 'All' merges globally disabled pinned dict + all active dicts")
    T.eq(wr_all[1], "Disabled Specialist", "Word Review 'All' keeps pinned[1] first")
    T.eq(wr_all[2], "Lo Zingarelli", "Word Review 'All' keeps pinned[2] second")
    T.eq(wr_all[3], "Wikizionario", "Word Review 'All' appends remaining active dicts")
    T.eq(wr_all[4], "English-Italian")

    local wr_pinned = p:getWordReviewDictionaryNames(rd, true)
    T.eq(#wr_pinned, 2, "Word Review 'Pinned' returns strictly pinned dictionaries")
    T.eq(wr_pinned[1], "Disabled Specialist")
    T.eq(wr_pinned[2], "Lo Zingarelli")

    -- 8b. showReviewPopup defaults to All (even when reading exclusive mode is ON),
    -- keeps pinned first, wires open_results_menu_callback, and toggles All <-> ★ Pinned in-place
    created_popups = {}
    last_button_dialog = nil
    p:showReviewPopup("solstizio", {
        { dict = "Wikizionario", word = "solstizio", definition = "def wiki" },
        { dict = "Lo Zingarelli", word = "solstizio", definition = "def zingarelli" },
    })
    local rp1 = created_popups[#created_popups]
    T.check(rp1 ~= nil and rp1.opts.result_count == 2,
        "showReviewPopup defaults to All (2 results) despite exclusive reading pins")
    T.check(T.contains(rp1.opts.html_body, "\xE2\x98\x85 Lo Zingarelli"),
        "showReviewPopup orders pinned dictionary first with ★ badge")
    T.check(type(rp1.opts.open_results_menu_callback) == "function",
        "showReviewPopup wires open_results_menu_callback")

    -- Open results menu -> shows both results and "★ Use pinned dictionaries only" toggle
    rp1.opts.open_results_menu_callback()
    T.check(last_button_dialog ~= nil, "showReviewPopup results menu opens ButtonDialog")
    for _, row in ipairs(last_button_dialog.buttons) do
        T.check(#row > 0, "showReviewPopup results menu has no empty separator row (avoids double line)")
    end
    local toggle_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Use pinned dictionaries only", 1, true) then
                toggle_btn = btn
            end
        end
    end
    T.check(toggle_btn ~= nil, "showReviewPopup results menu offers 'Use pinned dictionaries only' toggle")

    -- Tap toggle -> persists globally in G_reader_settings, queries with explicit flag, updates in-place to 1 result
    lookup_calls = {}
    toggle_btn.callback()
    T.eq(settings_store[C.SETTING_WORDREVIEW_PINNED_ONLY], true,
        "toggling scope in showReviewPopup persists global SETTING_WORDREVIEW_PINNED_ONLY=true")
    T.eq(#lookup_calls, 1, "scope toggle re-queries dictionary")
    T.eq(lookup_calls[1].explicit, true, "re-query sets _floatingdictionary_explicit_dict_lookup")
    T.eq(rd._floatingdictionary_explicit_dict_lookup, nil, "explicit flag cleanly restored after lookup")
    local rp2 = created_popups[#created_popups]
    T.eq(rp2.opts.result_count, 1, "switching to pinned-only narrows review card to pinned result")
    T.check(T.contains(rp2.opts.html_body, "\xE2\x98\x85 Lo Zingarelli"),
        "pinned-only review card displays pinned dict")

    -- Open menu again -> now offers "Use all dictionaries"
    last_button_dialog = nil
    rp2.opts.open_results_menu_callback()
    local all_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Use all dictionaries", 1, true) then
                all_btn = btn
            end
        end
    end
    T.check(all_btn ~= nil, "pinned-only review menu offers 'Use all dictionaries' toggle")
    all_btn.callback()
    T.eq(settings_store[C.SETTING_WORDREVIEW_PINNED_ONLY], false,
        "switching back to All persists SETTING_WORDREVIEW_PINNED_ONLY=false")
    T.eq(created_popups[#created_popups].opts.result_count, 2,
        "switching back to All restores all matching dictionaries in-place")

    -- 8c. Edge case: switching to Pinned on a cross-book word with 0 hits in pinned dicts
    -- renders inline placeholder card and keeps 1-tap recovery back to All
    created_popups = {}
    p:showReviewPopup("serendipity", {
        { dict = "English-Italian", word = "serendipity", definition = "caso fortunato" },
    })
    last_button_dialog = nil
    created_popups[#created_popups].opts.open_results_menu_callback()
    local to_pinned_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Use pinned dictionaries only", 1, true) then
                to_pinned_btn = btn
            end
        end
    end
    T.check(to_pinned_btn ~= nil, "single-result review card with pins opens scope menu")
    to_pinned_btn.callback()
    local rp_empty = created_popups[#created_popups]
    T.check(T.contains(rp_empty.opts.html_body, "No definition in pinned dictionaries."),
        "0-hit pinned switch shows inline empty-pinned message instead of closing card")
    T.check(type(rp_empty.opts.open_results_menu_callback) == "function",
        "empty-pinned placeholder keeps results menu openable for 1-tap recovery")
    last_button_dialog = nil
    rp_empty.opts.open_results_menu_callback()
    local recover_btn = nil
    for _, row in ipairs(last_button_dialog.buttons) do
        for _, btn in ipairs(row) do
            if btn.text and btn.text:find("Use all dictionaries", 1, true) then
                recover_btn = btn
            end
        end
    end
    T.check(recover_btn ~= nil, "empty-pinned menu offers 'Use all dictionaries' recovery")
    recover_btn.callback()
    T.check(T.contains(created_popups[#created_popups].opts.html_body, "caso fortunato"),
        "recovering to All immediately restores cross-book definition")
    settings_store[C.SETTING_WORDREVIEW_PINNED_ONLY] = false

    -- 8d. Docless / 0-pin showReviewPopup with 1 result omits scope menu
    local p_nopin = makePlugin({ ui = { dictionary = rd } })
    created_popups = {}
    p_nopin:showReviewPopup("solstizio", {
        { dict = "Wikizionario", word = "solstizio", definition = "def wiki" },
    })
    T.eq(created_popups[#created_popups].opts.open_results_menu_callback, nil,
        "docless single-result review popup omits scope menu")
end

-- ============================================================================
-- 9. Flashcards end-to-end (showFlashcardsScreen): cross-book See Definition,
--    dict ordering + ★ label, All <-> ★ Pinned chip, 0-hit recovery, docless
-- ============================================================================
do
    local function makeContainerStub()
        return {
            new = function(_, o)
                o = o or {}
                o.getSize = o.getSize or function() return { w = 120, h = 24 } end
                return o
            end,
        }
    end
    package.loaded["ui/widget/container/centercontainer"] = makeContainerStub()
    package.loaded["ui/widget/container/framecontainer"] = makeContainerStub()
    package.loaded["ui/widget/container/scrollablecontainer"] = makeContainerStub()
    package.loaded["ui/widget/confirmbox"] = makeContainerStub()
    package.loaded["ui/widget/horizontalgroup"] = makeContainerStub()
    package.loaded["ui/widget/horizontalspan"] = makeContainerStub()
    package.loaded["ui/widget/linewidget"] = makeContainerStub()
    package.loaded["ui/widget/textboxwidget"] = makeContainerStub()
    package.loaded["ui/widget/verticalgroup"] = makeContainerStub()
    package.loaded["ui/widget/verticalspan"] = makeContainerStub()
    package.loaded["ui/rendertext"] = {
        sizeUtf8Text = function(_, _, _, _, s) return { x = #(s or "") * 8, y = 20 } end,
        getSubTextByWidth = function(_, s) return s end,
    }
    package.loaded["datetime"] = { secondsToDateTime = function() return "2026-01-01" end }
    package.loaded["docsettings"] = { getSidecarDir = function() return nil end }
    package.loaded["dump"] = function() return "{}" end
    package.loaded["readhistory"] = { hist = {}, reload = function() end }

    local WordReview = dofile(PLUGIN_DIR .. "wordreview.lua")

    local function findTappableByText(node, needle, visited)
        visited = visited or {}
        if type(node) ~= "table" or visited[node] then
            return nil
        end
        visited[node] = true
        local function hasText(sub, seen)
            seen = seen or {}
            if type(sub) ~= "table" or seen[sub] then return false end
            seen[sub] = true
            if type(sub.text) == "string" and sub.text == needle then
                return true
            end
            for _, v in pairs(sub) do
                if type(v) == "table" and hasText(v, seen) then return true end
            end
            return false
        end
        if type(node.onTap) == "function" and hasText(node[1]) then
            return node
        end
        for _, v in pairs(node) do
            if type(v) == "table" then
                local found = findTappableByText(v, needle, visited)
                if found then return found end
            end
        end
        return nil
    end

    local function treeContainsText(node, needle, visited)
        visited = visited or {}
        if type(node) ~= "table" or visited[node] then return false end
        visited[node] = true
        if type(node.text) == "string" and node.text:find(needle, 1, true) then
            return true
        end
        for _, v in pairs(node) do
            if type(v) == "table" and treeContainsText(v, needle, visited) then
                return true
            end
        end
        return false
    end

    settings_store = { [C.SETTING_ENABLED] = true }
    local ds = makeDocSettings({ preferred_dictionaries = { "Lo Zingarelli" } })
    local rd = {
        ui = { doc_settings = ds },
        enabled_dict_names = { "Wikizionario", "Lo Zingarelli", "English-Italian" },
        doc_disabled_dicts = {},
        startSdcv = function(_, word, dicts)
            local out = {}
            for _, d in ipairs(dicts) do
                if word == "serendipity" and d == "English-Italian" then
                    out[#out + 1] = { dict = "English-Italian", word = word, definition = "<b>caso fortunato</b>" }
                elseif word == "solstizio" and d == "Wikizionario" then
                    out[#out + 1] = { dict = "Wikizionario", word = word, definition = "def wiki" }
                elseif word == "solstizio" and d == "Lo Zingarelli" then
                    out[#out + 1] = { dict = "Lo Zingarelli", word = word, definition = "def zingarelli" }
                end
            end
            return out
        end,
    }
    local p = makePlugin({ ui = { doc_settings = ds, dictionary = rd } })

    -- 9a. Cross-book word resolves in default All mode, shows "→ ★ Pinned" action chip,
    -- toggles to pinned-only (0 hits -> inline message, "→ All" chip), and recovers back to All
    shown_widgets = {}
    WordReview:showFlashcardsScreen(p, {
        { word = "serendipity", context = "Pure serendipity.", book_title = "English Book", mastered = false },
    })
    local fc_ctx = shown_widgets[#shown_widgets]
    local see_btn = findTappableByText(fc_ctx, "See Definition")
    T.check(see_btn ~= nil, "Flashcards context view exposes 'See Definition'")
    see_btn:onTap()

    local fc_def_all = shown_widgets[#shown_widgets]
    T.check(treeContainsText(fc_def_all, "caso fortunato"),
        "Flashcards See Definition resolves cross-book word in default All mode")
    T.check(treeContainsText(fc_def_all, "English-Italian"),
        "Flashcards definition view displays active dictionary name")
    local to_pin_chip = findTappableByText(fc_def_all, "→ ★ Pinned")
    T.check(to_pin_chip ~= nil, "Flashcards definition view shows tappable '→ ★ Pinned' scope chip in All mode")

    -- Tap "→ ★ Pinned" chip -> switches to pinned-only, persists globally, shows inline 0-hit recovery + "→ All" chip
    to_pin_chip:onTap()
    T.eq(settings_store[C.SETTING_WORDREVIEW_PINNED_ONLY], true,
        "tapping Flashcards '→ ★ Pinned' chip persists global SETTING_WORDREVIEW_PINNED_ONLY=true")
    local fc_def_pin_empty = shown_widgets[#shown_widgets]
    T.check(treeContainsText(fc_def_pin_empty, "No definition in pinned dictionaries."),
        "Flashcards 0-hit pinned switch stays in definition view with inline recovery message")
    local to_all_chip = findTappableByText(fc_def_pin_empty, "→ All")
    T.check(to_all_chip ~= nil, "Flashcards shows '→ All' chip when pinned-only is active")

    -- Tap "→ All" chip -> restores All and recovers definition immediately
    to_all_chip:onTap()
    T.eq(settings_store[C.SETTING_WORDREVIEW_PINNED_ONLY], false,
        "tapping '→ All' chip restores global SETTING_WORDREVIEW_PINNED_ONLY=false")
    local fc_def_recovered = shown_widgets[#shown_widgets]
    T.check(treeContainsText(fc_def_recovered, "caso fortunato"),
        "tapping '→ All' chip recovers cross-book definition in-place")

    -- 9b. Pinned dictionary is ordered first with ★ label in Flashcards All mode
    shown_widgets = {}
    WordReview:showFlashcardsScreen(p, {
        { word = "solstizio", context = "Al solstizio.", book_title = "Libro IT", mastered = false },
    })
    findTappableByText(shown_widgets[#shown_widgets], "See Definition"):onTap()
    local fc_it = shown_widgets[#shown_widgets]
    T.check(treeContainsText(fc_it, "\xE2\x98\x85 Lo Zingarelli"),
        "Flashcards All mode orders pinned dictionary first with ★ prefix")
    T.check(treeContainsText(fc_it, "1/2"),
        "Flashcards All mode keeps non-pinned definitions reachable (1/2)")

    -- 9c. Docless / 0-pin book hides scope chip in Flashcards definition view
    local p_docless_fc = makePlugin({ ui = { dictionary = rd } })
    shown_widgets = {}
    WordReview:showFlashcardsScreen(p_docless_fc, {
        { word = "solstizio", context = "Al solstizio.", book_title = "Libro IT", mastered = false },
    })
    findTappableByText(shown_widgets[#shown_widgets], "See Definition"):onTap()
    local fc_docless = shown_widgets[#shown_widgets]
    T.eq(findTappableByText(fc_docless, "→ All"), nil,
        "Flashcards hides '→ All' scope chip when no book is open / 0 pinned dicts")
    T.eq(findTappableByText(fc_docless, "→ ★ Pinned"), nil,
        "Flashcards hides '→ ★ Pinned' scope chip when no book is open / 0 pinned dicts")
end

T.finish("test_pinned_dictionaries")
