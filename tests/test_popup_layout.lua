--[[--
Regression tests for popup horizontal margin symmetry and Kobo Compact header
icon sizing (feedback from u/Ramo_Rami on Kindle Oasis 1264x1680):
  1. FrameContainer outer width (inner content + 2 * border_thickness) equals
     self.width = screen_width - 2 * side_margin across Classic, Kobo, Kobo
     Compact, and Kindle, at both default and thick borders — so left and right
     screen margins stay identical.
  2. Kobo Compact header icons scale up above base button_icon_size (larger
     than Kobo's footer icons and surrounding text letters) without clipping
     inside PreviewButton.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

-- Simulate Kindle Oasis 3 (1264x1680, 2x scale)
local SCREEN_W = 1264
local SCREEN_H = 1680
local SCALE = 2

package.loaded["ui/uimanager"] = {
    show = function() end,
    close = function() end,
    scheduleIn = function() end,
    setDirty = function() end,
}

package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return math.floor(n * SCALE) end,
        getWidth = function() return SCREEN_W end,
        getHeight = function() return SCREEN_H end,
        getSize = function() return { w = SCREEN_W, h = SCREEN_H } end,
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
    padding = { button = 5 * SCALE, default = 6 * SCALE, small = 4 * SCALE, large = 10 * SCALE },
    border = { thin = 1 * SCALE, window = 2 * SCALE, default = 1 * SCALE },
    line = { thin = 1 },
    margin = { default = 10 * SCALE },
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 0,
    COLOR_BLACK = 1,
    COLOR_GRAY = 2,
    COLOR_LIGHT_GRAY = 3,
    Color8 = function(v) return v end,
}
package.loaded["ui/font"] = { getFace = function(_, _, sz) return { size = sz } end }

local function widgetSize(w)
    if type(w) == "table" and type(w.getSize) == "function" then
        return w:getSize()
    end
    if type(w) == "table" and w.dimen then
        return w.dimen
    end
    return { w = 0, h = 0 }
end

package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o = o or {}
        local sz = (o.face and o.face.size) or 20
        local w = #(o.text or "") * math.floor(sz * 0.6)
        if o.max_width and w > o.max_width then
            w = o.max_width
        end
        local h = math.floor(sz * SCALE * 1.4)
        o.getSize = function() return { w = w, h = h } end
        o.free = function() end
        return o
    end,
}

local created_icons = {}
package.loaded["ui/widget/iconwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = o.width or 24, h = o.height or 24 } end
        table.insert(created_icons, o)
        return o
    end,
}

package.loaded["ui/widget/container/centercontainer"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return o.dimen or { w = 0, h = 0 } end
        return o
    end,
}

package.loaded["ui/widget/container/framecontainer"] = {
    new = function(_, o)
        o = o or {}
        local child = o[1]
        local csz = widgetSize(child)
        local b = o.bordersize or 0
        local pad_l = o.padding_left or o.padding or 0
        local pad_r = o.padding_right or o.padding or 0
        local pad_t = o.padding_top or o.padding or 0
        local pad_b = o.padding_bottom or o.padding or 0
        local w = csz.w + 2 * b + pad_l + pad_r
        local h = csz.h + 2 * b + pad_t + pad_b
        o.dimen = { x = 0, y = 0, w = w, h = h }
        o.getSize = function() return { w = w, h = h } end
        return o
    end,
}

package.loaded["ui/widget/horizontalgroup"] = {
    new = function(_, o)
        o = o or {}
        local sum_w, max_h = 0, 0
        for _, child in ipairs(o) do
            local sz = widgetSize(child)
            sum_w = sum_w + (sz.w or 0)
            if (sz.h or 0) > max_h then
                max_h = sz.h or 0
            end
        end
        o.getSize = function() return { w = sum_w, h = max_h } end
        return o
    end,
}

package.loaded["ui/widget/verticalgroup"] = {
    new = function(_, o)
        o = o or {}
        local max_w, sum_h = 0, 0
        for _, child in ipairs(o) do
            local sz = widgetSize(child)
            if (sz.w or 0) > max_w then
                max_w = sz.w or 0
            end
            sum_h = sum_h + (sz.h or 0)
        end
        o.getSize = function() return { w = max_w, h = sum_h } end
        return o
    end,
}

package.loaded["ui/widget/horizontalspan"] = {
    new = function(_, o)
        o = o or {}
        local w = o.width or 0
        o.getSize = function() return { w = w, h = 0 } end
        return o
    end,
}

package.loaded["ui/widget/verticalspan"] = {
    new = function(_, o)
        o = o or {}
        local h = o.width or 0
        o.getSize = function() return { w = 0, h = h } end
        return o
    end,
}

package.loaded["ui/widget/linewidget"] = {
    new = function(_, o)
        o = o or {}
        local d = o.dimen or { w = 0, h = 0 }
        o.getSize = function() return { w = d.w or 0, h = d.h or 0 } end
        return o
    end,
}

package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = o.width or 0, h = o.height or 0 } end
        return o
    end,
}

package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }

local noop = function() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

G_reader_settings = {
    readSetting = function() return nil end,
    saveSetting = function() end,
    isTrue = function() return false end,
    nilOrTrue = function() return true end,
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
local Popup = package.loaded["floatingdictionary._require"]("modules/popup_widget")

local function makePopup(style_id, border_thickness)
    created_icons = {}
    local p = Popup:new({
        style_id = style_id,
        border_thickness = border_thickness,
        html_body = "<p>A very large pterosaur.</p>",
        header_word = "Quetzalcoatlus",
        button_icon_size = math.floor(24 * 0.8 * SCALE), -- 16pt popup font size
        button_row_height = math.floor(46 * 0.8 * SCALE),
        actions = {
            { spec = { icon = "appbar.search" }, callback = noop },
            { spec = { icon = "appbar.settings" }, callback = noop },
            { spec = { text = "W" }, callback = noop },
        },
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    return p
end

-- 1. Symmetric outer margins across all styles and border thicknesses
for _, style_id in ipairs({
    C.POPUP_STYLE_CLASSIC,
    C.POPUP_STYLE_KOBO,
    C.POPUP_STYLE_KOBO_COMPACT,
    C.POPUP_STYLE_KINDLE,
}) do
    local layout = Styles.getPopupStyleLayout(style_id)
    local expected_card_w = SCREEN_W - 2 * layout.card_outer_side_margin
    for _, border in ipairs({ 0, 2, 6, 10 }) do
        local p = makePopup(style_id, border)
        local container_w = p.container:getSize().w
        local outer_row = p[1][2] -- VerticalGroup { VerticalSpan(card_y), card_row }
        local outer_row_w = outer_row:getSize().w
        T.check(
            container_w == expected_card_w,
            string.format("%s (border=%d): container width %d == expected %d", style_id, border, container_w, expected_card_w)
        )
        T.check(
            outer_row_w == SCREEN_W,
            string.format("%s (border=%d): card_row width %d == screen width %d (symmetric left/right margins)", style_id, border, outer_row_w, SCREEN_W)
        )
    end
end

-- 2. Homogeneous icon size (1.0x) and symmetric inner padding across ALL 4 styles
do
    local base_icon = math.floor(24 * 0.8 * SCALE)
    local sizes_by_style = {}
    for _, style_id in ipairs({
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }) do
        local layout = Styles.getPopupStyleLayout(style_id)
        T.check(
            layout.content_padding_left == layout.content_padding_right,
            string.format("%s: inner left (%d) == right (%d) padding", style_id, layout.content_padding_left, layout.content_padding_right)
        )
        local p = makePopup(style_id, 2)
        local icon_w = created_icons[1] and created_icons[1].width or 0
        local icon_h = created_icons[1] and created_icons[1].height or 0
        sizes_by_style[style_id] = icon_w
        T.check(
            icon_w == base_icon and icon_h == base_icon,
            string.format("%s: icon size (%dx%d) matches base_icon (%d)", style_id, icon_w, icon_h, base_icon)
        )
        T.check(
            p.container:getSize().w == SCREEN_W - 2 * layout.card_outer_side_margin,
            string.format("%s: icons do not widen the card frame", style_id)
        )
    end

    T.check(
        sizes_by_style[C.POPUP_STYLE_CLASSIC] == sizes_by_style[C.POPUP_STYLE_KOBO]
            and sizes_by_style[C.POPUP_STYLE_KOBO] == sizes_by_style[C.POPUP_STYLE_KOBO_COMPACT]
            and sizes_by_style[C.POPUP_STYLE_KOBO_COMPACT] == sizes_by_style[C.POPUP_STYLE_KINDLE],
        "All 4 styles (Classic, Kobo, Kobo Compact, Kindle) render icons at the exact same size"
    )
end

-- 3. Kindle top-tab icons also match base_icon at default bar height
do
    created_icons = {}
    local base_icon = math.floor(24 * 0.8 * SCALE)
    local p = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        button_icon_size = base_icon,
        button_row_height = math.floor(46 * 0.8 * SCALE),
        kindle_top_bar_height = C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
        kindle_bottom_bar_height = C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT,
        kindle_tabs = {
            { label = "Dictionary", icon = "appbar.search", active = true },
            { label = "Highlight", icon = "appbar.settings", active = false, callback = noop },
        },
        actions = {
            { spec = { icon = "chevron.left" }, callback = noop },
            { spec = { icon = "chevron.right" }, callback = noop },
        },
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p ~= nil and #created_icons == 4, "Kindle builds both bottom-bar and top-tab icons")
    for idx, ic in ipairs(created_icons) do
        T.check(
            ic.width == base_icon and ic.height == base_icon,
            string.format("Kindle icon #%d (%dx%d) matches homogeneous base_icon (%d)", idx, ic.width, ic.height, base_icon)
        )
    end
end

-- 4. Kobo Compact wraps buttons to row 2 instead of truncating headword when crowded
do
    local crowded_actions = {}
    for _ = 1, 12 do
        table.insert(crowded_actions, { spec = { icon = "appbar.search" }, callback = noop })
    end
    local p_crowded = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        header_word = "semplicemente",
        header_counter = " · 1/3",
        header_font_face = { size = 38 },
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = crowded_actions,
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    -- Under overflow, makeHeaderWithButtons returns a VerticalGroup with 3 children
    -- (headword row, VerticalSpan, buttons row), keeping the card width intact.
    T.check(
        p_crowded.container:getSize().w == SCREEN_W - 2 * Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT).card_outer_side_margin,
        "Kobo Compact crowded header stays within card width when wrapping to 2 rows"
    )

    -- Kobo Compact with ACTION_CLOSE_POPUP keeps close button pinned to row 1 right
    -- in two-row overflow mode while action buttons wrap onto row 2 left-aligned.
    local close_called = 0
    local overflow_with_close = {}
    for _ = 1, 12 do
        table.insert(overflow_with_close, { spec = { icon = "appbar.search" }, callback = noop })
    end
    table.insert(overflow_with_close, {
        id = C.ACTION_CLOSE_POPUP,
        spec = { icon = C.ICON_CLOSE },
        keep_open = true,
        callback = function() close_called = close_called + 1 end,
    })
    local p_close_wrap = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        header_word = "Mirabelle Leicester",
        header_counter = " · 1/5",
        header_font_face = { size = 38 },
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        card_height_ratio = 0.4,
        actions = overflow_with_close,
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local function containsWidget(node, target)
        if node == target then return true end
        if type(node) ~= "table" then return false end
        for i = 1, #node do
            if containsWidget(node[i], target) then return true end
        end
        return false
    end
    local hdr_wrap = p_close_wrap:makeHeaderWithButtons(900, false)
    T.check(#hdr_wrap == 3, "two-row header with close_popup returns VerticalGroup of 3 children")
    local row1 = hdr_wrap[1]
    local row2 = hdr_wrap[3]
    T.check(containsWidget(row1[3], p_close_wrap._close_button), "close_popup button pinned to right end of row 1")
    T.check(p_close_wrap._close_button.align == "right" and p_close_wrap._close_button.padding_right == 0,
        "close_popup button aligned flush right with padding_right = 0")
    T.check(row1:getSize().w == 900, "row 1 fills exact content_width (900)")
    T.check(row2:getSize().w == 900, "row 2 fills exact content_width (900)")
    -- Row 2 contains only the 12 action buttons (23 items with spacers), not the close button.
    T.check(not containsWidget(row2, p_close_wrap._close_button) and #row2[1] == 23,
        "row 2 contains only the 12 action icons (with 11 spacers), close button excluded")
    -- Tapping the promoted close button invokes ACTION_CLOSE_POPUP's original action callback.
    p_close_wrap._close_button:onTapSelectButton()
    T.check(close_called == 1, "tapping pinned close_popup calls original action callback")

    -- Single-row Kobo Compact with icon Close button does not stack an extra
    -- header_gap on top of Close's inward 44dp left touch padding.
    local p_close_single = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        header_word = "Word",
        header_font_face = { size = 38 },
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        card_height_ratio = 0.4,
        actions = {
            { id = C.SMALL_MENU_ACTION_ADD_NOTE, spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_SETTINGS, spec = { icon = "appbar.settings" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
        },
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local hdr_single = p_close_single:makeHeaderWithButtons(900, false)
    T.check(hdr_single:getSize().w == 900, "single-row header with close_popup fills exact content_width (900)")
    T.check(p_close_single._close_button.align == "right" and p_close_single._close_button.padding_right == 0,
        "single-row close_popup stays flush right with padding_right = 0")
    -- With 24*SCALE icon inside >=44*SCALE touch box, inward left pad >=20*SCALE
    -- covers button_compact_gap + Size.padding.button, so no extra HorizontalSpan
    -- is inserted between buttons_group (#hdr_single == 4: left, spacer, buttons, close).
    T.check(#hdr_single == 4 and containsWidget(hdr_single[4], p_close_single._close_button),
        "single-row header omits redundant header_gap before Close icon button")

    -- pin_close_right = false renders ACTION_CLOSE_POPUP inline with the other buttons
    -- instead of promoting it to the right edge as self._close_button.
    local p_close_inline = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        header_word = "Word",
        header_font_face = { size = 38 },
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        card_height_ratio = 0.4,
        pin_close_right = false,
        actions = {
            { id = C.SMALL_MENU_ACTION_ADD_NOTE, spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
            { id = C.ACTION_SETTINGS, spec = { icon = "appbar.settings" }, callback = noop },
        },
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local hdr_inline = p_close_inline:makeHeaderWithButtons(900, false)
    T.check(p_close_inline._close_button == nil,
        "pin_close_right=false keeps ACTION_CLOSE_POPUP inline (not promoted to _close_button)")
    T.check(hdr_inline:getSize().w == 900 and #hdr_inline == 3,
        "inline Close popup header fills content_width without separate right Close slot")
end

-- 5. 100% max card height: symmetric margins, full-screen Kindle, automatic
--    top-right Close button (>= 85%), and bidirectional vertical swipe dismiss
do
    T.check(C.CARD_HEIGHT_RATIO_MAX == 1.00, "CARD_HEIGHT_RATIO_MAX raised to 1.00 (100%)")
    T.check(C.CARD_FULLSCREEN_CLOSE_RATIO == 0.85, "CARD_FULLSCREEN_CLOSE_RATIO is 0.85")

    -- Verify settings clamping via appearance_settings.lua
    local stored = {}
    local prev_settings = G_reader_settings
    G_reader_settings = {
        readSetting = function(_, k) return stored[k] end,
        saveSetting = function(_, k, v) stored[k] = v end,
        isTrue = function() return false end,
        nilOrTrue = function() return true end,
    }
    local FD = {}
    local Appearance = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
    Appearance.attach(FD)
    FD:setCardHeightRatio(1.00)
    T.check(FD:getCardHeightRatio() == 1.00, "setCardHeightRatio accepts 1.00 (100%)")
    FD:setCardHeightRatio(1.50)
    T.check(FD:getCardHeightRatio() == 1.00, "setCardHeightRatio clamps >1.00 to 1.00")
    FD:setCardHeightRatio(0.05)
    T.check(FD:getCardHeightRatio() == C.CARD_HEIGHT_RATIO_MIN, "setCardHeightRatio clamps <min to min")
    G_reader_settings = prev_settings

    -- Build a long HTML body so dynamic height stays at the ceiling (full screen)
    local long_lines = {}
    for i = 1, 80 do
        long_lines[i] = "<p>Definition sense " .. i .. ": a detailed multi-line learner dictionary entry with examples.</p>"
    end
    local long_html = table.concat(long_lines)

    for _, style_id in ipairs({
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }) do
        local layout = Styles.getPopupStyleLayout(style_id)
        local expected_w = SCREEN_W - 2 * layout.card_outer_side_margin
        local edge = layout.card_outer_bottom_margin
        local expected_top = math.max(edge, C.CARD_FULLSCREEN_TOP_CLEARANCE)
        local expected_max_h = SCREEN_H - expected_top - edge

        for _, anchor_top in ipairs({ true, false }) do
            for _, border in ipairs({ 0, 2, 6 }) do
                local closed = 0
                local p = Popup:new({
                    style_id = style_id,
                    border_thickness = border,
                    card_height_ratio = 1.00,
                    html_body = long_html,
                    header_word = "ephemeral",
                    button_icon_size = math.floor(24 * 0.8 * SCALE),
                    button_row_height = math.floor(46 * 0.8 * SCALE),
                    actions = {
                        { spec = { icon = "appbar.search" }, callback = noop },
                        { spec = { text = "W" }, callback = noop },
                    },
                    anchor_top = anchor_top,
                    popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
                    close_preview_callback = function()
                        closed = closed + 1
                        return true
                    end,
                })
                local csz = p.container:getSize()
                T.check(
                    csz.w == expected_w,
                    string.format("%s 100%% (top=%s, b=%d): width %d == %d", style_id, tostring(anchor_top), border, csz.w, expected_w)
                )
                T.check(
                    csz.h == expected_max_h and p.height == expected_max_h,
                    string.format("%s 100%% (top=%s, b=%d): height %d (container %d) == %d", style_id, tostring(anchor_top), border, p.height, csz.h, expected_max_h)
                )
                T.check(
                    p.card_y == expected_top and (SCREEN_H - (p.card_y + p.height)) == edge,
                    string.format("%s 100%% (top=%s, b=%d): top=%d (clears status bar >=%d), bottom=%d == edge=%d",
                        style_id, tostring(anchor_top), border, p.card_y, expected_top, SCREEN_H - (p.card_y + p.height), edge)
                )
                T.check(
                    p._close_button ~= nil,
                    string.format("%s 100%% (top=%s, b=%d): Close button created", style_id, tostring(anchor_top), border)
                )
                local bsz = p._close_button:getSize()
                T.check(
                    bsz.w >= 40 * SCALE,
                    string.format("%s 100%%: Close button width %d >= %d (e-ink touch target)", style_id, bsz.w, 40 * SCALE)
                )
                p._close_button.callback()
                T.check(closed == 1, string.format("%s 100%%: Close button triggers close_preview_callback", style_id))

                -- Full-screen card dismisses on BOTH north and south vertical swipes
                T.check(p._fills_screen == true, string.format("%s 100%%: _fills_screen is true", style_id))
                T.check(p:onSwipeFollow(nil, { direction = "north" }) == true and closed == 2,
                    string.format("%s 100%%: swipe north dismisses full-screen card", style_id))
                T.check(p:onSwipeFollow(nil, { direction = "south" }) == true and closed == 3,
                    string.format("%s 100%%: swipe south dismisses full-screen card", style_id))
            end
        end

        -- Compact card (70% and default 38%) must NOT show Close button
        local p_compact = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.70,
            html_body = "<p>Short definition.</p>",
            header_word = "cat",
            button_icon_size = math.floor(24 * 0.8 * SCALE),
            button_row_height = math.floor(46 * 0.8 * SCALE),
            actions = { { spec = { icon = "appbar.search" }, callback = noop } },
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_compact._close_button == nil, style_id .. " 70%: no Close button on compact card")
        T.check(p_compact._fills_screen == false, style_id .. " 70%: _fills_screen is false")
    end

    -- Compact directional swipe remains unchanged (bottom-anchored ignores north, closes on south)
    do
        local closed = 0
        local p_bottom = Popup:new({
            style_id = C.POPUP_STYLE_CLASSIC,
            border_thickness = 2,
            card_height_ratio = 0.50,
            html_body = "<p>Short definition.</p>",
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
            close_preview_callback = function()
                closed = closed + 1
                return true
            end,
        })
        T.check(p_bottom:onSwipeFollow(nil, { direction = "north" }) == false and closed == 0,
            "compact bottom card ignores swipe north")
        T.check(p_bottom:onSwipeFollow(nil, { direction = "south" }) == true and closed == 1,
            "compact bottom card closes on swipe south")
    end

    -- 100% card with short definition still shrinks dynamically while keeping Close button
    do
        local p_short_100 = Popup:new({
            style_id = C.POPUP_STYLE_CLASSIC,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = "<p>A small feline.</p>",
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_short_100._close_button ~= nil, "100% card with short entry still exposes Close button")
        T.check(p_short_100.height < SCREEN_H * 0.5, "100% card with short entry still shrinks dynamically")
        T.check(p_short_100._fills_screen == false, "100% card shrunk to short entry has _fills_screen == false")
    end

    -- Top-bar sharing at 100%: Kindle tabs, long breadcrumb, Word Review title, Kobo Compact with 0 actions
    do
        local p_kindle_tabs = Popup:new({
            style_id = C.POPUP_STYLE_KINDLE,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = long_html,
            kindle_top_bar_height = C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
            kindle_bottom_bar_height = C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT,
            kindle_tabs = {
                { label = "Dictionary", active = true },
                { label = "Highlight", active = false, callback = noop },
                { label = "Wikipedia", active = false, callback = noop },
                { label = "Translate", active = false, callback = noop },
            },
            actions = {
                { spec = { icon = "chevron.left" }, callback = noop },
                { spec = { icon = "chevron.right" }, callback = noop },
            },
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_kindle_tabs._close_button ~= nil, "Kindle 100% with tabs has Close button")
        T.check(p_kindle_tabs._kindle_tab_metrics ~= nil
            and p_kindle_tabs._close_button:getSize().h == p_kindle_tabs._kindle_tab_metrics.slot_h,
            "Kindle Close button uses exact tab slot_h for touch area and vertical alignment")
        T.check(p_kindle_tabs._close_button.icon_offset_y == p_kindle_tabs._kindle_tab_metrics.icon_offset_y,
            "Kindle Close button shares exact optical icon_offset_y with tab icons")
        T.check(p_kindle_tabs.container:getSize().w == SCREEN_W, "Kindle 100% with tabs + Close stays exact screen width")
        T.check(p_kindle_tabs.container:getSize().h == SCREEN_H - C.CARD_FULLSCREEN_TOP_CLEARANCE,
            "Kindle 100% with tabs + Close fills screen below top status bar")
        T.check(p_kindle_tabs.card_y == C.CARD_FULLSCREEN_TOP_CLEARANCE,
            "Kindle 100% starts cleanly below top status bar clearance")

        local p_breadcrumb = Popup:new({
            style_id = C.POPUP_STYLE_CLASSIC,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = long_html,
            breadcrumb_labels = {
                "alpha",
                "supercalifragilisticexpialidociouscompoundwordexceedingnormalwidth",
            },
            anchor_top = true,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        local classic_w = SCREEN_W - 2 * Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC).card_outer_side_margin
        T.check(p_breadcrumb._close_button ~= nil, "Classic 100% with breadcrumb has Close button")
        T.check(p_breadcrumb.container:getSize().w == classic_w, "Classic 100% with long breadcrumb + Close does not widen card")

        local p_review = Popup:new({
            style_id = C.POPUP_STYLE_KOBO,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = long_html,
            center_on_screen = true,
            custom_title = "Word to review",
            actions = {},
        })
        local kobo_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO)
        T.check(p_review._close_button ~= nil, "Word Review 100% has Close button in title bar")
        T.check(p_review.container:getSize().w == SCREEN_W - 2 * kobo_layout.card_outer_side_margin,
            "Word Review 100% title + Close stays exact card width")
        T.check(p_review.card_y == math.max(kobo_layout.card_outer_bottom_margin, C.CARD_FULLSCREEN_TOP_CLEARANCE),
            "Word Review 100% starts cleanly below top status bar clearance")

        local p_kc_empty = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = long_html,
            header_word = "ubiquitous",
            actions = {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_kc_empty._close_button ~= nil, "Kobo Compact 100% with 0 user actions still shows Close button")
        T.check(p_kc_empty._close_button.align == "right" and p_kc_empty._close_button.padding_right == 0,
            "Close button is flush-right aligned to content_width margin")
        T.check(p_kc_empty.container:getSize().w == SCREEN_W - 2 * Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT).card_outer_side_margin,
            "Kobo Compact 100% with 0 user actions stays exact card width")

        -- Kobo Compact 100% with 12 crowded buttons + large headword (2-row header):
        -- Close button stays pinned on row 1 (same row as headword), right-aligned
        -- to content_width, NOT pushed down onto row 2 with the action buttons.
        local kc_12_actions = {}
        for _ = 1, 12 do
            table.insert(kc_12_actions, { spec = { icon = "appbar.search" }, callback = noop })
        end
        local p_kc_12 = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = 1.00,
            html_body = long_html,
            header_word = "announcement",
            header_font_face = { size = 38 },
            button_icon_size = 24 * SCALE,
            button_row_height = 46 * SCALE,
            actions = kc_12_actions,
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        local kc_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT)
        local kc_expected_w = SCREEN_W - 2 * kc_layout.card_outer_side_margin
        T.check(p_kc_12._close_button ~= nil, "Kobo Compact 100% with 12 buttons has Close button")
        T.check(p_kc_12.container:getSize().w == kc_expected_w,
            "Kobo Compact 100% with 12 buttons stays exact card width")
        -- Inspect header VerticalGroup: row 1 is body_rows[2][2][1], row 2 is body_rows[2][2][3]
        local header_vg = p_kc_12.container[1][2][2]
        local row1 = header_vg[1]
        local row2 = header_vg[3]
        local function containsWidget(node, target)
            if node == target then return true end
            if type(node) ~= "table" then return false end
            for i = 1, #node do
                if containsWidget(node[i], target) then return true end
            end
            return false
        end
        T.check(containsWidget(row1, p_kc_12._close_button),
            "Kobo Compact 100% 2-row header: Close button is on row 1 (headword row)")
        T.check(not containsWidget(row2, p_kc_12._close_button),
            "Kobo Compact 100% 2-row header: Close button is NOT on row 2 (actions row)")
        T.check(row1:getSize().w == row2:getSize().w,
            "Kobo Compact 100% 2-row header: row 1 (with Close) and row 2 match exact content_width")
    end

    -- 6. Custom Close button icon (ACTION_CLOSE virtual action + Appearance menu)
    do
        local stored = {}
        local prev_settings = G_reader_settings
        G_reader_settings = {
            readSetting = function(_, k) return stored[k] end,
            saveSetting = function(_, k, v) stored[k] = v end,
            isTrue = function() return false end,
            nilOrTrue = function() return true end,
        }
        local FD = {
            getExternalActions = function() return {} end,
            isShowExternalButtonsEnabled = function() return false end,
            getActionCustomIcon = function() return nil end,
        }
        local Appearance = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
        local ButtonSettings = package.loaded["floatingdictionary._require"]("modules/button_settings")
        Appearance.attach(FD)
        ButtonSettings.attach(FD)

        local close_action = FD:getActionById(C.ACTION_CLOSE)
        T.check(close_action ~= nil and close_action.id == C.ACTION_CLOSE,
            "ACTION_CLOSE resolves via getActionById for the icon picker")
        local leaked = false
        for _, a in ipairs(FD:getVisibleActions()) do
            if a.id == C.ACTION_CLOSE then leaked = true end
        end
        T.check(not leaked, "ACTION_CLOSE never leaks into footer visible actions")

        local function hasCloseIconMenuItem(items)
            for _, it in ipairs(items) do
                local txt = it.text or (it.text_func and it.text_func()) or ""
                if txt:find("Close button icon", 1, true) then
                    return true
                end
            end
            return false
        end

        FD:setCardHeightRatio(0.70)
        T.check(not hasCloseIconMenuItem(FD:genAppearanceMenu()),
            "Appearance menu hides Close button icon when card height < 85%")
        FD:setCardHeightRatio(0.85)
        T.check(hasCloseIconMenuItem(FD:genAppearanceMenu()),
            "Appearance menu shows Close button icon when card height >= 85%")
        FD:setCardHeightRatio(1.00)
        local app_menu_100 = FD:genAppearanceMenu()
        local anim_idx, close_idx
        for idx, it in ipairs(app_menu_100) do
            local txt = it.text or (it.text_func and it.text_func()) or ""
            if txt == "Enable card transition animations" then anim_idx = idx end
            if txt:find("Close button icon:", 1, true) then close_idx = idx end
        end
        T.check(close_idx ~= nil and anim_idx ~= nil and close_idx == anim_idx + 1,
            "Appearance menu places Close button icon in section 4 after Enable card transition animations when card height == 100%")
        G_reader_settings = prev_settings

        local p_custom_x = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = 1.00,
            close_icon_file = "/custom/icons/close-alt.svg",
            html_body = long_html,
            header_word = "announcement",
            actions = {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_custom_x._close_button ~= nil, "Popup with custom close_icon_file creates Close button")
        T.check(p_custom_x._close_button.icon_file == "/custom/icons/close-alt.svg"
            and p_custom_x._close_button.icon == nil,
            "Custom close_icon_file overrides built-in Close icon")
        T.check(p_custom_x._close_button.align == "right" and p_custom_x._close_button.padding_right == 0,
            "Custom Close button keeps flush-right margin alignment")
    end
end

-- Minimal mode: no button, tab, breadcrumb or title in any style, at any
-- height, and the card still closes and still fits its frame.
do
    local function countTappable(node, seen)
        seen = seen or {}
        if type(node) ~= "table" or seen[node] then
            return 0
        end
        seen[node] = true
        local n = node.callback and 1 or 0
        for _, child in ipairs(node) do
            n = n + countTappable(child, seen)
        end
        return n
    end

    for _, style in ipairs(Styles.POPUP_STYLES) do
        for _, ratio in ipairs({ 0.38, 1.00 }) do
            local closed = 0
            local function build(minimal)
                return Popup:new({
                    style_id = style.id,
                    minimal = minimal,
                    border_thickness = 2,
                    card_height_ratio = ratio,
                    html_body = "<p>Short definition.</p>",
                    header_word = "ephemeral",
                    actions = { { spec = { text = "W" }, callback = noop } },
                    kindle_tabs = { { label = "Dictionary", active = true }, { label = "Wiki", callback = noop } },
                    breadcrumb_labels = { "one", "two" },
                    breadcrumb_callback = noop,
                    close_preview_callback = function()
                        closed = closed + 1
                        return true
                    end,
                })
            end
            local name = string.format("minimal %s %d%%", style.id, ratio * 100)
            local full, p = build(false), build(true)
            T.check(countTappable(full.container) > 0, name .. ": normal card has buttons")
            T.check(countTappable(p.container) == 0, name .. ": nothing tappable on the card")
            T.check(p._close_button == nil, name .. ": no Close button")
            T.check(p.height < full.height, name .. ": card is shorter without the bars")
            T.check(p.container:getSize().h == p.height,
                string.format("%s: container height %d == %d", name, p.container:getSize().h, p.height))
            T.check(p:onSwipeFollow(nil, { direction = "south" }) == true and closed == 1,
                name .. ": swipe still closes the card")
        end
    end

    local review = Popup:new({ minimal = true, custom_title = "Word to review", html_body = "<p>x</p>" })
    T.check(review.custom_title == nil, "minimal: review card has no title")
end

-- Regression: card_height_ratio = 1.0 stays 100% across open -> Lookup history
-- -> close -> new word, and onActionButton does not double-close / re-arm animation.
do
    local prev_settings = G_reader_settings
    local prev_anim = package.loaded["floatingdictionary.modules/animation"]
    local prev_ui = package.loaded["ui/uimanager"]
    local prev_kvp = package.loaded["ui/widget/keyvaluepage"]
    local prev_ds = package.loaded["datastorage"]
    local prev_ld = package.loaded["luadata"]
    local store = {}
    G_reader_settings = {
        readSetting = function(_, k) return store[k] end,
        saveSetting = function(_, k, v) store[k] = v end,
        isTrue = function(_, k) return store[k] == true end,
        nilOrTrue = function(_, k) return store[k] ~= false end,
    }
    local animate_close_calls = 0
    local animate_show_calls = 0
    local close_calls = {}
    local shown_kvp = 0
    local last_kvp = nil
    local kvp_entries = { { word = "alpha", time = 1, book_title = "Test Book" } }
    local lookup_calls = {}
    local next_ticks = {}
    local event_order = {}
    local function flushNextTicks()
        while #next_ticks > 0 do
            local fn = table.remove(next_ticks, 1)
            fn()
        end
    end
    package.loaded["ui/uimanager"] = {
        show = function(_, w)
            if w and w.title == "Dictionary lookup history" then
                shown_kvp = shown_kvp + 1
                last_kvp = w
            else
                table.insert(event_order, { kind = "show", widget = w })
            end
        end,
        close = function(_, w) table.insert(close_calls, w) end,
        setDirty = function(_, widget, mode)
            table.insert(event_order, { kind = "dirty", widget = widget, mode = mode })
        end,
        nextTick = function(_, fn) table.insert(next_ticks, fn) end,
        scheduleIn = noop,
    }
    package.loaded["ui/widget/keyvaluepage"] = { new = function(_, o) return o end }
    package.loaded["datastorage"] = { getSettingsDir = function() return "/tmp" end }
    package.loaded["luadata"] = {
        open = function()
            return {
                readSetting = function()
                    return kvp_entries
                end,
            }
        end,
    }

    local Actions = dofile(T.plugin .. "/modules/actions.lua")
    local Anim = package.loaded["floatingdictionary.modules/animation"]
    local orig_anim_close = Anim and Anim.animateClose
    local orig_anim_show = Anim and Anim.animateShow
    if Anim then
        Anim.animateClose = function()
            animate_close_calls = animate_close_calls + 1
        end
        Anim.animateShow = function()
            animate_show_calls = animate_show_calls + 1
        end
    end

    local owner = {
        path = T.plugin,
        popup_stack = {},
        cascade_history = {},
        getExternalActions = function() return {} end,
        getDictionaryRankMap = function() return {} end,
        getInterfaceFontSize = function() return 20 end,
        getVisibleActions = function() return {} end,
        getActionCustomIcon = function() return nil end,
    }
    local req = package.loaded["floatingdictionary._require"]
    req("modules/appearance_settings").attach(owner)
    Actions.attach(owner)
    req("modules/preview").attach(owner)
    owner.lookupSelectedWord = function(_, _, text)
        table.insert(lookup_calls, text)
        return true
    end

    -- Refresh UIManager upvalue used inside preview/popup_widget by invoking
    -- the real onActionButton + closeAllCards + Popup:new sequence directly.
    local history_lines = {}
    for i = 1, 80 do
        history_lines[i] = "<p>Definition sense " .. i .. ": a detailed multi-line learner dictionary entry with examples.</p>"
    end
    local long_html = table.concat(history_lines)
    owner:setCardHeightRatio(1.0)
    owner:setPopupStyle(C.POPUP_STYLE_KOBO_COMPACT)
    local edge = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT).card_outer_bottom_margin
    local expected_h = SCREEN_H - math.max(edge, C.CARD_FULLSCREEN_TOP_CLEARANCE) - edge
    local function openFull(word)
        local p = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = owner:getCardHeightRatio(),
            html_body = long_html,
            header_word = word,
            actions = {
                {
                    spec = { text = "H" },
                    callback = function()
                        return owner:runAction(C.ACTION_LOOKUP_HISTORY, {}, word, noop)
                    end,
                },
            },
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        owner.popup_stack = { p }
        owner.cascade_history = { { word = word, results = { { word = word, dict = "D", definition = long_html } } } }
        owner.current_popup = p
        return p
    end

    local p1 = openFull("first")
    T.check(p1.height == expected_h, string.format("100%% before Lookup history: %d == %d", p1.height, expected_h))

    p1:onActionButton(1)
    T.check(p1._closed_by_action == true, "onActionButton marks popup _closed_by_action")
    T.check(animate_close_calls == 0, "closeStackTop skips duplicate animateClose after onActionButton")
    T.check(#owner.popup_stack == 0 and #owner.cascade_history == 0, "Lookup history empties stack and cascade history")
    T.check(owner:getCardHeightRatio() == 1.0, "Lookup history leaves card_height_ratio at 1.0")
    T.check(shown_kvp == 1 and last_kvp and type(last_kvp.close_callback) == "function",
        "Lookup history opens KeyValuePage with close_callback")

    -- Closing KeyValuePage with X (no entry selected) defers restore via nextTick,
    -- marks the full screen dirty first, and skips partial wipe animation.
    event_order = {}
    animate_show_calls = 0
    last_kvp.close_callback()
    T.check(#owner.popup_stack == 0 and #next_ticks == 1,
        "Lookup history close_callback defers card restore via nextTick")
    flushNextTicks()
    T.check(#owner.popup_stack == 1 and #owner.cascade_history == 1,
        "Lookup history close_callback reopens previous card when no entry selected")
    T.check(event_order[1] and event_order[1].kind == "dirty"
        and event_order[1].widget == "all" and event_order[1].mode == "ui",
        "nextTick calls UIManager:setDirty('all', 'ui') before restoring card")
    T.check(event_order[2] and event_order[2].kind == "show"
        and event_order[2].widget == owner.current_popup,
        "restored card is shown right after full-screen setDirty")
    T.check(animate_show_calls == 0,
        "restoring card after Lookup history skips wipe animation")
    T.check(owner.cascade_history[1].word == "first",
        "reopened card preserves previous headword")
    T.check(owner.current_popup and owner.current_popup.height == expected_h,
        string.format("reopened card preserves 100%% height (%s == %d, ratio=%s, html_len=%s, style=%s)",
            tostring(owner.current_popup and owner.current_popup.height),
            expected_h,
            tostring(owner.current_popup and owner.current_popup.card_height_ratio),
            tostring(owner.current_popup and #(owner.current_popup.html_body or "")),
            tostring(owner.current_popup and owner.current_popup.style_id)))

    -- Duplicate close_callback does not reopen a second card
    local restored_popup = owner.current_popup
    last_kvp.close_callback()
    flushNextTicks()
    T.check(#owner.popup_stack == 1 and owner.current_popup == restored_popup,
        "repeated close_callback does not reopen card twice")

    -- Selecting an entry prevents close_callback from reopening the old card
    local p_sel = openFull("before_pick")
    last_kvp = nil
    p_sel:onActionButton(1)
    T.check(#owner.popup_stack == 0 and last_kvp ~= nil, "second Lookup history opens cleanly")
    last_kvp.kv_pairs[2].callback()
    T.check(#lookup_calls == 1 and lookup_calls[1] == "alpha", "selecting history entry runs lookup")
    last_kvp.close_callback()
    flushNextTicks()
    T.check(#owner.popup_stack == 0 and #owner.cascade_history == 0,
        "close_callback does not reopen old card after selecting a history entry")

    -- Empty history restores card instead of leaving user on book without card
    local p_empty = openFull("empty_case")
    kvp_entries = {}
    last_kvp = nil
    animate_show_calls = 0
    p_empty:onActionButton(1)
    T.check(#owner.popup_stack == 1 and owner.cascade_history[1].word == "empty_case",
        "empty Lookup history restores active card")
    T.check(animate_show_calls == 0,
        "empty Lookup history restore skips wipe animation")

    local p2 = openFull("second")
    T.check(p2.card_height_ratio == 1.0, "reopened card receives card_height_ratio = 1.0")
    T.check(p2.height == expected_h, string.format("100%% after Lookup history: %d == %d", p2.height, expected_h))

    -- Depth-2 cascade (e.g. invidious -> Edit -> invidia) leaves popup_stack=1,
    -- cascade_history=2 after hideOlderStackCards; closeAllCards must drain both
    -- so closing Lookup history restores invidia with its full breadcrumb trail.
    kvp_entries = { { word = "alpha", book_title = "Book", time = 0 } }
    last_kvp = nil
    local p_depth2 = openFull("invidia")
    owner.cascade_history = {
        { word = "invidious", results = { { word = "invidious", dict = "D", definition = long_html } } },
        { word = "invidia", results = { { word = "invidia", dict = "D", definition = long_html } } },
    }
    p_depth2:onActionButton(1)
    T.check(#owner.popup_stack == 0 and #owner.cascade_history == 0,
        "depth-2 Lookup history drains both popup_stack and cascade_history")
    T.check(last_kvp ~= nil and type(last_kvp.close_callback) == "function",
        "depth-2 Lookup history opens KeyValuePage with close_callback")
    last_kvp.close_callback()
    flushNextTicks()
    T.check(#owner.popup_stack == 1 and #owner.cascade_history == 2,
        "depth-2 Lookup history close restores full cascade_history")
    T.check(owner.cascade_history[1].word == "invidious" and owner.cascade_history[2].word == "invidia",
        "depth-2 restore keeps invidious -> invidia order")
    local crumbs = owner.current_popup and owner.current_popup.breadcrumb_labels
    T.check(type(crumbs) == "table" and crumbs[1] == "invidious" and crumbs[2] == "invidia",
        "depth-2 restored popup preserves breadcrumb labels")

    if Anim then
        Anim.animateClose = orig_anim_close
        Anim.animateShow = orig_anim_show
    end
    package.loaded["floatingdictionary.modules/animation"] = prev_anim
    package.loaded["ui/uimanager"] = prev_ui
    package.loaded["ui/widget/keyvaluepage"] = prev_kvp
    package.loaded["datastorage"] = prev_ds
    package.loaded["luadata"] = prev_ld
    G_reader_settings = prev_settings
end

-- 11. Classic justify footer scales proportionally on overflow (never exceeds available width)
do
    local actions = {}
    for i = 1, 10 do
        table.insert(actions, {
            spec = { text = "VeryLongButtonLabel_" .. i },
            callback = noop,
        })
    end
    local p_over = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        html_body = "<p>Definition.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = actions,
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local width = 300
    local row = p_over:makeButtons(width, actions)
    local sep_w = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC).button_row_separator_width
    local expected_avail = width - sep_w * (#actions - 1)
    local sum_w = 0
    local count_btn = 0
    local all_truncatable = true
    for _, child in ipairs(row) do
        if child.text and child.width then
            sum_w = sum_w + child.width
            count_btn = count_btn + 1
            if child.no_truncate ~= false then
                all_truncatable = false
            end
        end
    end
    T.check(count_btn == #actions, "justify overflow rendered all buttons")
    T.check(sum_w == expected_avail,
        string.format("justify overflow sum(width) %d == available %d", sum_w, expected_avail))
    T.check(all_truncatable, "justify overflow allows ellipsis (no_truncate == false)")
end

-- Memoization check for Styles.buildFontFaceCss / Styles.getDocFontFace
do
    local cre_calls = 0
    local orig_credoc = package.loaded["document/credocument"]
    local orig_font_get = package.loaded["ui/font"].getFace
    package.loaded["document/credocument"] = {
        engineInit = function()
            return {
                getFontFaceFilenameAndFaceIndex = function(family, bold, italic)
                    cre_calls = cre_calls + 1
                    local suffix = (bold and "b" or "") .. (italic and "i" or "")
                    return "/fonts/" .. family .. suffix .. ".ttf", 0
                end,
            }
        end,
    }
    package.loaded["ui/font"].getFace = function(_, path, sz, idx)
        return { path = path, size = sz, idx = idx }
    end
    local fake_plugin = { ui = { font = { font_face = "MemoTestFont" } } }

    local css1 = Styles.buildFontFaceCss("MemoTestFont")
    local calls_after_css1 = cre_calls
    local css2 = Styles.buildFontFaceCss("MemoTestFont")
    T.check(css1 ~= nil and css1 == css2, "buildFontFaceCss returns identical memoized CSS")
    T.check(cre_calls == calls_after_css1, "buildFontFaceCss cache hit skips CRE calls")

    local f1, ex1 = Styles.getDocFontFace(fake_plugin, 22, true, false)
    local calls_after_f1 = cre_calls
    local f2, ex2 = Styles.getDocFontFace(fake_plugin, 22, true, false)
    T.check(f1 == f2 and ex1 == true and ex2 == true, "getDocFontFace returns memoized face and exact flag")
    T.check(cre_calls == calls_after_f1, "getDocFontFace cache hit skips CRE calls")

    package.loaded["document/credocument"] = orig_credoc
    package.loaded["ui/font"].getFace = orig_font_get
end

-- Parity check for highlight_styles wavy LUT (period 14) + Color8 caching
do
    local color8_calls = 0
    local painted = {}
    local orig_rv = package.loaded["apps/reader/modules/readerview"]
    local orig_rh = package.loaded["apps/reader/modules/readerhighlight"]
    local orig_bb = package.loaded["ffi/blitbuffer"]
    local orig_uim = package.loaded["ui/uimanager"]
    local orig_flag = orig_uim._floatingdictionary_highlight_styles_patched
    orig_uim._floatingdictionary_highlight_styles_patched = nil
    local rv = { drawHighlightRect = function() end }
    local rh = { getHighlightStyles = function() return {} end }
    package.loaded["apps/reader/modules/readerview"] = rv
    package.loaded["apps/reader/modules/readerhighlight"] = rh
    orig_bb.isColor8 = function() return true end
    local orig_color8 = orig_bb.Color8
    orig_bb.Color8 = function(v)
        color8_calls = color8_calls + 1
        return v
    end
    dofile(T.plugin .. "/modules/highlight_styles.lua")

    local bb = {
        paintRect = function(_, x, y, w, h, c)
            table.insert(painted, { x = x, y = y, w = w, h = h, c = c })
        end,
    }
    local fake_self = { highlight = {} }
    rv.drawHighlightRect(fake_self, bb, 0, 0, { x = 10, y = 20, w = 28, h = 16 }, "wavy_underline", 0, nil)
    T.check(#painted == 28, "wavy_underline draws one segment per horizontal pixel")
    local lut_ok = true
    for i = 0, 27 do
        local expected_dy = math.floor(math.sin(i / 7 * math.pi) * 4 + 0.5)
        if painted[i + 1].y ~= (20 + 16 - 2 + expected_dy) then
            lut_ok = false
            break
        end
    end
    T.check(lut_ok, "wavy_underline LUT matches math.sin(i / 7 * pi) * 4 across two full periods")
    local calls_first = color8_calls
    rv.drawHighlightRect(fake_self, bb, 0, 0, { x = 10, y = 20, w = 28, h = 16 }, "wavy_underline", 0, nil)
    T.check(color8_calls == calls_first, "drawHighlightRect reuses cached Blitbuffer.Color8 per style_id")

    orig_bb.Color8 = orig_color8
    orig_uim._floatingdictionary_highlight_styles_patched = orig_flag
    package.loaded["apps/reader/modules/readerview"] = orig_rv
    package.loaded["apps/reader/modules/readerhighlight"] = orig_rh
end

-- Audit #2: in-place ScrollHtmlWidget resize avoids second MuPDF parse
do
    local shw_mod = package.loaded["ui/widget/scrollhtmlwidget"]
    local orig_new = shw_mod.new
    local shw_builds = 0
    local layout_calls = {}
    local reset_layout_calls = 0
    local force_overflow_on_shrink = false

    shw_mod.new = function(_, o)
        shw_builds = shw_builds + 1
        local h = o.height
        local box_w = o.width - 14
        local box = {
            dimen = { x = 0, y = 0, w = box_w, h = h },
            page_count = 1,
            page_number = 1,
            freeBb = function() end,
            document = {
                layoutDocument = function(_, lw, lh)
                    table.insert(layout_calls, { w = lw, h = lh })
                end,
                getPages = function()
                    local last = layout_calls[#layout_calls]
                    if force_overflow_on_shrink and last and last.h < h then
                        return 2
                    end
                    return 1
                end,
            },
        }
        local hg = {
            resetLayout = function() reset_layout_calls = reset_layout_calls + 1 end,
        }
        local w = {
            width = o.width,
            height = h,
            dimen = { x = 0, y = 0, w = o.width, h = h },
            htmlbox_widget = box,
            v_scroll_bar = { height = h, enable = false, dimen = { w = 6, h = h } },
            _updateScrollBar = function() end,
            getSinglePageHeight = function() return 60 end,
            free = function() end,
            [1] = hg,
        }
        return w
    end

    local p_resize = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        html_body = "<p>Short.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {},
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(shw_builds == 1, "short definition constructs ScrollHtmlWidget only once (got " .. shw_builds .. ")")
    T.check(#layout_calls == 1 and p_resize.htmlwidget.height == layout_calls[1].h
        and p_resize.htmlwidget.dimen.h == layout_calls[1].h
        and p_resize.htmlwidget.v_scroll_bar.height == layout_calls[1].h
        and p_resize.htmlwidget.htmlbox_widget.dimen.h == layout_calls[1].h,
        "in-place resize updates document, widget, scrollbar, and box dimensions")
    T.check(reset_layout_calls == 1, "in-place resize resets HorizontalGroup cached layout")

    shw_builds = 0
    layout_calls = {}
    force_overflow_on_shrink = true
    local p_revert = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        html_body = "<p>Short but wraps when shrunk.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {},
        anchor_top = true,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(shw_builds == 1, "overflow-on-shrink revert constructs ScrollHtmlWidget only once")
    T.check(#layout_calls == 2 and layout_calls[2].h == p_revert.htmlwidget.height,
        "overflow-on-shrink reverts layoutDocument back to original ceiling height")

    shw_mod.new = orig_new
end

-- Audit #1: animation copies only card.dimen instead of the full screen
do
    local orig_uim = package.loaded["ui/uimanager"]
    local orig_dev = package.loaded["device"]
    local orig_bb = package.loaded["ffi/blitbuffer"]
    local orig_up = package.loaded["userpatch"]
    local orig_dbg = package.loaded["dbg"]
    local orig_anim_mod = package.loaded["floatingdictionary.modules/animation"]

    local full_copies = 0
    local alloc_sizes = {}
    local refresh_regions = {}
    local screen_bb = {
        getWidth = function() return 800 end,
        getHeight = function() return 1000 end,
        getType = function() return 1 end,
        copy = function() full_copies = full_copies + 1; return { free = function() end } end,
        blitFrom = function() end,
    }
    local saved_screen = orig_dev.screen
    orig_dev.screen = {
        bb = screen_bb,
        device = { isMTK = function() return false end },
        refreshUI = function(_, x, y, w, h)
            table.insert(refresh_regions, { x = x, y = y, w = w, h = h })
        end,
    }
    local orig_can_anim = orig_dev.canDoSwipeAnimation
    orig_dev.canDoSwipeAnimation = function() return true end

    local orig_bb_new = orig_bb.new
    orig_bb.new = function(w, h)
        table.insert(alloc_sizes, { w = w, h = h })
        return { blitFrom = function() end, free = function() end }
    end

    local orig_patch_flag = orig_uim._floatingdictionary_repaint_patched
    local orig_repaint = orig_uim._repaint
    local orig_refresh = orig_uim._refresh
    local orig_show = orig_uim.show
    local orig_yield = orig_uim.yieldToEPDC
    local orig_ws = orig_uim._window_stack
    local orig_dirty = orig_uim._dirty
    local orig_rfs = orig_uim._refresh_func_stack
    local orig_rs = orig_uim._refresh_stack

    orig_uim._floatingdictionary_repaint_patched = nil
    orig_uim._repaint = function() end
    orig_uim._refresh = function() end
    orig_uim._window_stack = {}
    orig_uim._dirty = {}
    orig_uim._refresh_func_stack = {}
    orig_uim._refresh_stack = {}
    orig_uim.yieldToEPDC = function() end
    orig_uim.show = function(_, w)
        table.insert(orig_uim._window_stack, { widget = w, x = 0, y = 0 })
        orig_uim._dirty[w] = "ui"
    end
    package.loaded["userpatch"] = {
        getUpValue = function(_, name)
            if name == "refresh_methods" then return { ui = function() end, partial = function() end, full = function() end } end
            if name == "update_dither" then return function(d) return d end end
        end,
    }
    package.loaded["dbg"] = { v = function() end }

    local Anim = dofile(T.plugin .. "/modules/animation.lua")
    local card_widget = {
        width = 780,
        height = 240,
        card_y = 750,
        paintTo = function() end,
    }
    Anim.animateShow(card_widget, true)
    orig_uim:_repaint()

    T.check(full_copies == 0, "region animation performs zero full-screen bb:copy() calls")
    T.check(#alloc_sizes == 2
        and alloc_sizes[1].w == 780 and alloc_sizes[1].h == 240
        and alloc_sizes[2].w == 780 and alloc_sizes[2].h == 240,
        "animation allocates saved_bb and new_bb strictly for card region (780x240)")
    local final_ref = refresh_regions[#refresh_regions]
    T.check(final_ref and final_ref.x == 10 and final_ref.y == 750
        and final_ref.w == 780 and final_ref.h == 240,
        "final animation refreshUI covers only card region (10,750,780,240)")

    orig_dev.screen = saved_screen
    orig_dev.canDoSwipeAnimation = orig_can_anim
    orig_bb.new = orig_bb_new
    orig_uim._floatingdictionary_repaint_patched = orig_patch_flag
    orig_uim._repaint = orig_repaint
    orig_uim._refresh = orig_refresh
    orig_uim.show = orig_show
    orig_uim.yieldToEPDC = orig_yield
    orig_uim._window_stack = orig_ws
    orig_uim._dirty = orig_dirty
    orig_uim._refresh_func_stack = orig_rfs
    orig_uim._refresh_stack = orig_rs
    package.loaded["userpatch"] = orig_up
    package.loaded["dbg"] = orig_dbg
    package.loaded["floatingdictionary.modules/animation"] = orig_anim_mod
end

-- =========================================================================
-- 10. Top/Bottom pin modes, Fixed card height, and Close popup context button
-- =========================================================================
do
    -- Settings backward compatibility & Kindle interaction
    local store = {}
    local orig_settings = G_reader_settings
    G_reader_settings = {
        readSetting = function(_, k) return store[k] end,
        saveSetting = function(_, k, v) store[k] = v end,
        isTrue = function(_, k) return store[k] == true end,
        nilOrTrue = function(_, k) return store[k] ~= false end,
    }
    local FD = {}
    FD.__index = FD
    dofile(T.plugin .. "/modules/appearance_settings.lua").attach(FD)
    dofile(T.plugin .. "/modules/button_settings.lua").attach(FD)
    dofile(T.plugin .. "/modules/actions.lua").attach(FD)
    function FD:getExternalActions() return {} end
    local fd = setmetatable({ path = T.plugin }, FD)

    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_NEAR_WORD,
        "unset position mode stays near_word")
    T.check(fd:isCardHeightFixed() == false,
        "unset fixed card height defaults to false")

    fd:setPopupPositionMode(C.POPUP_POSITION_TOP)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_TOP,
        "Classic honors POPUP_POSITION_TOP")
    fd:setPopupStyle(C.POPUP_STYLE_KINDLE)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_TOP,
        "Kindle honors explicit POPUP_POSITION_TOP")
    fd:setPopupPositionMode(C.POPUP_POSITION_BOTTOM)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_BOTTOM,
        "Kindle honors explicit POPUP_POSITION_BOTTOM")
    fd:setPopupPositionMode(C.POPUP_POSITION_NEAR_WORD)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE,
        "Kindle still forces near_word to screen_edge")
    fd:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_NEAR_WORD,
        "returning to Classic restores saved near_word")

    -- Popup positioning ignores boxes and anchors flush to pinned edge; swipe matches pin
    local layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC)
    local edge = layout.card_outer_bottom_margin
    local closed_top = 0
    local p_top = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.40,
        html_body = "<p>Short.</p>",
        anchor_top = false, -- overridden by POPUP_POSITION_TOP
        boxes = { { x = 100, y = 200, w = 80, h = 24 } },
        popup_position_mode = C.POPUP_POSITION_TOP,
        close_preview_callback = function() closed_top = closed_top + 1; return true end,
    })
    T.check(p_top.card_y == edge and p_top.anchor_top == true,
        "POPUP_POSITION_TOP pins flush to top margin and overrides anchor_top")
    T.check(p_top:onSwipeFollow(nil, { direction = "south" }) == false and closed_top == 0,
        "POPUP_POSITION_TOP does not dismiss on south swipe")
    T.check(p_top:onSwipeFollow(nil, { direction = "north" }) == true and closed_top == 1,
        "POPUP_POSITION_TOP dismisses on north swipe")

    local closed_bot = 0
    local p_bot = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.40,
        html_body = "<p>Short.</p>",
        anchor_top = true, -- overridden by POPUP_POSITION_BOTTOM
        boxes = { { x = 100, y = 700, w = 80, h = 24 } },
        popup_position_mode = C.POPUP_POSITION_BOTTOM,
        close_preview_callback = function() closed_bot = closed_bot + 1; return true end,
    })
    T.check(p_bot.card_y == SCREEN_H - p_bot.height - edge and p_bot.anchor_top == false,
        "POPUP_POSITION_BOTTOM pins flush to bottom margin and overrides anchor_top")
    T.check(p_bot:onSwipeFollow(nil, { direction = "north" }) == false and closed_bot == 0,
        "POPUP_POSITION_BOTTOM does not dismiss on north swipe")
    T.check(p_bot:onSwipeFollow(nil, { direction = "south" }) == true and closed_bot == 1,
        "POPUP_POSITION_BOTTOM dismisses on south swipe")

    -- Fixed card height vs dynamic height for short content
    local expected_fixed_h = math.floor(SCREEN_H * 0.45) - edge
    local p_dyn = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.45,
        fixed_height = false,
        html_body = "<p>Tiny.</p>",
        popup_position_mode = C.POPUP_POSITION_BOTTOM,
    })
    local p_fix = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.45,
        fixed_height = true,
        html_body = "<p>Tiny.</p>",
        popup_position_mode = C.POPUP_POSITION_BOTTOM,
    })
    T.check(p_dyn.height < expected_fixed_h,
        "dynamic card shrinks for short content (" .. p_dyn.height .. " < " .. expected_fixed_h .. ")")
    T.check(p_fix.height == expected_fixed_h,
        "fixed card stays at full configured max height (" .. p_fix.height .. " == " .. expected_fixed_h .. ")")

    -- ACTION_CLOSE_POPUP: hidden by default, separate from ACTION_CLOSE, runs popCard()
    local close_popup_act = fd:getActionById(C.ACTION_CLOSE_POPUP)
    T.check(close_popup_act ~= nil and close_popup_act.id == C.ACTION_CLOSE_POPUP
        and C.ACTION_CLOSE_POPUP ~= C.ACTION_CLOSE,
        "ACTION_CLOSE_POPUP resolves via getActionById and is distinct from ACTION_CLOSE")
    T.check(fd:isActionVisible(C.ACTION_CLOSE_POPUP) == false,
        "ACTION_CLOSE_POPUP is hidden by default for backward compatibility")
    local popped = 0
    fd.popCard = function() popped = popped + 1; return true end
    fd.closeActionMenu = function() end
    fd:runAction(C.ACTION_CLOSE_POPUP, nil, "word", noop)
    T.check(popped == 1, "runAction(ACTION_CLOSE_POPUP) calls popCard()")
    fd:runSmallMenuAction(C.ACTION_CLOSE_POPUP, nil, "word", "word", noop)
    T.check(popped == 2, "runSmallMenuAction(ACTION_CLOSE_POPUP) calls popCard()")

    -- Small menu candidate list includes Close popup
    local sm_menu = fd:genSmallMenuButtonsMenu()
    local has_close_candidate = false
    for _, item in ipairs(sm_menu) do
        if item.text == "Close popup" then
            has_close_candidate = true
        end
    end
    T.check(has_close_candidate, "genSmallMenuButtonsMenu lists Close popup as an option")

    -- Appearance menu exposes Top, Bottom, and Fixed card height
    local app_menu = fd:genAppearanceMenu()
    local has_fixed_row = false
    local pos_row = nil
    for _, item in ipairs(app_menu) do
        if item.text == "Fixed card height" then has_fixed_row = true end
        if type(item.text_func) == "function" and item.text_func():find("Popup position:", 1, true) then
            pos_row = item
        end
    end
    T.check(has_fixed_row, "Appearance menu exposes Fixed card height toggle")
    T.check(pos_row ~= nil and #pos_row.sub_item_table == 4,
        "Appearance Popup position submenu has 4 options (Near word, Screen edge, Top, Bottom)")

    G_reader_settings = orig_settings
end

-- =========================================================================
-- 11. Word to review popup: full-bleed docked Kindle & centered Classic/Kobo
-- =========================================================================
do
    local closed = 0

    -- Kindle Word to review (screen_edge -> bottom, full-bleed, single top rule, proportional Close)
    local p_rk_bot = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Review definition.</p>",
        center_on_screen = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        custom_title = "Word to review",
        actions = {},
        close_preview_callback = function() closed = closed + 1; return true end,
    })
    T.check(p_rk_bot.width == SCREEN_W and p_rk_bot.container:getSize().w == SCREEN_W,
        "Kindle review card stays full-bleed across screen width")
    T.check(p_rk_bot.container.bordersize == 0,
        "Kindle review card uses single-rule border (bordersize=0)")
    T.check(p_rk_bot.card_y == SCREEN_H - p_rk_bot.height,
        "Kindle review card (screen_edge) docks flush to bottom")
    T.check(p_rk_bot._close_button ~= nil,
        "Kindle review card shows Close button in title bar even at 40% height")
    T.check(p_rk_bot._close_button.icon_width <= 20 * SCALE
        and p_rk_bot._close_button:getSize().w >= 40 * SCALE,
        "Kindle review Close icon is proportioned to title with >=40dp touch width")
    p_rk_bot._close_button.callback()
    T.check(closed == 1, "Kindle review Close button triggers close_preview_callback")
    local bot_first = p_rk_bot.container[1] and p_rk_bot.container[1][1]
    T.check(bot_first and bot_first.dimen and bot_first.dimen.w == SCREEN_W and bot_first.dimen.h == 2,
        "Bottom-docked Kindle review card has single top separator rule")

    -- Kindle Word to review pinned to TOP: full-bleed top, single bottom rule
    local p_rk_top = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Review definition.</p>",
        center_on_screen = false,
        popup_position_mode = C.POPUP_POSITION_TOP,
        custom_title = "Word to review",
        actions = {},
    })
    T.check(p_rk_top.width == SCREEN_W and p_rk_top.container.bordersize == 0
        and p_rk_top.card_y == 0 and p_rk_top.anchor_top == true,
        "Top-pinned Kindle review card docks flush to top, full-bleed, single rule")
    local top_last = p_rk_top.container[1] and p_rk_top.container[1][#p_rk_top.container[1]]
    T.check(top_last and top_last.dimen and top_last.dimen.w == SCREEN_W and top_last.dimen.h == 2,
        "Top-pinned Kindle review card has single bottom separator rule")

    -- Classic, Kobo, Kobo Compact keep centered 4-sided card with header Close button
    for _, style_id in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KOBO_COMPACT }) do
        local layout = Styles.getPopupStyleLayout(style_id)
        local p_rs = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.40,
            html_body = "<p>Review definition.</p>",
            header_word = "lexicon",
            center_on_screen = true,
            custom_title = "Word to review",
            actions = {},
        })
        T.check(p_rs._close_button ~= nil,
            style_id .. " centered review card shows Close button in title bar")
        T.check(p_rs.width == SCREEN_W - 2 * layout.card_outer_side_margin
            and p_rs.container:getSize().w == p_rs.width
            and p_rs.container.bordersize == 2,
            style_id .. " centered review card preserves style margins and full 4-sided border")
    end

    -- Kobo Compact "Word to review" with nav_prev/nav_next keeps Close only in the
    -- title bar (never duplicated inside the headword row from makeHeaderWithButtons).
    local p_rc = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Review definition.</p>",
        header_word = "lexicon",
        header_counter = " · 1/2",
        center_on_screen = true,
        custom_title = "Word to review",
        actions = {
            { id = C.ACTION_NAV_PREV, spec = { icon = "chevron.left" }, callback = noop },
            { id = C.ACTION_NAV_NEXT, spec = { icon = "chevron.right" }, callback = noop },
        },
    })
    local title_close = p_rc._close_button
    T.check(title_close ~= nil, "Kobo Compact review card creates title bar Close button")
    local hdr_rc = p_rc:makeHeaderWithButtons(900, false)
    T.check(p_rc._close_button == title_close,
        "makeHeaderWithButtons(900, false) does not overwrite title bar Close button")
    local function hasRef(node, target)
        if node == target then return true end
        if type(node) ~= "table" then return false end
        for i = 1, #node do
            if hasRef(node[i], target) then return true end
        end
        return false
    end
    T.check(not hasRef(hdr_rc, title_close),
        "headword row in Kobo Compact review card does not contain a duplicate Close button")

    -- top_close_btn respects active icon set (Editorial Line vs Bold Duotone)
    local orig_settings = G_reader_settings
    local U_mod = package.loaded["floatingdictionary._require"]("modules/utils")
    local orig_file_exists = U_mod.fileExists
    U_mod.fileExists = function(path)
        local fh = io.open(path, "rb")
        if fh then
            fh:close()
            return true
        end
        return false
    end
    for _, case in ipairs({
        { C.ICON_SET_LINE, "Close.svg" },
        { C.ICON_SET_DUOTONE, "Close (Duotone).svg" },
    }) do
        local set_id, expected_file = case[1], case[2]
        G_reader_settings = {
            readSetting = function(_, k)
                if k == C.SETTING_ICON_SET then return set_id end
                return nil
            end,
            isTrue = function() return false end,
            nilOrTrue = function() return true end,
        }
        local p_theme = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = 0.40,
            html_body = "<p>Review definition.</p>",
            header_word = "lexicon",
            center_on_screen = true,
            custom_title = "Word to review",
            actions = {},
        })
        local close_btn = p_theme._close_button
        T.check(close_btn ~= nil and type(close_btn.icon_file) == "string"
            and close_btn.icon_file:sub(-#expected_file) == expected_file,
            "Word to review top_close_btn uses " .. expected_file .. " for icon set " .. set_id)
        T.check(close_btn.align == "right" and close_btn.padding_right == 0,
            "Word to review top_close_btn keeps flush-right alignment for " .. set_id)
    end
    U_mod.fileExists = orig_file_exists
    G_reader_settings = orig_settings

    -- Normal docked Kindle lookup remains full-bleed with top_only border and no Close button at 40%
    local p_kd = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Normal lookup.</p>",
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_kd.width == SCREEN_W and p_kd.container.bordersize == 0,
        "Normal docked Kindle lookup stays full-bleed with bordersize=0")
    T.check(p_kd._close_button == nil,
        "Normal docked Kindle lookup at 40% has no Close button")
end

T.finish("test_popup_layout")
