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

plugin:unpatchWikipedia()
T.finish("test_wiki_fullpage")
