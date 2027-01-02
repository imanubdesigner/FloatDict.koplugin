--[[--
Unit tests for modules/wiki_fullpage.lua (plugin glue; the widget itself is
replaced by a fake because it needs the real KOReader UI toolkit):
  - Full-screen articles toggle defaults ON, persists and flushes
  - patchWikipedia routes real full articles to showWikiFullpage
  - toggle OFF, Floating Wikipedia OFF and dummy (not found / failed) results stay native
  - language switch and lens search fire LookupWikipedia with the right arguments
  - windows stack; dict_close_callback fires once; session clears only when the stack empties
  - closeWikiFullpages closes every window
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local settings = {}
local flush_count = 0
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
    isTrue = function(_, k) return settings[k] == true end,
    flush = function() flush_count = flush_count + 1 end,
}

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
local shown, closed = {}, {}
package.loaded["ui/uimanager"] = {
    show = function(_, w) table.insert(shown, w) end,
    close = function(_, w) table.insert(closed, w) end,
    scheduleIn = function() end,
    unschedule = function() end,
    setDirty = function() end,
}
package.loaded["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end }
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}
package.loaded["ui/network/manager"] = { willRerunWhenOnline = function() return false end }
package.loaded["ui/font"] = { getFace = function() return { name = "cfont" } end }
package.loaded["ffi/blitbuffer"] = { COLOR_WHITE = 255, COLOR_BLACK = 0, COLOR_GRAY = 128, COLOR_LIGHT_GRAY = 200 }
package.loaded["ui/size"] = { border = { thin = 1 }, padding = { button = 4 } }
package.loaded["ui/translator"] = {}
package.loaded["ui/trapper"] = { wrap = function(_, fn) return fn() end }

local function requireLocal(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        if name == "modules/popup_widget" then
            package.loaded[key] = { new = function(_, o) return o end }
        else
            package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
        end
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = requireLocal

local FW = requireLocal("modules/floating_wikipedia")
local WF = requireLocal("modules/wiki_fullpage")

local fake_widgets = {}
WF.newWidget = function(opts)
    local w = { opts = opts }
    function w:onClose(no_clear)
        if self._closed then return true end
        self._closed = true
        opts.on_close(self, no_clear)
        return true
    end
    table.insert(fake_widgets, w)
    return w
end

local events = {}
local native_calls = {}
local dismiss_calls = {}
local session_cleared = 0
local plugin = {
    ui = {
        dictionary = {},
        highlight = {},
        wikipedia = {
            showDict = function(_, word, results) table.insert(native_calls, { word = word, results = results }) end,
            dismissLookupInfo = function(self)
                table.insert(dismiss_calls, {
                    no_refresh = self.lookup_progress_msg and self.lookup_progress_msg.no_refresh_on_close,
                })
                self.lookup_progress_msg = nil
            end,
        },
        handleEvent = function(_, ev) table.insert(events, ev) end,
    },
    scheduleClearOriginalHighlight = function() session_cleared = session_cleared + 1 end,
}
FW.attach(plugin)
WF.attach(plugin)

local function article(overrides)
    local r = { dict = "Wikipedia EN", word = "Rome", definition = "Long text", is_wiki_fullpage = true,
        lang = "en", rtl_lang = false, lang_links = { { lang = "it", ["*"] = "Roma" } } }
    for k, v in pairs(overrides or {}) do r[k] = v end
    if overrides and overrides.dummy then r.rtl_lang = nil end
    return { r }
end

T.case("toggle defaults ON, persists and flushes", function()
    T.eq(plugin:isWikipediaFullpageEnabled(), true, "default ON")
    plugin:setWikipediaFullpageEnabled(false)
    T.eq(plugin:isWikipediaFullpageEnabled(), false, "OFF after set")
    T.check(flush_count > 0, "flushed")
    plugin:setWikipediaFullpageEnabled(true)
    T.eq(plugin:isWikipediaFullpageEnabled(), true, "ON after set")
end)

plugin:patchWikipedia()

T.case("real full article opens the full-screen widget and dismisses lookup info", function()
    local closed_cb = 0
    dismiss_calls = {}
    plugin.ui.wikipedia.lookup_progress_msg = { text = "Retrieving Wikipedia IT article" }
    plugin.ui.wikipedia:showDict("Rome", article(), { { x = 1 } }, nil, function() closed_cb = closed_cb + 1 end)
    T.eq(#native_calls, 0, "native window not used")
    T.eq(#dismiss_calls, 1, "dismissLookupInfo called for full-screen article")
    T.eq(dismiss_calls[1].no_refresh, true, "no_refresh_on_close set before dismissing lookup progress")
    T.eq(plugin.ui.wikipedia.lookup_progress_msg, nil, "lookup_progress_msg cleared")
    T.eq(#fake_widgets, 1, "one widget created")
    T.eq(fake_widgets[1].opts.result.word, "Rome", "result passed to widget")
    T.eq(shown[#shown], fake_widgets[1], "widget shown")
    fake_widgets[1]:onClose()
    T.eq(closed_cb, 1, "dict_close_callback fired on close")
    T.eq(session_cleared, 1, "session cleared when last window closes")
    fake_widgets[1]:onClose()
    T.eq(closed_cb, 1, "close is idempotent")
end)

T.case("native fallbacks", function()
    local n = #native_calls
    local d = #dismiss_calls
    plugin:setWikipediaFullpageEnabled(false)
    plugin.ui.wikipedia.lookup_progress_msg = { text = "Retrieving" }
    plugin.ui.wikipedia:showDict("Rome", article())
    T.eq(#native_calls, n + 1, "toggle OFF stays native")
    T.eq(#dismiss_calls, d, "native fallback leaves dismissLookupInfo to original showDict")
    plugin.ui.wikipedia.lookup_progress_msg = nil
    plugin:setWikipediaFullpageEnabled(true)
    plugin.ui.wikipedia:showDict("Rome", article({ rtl_lang = false, lang_links = nil, definition = "x" }))
    T.eq(#native_calls, n + 1, "real article without lang_links still custom")
    T.eq(#dismiss_calls, d + 1, "custom fullpage without lang_links still dismisses lookup info")
    plugin.ui.wikipedia:showDict("Rome", article({ dummy = true }))
    T.eq(#native_calls, n + 2, "dummy result (rtl_lang nil) stays native")
    T.eq(#dismiss_calls, d + 1, "dummy result leaves dismissLookupInfo to original showDict")
    plugin:setFloatingWikipediaEnabled(false)
    plugin.ui.wikipedia:showDict("Rome", article())
    T.eq(#native_calls, n + 3, "Floating Wikipedia OFF stays native")
    plugin:setFloatingWikipediaEnabled(true)
end)

T.case("language switch and lens search fire LookupWikipedia", function()
    events = {}
    local before = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article(), { { x = 1 } })
    local w = fake_widgets[before + 1]
    w.opts.on_language("it", "Roma")
    local ev = events[#events]
    T.eq(ev.name, "LookupWikipedia", "event name")
    T.eq(ev.args[1], "Roma", "page title")
    T.eq(ev.args[2], true, "is_sane")
    T.eq(ev.args[4], true, "get_fullpage")
    T.eq(ev.args[5], "it", "forced lang")
    w.opts.on_search("Tiber")
    ev = events[#events]
    T.eq(ev.args[1], "Tiber", "search query")
    T.eq(ev.args[2], false, "search is not sane")
    T.eq(ev.args[4], false, "search is summary lookup")
    T.eq(ev.args[5], "en", "search keeps article language")
    w:onClose()
end)

T.case("windows stack; callback once; session clears only when empty", function()
    plugin:closeWikiFullpages()
    local cleared_before = session_cleared
    local cb = 0
    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article(), nil, nil, function() cb = cb + 1 end)
    plugin.ui.wikipedia:showDict("Roma", article({ word = "Roma", lang = "it" }))
    T.eq(#plugin._wiki_fullpages, 2, "two windows stacked")
    fake_widgets[base + 2]:onClose()
    T.eq(#plugin._wiki_fullpages, 1, "top removed")
    T.eq(session_cleared, cleared_before, "session kept while a window remains")
    T.eq(cb, 0, "root callback not fired by top window")
    fake_widgets[base + 1]:onClose()
    T.eq(cb, 1, "root callback fired once")
    T.eq(session_cleared, cleared_before + 1, "session cleared once stack empty")
end)

T.case("selection routing: word short=Dictionary long=Wikipedia, phrase inverse", function()
    T.eq(WF.selectionGoesToDictionary("fiume", false), true, "word short -> Dictionary")
    T.eq(WF.selectionGoesToDictionary("fiume", true), false, "word long -> Wikipedia")
    T.eq(WF.selectionGoesToDictionary("il fiume Tevere", false), false, "phrase short -> Wikipedia")
    T.eq(WF.selectionGoesToDictionary("il fiume Tevere", true), true, "phrase long -> Dictionary")
    T.eq(WF.selectionGoesToDictionary("  fiume ", false), true, "padding ignored")
end)

T.case("text selection fires Wikipedia on short hold and Dictionary on long hold", function()
    plugin:closeWikiFullpages()
    events = {}
    local cleared_before = session_cleared
    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article({ lang = "it" }), { { x = 1 } })
    local w = fake_widgets[base + 1]
    T.check(type(w.opts.on_select) == "function", "on_select wired")

    local highlight_cleared = 0
    local clear_cb = function() highlight_cleared = highlight_cleared + 1 end

    -- Short hold (< 3s): same domain (Wikipedia summary in article language)
    w.opts.on_select("Tevere", false, clear_cb)
    local ev = events[#events]
    T.eq(ev.name, "LookupWikipedia", "short hold fires LookupWikipedia")
    T.eq(ev.args[1], "Tevere", "selected text passed")
    T.eq(ev.args[2], nil, "is_sane nil so ReaderWikipedia cleans selection")
    T.eq(ev.args[4], false, "short hold opens summary card")
    T.eq(ev.args[5], "it", "short hold keeps article language")
    T.eq(ev.args[6], clear_cb, "dict_close_callback clears selection highlight")

    -- Long hold (>= 3s): switch domain (Dictionary lookup)
    w.opts.on_select("fiume", true, clear_cb)
    ev = events[#events]
    T.eq(ev.name, "LookupWord", "long hold fires LookupWord")
    T.eq(ev.args[1], "fiume", "selected text passed to dictionary")
    T.eq(ev.args[6], clear_cb, "dictionary dict_close_callback clears selection highlight")

    -- Closing a nested summary/translate card while full-wiki is open keeps book session intact
    local CardRenderer = requireLocal("modules/card_renderer")
    CardRenderer.clearSession(plugin, plugin.ui.dictionary, plugin.ui.highlight)
    T.eq(session_cleared, cleared_before, "CardRenderer.clearSession skipped while full-wiki is open")
    ev.args[6]()
    T.eq(highlight_cleared, 1, "closing child popup invokes clear_cb")

    -- Closing the full-wiki article itself clears the root book session
    w:onClose()
    T.eq(session_cleared, cleared_before + 1, "closing last full-wiki clears root session")
end)

T.case("closeWikiFullpages closes every window", function()
    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("A", article({ word = "A" }))
    plugin.ui.wikipedia:showDict("B", article({ word = "B" }))
    plugin:closeWikiFullpages()
    T.eq(#plugin._wiki_fullpages, 0, "stack empty")
    T.check(fake_widgets[base + 1]._closed and fake_widgets[base + 2]._closed, "all closed")
end)

T.case("full-screen style and corners settings are independent and Kindle stays square", function()
    local C = requireLocal("modules/constants")
    local Styles = requireLocal("modules/styles")
    T.eq(plugin:getWikipediaFullpageStyle(), C.POPUP_STYLE_KOBO, "default full-screen style is Kobo")
    T.eq(plugin:getWikipediaFullpageCorners(), C.POPUP_CORNERS_SQUARE, "default full-screen corners are Square")

    plugin:setWikipediaFullpageStyle(C.POPUP_STYLE_CLASSIC)
    T.eq(plugin:getWikipediaFullpageStyle(), C.POPUP_STYLE_CLASSIC, "persists Classic style")
    T.eq(settings[C.SETTING_POPUP_STYLE], nil, "dictionary popup style untouched")

    plugin:setWikipediaFullpageStyle("invalid_style")
    T.eq(plugin:getWikipediaFullpageStyle(), C.POPUP_STYLE_KOBO, "invalid style falls back to Kobo")

    plugin:setWikipediaFullpageCorners(C.POPUP_CORNERS_ROUNDED)
    T.eq(plugin:getWikipediaFullpageCorners(), C.POPUP_CORNERS_ROUNDED, "persists Rounded corners")
    T.eq(settings[C.SETTING_POPUP_CORNERS], nil, "dictionary corners untouched")

    local menu = plugin:genWikipediaMenu()
    T.eq(menu[7].text_func(), "Full-screen style: Kobo", "style menu label reflects Kobo")
    T.eq(menu[8].text_func(), "Full-screen corners: Rounded", "corners menu label reflects Rounded")
    T.eq(menu[8].enabled_func(), true, "corners menu enabled for Kobo")

    plugin:setWikipediaFullpageStyle(C.POPUP_STYLE_KINDLE)
    T.eq(menu[8].text_func(), "Full-screen corners: Square (Kindle)", "Kindle indicates Square only in menu")
    T.eq(menu[8].enabled_func(), false, "corners menu disabled for Kindle")
    T.eq(Styles.resolveCardRadius(C.POPUP_STYLE_KINDLE, C.POPUP_CORNERS_ROUNDED), 0, "Kindle radius stays 0")

    plugin:setWikipediaFullpageStyle(C.POPUP_STYLE_KOBO)
    plugin:setWikipediaFullpageCorners(C.POPUP_CORNERS_SQUARE)
    T.eq(Styles.resolveCardRadius(C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_SQUARE), 0, "Kobo square radius is 0")
    T.check(Styles.resolveCardRadius(C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_ROUNDED) > 0, "Kobo rounded radius > 0")
end)

T.case("frame geometry fits strictly inside 1236x1648 screen and menu corner choice applies on reopen", function()
    local C = requireLocal("modules/constants")
    local sw, sh = 1236, 1648

    -- Square: full screen, radius 0, no margin, no border
    local g_sq = WF.computeFrameGeometry(sw, sh, C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_SQUARE, 3)
    T.eq(g_sq.is_rounded, false, "square is_rounded false")
    T.eq(g_sq.radius, 0, "square radius 0")
    T.eq(g_sq.bordersize, 0, "square bordersize 0")
    T.eq(g_sq.side_margin, 0, "square side_margin 0")
    T.eq(g_sq.vert_margin, 0, "square vert_margin 0")
    T.eq(g_sq.card_w, sw, "square card_w equals screen width")
    T.eq(g_sq.card_h, sh, "square card_h equals screen height")
    T.eq(g_sq.inner_w, sw, "square inner_w equals screen width")
    T.eq(g_sq.inner_h, sh, "square inner_h equals screen height")

    -- Rounded: equal margins on all 4 sides, card strictly inside screen
    local g_rd = WF.computeFrameGeometry(sw, sh, C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_ROUNDED, 2)
    T.eq(g_rd.is_rounded, true, "rounded is_rounded true")
    T.check(g_rd.radius > 0, "rounded radius > 0")
    T.eq(g_rd.bordersize, 2, "rounded preserves configured border thickness")
    T.check(g_rd.side_margin > 0, "rounded has outer margin")
    T.eq(g_rd.side_margin, g_rd.vert_margin, "rounded margin equal on all 4 sides")
    T.eq(g_rd.card_w + 2 * g_rd.side_margin, sw, "left + card_w + right == sw")
    T.eq(g_rd.card_h + 2 * g_rd.vert_margin, sh, "top + card_h + bottom == sh")
    T.eq(g_rd.inner_w + 2 * g_rd.bordersize, g_rd.card_w, "inner_w + 2*border == card_w")
    T.eq(g_rd.inner_h + 2 * g_rd.bordersize, g_rd.card_h, "inner_h + 2*border == card_h")
    T.check(g_rd.side_margin + g_rd.card_w <= sw, "right edge inside screen")
    T.check(g_rd.vert_margin + g_rd.card_h <= sh, "bottom edge inside screen")

    -- Kindle stays square even when Rounded is configured
    local g_kd = WF.computeFrameGeometry(sw, sh, C.POPUP_STYLE_KINDLE, C.POPUP_CORNERS_ROUNDED, 2)
    T.eq(g_kd.is_rounded, false, "Kindle forces square")
    T.eq(g_kd.radius, 0, "Kindle radius 0")
    T.eq(g_kd.bordersize, 0, "Kindle bordersize 0")
    T.eq(g_kd.card_w, sw, "Kindle full width")
    T.eq(g_kd.card_h, sh, "Kindle full height")

    -- Menu callbacks persist and apply when reopening articles
    plugin:setWikipediaFullpageStyle(C.POPUP_STYLE_KOBO)
    local menu = plugin:genWikipediaMenu()
    local corners_sub = menu[8].sub_item_table
    corners_sub[2].callback() -- Rounded
    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article())
    T.eq(fake_widgets[base + 1].opts.corner_mode, C.POPUP_CORNERS_ROUNDED, "reopen applies Rounded from menu")
    fake_widgets[base + 1]:onClose()

    corners_sub[1].callback() -- Square
    plugin.ui.wikipedia:showDict("Rome", article())
    T.eq(fake_widgets[base + 2].opts.corner_mode, C.POPUP_CORNERS_SQUARE, "reopen applies Square from menu")
    fake_widgets[base + 2]:onClose()
end)

T.case("extractArticleIntro returns only lead paragraph or title fallback", function()
    T.eq(WF.extractArticleIntro("First intro paragraph.\n\n== History ==\n\nLong body text.", "Rome"),
        "First intro paragraph.", "keeps only first paragraph")
    T.eq(WF.extractArticleIntro("== Lead ==\n\nActual intro.\n\nSecond paragraph.", "Rome"),
        "Actual intro.", "skips MediaWiki heading lines")
    T.eq(WF.extractArticleIntro("", "Rome"), "Rome", "empty body falls back to title")
    T.eq(WF.extractArticleIntro("   \n\n  ", "Rome"), "Rome", "whitespace body falls back to title")

    local long_intro = string.rep("Roma è una città storica. ", 80)
    local trimmed = WF.extractArticleIntro(long_intro .. "\n\nMore sections.", "Roma")
    T.check(#trimmed <= 1000, "intro capped to safe length")
    T.check(trimmed:sub(-1) == "." or trimmed:sub(-3) == "\xE2\x80\xA6", "cuts cleanly on sentence or word boundary")
end)

T.case("wrapButtonWidths packs rows without overflowing max_w", function()
    local rows = WF.wrapButtonWidths({ 80, 80, 80, 80, 80, 80 }, 260, 10)
    T.eq(#rows, 2, "6x80 with gap 10 into 260 wraps into 2 rows of 3")
    T.eq(#rows[1], 3, "row 1 has 3 items (80+10+80+10+80=260)")
    T.eq(#rows[2], 3, "row 2 has 3 items")

    local single_wide = WF.wrapButtonWidths({ 50, 400, 50 }, 260, 10)
    T.eq(#single_wide, 3, "oversized single button isolated on its own row")
end)

T.case("Classic justify width distribution, frame geometry and uppercase source helper", function()
    local C = requireLocal("modules/constants")
    -- Normal justified row: fills exact total_w including vertical dividers
    local widths, fits = WF.distributeJustifyWidths({ 80, 100, 70 }, 600, 2)
    T.eq(fits, true, "row fits without truncation")
    T.eq(#widths, 3, "3 widths returned")
    T.check(widths[1] >= 80 and widths[2] >= 100 and widths[3] >= 70, "each slot >= min_w")
    T.eq(widths[1] + widths[2] + widths[3] + 2 * 2, 600, "exact full-width sum including dividers")

    -- Single button fills entire width with zero dividers
    local single_w, single_fits = WF.distributeJustifyWidths({ 90 }, 600, 2)
    T.eq(single_fits, true, "single button fits")
    T.eq(single_w[1], 600, "single button spans full inner_w")

    -- Oversized single button clamps cleanly to total_w with fits=false
    local clamped_w, clamped_fits = WF.distributeJustifyWidths({ 800 }, 600, 2)
    T.eq(clamped_fits, false, "oversized button marks truncation needed")
    T.eq(clamped_w[1], 600, "oversized button clamped to total_w")

    -- Classic frame geometry: Square vs Rounded at 1236x1648
    local g_sq = WF.computeFrameGeometry(1236, 1648, C.POPUP_STYLE_CLASSIC, C.POPUP_CORNERS_SQUARE, 2)
    T.eq(g_sq.is_rounded, false, "Classic Square is_rounded false")
    T.eq(g_sq.radius, 0, "Classic Square radius 0")
    T.eq(g_sq.bordersize, 0, "Classic Square bordersize 0")
    T.eq(g_sq.card_w, 1236, "Classic Square full width")
    T.eq(g_sq.card_h, 1648, "Classic Square full height")

    local g_rd = WF.computeFrameGeometry(1236, 1648, C.POPUP_STYLE_CLASSIC, C.POPUP_CORNERS_ROUNDED, 2)
    T.eq(g_rd.is_rounded, true, "Classic Rounded is_rounded true")
    T.check(g_rd.radius > 0, "Classic Rounded radius > 0")
    T.eq(g_rd.bordersize, 2, "Classic Rounded border preserved")
    T.eq(g_rd.side_margin, g_rd.vert_margin, "Classic Rounded equal margin on all 4 sides")
    T.eq(g_rd.card_w + 2 * g_rd.side_margin, 1236, "Classic Rounded width inside screen")
    T.eq(g_rd.card_h + 2 * g_rd.vert_margin, 1648, "Classic Rounded height inside screen")

    -- Uppercase source helper
    T.eq(WF.toUpperUtf8("Wikipedia IT"), "WIKIPEDIA IT", "ASCII uppercase")
    T.eq(WF.toUpperUtf8(""), "", "empty string safe")
end)

T.case("Kobo Compact single-row packing decision and Square/Rounded frame geometry", function()
    local C = requireLocal("modules/constants")
    -- Short title + compact buttons fit on one row with full gap
    local fits1, gap1 = WF.shouldPackCompactHeaderSingleRow(120, 200, 3, 500, 8, 6)
    T.eq(fits1, true, "short title + 4 buttons fit on 1 row")
    T.eq(gap1, 6, "keeps full compact gap when room allows")

    -- Tight fit compresses gap down to min_gap instead of wrapping prematurely
    local fits2, gap2 = WF.shouldPackCompactHeaderSingleRow(120, 360, 3, 500, 8, 6)
    T.eq(fits2, true, "tight row fits after compressing gap")
    T.check(gap2 >= 4 and gap2 <= 6, "compressed gap stays within [min_gap, button_gap]")

    -- Many/wide buttons wrap to Row 2+ instead of crushing the title
    local fits3 = WF.shouldPackCompactHeaderSingleRow(160, 480, 9, 500, 8, 6)
    T.eq(fits3, false, "wide button set wraps below title")

    -- Full title that does not fit beside buttons + EPUB wraps buttons below instead of truncating
    local fits4 = WF.shouldPackCompactHeaderSingleRow(360, 110, 1, 450, 8, 6)
    T.eq(fits4, false, "title wider than remaining slot wraps buttons + EPUB below instead of truncating")

    -- Very long title even with EPUB only also wraps EPUB below so title gets maximum Row-1 width
    local fits5 = WF.shouldPackCompactHeaderSingleRow(900, 110, 1, 450, 8, 6)
    T.eq(fits5, false, "very long title wraps EPUB below instead of sharing Row 1")

    -- Full title that fits intact beside EPUB stays on single Row 1 with zero truncation
    local fits6, gap6 = WF.shouldPackCompactHeaderSingleRow(320, 110, 1, 450, 8, 6)
    T.eq(fits6, true, "full title + EPUB stays on single Row 1 when whole title fits")
    T.eq(gap6, 6, "keeps full gap when whole title + EPUB fit")
    local word_slot_w = 450 - 110 - gap6 - 8
    T.check(word_slot_w >= 320, "Row-1 slot holds the entire untruncated title")

    -- Kobo Compact frame geometry: Square vs Rounded at 1236x1648
    local g_sq = WF.computeFrameGeometry(1236, 1648, C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_CORNERS_SQUARE, 2)
    T.eq(g_sq.is_rounded, false, "Kobo Compact Square is_rounded false")
    T.eq(g_sq.radius, 0, "Kobo Compact Square radius 0")
    T.eq(g_sq.bordersize, 0, "Kobo Compact Square bordersize 0")
    T.eq(g_sq.card_w, 1236, "Kobo Compact Square full width")
    T.eq(g_sq.card_h, 1648, "Kobo Compact Square full height")

    local g_rd = WF.computeFrameGeometry(1236, 1648, C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_CORNERS_ROUNDED, 2)
    T.eq(g_rd.is_rounded, true, "Kobo Compact Rounded is_rounded true")
    T.check(g_rd.radius > 0, "Kobo Compact Rounded radius > 0")
    T.eq(g_rd.bordersize, 2, "Kobo Compact Rounded border preserved")
    T.eq(g_rd.side_margin, g_rd.vert_margin, "Kobo Compact Rounded equal margin on all 4 sides")
    T.eq(g_rd.card_w + 2 * g_rd.side_margin, 1236, "Kobo Compact Rounded width inside screen")
    T.eq(g_rd.card_h + 2 * g_rd.vert_margin, 1648, "Kobo Compact Rounded height inside screen")
end)

T.case("buildActions shares logic, excludes Full/Lang/Close, swaps Translate icon, closes on Settings/Vocab", function()
    local C = requireLocal("modules/constants")
    local calls = {}
    local closed_all_args = {}

    local action_plugin = {
        path = T.plugin,
        ui = {
            dictionary = { id = "dict" },
            highlight = { selected_text = { pos0 = 1, pos1 = 2 } },
        },
        getContextVisibleActions = function()
            return {
                { id = C.ACTION_NAV_PREV },
                { id = C.ACTION_WIKI_FULL },
                { id = C.ACTION_WIKI_LANG },
                { id = C.ACTION_SEARCH_DICT },
                { id = C.ACTION_TRANSLATE },
                { id = C.ACTION_VOCABULARY },
                { id = C.ACTION_HIGHLIGHT },
                { id = C.SMALL_MENU_ACTION_ADD_NOTE },
                { id = C.ACTION_SEARCH_BOOK },
                { id = C.ACTION_EDIT_WORD },
                { id = C.ACTION_COPY },
                { id = C.ACTION_LOOKUP_HISTORY },
                { id = C.ACTION_OPEN_VOCAB },
                { id = C.ACTION_SETTINGS },
                { id = C.ACTION_NAV_NEXT },
                { id = C.ACTION_CLOSE_POPUP },
                { id = C.ACTION_WIKI_EPUB },
            }
        end,
        getActionIconSpec = function(_, id)
            if id == C.ACTION_TRANSLATE then
                return { icon_file = T.plugin .. "/floatingdictionary-images/Translate.svg" }
            end
            return { text = id }
        end,
        lookupSelectedWord = function(_, _d, w) table.insert(calls, { "dict", w }) end,
        translateText = function(_, txt) table.insert(calls, { "translate", txt }) end,
        addSelectionToWordReview = function(_, w, def) table.insert(calls, { "save", w, def }) end,
        highlightSelection = function() table.insert(calls, { "highlight" }) end,
        addNoteForSelection = function() table.insert(calls, { "note" }) end,
        showSearchDialog = function(_, w) table.insert(calls, { "search_book", w }) end,
        showEditWordDialog = function(_, _d, w) table.insert(calls, { "edit", w }) end,
        copyTextToClipboard = function(_, w) table.insert(calls, { "copy", w }) end,
        showLookupHistory = function() table.insert(calls, { "history" }) end,
        openVocabBuilder = function() table.insert(calls, { "vocab" }) end,
        onFloatDictOpenMenu = function() table.insert(calls, { "settings" }) end,
    }

    local actions = WF.buildActions(action_plugin, {
        result = {
            word = "Rome",
            dict = "Wikipedia EN",
            definition = "Rome is the capital of Italy.\n\n== Geography ==\n\nVery long article body.",
            lang = "en",
        },
        close_all = function(no_clear)
            table.insert(closed_all_args, no_clear and true or false)
        end,
        save_epub = function()
            table.insert(calls, { "epub" })
        end,
    })

    local by_id = {}
    for _, a in ipairs(actions) do
        by_id[a.id] = a
    end
    T.eq(by_id[C.ACTION_WIKI_FULL], nil, "Full button excluded")
    T.eq(by_id[C.ACTION_WIKI_LANG], nil, "Language button excluded (fixed in header)")
    T.eq(by_id[C.ACTION_CLOSE_POPUP], nil, "Close button excluded (fixed X in header)")
    T.eq(by_id[C.ACTION_NAV_PREV], nil, "Prev excluded")
    T.eq(by_id[C.ACTION_NAV_NEXT], nil, "Next excluded")
    T.eq(by_id[C.ACTION_SEARCH_BOOK], nil, "Search-in-book excluded (title lens searches Wikipedia)")
    T.eq(by_id[C.ACTION_SEARCH_DICT], nil, "Search-in-dictionary excluded (title lens already in header)")
    T.eq(#actions, 10, "all 10 full-wiki actions (including EPUB and Copy) present when enabled with selection")

    T.eq(by_id[C.ACTION_COPY].label, "Copy", "Copy action label in full-wiki")
    by_id[C.ACTION_COPY].callback()
    T.eq(calls[#calls][1], "copy", "copy called")
    T.eq(calls[#calls][2], "Rome", "full-wiki copy sends article title")
    T.eq(#closed_all_args, 0, "Copy keeps full-wiki open")

    T.eq(by_id[C.ACTION_WIKI_EPUB].label, "EPUB", "EPUB label distinct from Save")
    T.eq(by_id[C.ACTION_VOCABULARY].label, "Save", "Vocabulary label stays Save")
    T.check(by_id[C.ACTION_TRANSLATE].spec.icon_file:match("Translate Text%.svg$") ~= nil,
        "Translate bar icon swapped to distinct Translate Text.svg in full-wiki")

    -- Explicit custom icon on ACTION_TRANSLATE is preserved instead of swapped
    action_plugin.getActionCustomIcon = function(_, id)
        if id == C.ACTION_TRANSLATE then return "/custom/Translate.svg" end
        return nil
    end
    local custom_tr_spec = WF.resolveActionSpec(action_plugin, C.ACTION_TRANSLATE, "Translate")
    T.check(custom_tr_spec.icon_file:match("Translate%.svg$") ~= nil
        and custom_tr_spec.icon_file:match("Translate Text%.svg$") == nil,
        "explicit custom Translate icon is preserved in full-wiki")
    action_plugin.getActionCustomIcon = nil

    -- Duotone also resolves to the distinct Translate Text (Duotone).svg icon
    local saved_icon_set = settings[C.SETTING_ICON_SET]
    settings[C.SETTING_ICON_SET] = C.ICON_SET_DUOTONE
    local tr_duotone_spec = WF.resolveActionSpec(action_plugin, C.ACTION_TRANSLATE, "Translate")
    T.check(tr_duotone_spec.icon_file:match("Translate Text %(Duotone%)%.svg$") ~= nil,
        "Translate bar icon in Duotone resolves to distinct Translate Text (Duotone).svg")
    settings[C.SETTING_ICON_SET] = saved_icon_set

    -- Translate sends ONLY intro (never full article) and does not close full-wiki
    by_id[C.ACTION_TRANSLATE].callback()
    T.eq(calls[#calls][1], "translate", "translate called")
    T.eq(calls[#calls][2], "Rome is the capital of Italy.", "only intro translated")
    T.eq(#closed_all_args, 0, "Translate keeps full-wiki open")

    -- Save sends title + intro and keeps full-wiki open
    by_id[C.ACTION_VOCABULARY].callback()
    T.eq(calls[#calls][1], "save", "save called")
    T.eq(calls[#calls][2], "Rome", "save word")
    T.eq(calls[#calls][3], "Rome is the capital of Italy.", "save intro only")
    T.eq(#closed_all_args, 0, "Save keeps full-wiki open")

    -- Settings and Vocab close all full-wiki windows BEFORE opening
    by_id[C.ACTION_OPEN_VOCAB].callback()
    T.eq(#closed_all_args, 1, "Vocab closed full-wiki windows")
    T.eq(closed_all_args[1], false, "Vocab clears session")
    T.eq(calls[#calls][1], "vocab", "Vocab opened")

    by_id[C.ACTION_SETTINGS].callback()
    T.eq(#closed_all_args, 2, "Settings closed full-wiki windows")
    T.eq(closed_all_args[2], false, "Settings clears session")
    T.eq(calls[#calls][1], "settings", "Settings opened")

    -- Highlight closes full-wiki with no_clear=true so selection survives
    by_id[C.ACTION_HIGHLIGHT].callback()
    T.eq(closed_all_args[3], true, "Highlight closes full-wiki with no_clear=true")
    T.eq(calls[#calls][1], "highlight", "Highlight ran")

    -- EPUB callback fires
    by_id[C.ACTION_WIKI_EPUB].callback()
    T.eq(calls[#calls][1], "epub", "EPUB callback ran")

    -- buildActions passes "wikipedia_fullpage" context id
    local seen_ctx
    action_plugin.getContextVisibleActions = function(_, ctx_id)
        seen_ctx = ctx_id
        return {}
    end
    local empty_actions = WF.buildActions(action_plugin, { result = { word = "Rome" } })
    T.eq(seen_ctx, "wikipedia_fullpage", "buildActions queries wikipedia_fullpage context")
    T.eq(#empty_actions, 0, "empty context returns 0 actions")
end)

T.case("Kindle tab specs, multi-row packing and always-square geometry", function()
    local C = requireLocal("modules/constants")

    -- Row 1 has narrower budget (between lang and close buttons); Row 2+ uses full content width
    local rows = WF.packKindleTabRows({ 90, 60, 80, 70, 90, 60, 80 }, 260, 400, 12)
    T.eq(#rows, 2, "wraps into 2 rows when Row 1 budget exceeded")
    T.eq(#rows[1], 3, "Row 1 holds 90+12+60+12+80=254 <= 260")
    T.eq(#rows[2], 4, "Row 2 holds remaining 4 tabs inside full width 400 (70+12+90+12+60+12+80=336)")

    -- Single oversized tab gets isolated on its own row without infinite loop
    local wide = WF.packKindleTabRows({ 500, 60, 60 }, 260, 400, 10)
    T.eq(#wide, 2, "oversized first tab isolated on Row 1, rest packed on Row 2")
    T.eq(#wide[1], 1, "Row 1 has only oversized tab")
    T.eq(#wide[2], 2, "Row 2 packs both remaining tabs")

    -- Tab specs: active Wikipedia first, followed by ordered actions (including EPUB)
    local sample_actions = {
        { id = C.ACTION_WIKI_EPUB, label = "EPUB", spec = { text = "EPUB", icon_file = "EPUB.svg" } },
        { id = C.ACTION_TRANSLATE, label = "Translate", spec = { text = "Translate", icon_file = "Translate Text.svg" } },
        { id = C.ACTION_VOCABULARY, label = "Save", spec = { text = "Save", icon_file = "Vocabulary.svg" } },
    }

    local text_tabs = WF.buildKindleTabSpecs(sample_actions, false)
    T.eq(#text_tabs, 4, "text mode: Wikipedia + 3 actions including EPUB")
    T.eq(text_tabs[1].label, "Wikipedia", "first tab is Wikipedia")
    T.eq(text_tabs[1].active, true, "Wikipedia tab is active")
    T.eq(text_tabs[2].label, "EPUB", "EPUB respects user order")
    T.eq(text_tabs[2].icon_file, nil, "text mode omits icons")

    local icon_tabs = WF.buildKindleTabSpecs(sample_actions, true)
    T.eq(#icon_tabs, 4, "icon mode: Wikipedia + 3 actions including EPUB")
    T.eq(icon_tabs[1].icon_file, nil, "Wikipedia active tab remains text")
    T.eq(icon_tabs[2].icon_file, "EPUB.svg", "icon mode uses EPUB.svg")
    T.eq(icon_tabs[3].icon_file, "Translate Text.svg", "icon mode keeps swapped Translate Text icon_file")
    T.eq(icon_tabs[4].icon_file, "Vocabulary.svg", "icon mode keeps action icon_file")

    local empty_tabs = WF.buildKindleTabSpecs({}, true)
    T.eq(#empty_tabs, 1, "0 active actions leaves only active Wikipedia tab")
    T.eq(empty_tabs[1].label, "Wikipedia", "sole tab is Wikipedia")

    -- Kindle stays strictly square at both 600x800 and 1236x1648 even when Rounded is requested
    for _, dims in ipairs({ { 600, 800 }, { 1236, 1648 } }) do
        local g = WF.computeFrameGeometry(dims[1], dims[2], C.POPUP_STYLE_KINDLE, C.POPUP_CORNERS_ROUNDED, 3)
        T.eq(g.is_rounded, false, "Kindle always square at " .. dims[1] .. "x" .. dims[2])
        T.eq(g.radius, 0, "Kindle radius 0")
        T.eq(g.bordersize, 0, "Kindle bordersize 0")
        T.eq(g.card_w, dims[1], "Kindle full width")
        T.eq(g.card_h, dims[2], "Kindle full height")
    end
end)

T.case("Phase 3 lightweight wiki cascade helpers and disambiguated labels", function()
    local C = requireLocal("modules/constants")
    local CR = requireLocal("modules/card_renderer")

    -- Build dict step from cascade_ctx without retaining heavy results
    local trail = CR.buildWikiTrailFromContext({
        cascade_history = {
            { word = "Rome", results = { { definition = "HUGE HTML" } }, boxes = { { x = 1, y = 2, w = 30, h = 10 } } },
        },
    })
    T.eq(#trail, 1, "one dict step")
    T.eq(trail[1].kind, "dict", "kind dict")
    T.eq(trail[1].results, nil, "no results table retained")

    -- Summary step drops images and lang_links
    local s1 = CR.makeWikiSummaryStep("Rome", {
        word = "Rome",
        dict = "Wikipedia EN",
        definition = "Short summary.",
        lang = "en",
        rtl_lang = false,
        images = { { bb = "HEAVY" } },
        lang_links = { { lang = "it", ["*"] = "Roma" } },
    }, nil, false)
    T.eq(s1.images, nil, "summary step has no images")
    T.eq(s1.cached_summary.images, nil, "cached summary has no images")
    T.eq(s1.cached_summary.lang_links, nil, "cached summary has no lang_links")
    T.eq(s1.cached_summary.definition, "Short summary.", "cached summary retains short extract")
    trail = CR.appendWikiStep(trail, s1)

    -- Article step retains NO definition text, NO images, NO widget
    local a1 = CR.makeWikiArticleStep("Rome", {
        word = "Rome",
        dict = "Wikipedia EN",
        definition = "Very long full article body...",
        lang = "en",
        images = { { bb = "HEAVY" } },
    }, nil, true)
    T.eq(a1.definition, nil, "article step drops definition")
    T.eq(a1.cached_summary, nil, "article step has no text cache")
    T.eq(a1.images, nil, "article step drops images")
    trail = CR.appendWikiStep(trail, a1)

    local a2 = CR.makeWikiArticleStep("Roma", {
        word = "Roma",
        dict = "Wikipedia IT",
        definition = "Articolo lungo...",
        lang = "it",
    }, nil, true)
    trail = CR.appendWikiStep(trail, a2)

    local labels = CR.formatWikiBreadcrumbLabels(trail)
    T.eq(#labels, 4, "4 labels")
    T.eq(labels[1], "Rome", "dict step plain word")
    T.eq(labels[2], "Rome (Wiki)", "summary disambiguated")
    T.eq(labels[3], "Rome (EN)", "EN article disambiguated")
    T.eq(labels[4], "Roma (IT)", "IT article disambiguated")

    -- Plain unambiguous articles keep bare titles
    local simple = {
        CR.makeWikiArticleStep("Rome", { word = "Rome", lang = "en" }),
        CR.makeWikiArticleStep("Tiber", { word = "Tiber", lang = "en" }),
    }
    local simple_labels = CR.formatWikiBreadcrumbLabels(simple)
    T.eq(simple_labels[1], "Rome", "same-lang article stays bare")
    T.eq(simple_labels[2], "Tiber", "same-lang article stays bare")

    -- Text cache keeps ONLY the last WIKI_CACHE_TEXT_LIMIT summaries
    local many = {}
    for i = 1, 5 do
        many = CR.appendWikiStep(many, CR.makeWikiSummaryStep("S" .. i, {
            word = "S" .. i, definition = "def" .. i, lang = "en",
        }))
    end
    T.eq(C.WIKI_CACHE_TEXT_LIMIT, 3, "cache limit is 3")
    T.eq(many[1].cached_summary, nil, "oldest summary cache evicted")
    T.eq(many[2].cached_summary, nil, "2nd oldest summary cache evicted")
    T.check(many[3].cached_summary ~= nil, "3rd from end cached")
    T.check(many[4].cached_summary ~= nil, "2nd from end cached")
    T.check(many[5].cached_summary ~= nil, "newest summary cached")

    -- Adaptive left-truncation range selector
    local measure = function(txt) return #tostring(txt) * 10 end
    local from_all, trunc_all = WF.selectBreadcrumbRange({ "A", "BB", "CCC" }, measure, 30, 30, 500)
    T.eq(from_all, 1, "all steps fit")
    T.eq(trunc_all, false, "no truncation when all fit")

    local from_mid, trunc_mid = WF.selectBreadcrumbRange({ "Rome", "Rome (Wiki)", "Rome (EN)", "Roma (IT)" }, measure, 30, 30, 280)
    T.eq(trunc_mid, true, "crowded trail truncates from left")
    T.eq(from_mid, 3, "keeps last two steps plus ... -> reserve")

    local from_last, trunc_last = WF.selectBreadcrumbRange({ "A", "SuperLongTitleHere" }, measure, 30, 30, 100)
    T.eq(from_last, 2, "always keeps current step even if wider than max_w")
    T.eq(trunc_last, true, "marks truncated when older step dropped")
end)

T.case("Phase 3 navigation: word -> summary -> article -> article and back without losing state", function()
    local CR = requireLocal("modules/card_renderer")
    plugin:closeWikiFullpages()
    events = {}

    local restored_ctx = nil
    local summary_popups = {}
    local saved_create = CR.createPopup
    CR.createPopup = function(_, _payload, opts)
        local p = { opts = opts }
        table.insert(summary_popups, p)
        return p
    end
    plugin.restoreCascadeContext = function(_, ctx)
        restored_ctx = ctx
        return true
    end
    plugin.getPopupFontSize = function() return 20 end
    plugin.getPopupStyle = function() return "kobo" end
    plugin.getFontFamilyOverride = function() return nil end
    plugin.isMinimalModeEnabled = function() return false end
    plugin.isKindleTabIconsEnabled = function() return false end
    plugin.getWikipediaCardHeightRatio = function() return 0.5 end
    plugin.getActionIconSpec = function(_, id) return { text = id } end
    plugin.getActionCustomIcon = function() return nil end
    plugin.getActionCustomLabel = function() return nil end
    plugin.getPopupBorderThickness = function() return 1 end
    plugin.getPopupBorderColor = function() return 0 end
    plugin.isCardHeightFixed = function() return false end
    plugin.getPopupPositionMode = function() return "screen_edge" end
    plugin.isBreadcrumbsEnabled = function() return true end

    local root_cb_calls = 0
    local root_cb = function() root_cb_calls = root_cb_calls + 1 end
    local dict_ctx = { cascade_history = { { word = "Rome" } } }

    -- Step 1 -> Step 2: dict("Rome") -> wiki_summary("Rome", "en")
    plugin._pending_bridge_ctx = { cascade_ctx = dict_ctx, close_callback = root_cb }
    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital of Italy.", lang = "en", rtl_lang = false },
    }, { { x = 10 } }, root_cb)
    T.eq(#plugin._wiki_cascade, 2, "dict + summary in trail")
    local sp1 = summary_popups[#summary_popups]
    T.eq(sp1.opts.breadcrumb_labels[1], "Rome", "summary breadcrumb step 1")
    T.eq(sp1.opts.breadcrumb_labels[2], "Rome (Wiki)", "summary breadcrumb step 2")

    -- Step 2 -> Step 3: tap Full -> wiki_article("Rome", "en")
    local full_act
    for _, a in ipairs(sp1.opts.actions or {}) do
        if a.id == "wiki_full" then full_act = a end
    end
    T.check(full_act ~= nil, "Full action present on summary")
    full_act.callback()
    local ev_full = events[#events]
    T.eq(ev_full.name, "LookupWikipedia", "Full fired LookupWikipedia")
    T.eq(ev_full.args[4], true, "Full requested fullpage")

    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), { { x = 10 } }, nil, root_cb)
    local w_en = fake_widgets[base + 1]
    T.eq(#plugin._wiki_cascade, 3, "dict + summary + EN article")
    T.eq(w_en.opts.breadcrumb_labels[3], "Rome (EN)", "EN article breadcrumb")

    -- Step 3 -> Step 4: language switch -> wiki_article("Roma", "it")
    w_en.opts.on_language("it", "Roma")
    plugin.ui.wikipedia:showDict("Roma", article({ word = "Roma", lang = "it" }), { { x = 10 } })
    local w_it = fake_widgets[base + 2]
    T.eq(#plugin._wiki_fullpages, 2, "both live widgets stacked")
    T.eq(#plugin._wiki_cascade, 4, "4 steps in trail")
    T.eq(w_it.opts.breadcrumb_labels[4], "Roma (IT)", "IT article breadcrumb")

    -- Back to live EN article (step 3): zero network, EN stays intact
    local ev_count_before = #events
    w_it.opts.on_breadcrumb(3)
    T.eq(#events, ev_count_before, "returning to live article skips network")
    T.check(w_it._closed, "IT article closed")
    T.check(not w_en._closed, "EN article remains live and intact")
    T.eq(#plugin._wiki_fullpages, 1, "one live widget left")
    T.eq(#plugin._wiki_cascade, 3, "trail trimmed to step 3")
    T.eq(root_cb_calls, 0, "root callback not fired yet")

    -- Back to cached summary (step 2): zero network, instant reopen from cache
    local sp_count_before = #summary_popups
    w_en.opts.on_breadcrumb(2)
    T.eq(#events, ev_count_before, "returning to cached summary skips network")
    T.check(w_en._closed, "EN article closed")
    T.eq(#summary_popups, sp_count_before + 1, "summary reopened from cache")
    T.eq(#plugin._wiki_cascade, 2, "trail trimmed to step 2")
    local sp2 = summary_popups[#summary_popups]
    T.eq(sp2.opts.breadcrumb_labels[1], "Rome", "reopened summary keeps dict step")
    T.eq(sp2.opts.breadcrumb_labels[2], "Rome (Wiki)", "reopened summary keeps summary step")
    T.eq(root_cb_calls, 0, "root callback still not fired")

    -- Back to dict (step 1): restores cascade_ctx cleanly
    sp2.opts.breadcrumb_callback(1)
    T.eq(restored_ctx, dict_ctx, "dict breadcrumb restores original cascade_ctx")
    T.eq(plugin._wiki_cascade, nil, "wiki cascade cleared on return to dict")

    -- Breadcrumbs disabled suppresses breadcrumb_labels on full-screen article
    plugin.isBreadcrumbsEnabled = function() return false end
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), { { x = 10 } })
    plugin.ui.wikipedia:showDict("Roma", article({ word = "Roma", lang = "it" }), { { x = 10 } })
    T.eq(fake_widgets[#fake_widgets].opts.breadcrumb_labels, nil, "breadcrumbs hidden when disabled")
    plugin.isBreadcrumbsEnabled = function() return true end
    plugin:closeWikiFullpages()

    CR.createPopup = saved_create
end)

T.case("Phase 3 live widget cap evicts oldest while preserving lightweight trail for re-fetch", function()
    local C = requireLocal("modules/constants")
    plugin:closeWikiFullpages()
    events = {}

    local root_cb_calls = 0
    local root_cb = function() root_cb_calls = root_cb_calls + 1 end
    local base = #fake_widgets

    plugin.ui.wikipedia:showDict("One", article({ word = "One", lang = "en" }), nil, nil, root_cb)
    plugin.ui.wikipedia:showDict("Two", article({ word = "Two", lang = "en" }))
    plugin.ui.wikipedia:showDict("Three", article({ word = "Three", lang = "en" }))

    local w1, w2, w3 = fake_widgets[base + 1], fake_widgets[base + 2], fake_widgets[base + 3]
    T.eq(C.WIKI_FULLPAGE_MAX_LIVE, 2, "live widget cap is 2")
    T.eq(#plugin._wiki_fullpages, 2, "only 2 live widgets remain in memory")
    T.check(w1._closed, "oldest live widget evicted")
    T.check(not w2._closed and not w3._closed, "newest 2 widgets stay live")
    T.eq(root_cb_calls, 0, "evicting oldest widget does not fire root callback")
    T.eq(#plugin._wiki_cascade, 3, "all 3 lightweight steps preserved in trail")
    T.eq(w3.opts.breadcrumb_labels[1], "One", "evicted step still visible in breadcrumb")
    T.eq(w3.opts.breadcrumb_labels[2], "Two", "live previous step visible")
    T.eq(w3.opts.breadcrumb_labels[3], "Three", "current step visible")

    -- Tapping evicted step 1 closes live widgets and re-fetches via LookupWikipedia
    w3.opts.on_breadcrumb(1)
    T.check(w2._closed and w3._closed, "live widgets closed before re-fetch")
    T.eq(root_cb_calls, 0, "root callback preserved across re-fetch")
    local ev = events[#events]
    T.eq(ev.name, "LookupWikipedia", "evicted step fires LookupWikipedia")
    T.eq(ev.args[1], "One", "re-fetches exact evicted title")
    T.eq(ev.args[4], true, "re-fetches full article")
    T.eq(ev.args[5], "en", "re-fetches original language")
    T.eq(ev.args[6], root_cb, "forwards root close callback")

    -- Simulated re-fetched response restores truncated trail without duplicating step 1
    plugin.ui.wikipedia:showDict("One", article({ word = "One", lang = "en" }))
    T.eq(#plugin._wiki_cascade, 1, "restored trail has only step 1")
    T.eq(#plugin._wiki_fullpages, 1, "one live widget open")

    -- Closing last widget fires root callback exactly once and clears trail
    fake_widgets[#fake_widgets]:onClose()
    T.eq(root_cb_calls, 1, "root callback fired once on final close")
    T.eq(plugin._wiki_cascade, nil, "wiki cascade cleared on final close")
end)

T.case("Phase 3 child summary inside full-screen article preserves parent on close", function()
    local CR = requireLocal("modules/card_renderer")
    plugin:closeWikiFullpages()
    local saved_create = CR.createPopup
    local summary_popups = {}
    CR.createPopup = function(_, _payload, opts)
        local p = { opts = opts }
        table.insert(summary_popups, p)
        return p
    end

    local root_cb_calls = 0
    local child_clear_calls = 0
    local base = #fake_widgets
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), nil, nil, function()
        root_cb_calls = root_cb_calls + 1
    end)
    local w_rome = fake_widgets[base + 1]
    w_rome.opts.on_select("Tevere", false, function() child_clear_calls = child_clear_calls + 1 end)

    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "Tevere", {
        { dict = "Wikipedia EN", word = "Tevere", definition = "River in Italy.", lang = "en", rtl_lang = false },
    })
    local sp = summary_popups[#summary_popups]
    T.eq(#plugin._wiki_cascade, 2, "article + child summary in trail")
    T.eq(sp.opts.breadcrumb_labels[1], "Rome", "child summary breadcrumb shows parent article")
    T.eq(sp.opts.breadcrumb_labels[2], "Tevere", "child summary breadcrumb shows child summary")

    -- Tapping parent article in child summary breadcrumb closes summary, invokes clear_cb, keeps parent intact
    sp.opts.breadcrumb_callback(1)
    T.check(not w_rome._closed, "parent article stays live")
    T.eq(child_clear_calls, 1, "child selection highlight cleared")
    T.eq(root_cb_calls, 0, "root callback untouched")
    T.eq(#plugin._wiki_cascade, 1, "child summary step trimmed from trail")

    plugin:closeWikiFullpages()
    CR.createPopup = saved_create
end)

T.case("Phase 3 summary card inside full-screen article inherits breadcrumb, routes selections, and preserves parent", function()
    local CR = requireLocal("modules/card_renderer")
    plugin:closeWikiFullpages()
    events = {}
    local saved_create = CR.createPopup
    local saved_lookup = plugin.lookupSelectedWord
    local summary_popups = {}
    local dict_lookups = {}
    CR.createPopup = function(_, _payload, opts)
        local p = { opts = opts }
        table.insert(summary_popups, p)
        return p
    end
    plugin.lookupSelectedWord = function(_, _dict_self, text)
        table.insert(dict_lookups, text)
        return true
    end
    plugin.isBreadcrumbsEnabled = function() return true end

    local root_cb_calls = 0
    local child_clear_calls = 0
    local base = #fake_widgets

    -- 1. British Museum (Wiki) -> British Museum (IT)
    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "British Museum", {
        { dict = "Wikipedia IT", word = "British Museum", definition = "Museo londinese.", lang = "it", rtl_lang = false },
    }, { { x = 10 } }, function() root_cb_calls = root_cb_calls + 1 end)
    local sp_bm = summary_popups[#summary_popups]
    local full_act
    for _, a in ipairs(sp_bm.opts.actions or {}) do
        if a.id == "wiki_full" then full_act = a end
    end
    T.check(full_act ~= nil, "Full action on British Museum summary")
    full_act.callback()
    plugin.ui.wikipedia:showDict("British Museum", article({ word = "British Museum", lang = "it" }), { { x = 10 } })
    local w_bm = fake_widgets[base + 1]
    T.eq(w_bm.opts.breadcrumb_labels[1], "British Museum (Wiki)", "article step 1")
    T.eq(w_bm.opts.breadcrumb_labels[2], "British Museum (IT)", "article step 2")

    -- 2. Select "Hans Sloane" (2 words, short hold) inside British Museum article
    w_bm.opts.on_select("Hans Sloane", false, function() child_clear_calls = child_clear_calls + 1 end)
    local hs_results = {
        { dict = "Wikipedia IT", word = "Hans Sloane", definition = "Medico nato a Killyleagh, amico di Isaac Newton.", lang = "it", rtl_lang = false },
    }
    for i = 2, 5 do
        hs_results[i] = { dict = "Wikipedia IT", word = "Extra " .. i, definition = "Extra", lang = "it", rtl_lang = false }
    end
    plugin.ui.wikipedia:showDict("Hans Sloane", hs_results)
    local sp_hs = summary_popups[#summary_popups]
    local wp_hs = plugin.wiki_popup
    T.eq(#plugin._wiki_cascade, 3, "BM(Wiki) -> BM(IT) -> Hans Sloane")
    T.eq(sp_hs.opts.breadcrumb_above_header, true, "wiki summary forces breadcrumb row above header")
    T.eq(sp_hs.opts.breadcrumb_labels[1], "British Museum (Wiki)", "Hans Sloane inherits step 1")
    T.eq(sp_hs.opts.breadcrumb_labels[2], "British Museum (IT)", "Hans Sloane inherits step 2")
    T.eq(sp_hs.opts.breadcrumb_labels[3], "Hans Sloane", "Hans Sloane shows step 3")

    -- 3a. 1-word short hold -> Dictionary; parent Hans Sloane stays open (safe on No results)
    sp_hs.opts.lookup_word_callback("medico", 0.6)
    T.eq(#dict_lookups, 1, "1-word short hold routed to Dictionary")
    T.eq(dict_lookups[1], "medico", "exact word sent to Dictionary")
    T.eq(plugin.wiki_popup, wp_hs, "Hans Sloane kept open during Dictionary lookup")
    T.eq(child_clear_calls, 0, "parent article highlight not cleared")

    -- 3b. 2-word long hold (>= 3s) -> Dictionary; parent Hans Sloane stays open
    sp_hs.opts.lookup_word_callback("Isaac Newton", 3.5)
    T.eq(#dict_lookups, 2, "2-word long hold routed to Dictionary")
    T.eq(plugin.wiki_popup, wp_hs, "Hans Sloane kept open during long-hold Dictionary lookup")

    -- 3c. 1-word long hold (>= 3s) -> Wikipedia; parent Hans Sloane stays open until result arrives
    local ev_before = #events
    sp_hs.opts.lookup_word_callback("Killyleagh", 3.2)
    T.eq(#dict_lookups, 2, "1-word long hold did NOT go to Dictionary")
    T.eq(#events, ev_before + 1, "1-word long hold fired Wikipedia event")
    T.eq(events[#events].name, "LookupWikipedia", "event is LookupWikipedia")
    T.eq(events[#events].args[1], "Killyleagh", "event queries Killyleagh")
    T.eq(events[#events].args[4], false, "event requests summary card")
    T.eq(events[#events].args[5], "it", "event preserves article language")
    T.eq(plugin.wiki_popup, wp_hs, "Hans Sloane kept open before Wikipedia response arrives")
    T.eq(child_clear_calls, 0, "article clear_cb not called on child Wikipedia lookup")

    -- 3d. 2-word short hold ("Isaac Newton") -> Wikipedia, opens with 4-step breadcrumb
    ev_before = #events
    sp_hs.opts.lookup_word_callback("Isaac Newton", 0.5)
    T.eq(#dict_lookups, 2, "2-word short hold did NOT go to Dictionary")
    T.eq(#events, ev_before + 1, "2-word short hold fired LookupWikipedia")
    T.eq(events[#events].args[1], "Isaac Newton", "event queries Isaac Newton")
    plugin.ui.wikipedia:showDict("Isaac Newton", {
        { dict = "Wikipedia IT", word = "Isaac Newton", definition = "Fisico inglese.", lang = "it", rtl_lang = false },
    })
    local sp_newton = summary_popups[#summary_popups]
    T.eq(#plugin._wiki_cascade, 4, "4 steps in trail")
    T.eq(sp_newton.opts.breadcrumb_labels[3], "Hans Sloane", "child keeps Hans Sloane in breadcrumb")
    T.eq(sp_newton.opts.breadcrumb_labels[4], "Isaac Newton", "child shows Isaac Newton as current")

    -- 3e. Closing child summary reopens Hans Sloane from cache without network or clear_cb
    ev_before = #events
    local sp_before = #summary_popups
    sp_newton.opts.close_preview_callback()
    T.eq(#events, ev_before, "reopening Hans Sloane uses cache (no network)")
    T.eq(#summary_popups, sp_before + 1, "Hans Sloane summary reopened")
    T.eq(#plugin._wiki_cascade, 3, "trail back to Hans Sloane")
    T.eq(summary_popups[#summary_popups].opts.breadcrumb_labels[3], "Hans Sloane", "reopened Hans Sloane breadcrumb intact")
    T.eq(child_clear_calls, 0, "article highlight still alive while Hans Sloane is open")
    T.check(not w_bm._closed, "British Museum article stays live")

    -- 3f. Reopen child summary and jump straight back to British Museum (IT): clears highlight once
    summary_popups[#summary_popups].opts.lookup_word_callback("Isaac Newton", 0.4)
    plugin.ui.wikipedia:showDict("Isaac Newton", {
        { dict = "Wikipedia IT", word = "Isaac Newton", definition = "Fisico inglese.", lang = "it", rtl_lang = false },
    })
    summary_popups[#summary_popups].opts.breadcrumb_callback(2)
    T.eq(#plugin._wiki_cascade, 2, "trail jumped straight back to BM(IT)")
    T.eq(child_clear_calls, 1, "Hans Sloane child_close_cb fired once when skipped")
    T.check(not w_bm._closed, "British Museum article remains live")
    T.eq(root_cb_calls, 0, "root callback still untouched")

    -- 3g. Breadcrumbs disabled hides inherited breadcrumb on summary card
    plugin.isBreadcrumbsEnabled = function() return false end
    w_bm.opts.on_select("Hans Sloane", false, function() end)
    plugin.ui.wikipedia:showDict("Hans Sloane", hs_results)
    T.eq(summary_popups[#summary_popups].opts.breadcrumb_labels, nil, "summary breadcrumb hidden when disabled")
    plugin.isBreadcrumbsEnabled = function() return true end

    plugin:closeWikiFullpages()
    plugin.lookupSelectedWord = saved_lookup
    CR.createPopup = saved_create
end)

T.case("Kobo Compact wiki summary always renders dedicated breadcrumb row above title with width > 0", function()
    local C = requireLocal("modules/constants")
    local InputContainer = {}
    function InputContainer:extend(o)
        o = o or {}
        setmetatable(o, self)
        self.__index = self
        return o
    end
    function InputContainer:new(o)
        o = o or {}
        setmetatable(o, self)
        self.__index = self
        if o.init then o:init() end
        return o
    end
    function InputContainer:getSize()
        return self.dimen or { w = 0, h = 0 }
    end
    local function wsize(w)
        if type(w) == "table" and type(w.getSize) == "function" then return w:getSize() end
        return (type(w) == "table" and w.dimen) or { w = 0, h = 0 }
    end
    local stubs = {
        ["ui/widget/container/inputcontainer"] = InputContainer,
        ["ui/gesturerange"] = { new = function(_, o) return o or {} end },
        ["ui/geometry"] = { new = function(_, o) return o or {} end },
        ["ui/widget/textwidget"] = {
            new = function(_, o)
                o = o or {}
                local sz = (o.face and o.face.size) or 20
                local w = #(o.text or "") * math.floor(sz * 0.6)
                if o.max_width and w > o.max_width then w = o.max_width end
                local h = math.floor(sz * 2 * 1.4)
                o.getSize = function() return { w = w, h = h } end
                o.free = function() end
                return o
            end,
        },
        ["ui/widget/iconwidget"] = {
            new = function(_, o)
                o = o or {}
                o.getSize = function() return { w = o.width or 24, h = o.height or 24 } end
                return o
            end,
        },
        ["ui/widget/container/centercontainer"] = {
            new = function(_, o)
                o = o or {}
                o.getSize = function() return o.dimen or { w = 0, h = 0 } end
                return o
            end,
        },
        ["ui/widget/container/framecontainer"] = {
            new = function(_, o)
                o = o or {}
                local csz = wsize(o[1])
                local b = o.bordersize or 0
                local w, h = csz.w + 2 * b, csz.h + 2 * b
                o.dimen = { x = 0, y = 0, w = w, h = h }
                o.getSize = function() return { w = w, h = h } end
                return o
            end,
        },
        ["ui/widget/horizontalgroup"] = {
            new = function(_, o)
                o = o or {}
                local sw, mh = 0, 0
                for _, c in ipairs(o) do
                    local sz = wsize(c)
                    sw = sw + (sz.w or 0)
                    if (sz.h or 0) > mh then mh = sz.h or 0 end
                end
                o.getSize = function() return { w = sw, h = mh } end
                return o
            end,
        },
        ["ui/widget/verticalgroup"] = {
            new = function(_, o)
                o = o or {}
                local mw, sh = 0, 0
                for _, c in ipairs(o) do
                    local sz = wsize(c)
                    if (sz.w or 0) > mw then mw = sz.w or 0 end
                    sh = sh + (sz.h or 0)
                end
                o.getSize = function() return { w = mw, h = sh } end
                return o
            end,
        },
        ["ui/widget/horizontalspan"] = {
            new = function(_, o)
                local w = (o and o.width) or 0
                return { width = w, getSize = function() return { w = w, h = 0 } end }
            end,
        },
        ["ui/widget/verticalspan"] = {
            new = function(_, o)
                local h = (o and o.width) or 0
                return { width = h, getSize = function() return { w = 0, h = h } end }
            end,
        },
        ["ui/widget/linewidget"] = {
            new = function(_, o)
                local d = (o and o.dimen) or { w = 0, h = 0 }
                return { dimen = d, getSize = function() return { w = d.w or 0, h = d.h or 0 } end }
            end,
        },
        ["ui/widget/scrollhtmlwidget"] = {
            new = function(_, o)
                o = o or {}
                o.getSize = function() return { w = o.width or 0, h = o.height or 0 } end
                return o
            end,
        },
    }
    local saved_loaded = {}
    for k, v in pairs(stubs) do
        saved_loaded[k] = package.loaded[k]
        package.loaded[k] = v
    end
    local saved_bb = package.loaded["ffi/blitbuffer"]
    saved_bb.Color8 = function(v) return v end
    local saved_font = package.loaded["ui/font"]
    saved_font.getFace = function(_, _, sz) return { size = sz } end

    local real_popup = assert(dofile(T.plugin .. "/modules/popup_widget.lua"))

    local function findRowWithText(vg, needle)
        local function containsText(node)
            if type(node) ~= "table" then return false end
            if type(node.text) == "string" and node.text:find(needle, 1, true) then
                return true
            end
            for i = 1, #node do
                if containsText(node[i]) then return true end
            end
            return false
        end
        for idx, row in ipairs(vg or {}) do
            if containsText(row) then
                return idx, row
            end
        end
        return nil, nil
    end

    local function makeSevenActions()
        local list = {}
        for i = 1, 7 do
            list[i] = { id = "act_" .. i, spec = { text = "B" .. i }, callback = function() end }
        end
        return list
    end

    -- 4-step trail + 7 icons + breadcrumb_above_header = true
    local p4 = real_popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.5,
        html_body = "<p>Fisico inglese.</p>",
        header_word = "Isaac Newton",
        breadcrumb_labels = { "British Museum (Wiki)", "British Museum (IT)", "Hans Sloane", "Isaac Newton" },
        breadcrumb_callback = function() end,
        breadcrumb_above_header = true,
        actions = makeSevenActions(),
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.eq(p4._inline_breadcrumb, false, "4-step Kobo Compact wiki summary does not use inline breadcrumb")
    local bc_idx, bc_row = findRowWithText(p4.container[1], "British Museum")
    local hdr_idx = findRowWithText(p4.container[1], "Isaac Newton")
    -- Note: current step is also in breadcrumb row; verify dedicated header row exists below it
    T.check(bc_idx ~= nil and bc_row ~= nil, "dedicated breadcrumb row exists in Kobo Compact")
    T.check(hdr_idx ~= nil and hdr_idx == bc_idx, "first row containing Isaac Newton is the breadcrumb row")
    local bc_sz = bc_row:getSize()
    T.check((bc_sz.w or 0) > 0 and (bc_sz.h or 0) > 0, "breadcrumb row has width > 0 and height > 0")
    local found_header_below = false
    for i = bc_idx + 1, #p4.container[1] do
        local r = p4.container[1][i]
        local has_word = false
        local function scan(n)
            if type(n) ~= "table" then return end
            if n.text == "Isaac Newton" then has_word = true end
            for j = 1, #n do scan(n[j]) end
        end
        scan(r)
        if has_word then
            found_header_below = true
            break
        end
    end
    T.check(found_header_below, "title header row sits below the dedicated breadcrumb row")

    -- Short 2-step trail that would fit inline still stays on dedicated top row for wiki summary
    local p2 = real_popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.5,
        html_body = "<p>Medico.</p>",
        header_word = "Hans Sloane",
        breadcrumb_labels = { "BM", "HS" },
        breadcrumb_callback = function() end,
        breadcrumb_above_header = true,
        actions = { { id = "act_1", spec = { text = "W" }, callback = function() end } },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.eq(p2._inline_breadcrumb, false, "short 2-step wiki summary stays on dedicated top row in Kobo Compact")
    local p2_bc_idx, p2_bc_row = findRowWithText(p2.container[1], "BM")
    T.check(p2_bc_idx ~= nil and (p2_bc_row:getSize().w or 0) > 0, "2-step breadcrumb row has width > 0")

    -- Single-step trail hides breadcrumb row
    local p1 = real_popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.5,
        html_body = "<p>Museo.</p>",
        header_word = "British Museum",
        breadcrumb_labels = { "British Museum" },
        breadcrumb_callback = function() end,
        breadcrumb_above_header = true,
        actions = {},
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local p1_bc_idx = findRowWithText(p1.container[1], "\xE2\x86\x92")
    T.eq(p1_bc_idx, nil, "single-step trail renders no breadcrumb row")

    -- Restore package.loaded stubs cleanly
    for k, v in pairs(saved_loaded) do
        package.loaded[k] = v
    end
end)

T.case("Full-screen breadcrumbs toggle is independent from dictionary breadcrumbs", function()
    local C = requireLocal("modules/constants")
    local CR = requireLocal("modules/card_renderer")
    local saved_create = CR.createPopup
    local saved_dict_bc = plugin.isBreadcrumbsEnabled
    local saved_fp_bc = settings[C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS]
    local saved_fp_en = settings[C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED]
    local summary_popups = {}
    CR.createPopup = function(_, _payload, opts)
        local p = { opts = opts }
        table.insert(summary_popups, p)
        return p
    end

    -- Unset: inherits dictionary breadcrumb preference (defaults true)
    settings[C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS] = nil
    settings[C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED] = true
    plugin.isBreadcrumbsEnabled = function() return true end
    T.eq(plugin:isWikipediaFullpageBreadcrumbsEnabled(), true, "unset full-screen breadcrumbs defaults ON")
    plugin.isBreadcrumbsEnabled = function() return false end
    T.eq(plugin:isWikipediaFullpageBreadcrumbsEnabled(), false, "unset full-screen breadcrumbs inherits dict OFF")
    plugin.isBreadcrumbsEnabled = function() return true end

    -- Menu entry placement, enabled state, toggle persistence and flush
    local menu = plugin:genWikipediaMenu()
    T.eq(#menu, 10, "genWikipediaMenu exposes 10 items")
    local bc_item = menu[10]
    T.eq(bc_item.text_func(), "Full-screen breadcrumbs", "item 10 label")
    T.eq(bc_item.enabled_func(), true, "enabled when full-screen articles ON")
    T.eq(bc_item.checked_func(), true, "checked when inherited ON")

    settings[C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED] = false
    T.eq(bc_item.enabled_func(), false, "disabled when full-screen articles OFF")
    settings[C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED] = true

    local flushes_before = flush_count
    local updated = 0
    bc_item.callback({ updateItems = function() updated = updated + 1 end })
    T.eq(settings[C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS], false, "callback saves false")
    T.eq(bc_item.checked_func(), false, "checked updates to false")
    T.eq(updated, 1, "callback refreshes menu")
    T.check(flush_count > flushes_before, "callback flushes settings")

    -- OFF hides breadcrumbs on full-screen article and its child summary while dict stays ON
    plugin:closeWikiFullpages()
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), { { x = 10 } })
    plugin.ui.wikipedia:showDict("Roma", article({ word = "Roma", lang = "it" }), { { x = 10 } })
    T.eq(fake_widgets[#fake_widgets].opts.breadcrumb_labels, nil, "full-screen article hides breadcrumbs when OFF")
    fake_widgets[#fake_widgets].opts.on_select("Tevere", false)
    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "Tevere", {
        { dict = "Wikipedia EN", word = "Tevere", definition = "River in Italy.", lang = "en", rtl_lang = false },
    })
    T.eq(summary_popups[#summary_popups].opts.breadcrumb_labels, nil, "child summary inside full-screen hides breadcrumbs when OFF")
    T.eq(plugin:isBreadcrumbsEnabled(), true, "dictionary breadcrumbs remain ON")
    plugin:closeWikiFullpages()

    -- Standalone floating summary (not inside full-screen) still follows dict breadcrumbs ON
    plugin._pending_bridge_ctx = {
        cascade_ctx = { cascade_history = { { word = "Latium" } } },
        boxes = { { x = 10 } },
    }
    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "Tevere", {
        { dict = "Wikipedia EN", word = "Tevere", definition = "River in Italy.", lang = "en", rtl_lang = false },
    })
    T.check(type(summary_popups[#summary_popups].opts.breadcrumb_labels) == "table", "non-fullpage summary still follows dict breadcrumbs ON")
    plugin:closeWikipediaPopup()

    -- Explicit ON shows breadcrumbs on full-screen article and child summary even when dict is OFF
    plugin.isBreadcrumbsEnabled = function() return false end
    bc_item.callback({ updateItems = function() updated = updated + 1 end })
    T.eq(settings[C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS], true, "second callback saves true")
    T.eq(bc_item.checked_func(), true, "checked updates to true")
    plugin:closeWikiFullpages()
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), { { x = 10 } })
    plugin.ui.wikipedia:showDict("Roma", article({ word = "Roma", lang = "it" }), { { x = 10 } })
    T.eq(#(fake_widgets[#fake_widgets].opts.breadcrumb_labels or {}), 2, "full-screen article shows breadcrumbs when explicit ON")
    fake_widgets[#fake_widgets].opts.on_select("Tevere", false)
    plugin:showFloatingWikipedia(plugin.ui.wikipedia, "Tevere", {
        { dict = "Wikipedia EN", word = "Tevere", definition = "River in Italy.", lang = "en", rtl_lang = false },
    })
    T.eq(#(summary_popups[#summary_popups].opts.breadcrumb_labels or {}), 3, "child summary inside full-screen shows breadcrumbs when explicit ON")
    plugin:closeWikiFullpages()

    -- Restore state
    settings[C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS] = saved_fp_bc
    settings[C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED] = saved_fp_en
    plugin.isBreadcrumbsEnabled = saved_dict_bc
    CR.createPopup = saved_create
end)

T.case("Full-screen articles OFF preserves classic summary card + native full article flow", function()
    local CR = requireLocal("modules/card_renderer")
    local saved_fp_en = plugin:isWikipediaFullpageEnabled()
    local saved_fw_en = plugin:isFloatingWikipediaEnabled()
    local saved_create = CR.createPopup
    local summary_popups = {}
    CR.createPopup = function(_, _payload, opts)
        local p = { opts = opts }
        table.insert(summary_popups, p)
        return p
    end

    plugin:setFloatingWikipediaEnabled(true)
    plugin:setWikipediaFullpageEnabled(false)
    local native_before = #native_calls
    local widgets_before = #fake_widgets

    -- 1. Summary card still opens via Floating Wikipedia (not native, not full-screen)
    plugin.ui.wikipedia:showDict("Rome", {
        { dict = "Wikipedia EN", word = "Rome", definition = "Capital of Italy.", lang = "en", rtl_lang = false },
    }, { { x = 10, y = 200, w = 80, h = 20 } })
    T.eq(#summary_popups, 1, "summary card opens when Full-screen articles is OFF")
    T.eq(#native_calls, native_before, "summary card does not bypass to native")
    T.eq(#fake_widgets, widgets_before, "summary card does not create full-screen widget")

    -- 2. Full article request bypasses cleanly to KOReader's native showDict
    local dismiss_after_summary = #dismiss_calls
    local msg = { text = "Retrieving Wikipedia article" }
    plugin.ui.wikipedia.lookup_progress_msg = msg
    plugin.ui.wikipedia:showDict("Rome", article({ word = "Rome", lang = "en" }), { { x = 10 } })
    T.eq(#native_calls, native_before + 1, "full article opens natively when Full-screen articles is OFF")
    T.eq(#fake_widgets, widgets_before, "no full-screen widget created when OFF")
    T.eq(#dismiss_calls, dismiss_after_summary, "native path owns lookup progress dismissal")
    T.eq(msg.no_refresh_on_close, nil, "progress message left untouched for native path")

    plugin.ui.wikipedia.lookup_progress_msg = nil
    plugin:closeWikipediaPopup()
    CR.createPopup = saved_create
    plugin:setWikipediaFullpageEnabled(saved_fp_en)
    plugin:setFloatingWikipediaEnabled(saved_fw_en)
end)

T.case("All 4 full-wiki layouts use Language globe icon (Line and Duotone) instead of Translate", function()
    local f = assert(io.open(T.plugin .. "/modules/wiki_fullpage.lua", "r"))
    local src = f:read("*a")
    f:close()

    local lang_calls = 0
    for _ in src:gmatch('local lang_icon = resolveBundledIcon%(plugin, "Language"%)') do
        lang_calls = lang_calls + 1
    end
    T.eq(lang_calls, 3, "all 3 language button sites (buildTopBar for Kobo/Classic, Kobo Compact, Kindle) use Language")
    T.eq(src:find('resolveBundledIcon%(plugin, "Translate"%)'), nil, "no full-wiki header uses Translate.svg for language switcher")

    local U = requireLocal("modules/utils")
    T.check(U.fileExists(T.plugin .. "/floatingdictionary-images/Language.svg"), "Language.svg bundled")
    T.check(U.fileExists(T.plugin .. "/floatingdictionary-images/Language (Duotone).svg"), "Language (Duotone).svg bundled")
    T.check(U.fileExists(T.plugin .. "/floatingdictionary-images/Translate Text.svg"), "Translate Text.svg bundled")
    T.check(U.fileExists(T.plugin .. "/floatingdictionary-images/Translate Text (Duotone).svg"), "Translate Text (Duotone).svg bundled")
end)

plugin:unpatchWikipedia()
T.finish("test_wiki_fullpage")
