--[[--
Regression tests for the optional "Edit word" action:
  1. Registered in constants with default_hidden = true (off by default).
  2. Not included in default small-menu buttons.
  3. runAction opens InputDialog pre-filled with the word without closing
     existing cards; Cancel leaves lookup untouched; empty input is ignored;
     Search closes the dialog and triggers lookupSelectedWord with edited text.
  4. runSmallMenuAction closes the small menu and opens the same dialog.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local shown_widgets = {}
local closed_widgets = {}
local last_dialog = nil

package.loaded["ui/event"] = {
    new = function(_, name, ...)
        return { name = name, args = { ... } }
    end,
}

package.loaded["ui/uimanager"] = {
    show = function(_, widget)
        table.insert(shown_widgets, widget)
    end,
    close = function(_, widget)
        table.insert(closed_widgets, widget)
    end,
    scheduleIn = function() end,
}

package.loaded["ui/widget/inputdialog"] = {
    new = function(_, opts)
        local text = opts.input or ""
        local dlg = {
            title = opts.title,
            input = opts.input,
            input_hint = opts.input_hint,
            buttons = opts.buttons,
            keyboard_shown = false,
            setInputText = function(_, v) text = v end,
            getInputText = function() return text end,
            onShowKeyboard = function(self) self.keyboard_shown = true end,
        }
        last_dialog = dlg
        return dlg
    end,
}

local noop = function() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
}

local C = dofile(T.plugin .. "/modules/constants.lua")
local ButtonSettings = dofile(T.plugin .. "/modules/button_settings.lua")
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n) return tostring(args[tonumber(n)] or "") end))
    end,
}
local Actions = dofile(T.plugin .. "/modules/actions.lua")

local Plugin = {}
Plugin.__index = Plugin
ButtonSettings.attach(Plugin)
Actions.attach(Plugin)

local function newPlugin()
    return setmetatable({}, Plugin)
end

-- 1. Registered and hidden by default
local spec = C.ACTION_BY_ID[C.ACTION_EDIT_WORD]
T.check(spec ~= nil, "ACTION_EDIT_WORD is registered in ACTION_BY_ID")
T.check(spec and spec.default_hidden == true, "ACTION_EDIT_WORD is hidden by default")

local plugin = newPlugin()
T.check(plugin:isActionVisible(C.ACTION_EDIT_WORD) == false,
    "isActionVisible returns false by default")
plugin:setActionVisible(C.ACTION_EDIT_WORD, true)
T.check(plugin:isActionVisible(C.ACTION_EDIT_WORD) == true,
    "isActionVisible returns true after enabling")

-- 2. Not part of default small-menu buttons
local in_small_defaults = false
for _, id in ipairs(C.SMALL_MENU_DEFAULT_BUTTONS) do
    if id == C.ACTION_EDIT_WORD then
        in_small_defaults = true
    end
end
T.check(not in_small_defaults, "ACTION_EDIT_WORD is not in SMALL_MENU_DEFAULT_BUTTONS")

-- 3. runAction opens InputDialog without closing existing cards
local close_all_calls = 0
local lookup_calls = {}
plugin.closeAllCards = function()
    close_all_calls = close_all_calls + 1
end
plugin.lookupSelectedWord = function(_, dict_self, text)
    table.insert(lookup_calls, { dict_self = dict_self, text = text })
    return true
end

local fake_dict = { id = "dict" }
shown_widgets, closed_widgets, last_dialog = {}, {}, nil

plugin:runAction(C.ACTION_EDIT_WORD, fake_dict, "  caf\xC3\xA9  ", noop)
T.check(close_all_calls == 0, "runAction(ACTION_EDIT_WORD) does not close cards")
T.check(last_dialog ~= nil, "InputDialog was created")
T.check(last_dialog.input == "caf\xC3\xA9", "InputDialog is pre-filled with trimmed word")
T.check(last_dialog.keyboard_shown == true, "keyboard is shown on open")
T.check(#shown_widgets == 1 and shown_widgets[1] == last_dialog, "dialog was shown via UIManager")

local cancel_btn = last_dialog.buttons[1][1]
local search_btn = last_dialog.buttons[1][2]

-- 3a. Empty/whitespace input does not submit or close
last_dialog:setInputText("   ")
search_btn.callback()
T.check(#closed_widgets == 0, "empty input does not close dialog")
T.check(#lookup_calls == 0, "empty input does not trigger lookup")

-- 3b. Cancel closes dialog without triggering lookup
cancel_btn.callback()
T.check(#closed_widgets == 1 and closed_widgets[1] == last_dialog, "Cancel closes dialog")
T.check(#lookup_calls == 0, "Cancel does not trigger lookup")

-- 3c. Valid edit closes dialog and calls lookupSelectedWord
shown_widgets, closed_widgets, last_dialog = {}, {}, nil
plugin:runAction(C.ACTION_EDIT_WORD, fake_dict, "caf\xC3\xA9", noop)
last_dialog:setInputText("  cafe  ")
last_dialog.buttons[1][2].callback()
T.check(#closed_widgets == 1 and closed_widgets[1] == last_dialog, "Search closes dialog")
T.check(#lookup_calls == 1, "Search triggers lookupSelectedWord once")
T.check(lookup_calls[1].dict_self == fake_dict, "dict_self is forwarded")
T.check(lookup_calls[1].text == "cafe", "edited word is trimmed and forwarded")

-- 4. Small menu dispatch closes the action menu and opens the dialog
local action_menu_closed = 0
plugin.closeActionMenu = function()
    action_menu_closed = action_menu_closed + 1
end
shown_widgets, closed_widgets, last_dialog = {}, {}, nil
plugin:runSmallMenuAction(C.ACTION_EDIT_WORD, fake_dict, "\xCF\x80\xCE\xB1\xCF\x84\xCE\xAE\xCF\x81", nil, noop)
T.check(action_menu_closed == 1, "runSmallMenuAction closes the small menu")
T.check(last_dialog ~= nil and last_dialog.input == "\xCF\x80\xCE\xB1\xCF\x84\xCE\xAE\xCF\x81",
    "runSmallMenuAction opens InputDialog with original word")

-- 5. Search dictionary: empty bare dialog, keyboard ready, no extra rows
for _, id in ipairs({ C.ACTION_SEARCH_DICT, C.ACTION_LOOKUP_HISTORY, C.ACTION_OPEN_VOCAB }) do
    local sp = C.ACTION_BY_ID[id]
    T.check(sp and sp.default_hidden == true, id .. " is hidden by default")
    T.check(newPlugin():isActionVisible(id) == false, id .. " not visible by default")
end
close_all_calls = 0
shown_widgets, closed_widgets, last_dialog = {}, {}, nil
plugin.current_popup = { searchInDefinition = function() return true end }
plugin:runAction(C.ACTION_SEARCH_DICT, fake_dict, "caf\xC3\xA9", noop)
T.check(last_dialog and last_dialog.input == "", "Search dictionary opens empty input")
T.check(last_dialog and last_dialog.keyboard_shown, "Search dictionary shows keyboard")
T.check(last_dialog and #last_dialog.buttons == 1, "Search dictionary adds no extra button rows")
T.check(close_all_calls == 0, "Search dictionary keeps card open")
plugin.current_popup = nil

-- 6. Lookup history: opens KeyValuePage, newest first; empty history notifies
local kv_shown
package.loaded["ui/widget/keyvaluepage"] = { new = function(_, o) kv_shown = o return o end }
package.loaded["datastorage"] = { getSettingsDir = function() return "/tmp" end }
local history
package.loaded["luadata"] = { open = function()
    return { readSetting = function() return history end }
end }
history = {}
kv_shown = nil
plugin:runAction(C.ACTION_LOOKUP_HISTORY, fake_dict, "x", noop)
T.check(kv_shown == nil, "empty history opens no page")
history = { { word = "old", time = 1, book_title = "B" }, { word = "new", time = 2, book_title = "B" } }
lookup_calls = {}
plugin:runAction(C.ACTION_LOOKUP_HISTORY, fake_dict, "x", noop)
T.check(kv_shown and kv_shown.kv_pairs[2][2] == "new" and kv_shown.kv_pairs[3][2] == "old",
    "history lists newest first")
kv_shown.kv_pairs[2].callback()
T.check(lookup_calls[1] and lookup_calls[1].text == "new", "history entry runs lookup")

-- 7. Vocabulary Builder: event only when plugin present
local vocab_events = 0
plugin.ui = {
    handleEvent = function(_, ev)
        if ev and ev.name == "ShowVocabBuilder" then
            vocab_events = vocab_events + 1
        end
    end,
}
plugin:runAction(C.ACTION_OPEN_VOCAB, fake_dict, "x", noop)
T.check(vocab_events == 0, "Vocab action is safe when plugin is unavailable")
plugin.ui.vocabbuilder = {}
plugin:runAction(C.ACTION_OPEN_VOCAB, fake_dict, "x", noop)
T.check(vocab_events == 1, "Vocab action fires ShowVocabBuilder when available")

-- 8. Add Note and Settings actions: hidden by default, wired in runAction and runSmallMenuAction
do
    local note_sp = C.ACTION_BY_ID[C.SMALL_MENU_ACTION_ADD_NOTE]
    local settings_sp = C.ACTION_BY_ID[C.ACTION_SETTINGS]
    T.check(note_sp and note_sp.default_hidden == true, "Add Note is hidden by default")
    T.check(settings_sp and settings_sp.default_hidden == true, "Settings is hidden by default")
    T.check(newPlugin():isActionVisible(C.SMALL_MENU_ACTION_ADD_NOTE) == false, "Add Note not visible by default")
    T.check(newPlugin():isActionVisible(C.ACTION_SETTINGS) == false, "Settings not visible by default")

    local note_calls, menu_calls = 0, 0
    plugin.addNoteForSelection = function() note_calls = note_calls + 1; return true end
    plugin.onFloatDictOpenMenu = function() menu_calls = menu_calls + 1; return true end
    close_all_calls = 0
    action_menu_closed = 0

    plugin:runAction(C.SMALL_MENU_ACTION_ADD_NOTE, fake_dict, "x", noop)
    T.check(note_calls == 1 and close_all_calls == 1, "runAction(Add Note) closes cards and calls addNoteForSelection")

    plugin:runAction(C.ACTION_SETTINGS, fake_dict, "x", noop)
    T.check(menu_calls == 1 and close_all_calls == 2, "runAction(Settings) closes cards and calls onFloatDictOpenMenu")

    plugin:runSmallMenuAction(C.ACTION_SETTINGS, fake_dict, "x", "x", noop)
    T.check(menu_calls == 2 and close_all_calls == 3, "runSmallMenuAction(Settings) closes all cards and calls onFloatDictOpenMenu")

    -- Small menu Note/Highlight close both action menu and dict cards with skip_anim = true
    -- while keeping selection_snapshot intact; Save keeps the dict card open.
    local close_all_args = {}
    local saved_close_all = plugin.closeAllCards
    local saved_close_menu = plugin.closeActionMenu
    local menu_close_calls = 0
    local save_calls = 0
    plugin.selection_snapshot = { selected_text = { pos0 = 1, pos1 = 2, sboxes = { { x = 1, y = 2, w = 3, h = 4 } } } }
    plugin.closeAllCards = function(_, invoke_cbs, skip_anim)
        table.insert(close_all_args, { invoke_cbs = invoke_cbs, skip_anim = skip_anim })
    end
    plugin.closeActionMenu = function() menu_close_calls = menu_close_calls + 1 end
    plugin.addSelectionToWordReview = function() save_calls = save_calls + 1; return true end
    plugin:runSmallMenuAction(C.SMALL_MENU_ACTION_ADD_NOTE, fake_dict, "x", "x", noop)
    T.check(#close_all_args == 1 and close_all_args[1].invoke_cbs == false and close_all_args[1].skip_anim == true
        and plugin.selection_snapshot ~= nil and note_calls == 2,
        "runSmallMenuAction(Note) calls closeAllCards(false, true) and preserves selection_snapshot")
    plugin:runSmallMenuAction(C.ACTION_VOCABULARY, fake_dict, "x", "x", noop)
    T.check(#close_all_args == 1 and menu_close_calls == 1 and save_calls == 1,
        "runSmallMenuAction(Save) closes only small menu and keeps dictionary card open")
    plugin.closeAllCards = saved_close_all
    plugin.closeActionMenu = saved_close_menu

    -- Real closeActionMenu guarantees UIManager:close even if animateClose throws,
    -- and bumps _action_menu_token when skip_anim = true.
    local Preview = dofile(T.plugin .. "/modules/preview.lua")
    local PreviewPlugin = {}
    PreviewPlugin.__index = PreviewPlugin
    Preview.attach(PreviewPlugin)
    local anim_mod = package.loaded["floatingdictionary.modules/animation"]
    local orig_animate_close = anim_mod.animateClose
    local uim = package.loaded["ui/uimanager"]
    local orig_uim_close = uim.close
    local closed_menu_widgets = {}
    uim.close = function(_, w) table.insert(closed_menu_widgets, w) end
    anim_mod.animateClose = function() error("wipe failed") end
    local real_menu_plugin = setmetatable({}, PreviewPlugin)
    local dummy_menu = { id = "small_menu" }
    real_menu_plugin.action_menu_popup = dummy_menu
    real_menu_plugin:closeActionMenu(false)
    T.check(real_menu_plugin.action_menu_popup == nil and #closed_menu_widgets == 1 and closed_menu_widgets[1] == dummy_menu,
        "closeActionMenu guarantees UIManager:close fallback when animateClose errors")
    local prev_token = real_menu_plugin._action_menu_token or 0
    real_menu_plugin.action_menu_popup = dummy_menu
    real_menu_plugin:closeActionMenu(true)
    T.check(real_menu_plugin.action_menu_popup == nil and #closed_menu_widgets == 2
        and (real_menu_plugin._action_menu_token or 0) == prev_token + 1,
        "closeActionMenu(true) closes directly and bumps _action_menu_token")
    anim_mod.animateClose = orig_animate_close
    uim.close = orig_uim_close
end

-- 9. Compact top-aligned Edit note dialog (showCompactNoteDialog + addNoteForSelection)
do
    local prev_event = package.loaded["ui/event"]
    local prev_event_new = prev_event and rawget(prev_event, "new")
    local prev_device = package.loaded["device"]
    local prev_device_screen = prev_device and prev_device.screen
    local prev_geom = package.loaded["ui/geometry"]
    local prev_cc = package.loaded["ui/widget/container/centercontainer"]
    local prev_tc = package.loaded["ui/widget/container/topcontainer"]
    local prev_vg = package.loaded["ui/widget/verticalgroup"]
    local prev_bad_vg = package.loaded["ui/widget/container/verticalgroup"]
    local prev_vs = package.loaded["ui/widget/verticalspan"]
    local prev_uim = package.loaded["ui/uimanager"]
    local prev_uim_schedule = prev_uim.scheduleIn
    local prev_uim_dirty = prev_uim.setDirty
    local orig_input_dialog = package.loaded["ui/widget/inputdialog"]

    local screen_w, screen_h, scale = 600, 800, 1
    local scheduled = {}
    local dirty_calls = {}
    local events_fired = {}
    local pdf_calls = {}
    local removed_indices = {}
    local last_note_dlg = nil

    if prev_event then
        prev_event.new = function(_, name, data) return { name = name, data = data } end
    end
    local mock_screen = {
        getWidth = function() return screen_w end,
        getHeight = function() return screen_h end,
        scaleBySize = function(_, v) return math.floor(v * scale + 0.5) end,
    }
    if prev_device then
        prev_device.screen = mock_screen
    else
        package.loaded["device"] = { screen = mock_screen }
    end
    package.loaded["ui/geometry"] = { new = function(_, o) return o end }
    package.loaded["ui/widget/container/centercontainer"] = { new = function(_, o) o._kind = "center"; return o end }
    package.loaded["ui/widget/container/topcontainer"] = { new = function(_, o) o._kind = "top"; return o end }
    package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) o._kind = "vgroup"; return o end }
    package.loaded["ui/widget/container/verticalgroup"] = {
        new = function() error("wrong require path: ui/widget/container/verticalgroup") end,
    }
    package.loaded["ui/widget/verticalspan"] = { new = function(_, o) o._kind = "vspan"; return o end }
    prev_uim.scheduleIn = function(_, _delay, fn) table.insert(scheduled, fn) end
    prev_uim.setDirty = function(_, target, mode) table.insert(dirty_calls, { target = target, mode = mode }) end

    -- Attach extend + init onto cached InputDialog table (actions.lua already captured it)
    orig_input_dialog.init = function(self)
        self.screen_width = screen_w
        self.screen_height = screen_h
        self.keyboard_visible = true
        self._input_widget = { getKeyboardDimen = function() return { h = 300 } end }
        self.dialog_frame = { getSize = function() return { w = self.width, h = 240 } end }
        self[1] = { _kind = "original_center" }
    end
    orig_input_dialog.extend = function(base, sub)
        sub = sub or {}
        sub.__index = sub
        setmetatable(sub, { __index = base })
        sub.new = function(cls, opts)
            local obj = setmetatable({}, cls)
            local text = opts.input or ""
            for k, v in pairs(opts) do obj[k] = v end
            obj.keyboard_shown = false
            obj.getInputText = function() return text end
            obj.addTextToInput = function(_, s) text = text .. s end
            obj.onShowKeyboard = function(self) self.keyboard_shown = true end
            if obj.init then obj:init() end
            last_note_dlg = obj
            return obj
        end
        return sub
    end

    local anno = {
        page = "p1",
        text = "selected phrase",
        drawer = "lighten",
        note = nil,
    }
    local fake_ui = {
        dialog = { id = "reader" },
        annotation = { annotations = { [3] = anno } },
        bookmark = {
            getBookmarkPageString = function(_, p) return p == "p1" and "42" or "?" end,
            removeItemByIndex = function(_, idx) table.insert(removed_indices, idx) end,
        },
        handleEvent = function(_, ev) table.insert(events_fired, ev) end,
    }
    local native_edit_calls = 0
    local ReaderHighlightProto = {
        editNote = function(_, idx, is_new, txt)
            native_edit_calls = native_edit_calls + 1
            return idx, is_new, txt
        end,
    }
    ReaderHighlightProto.__index = ReaderHighlightProto
    local fake_hl = setmetatable({
        ui = fake_ui,
        dialog = fake_ui.dialog,
        view = { highlight = { note_mark = true } },
        selected_text = { pos0 = 1, pos1 = 2 },
        writePdfAnnotation = function(_, kind, item, content)
            table.insert(pdf_calls, { kind = kind, item = item, content = content })
        end,
        addNote = function(hl_self, text)
            hl_self:editNote(3, true, text)
        end,
    }, ReaderHighlightProto)

    local note_plugin = newPlugin()
    note_plugin.restoreSelection = function() return fake_hl end

    -- Run addNoteForSelection -> real highlight:addNote() -> intercepted instance editNote -> showCompactNoteDialog
    local ok = note_plugin:addNoteForSelection({}, nil)
    T.check(ok == true and #scheduled == 1, "addNoteForSelection schedules highlight:addNote()")
    scheduled[1]()
    T.check(rawget(fake_hl, "editNote") == nil and native_edit_calls == 0,
        "instance editNote override is restored immediately on first invocation")

    T.check(last_note_dlg ~= nil, "compact Edit note dialog opened")
    T.check(last_note_dlg.title == "Edit note" and last_note_dlg.description == "Page 42",
        "Edit note dialog sets localized title and compact page description")
    T.check(last_note_dlg.width == math.floor(600 * 0.88),
        "Edit note dialog width is 88% of screen width")
    T.check(last_note_dlg.text_height == 150,
        "Edit note dialog text_height is 150dp on 800dp screen")
    T.check(last_note_dlg.use_available_height == false,
        "Edit note dialog disables use_available_height")
    T.check(last_note_dlg.keyboard_shown == true,
        "Edit note dialog opens the virtual keyboard")
    T.check(last_note_dlg[1] and last_note_dlg[1]._kind == "top" and last_note_dlg[1].dimen.h == 500,
        "Edit note dialog wraps content in TopContainer above virtual keyboard")
    T.check(last_note_dlg[1][1] and last_note_dlg[1][1][1] and last_note_dlg[1][1][1].width == 18,
        "Edit note dialog uses compact top margin")

    -- Re-init simulates keyboard toggle: must keep TopContainer alignment
    last_note_dlg:init()
    T.check(last_note_dlg[1]._kind == "top",
        "Edit note dialog stays top-aligned after init/reinit")

    -- Paste appends highlighted text
    local btn_row = last_note_dlg.buttons[1]
    T.check(btn_row[2].enabled == true, "Paste button enabled when annotation has text")
    btn_row[2].callback()
    T.check(last_note_dlg:getInputText() == "selected phrase",
        "Paste appends highlighted annotation text")

    -- Save persists note, updates PDF annotation, fires AnnotationsModified, refreshes note_mark
    btn_row[3].callback()
    T.check(anno.note == "selected phrase", "Save persists note onto annotation")
    T.check(#pdf_calls == 1 and pdf_calls[1].kind == "content" and pdf_calls[1].content == "selected phrase",
        "Save writes PDF annotation content")
    T.check(#events_fired == 1 and events_fired[1].name == "AnnotationsModified"
        and events_fired[1].data.nb_highlights_added == -1
        and events_fired[1].data.nb_notes_added == 1,
        "Save emits AnnotationsModified switching highlight -> note")
    T.check(#dirty_calls == 1 and dirty_calls[1].mode == "ui",
        "Save refreshes note marker when enabled")

    -- Cancel removes the newly saved highlight when is_new_note = true
    -- (prefers deleteHighlight so PDF annotations and e-ink ghosting are cleared)
    anno.note = nil
    dirty_calls = {}
    local deleted_indices = {}
    fake_hl.deleteHighlight = function(_, idx) table.insert(deleted_indices, idx) end
    note_plugin:showCompactNoteDialog(fake_hl, 3, true)
    last_note_dlg.buttons[1][1].callback()
    T.check(#deleted_indices == 1 and deleted_indices[1] == 3,
        "Cancel calls highlight:deleteHighlight when is_new_note is true")

    -- Fallback when deleteHighlight is absent: removeItemByIndex + setDirty
    fake_hl.deleteHighlight = nil
    removed_indices = {}
    dirty_calls = {}
    note_plugin:showCompactNoteDialog(fake_hl, 3, true)
    last_note_dlg.buttons[1][1].callback()
    T.check(#removed_indices == 1 and removed_indices[1] == 3
        and #dirty_calls == 1 and dirty_calls[1].mode == "ui",
        "Cancel fallback removes highlight and marks reader dirty")

    -- Paste is disabled and safely no-ops when annotation text is nil or empty
    anno.text = nil
    note_plugin:showCompactNoteDialog(fake_hl, 3, false)
    T.check(last_note_dlg.buttons[1][2].enabled == false, "Paste disabled when anno.text is nil")
    last_note_dlg.buttons[1][2].callback()
    anno.text = ""
    note_plugin:showCompactNoteDialog(fake_hl, 3, false)
    T.check(last_note_dlg.buttons[1][2].enabled == false, "Paste disabled when anno.text is empty")
    anno.text = "selected phrase"

    -- Cancel preserves existing highlight when editing existing note (is_new_note = false)
    removed_indices = {}
    anno.note = "keep me"
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, "extra")
    T.check(last_note_dlg.input == "keep me\n\nextra",
        "showCompactNoteDialog appends new_note text to existing note")
    last_note_dlg.buttons[1][1].callback()
    T.check(#removed_indices == 0,
        "Cancel does NOT remove highlight when editing existing note")

    -- Async prompt flow (highlight_prompt set): editNote stays active until invoked, then restores
    local prev_hl_prompt = G_reader_settings:readSetting("highlight_prompt")
    G_reader_settings:saveSetting("highlight_prompt", "color")
    local pending_prompt_cb
    fake_hl.addNote = function(hl_self, text)
        pending_prompt_cb = function() hl_self:editNote(3, true, text) end
    end
    scheduled = {}
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(type(rawget(fake_hl, "editNote")) == "function",
        "override stays active while waiting for async highlight prompt")
    pending_prompt_cb()
    T.check(rawget(fake_hl, "editNote") == nil and last_note_dlg ~= nil,
        "async prompt triggers compact dialog and restores editNote")

    -- Safety timer restores editNote if async highlight prompt is cancelled/never invokes editNote
    fake_hl.addNote = function() end
    scheduled = {}
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(type(rawget(fake_hl, "editNote")) == "function" and #scheduled == 2,
        "async prompt schedules safety timer to restore editNote")
    scheduled[2]()
    T.check(rawget(fake_hl, "editNote") == nil,
        "safety timer restores editNote when async prompt never fires")
    G_reader_settings:saveSetting("highlight_prompt", prev_hl_prompt)

    -- Silent early return from addNote() without highlight_prompt restores editNote immediately
    fake_hl.addNote = function() end
    scheduled = {}
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(rawget(fake_hl, "editNote") == nil,
        "editNote override is restored immediately when addNote() returns without calling editNote")

    -- Error inside addNote() still restores editNote
    fake_hl.addNote = function() error("boom") end
    scheduled = {}
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(rawget(fake_hl, "editNote") == nil,
        "editNote override is restored if addNote() errors")

    -- Short screen with sufficient avail_h clamps text_height to 22% of screen height
    local prev_init_for_short = orig_input_dialog.init
    screen_w, screen_h = 800, 500
    orig_input_dialog.init = function(self)
        self.screen_width = screen_w
        self.screen_height = screen_h
        self.keyboard_visible = true
        self._input_widget = { getKeyboardDimen = function() return { h = 200 } end }
        self.dialog_frame = { getSize = function() return { w = self.width, h = 240 } end }
        self[1] = { _kind = "original_center" }
    end
    anno.note = nil
    note_plugin:showCompactNoteDialog(fake_hl, 3, true)
    T.check(last_note_dlg.text_height == 110,
        "Edit note text_height clamps to 22% on shorter screens")
    orig_input_dialog.init = prev_init_for_short

    -- Blank Save clears existing note and switches note -> highlight
    anno.note = "existing"
    events_fired = {}
    pdf_calls = {}
    note_plugin:showCompactNoteDialog(fake_hl, 3, false)
    last_note_dlg.getInputText = function() return "" end
    last_note_dlg.buttons[1][3].callback()
    T.check(anno.note == nil and #pdf_calls == 1 and pdf_calls[1].content == ""
        and #events_fired == 1 and events_fired[1].data.nb_notes_added == -1
        and events_fired[1].data.nb_highlights_added == 1,
        "blank Save clears note and emits note -> highlight event")

    -- Fallback to native highlight:addNote when editNote/bookmark/annotation APIs are absent
    local fallback_called = 0
    scheduled = {}
    note_plugin.restoreSelection = function()
        return {
            selected_text = { pos0 = 1, pos1 = 2 },
            addNote = function() fallback_called = fallback_called + 1 end,
        }
    end
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(fallback_called == 1, "addNoteForSelection falls back to highlight:addNote when APIs unavailable")

    -- Smart Near-Word positioning above virtual keyboard (avail_h = 800 - 300 = 500, frame_h = 240, min_y = 18, gap = 10)
    screen_w, screen_h = 600, 800
    anno.note = nil
    anno.pboxes = nil
    local saved_pos_mode = G_reader_settings:readSetting(C.SETTING_POPUP_POSITION_MODE)
    local saved_style = G_reader_settings:readSetting(C.SETTING_POPUP_STYLE)
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, C.POPUP_POSITION_NEAR_WORD)
    G_reader_settings:saveSetting(C.SETTING_POPUP_STYLE, C.POPUP_STYLE_KINDLE)

    -- 1. Word at top (y=80, h=30 -> bottom=110): fits below (120..360 <= 490) even with Kindle style active
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 80, w = 120, h = 30 } })
    T.check(last_note_dlg[1][1][1].width == 120,
        "near_word places Edit note below top word (and ignores Kindle screen_edge clamp)")

    -- 2. Word near keyboard (y=410, h=30 -> top=410): fits above (160..400 >= 18)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 410, w = 120, h = 30 } })
    T.check(last_note_dlg[1][1][1].width == 160,
        "near_word places Edit note above word near virtual keyboard")

    -- 3. Word centered with tight avail_h (y=200, h=40): neither side fits -> pick side with more room (bottom: 260 > 200)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 200, w = 120, h = 40 } })
    T.check(last_note_dlg[1][1][1].width == 250,
        "near_word falls back to bottom anchor when centered word has more room below")

    -- 4. Word centered slightly lower (y=260, h=40): neither side fits -> pick top (260 > 200)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 260, w = 120, h = 40 } })
    T.check(last_note_dlg[1][1][1].width == 18,
        "near_word falls back to top anchor when centered word has more room above")

    -- 5. Explicit top mode pins to top_margin (18)
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, C.POPUP_POSITION_TOP)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 80, w = 120, h = 30 } })
    T.check(last_note_dlg[1][1][1].width == 18,
        "top mode pins Edit note to top margin")

    -- 5b. Explicit center mode centers Edit note above virtual keyboard ((500 - 240) / 2 = 130)
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, C.POPUP_POSITION_CENTER)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 80, w = 120, h = 30 } })
    T.check(last_note_dlg[1][1][1].width == 130,
        "center mode centers Edit note vertically above virtual keyboard")

    -- 6. Explicit bottom mode pins right above virtual keyboard (500 - 240 - 10 = 250)
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, C.POPUP_POSITION_BOTTOM)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { { x = 40, y = 410, w = 120, h = 30 } })
    T.check(last_note_dlg[1][1][1].width == 250,
        "bottom mode pins Edit note right above virtual keyboard")

    -- 7. PDF anno.pboxes are ignored without pageToScreenTransform, transformed when available
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, C.POPUP_POSITION_NEAR_WORD)
    anno.pboxes = { { x = 10, y = 20, w = 50, h = 10 } }
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, nil)
    T.check(last_note_dlg[1][1][1].width == 18,
        "raw PDF anno.pboxes are ignored when pageToScreenTransform is unavailable")
    fake_hl.view.pageToScreenTransform = function(_, page, box)
        if page == "p1" then
            return { x = box.x * 4, y = box.y * 4, w = box.w * 4, h = box.h * 3 }
        end
    end
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, nil)
    T.check(last_note_dlg[1][1][1].width == 120,
        "anno.pboxes are converted via pageToScreenTransform before positioning")
    fake_hl.view.pageToScreenTransform = nil
    anno.pboxes = nil

    -- 8. Landscape / low avail_h shrinks text_height so dialog fits above OSK
    local orig_init_mock = orig_input_dialog.init
    screen_w, screen_h = 800, 500
    orig_input_dialog.init = function(self)
        self.screen_width = 800
        self.screen_height = 500
        self.keyboard_visible = true
        self._input_widget = { getKeyboardDimen = function() return { h = 280 } end }
        local chrome_h = 160
        local h = (self.text_height or 110) + chrome_h
        self.dialog_frame = { getSize = function() return { w = self.width, h = h } end }
        self[1] = { _kind = "original_center" }
    end
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, nil)
    T.check(last_note_dlg.text_height < 110 and last_note_dlg.dialog_frame.getSize().h <= 220,
        "compact Edit note shrinks text_height to fit inside short landscape avail_h")
    orig_input_dialog.init = orig_init_mock
    screen_w, screen_h = 600, 800

    -- 8. addNoteForSelection snapshots sboxes before highlight:addNote clears selection
    fake_hl.selected_text = { pos0 = 1, pos1 = 2, sboxes = { { x = 50, y = 70, w = 100, h = 30 } } }
    fake_hl.addNote = function(hl_self, text)
        hl_self.selected_text = nil
        hl_self:editNote(3, true, text)
    end
    scheduled = {}
    note_plugin.restoreSelection = function() return fake_hl end
    note_plugin:addNoteForSelection({}, nil)
    scheduled[1]()
    T.check(last_note_dlg[1][1][1].width == 110,
        "addNoteForSelection snapshots sboxes before highlight:addNote() clears selection")

    -- 9. Invalid/empty boxes degrade cleanly to top_margin (18)
    note_plugin:showCompactNoteDialog(fake_hl, 3, false, nil, { {}, { y = 10 }, { y = 10, h = 0 } })
    T.check(last_note_dlg[1][1][1].width == 18,
        "invalid sboxes degrade cleanly to top margin")

    -- Restore settings
    G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, saved_pos_mode)
    G_reader_settings:saveSetting(C.SETTING_POPUP_STYLE, saved_style)

    -- Restore globals/modules
    orig_input_dialog.init = nil
    orig_input_dialog.extend = nil
    if prev_event then
        prev_event.new = prev_event_new
    end
    if prev_device then
        prev_device.screen = prev_device_screen
    else
        package.loaded["device"] = prev_device
    end
    package.loaded["ui/geometry"] = prev_geom
    package.loaded["ui/widget/container/centercontainer"] = prev_cc
    package.loaded["ui/widget/container/topcontainer"] = prev_tc
    package.loaded["ui/widget/verticalgroup"] = prev_vg
    package.loaded["ui/widget/container/verticalgroup"] = prev_bad_vg
    package.loaded["ui/widget/verticalspan"] = prev_vs
    prev_uim.scheduleIn = prev_uim_schedule
    prev_uim.setDirty = prev_uim_dirty
end

T.finish("test_edit_word")
