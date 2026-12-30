--[[--
Unit tests for external plugin adapters, lazy cache fingerprinting,
unified small-menu/footer dispatch, generic highlight cleanup, and dormant
ext:* persistence across plugin install/uninstall cycles.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local PLUGIN = assert(os.getenv("FLOATDICT_PLUGIN_DIR"), "FLOATDICT_PLUGIN_DIR required")
local function loadModule(rel)
    return assert(dofile(PLUGIN .. "/" .. rel))
end

local scheduled = {}
local mock_window_stack = {}
local fake_ui_manager = {
    _window_stack = mock_window_stack,
    show = function() end,
    close = function() end,
    setDirty = function() end,
    scheduleIn = function(_, delay, fn)
        scheduled[#scheduled + 1] = { delay = delay, fn = fn }
    end,
}

package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n) return tostring(args[tonumber(n)] or "") end))
    end,
}
package.loaded["ui/event"] = {
    new = function(_, name, ...)
        return { name = name, args = { ... } }
    end,
}
package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }
package.loaded["ui/uimanager"] = fake_ui_manager
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
package.loaded["ui/size"] = {
    border = { thin = 1 },
    line = { thin = 1 },
    padding = { button = 4, default = 8 },
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_BLACK = "black",
    COLOR_WHITE = "white",
    COLOR_DARK_GRAY = "dark_gray",
    COLOR_GRAY = "gray",
    COLOR_GRAY_E = "gray_e",
    Color8 = function(v) return v end,
}
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/geometry"] = { new = function(_, t) return t end }
package.loaded["ui/widget/horizontalgroup"] = { new = function(_, t) return t end }
package.loaded["ui/widget/verticalgroup"] = { new = function(_, t) return t end }
package.loaded["ui/widget/linewidget"] = { new = function(_, t) return t end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, t) return t end }
package.loaded["ui/widget/notification"] = { new = function(_, t) return t end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, field)
        local f = io.open(path, "rb")
        if f then
            f:close()
            if field == "mode" then return "file" end
            return { mode = "file" }
        end
        return nil
    end,
    dir = function() return function() return nil end end,
}
package.loaded["util"] = {}
package.loaded["ui/network/manager"] = { runWhenOnline = function(_, fn) fn() end }
package.loaded["floatingdictionary.l10n"] = { gettext = function(s) return s end }
package.loaded["floatingdictionary.wordreview"] = {}
package.loaded["floatingdictionary.modules/animation"] = {}
package.loaded["floatingdictionary.modules/overlay_widgets"] = {
    FloatingActionMenu = {},
    FloatingDictionaryButtonSettingsPopup = {},
}
package.loaded["floatingdictionary.modules/button_widgets"] = { PreviewButton = {} }
package.loaded["floatingdictionary.modules/utils"] = loadModule("modules/utils.lua")
package.loaded["floatingdictionary.modules/constants"] = loadModule("modules/constants.lua")
local ExternalPlugins = loadModule("modules/external_plugins.lua")
package.loaded["floatingdictionary.modules/external_plugins"] = ExternalPlugins
local ButtonSettings = loadModule("modules/button_settings.lua")
package.loaded["floatingdictionary.modules/button_settings"] = ButtonSettings
local Actions = loadModule("modules/actions.lua")
package.loaded["floatingdictionary.modules/actions"] = Actions

local C = package.loaded["floatingdictionary.modules/constants"]

-- Trap any attempt to require removed "assistant_viewer"
local assistant_viewer_required = false
package.preload["assistant_viewer"] = function()
    assistant_viewer_required = true
    error("assistant_viewer should not be required")
end

local function makeSettings(initial)
    local store = initial or {}
    return {
        _store = store,
        readSetting = function(_, k) return store[k] end,
        saveSetting = function(_, k, v) store[k] = v end,
        nilOrTrue = function(_, k)
            if store[k] == nil then return true end
            return store[k] == true
        end,
    }
end

local function makePlugin(native_dict_buttons, initial_settings, on_dict_buttons_ready)
    local plugin = {
        path = PLUGIN,
        ui = {
            dictionary = { _dict_buttons = native_dict_buttons or {} },
            highlight = {
                selected_text = {
                    text = "ephemeral",
                    pos0 = { page = 1, x = 10 },
                    pos1 = { page = 1, x = 40 },
                },
            },
            handleEvent = function(_, ev)
                if ev.name == "DictButtonsReady" and on_dict_buttons_ready then
                    on_dict_buttons_ready(ev.args[1], ev.args[2])
                end
                return false
            end,
        },
        getPopupBorderThickness = function() return 1 end,
        getPopupBorderColor = function() return "black" end,
    }
    ExternalPlugins.attach(plugin)
    ButtonSettings.attach(plugin)
    Actions.attach(plugin)
    plugin.notify = function() end
    plugin.clearOriginalHighlight = function(self) self._cleared = (self._cleared or 0) + 1 end
    plugin.clearSelection = function(self) self._sel_cleared = (self._sel_cleared or 0) + 1 end
    plugin.scheduleClearOriginalHighlight = function(self, dict_self)
        self:clearOriginalHighlight(dict_self)
        self:clearSelection()
    end
    plugin.closeActionMenu = function(self, skip_anim)
        self._events = self._events or {}
        self._events[#self._events + 1] = "closeActionMenu:" .. tostring(skip_anim)
    end
    plugin.closeAllCards = function(self, _, skip_anim)
        self._events = self._events or {}
        self._events[#self._events + 1] = "closeAllCards:" .. tostring(skip_anim)
    end
    _G.G_reader_settings = makeSettings(initial_settings)
    return plugin
end

-- 1. EXTERNAL_ADAPTERS matching, xray priority, false-positive guard, icons & short labels
do
    local native = {
        koassistant_ask = {
            id = "koassistant_ask",
            text = "Ask KOAssistant",
            callback = function() end,
        },
        aiassistant_explain = {
            id = "aiassistant_explain",
            text = "Explain",
            callback = function() end,
        },
        dictionary_ai_lookup = {
            id = "dictionary_ai_lookup",
            text = "Dictionary AI",
            callback = function() end,
        },
        assistant_dictionary = {
            id = "assistant_dictionary",
            menu_text = "Dictionary (AI)",
            text = "Dictionary (AI)",
            _plugin_dir = "assistant",
            callback = function() end,
        },
        assistant_wikipedia = {
            id = "assistant_wikipedia",
            menu_text = "Wikipedia (AI)",
            text = "Wikipedia (AI)",
            callback = function() end,
        },
        assistant_term_xray = {
            id = "assistant_term_xray",
            menu_text = "Term X-Ray (AI)",
            text = "Term X-Ray (AI)",
            _plugin_dir = "assistant",
            callback = function() end,
        },
        detail_lookup = {
            id = "detail_lookup",
            text = "Detail explain",
            callback = function() end,
        },
        llm_notes = {
            id = "llm_notes",
            text = "LLM Notes",
            callback = function() end,
        },
        mystery_action = {
            id = "mystery_action",
            text = "Mystery",
            callback = function() end,
        },
    }
    local p = makePlugin(native)
    local actions = p:getExternalActions()
    T.check(#actions == 9, "all 9 native _dict_buttons discovered without wrapper")

    local by_id = p._ext_actions_by_id
    T.check(by_id["ext:koassistant_ask"].source_plugin == "KOAssistant",
        "koassistant adapter resolves KOAssistant plugin name")
    T.check(by_id["ext:koassistant_ask"].keep_highlight_on_open == true,
        "koassistant keeps highlight while viewer opens")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_ask") == "AI",
        "koassistant maps to AI icon basename")
    T.check(by_id["ext:koassistant_ask"].short_label == "AI"
        and p:getActionButtonLabel(by_id["ext:koassistant_ask"]) == "AI",
        "koassistant uses compact AI short/footer label")

    T.check(by_id["ext:aiassistant_explain"].source_plugin == "AI Assistant"
        and p:getDefaultBundleIconBasename("ext:aiassistant_explain") == "AI",
        "aiassistant adapter resolves AI Assistant and AI icon")

    T.check(by_id["ext:dictionary_ai_lookup"].source_plugin == "AI Dictionary"
        and p:getDefaultBundleIconBasename("ext:dictionary_ai_lookup") == "AI"
        and by_id["ext:dictionary_ai_lookup"].short_label == "AI Dict",
        "dictionaryAI adapter resolves AI Dictionary, AI icon, and AI Dict label")

    T.check(by_id["ext:assistant_dictionary"].short_label == "Dict (AI)"
        and p:getActionButtonLabel(by_id["ext:assistant_dictionary"]) == "Ast-D",
        "assistant_dictionary uses Dict (AI) / Ast-D to avoid collision with AI Dictionary")

    T.check(by_id["ext:assistant_wikipedia"].short_label == "Wiki (AI)"
        and p:getActionButtonLabel(by_id["ext:assistant_wikipedia"]) == "Ast-W",
        "assistant_wikipedia uses compact Wiki (AI) / Ast-W labels")

    T.check(p:getDefaultBundleIconBasename("ext:assistant_term_xray") == "X-Ray"
        and by_id["ext:assistant_term_xray"].source_plugin == "AI Assistant"
        and by_id["ext:assistant_term_xray"].keep_highlight_on_open == true
        and by_id["ext:assistant_term_xray"].short_label == "X-Ray",
        "assistant_term_xray keeps X-Ray icon/label priority and AI Assistant source")

    T.check(p:getDefaultBundleIconBasename("ext:llm_notes") == "AI",
        "generic LLM token maps to AI icon")

    T.check(p:getDefaultBundleIconBasename("ext:detail_lookup") == nil
        and by_id["ext:detail_lookup"].source_plugin == nil,
        "substring 'ai' in detail/explain does not falsely match AI adapter")

    T.check(p:getActionIconSpec("ext:koassistant_ask").icon_file:find("/AI.svg$", 1) ~= nil,
        "Line icon set resolves AI.svg for koassistant")
    p.getIconSet = function() return C.ICON_SET_DUOTONE end
    p.plugin_icon_cache = {}
    T.check(p:getActionIconSpec("ext:koassistant_ask").icon_file:find("/AI %(Duotone%).svg$", 1) ~= nil,
        "Duotone icon set resolves AI (Duotone).svg for koassistant")

    -- All newly discovered external buttons default to hidden on the main bar
    for _, action in ipairs(actions) do
        T.check(p:isActionVisible(action.id) == false,
            action.id .. " defaults to hidden on the main bar")
    end

    -- Custom folder icon matching uses adapter basename "AI"
    local lfs = package.loaded["libs/libkoreader-lfs"]
    local orig_attr, orig_dir = lfs.attributes, lfs.dir
    local custom_dir = "/tmp/floatdict_ext_custom_test"
    os.execute('rm -rf "' .. custom_dir .. '" && mkdir -p "' .. custom_dir .. '"')
    local f = assert(io.open(custom_dir .. "/ai.svg", "wb"))
    f:write("<svg/>")
    f:close()
    lfs.attributes = function(path, field)
        if path == custom_dir or path == custom_dir .. "/ai.svg" then
            local mode = path == custom_dir and "directory" or "file"
            if field == "mode" then return mode end
            return { mode = mode }
        end
        return orig_attr(path, field)
    end
    lfs.dir = function(path)
        if path == custom_dir then
            local entries = { ".", "..", "ai.svg" }
            local i = 0
            return function() i = i + 1; return entries[i] end
        end
        return orig_dir(path)
    end
    p.getIconSet = function() return C.ICON_SET_CUSTOM end
    p.getCustomIconsDirOverride = function() return custom_dir end
    p.plugin_icon_cache = {}
    T.check(p:getActionIconSpec("ext:koassistant_ask").icon_file == custom_dir .. "/ai.svg",
        "Custom icon folder auto-matches ai.svg via AI adapter")
    lfs.attributes, lfs.dir = orig_attr, orig_dir
    os.execute('rm -rf "' .. custom_dir .. '"')
end

-- 2. Fingerprint cache invalidation picks up late-registered buttons automatically
do
    local native = {
        wordreference = { id = "wordreference", text = "WordReference", callback = function() end },
    }
    local broadcasts = 0
    local p = makePlugin(native, nil, function() broadcasts = broadcasts + 1 end)
    T.check(#p:getExternalActions() == 1 and broadcasts == 1,
        "initial discovery broadcasts DictButtonsReady once")
    T.check(#p:getExternalActions() == 1 and broadcasts == 1,
        "unchanged _dict_buttons fingerprint hits cache without re-broadcasting")

    -- Simulate assistant.koplugin completing ensureReady() after first lookup
    native.assistant_dictionary = {
        id = "assistant_dictionary",
        text = "Dictionary (AI)",
        callback = function() end,
    }
    T.check(#p:getExternalActions() == 2 and broadcasts == 2,
        "new entry in _dict_buttons invalidates fingerprint cache automatically")

    -- genSmallMenuButtonsMenu and showSmallMenuButtonsPopup force cache clear
    p:genSmallMenuButtonsMenu()
    T.check(broadcasts == 3, "genSmallMenuButtonsMenu refreshes external discovery")
end

-- 3. fake_popup exposes pos0/pos1, unified runSmallMenuAction works with Other plugins OFF,
--    runs callback BEFORE closeAllCards, respects disabled, and avoids assistant_viewer
do
    local captured_popup
    local disabled_called = false
    local p
    local native = {
        assistant_dictionary = {
            id = "assistant_dictionary",
            text = "Dictionary (AI)",
            show_func = function() return false end, -- hidden in native popup settings
            callback = function(popup)
                captured_popup = popup
                p._events[#p._events + 1] = "callback"
            end,
        },
        xray_disabled = {
            id = "xray_disabled",
            text = "X-Ray",
            enable_func = function(popup) return popup.word ~= "blocked" end,
            callback = function() disabled_called = true end,
        },
    }
    p = makePlugin(native, {
        [C.SETTING_SHOW_EXTERNAL_BUTTONS] = false,
        floatingdictionary_external_buttons_visibility = { assistant_dictionary = true },
    })
    p:getExternalActions()

    -- Main bar hides ext:* when Other plugins is OFF
    local bar_has_ext = false
    for _, a in ipairs(p:getVisibleActions()) do
        if a.kind == "external_button" then bar_has_ext = true end
    end
    T.check(not bar_has_ext, "Other plugins OFF hides ext:* from main dictionary bar")

    -- Small menu menu still offers ext:* candidates even with Other plugins OFF
    local sm_menu = p:genSmallMenuButtonsMenu()
    local saw_sm_assistant = false
    for _, item in ipairs(sm_menu) do
        if item.text == "Dictionary (AI)" then saw_sm_assistant = true end
    end
    T.check(saw_sm_assistant, "Small menu still lists ext:* when Other plugins is OFF")

    -- Tapping ext:* in small menu executes callback while cards live, then closes cards
    p._events = {}
    p:runSmallMenuAction("ext:assistant_dictionary", {}, "ephemeral", "ephemeral", function() end, nil, { { word = "ephemeral" } }, {})
    T.check(captured_popup ~= nil, "runSmallMenuAction executes ext:* even when Other plugins is OFF and show_func is false")
    T.check(captured_popup.pos0 and captured_popup.pos0.x == 10
        and captured_popup.pos1 and captured_popup.pos1.x == 40,
        "fake_popup exposes pos0 and pos1 from active highlight/selection")
    T.check(p._events[1] == "callback" and p._events[2] == "closeAllCards:true",
        "runSmallMenuAction runs callback before closeAllCards(false, true)")
    T.check(not assistant_viewer_required,
        "assistant_viewer is never required for AI highlight cleanup")

    -- Disabled ext:* button does not fire callback and leaves dictionary card open
    p._events = {}
    p:runSmallMenuAction("ext:xray_disabled", {}, "blocked", "blocked", function() end, nil, { { word = "blocked" } }, {})
    T.check(not disabled_called and p._events[1] == "closeActionMenu:true" and #p._events == 1,
        "disabled ext:* button skips callback and closes only small menu")
end

-- 4. armExternalHighlightCleanup tracks _window_stack, handles replacement popup, resets attempts
do
    scheduled = {}
    mock_window_stack = {}
    fake_ui_manager._window_stack = mock_window_stack
    local p = makePlugin({})
    local before = {}
    p:armExternalHighlightCleanup({}, before, { keep_highlight_on_open = true })
    T.check(#scheduled == 1, "armExternalHighlightCleanup schedules initial poll")

    -- Simulate loading Trapper popup appearing
    local trapper = { onCloseWidget = function() end }
    mock_window_stack[1] = { widget = trapper }
    local initial_poll = table.remove(scheduled, 1)
    initial_poll.fn()
    T.check(trapper._floatingdictionary_watch == true, "cleanup watches newly opened loading widget")

    -- Close Trapper and open actual ResultViewer before replacement re-check
    mock_window_stack[1] = nil
    trapper:onCloseWidget()
    local viewer = { onCloseWidget = function() end }
    mock_window_stack[1] = { widget = viewer }
    T.check(#scheduled == 1, "closing loading popup schedules replacement re-check")
    table.remove(scheduled, 1).fn()
    T.check(viewer._floatingdictionary_watch == true and (p._cleared or 0) == 0,
        "replacement viewer is watched without clearing highlight early")

    -- Close ResultViewer with nothing else left -> clears highlight
    mock_window_stack[1] = nil
    viewer:onCloseWidget()
    table.remove(scheduled, 1).fn()
    T.check(p._cleared == 1 and p._sel_cleared == 1,
        "closing final plugin window clears highlight and selection")

    -- Without any popup, keep_highlight_on_open waits 20 retries before clearing
    scheduled = {}
    mock_window_stack = {}
    fake_ui_manager._window_stack = mock_window_stack
    local p2 = makePlugin({})
    p2:armExternalHighlightCleanup({}, {}, { keep_highlight_on_open = true })
    local ticks = 0
    while #scheduled > 0 do
        ticks = ticks + 1
        table.remove(scheduled, 1).fn()
        if ticks > 30 then break end
    end
    T.check(ticks == 20 and p2._cleared == 1,
        "keep_highlight_on_open polls 20 times before fallback cleanup (got " .. ticks .. ")")
end

-- 5. Dormant ext:* IDs survive uninstall/reorder/reinstall in both order and small menu
do
    local native = {
        koassistant_ask = { id = "koassistant_ask", text = "Ask KOAssistant", callback = function() end },
    }
    local p = makePlugin(native, {
        [C.SETTING_ACTIONS_ORDER] = {
            C.ACTION_NAV_PREV,
            "ext:koassistant_ask",
            C.ACTION_HIGHLIGHT,
            C.ACTION_SEARCH_BOOK,
        },
        [C.SETTING_SMALL_MENU_BUTTONS] = {
            C.ACTION_HIGHLIGHT,
            "ext:koassistant_ask",
            C.SMALL_MENU_ACTION_ADD_NOTE,
        },
    })
    p:getExternalActions()
    T.check(p:getActionOrderSetting()[2] == "ext:koassistant_ask",
        "installed ext:koassistant_ask appears at saved slot 2")
    T.check(p:getSmallMenuButtonIds()[2] == "ext:koassistant_ask",
        "installed ext:koassistant_ask appears at saved small-menu slot 2")

    -- Uninstall plugin temporarily
    native.koassistant_ask = nil
    p._ext_actions = nil
    p:getExternalActions()
    T.check(p:getActionOrderSetting()[2] ~= "ext:koassistant_ask",
        "active order omits uninstalled ext:*")
    T.check(#p:getSmallMenuButtonIds() == 2,
        "active small menu omits uninstalled ext:*")

    -- Reorder built-in buttons while plugin is absent
    p:moveAction(C.ACTION_HIGHLIGHT, 1)
    p:moveSmallMenuButton(C.ACTION_HIGHLIGHT, 1)
    local raw_order = _G.G_reader_settings:readSetting(C.SETTING_ACTIONS_ORDER)
    local raw_sm = _G.G_reader_settings:readSetting(C.SETTING_SMALL_MENU_BUTTONS)
    local found_order, found_sm = false, false
    for _, id in ipairs(raw_order) do
        if id == "ext:koassistant_ask" then found_order = true end
    end
    for _, id in ipairs(raw_sm) do
        if id == "ext:koassistant_ask" then found_sm = true end
    end
    T.check(found_order, "reordering main bar buttons preserves dormant ext:* in SETTING_ACTIONS_ORDER")
    T.check(found_sm, "reordering small menu buttons preserves dormant ext:* in SETTING_SMALL_MENU_BUTTONS")

    -- Dormant ext:* does not block filling all 5 active small-menu slots
    p:toggleSmallMenuButton(C.ACTION_VOCABULARY)
    p:toggleSmallMenuButton(C.ACTION_WIKIPEDIA)
    p:toggleSmallMenuButton(C.ACTION_TRANSLATE)
    T.check(#p:getSmallMenuButtonIds() == C.SMALL_MENU_MAX_BUTTONS,
        "dormant ext:* does not block filling all 5 active small-menu slots")

    -- Reinstall plugin: order restores saved slot 2, small menu stays capped at 5
    native.koassistant_ask = { id = "koassistant_ask", text = "Ask KOAssistant", callback = function() end }
    p._ext_actions = nil
    p:getExternalActions()
    T.check(p:getActionOrderSetting()[2] == "ext:koassistant_ask",
        "reinstalled ext:koassistant_ask restores exact slot 2 in main bar order")
    T.check(#p:getSmallMenuButtonIds() == C.SMALL_MENU_MAX_BUTTONS,
        "reinstalled ext:koassistant_ask never overflows 5-button small menu cap")
end

-- 6. AI_Dictionary.koplugin ("benedict") highlight-dialog-only discovery, filtering,
--    adapter metadata, fingerprint invalidation, and live-selection execution
do
    local p
    local query_calls = {}
    local hl_buttons = {
        ["02_highlight"] = function()
            return { text = "Highlight", callback = function() end }
        end,
        ["assistant_01_ask"] = function()
            return { text = "Ask (AI)", callback = function() end }
        end,
        aidictionary_1 = function(hl)
            return {
                text = "AI Explain",
                enabled = true,
                callback = function()
                    query_calls[#query_calls + 1] = {
                        title = "AI Explain",
                        text = hl and hl.selected_text and hl.selected_text.text or nil,
                    }
                    p._events[#p._events + 1] = "aidict_callback"
                end,
            }
        end,
        aidictionary_2 = function(hl)
            return {
                text = "AI Simplify",
                enabled = true,
                callback = function()
                    query_calls[#query_calls + 1] = {
                        title = "AI Simplify",
                        text = hl and hl.selected_text and hl.selected_text.text or nil,
                    }
                end,
            }
        end,
        aidictionary_3 = function(hl)
            return {
                text = "AI Dictionary",
                enabled = true,
                callback = function()
                    query_calls[#query_calls + 1] = {
                        title = "AI Dictionary",
                        text = hl and hl.selected_text and hl.selected_text.text or nil,
                    }
                end,
            }
        end,
    }
    p = makePlugin({}, {
        [C.SETTING_SHOW_EXTERNAL_BUTTONS] = false, -- small menu must still list & run
    })
    p.ui.highlight._highlight_buttons = hl_buttons

    local actions = p:getExternalActions()
    T.check(#actions == 3,
        "AI_Dictionary highlight-dialog harvest finds 3 aidictionary_* actions and ignores KOReader/Assistant built-ins")
    local by_id = p._ext_actions_by_id
    T.check(by_id["ext:aidictionary_1"].label == "AI Explain"
        and by_id["ext:aidictionary_1"].source_plugin == "AI Dictionary"
        and by_id["ext:aidictionary_1"].short_label == "AI Explain"
        and p:getActionButtonLabel(by_id["ext:aidictionary_1"]) == "AID-E"
        and by_id["ext:aidictionary_1"].keep_highlight_on_open == true
        and p:getDefaultBundleIconBasename("ext:aidictionary_1") == "AI",
        "aidictionary_1 maps to AI Dictionary, AI Explain/AID-E, AI icon, keep_highlight_on_open")
    T.check(by_id["ext:aidictionary_2"].short_label == "AI Simplify"
        and p:getActionButtonLabel(by_id["ext:aidictionary_2"]) == "AID-S",
        "aidictionary_2 maps to AI Simplify / AID-S")
    T.check(by_id["ext:aidictionary_3"].short_label == "AI Dict"
        and p:getActionButtonLabel(by_id["ext:aidictionary_3"]) == "AID-D",
        "aidictionary_3 maps to AI Dict / AID-D")
    T.check(p:isActionVisible("ext:aidictionary_1") == false
        and p:isActionVisible("ext:aidictionary_2") == false
        and p:isActionVisible("ext:aidictionary_3") == false,
        "AI_Dictionary buttons default to hidden on the main bar")

    -- Small menu lists and executes AI_Dictionary even with Other plugins OFF
    local sm_menu = p:genSmallMenuButtonsMenu()
    local saw_explain, saw_simplify, saw_dict = false, false, false
    for _, item in ipairs(sm_menu) do
        if item.text == "AI Explain" then saw_explain = true end
        if item.text == "AI Simplify" then saw_simplify = true end
        if item.text == "AI Dictionary" then saw_dict = true end
    end
    T.check(saw_explain and saw_simplify and saw_dict,
        "Small menu offers all 3 AI_Dictionary actions even with Other plugins OFF")

    -- Small menu Selected list uses "Action (Plugin)" and "AI Dictionary (Plugin)" when names match
    p:setSmallMenuButtonIds({ "ext:aidictionary_3" })
    local sm_sel = p:genSmallMenuButtonsMenu()
    T.check(sm_sel[2].text_func() == "1. AI Dictionary (Plugin)",
        "Small menu Selected disambiguates AI Dictionary as 'AI Dictionary (Plugin)'")

    p._events = {}
    p:runSmallMenuAction("ext:aidictionary_1", {}, "ephemeral", "ephemeral", function() end, nil, {}, {})
    T.check(#query_calls == 1 and query_calls[1].title == "AI Explain" and query_calls[1].text == "ephemeral",
        "runSmallMenuAction invokes AI_Dictionary callback with live ReaderHighlight selection")
    T.check(p._events[1] == "aidict_callback" and p._events[2] == "closeAllCards:true",
        "AI_Dictionary callback runs before closeAllCards(false, true)")

    -- Fingerprint includes matching _highlight_buttons keys (late registration detected)
    hl_buttons.aidictionary_4 = function()
        return { text = "AI Custom", enabled = true, callback = function() end }
    end
    T.check(#p:getExternalActions() == 4,
        "new aidictionary_* entry in _highlight_buttons invalidates cache via fingerprint")

    -- Disabled AI_Dictionary action (e.g. Device:hasClipboard() == false) is skipped safely
    hl_buttons.aidictionary_disabled = function()
        return { text = "AI Disabled", enabled = false, callback = function() query_calls[#query_calls + 1] = { title = "bad" } end }
    end
    p._events = {}
    p:runSmallMenuAction("ext:aidictionary_disabled", {}, "ephemeral", "ephemeral", function() end, nil, {}, {})
    T.check(#query_calls == 1 and p._events[1] == "closeActionMenu:true",
        "disabled AI_Dictionary button skips callback and closes only small menu")
end

-- 7. KOAssistant semantic per-action icons, multilingual labels, and highlight-dialog discovery/dedup
do
    local native = {
        koassistant_dict = {
            id = "koassistant_dict",
            menu_text = "Diccionario (KOA)",
            text = "Diccionario (KOA)",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
        koassistant_quick_def = {
            id = "koassistant_quick_def",
            menu_text = "Definición Rápida",
            text = "Definición Rápida",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
        koassistant_wiki = {
            id = "koassistant_wiki",
            menu_text = "Wiki IA",
            text = "Wiki IA",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
        koassistant_chat = {
            id = "koassistant_chat",
            menu_text = "Chat (KOA)",
            text = "Chat (KOA)",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
        koassistant_note = {
            id = "koassistant_note",
            menu_text = "+Nota",
            text = "+Nota",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
        koassistant_translate = {
            id = "koassistant_translate",
            menu_text = "Traducir (KOA)",
            text = "Traducir (KOA)",
            _plugin_dir = "koassistant",
            callback = function() end,
        },
    }
    local p = makePlugin(native)
    -- Also register highlight-dialog buttons: one duplicate label (should be skipped)
    -- and one highlight-dialog-only numeric-prefixed action (should be discovered).
    p.ui.highlight._highlight_buttons = {
        ["08_koassistant_dict_dup"] = function()
            return { text = "Diccionario (KOA)", enabled = true, callback = function() end }
        end,
        ["09_koassistant_explain"] = function()
            return { text = "Explicar (KOA)", enabled = true, callback = function() end }
        end,
    }

    local actions = p:getExternalActions()
    T.check(#actions == 7,
        "KOAssistant harvests 6 dict buttons + 1 unique highlight-dialog action without duplicating same label (got " .. #actions .. ")")

    local by_id = p._ext_actions_by_id
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_dict") == "Dictionary"
        and by_id["ext:koassistant_dict"].short_label == "AI Dict"
        and p:getActionButtonLabel(by_id["ext:koassistant_dict"]) == "AI-D",
        "KOAssistant Spanish Dictionary maps to Dictionary icon and AI Dict / AI-D")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_quick_def") == "Details"
        and by_id["ext:koassistant_quick_def"].short_label == "AI Def"
        and p:getActionButtonLabel(by_id["ext:koassistant_quick_def"]) == "AI-Def",
        "KOAssistant Quick Definition maps to Details icon and AI Def / AI-Def")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_wiki") == "Wikipedia"
        and by_id["ext:koassistant_wiki"].short_label == "AI Wiki"
        and p:getActionButtonLabel(by_id["ext:koassistant_wiki"]) == "AI-W",
        "KOAssistant Wiki IA maps to Wikipedia icon and AI Wiki / AI-W")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_chat") == "AI"
        and by_id["ext:koassistant_chat"].short_label == "AI Chat"
        and p:getActionButtonLabel(by_id["ext:koassistant_chat"]) == "AI-C",
        "KOAssistant Chat keeps AI icon and AI Chat / AI-C")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_note") == "Note"
        and by_id["ext:koassistant_note"].short_label == "AI Note"
        and p:getActionButtonLabel(by_id["ext:koassistant_note"]) == "AI-N",
        "KOAssistant +Nota maps to Note icon and AI Note / AI-N")
    T.check(p:getDefaultBundleIconBasename("ext:koassistant_translate") == "Translator"
        and by_id["ext:koassistant_translate"].short_label == "AI Trans"
        and p:getActionButtonLabel(by_id["ext:koassistant_translate"]) == "AI-T",
        "KOAssistant Traducir maps to Translator icon and AI Trans / AI-T")
    T.check(by_id["ext:09_koassistant_explain"] ~= nil
        and by_id["ext:09_koassistant_explain"].short_label == "AI Explain"
        and by_id["ext:08_koassistant_dict_dup"] == nil,
        "numeric-prefixed koassistant highlight-dialog button is discovered while duplicate label is skipped")
end

T.finish("test_external_plugins")
