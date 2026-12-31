--[[--
Regression tests for u/de4dgrl Kindle customization & P/N icons:
  1. ACTION_NAV_PREV ("P") and ACTION_NAV_NEXT ("N") appear in
     genVisibleActionsMenu and resolve custom SVG icons via getActionIconSpec.
  2. Kindle options getters/setters clamp ranges cleanly and expose
     genKindleOptionsMenu (tab icons toggle, Dictionary tab icon, top/bottom
     bar heights).
  3. ACTION_KINDLE_DICTIONARY resolves via getActionById for the icon picker
     without leaking into C.ACTIONS or getVisibleActions.
  4. BreadcrumbIcon renders icons, preserves tap callbacks even when dimmed
     (inactive tab), and makeKindleTabsRow mixes icon and text tabs cleanly
     while honoring kindle_top_bar_height.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local shown_widgets = {}
package.loaded["ui/uimanager"] = {
    show = function(_, w) table.insert(shown_widgets, w) end,
    close = function() end,
    scheduleIn = function() end,
    setDirty = function() end,
}

package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 800 end,
        getHeight = function() return 1000 end,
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
function InputContainer:getSize()
    return self.dimen or { w = 0, h = 0 }
end
package.loaded["ui/widget/container/inputcontainer"] = InputContainer
package.loaded["ui/gesturerange"] = { new = function(_, o) return o or {} end }
package.loaded["ui/geometry"] = { new = function(_, o) return o or {} end }
package.loaded["ui/size"] = {
    padding = { button = 4, default = 6, small = 4, large = 10 },
    border = { window = 2, default = 1 },
    line = { thin = 1 },
    margin = { default = 10 },
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 0,
    COLOR_BLACK = 1,
    COLOR_GRAY = 2,
    COLOR_LIGHT_GRAY = 3,
    COLOR_DARK_GRAY = 4,
    Color8 = function(v) return v end,
}
package.loaded["ui/font"] = { getFace = function(_, _, sz) return { size = sz } end }
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o = o or {}
        local w = #(o.text or "") * 8
        local h = (o.face and o.face.size) or 16
        o.getSize = function() return { w = w, h = h } end
        o.free = function() end
        return o
    end,
}

local created_icon_widgets = {}
package.loaded["ui/widget/iconwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = o.width or 24, h = o.height or 24 } end
        table.insert(created_icon_widgets, o)
        return o
    end,
}
package.loaded["ui/widget/container/centercontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return o.dimen or { w = 32, h = 32 } end
        return o
    end,
}
package.loaded["ui/widget/container/framecontainer"] = {
    new = function(_, o)
        o = o or {}
        o.dimen = { x = 0, y = 0, w = 200, h = 60 }
        o.getSize = function() return { w = 200, h = 60 } end
        return o
    end,
}
package.loaded["ui/widget/horizontalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 200, h = 40 } end
        return o
    end,
}
package.loaded["ui/widget/verticalgroup"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = 40, h = 40 } end
        return o
    end,
}
package.loaded["ui/widget/horizontalspan"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/verticalspan"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/notification"] = { new = function(_, o) return o or {} end }
package.loaded["ui/widget/scrollhtmlwidget"] = { new = function(_, o) return o or {} end }
package.loaded["fontlist"] = {}
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}
package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, field)
        if not T.fileExists(path) then
            return nil
        end
        if field == "mode" then
            return "file"
        end
        return { mode = "file" }
    end,
    dir = function() return function() return nil end end,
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
    isTrue = function(_, k) return settings[k] == true end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
}

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local C = package.loaded["floatingdictionary._require"]("modules/constants")
local Styles = package.loaded["floatingdictionary._require"]("modules/styles")
local ButtonSettings = package.loaded["floatingdictionary._require"]("modules/button_settings")
local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
local ButtonWidgets = package.loaded["floatingdictionary._require"]("modules/button_widgets")
local Popup = package.loaded["floatingdictionary._require"]("modules/popup_widget")

local Plugin = {}
Plugin.__index = Plugin
ButtonSettings.attach(Plugin)
AppearanceSettings.attach(Plugin)
function Plugin:getExternalActions() return {} end

local plugin = setmetatable({ path = T.plugin }, Plugin)

-- 1. P and N appear in genVisibleActionsMenu and accept bundled SVG icons
do
    local menu = plugin:genVisibleActionsMenu()
    local saw_prev, saw_next = false, false
    for _, item in ipairs(menu) do
        if type(item.text_func) == "function" then
            local label = item.text_func()
            if label:find("Previous result", 1, true) then saw_prev = true end
            if label:find("Next result", 1, true) then saw_next = true end
        end
    end
    T.check(saw_prev and saw_next, "genVisibleActionsMenu exposes Previous result (P) and Next result (N)")

    local default_prev = plugin:getActionIconSpec(C.ACTION_NAV_PREV)
    local default_next = plugin:getActionIconSpec(C.ACTION_NAV_NEXT)
    T.check(default_prev.icon_file ~= nil and default_prev.icon_file:find("Arrow Left.svg", 1, true) ~= nil,
        "Previous result defaults to bundled Editorial Line SVG icon")
    T.check(default_next.icon_file ~= nil and default_next.icon_file:find("Arrow Right.svg", 1, true) ~= nil,
        "Next result defaults to bundled Editorial Line SVG icon")

    plugin:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
    local text_prev = plugin:getActionIconSpec(C.ACTION_NAV_PREV)
    local text_next = plugin:getActionIconSpec(C.ACTION_NAV_NEXT)
    T.check(text_prev.text == "P" and text_next.text == "N",
        "P and N show single-letter initials in Text button display mode")
    plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)

    plugin:setActionCustomIcon(C.ACTION_NAV_PREV, "Arrow Left.svg")
    plugin:setActionCustomIcon(C.ACTION_NAV_NEXT, "Arrow Right.svg")
    local custom_prev = plugin:getActionIconSpec(C.ACTION_NAV_PREV)
    local custom_next = plugin:getActionIconSpec(C.ACTION_NAV_NEXT)
    T.check(custom_prev.icon_file ~= nil and custom_prev.icon_file:find("Arrow Left.svg", 1, true) ~= nil,
        "Previous result resolves assigned custom SVG icon")
    T.check(custom_next.icon_file ~= nil and custom_next.icon_file:find("Arrow Right.svg", 1, true) ~= nil,
        "Next result resolves assigned custom SVG icon")
end

-- 2. Kindle options getters/setters + ACTION_KINDLE_DICTIONARY isolation
do
    T.check(plugin:isKindleTabIconsEnabled() == false, "Kindle tab icons default to OFF")
    plugin:setKindleTabIconsEnabled(true)
    T.check(plugin:isKindleTabIconsEnabled() == true, "Kindle tab icons toggle persists")

    T.check(plugin:getKindleTopBarHeight() == C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
        "Kindle top bar height returns default when unset")
    T.check(plugin:setKindleTopBarHeight(10) == C.KINDLE_TOP_BAR_HEIGHT_MIN,
        "Kindle top bar height clamps to min")
    T.check(plugin:setKindleTopBarHeight(200) == C.KINDLE_TOP_BAR_HEIGHT_MAX,
        "Kindle top bar height clamps to max")
    T.check(plugin:setKindleTopBarHeight(54) == 54 and plugin:getKindleTopBarHeight() == 54,
        "Kindle top bar height persists valid values")

    T.check(plugin:getKindleBottomBarHeight() == C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT,
        "Kindle bottom bar height returns default when unset")
    T.check(plugin:setKindleBottomBarHeight(5) == C.KINDLE_BOTTOM_BAR_HEIGHT_MIN,
        "Kindle bottom bar height clamps to min")
    T.check(plugin:setKindleBottomBarHeight(300) == C.KINDLE_BOTTOM_BAR_HEIGHT_MAX,
        "Kindle bottom bar height clamps to max")
    T.check(plugin:setKindleBottomBarHeight(34) == 34 and plugin:getKindleBottomBarHeight() == 34,
        "Kindle bottom bar height persists valid values")

    local dict_action = plugin:getActionById(C.ACTION_KINDLE_DICTIONARY)
    T.check(dict_action ~= nil and dict_action.id == C.ACTION_KINDLE_DICTIONARY,
        "ACTION_KINDLE_DICTIONARY resolves via getActionById")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_KINDLE_DICTIONARY] == nil
        and plugin:getActionCustomIcon(C.ACTION_KINDLE_DICTIONARY) == nil,
        "Dictionary tab stays text by default (no bundled icon)")
    local leaked = false
    for _, a in ipairs(plugin:getVisibleActions()) do
        if a.id == C.ACTION_KINDLE_DICTIONARY then
            leaked = true
        end
    end
    T.check(not leaked, "ACTION_KINDLE_DICTIONARY never leaks into footer visible actions")
    T.check(plugin.genKindleOptionsMenu == nil, "genKindleOptionsMenu submenu removed")

    -- Kindle options render inline in Appearance ONLY when Kindle style is active
    local function findAppearanceRow(menu_items, needle)
        for idx, item in ipairs(menu_items) do
            local txt = item.text or (item.text_func and item.text_func()) or ""
            if txt:find(needle, 1, true) then
                return item, idx
            end
        end
        return nil, nil
    end

    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    local classic_menu = plugin:genAppearanceMenu()
    T.check(findAppearanceRow(classic_menu, "Use icons for Kindle tabs") == nil
        and findAppearanceRow(classic_menu, "Dictionary tab icon") == nil
        and findAppearanceRow(classic_menu, "Top bar height") == nil
        and findAppearanceRow(classic_menu, "Bottom bar height") == nil
        and findAppearanceRow(classic_menu, "Kindle options") == nil,
        "No Kindle rows appear in Appearance when Classic style is active")

    plugin:setPopupStyle(C.POPUP_STYLE_KOBO)
    T.check(findAppearanceRow(plugin:genAppearanceMenu(), "Use icons for Kindle tabs") == nil,
        "No Kindle rows appear in Appearance when Kobo style is active")

    -- Switching Popup style updates Appearance in TouchMenu item_table_stack live
    local fake_touchmenu = {
        item_table_stack = { { title = "Appearance" } },
    }
    for _, style_item in ipairs(plugin:genPopupStyleMenu()) do
        if style_item.text == "Kindle" then
            style_item.callback(fake_touchmenu)
        end
    end
    local live_menu = fake_touchmenu.item_table_stack[1]
    local header_row, header_idx = findAppearanceRow(live_menu, "Kindle layout")
    local toggle_row = findAppearanceRow(live_menu, "Use icons for Kindle tabs")
    local dict_row = findAppearanceRow(live_menu, "Dictionary tab icon")
    local top_row, top_idx = findAppearanceRow(live_menu, "Top bar height")
    local bottom_row, bottom_idx = findAppearanceRow(live_menu, "Bottom bar height")
    local _, custom_idx = findAppearanceRow(live_menu, "Customize appearance")
    local _, pos_idx = findAppearanceRow(live_menu, "Popup position")
    local _, card_idx = findAppearanceRow(live_menu, "Max card height")
    local _, fixed_idx = findAppearanceRow(live_menu, "Fixed card height")
    local _, font_idx = findAppearanceRow(live_menu, "Popup font size")
    local _, thick_idx = findAppearanceRow(live_menu, "Popup border thickness")
    local _, dark_idx = findAppearanceRow(live_menu, "Popup border darkness")
    local _, corners_idx = findAppearanceRow(live_menu, "Popup corners")
    local _, anim_idx = findAppearanceRow(live_menu, "Enable card transition animations")
    local _, bc_idx = findAppearanceRow(live_menu, "Show cascade breadcrumbs")
    T.check(findAppearanceRow(live_menu, "Kindle options") == nil,
        "No nested Kindle options submenu in Appearance")
    T.check(custom_idx == 1 and live_menu[1].separator
        and pos_idx == 6 and card_idx == 7 and fixed_idx == 8 and font_idx == 9
        and thick_idx == 10 and dark_idx == 11 and corners_idx == 12
        and anim_idx == 13 and bc_idx == 14,
        "Appearance puts Customize appearance at row 1 and keeps fixed rows 6-14 across styles")
    T.check(not live_menu[pos_idx].separator and live_menu[5].separator and live_menu[font_idx].separator
        and live_menu[bc_idx].separator,
        "Appearance separates Customize appearance and sections 1, 2, 3, and conditional section 4 cleanly")
    T.check(header_row and header_row.enabled == false
        and header_idx > bc_idx
        and toggle_row == nil and dict_row == nil
        and top_row and bottom_row
        and top_idx == header_idx + 1 and bottom_idx == top_idx + 1,
        "Kindle layout section appends non-clickable header + Top/Bottom bar height rows (tab icon controls moved to ButtonBarEditor)")

    shown_widgets = {}
    plugin:showKindleTopBarHeightDialog(nil)
    plugin:showKindleBottomBarHeightDialog(nil)
    T.check(#shown_widgets == 2 and shown_widgets[1].value == 54 and shown_widgets[2].value == 34,
        "Kindle bar height dialogs open SpinWidgets seeded with saved values")
end

-- 3. BreadcrumbIcon tap works even when dimmed (inactive tab)
do
    local tapped = 0
    local icon_btn = ButtonWidgets.BreadcrumbIcon:new({
        icon_file = "/tmp/test.svg",
        icon_width = 24,
        icon_height = 24,
        width = 36,
        height = 40,
        dim = true,
        callback = function() tapped = tapped + 1 end,
    })
    T.check(icon_btn.ges_events and icon_btn.ges_events.TapBreadcrumbIcon ~= nil,
        "BreadcrumbIcon registers tap gesture when callback provided")
    icon_btn:onTapBreadcrumbIcon()
    T.check(tapped == 1, "dimmed inactive BreadcrumbIcon still fires tap callback")
end

-- 4. makeKindleTabsRow renders crisp non-dimmed icons and high-contrast dark gray text for inactive tabs
do
    created_icon_widgets = {}
    local clicked = nil
    local disabled_clicked = false
    local fake_popup = setmetatable({
        style_id = C.POPUP_STYLE_KINDLE,
        kindle_top_bar_height = 52,
        _kindle_tab_icon_size = 24,
        kindle_tabs = {
            { label = "Dictionary", icon_file = "/icons/Search.svg", active = true },
            { label = "Highlight", icon_file = "/icons/Highlight.svg", active = false, callback = function() clicked = "h" end },
            { label = "Translate", active = false, callback = function() clicked = "t" end },
            { label = "Bilingual", icon_file = "/icons/Bilingual.svg", active = false, disabled = true, callback = function() disabled_clicked = true end },
            { label = "DisabledText", active = false, disabled = true, callback = function() disabled_clicked = true end },
        },
    }, { __index = Popup })

    local row = fake_popup:makeKindleTabsRow(600)
    T.check(row ~= nil and #created_icon_widgets == 3,
        "makeKindleTabsRow builds 3 IconWidgets and keeps text fallback for tabs without icon")
    T.check(created_icon_widgets[1].dim == false
        and created_icon_widgets[2].dim == false
        and created_icon_widgets[3].dim == true,
        "active and inactive Kindle icon tabs stay crisp (dim=false); only disabled icon tab is dimmed (dim=true)")
    T.check(created_icon_widgets[1].file == "/icons/Search.svg"
        and created_icon_widgets[2].file == "/icons/Highlight.svg",
        "makeKindleTabsRow passes exact icon_file paths to IconWidget")
    -- Trigger inactive icon tab callback through row structure
    row[3]:onTapBreadcrumbIcon()
    T.check(clicked == "h", "tapping inactive Kindle icon tab fires its action callback")
    -- Inactive interactive text tab uses COLOR_DARK_GRAY (not washed-out COLOR_GRAY);
    -- disabled text tab uses COLOR_GRAY and ignores tap.
    local active_tab = row[1]
    local icon_tab = row[3]
    local text_tab = row[5]
    local disabled_icon_tab = row[7]
    local disabled_text_tab = row[9]
    T.check(text_tab.fgcolor == package.loaded["ffi/blitbuffer"].COLOR_BLACK,
        "inactive Kindle text tab uses crisp COLOR_BLACK")
    T.check(disabled_text_tab.fgcolor == package.loaded["ffi/blitbuffer"].COLOR_GRAY
        and disabled_icon_tab.callback == nil and disabled_text_tab.callback == nil
        and not disabled_clicked,
        "disabled Kindle tabs use COLOR_GRAY / dim=true and suppress tap callbacks")
    -- Both icon and text tabs preserve the full top bar height (52) as touch target,
    -- icon tabs shift down slightly to match the text tab's optical center,
    -- and the active underline stays tightly anchored beneath the active label/icon.
    T.check(active_tab.dimen.h == 52 and icon_tab.dimen.h == 52 and text_tab.dimen.h == 52,
        "Kindle active, icon, and text tabs keep full Top bar height (52) as touch target")
    T.check(icon_tab.icon_pad_top and icon_tab.icon_pad_bottom
        and icon_tab.icon_pad_top > icon_tab.icon_pad_bottom
        and (icon_tab.icon_pad_top + icon_tab.icon_height + icon_tab.icon_pad_bottom) == 52,
        "Kindle icon tab shifts down slightly within full slot_h to match text optical center")
    T.check(active_tab.underline_gap_actual == 2,
        "Active Kindle tab underline stays anchored at constant 2px gap regardless of bar height")
    -- Taller bar (80px) keeps the exact same tight underline gap (2px), not stretched down
    fake_popup.kindle_top_bar_height = 80
    local tall_row = fake_popup:makeKindleTabsRow(600)
    T.check(tall_row[1].dimen.h == 80 and tall_row[1].underline_gap_actual == 2,
        "Taller Kindle top bar keeps full 80px touch area and constant 2px underline gap")
end

-- 5. Kindle breadcrumb + pinned Close keeps Close on row 1 so tab row gets 100% width;
--    >= 85% deduplicates to 1 Close respecting custom icon priority.
do
    local captured_tabs_w = nil
    local orig_make_tabs = Popup.makeKindleTabsRow
    Popup.makeKindleTabsRow = function(self_p, w)
        captured_tabs_w = w
        return orig_make_tabs(self_p, w)
    end
    local p_crumb_w = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Nested.</p>",
        pin_close_right = true,
        breadcrumb_labels = { "alpha", "beta" },
        breadcrumb_callback = function() end,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { label = "Highlight", callback = function() end },
        },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/icons/CustomClose.svg",
            is_custom_icon = true,
            callback = function() end,
        },
        actions = {},
    })
    Popup.makeKindleTabsRow = orig_make_tabs
    local layout_k = Styles.getPopupStyleLayout(C.POPUP_STYLE_KINDLE)
    local expected_content_w = 800 - layout_k.content_padding_left - layout_k.content_padding_right
    T.check(p_crumb_w._close_button ~= nil and p_crumb_w._top_close_button == p_crumb_w._close_button
        and captured_tabs_w == expected_content_w,
        "Kindle <85% with breadcrumb places Close on row 1 and leaves full content_width to tabs row")

    local p_tall_custom = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>Tall custom.</p>",
        close_icon_file = "/icons/AutoClose.svg",
        pin_close_right = true,
        kindle_tabs = { { label = "Dictionary", active = true } },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/icons/CustomClose.svg",
            is_custom_icon = true,
            callback = function() end,
        },
        actions = {},
    })
    T.check(p_tall_custom._close_button.icon_file == "/icons/CustomClose.svg",
        "Kindle >=85% uses custom ACTION_CLOSE_POPUP icon when pinned")

    local p_tall_user_pinned = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>Tall user pinned.</p>",
        close_icon_file = "/icons/AutoClose.svg",
        pin_close_right = true,
        kindle_tabs = { { label = "Dictionary", active = true } },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/icons/Close.svg",
            is_custom_icon = false,
            callback = function() end,
        },
        actions = {},
    })
    T.check(p_tall_user_pinned._has_auto_close == false
        and p_tall_user_pinned._close_button.icon_file == "/icons/Close.svg",
        "Kindle >=85% keeps user pinned ACTION_CLOSE_POPUP icon instead of auto close")

    local p_tall_auto = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>Tall auto.</p>",
        close_icon_file = "/icons/AutoClose.svg",
        pin_close_right = true,
        kindle_tabs = { { label = "Dictionary", active = true } },
        kindle_pinned_close = nil,
        actions = {},
    })
    T.check(p_tall_auto._has_auto_close == true
        and p_tall_auto._close_button.icon_file == "/icons/AutoClose.svg",
        "Kindle >=85% without ACTION_CLOSE_POPUP uses custom close_icon_file on auto close")
end

-- 6. Mixed Kindle tabs (Dictionary text + icon tabs) keep identical visual
--    edge-to-edge gaps and preserve >=32dp horizontal icon touch targets.
do
    for _, bar_h in ipairs({ 40, 30 }) do
        local fake_popup = setmetatable({
            style_id = C.POPUP_STYLE_KINDLE,
            kindle_top_bar_height = bar_h,
            _kindle_tab_icon_size = 26,
            kindle_tabs = {
                { label = "Dictionary", active = true },
                { label = "Highlight", icon_file = "/icons/Highlight.svg", active = false, callback = noop },
                { label = "Translate", icon_file = "/icons/Translate.svg", active = false, callback = noop },
            },
        }, { __index = Popup })
        local row = fake_popup:makeKindleTabsRow(600)
        local t0, sp01, t1, sp12, t2 = row[1], row[2], row[3], row[4], row[5]
        local p1_l = math.floor((t1.width - t1.icon_width) / 2)
        local p1_r = t1.width - t1.icon_width - p1_l
        local p2_l = math.floor((t2.width - t2.icon_width) / 2)
        local vis_01 = sp01.width + p1_l
        local vis_12 = p1_r + sp12.width + p2_l
        T.check(t0.text == "Dictionary" and t1.width >= 32 and t2.width >= 32,
            string.format("Kindle mixed tabs (bar_h=%d) keep Dictionary text and >=32dp icon slots", bar_h))
        T.check(vis_01 == vis_12 and vis_01 == 20,
            string.format("Kindle mixed tabs (bar_h=%d) equalize visual edge gaps (Dict->ic1=%d, ic1->ic2=%d)", bar_h, vis_01, vis_12))
    end
end

T.finish("test_kindle_customization")
