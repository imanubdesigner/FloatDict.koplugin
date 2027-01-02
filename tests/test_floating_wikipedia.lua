--[[--
Unit tests for modules/floating_wikipedia.lua:
  - default ON toggle, independent persistence/flush
  - stripFullArticleHint removes trailing kB summary hint only
  - patchWikipedia intercepts ReaderWikipedia:showDict separately from dict
  - toggle OFF, empty results, and is_wiki_fullpage==true always bypass to native
  - multi-result Prev/Next navigation updates title/counter/body
  - RTL (rtl_lang) renders dir="rtl"
  - all 4 styles (classic, kobo, kobo_compact, kindle) render properly
  - Full action fires LookupWikipedia with get_fullpage=true + dict_close_callback
  - Dict pivot restores cascade_ctx without prematurely invoking close callback
  - Translate pivot bridges boxes/cascade_ctx/close_callback when Floating Translate ON
  - Close invokes dict_close_callback exactly once
  - unpatchWikipedia restores original showDict
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local settings = {}
local flush_count = 0
local make_true_calls = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
    isTrue = function(_, k) return settings[k] == true end,
    makeTrue = function(_, k)
        table.insert(make_true_calls, k)
        settings[k] = true
    end,
    flush = function() flush_count = flush_count + 1 end,
}

local events_fired = {}
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return math.floor(n * 2) end,
        getWidth = function() return 1080 end,
        getHeight = function() return 1440 end,
        getSize = function() return { w = 1080, h = 1440 } end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
local scheduled_tasks = {}
local unscheduled_tasks = {}
local set_dirty_calls = {}
local uimanager_stub = {
    show = function() end,
    close = function(_, w)
        if w and type(w.onCloseWidget) == "function" then
            w:onCloseWidget()
        end
    end,
    scheduleIn = function(_, _, fn)
        table.insert(scheduled_tasks, fn)
    end,
    unschedule = function(_, fn)
        table.insert(unscheduled_tasks, fn)
    end,
    setDirty = function(_, w, mode)
        table.insert(set_dirty_calls, { widget = w, mode = mode })
    end,
}
package.loaded["ui/uimanager"] = uimanager_stub

local created_image_widgets = {}
package.loaded["ui/widget/imagewidget"] = {
    new = function(_, opts)
        local w = {
            image = opts.image,
            image_disposable = opts.image_disposable,
            alpha = opts.alpha,
            width = opts.width,
            height = opts.height,
            scale_factor = opts.scale_factor,
            free_calls = 0,
            getSize = function(self) return { w = self.width, h = self.height } end,
            free = function(self) self.free_calls = self.free_calls + 1 end,
        }
        table.insert(created_image_widgets, w)
        return w
    end,
}
package.loaded["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end }
package.loaded["ui/network/manager"] = {
    willRerunWhenOnline = function() return false end,
    runWhenOnline = function(_, fn) fn() end,
}
package.loaded["ui/font"] = { getFace = function() return { name = "cfont" } end }
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 255,
    COLOR_BLACK = 0,
    COLOR_GRAY = 128,
    COLOR_LIGHT_GRAY = 200,
    Color8 = function(v) return v end,
}
package.loaded["ui/size"] = { border = { thin = 1 }, padding = { button = 4 } }
package.loaded["ui/translator"] = {}
local trapper_wrap_calls = 0
local in_trapper_wrap = false
package.loaded["ui/trapper"] = {
    wrap = function(_, fn)
        trapper_wrap_calls = trapper_wrap_calls + 1
        local prev = in_trapper_wrap
        in_trapper_wrap = true
        local ok, err = pcall(fn)
        in_trapper_wrap = prev
        if not ok then error(err) end
        return true
    end,
    dismissableRunInSubprocess = function(_, fn) return true, fn() end,
}
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o end }
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}

local captured_popups = {}
local fake_popup_mod = {
    new = function(_, o)
        o.freeThumbnail = function(self)
            local tw, bb = self.thumbnail_widget, self.thumbnail_bb
            self.thumbnail_widget = nil
            self.thumbnail_bb = nil
            if tw and tw.free then tw:free() end
            if bb and bb.free then bb:free() end
        end
        o.onCloseWidget = function(self)
            self:freeThumbnail()
        end
        table.insert(captured_popups, o)
        return o
    end,
}

local function requireLocal(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        if name == "modules/popup_widget" then
            package.loaded[key] = fake_popup_mod
        else
            package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
        end
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = requireLocal

local C = requireLocal("modules/constants")
local FW = requireLocal("modules/floating_wikipedia")

-- 1. stripFullArticleHint
T.check(
    FW.stripFullArticleHint("Rome is the capital of Italy.\n(full article : 120 kB, = 14 x this intro length)") == "Rome is the capital of Italy.",
    "stripFullArticleHint removes trailing kB summary line"
)
T.check(
    FW.stripFullArticleHint("Rome (founded 753 BC) is old.") == "Rome (founded 753 BC) is old.",
    "stripFullArticleHint preserves normal parenthetical text"
)

-- 2. Patching ReaderWikipedia separately from ReaderDictionary
local orig_wiki_calls = {}
local orig_wiki_showDict = function(_, word, results)
    table.insert(orig_wiki_calls, { word = word, results = results })
end
local dict_calls = 0
local restored_ctx = nil
local translated_arg = nil

local plugin = {
    ui = {
        dictionary = { showDict = function() dict_calls = dict_calls + 1 end },
        wikipedia = {
            showDict = orig_wiki_showDict,
            dismissLookupInfo = function() end,
        },
        handleEvent = function(_, ev) table.insert(events_fired, ev) end,
    },
    getFontFamilyOverride = function() return nil end,
    getPopupFontSize = function() return 20 end,
    getPopupStyle = function() return settings._style or C.POPUP_STYLE_CLASSIC end,
    isMinimalModeEnabled = function() return false end,
    isKindleTabIconsEnabled = function() return false end,
    isPinCloseRightEnabled = function() return true end,
    getCardHeightRatio = function() return 0.38 end,
    isCardHeightFixed = function() return false end,
    getActionCustomIcon = function() return nil end,
    getPopupBorderThickness = function() return 1 end,
    getPopupBorderColor = function() return 0 end,
    getInterfaceFontSize = function() return 20 end,
    getPopupPositionMode = function() return C.POPUP_POSITION_NEAR_WORD end,
    getKindleTopBarHeight = function() return 40 end,
    getKindleBottomBarHeight = function() return 46 end,
    isFloatingTranslateEnabled = function() return true end,
    restoreCascadeContext = function(_, ctx) restored_ctx = ctx; return true end,
    lookupSelectedWord = function() return true end,
    translateText = function(_, txt) translated_arg = txt; return true end,
    addSelectionToWordReview = function() return true end,
}
FW.attach(plugin)

T.check(plugin:isFloatingWikipediaEnabled() == true, "Floating Wikipedia defaults to ON")
plugin:patchWikipedia()
T.check(plugin.ui.wikipedia.showDict ~= orig_wiki_showDict, "wiki.showDict patched")
T.check(dict_calls == 0, "dictionary instance untouched")

-- Toggle OFF -> native
plugin:setFloatingWikipediaEnabled(false)
T.check(flush_count > 0, "setFloatingWikipediaEnabled flushes settings")
plugin.ui.wikipedia:showDict("Rome", { { dict = "Wikipedia EN", word = "Rome", definition = "Capital" } })
T.check(#orig_wiki_calls == 1 and #captured_popups == 0, "Toggle OFF bypasses to native Wikipedia")

-- Toggle ON + fullpage -> native
plugin:setFloatingWikipediaEnabled(true)
plugin.ui.wikipedia:showDict("Rome", { { dict = "Wikipedia EN", word = "Rome", definition = "Long", is_wiki_fullpage = true } })
T.check(#orig_wiki_calls == 2 and #captured_popups == 0, "is_wiki_fullpage always opens natively")

-- Toggle ON + empty -> native
plugin.ui.wikipedia:showDict("Rome", {})
T.check(#orig_wiki_calls == 3 and #captured_popups == 0, "Empty results bypass to native")

-- Multi-result rendering across all 4 styles + RTL
local multi = {
    { dict = "Wikipedia EN", word = "Rome", definition = "Capital of Italy.\n(full article : 120 kB, = 14 x this intro length)", lang = "en" },
    { dict = "Wikipedia EN", word = "Roman Empire", definition = "Ancient empire.", lang = "en" },
}
for _, style in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_STYLE_KINDLE }) do
    settings._style = style
    captured_popups = {}
    plugin.ui.wikipedia:showDict("Rome", multi, { { x = 10, y = 200, w = 80, h = 20 } }, nil, nil)
    T.check(#captured_popups == 1, style .. ": floating wiki card opened")
    local p = captured_popups[1]
    T.check(p.result_count == 2, style .. ": multi-result count preserved")
    T.check(T.contains(p.html_body, "Capital of Italy."), style .. ": extract rendered")
    T.check(not T.contains(p.html_body, "full article :"), style .. ": trailing full article hint stripped from card body")
    if style == C.POPUP_STYLE_KOBO_COMPACT then
        T.check(p.header_word == "Rome" and p.header_counter == " \xC2\xB7 1/2", "Kobo Compact shows title + counter natively")
    elseif style == C.POPUP_STYLE_KINDLE then
        T.check(p.kindle_tabs[1].label == "Wikipedia" and p.kindle_tabs[1].active == true, "Kindle active tab is Wikipedia")
        T.check(#p.actions == 2, "Kindle footer keeps Prev/Next only")
    end
end

-- RTL wiki result
settings._style = C.POPUP_STYLE_CLASSIC
captured_popups = {}
plugin.ui.wikipedia:showDict("ירושלים", { { dict = "Wikipedia HE", word = "ירושלים", definition = "בירת ישראל", lang = "he", rtl_lang = true } })
T.check(T.contains(captured_popups[1].html_body, 'dir="rtl"'), "RTL Wikipedia sets dir=rtl")

-- Prev/Next, Full, Close, Dict, Translate pivots
local close_calls = 0
local close_cb = function() close_calls = close_calls + 1 end
captured_popups = {}
events_fired = {}
plugin._pending_bridge_ctx = { cascade_ctx = { id = "from_dict" }, boxes = { { x = 10, y = 100, w = 50, h = 20 } } }
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, close_cb)
local p = captured_popups[1]

-- Next jumps to result 2
p.next_callback()
local p2 = captured_popups[2]
T.check(T.contains(p2.html_body, "Roman Empire"), "Next navigates to second Wikipedia result")
T.check(close_calls == 0, "Paging does not invoke dict_close_callback")

-- Full escalates with get_fullpage=true and forwards close_cb
local full_act, dict_act, tr_act
for _, a in ipairs(p2.actions) do
    if a.spec and a.spec.text == "Full" then full_act = a end
    if a.id == C.ACTION_SEARCH_DICT then dict_act = a end
    if a.id == C.ACTION_TRANSLATE then tr_act = a end
end
T.check(full_act ~= nil and dict_act ~= nil and tr_act ~= nil, "Wiki card exposes Full, Dict, Translate")
full_act.callback()
T.check(#events_fired == 1 and events_fired[1].name == "LookupWikipedia", "Full fires LookupWikipedia event")
T.check(events_fired[1].args[1] == "Roman Empire" and events_fired[1].args[4] == true, "Full passes exact title and get_fullpage=true")
T.check(events_fired[1].args[6] == close_cb, "Full forwards dict_close_callback")
T.check(close_calls == 0, "Full does not prematurely run close callback")

-- Dict pivot restores cascade_ctx without firing close_cb
captured_popups = {}
plugin._pending_bridge_ctx = { cascade_ctx = { id = "from_dict" } }
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, close_cb)
local dict_btn
for _, a in ipairs(captured_popups[1].actions) do
    if a.id == C.ACTION_SEARCH_DICT then dict_btn = a end
end
dict_btn.callback()
T.check(restored_ctx and restored_ctx.id == "from_dict", "Dict pivot restores cascade_ctx")
T.check(close_calls == 0, "Dict pivot does not prematurely run close callback")

-- Translate pivot strips full-article hint and keeps close callback bridged
captured_popups = {}
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, close_cb)
local tr_btn
for _, a in ipairs(captured_popups[1].actions) do
    if a.id == C.ACTION_TRANSLATE then tr_btn = a end
end
tr_btn.callback()
T.check(translated_arg == "Capital of Italy.", "Translate pivot passes cleaned extract")
T.check(plugin._pending_bridge_ctx and plugin._pending_bridge_ctx.close_callback == close_cb, "Translate pivot forwards close_callback")
T.check(close_calls == 0, "Translate pivot does not prematurely invoke close_callback")

-- Close invokes dict_close_callback once
captured_popups = {}
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, close_cb)
captured_popups[1].close_preview_callback()
captured_popups[1].close_preview_callback()
T.check(close_calls == 1, "Close invokes dict_close_callback exactly once")

-- Show Full button toggle (default ON) hides Full in Classic and Kindle
T.check(plugin:isWikipediaShowFullButtonEnabled() == true, "Show Full button defaults to ON")
plugin:setWikipediaShowFullButtonEnabled(false)
settings._style = C.POPUP_STYLE_CLASSIC
captured_popups = {}
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, nil)
local found_full_classic = false
for _, a in ipairs(captured_popups[1].actions) do
    if a.spec and a.spec.text == "Full" then found_full_classic = true end
end
T.check(found_full_classic == false, "Classic hides Full button when disabled")

settings._style = C.POPUP_STYLE_KINDLE
captured_popups = {}
plugin.ui.wikipedia:showDict("Rome", multi, nil, nil, nil)
local found_full_kindle = false
for _, tab in ipairs(captured_popups[1].kindle_tabs) do
    if tab.label == "Full" then found_full_kindle = true end
end
T.check(found_full_kindle == false, "Kindle hides Full tab when disabled")
plugin:setWikipediaShowFullButtonEnabled(true)

-- Wikipedia submenu symmetry & live callbacks (no separate Buttons entry)
local wiki_menu = plugin:genWikipediaMenu()
T.check(#wiki_menu == 10, "genWikipediaMenu exposes 10 items (Floating Wikipedia, Show Full button, Show images, Image size, Max card height, Full-screen articles, Full-screen style, Full-screen corners, Full-screen bar buttons, Full-screen breadcrumbs)")
for idx = 1, 10 do
    local item = wiki_menu[idx]
    T.check(type(item.text_func()) == "string" and item.text_func() ~= "", "wiki menu item " .. idx .. " has text_func")
    T.check(item.text_func() ~= "Buttons", "wiki menu omits separate Buttons entry")
end
T.check(wiki_menu[9].text_func() == "Full-screen bar buttons", "wiki menu item 9 is Full-screen bar buttons")
T.check(wiki_menu[9].enabled_func() == true, "Full-screen bar buttons enabled when full-screen articles ON")
T.check(wiki_menu[10].text_func() == "Full-screen breadcrumbs", "wiki menu item 10 is Full-screen breadcrumbs")
T.check(wiki_menu[10].enabled_func() == true, "Full-screen breadcrumbs enabled when full-screen articles ON")
T.check(wiki_menu[10].checked_func() == true, "Full-screen breadcrumbs defaults ON")
T.check(wiki_menu[1].checked_func() == true, "Floating Wikipedia defaults ON")
T.check(wiki_menu[2].checked_func() == true, "Show Full button defaults ON")
T.check(wiki_menu[3].text_func() == "Show images" and wiki_menu[3].checked_func() == false, "Show images defaults OFF")
T.check(wiki_menu[4].text_func() == "Image size: Small" and wiki_menu[4].enabled_func() == false,
    "Image size defaults to Small and is disabled while Show images is OFF")
T.check(type(wiki_menu[4].sub_item_table) == "table" and #wiki_menu[4].sub_item_table == 3,
    "Image size submenu exposes 3 radio options")
wiki_menu[1].callback()
T.check(plugin:isFloatingWikipediaEnabled() == false, "wiki menu item 1 toggles Floating Wikipedia OFF")
wiki_menu[1].callback()
wiki_menu[2].callback()
T.check(plugin:isWikipediaShowFullButtonEnabled() == false, "wiki menu item 2 toggles Show Full button OFF")
T.check(settings[C.SETTING_VISIBLE_ACTIONS][C.ACTION_WIKI_FULL] == false, "Show Full button syncs false into SETTING_VISIBLE_ACTIONS")
wiki_menu[2].callback()
T.check(plugin:isWikipediaShowFullButtonEnabled() == true, "wiki menu item 2 toggles Show Full button back ON")
T.check(settings[C.SETTING_VISIBLE_ACTIONS][C.ACTION_WIKI_FULL] == true, "Show Full button syncs true into SETTING_VISIBLE_ACTIONS")
local fake_menu_updated = 0
wiki_menu[3].callback({ updateItems = function() fake_menu_updated = fake_menu_updated + 1 end })
T.check(plugin:isWikipediaShowImagesEnabled() == true, "wiki menu item 3 toggles Show images ON")
T.check(fake_menu_updated == 1 and wiki_menu[4].enabled_func() == true,
    "toggling Show images ON enables Image size and refreshes menu")
for idx, expected in ipairs({
    { label = "Small", value = C.WIKIPEDIA_IMAGE_SIZE_SMALL },
    { label = "Medium", value = C.WIKIPEDIA_IMAGE_SIZE_MEDIUM },
    { label = "Large", value = C.WIKIPEDIA_IMAGE_SIZE_LARGE },
}) do
    local opt = wiki_menu[4].sub_item_table[idx]
    T.check(opt.radio == true and opt.text_func() == expected.label,
        "Image size option " .. idx .. " is radio " .. expected.label)
    opt.callback()
    T.check(plugin:getWikipediaImageSize() == expected.value
        and opt.checked_func() == true
        and wiki_menu[4].text_func() == "Image size: " .. expected.label,
        "selecting " .. expected.label .. " updates setting, radio check, and parent label")
end
plugin:setWikipediaImageSize("invalid")
T.check(plugin:getWikipediaImageSize() == C.WIKIPEDIA_IMAGE_SIZE_SMALL,
    "invalid image size falls back to small")
wiki_menu[3].callback()
T.check(plugin:isWikipediaShowImagesEnabled() == false and wiki_menu[4].enabled_func() == false,
    "wiki menu item 3 toggles Show images OFF and disables Image size")

-- Native KOReader 'wikipedia_show_image' auto-enable sync (one-way ON only)
settings["wikipedia_show_image"] = nil
make_true_calls = {}
plugin:setWikipediaShowImagesEnabled(true)
T.check(#make_true_calls == 0 and settings["wikipedia_show_image"] == nil,
    "Show images ON leaves unset (nilOrTrue) wikipedia_show_image untouched")
plugin:setWikipediaShowImagesEnabled(false)

settings["wikipedia_show_image"] = true
make_true_calls = {}
plugin:setWikipediaShowImagesEnabled(true)
T.check(#make_true_calls == 0 and settings["wikipedia_show_image"] == true,
    "Show images ON leaves already-true wikipedia_show_image untouched")
plugin:setWikipediaShowImagesEnabled(false)

settings["wikipedia_show_image"] = false
make_true_calls = {}
plugin:setWikipediaShowImagesEnabled(true)
T.check(#make_true_calls == 1 and make_true_calls[1] == "wikipedia_show_image"
    and settings["wikipedia_show_image"] == true,
    "Show images ON auto-enables wikipedia_show_image when it was false")
plugin:setWikipediaShowImagesEnabled(false)
T.check(settings["wikipedia_show_image"] == true,
    "Show images OFF never disables native wikipedia_show_image")
settings["wikipedia_show_image"] = nil

-- Inherited/override actions (incl. Add Note, Highlight, Edit, Search, History, Vocab, Settings)
do
    local called = {}
    local wiki_order = {
        C.ACTION_VOCABULARY,
        C.ACTION_WIKI_FULL,
        C.SMALL_MENU_ACTION_ADD_NOTE,
        C.ACTION_HIGHLIGHT,
        C.ACTION_SEARCH_BOOK,
        C.ACTION_EDIT_WORD,
        C.ACTION_COPY,
        C.ACTION_LOOKUP_HISTORY,
        C.ACTION_OPEN_VOCAB,
        C.ACTION_SETTINGS,
        C.ACTION_TRANSLATE_COPY,
        C.ACTION_SEARCH_DICT,
        C.ACTION_CLOSE_POPUP,
    }
    local fake_hl = { selected_text_backup = { pos0 = { x = 1 }, pos1 = { x = 2 } } }
    local custom_plugin = setmetatable({
        ui = {
            dictionary = plugin.ui.dictionary,
            wikipedia = plugin.ui.wikipedia,
            highlight = fake_hl,
            handleEvent = plugin.ui.handleEvent,
        },
        getContextVisibleActions = function(_, ctx)
            T.check(ctx == "wikipedia", "wikipedia requests wikipedia context actions")
            local out = {}
            for _, id in ipairs(wiki_order) do
                out[#out + 1] = { id = id }
            end
            return out
        end,
        addNoteForSelection = function() called.note = true; return true end,
        highlightSelection = function() called.hl = true; return true end,
        showSearchDialog = function(_, txt) called.search = txt; return true end,
        showEditWordDialog = function(_, _, txt) called.edit = txt; return true end,
        copyTextToClipboard = function(_, txt) called.copy = txt; return true end,
        showLookupHistory = function() called.history = true; return true end,
        openVocabBuilder = function() called.vocab = true; return true end,
        onFloatDictOpenMenu = function() called.settings = true; return true end,
        getActionIconSpec = function(_, id)
            if id == C.ACTION_WIKI_FULL then
                return { icon_file = "floatingdictionary-images/Full.svg" }
            end
            return { text = id }
        end,
    }, { __index = plugin })
    FW.attach(custom_plugin)
    settings._style = C.POPUP_STYLE_CLASSIC
    captured_popups = {}
    custom_plugin:showFloatingWikipedia(nil, "Rome", multi, nil, nil)
    local acts = captured_popups[1].actions
    T.check(#acts == 12
        and acts[1].id == C.ACTION_VOCABULARY
        and acts[2].id == C.ACTION_WIKI_FULL
        and acts[3].id == C.SMALL_MENU_ACTION_ADD_NOTE
        and acts[4].id == C.ACTION_HIGHLIGHT
        and acts[5].id == C.ACTION_SEARCH_BOOK
        and acts[6].id == C.ACTION_EDIT_WORD
        and acts[7].id == C.ACTION_COPY
        and acts[8].id == C.ACTION_LOOKUP_HISTORY
        and acts[9].id == C.ACTION_OPEN_VOCAB
        and acts[10].id == C.ACTION_SETTINGS
        and acts[11].id == C.ACTION_SEARCH_DICT
        and acts[12].id == C.ACTION_CLOSE_POPUP,
        "wikipedia card wires all compatible inherited actions and omits tr_copy")
    T.check(acts[2].spec and acts[2].spec.icon_file == "floatingdictionary-images/Full.svg",
        "wikipedia Full button uses Full.svg icon spec in Icons mode")
    acts[3].callback()
    acts[4].callback()
    acts[5].callback()
    acts[6].callback()
    acts[7].callback()
    acts[8].callback()
    acts[9].callback()
    acts[10].callback()
    T.check(called.note and called.hl and called.search == "Rome" and called.edit == "Rome"
        and called.copy == "Rome" and acts[7].keep_open == true
        and called.history and called.vocab and called.settings,
        "wikipedia inherited action callbacks invoke plugin handlers")

    -- Override sync: Show Full button mirrors into SETTING_WIKIPEDIA_VISIBLE_BUTTONS
    settings[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = false
    settings[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = { [C.ACTION_WIKI_FULL] = false }
    T.check(plugin:isWikipediaShowFullButtonEnabled() == false,
        "isWikipediaShowFullButtonEnabled reads override map when inherit is OFF")
    plugin:setWikipediaShowFullButtonEnabled(true)
    T.check(settings[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS][C.ACTION_WIKI_FULL] == true,
        "setWikipediaShowFullButtonEnabled syncs true into override map")
    settings[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = nil
    settings[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = nil
end

-- Optional Wikipedia thumbnail loading & bb:free() lifecycle
do
    local function makeFakeBb(w, h)
        local bb = {
            w = w,
            h = h,
            free_count = 0,
        }
        function bb:getWidth() return self.w end
        function bb:getHeight() return self.h end
        function bb:free() self.free_count = self.free_count + 1 end
        return bb
    end

    local img1_calls, img2_calls = {}, 0
    local img1_in_trapper = false
    local bb1 = makeFakeBb(800, 600)
    local bb2 = makeFakeBb(400, 400)
    local bb3 = makeFakeBb(200, 100)
    local bb_stale = makeFakeBb(300, 200)
    local img1_entry
    img1_entry = {
        load_bb_func = function(hq)
            img1_in_trapper = in_trapper_wrap
            table.insert(img1_calls, hq)
            -- Matches KOReader wikipedia.lua contract: populates image.bb, returns nil
            img1_entry.bb = bb1
        end,
    }
    local img3_entry
    img3_entry = {
        load_bb_func = function()
            img3_entry.bb = bb3
        end,
    }
    local results_with_imgs = {
        {
            dict = "Wikipedia EN",
            word = "Rome",
            definition = "Capital of Italy.",
            images = {
                img1_entry,
                { load_bb_func = function() img2_calls = img2_calls + 1 end },
            },
        },
        {
            dict = "Wikipedia EN",
            word = "Milan",
            definition = "City in Italy.",
            images = {
                img3_entry,
            },
        },
    }

    -- Default OFF: never calls load_bb_func or schedules anything
    plugin:setWikipediaShowImagesEnabled(false)
    scheduled_tasks = {}
    captured_popups = {}
    plugin:showFloatingWikipedia(nil, "Rome", results_with_imgs, nil, nil)
    T.check(#img1_calls == 0 and #scheduled_tasks == 0, "Show images OFF never loads or schedules thumbnails")

    -- ON: schedules non-blocking load inside Trapper:wrap, calls load_bb_func(false), reads image.bb
    plugin:setWikipediaShowImagesEnabled(true)
    scheduled_tasks = {}
    unscheduled_tasks = {}
    set_dirty_calls = {}
    captured_popups = {}
    created_image_widgets = {}
    trapper_wrap_calls = 0
    plugin:showFloatingWikipedia(nil, "Rome", results_with_imgs, nil, nil)
    T.check(#img1_calls == 0 and #scheduled_tasks == 1, "Show images ON shows text first and schedules thumbnail load")
    local task1 = scheduled_tasks[1]
    task1()
    T.check(trapper_wrap_calls == 1 and img1_in_trapper == true, "load_bb_func(false) executes inside Trapper:wrap coroutine")
    T.check(#img1_calls == 1 and img1_calls[1] == false, "Calls load_bb_func(false) for thumbnail")
    T.check(img2_calls == 0, "Ignores images[2] and loads only first thumbnail")
    T.check(img1_entry.bb == nil, "Clears source image.bb when transferring ownership to popup")
    local thumb_popup = plugin.wiki_popup
    T.check(thumb_popup ~= nil and thumb_popup.thumbnail_bb == bb1 and thumb_popup.thumbnail_widget ~= nil,
        "Replaces card with thumbnail popup owning bb1")
    local dirty_ui = set_dirty_calls[#set_dirty_calls]
    T.check(dirty_ui ~= nil and dirty_ui.widget == thumb_popup and dirty_ui.mode == "ui",
        "Calls UIManager:setDirty(new_popup, 'ui') after showing thumbnail popup")
    local tw = created_image_widgets[1]
    local max_card_h = math.floor(1440 * 0.38)
    local max_thumb_h = math.floor(max_card_h * 0.28)
    T.check(tw.image_disposable == false and tw.alpha == true and tw.scale_factor == 0,
        "ImageWidget disables auto-free, enables alpha, and preserves aspect ratio")
    T.check(tw.height <= max_thumb_h and tw.height > 0 and tw.width > tw.height,
        "Thumbnail scaled proportionally within ~28% of card height")
    T.check(bb1.free_count == 0, "bb1 remains alive while card is visible")

    -- Prev/Next immediately frees bb1 exactly once and schedules bb3
    scheduled_tasks = {}
    thumb_popup.next_callback()
    T.check(bb1.free_count == 1 and tw.free_calls == 1, "Prev/Next frees previous thumbnail bb and ImageWidget exactly once")
    T.check(#scheduled_tasks == 1, "Next schedules thumbnail for result 2")
    scheduled_tasks[1]()
    local thumb_popup2 = plugin.wiki_popup
    T.check(thumb_popup2.thumbnail_bb == bb3 and bb3.free_count == 0 and img3_entry.bb == nil,
        "Result 2 popup owns bb3 and clears img3_entry.bb")

    -- Close frees bb3 exactly once; repeated close/onCloseWidget is idempotent
    plugin:closeWikipediaPopup()
    T.check(bb3.free_count == 1, "closeWikipediaPopup frees bb3")
    thumb_popup2:onCloseWidget()
    thumb_popup2:freeThumbnail()
    T.check(bb3.free_count == 1, "Idempotent cleanup prevents bb3 double-free")

    -- Stale/late load frees bb immediately without replacing popup
    scheduled_tasks = {}
    unscheduled_tasks = {}
    local stale_entry
    stale_entry = { load_bb_func = function() stale_entry.bb = bb_stale end }
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { stale_entry } },
    }, nil, nil)
    local stale_task = scheduled_tasks[1]
    plugin:closeWikipediaPopup()
    T.check(#unscheduled_tasks == 1, "closeWikipediaPopup unschedules pending thumbnail task")
    stale_task()
    T.check(bb_stale.free_count == 0 and stale_entry.bb == nil and plugin.wiki_popup == nil,
        "stale task bails out early when gen changed")

    -- Race where task already started before card closed: frees returned bb immediately
    local bb_race = makeFakeBb(100, 100)
    local race_entry
    race_entry = {
        load_bb_func = function()
            plugin:closeWikipediaPopup()
            race_entry.bb = bb_race
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { race_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(bb_race.free_count == 1 and race_entry.bb == nil,
        "late-arriving bb after close is freed immediately and entry cleared")

    -- User-interrupted load (returns true) frees any stray bb and leaves text card open
    local bb_dismissed = makeFakeBb(100, 100)
    local dismissed_entry
    dismissed_entry = {
        load_bb_func = function()
            dismissed_entry.bb = bb_dismissed
            return true
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { dismissed_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(bb_dismissed.free_count == 1 and dismissed_entry.bb == nil
        and plugin.wiki_popup ~= nil and plugin.wiki_popup.thumbnail_bb == nil,
        "interrupted load_bb_func returning true frees stray bb and keeps text card open")
    plugin:closeWikipediaPopup()

    -- Pre-populated image.bb skips load_bb_func and transfers ownership cleanly
    local bb_pre = makeFakeBb(200, 150)
    local pre_calls = 0
    local pre_entry = {
        bb = bb_pre,
        load_bb_func = function() pre_calls = pre_calls + 1 end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { pre_entry } },
    }, nil, nil)
    T.check(#scheduled_tasks == 1, "pre-populated image.bb schedules display without immediate blocking")
    scheduled_tasks[1]()
    T.check(pre_calls == 0 and pre_entry.bb == nil and plugin.wiki_popup.thumbnail_bb == bb_pre,
        "pre-populated image.bb skips load_bb_func and transfers ownership")
    plugin:closeWikipediaPopup()
    T.check(bb_pre.free_count == 1, "pre-populated bb freed on close")

    -- Error inside load_bb_func is caught safely, frees any bb, and leaves text card open
    local bb_err = makeFakeBb(100, 100)
    local err_entry
    err_entry = {
        load_bb_func = function()
            err_entry.bb = bb_err
            error("network boom")
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { err_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(bb_err.free_count == 1 and err_entry.bb == nil
        and plugin.wiki_popup ~= nil and plugin.wiki_popup.thumbnail_bb == nil,
        "error in load_bb_func frees stray bb and keeps text card open safely")
    plugin:closeWikipediaPopup()

    -- Thumbnail size levels (pure contain fit):
    -- Small: 28% h x 35% w, Medium: 42% h x 55% w, Large: 55% h x 85% w
    local CardRenderer = requireLocal("modules/card_renderer")
    local max_card_h = math.floor(1440 * 0.38)
    -- Classic inner content width: 1080 - 2*20 (side margin) - 2*1 (border) - 2*36 (padding) = 966
    local inner_w = 1080 - (2 * 20) - 2 - (2 * 36)
    local bb_portrait = makeFakeBb(400, 800)
    local tw_s = CardRenderer.buildThumbnailWidget(bb_portrait, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_SMALL)
    local tw_m = CardRenderer.buildThumbnailWidget(bb_portrait, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_MEDIUM)
    local tw_l = CardRenderer.buildThumbnailWidget(bb_portrait, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    T.check(tw_s.height == math.floor(max_card_h * 0.28) and tw_s.width == math.floor(tw_s.height / 2 + 0.5),
        "small thumbnail targets ~28% card height proportionally")
    T.check(tw_m.height == math.floor(max_card_h * 0.42) and tw_m.width == math.floor(tw_m.height / 2 + 0.5),
        "medium thumbnail targets ~42% card height proportionally")
    T.check(tw_l.height == math.floor(max_card_h * 0.55) and tw_l.width == math.floor(tw_l.height / 2 + 0.5),
        "large thumbnail targets ~55% card height proportionally")

    -- Wide/panoramic images never exceed inner card width and preserve aspect ratio
    local bb_wide = makeFakeBb(1904, 476)
    local tw_wide_s = CardRenderer.buildThumbnailWidget(bb_wide, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_SMALL)
    local tw_wide_m = CardRenderer.buildThumbnailWidget(bb_wide, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_MEDIUM)
    local tw_wide_l = CardRenderer.buildThumbnailWidget(bb_wide, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    local large_max_w = math.floor(inner_w * 0.85)
    T.check(tw_wide_s.width == math.floor(inner_w * 0.35)
        and tw_wide_m.width == math.floor(inner_w * 0.55)
        and tw_wide_l.width == large_max_w
        and tw_wide_l.width <= inner_w,
        "wide thumbnail fills preset width ratio (35%/55%/85%) without exceeding inner card width")
    T.check(math.abs((tw_wide_l.width / tw_wide_l.height) - (1904 / 476)) < 0.05,
        "wide thumbnail keeps exact aspect ratio")
    local bb_panoramic = makeFakeBb(4000, 300)
    local tw_pano = CardRenderer.buildThumbnailWidget(bb_panoramic, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    T.check(tw_pano.width <= inner_w and tw_pano.width == large_max_w
        and math.abs((tw_pano.width / tw_pano.height) - (4000 / 300)) < 0.25,
        "extreme panoramic thumbnail never exceeds inner card width")

    -- Small source images scale up proportionally: Small < Medium < Large
    local bb_tiny = makeFakeBb(120, 80)
    local tw_tiny_s = CardRenderer.buildThumbnailWidget(bb_tiny, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_SMALL)
    local tw_tiny_m = CardRenderer.buildThumbnailWidget(bb_tiny, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_MEDIUM)
    local tw_tiny_l = CardRenderer.buildThumbnailWidget(bb_tiny, inner_w, max_card_h, C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    T.check(tw_tiny_s.width > 120 and tw_tiny_s.height > 80,
        "small preset scales up tiny source image proportionally to fill box")
    T.check(tw_tiny_s.width < tw_tiny_m.width and tw_tiny_m.width < tw_tiny_l.width
        and tw_tiny_s.height < tw_tiny_m.height and tw_tiny_m.height < tw_tiny_l.height,
        "Small < Medium < Large grow strictly even on small source images")
    T.check(math.abs((tw_tiny_s.width / tw_tiny_s.height) - 1.5) < 0.05
        and math.abs((tw_tiny_m.width / tw_tiny_m.height) - 1.5) < 0.05
        and math.abs((tw_tiny_l.width / tw_tiny_l.height) - 1.5) < 0.05,
        "upscaled tiny thumbnails preserve exact 3:2 aspect ratio")

    -- Hi-res loading: Small uses false, Medium/Large use true when hi_source present
    for _, preset in ipairs({ C.WIKIPEDIA_IMAGE_SIZE_SMALL, C.WIKIPEDIA_IMAGE_SIZE_MEDIUM, C.WIKIPEDIA_IMAGE_SIZE_LARGE }) do
        plugin:setWikipediaImageSize(preset)
        local calls = {}
        local bb_lo = makeFakeBb(200, 150)
        local bb_hi = makeFakeBb(800, 600)
        local entry
        entry = {
            hi_source = "https://upload.wikimedia.org/hi.jpg",
            load_bb_func = function(hi_res)
                table.insert(calls, hi_res)
                if hi_res then
                    entry.hi_bb = bb_hi
                else
                    entry.bb = bb_lo
                end
            end,
        }
        scheduled_tasks = {}
        created_image_widgets = {}
        plugin:showFloatingWikipedia(nil, "Rome", {
            { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { entry } },
        }, nil, nil)
        scheduled_tasks[1]()
        if preset == C.WIKIPEDIA_IMAGE_SIZE_SMALL then
            T.check(#calls == 1 and calls[1] == false and plugin.wiki_popup.thumbnail_bb == bb_lo,
                "small preset invokes load_bb_func(false) even when hi_source exists")
            plugin:closeWikipediaPopup()
            T.check(bb_lo.free_count == 1 and entry.bb == nil and entry.hi_bb == nil,
                "small preset frees bb and clears image.bb/hi_bb on close")
        else
            T.check(#calls == 1 and calls[1] == true and plugin.wiki_popup.thumbnail_bb == bb_hi,
                preset .. " preset invokes load_bb_func(true) and uses image.hi_bb")
            T.check(entry.bb == nil and entry.hi_bb == nil,
                preset .. " preset clears image.bb and image.hi_bb after ownership transfer")
            plugin:closeWikipediaPopup()
            T.check(bb_hi.free_count == 1,
                preset .. " preset frees hi_bb on close")
        end
    end

    -- Fallback to false when hi_source is missing on Medium/Large
    plugin:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_MEDIUM)
    local no_hi_calls = {}
    local bb_no_hi = makeFakeBb(300, 200)
    local no_hi_entry
    no_hi_entry = {
        load_bb_func = function(hi_res)
            table.insert(no_hi_calls, hi_res)
            no_hi_entry.bb = bb_no_hi
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { no_hi_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(#no_hi_calls == 1 and no_hi_calls[1] == false and plugin.wiki_popup.thumbnail_bb == bb_no_hi,
        "medium preset falls back to load_bb_func(false) when hi_source is absent")
    plugin:closeWikipediaPopup()
    T.check(bb_no_hi.free_count == 1, "fallback bb freed on close")

    -- Fallback to false when load_bb_func(true) throws error (stray hi_bb freed)
    plugin:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    local err_hi_calls = {}
    local bb_stray_hi = makeFakeBb(800, 600)
    local bb_fb_lo = makeFakeBb(300, 200)
    local err_hi_entry
    err_hi_entry = {
        hi_source = "https://upload.wikimedia.org/hi.jpg",
        load_bb_func = function(hi_res)
            table.insert(err_hi_calls, hi_res)
            if hi_res then
                err_hi_entry.hi_bb = bb_stray_hi
                error("hi-res failed")
            end
            err_hi_entry.bb = bb_fb_lo
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { err_hi_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(#err_hi_calls == 2 and err_hi_calls[1] == true and err_hi_calls[2] == false,
        "large preset retries load_bb_func(false) when hi-res load fails")
    T.check(bb_stray_hi.free_count == 1 and err_hi_entry.hi_bb == nil and err_hi_entry.bb == nil
        and plugin.wiki_popup.thumbnail_bb == bb_fb_lo,
        "failed hi-res frees stray hi_bb and falls back to lo-res bb")
    plugin:closeWikipediaPopup()
    T.check(bb_fb_lo.free_count == 1, "fallback lo-res bb freed on close")

    -- Fallback to false when load_bb_func(true) returns nil without populating hi_bb
    local empty_hi_calls = {}
    local bb_empty_fb = makeFakeBb(300, 200)
    local empty_hi_entry
    empty_hi_entry = {
        hi_source = "https://upload.wikimedia.org/hi.jpg",
        load_bb_func = function(hi_res)
            table.insert(empty_hi_calls, hi_res)
            if not hi_res then
                empty_hi_entry.bb = bb_empty_fb
            end
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { empty_hi_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(#empty_hi_calls == 2 and empty_hi_calls[1] == true and empty_hi_calls[2] == false
        and plugin.wiki_popup.thumbnail_bb == bb_empty_fb,
        "large preset falls back to load_bb_func(false) when hi-res leaves hi_bb nil")
    plugin:closeWikipediaPopup()

    -- Interrupted hi-res (returns true) does NOT retry false and frees stray hi_bb
    local dim_hi_calls = {}
    local bb_dim_hi = makeFakeBb(800, 600)
    local dim_hi_entry
    dim_hi_entry = {
        hi_source = "https://upload.wikimedia.org/hi.jpg",
        load_bb_func = function(hi_res)
            table.insert(dim_hi_calls, hi_res)
            dim_hi_entry.hi_bb = bb_dim_hi
            return true
        end,
    }
    scheduled_tasks = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { dim_hi_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    T.check(#dim_hi_calls == 1 and dim_hi_calls[1] == true and bb_dim_hi.free_count == 1
        and dim_hi_entry.hi_bb == nil and plugin.wiki_popup.thumbnail_bb == nil,
        "interrupted hi-res load skips fallback and frees stray hi_bb")
    plugin:closeWikipediaPopup()

    -- End-to-end showFloatingWikipedia honors selected Image size
    plugin:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_LARGE)
    local bb_sz = makeFakeBb(400, 800)
    local sz_entry
    sz_entry = { load_bb_func = function() sz_entry.bb = bb_sz end }
    scheduled_tasks = {}
    created_image_widgets = {}
    plugin:showFloatingWikipedia(nil, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital.", images = { sz_entry } },
    }, nil, nil)
    scheduled_tasks[1]()
    local tw_e2e = created_image_widgets[#created_image_widgets]
    T.check(tw_e2e ~= nil and tw_e2e.height == math.floor(max_card_h * 0.55),
        "showFloatingWikipedia applies Large thumbnail size end-to-end")
    plugin:closeWikipediaPopup()
    plugin:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_SMALL)

    plugin:setWikipediaShowImagesEnabled(false)
end

-- External plugin buttons (ext:*) adapter: clean_definition, is_wiki=true, pcall guard, Kindle tabs
do
    local EP = requireLocal("modules/external_plugins")
    local received_ctx = nil
    local ok_calls, bad_calls = 0, 0
    local closed_all = 0
    local wk_notified = {}
    local wk_ui = {
        handleEvent = function() return false end,
        dictionary = {
            _dict_buttons = {
                ai_ok = {
                    id = "ai_ok",
                    text = "AI Ask",
                    callback = function(fp)
                        ok_calls = ok_calls + 1
                        received_ctx = {
                            word = fp.word,
                            lookupword = fp.lookupword,
                            definition = fp.definition,
                            is_wiki = fp.is_wiki,
                            is_wiki_fullpage = fp.is_wiki_fullpage,
                            dictionary = fp.dictionary,
                            lang = fp.lang,
                            shw_widget = fp.shw_widget,
                        }
                    end,
                },
                ai_bad = {
                    id = "ai_bad",
                    text = "Broken",
                    callback = function()
                        bad_calls = bad_calls + 1
                        error("wiki unsupported")
                    end,
                },
            },
        },
        highlight = { selected_text = { pos0 = { x = 1 }, pos1 = { x = 2 }, text = "Rome" } },
    }
    local ext_plugin = setmetatable({
        ui = wk_ui,
        notify = function(_, msg) table.insert(wk_notified, msg) end,
        closeAllCards = function() closed_all = closed_all + 1 end,
        getContextVisibleActions = function(_, ctx)
            T.check(ctx == "wikipedia", "wikipedia ext:* requests wikipedia context actions")
            return {
                { id = "ext:ai_ok", ext_key = "ai_ok", kind = "external_button", label = "AI Ask", short_label = "AI" },
                { id = "ext:ai_bad", ext_key = "ai_bad", kind = "external_button", label = "Broken", short_label = "BR" },
                { id = C.ACTION_CLOSE_POPUP },
            }
        end,
        getActionIconSpec = function(_, id)
            if id == "ext:ai_ok" then
                return { icon_file = "floatingdictionary-images/AI.svg" }
            end
            return { text = id }
        end,
        isShowExternalButtonsEnabled = function() return true end,
    }, { __index = plugin })
    EP.attach(ext_plugin)
    FW.attach(ext_plugin)

    local wiki_res = {
        {
            dict = "Wikipedia EN",
            word = "Rome",
            lang = "en",
            definition = "Capital of Italy.\n\n(full article : 120 kB, = 15 x this intro length)",
        },
    }
    captured_popups = {}
    ext_plugin:showFloatingWikipedia(nil, "Rome", wiki_res, nil, nil)
    local pop = captured_popups[1]
    pop.htmlwidget = { kind = "wk_html" }
    T.check(#pop.actions == 3 and pop.actions[1].id == "ext:ai_ok" and pop.actions[2].id == "ext:ai_bad",
        "wikipedia card includes ext:* actions in footer order")
    T.check(pop.actions[1].keep_open == true,
        "wikipedia ext:* action sets keep_open so callback sees live card state")
    T.check(pop.actions[1].spec.icon_file == "floatingdictionary-images/AI.svg",
        "wikipedia ext:* action resolves real FloatDict icon spec")

    -- Incompatible plugin error is caught, notifies discreetly, keeps card open
    wk_notified = {}
    pop.actions[2].callback()
    T.check(bad_calls == 1 and #wk_notified == 1 and wk_notified[1] == "Action not supported in this view.",
        "incompatible ext:* on Wikipedia notifies discreetly without crashing")
    T.check(ext_plugin.wiki_popup == pop,
        "incompatible ext:* failure keeps Wikipedia card open")

    -- Compatible plugin gets clean_definition (hint stripped) and is_wiki=true without mutating original result
    pop.actions[1].callback()
    T.check(ok_calls == 1 and received_ctx ~= nil, "compatible ext:* callback executed on Wikipedia")
    T.check(received_ctx.word == "Rome" and received_ctx.lookupword == "Rome"
        and received_ctx.definition == "Capital of Italy."
        and received_ctx.is_wiki == true and received_ctx.is_wiki_fullpage == false
        and received_ctx.dictionary == "Wikipedia EN" and received_ctx.lang == "en"
        and received_ctx.shw_widget == pop.htmlwidget,
        "Wikipedia ext:* adapter passes title, clean_definition, is_wiki=true, and live shw_widget")
    T.check(wiki_res[1].definition:find("full article", 1, true) ~= nil,
        "Wikipedia ext:* adapter never mutates original result definition")
    T.check(ext_plugin.wiki_popup == nil and closed_all == 1,
        "compatible ext:* closes Wikipedia card cleanly after execution")

    -- Kindle tabs include ext:*
    local prev_style = settings._style
    settings._style = C.POPUP_STYLE_KINDLE
    captured_popups = {}
    ext_plugin:showFloatingWikipedia(nil, "Rome", wiki_res, nil, nil)
    local ktabs = captured_popups[1].kindle_tabs
    T.check(ktabs ~= nil and ktabs[2] ~= nil and ktabs[2].id == "ext:ai_ok"
        and ktabs[3] ~= nil and ktabs[3].id == "ext:ai_bad",
        "Kindle Wikipedia tab row includes ext:* buttons")
    settings._style = prev_style
end

-- User close (X / tap outside / Back / swipe) clears card, cascade state, and reader highlight;
-- internal pivots preserve selection for the next card/view.
do
    local clear_calls = {}
    local hl_clears = 0
    local sel_clears = 0
    local orig_hl = {
        hold_pos = { x = 10, y = 20 },
        selected_text = { text = "bollitore", pos0 = { x = 1 }, pos1 = { x = 2 } },
        clear = function(self)
            hl_clears = hl_clears + 1
            self.hold_pos = nil
            self.selected_text = nil
        end,
    }
    local fake_dict = { highlight = orig_hl }
    local close_plugin = setmetatable({
        ui = {
            dictionary = fake_dict,
            wikipedia = plugin.ui.wikipedia,
            highlight = orig_hl,
            handleEvent = function(_, ev) table.insert(events_fired, ev) end,
        },
        scheduleClearOriginalHighlight = function(_, d)
            table.insert(clear_calls, d)
            if d and d.highlight then d.highlight:clear() end
            sel_clears = sel_clears + 1
        end,
    }, { __index = plugin })
    FW.attach(close_plugin)

    local function resetState()
        clear_calls = {}
        hl_clears = 0
        sel_clears = 0
        orig_hl.hold_pos = { x = 10, y = 20 }
        orig_hl.selected_text = { text = "bollitore", pos0 = { x = 1 }, pos1 = { x = 2 } }
        fake_dict.highlight = orig_hl
        close_plugin.cascade_history = { { word = "bollitore" } }
        close_plugin.cascade_dict_self = fake_dict
        close_plugin.selection_snapshot = { selected_text = orig_hl.selected_text }
        captured_popups = {}
    end

    -- 1. Dismiss via close_preview_callback with nil dict_close_callback
    settings._style = C.POPUP_STYLE_CLASSIC
    resetState()
    close_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, nil)
    local p_close = captured_popups[1]
    p_close.close_preview_callback()
    p_close.close_preview_callback()
    T.check(close_plugin.wiki_popup == nil, "Wikipedia close_preview_callback closes popup")
    T.check(#clear_calls == 1 and clear_calls[1] == fake_dict, "Wikipedia close_preview_callback calls scheduleClearOriginalHighlight once with cascade_dict_self")
    T.check(hl_clears == 1 and sel_clears == 1, "Wikipedia close_preview_callback clears highlight and selection once")
    T.check(orig_hl.hold_pos == nil and orig_hl.selected_text == nil, "Wikipedia close_preview_callback clears reader hold_pos and selected_text")
    T.check(#close_plugin.cascade_history == 0 and close_plugin.cascade_dict_self == nil and close_plugin.selection_snapshot == nil,
        "Wikipedia close_preview_callback clears cascade_history, cascade_dict_self, and selection_snapshot")

    -- 2. Dismiss via ACTION_CLOSE_POPUP button with dict_close_callback
    resetState()
    local cb_calls = 0
    close_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, function() cb_calls = cb_calls + 1 end)
    local close_btn
    for _, a in ipairs(captured_popups[1].actions) do
        if a.id == C.ACTION_CLOSE_POPUP then close_btn = a end
    end
    T.check(close_btn ~= nil, "Wikipedia exposes ACTION_CLOSE_POPUP button")
    close_btn.callback()
    T.check(close_plugin.wiki_popup == nil and cb_calls == 1 and #clear_calls == 1 and hl_clears == 1,
        "Wikipedia Close button invokes callback and clears popup and highlight once")

    -- 3. Fallback path without scheduleClearOriginalHighlight clears highlight:clear() and clearSelection()
    local fb_hl_clears, fb_sel_clears = 0, 0
    local fb_hl = {
        hold_pos = { x = 5, y = 5 },
        clear = function(self) fb_hl_clears = fb_hl_clears + 1; self.hold_pos = nil end,
    }
    local fb_plugin = setmetatable({
        ui = { dictionary = { highlight = fb_hl }, wikipedia = plugin.ui.wikipedia, highlight = fb_hl },
        clearSelection = function() fb_sel_clears = fb_sel_clears + 1 end,
    }, { __index = plugin })
    FW.attach(fb_plugin)
    fb_plugin.selection_snapshot = { selected_text = { text = "bollitore" } }
    captured_popups = {}
    fb_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, nil)
    captured_popups[1].close_preview_callback()
    T.check(fb_hl_clears == 1 and fb_sel_clears == 1 and fb_hl.hold_pos == nil and fb_plugin.selection_snapshot == nil,
        "Wikipedia fallback cleanup invokes highlight:clear() and clearSelection()")

    -- 4. Internal pivots (Full, Dict, Translate) and Prev/Next preserve selection and do NOT clear highlight
    for _, target_id in ipairs({ C.ACTION_WIKI_FULL, C.ACTION_SEARCH_DICT, C.ACTION_TRANSLATE }) do
        resetState()
        close_plugin._pending_bridge_ctx = { cascade_ctx = { id = "dict_ctx" } }
        close_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, nil)
        local pivot_btn
        for _, a in ipairs(captured_popups[1].actions) do
            if a.id == target_id then pivot_btn = a end
        end
        T.check(pivot_btn ~= nil, "Wikipedia exposes pivot " .. target_id)
        pivot_btn.callback()
        T.check(#clear_calls == 0 and hl_clears == 0 and close_plugin.selection_snapshot ~= nil,
            "Wikipedia pivot " .. target_id .. " preserves selection and does not clear highlight")
    end
    resetState()
    close_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, nil)
    captured_popups[1].next_callback()
    T.check(#clear_calls == 0 and hl_clears == 0 and close_plugin.selection_snapshot ~= nil,
        "Wikipedia Prev/Next preserves selection and does not clear highlight")

    -- 5. Session-ending actions (Vocab, Settings, Search, standalone History) clear highlight (#0036)
    close_plugin.openVocabBuilder = function() return true end
    close_plugin.onFloatDictOpenMenu = function() return true end
    close_plugin.showSearchDialog = function() return true end
    close_plugin.showLookupHistory = function() return true end
    for _, action_id in ipairs({ C.ACTION_OPEN_VOCAB, C.ACTION_SETTINGS, C.ACTION_SEARCH_BOOK, C.ACTION_LOOKUP_HISTORY }) do
        resetState()
        close_plugin.getContextVisibleActions = function() return { { id = action_id } } end
        close_plugin:showFloatingWikipedia(nil, "bollitore", multi, nil, nil)
        local btn
        for _, a in ipairs(captured_popups[1].actions or {}) do
            if a.id == action_id then btn = a end
        end
        T.check(btn ~= nil, "Wikipedia exposes " .. action_id .. " for highlight cleanup test")
        btn.callback()
        T.check(#clear_calls == 1 and hl_clears == 1 and close_plugin.selection_snapshot == nil,
            "Wikipedia " .. action_id .. " clears highlight via CardRenderer.clearSession")
    end
    close_plugin.getContextVisibleActions = nil
end

-- Opening Floating Wikipedia closes any lingering ReaderHighlight selection dialog
do
    local closed_widgets = {}
    local orig_close = uimanager_stub.close
    uimanager_stub.close = function(self, w)
        table.insert(closed_widgets, w)
        return orig_close(self, w)
    end
    local hl_dialog = { tag = "selection_menu", closed = false }
    hl_dialog.onCloseWidget = function(self) self.closed = true end
    local hl = { highlight_dialog = hl_dialog }
    local hl_plugin = setmetatable({
        ui = { dictionary = {}, wikipedia = plugin.ui.wikipedia, highlight = hl },
    }, { __index = plugin })
    FW.attach(hl_plugin)
    captured_popups = {}
    hl_plugin:showFloatingWikipedia(nil, "Rome", multi, nil, nil)
    T.check(hl.highlight_dialog == nil, "showFloatingWikipedia clears active highlight_dialog reference")
    T.check(hl_dialog.closed == true, "showFloatingWikipedia closes open highlight_dialog via UIManager:close")
    local closed_hl_dialog = false
    for _, w in ipairs(closed_widgets) do
        if w == hl_dialog then closed_hl_dialog = true end
    end
    T.check(closed_hl_dialog, "UIManager:close called with active highlight_dialog")
    uimanager_stub.close = orig_close
end

-- Separate Wikipedia max card height (inherits Dictionary by default, optional custom %)
do
    local shown_spins = {}
    local prev_spin = package.loaded["ui/widget/spinwidget"]
    package.loaded["ui/widget/spinwidget"] = {
        new = function(_, o)
            o._is_spin = true
            return o
        end,
    }
    local orig_show = uimanager_stub.show
    uimanager_stub.show = function(self, w)
        if w and w._is_spin then
            table.insert(shown_spins, w)
            return
        end
        return orig_show(self, w)
    end

    local dict_ratio = 0.34
    local fixed_flag = false
    local h_plugin = setmetatable({
        ui = { dictionary = {}, wikipedia = plugin.ui.wikipedia },
        getCardHeightRatio = function() return dict_ratio end,
        isCardHeightFixed = function() return fixed_flag end,
    }, { __index = plugin })
    FW.attach(h_plugin)

    -- Default: no override, inherits Dictionary ratio
    h_plugin:setWikipediaCardHeightRatio(nil)
    T.check(h_plugin:getWikipediaCardHeightOverride() == nil, "Wikipedia card height override defaults to nil")
    T.check(h_plugin:getWikipediaCardHeightRatio() == 0.34, "Wikipedia card height inherits Dictionary height (34%)")
    local wm = h_plugin:genWikipediaMenu()
    T.check(wm[5].text_func() == "Max card height: Same as Dictionary",
        "Wikipedia menu shows 'Max card height: Same as Dictionary' when auto-fit and unset")
    fixed_flag = true
    T.check(wm[5].text_func() == "Card height: Same as Dictionary",
        "Wikipedia menu switches to 'Card height: Same as Dictionary' when Fixed height is ON")
    fixed_flag = false

    -- Custom height override via SpinWidget
    local sub = wm[5].sub_item_table_func()
    T.check(#sub == 2 and sub[1].checked_func() == true and sub[2].checked_func() == false,
        "Wikipedia height submenu checks Same as Dictionary by default")
    T.check(sub[2].text_func() == "Custom…", "Custom option shows 'Custom…' before an override is set")

    local tm_updates = 0
    sub[2].callback({ updateItems = function() tm_updates = tm_updates + 1 end })
    T.check(#shown_spins == 1 and shown_spins[1].value == 75
        and shown_spins[1].ok_always_enabled == true
        and shown_spins[1].title_text == "Wikipedia max card height",
        "SpinWidget opens seeded at 75% with ok_always_enabled=true and Wikipedia max card height title")
    shown_spins[1].callback({ value = 75 })
    T.check(tm_updates == 1, "SpinWidget callback refreshes TouchMenu")
    T.check(h_plugin:getWikipediaCardHeightOverride() == 0.75, "Wikipedia card height override saved as 0.75")
    T.check(h_plugin:getWikipediaCardHeightRatio() == 0.75, "Wikipedia card height ratio uses 0.75 override")
    T.check(dict_ratio == 0.34, "Dictionary card height stays untouched at 34%")
    T.check(wm[5].text_func() == "Max card height: 75 % (auto-fit)",
        "Wikipedia menu reflects 75% auto-fit override")
    T.check(sub[1].checked_func() == false and sub[2].checked_func() == true
        and sub[2].text_func() == "Custom (75 %)…",
        "Submenu radio updates to Custom (75 %)…")

    -- Clamping out-of-range values
    h_plugin:setWikipediaCardHeightRatio(0.05)
    T.check(h_plugin:getWikipediaCardHeightRatio() == C.CARD_HEIGHT_RATIO_MIN, "Wikipedia height clamps lower bound")
    h_plugin:setWikipediaCardHeightRatio(1.50)
    T.check(h_plugin:getWikipediaCardHeightRatio() == C.CARD_HEIGHT_RATIO_MAX, "Wikipedia height clamps upper bound")
    h_plugin:setWikipediaCardHeightRatio(0.75)

    -- buildPopup passes Wikipedia's card_height_ratio (0.75) instead of Dictionary's (0.34)
    -- and applies prose typography (justify respecting dict_justify + paragraph spacing/indent).
    captured_popups = {}
    h_plugin:showFloatingWikipedia(nil, "Rome", multi, nil, nil)
    T.check(captured_popups[1] and captured_popups[1].card_height_ratio == 0.75,
        "showFloatingWikipedia passes Wikipedia card_height_ratio (0.75) to CardRenderer.createPopup")
    T.check(captured_popups[1] and type(captured_popups[1].html_body) == "string"
        and captured_popups[1].html_body:find("floatingdictionary-wiki-body", 1, true) ~= nil
        and type(captured_popups[1].css) == "string"
        and captured_popups[1].css:find("text-align: justify;", 1, true) ~= nil
        and captured_popups[1].css:find("margin: 0 0 0.5em 0;", 1, true) ~= nil
        and captured_popups[1].css:find("text-indent: 1.2em;", 1, true) ~= nil,
        "Wikipedia card applies justify (when dict_justify enabled) + paragraph spacing and indentation")

    G_reader_settings:saveSetting("dict_justify", false)
    captured_popups = {}
    h_plugin:showFloatingWikipedia(nil, "Rome", multi, nil, nil)
    T.check(captured_popups[1] and type(captured_popups[1].css) == "string"
        and captured_popups[1].css:find("text-align: justify;", 1, true) == nil
        and captured_popups[1].css:find("text-indent: 1.2em;", 1, true) ~= nil,
        "Wikipedia card respects dict_justify=false while keeping paragraph spacing and indentation")
    G_reader_settings:saveSetting("dict_justify", nil)

    -- Reset back to Same as Dictionary
    sub[1].callback()
    T.check(h_plugin:getWikipediaCardHeightOverride() == nil
        and h_plugin:getWikipediaCardHeightRatio() == 0.34,
        "Same as Dictionary clears override and restores Dictionary height")

    uimanager_stub.show = orig_show
    package.loaded["ui/widget/spinwidget"] = prev_spin
end

-- 11. Dedicated ACTION_WIKI_LANG button, language switcher & Configure languages dialog
do
    local prev_bd = package.loaded["ui/widget/buttondialog"]
    local prev_id = package.loaded["ui/widget/inputdialog"]
    local shown_dialogs = {}
    local shown_inputs = {}
    local closed_widgets = {}
    local notify_msgs = {}
    package.loaded["ui/widget/buttondialog"] = {
        new = function(_, o)
            shown_dialogs[#shown_dialogs + 1] = o
            return o
        end,
    }
    package.loaded["ui/widget/inputdialog"] = {
        new = function(_, o)
            o._text = o.input or ""
            o.getInputText = function(self) return self._text end
            o.onShowKeyboard = function(self) self._kbd_shown = true end
            shown_inputs[#shown_inputs + 1] = o
            return o
        end,
    }
    local orig_show = uimanager_stub.show
    local orig_close = uimanager_stub.close
    uimanager_stub.show = function(_, w)
        if w and w._is_popup then
            captured_popups[#captured_popups + 1] = w
        end
    end
    uimanager_stub.close = function(_, w)
        closed_widgets[#closed_widgets + 1] = w
        return orig_close(_, w)
    end

    G_reader_settings:saveSetting("wikipedia_languages", { "en_US", "it_IT", "C", "de", "ENG" })
    local single_en = {
        { word = "London Underground", dict = "Wikipedia", definition = "Rapid transit system.", lang = "en" },
    }
    local wiki_events = {}
    local lang_plugin = setmetatable({
        ui = {
            dictionary = plugin.ui.dictionary,
            wikipedia = plugin.ui.wikipedia,
            highlight = plugin.ui.highlight,
            handleEvent = function(_, ev)
                wiki_events[#wiki_events + 1] = ev
                return true
            end,
        },
        notify = function(_, msg)
            notify_msgs[#notify_msgs + 1] = msg
        end,
        getPopupStyle = function() return C.POPUP_STYLE_KINDLE end,
    }, { __index = plugin })
    FW.attach(lang_plugin)

    local function findTabById(tabs, id)
        for _, t in ipairs(tabs or {}) do
            if t.id == id then return t end
        end
        return nil
    end

    captured_popups = {}
    lang_plugin:showFloatingWikipedia(nil, "London", single_en, { { x = 10, y = 20, w = 50, h = 20 } }, nil)
    local p_en = captured_popups[#captured_popups]
    T.check(p_en and p_en.open_results_menu_callback == nil,
        "single-article Wikipedia popup keeps bottom-left results menu disabled (languages live in dedicated button)")
    local lang_tab = findTabById(p_en and p_en.kindle_tabs, C.ACTION_WIKI_LANG)
    T.check(lang_tab ~= nil and type(lang_tab.callback) == "function",
        "Kindle Wikipedia card exposes dedicated ACTION_WIKI_LANG tab")

    -- Tap ACTION_WIKI_LANG -> opens clean language-only ButtonDialog with Configure languages...
    lang_tab.callback()
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons == 2 and #shown_dialogs[1].buttons[1] == 3,
        "language dialog normalizes en_US/it_IT/ENG, drops C, shows 3 language buttons + Configure row")
    local lang_row = shown_dialogs[1].buttons[1]
    T.check(lang_row[1].text == "\xE2\x9C\x93 EN" and lang_row[1].font_bold == true
        and lang_row[2].text == "IT" and lang_row[3].text == "DE",
        "language dialog marks active language bold with checkmark and normalizes IT/DE")
    T.check(shown_dialogs[1].buttons[2][1].text == "Configure languages…",
        "language dialog appends Configure languages… action")

    lang_row[2].callback()
    T.check(#wiki_events == 1 and wiki_events[1].name == "LookupWikipedia"
        and wiki_events[1].args[1] == "London"
        and wiki_events[1].args[2] == false
        and wiki_events[1].args[4] == false
        and wiki_events[1].args[5] == "it",
        "tapping IT fires LookupWikipedia with original word ('London'), is_sane=false, get_fullpage=false, normalized lang 'it'")
    T.check(lang_plugin._pending_bridge_ctx ~= nil,
        "switching Wikipedia language preserves bridge context for Dict pivot return")

    -- KOReader v2026.03+ PR #14791 path: ReaderWikipedia:getWikiLanguages() & setLastSelectedLanguage()
    -- plus verify Wikipedia EN bottom-left results menu only lists article rows (no duplicate lang row)
    G_reader_settings:saveSetting("wikipedia_languages", nil)
    local last_selected_lang = nil
    local modern_wiki = {
        getWikiLanguages = function()
            return { "en", "it", "fr" }, "en"
        end,
        setLastSelectedLanguage = function(_, lang)
            last_selected_lang = lang
        end,
    }
    shown_dialogs = {}
    wiki_events = {}
    captured_popups = {}
    local no_lang_field_en = {
        { word = "Signs and symptoms", dict = "Wikipedia EN", definition = "Medical indication." },
        { word = "Asthma", dict = "Wikipedia EN", definition = "Airway condition." },
    }
    lang_plugin:showFloatingWikipedia(modern_wiki, "symptom", no_lang_field_en, { { x = 10, y = 20, w = 50, h = 20 } }, nil)
    local p_modern = captured_popups[#captured_popups]
    T.check(p_modern and type(p_modern.open_results_menu_callback) == "function",
        "multi-result Wikipedia popup keeps bottom-left results menu enabled")
    p_modern.open_results_menu_callback()
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons == 2
        and shown_dialogs[1].buttons[1][1].text == "Signs and symptoms",
        "bottom-left Wikipedia EN results menu lists only article results (no language row duplication)")

    shown_dialogs = {}
    local modern_lang_tab = findTabById(p_modern.kindle_tabs, C.ACTION_WIKI_LANG)
    modern_lang_tab.callback()
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons == 2 and #shown_dialogs[1].buttons[1] == 3,
        "ACTION_WIKI_LANG reads modern ReaderWikipedia:getWikiLanguages() + Configure row")
    local modern_row = shown_dialogs[1].buttons[1]
    T.check(modern_row[1].text == "\xE2\x9C\x93 EN" and modern_row[1].font_bold == true
        and modern_row[2].text == "IT" and modern_row[3].text == "FR",
        "resolveResultLang infers 'en' from 'Wikipedia EN' and marks EN active")
    modern_row[3].callback()
    T.check(last_selected_lang == "fr",
        "switching Wikipedia language calls ReaderWikipedia:setLastSelectedLanguage('fr')")
    T.check(#wiki_events == 1 and wiki_events[1].name == "LookupWikipedia"
        and wiki_events[1].args[1] == "symptom" and wiki_events[1].args[5] == "fr",
        "modern language switcher dispatches LookupWikipedia for original word in 'fr'")

    -- Configure languages... flow: invalid rejected, valid saved + reopened, empty clears to default
    shown_dialogs = {}
    shown_inputs = {}
    notify_msgs = {}
    local legacy_wiki = { wiki_languages = { "en" } }
    captured_popups = {}
    lang_plugin:showFloatingWikipedia(legacy_wiki, "River", single_en, nil, nil)
    local p_cfg = captured_popups[#captured_popups]
    findTabById(p_cfg.kindle_tabs, C.ACTION_WIKI_LANG).callback()
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons == 2
        and shown_dialogs[1].buttons[1][1].text == "\xE2\x9C\x93 EN",
        "ACTION_WIKI_LANG works even when only 1 language is active so user can add more")
    shown_dialogs[1].buttons[2][1].callback() -- tap Configure languages...
    T.check(#shown_inputs == 1 and shown_inputs[1].input == "en" and shown_inputs[1]._kbd_shown == true,
        "Configure languages opens InputDialog prefilled with current languages and opens keyboard")

    -- Invalid input notifies and keeps existing setting untouched
    shown_inputs[1]._text = "C, 123"
    shown_inputs[1].buttons[1][2].callback()
    T.check(#notify_msgs == 1 and settings["wikipedia_languages"] == nil,
        "invalid language codes notify user without saving")

    -- Valid input normalizes, saves to wikipedia_languages, updates legacy wiki cache, reopens dialog
    shown_dialogs = {}
    shown_inputs[1]._text = "en_US, it, de, ENG"
    shown_inputs[1].buttons[1][2].callback()
    local saved_langs = settings["wikipedia_languages"]
    T.check(type(saved_langs) == "table" and #saved_langs == 3
        and saved_langs[1] == "en" and saved_langs[2] == "it" and saved_langs[3] == "de",
        "Configure languages normalizes & saves wikipedia_languages array to KOReader settings")
    T.check(#legacy_wiki.wiki_languages == 3 and legacy_wiki.wiki_languages[2] == "it",
        "Configure languages syncs ReaderWikipedia.wiki_languages in memory immediately")
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons[1] == 3
        and shown_dialogs[1].buttons[1][2].text == "IT",
        "Configure languages reopens language switcher immediately with updated languages")

    -- Empty input clears wikipedia_languages back to KOReader default
    shown_inputs = {}
    shown_dialogs[1].buttons[2][1].callback()
    shown_inputs[1]._text = "   "
    shown_inputs[1].buttons[1][2].callback()
    T.check(settings["wikipedia_languages"] == nil and #legacy_wiki.wiki_languages == 0,
        "empty Configure languages clears wikipedia_languages back to KOReader default")

    -- Classic/Kobo button bar also wires ACTION_WIKI_LANG with keep_open=true
    local classic_lang_plugin = setmetatable({
        getPopupStyle = function() return C.POPUP_STYLE_CLASSIC end,
    }, { __index = lang_plugin })
    FW.attach(classic_lang_plugin)
    captured_popups = {}
    classic_lang_plugin:showFloatingWikipedia(nil, "River", single_en, nil, nil)
    local found_classic_lang = false
    for _, act in ipairs(captured_popups[1].actions or {}) do
        if act.id == C.ACTION_WIKI_LANG and act.keep_open == true and type(act.callback) == "function" then
            found_classic_lang = true
        end
    end
    T.check(found_classic_lang,
        "Classic/Kobo Wikipedia card wires ACTION_WIKI_LANG action with keep_open=true")

    -- Boolean map setting format fallback ({ en = true, de = true })
    G_reader_settings:saveSetting("wikipedia_languages", { en = true, de = true })
    shown_dialogs = {}
    captured_popups = {}
    lang_plugin:showFloatingWikipedia(nil, "symptom", single_en, nil, nil)
    findTabById(captured_popups[#captured_popups].kindle_tabs, C.ACTION_WIKI_LANG).callback()
    T.check(#shown_dialogs == 1 and #shown_dialogs[1].buttons == 2 and #shown_dialogs[1].buttons[1] == 2,
        "boolean-map wikipedia_languages setting exposes both languages deterministically")

    G_reader_settings:saveSetting("wikipedia_languages", nil)
    uimanager_stub.show = orig_show
    uimanager_stub.close = orig_close
    package.loaded["ui/widget/buttondialog"] = prev_bd
    package.loaded["ui/widget/inputdialog"] = prev_id
end

-- Empty summary fallback (e.g. Heart on Italian Wikipedia where extract is "")
do
    captured_popups = {}
    translated_arg = nil
    plugin.ui.wikipedia:showDict("Heart", {
        {
            dict = "Wikipedia IT",
            word = "Heart",
            definition = "\n(articolo completo : 12 kB, = 12288 x la lunghezza di questa introduzione)",
            lang = "it",
        },
    })
    T.check(#captured_popups == 1, "Heart empty-intro summary opens floating card")
    T.check(
        T.contains(captured_popups[1].html_body, "No summary available. Open the full article to read it."),
        "empty-intro summary renders translated fallback inviting to open full article"
    )
    local translate_act
    for _, act in ipairs(captured_popups[1].actions or {}) do
        if act.id == C.ACTION_TRANSLATE then
            translate_act = act
            break
        end
    end
    T.check(translate_act ~= nil, "empty-intro summary keeps Translate action")
    translate_act.callback()
    T.check(translated_arg == "Heart", "Translate on empty-intro summary translates title, not fallback text")

    captured_popups = {}
    plugin.ui.wikipedia:showDict("Empty", {
        { dict = "Wikipedia EN", word = "Empty", definition = "(full article : 4 kB, = 4096 x this intro length)", lang = "en" },
    })
    T.check(
        T.contains(captured_popups[1].html_body, "No summary available. Open the full article to read it."),
        "standalone kB hint without leading newline also renders fallback"
    )
end

-- unpatch restores original
plugin:unpatchWikipedia()
T.check(plugin.ui.wikipedia.showDict == orig_wiki_showDict, "unpatchWikipedia restores original showDict")

T.finish("test_floating_wikipedia")
