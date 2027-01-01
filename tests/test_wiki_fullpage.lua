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
                { id = C.ACTION_LOOKUP_HISTORY },
                { id = C.ACTION_OPEN_VOCAB },
                { id = C.ACTION_SETTINGS },
                { id = C.ACTION_NAV_NEXT },
                { id = C.ACTION_CLOSE_POPUP },
            }
        end,
        getActionIconSpec = function(_, id)
            if id == C.ACTION_TRANSLATE then
                return { icon_file = T.plugin .. "/floatingdictionary-images/Translate.svg" }
            elseif id == C.ACTION_SEARCH_BOOK then
                return { icon_file = T.plugin .. "/floatingdictionary-images/Search.svg" }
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
        showLookupHistory = function() table.insert(calls, { "history" }) end,
        openVocabBuilder = function() table.insert(calls, { "vocab" }) end,
        onFloatDictOpenMenu = function() table.insert(calls, { "settings" }) end,
    }

    local actions, epub_action = WF.buildActions(action_plugin, {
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
    T.eq(#actions, 10, "all 10 full-wiki actions present when enabled with selection")

    T.eq(epub_action.label, "EPUB", "EPUB label distinct from Save")
    T.eq(by_id[C.ACTION_VOCABULARY].label, "Save", "Vocabulary label stays Save")
    T.check(by_id[C.ACTION_TRANSLATE].spec.icon_file:match("Language%.svg$") ~= nil,
        "Translate bar icon swapped to distinct Language.svg globe in full-wiki")

    -- Duotone also resolves to the distinct Language (Duotone).svg globe
    local saved_icon_set = settings[C.SETTING_ICON_SET]
    settings[C.SETTING_ICON_SET] = C.ICON_SET_DUOTONE
    local tr_duotone_spec = WF.resolveActionSpec(action_plugin, C.ACTION_TRANSLATE, "Translate")
    T.check(tr_duotone_spec.icon_file:match("Language %(Duotone%)%.svg$") ~= nil,
        "Translate bar icon in Duotone resolves to distinct Language (Duotone).svg globe")

    -- Search-in-book uses distinct Fulltext Search.svg (Line and Duotone) across all layouts
    T.check(by_id[C.ACTION_SEARCH_BOOK].spec.icon_file:match("Fulltext Search%.svg$") ~= nil,
        "Search-in-book icon in Line resolves to Fulltext Search.svg in full-wiki")
    local sb_duotone_spec = WF.resolveActionSpec(action_plugin, C.ACTION_SEARCH_BOOK, "Search")
    T.check(sb_duotone_spec.icon_file:match("Fulltext Search %(Duotone%)%.svg$") ~= nil,
        "Search-in-book icon in Duotone resolves to Fulltext Search (Duotone).svg in full-wiki")
    settings[C.SETTING_ICON_SET] = saved_icon_set

    -- KOReader icon fallback for Search-in-book also swaps to Fulltext Search.svg, while Text mode stays text
    local sb_icon_fallback = WF.resolveActionSpec({
        path = T.plugin,
        getActionIconSpec = function() return { icon = "appbar.search" } end,
    }, C.ACTION_SEARCH_BOOK, "Search")
    T.check(sb_icon_fallback.icon_file:match("Fulltext Search%.svg$") ~= nil and sb_icon_fallback.icon == nil,
        "Search-in-book KOReader icon fallback swaps to Fulltext Search.svg")
    local sb_text_only = WF.resolveActionSpec({
        path = T.plugin,
        getActionIconSpec = function() return { text = "Search" } end,
    }, C.ACTION_SEARCH_BOOK, "Search")
    T.eq(sb_text_only.text, "Search", "Search-in-book keeps Text mode unchanged")
    T.eq(sb_text_only.icon_file, nil, "Search-in-book Text mode does not force an icon")

    -- Bad plugin.path falls back to BUNDLED_ICONS_DIR and still resolves Fulltext Search.svg
    local sb_bad_path = WF.resolveActionSpec({
        path = "/nonexistent/floatdict/path",
        getActionIconSpec = function() return { icon_file = "/custom/Search.svg" } end,
    }, C.ACTION_SEARCH_BOOK, "Search")
    T.check(sb_bad_path.icon_file:match("Fulltext Search%.svg$") ~= nil,
        "Search-in-book falls back to BUNDLED_ICONS_DIR when plugin.path lacks icons")

    -- External buttons (ext:) whose icon resolves to Search.svg / appbar.search also swap to Fulltext Search.svg
    local ext_search_spec = WF.applyFullpageIconOverride({ path = T.plugin }, "ext:koassistant_cerca", {
        icon_file = T.plugin .. "/floatingdictionary-images/Search.svg",
    })
    T.check(ext_search_spec.icon_file:match("Fulltext Search%.svg$") ~= nil,
        "External button using Search.svg swaps to Fulltext Search.svg in full-wiki")
    local ext_icon_spec = WF.applyFullpageIconOverride({ path = T.plugin }, "ext:custom_search", {
        icon = "appbar.search",
    })
    T.check(ext_icon_spec.icon_file:match("Fulltext Search%.svg$") ~= nil and ext_icon_spec.icon == nil,
        "External button using appbar.search swaps to Fulltext Search.svg in full-wiki")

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
    epub_action.callback()
    T.eq(calls[#calls][1], "epub", "EPUB callback ran")
end)

-- Bug: a button showing the Fulltext Search icon (built-in Search-in-book or an
-- ext: button whose icon resolves to Search) left the article open behind the
-- search. Every such button must close all full-wiki windows BEFORE searching.
T.case("Fulltext Search buttons close every full-wiki window before the search runs", function()
    local C = requireLocal("modules/constants")
    local events = {}
    local open_windows = 2

    local ext_candidate = {
        id = "koassistant_cerca",
        text = "Search",
        callback = function() table.insert(events, { "ext_search", open_windows }) end,
        hold_callback = function() table.insert(events, { "ext_search_hold", open_windows }) end,
    }
    local search_plugin = {
        path = T.plugin,
        ui = { dictionary = {}, highlight = { selected_text = { pos0 = 1, pos1 = 2 } } },
        getContextVisibleActions = function()
            return { { id = C.ACTION_SEARCH_BOOK }, { id = "ext:koassistant_cerca" } }
        end,
        getActionIconSpec = function()
            return { icon_file = T.plugin .. "/floatingdictionary-images/Search.svg" }
        end,
        getExternalButtonKey = function(_, c) return c.id end,
        discoverContextExternalButtons = function() return { ext_candidate } end,
        runExternalButtonCallback = function(_, _d, candidate, is_hold, _s, opts)
            local cb = (is_hold and candidate.hold_callback) or candidate.callback
            cb()
            opts.close_card()
            return true
        end,
        showSearchDialog = function(_, w) table.insert(events, { "search_book", open_windows, w }) end,
    }

    local actions = WF.buildActions(search_plugin, {
        result = { word = "Rome", dict = "Wikipedia EN", definition = "Rome is a city.", lang = "en" },
        close_all = function(no_clear)
            open_windows = 0
            table.insert(events, { "close_all", no_clear and true or false })
        end,
        save_epub = function() end,
    })
    local by_id = {}
    for _, a in ipairs(actions) do
        by_id[a.id] = a
    end
    T.check(by_id[C.ACTION_SEARCH_BOOK] ~= nil and by_id["ext:koassistant_cerca"] ~= nil, "both search buttons built")
    T.check(by_id["ext:koassistant_cerca"].spec.icon_file:match("Fulltext Search%.svg$") ~= nil,
        "ext search button wears the Fulltext Search icon")

    by_id[C.ACTION_SEARCH_BOOK].callback()
    local found
    for _, e in ipairs(events) do
        if e[1] == "search_book" then found = e end
    end
    T.check(found ~= nil and found[2] == 0, "Search-in-book runs only after all full-wiki windows are closed")

    open_windows, events = 2, {}
    by_id["ext:koassistant_cerca"].callback()
    T.eq(events[1][1], "close_all", "ext search: windows closed first")
    T.eq(events[2][1], "ext_search", "ext search callback runs after close")
    T.eq(events[2][2], 0, "ext search callback sees no open full-wiki window")

    open_windows, events = 2, {}
    by_id["ext:koassistant_cerca"].hold_callback()
    T.eq(events[1][1], "close_all", "ext search hold: windows closed first")
    T.eq(events[2][2], 0, "ext search hold callback sees no open full-wiki window")
end)

plugin:unpatchWikipedia()
T.finish("test_wiki_fullpage")
