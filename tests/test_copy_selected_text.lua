--[[--
Unit tests for ACTION_COPY ("Copy selected text" / "Copy"):
  1. copyTextToClipboard with Device:hasClipboard() == true cleans whitespace via
     util.cleanupSelectedText, writes to clipboard, and notifies.
  2. copyTextToClipboard with Device:hasClipboard() == false does not call
     setClipboardText and notifies "Clipboard not available.".
  3. copyTextToClipboard with empty/whitespace-only text does not overwrite
     clipboard and notifies "No text to copy.".
  4. runAction(ACTION_COPY) on a Dictionary card keeps the card open, closes
     the action menu, and copies the exact text passed (no stripPunctuation).
  5. runSmallMenuAction(ACTION_COPY) keeps card/highlight when a card is open;
     standalone prefers selection_snapshot.selected_text.text, clears snapshot,
     schedules highlight clear, and invokes close callback.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local has_clipboard = true
local clipboard_calls = {}
local notifications = {}

package.loaded["device"] = {
    hasClipboard = function()
        return has_clipboard
    end,
    input = {
        setClipboardText = function(text)
            table.insert(clipboard_calls, text)
        end,
    },
    screen = {
        getWidth = function() return 800 end,
        getHeight = function() return 1000 end,
        scaleBySize = function(_, n) return n end,
    },
}

package.loaded["util"] = {
    cleanupSelectedText = function(text)
        local s = tostring(text or "")
        s = s:gsub("^%s+", ""):gsub("%s+$", "")
        s = s:gsub("%s*\n%s*", "\n")
        s = s:gsub("  +", " ")
        return s
    end,
}

package.loaded["ui/uimanager"] = {
    show = function(_, w)
        if w and w.text then
            table.insert(notifications, w.text)
        end
    end,
    close = function() end,
    setDirty = function() end,
    scheduleIn = function() end,
    nextTick = function(_, fn) fn() end,
    _window_stack = {},
}

package.loaded["ui/widget/notification"] = {
    new = function(_, o) return o end,
}

package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o end }
package.loaded["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end }
package.loaded["ffi/util"] = { template = function(s, ...) return s end }
package.loaded["logger"] = { dbg = function() end, info = function() end, warn = function() end, err = function() end }

package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
    end
    return package.loaded[key]
end

package.loaded["floatingdictionary.wordreview"] = {}
package.loaded["floatingdictionary.modules/animation"] = {}
package.loaded["floatingdictionary.modules/overlay_widgets"] = { FloatingActionMenu = {} }

local C = package.loaded["floatingdictionary._require"]("modules/constants")
local Actions = package.loaded["floatingdictionary._require"]("modules/actions")

local function makePlugin()
    local state = {
        closed_menu = 0,
        closed_all = 0,
        cleared_hl = 0,
    }
    local p = {
        _state = state,
        closeActionMenu = function()
            state.closed_menu = state.closed_menu + 1
        end,
        closeAllCards = function()
            state.closed_all = state.closed_all + 1
        end,
        scheduleClearOriginalHighlight = function()
            state.cleared_hl = state.cleared_hl + 1
        end,
    }
    Actions.attach(p)
    p.scheduleClearOriginalHighlight = function()
        state.cleared_hl = state.cleared_hl + 1
    end
    return p
end

local function reset()
    has_clipboard = true
    clipboard_calls = {}
    notifications = {}
end

T.case("copyTextToClipboard cleans text, writes clipboard, and notifies", function()
    reset()
    local p = makePlugin()
    T.eq(p:hasClipboard(), true, "hasClipboard true when Device supports it")
    p:copyTextToClipboard("  Hello,   world!\n  line two  ")
    T.eq(#clipboard_calls, 1, "setClipboardText called once")
    T.eq(clipboard_calls[1], "Hello, world!\nline two", "util.cleanupSelectedText applied")
    T.eq(notifications[1], "Selection copied to clipboard.", "default notification shown")
end)

T.case("copyTextToClipboard respects Device:hasClipboard() == false", function()
    reset()
    has_clipboard = false
    local p = makePlugin()
    T.eq(p:hasClipboard(), false, "hasClipboard false")
    p:copyTextToClipboard("hello")
    T.eq(#clipboard_calls, 0, "setClipboardText not called")
    T.eq(notifications[1], "Clipboard not available.", "unavailable notification shown")
end)

T.case("copyTextToClipboard ignores empty or whitespace-only text", function()
    reset()
    local p = makePlugin()
    p:copyTextToClipboard("   \n  ")
    T.eq(#clipboard_calls, 0, "clipboard not overwritten")
    T.eq(notifications[1], "No text to copy.", "empty notification shown")
end)

T.case("runAction(ACTION_COPY) keeps card open and preserves punctuation", function()
    reset()
    local p = makePlugin()
    p:runAction(C.ACTION_COPY, nil, "wait—what?!", nil, nil)
    T.eq(p._state.closed_menu, 1, "action menu closed")
    T.eq(p._state.closed_all, 0, "cards kept open")
    T.eq(clipboard_calls[1], "wait—what?!", "punctuation preserved verbatim")
end)

T.case("runSmallMenuAction(ACTION_COPY) keeps card and highlight when card is open", function()
    reset()
    local p = makePlugin()
    p.current_popup = {}
    p.selection_snapshot = { selected_text = { text = "Original phrase." } }
    local close_cb_called = false
    p:runSmallMenuAction(C.ACTION_COPY, {}, "fallback", "fallback", function()
        close_cb_called = true
    end)
    T.eq(p._state.closed_menu, 1, "action menu closed")
    T.eq(clipboard_calls[1], "Original phrase.", "snapshot text preferred")
    T.check(p.selection_snapshot ~= nil, "snapshot kept while card is open")
    T.eq(p._state.cleared_hl, 0, "highlight not cleared while card is open")
    T.eq(close_cb_called, false, "close callback not invoked while card is open")
end)

T.case("runSmallMenuAction(ACTION_COPY) standalone copies snapshot and clears highlight", function()
    reset()
    local p = makePlugin()
    p.selection_snapshot = { selected_text = { text = "  Full selected sentence!  " } }
    local close_cb_called = false
    p:runSmallMenuAction(C.ACTION_COPY, {}, "word", "word", function()
        close_cb_called = true
    end)
    T.eq(p._state.closed_menu, 1, "action menu closed")
    T.eq(clipboard_calls[1], "Full selected sentence!", "snapshot phrase cleaned and copied")
    T.eq(p.selection_snapshot, nil, "snapshot cleared standalone")
    T.eq(p._state.cleared_hl, 1, "original highlight clear scheduled standalone")
    T.eq(close_cb_called, true, "close callback invoked standalone")
end)

T.finish("test_copy_selected_text")
