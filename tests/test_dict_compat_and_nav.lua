--[[--
Regression tests for u/uanitasuanitatum feedback fixes:
  1. External plugin / Anki compatibility: fake_popup exposes definition,
     is_html, displayword, highlight (ui.highlight fallback), lazy shw_widget /
     definition_widget, and runs callback BEFORE closeAllCards(false).
  2. Delayed highlight clear on close using KOReader's DELAY_CLEAR_HIGHLIGHT_S
     and highlight:getClearId().
  3. FloatingActionMenu avoids overlapping BOTH the dictionary card AND the
     selected word when non-overlapping space exists on screen.
  4. Edit word dialog exposes "Find in definition" and "Search with preset"
     (temporarily loads preset and restores original state after lookup).
  5. PreviewButton wires hold_callback and FloatingDictionaryPopup supports
     searchInDefinition().
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local scheduled = {}
local shown_widgets = {}
local closed_widgets = {}
local dirty_calls = 0
local last_dirty_widget = nil

package.loaded["ui/uimanager"] = {
    _window_stack = {},
    show = function(_, w) table.insert(shown_widgets, w) end,
    close = function(_, w) table.insert(closed_widgets, w) end,
    scheduleIn = function(_, delay, fn)
        table.insert(scheduled, { delay = delay, fn = fn })
    end,
    setDirty = function(_, w)
        dirty_calls = dirty_calls + 1
        last_dirty_widget = w
    end,
}

package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 800 end,
        getHeight = function() return 1000 end,
        getSize = function() return { w = 800, h = 1000 } end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}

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
    if o.init then
        o:init()
    end
    return o
end
package.loaded["ui/widget/container/inputcontainer"] = InputContainer
package.loaded["ui/gesturerange"] = { new = function(_, o) return o or {} end }
package.loaded["ui/geometry"] = { new = function(_, o) return o or {} end }
package.loaded["ui/size"] = {
    padding = { button = 4, default = 6, small = 4, large = 10 },
    border = { thin = 1, window = 2, default = 1 },
    line = { thin = 1 },
    margin = { default = 10 },
}
package.loaded["ui/widget/notification"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/scrollhtmlwidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/scrolltextwidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/container/movablecontainer"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/container/leftcontainer"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/container/rightcontainer"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/container/topcontainer"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/container/bottomcontainer"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/overlapgroup"] = { new = function(_, o) return o or {} end }

local noop = function() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 0,
    COLOR_BLACK = 1,
    COLOR_GRAY = 2,
    COLOR_LIGHT_GRAY = 3,
    Color8 = function(v) return v end,
}
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 40, h = 20 } end
        o.free = function() end
        return o
    end,
}
package.loaded["ui/widget/iconwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 24, h = 24 } end
        return o
    end,
}
package.loaded["ui/widget/container/centercontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return o.dimen or { w = 48, h = 48 } end
        return o
    end,
}
package.loaded["ui/widget/container/framecontainer"] = {
    new = function(_, o)
        o = o or {}
        local w = (o[1] and o[1].getSize and o[1]:getSize().w) or 200
        local h = (o[1] and o[1].getSize and o[1]:getSize().h) or 60
        o.dimen = { x = 0, y = 0, w = w, h = h }
        o.getSize = function() return { w = w, h = h } end
        return o
    end,
}
package.loaded["ui/widget/horizontalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 200, h = 60 } end
        return o
    end,
}
package.loaded["ui/widget/verticalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 200, h = 60 } end
        return o
    end,
}
package.loaded["ui/widget/horizontalspan"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/verticalspan"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/event"] = {
    new = function(_, name, ...)
        return { name = name, args = { ... } }
    end,
}
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}
package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }
package.loaded["util"] = {}

local last_input_dialog = nil
package.loaded["ui/widget/inputdialog"] = {
    new = function(_, opts)
        local text = opts.input or ""
        local dlg = {
            title = opts.title,
            input = opts.input,
            buttons = opts.buttons,
            setInputText = function(_, v) text = v end,
            getInputText = function() return text end,
            onShowKeyboard = function() end,
            onCloseKeyboard = function() end,
        }
        last_input_dialog = dlg
        return dlg
    end,
}

local last_button_dialog = nil
package.loaded["ui/widget/buttondialog"] = {
    new = function(_, opts)
        last_button_dialog = opts
        return opts
    end,
}

local last_info_message = nil
package.loaded["ui/widget/infomessage"] = {
    new = function(_, opts)
        last_info_message = opts
        return opts
    end,
}

local mock_presets = { "English", "Japanese" }
package.loaded["ui/presets"] = {
    getPresets = function() return mock_presets end,
}

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
}
G_defaults = {
    readSetting = function(_, k)
        if k == "DELAY_CLEAR_HIGHLIGHT_S" then
            return 0.5
        end
        return nil
    end,
}

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local ExternalPlugins = package.loaded["floatingdictionary._require"]("modules/external_plugins")
local Actions = package.loaded["floatingdictionary._require"]("modules/actions")
local ButtonWidgets = package.loaded["floatingdictionary._require"]("modules/button_widgets")
local OverlayWidgets = package.loaded["floatingdictionary._require"]("modules/overlay_widgets")
local Popup = package.loaded["floatingdictionary._require"]("modules/popup_widget")

-- 1. External plugin / Anki compatibility
do
    local captured_popup = nil
    local events = {}
    local ui_highlight = { selected_text = { text = "ephemeral" } }
    local fake_htmlwidget = { id = "live-shw" }

    local Plugin = {}
    Plugin.__index = Plugin
    ExternalPlugins.attach(Plugin)
    function Plugin:isShowExternalButtonsEnabled() return true end
    function Plugin:isAssistantButtonId() return false end

    local order = {}
    local plugin = setmetatable({
        ui = {
            highlight = ui_highlight,
            dictionary = {
                _dict_buttons = {
                    add_to_anki = {
                        id = "add_to_anki",
                        text = "Add to Anki",
                        callback = function(dp)
                            captured_popup = dp
                            table.insert(order, "callback")
                        end,
                        hold_callback = function(dp)
                            captured_popup = dp
                            table.insert(order, "hold_callback")
                        end,
                    },
                },
            },
            handleEvent = function(_, ev)
                table.insert(events, ev)
            end,
        },
        current_popup = { htmlwidget = fake_htmlwidget },
        closeAllCards = function()
            table.insert(order, "closeAllCards")
        end,
    }, Plugin)

    local res = {
        word = "ephemeral",
        dict = "Oxford",
        definition = "<p>Lasting for a very short time.</p>",
        is_html = true,
        dictionary_resource_directory = "/dicts/oxford/res",
        images = { "img.png" },
        ifo_lang = { lang_in = "en", lang_out = "en" },
    }
    local discovered = plugin:discoverExternalButtons({}, "ephemeral", res, 1, { res }, {}, nil)
    T.check(#discovered == 1 and discovered[1].id == "add_to_anki",
        "Anki button discovered via _dict_buttons")

    plugin:runExternalButtonCallback({}, discovered[1], false)
    T.check(order[1] == "callback" and order[2] == "closeAllCards",
        "external callback runs BEFORE closeAllCards(false)")
    T.check(captured_popup ~= nil, "callback received fake_popup")
    T.check(captured_popup.definition == res.definition, "fake_popup exposes definition")
    T.check(captured_popup.is_html == true, "fake_popup exposes is_html")
    T.check(captured_popup.displayword == "ephemeral", "fake_popup exposes displayword")
    T.check(captured_popup.highlight == ui_highlight, "fake_popup falls back to ui.highlight")
    T.check(captured_popup.shw_widget == fake_htmlwidget, "fake_popup lazily exposes live shw_widget")
    T.check(captured_popup.definition_widget and captured_popup.definition_widget[1] == fake_htmlwidget,
        "fake_popup lazily exposes live definition_widget")
    T.check(captured_popup.lang_in == "en" and captured_popup.lang_out == "en",
        "fake_popup exposes lang_in and lang_out")
    T.check(type(captured_popup.handleEvent) == "function"
        and captured_popup:handleEvent("CloseWidget") == false,
        "fake_popup implements handleEvent so UIManager:close(dict_popup) never crashes")
    T.check(type(captured_popup.onCloseWidget) == "function",
        "fake_popup implements onCloseWidget")
    T.check(captured_popup.is_wiki_fullpage == false,
        "fake_popup sets is_wiki_fullpage = false")

    order = {}
    plugin:runExternalButtonCallback({}, discovered[1], true)
    T.check(order[1] == "hold_callback", "external hold_callback runs when is_hold is true")

    -- Verify armExternalHighlightCleanup keeps highlight alive when a loading
    -- popup is replaced by the plugin's actual result dialog (e.g. WordReference).
    scheduled = {}
    local cleared_count = 0
    plugin.scheduleClearOriginalHighlight = function() cleared_count = cleared_count + 1 end
    local loading_w = { onCloseWidget = function() end }
    local result_w = { onCloseWidget = function() end }
    local win_stack = package.loaded["ui/uimanager"]._window_stack
    win_stack[1] = { widget = loading_w }
    plugin:armExternalHighlightCleanup({}, {})
    -- First poll discovers loading_w
    local first_poll = table.remove(scheduled, 1)
    first_poll.fn()
    -- WordReference closes loading_w and shows result_w
    win_stack[1] = { widget = result_w }
    loading_w:onCloseWidget()
    local recheck = table.remove(scheduled, 1)
    recheck.fn()
    T.check(cleared_count == 0, "highlight stays active when loading popup is replaced by result window")
    -- Closing result_w with no replacement triggers delayed cleanup
    win_stack[1] = nil
    result_w:onCloseWidget()
    local final_recheck = table.remove(scheduled, 1)
    final_recheck.fn()
    T.check(cleared_count == 1, "highlight clears after the final external plugin window closes")
end

-- 2. Delayed highlight clear on close
do
    scheduled = {}
    local cleared_ids = {}
    local clear_selection_calls = 0
    local Plugin = {}
    Plugin.__index = Plugin
    Actions.attach(Plugin)

    local plugin = setmetatable({
        ui = {},
        clearSelection = function() clear_selection_calls = clear_selection_calls + 1 end,
    }, Plugin)

    local hl = {
        getClearId = function() return 42 end,
        clear = function(_, id) table.insert(cleared_ids, id) end,
    }
    local dict_self = { highlight = hl }

    plugin:scheduleClearOriginalHighlight(dict_self)
    T.check(dict_self.highlight == nil, "dict_self.highlight detached immediately")
    T.check(#cleared_ids == 0 and clear_selection_calls == 0,
        "highlight is NOT cleared synchronously when DELAY_CLEAR_HIGHLIGHT_S > 0")
    T.check(#scheduled == 1 and scheduled[1].delay == 0.5,
        "highlight clear is scheduled with DELAY_CLEAR_HIGHLIGHT_S")

    scheduled[1].fn()
    T.check(#cleared_ids == 1 and cleared_ids[1] == 42,
        "scheduled timer clears highlight with captured clear_id")
end

-- 3. FloatingActionMenu avoids overlapping BOTH dict card and selected word
do
    -- Screen height = 1000, dict card occupies y = 500..1000,
    -- word sits at y = 435..465, small menu height = 60.
    -- dict_top - gap - card_h = 500 - 8 - 60 = 432 -> overlaps word (435..465)!
    -- top_candidate = 435 - 8 - 60 = 367 -> does NOT overlap word OR dict card!
    local menu = OverlayWidgets.FloatingActionMenu:new({
        buttons = { { text = "H", callback = function() end } },
        boxes = { { x = 100, y = 435, w = 80, h = 30 } },
        anchor_top = false, -- forces Tier 2 since bottom_candidate overlaps dict card
        border_thickness = 1,
        border_color = 1,
        plugin = {
            current_popup = { card_y = 500, height = 500 },
            getPopupBorderThickness = function() return 1 end,
            getPopupBorderColor = function() return 1 end,
            getPopupFontSize = function() return 20 end,
        },
    })
    local placed_y = menu[1][1].width
    local menu_h = 60
    T.check(placed_y + menu_h <= 435 or placed_y >= 465,
        "small menu does NOT cover the looked-up word (y=" .. tostring(placed_y) .. ")")
    T.check(placed_y + menu_h <= 500,
        "small menu does NOT overlap the dictionary card")

    -- 3b. FloatingActionMenu row height: damped, integer-rounded, touch floor >= 44, never clips tall labels
    local function menuRowHeight(style_id, font_size, text_h)
        local orig_new = package.loaded["ui/widget/textwidget"].new
        package.loaded["ui/widget/textwidget"].new = function(_, o)
            o = o or {}
            o.getSize = function() return { w = 40, h = text_h } end
            o.free = function() end
            return o
        end
        local ok, m = pcall(OverlayWidgets.FloatingActionMenu.new, OverlayWidgets.FloatingActionMenu, {
            actions = { { text = "Highlight", callback = function() end } },
            style_id = style_id,
            font_size = font_size,
            border_thickness = 1,
            border_color = 1,
        })
        package.loaded["ui/widget/textwidget"].new = orig_new
        assert(ok, m)
        return m.card[1][1][2].height
    end
    T.check(menuRowHeight("kobo", 12, 15) == 44, "kobo 12pt keeps 44px touch floor")
    T.check(menuRowHeight("kobo", 18, 22) == 44, "kobo 18pt keeps 44px touch floor")
    T.check(menuRowHeight("classic", 14, 18) == 44, "classic 14pt keeps 44px touch floor")
    T.check(menuRowHeight("classic", 20, 25) == 46, "classic 20pt stays at 46px")
    T.check(menuRowHeight("classic", 24, 30) == 51, "classic 24pt scales damped and rounded to 51px")
    T.check(menuRowHeight("kobo", 44, 58) == 66, "kobo 44pt grows to fit tall label plus padding")
    T.check(menuRowHeight("classic", 44, 58) == 66, "classic 44pt grows to fit tall label plus padding")
end

-- 4. Edit word conveniences: Find in definition + Search with preset
do
    local Plugin = {}
    Plugin.__index = Plugin
    Actions.attach(Plugin)

    local find_queries = {}
    local find_result = true
    local loaded_presets = {}
    local lookup_events = {}

    local rd = {
        preset_obj = {
            presets = {
                English = { name = "English" },
                Japanese = { name = "Japanese" },
            },
        },
        buildPreset = function() return { name = "Original" } end,
        loadPreset = function(_, p) table.insert(loaded_presets, p.name) end,
    }

    local plugin = setmetatable({
        ui = {
            dictionary = rd,
            handleEvent = function(_, ev) table.insert(lookup_events, ev) end,
        },
        current_popup = {
            searchInDefinition = function(_, q)
                table.insert(find_queries, q)
                return find_result
            end,
        },
    }, Plugin)

    last_input_dialog, last_button_dialog, last_info_message = nil, nil, nil
    plugin:showEditWordDialog(rd, "apple")
    T.check(last_input_dialog ~= nil and #last_input_dialog.buttons == 2,
        "Edit word dialog adds extra row with Find in definition and Search with preset")
    local find_btn = last_input_dialog.buttons[2][1]
    local preset_btn = last_input_dialog.buttons[2][2]
    T.check(find_btn.text == "Find in definition" and preset_btn.text == "Search with preset",
        "extra row exposes both conveniences")

    -- Find in definition (match)
    last_input_dialog:setInputText("fruit")
    find_btn.callback()
    T.check(#find_queries == 1 and find_queries[1] == "fruit" and last_info_message == nil,
        "Find in definition searches active popup without error toast on match")

    -- Find in definition (no match)
    find_result = false
    last_input_dialog:setInputText("xyzzy")
    find_btn.callback()
    T.check(last_info_message ~= nil, "Find in definition shows InfoMessage when not found")

    -- Search with preset
    last_input_dialog:setInputText("ringo")
    preset_btn.callback()
    T.check(last_button_dialog ~= nil and #last_button_dialog.buttons == 2,
        "Search with preset opens ButtonDialog listing presets")
    -- Pick Japanese preset (row 2)
    last_button_dialog.buttons[2][1].callback()
    T.check(loaded_presets[1] == "Japanese", "selected preset is loaded before lookup")
    T.check(#lookup_events == 1 and lookup_events[1].name == "LookupWord"
        and lookup_events[1].args[1] == "ringo",
        "LookupWord event dispatched with edited text")
    -- Invoke completion callback (arg 6) to verify original preset restores
    lookup_events[1].args[6]()
    T.check(loaded_presets[2] == "Original", "original preset restored after lookup finishes")
end

-- 5. PreviewButton hold_callback + Popup:searchInDefinition
do
    local tapped, held = 0, 0
    local btn = ButtonWidgets.PreviewButton:new({
        text = "P",
        callback = function() tapped = tapped + 1 end,
        hold_callback = function() held = held + 1 end,
    })
    T.check(btn.ges_events.HoldSelectButton ~= nil, "PreviewButton registers HoldSelectButton when hold_callback set")
    btn:onTapSelectButton()
    btn:onHoldSelectButton()
    T.check(tapped == 1 and held == 1, "PreviewButton dispatches tap and hold independently")

    local updated_scroll = 0
    dirty_calls = 0
    last_dirty_widget = nil
    local fake_popup = setmetatable({
        htmlwidget = {
            dimen = { w = 100, h = 100 },
            htmlbox_widget = {
                findText = function(_, q) return q == "hit" end,
            },
            _updateScrollBar = function() updated_scroll = updated_scroll + 1 end,
        },
    }, { __index = Popup })
    T.check(fake_popup:searchInDefinition("hit") == true and updated_scroll == 1 and dirty_calls == 1
        and last_dirty_widget == fake_popup,
        "Popup:searchInDefinition highlights match, refreshes scrollbar, and dirties popup window")
    T.check(fake_popup:searchInDefinition("miss") == false,
        "Popup:searchInDefinition returns false when no match")

    -- Verify makeHtmlWidget handles KOReader's table link format ({ uri = ... })
    local captured_shw_opts = nil
    local orig_shw = package.loaded["ui/widget/scrollhtmlwidget"]
    orig_shw.new = function(_, o)
        captured_shw_opts = o
        return o
    end
    local menu_opened = 0
    local link_popup = setmetatable({
        open_results_menu_callback = function() menu_opened = menu_opened + 1 end,
    }, { __index = Popup })
    link_popup:makeHtmlWidget(300, 200, "<p>test</p>")
    T.check(captured_shw_opts and type(captured_shw_opts.html_link_tapped_callback) == "function",
        "makeHtmlWidget wires html_link_tapped_callback when open_results_menu_callback set")
    captured_shw_opts.html_link_tapped_callback({ uri = "floatdict://dicts" })
    T.check(menu_opened == 1, "html_link_tapped_callback handles { uri = ... } table from HtmlBoxWidget")
    captured_shw_opts.html_link_tapped_callback({ uri = "http://other" })
    T.check(menu_opened == 1, "unrelated link URIs do not open dictionary menu")
end

-- 6. Page-turn buttons switch to next/prev dictionary at definition boundaries
do
    local dev = package.loaded["device"]
    local orig_has_keys = dev.hasKeys
    local orig_input = dev.input
    local orig_shw_new = package.loaded["ui/widget/scrollhtmlwidget"].new

    local pg_fwd_group = { "RPgFwd", "LPgFwd" }
    local pg_back_group = { "RPgBack", "LPgBack" }
    local back_group = { "Back" }
    dev.input = {
        group = {
            Back = back_group,
            PgFwd = pg_fwd_group,
            PgBack = pg_back_group,
        },
    }

    -- 6a. Hot-plug Bluetooth page turner / keyboard via onPhysicalKeyboardConnected
    dev.hasKeys = function() return false end
    local hotplug_popup = setmetatable({
        key_events = { Home = { { "Home" } } },
    }, { __index = Popup })
    hotplug_popup:registerKeyEvents()
    T.check(hotplug_popup.key_events.ReadNextResult == nil,
        "no PgFwd/PgBack bindings when Device:hasKeys() is false")

    dev.hasKeys = function() return true end
    hotplug_popup:onPhysicalKeyboardConnected()
    T.check(hotplug_popup.key_events.Home ~= nil,
        "registerKeyEvents preserves existing Home key binding")
    T.check(hotplug_popup.key_events.ReadNextResult
        and hotplug_popup.key_events.ReadNextResult[1][1] == pg_fwd_group,
        "ReadNextResult binds Device.input.group.PgFwd")
    T.check(hotplug_popup.key_events.ReadPrevResult
        and hotplug_popup.key_events.ReadPrevResult[1][1] == pg_back_group,
        "ReadPrevResult binds Device.input.group.PgBack")
    T.check(hotplug_popup.key_events.Close
        and hotplug_popup.key_events.Close[1][1] == back_group,
        "Close binds Device.input.group.Back")

    -- 6b. onReadNextResult / onReadPrevResult vs onPrevDictionary
    local next_calls, prev_args = 0, {}
    closed_widgets = {}
    local nav_popup = setmetatable({
        result_count = 3,
        next_callback = function()
            next_calls = next_calls + 1
            return true
        end,
        prev_callback = function(scroll_to_bottom)
            table.insert(prev_args, scroll_to_bottom == true)
            return true
        end,
    }, { __index = Popup })

    T.check(nav_popup:onReadNextResult() == true and next_calls == 1 and #closed_widgets == 1,
        "onReadNextResult closes popup and advances to next dictionary")
    T.check(nav_popup:onReadPrevResult() == true and #prev_args == 1 and prev_args[1] == true
        and #closed_widgets == 2,
        "onReadPrevResult closes popup and asks previous dictionary to scroll to bottom")
    T.check(nav_popup:onPrevDictionary() == true and #prev_args == 2 and prev_args[2] == false,
        "onPrevDictionary (swipe/arrow) opens previous dictionary at top")

    -- 6c. Single result consumes key press without closing or calling callbacks
    closed_widgets = {}
    local single_calls = 0
    local single_popup = setmetatable({
        result_count = 1,
        next_callback = function() single_calls = single_calls + 1 end,
        prev_callback = function() single_calls = single_calls + 1 end,
    }, { __index = Popup })
    T.check(single_popup:onReadNextResult() == true and single_popup:onReadPrevResult() == true
        and single_calls == 0 and #closed_widgets == 0,
        "single-result popup consumes PgFwd/PgBack without closing or switching")

    -- 6d. initial_scroll_to_bottom positions multi-page ScrollHtmlWidget on its last page
    local last_page_set, scrollbar_updates = nil, 0
    package.loaded["ui/widget/scrollhtmlwidget"].new = function(_, o)
        o.htmlbox_widget = {
            page_number = 1,
            page_count = 3,
            setPageNumber = function(self_box, n)
                self_box.page_number = n
                last_page_set = n
            end,
        }
        o._updateScrollBar = function()
            scrollbar_updates = scrollbar_updates + 1
        end
        return o
    end

    local bottom_popup = Popup:new({
        html_body = "<p>long definition</p>",
        result_count = 2,
        initial_scroll_to_bottom = true,
    })
    T.check(bottom_popup.htmlwidget.htmlbox_widget.page_number == 3
        and last_page_set == 3 and scrollbar_updates == 1,
        "initial_scroll_to_bottom starts multi-page definition on its last page")
    T.check(bottom_popup.key_events.ReadNextResult ~= nil
        and bottom_popup.key_events.ReadPrevResult ~= nil,
        "Popup:init registers PgFwd/PgBack key events when Device:hasKeys() is true")

    last_page_set, scrollbar_updates = nil, 0
    local top_popup = Popup:new({
        html_body = "<p>long definition</p>",
        result_count = 2,
        initial_scroll_to_bottom = false,
    })
    T.check(top_popup.htmlwidget.htmlbox_widget.page_number == 1
        and last_page_set == nil and scrollbar_updates == 0,
        "initial_scroll_to_bottom = false keeps definition at page 1")

    dev.hasKeys = orig_has_keys
    dev.input = orig_input
    package.loaded["ui/widget/scrollhtmlwidget"].new = orig_shw_new
end

-- 5. getInstalledDictionaryNames caches disk scan and invalidates on data_dir change / manual call
do
    local Dicts = dofile(T.plugin .. "/modules/dictionaries.lua")
    local tmp_dir = "/tmp/floatdict_dicts_cache_" .. tostring(math.random(100000, 999999))
    local dir_a = tmp_dir .. "/a"
    local dir_b = tmp_dir .. "/b"
    os.execute('mkdir -p "' .. dir_a .. '" "' .. dir_b .. '"')
    local fa = assert(io.open(dir_a .. "/alpha.ifo", "wb"))
    fa:write("StarDict's dict ifo file\nbookname=AlphaDict\n")
    fa:close()
    local fb = assert(io.open(dir_b .. "/beta.ifo", "wb"))
    fb:write("StarDict's dict ifo file\nbookname=BetaDict\n")
    fb:close()

    local dir_scans = 0
    local mtimes = { [dir_a] = 100, [dir_b] = 200 }
    local orig_lfs = package.loaded["libs/libkoreader-lfs"]
    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(p, field)
            if p == dir_a or p == dir_b then
                if field == "modification" then return mtimes[p] end
                if field == "mode" then return "directory" end
                return { mode = "directory", modification = mtimes[p] }
            elseif p == dir_a .. "/alpha.ifo" or p == dir_b .. "/beta.ifo" then
                if field == "mode" then return "file" end
                return { mode = "file" }
            end
            return nil
        end,
        dir = function(p)
            dir_scans = dir_scans + 1
            local list = (p == dir_a) and { "alpha.ifo" } or ((p == dir_b) and { "beta.ifo" } or {})
            local i = 0
            return function()
                i = i + 1
                return list[i]
            end
        end,
    }
    -- Re-load dictionaries module against the mocked lfs.
    package.loaded["floatingdictionary.modules/dictionaries"] = nil
    local MockedDicts = dofile(T.plugin .. "/modules/dictionaries.lua")
    local P = {}
    MockedDicts.attach(P)
    local inst = setmetatable({ ui = { dictionary = { data_dir = dir_a, enabled_dict_names = { "LiveOnly" } } } }, { __index = P })

    local r1 = inst:getInstalledDictionaryNames()
    T.check(#r1 == 2 and r1[1] == "AlphaDict" and r1[2] == "LiveOnly",
        "initial scan merges disk dict and live enabled_dict_names")
    local scans_after_first = dir_scans
    T.check(scans_after_first >= 1, "initial call scanned disk")

    inst.ui.dictionary.enabled_dict_names = { "SwitchedProfileDict" }
    local r2 = inst:getInstalledDictionaryNames()
    T.check(dir_scans == scans_after_first, "second call reuses cached disk scan")
    T.check(#r2 == 2 and r2[1] == "AlphaDict" and r2[2] == "SwitchedProfileDict",
        "cached disk scan still merges live enabled_dict_names")

    inst:invalidateInstalledDictionariesCache()
    inst:getInstalledDictionaryNames()
    T.check(dir_scans > scans_after_first, "invalidateInstalledDictionariesCache triggers rescan")
    local scans_after_manual = dir_scans

    inst.ui.dictionary.data_dir = dir_b
    local r3 = inst:getInstalledDictionaryNames()
    T.check(dir_scans > scans_after_manual, "changing data_dir invalidates cache")
    T.check(r3[1] == "BetaDict", "new data_dir returns BetaDict")

    package.loaded["libs/libkoreader-lfs"] = orig_lfs
    package.loaded["floatingdictionary.modules/dictionaries"] = Dicts
    T.rmrf(tmp_dir)
end

T.finish("test_dict_compat_and_nav")
