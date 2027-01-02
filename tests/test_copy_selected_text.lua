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

T.case("phrase selection suppresses no-results dialog when Small Menu is enabled", function()
    reset()
    local scheduled = {}
    local ui = package.loaded["ui/uimanager"]
    local orig_schedule = ui.scheduleIn
    ui.scheduleIn = function(_, _, fn)
        table.insert(scheduled, fn)
    end

    local ReaderPatches = package.loaded["floatingdictionary._require"]("modules/reader_patches")
    local orig_no_results = 0
    local orig_show_dict = 0
    local dismissed = 0
    local remembered = 0
    local menu_shown = {}
    local preview_shown = 0
    local preview_on = true
    local small_menu_on = true

    local dict = {
        showDict = function() orig_show_dict = orig_show_dict + 1 end,
        showNoResultsDialog = function()
            orig_no_results = orig_no_results + 1
            return true
        end,
        dismissLookupInfo = function() dismissed = dismissed + 1 end,
    }
    local p = {
        ui = { dictionary = dict },
        isPreviewEnabled = function() return preview_on end,
        isSmallMenuEnabled = function() return small_menu_on end,
        isMinimalModeEnabled = function() return false end,
        rememberSelection = function() remembered = remembered + 1 end,
        maybeAutoSaveLookup = function() end,
        showPreview = function() preview_shown = preview_shown + 1 end,
        showFloatingActionMenuForSelection = function(_, _, word)
            table.insert(menu_shown, word)
            return true
        end,
    }
    ReaderPatches.attach(p)
    p:patchDictionary()

    local phrase = "sat and pondered. I thought what an interesting case"

    -- 1. Multi-word phrase hitting showNoResultsDialog -> suppressed, Small Menu scheduled
    local handled = dict:showNoResultsDialog(phrase, {}, false, nil, nil, nil, function() end)
    T.eq(handled, true, "showNoResultsDialog returns true to stop KOReader fuzzy prompt")
    T.eq(orig_no_results, 0, "native No results found dialog not called for phrase")
    T.eq(dismissed, 1, "Searching... lookup info dismissed")
    T.eq(remembered, 1, "selection snapshotted immediately")
    for _, fn in ipairs(scheduled) do fn() end
    T.eq(#menu_shown, 1, "Small Menu scheduled for phrase")
    T.eq(menu_shown[1], phrase, "Small Menu receives full phrase")

    -- 2. Single word hitting showNoResultsDialog -> NOT suppressed
    scheduled, menu_shown = {}, {}
    dict:showNoResultsDialog("pondered", {}, false, nil, nil, nil, function() end)
    T.eq(orig_no_results, 1, "single-word miss still opens native No results dialog")
    T.eq(#scheduled, 0, "Small Menu not double-scheduled on single-word miss")

    -- 3. Explicit fuzzy_search == true -> NOT suppressed
    dict:showNoResultsDialog(phrase, {}, true, nil, nil, nil, function() end)
    T.eq(orig_no_results, 2, "explicit fuzzy search bypasses phrase suppression")

    -- 4. Small Menu OFF -> NOT suppressed
    small_menu_on = false
    dict:showNoResultsDialog(phrase, {}, false, nil, nil, nil, function() end)
    T.eq(orig_no_results, 3, "Small Menu OFF keeps native No results dialog")
    small_menu_on = true

    -- 5. Master toggle OFF -> NOT suppressed
    preview_on = false
    dict:showNoResultsDialog(phrase, {}, false, nil, nil, nil, function() end)
    T.eq(orig_no_results, 4, "master toggle OFF keeps native No results dialog")
    preview_on = true

    -- 6. Multi-word phrase reaching showDict with empty or no_result -> Small Menu only
    scheduled, menu_shown, orig_show_dict, preview_shown = {}, {}, 0, 0
    dict:showDict(phrase, {}, nil, nil, nil)
    for _, fn in ipairs(scheduled) do fn() end
    T.eq(orig_show_dict, 0, "empty phrase in showDict does not call original_showDict")
    T.eq(preview_shown, 0, "empty phrase in showDict does not open dictionary card")
    T.eq(#menu_shown, 1, "Small Menu opened for empty phrase in showDict")

    scheduled, menu_shown, orig_show_dict, preview_shown = {}, {}, 0, 0
    dict:showDict(phrase, { { no_result = true } }, nil, nil, nil)
    for _, fn in ipairs(scheduled) do fn() end
    T.eq(orig_show_dict, 0, "no_result phrase in showDict does not call original_showDict")
    T.eq(preview_shown, 0, "no_result phrase in showDict does not open No definition card")
    T.eq(#menu_shown, 1, "Small Menu opened for no_result phrase in showDict")

    ui.scheduleIn = orig_schedule
end)

T.finish("test_copy_selected_text")
