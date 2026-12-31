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
        local bc_idx, close_idx
        for idx, it in ipairs(app_menu_100) do
            local txt = it.text or (it.text_func and it.text_func()) or ""
            if txt == "Show cascade breadcrumbs" then bc_idx = idx end
            if txt:find("Close button icon:", 1, true) then close_idx = idx end
        end
        T.check(close_idx ~= nil and bc_idx ~= nil and close_idx == bc_idx + 1,
            "Appearance menu places Close button icon in section 4 after Show cascade breadcrumbs when card height == 100%")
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
    fd:setPopupPositionMode(C.POPUP_POSITION_CENTER)
    T.check(fd:getPopupPositionMode() == C.POPUP_POSITION_CENTER,
        "Kindle honors explicit POPUP_POSITION_CENTER")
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

    local closed_center = 0
    local p_center = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.40,
        html_body = "<p>Short.</p>",
        anchor_top = true,
        boxes = { { x = 100, y = 120, w = 80, h = 24 } },
        popup_position_mode = C.POPUP_POSITION_CENTER,
        close_preview_callback = function() closed_center = closed_center + 1; return true end,
    })
    T.check(p_center.center_on_screen == true
        and p_center.card_y == math.max(0, math.floor((SCREEN_H - p_center.height) / 2)),
        "POPUP_POSITION_CENTER centers card vertically and ignores selection boxes")
    T.check(p_center:onSwipeFollow(nil, { direction = "north" }) == true and closed_center == 1,
        "POPUP_POSITION_CENTER dismisses on north swipe")
    T.check(p_center:onSwipeFollow(nil, { direction = "south" }) == true and closed_center == 2,
        "POPUP_POSITION_CENTER dismisses on south swipe")

    local p_center_tall = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.90,
        fixed_height = true,
        html_body = "<p>Tall.</p>",
        boxes = { { x = 100, y = 120, w = 80, h = 24 } },
        popup_position_mode = C.POPUP_POSITION_CENTER,
    })
    local tall_top_margin = math.max(edge, C.CARD_FULLSCREEN_TOP_CLEARANCE)
    local tall_avail_h = SCREEN_H - tall_top_margin - edge
    T.check(p_center_tall.card_y == tall_top_margin + math.max(0, math.floor((tall_avail_h - p_center_tall.height) / 2)),
        "tall POPUP_POSITION_CENTER stays centered inside safe top-clearance band")

    local p_center_kindle = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Centered Kindle.</p>",
        anchor_top = true, -- must NOT flip single rule when centered
        boxes = { { x = 100, y = 120, w = 80, h = 24 } },
        popup_position_mode = C.POPUP_POSITION_CENTER,
    })
    local ck_first = p_center_kindle.container[1] and p_center_kindle.container[1][1]
    local ck_last = p_center_kindle.container[1] and p_center_kindle.container[1][#p_center_kindle.container[1]]
    T.check(p_center_kindle.center_on_screen == true
        and p_center_kindle.width == SCREEN_W
        and p_center_kindle.container.bordersize == 0
        and p_center_kindle.card_y == math.max(0, math.floor((SCREEN_H - p_center_kindle.height) / 2))
        and ck_first and ck_first.dimen and ck_first.dimen.w == SCREEN_W and ck_first.dimen.h == 2
        and ck_last and ck_last.dimen and ck_last.dimen.w == SCREEN_W and ck_last.dimen.h == 2,
        "centered Kindle card stays full-bleed, centered, and draws both top and bottom rules")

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

    -- Near word mode preserves the 8dp safety gap whenever the full card fits
    -- above OR below the word (picking the roomier fitting side). When neither
    -- side fits the requested height (e.g. 50% near midpoint or 80-100% tall
    -- cards), it keeps the user's requested height and anchors cleanly to the
    -- top or bottom screen edge instead of crushing the card.
    local near_gap = math.floor(8 * SCALE)
    local p_near_above = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        card_height_ratio = 0.40,
        fixed_height = true,
        html_body = "<p>Definition.</p>",
        anchor_top = true,
        boxes = { { x = 300, y = 1100, w = 160, h = 40 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_near_above.card_y + p_near_above.height == 1100 - near_gap,
        "near_word anchored above keeps full 8dp gap above selection")

    local p_near_below = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        card_height_ratio = 0.40,
        fixed_height = true,
        html_body = "<p>Definition.</p>",
        anchor_top = false,
        boxes = { { x = 300, y = 240.4, w = 160, h = 40.3 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_near_below.card_y == math.ceil(240.4 + 40.3) + near_gap,
        "near_word anchored below keeps full 8dp gap even with fractional box")

    local mid_y, mid_h = 825, 42
    local kobo_edge = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT).card_outer_bottom_margin
    local expected_50_h = math.floor(SCREEN_H * 0.50) - kobo_edge
    local p_near_mid = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        card_height_ratio = 0.50,
        fixed_height = true,
        html_body = "<p>Long definition.</p>",
        anchor_top = true,
        boxes = { { x = 600, y = mid_y, w = 180, h = mid_h } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_near_mid.height == expected_50_h
        and p_near_mid.card_y == kobo_edge
        and p_near_mid.anchor_top == true,
        string.format(
            "near_word 50%% card near midpoint keeps full height and anchors top (y=%d h=%d exp=%d)",
            p_near_mid.card_y, p_near_mid.height, expected_50_h))

    local p_near_mid_below = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        card_height_ratio = 0.50,
        fixed_height = true,
        html_body = "<p>Long definition.</p>",
        anchor_top = false,
        boxes = { { x = 600, y = 796, w = 180, h = 42 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_near_mid_below.height == expected_50_h
        and p_near_mid_below.card_y == SCREEN_H - kobo_edge - expected_50_h
        and p_near_mid_below.anchor_top == false,
        string.format(
            "near_word 50%% card below midpoint keeps full height and anchors bottom (y=%d h=%d exp=%d)",
            p_near_mid_below.card_y, p_near_mid_below.height, expected_50_h))

    -- resizeHtmlWidget(..., allow_overflow=true) resizes multi-page HTML in place.
    local sb_stub = { height = 400, enable = false, dimen = { h = 400 } }
    local updated_sb = false
    local reset_hg = false
    local freed_bb = false
    local box_stub
    box_stub = {
        dimen = { w = 500, h = 400 },
        document = {
            layoutDocument = function(_, _, h) box_stub._laid_h = h end,
            getPages = function() return 3 end,
        },
        freeBb = function() freed_bb = true end,
    }
    local hw_stub = {
        width = 500,
        height = 400,
        dimen = { h = 400 },
        htmlbox_widget = box_stub,
        v_scroll_bar = sb_stub,
        _updateScrollBar = function() updated_sb = true end,
        [1] = { resetLayout = function() reset_hg = true end },
    }
    local resized_ok = Popup.resizeHtmlWidget(p_near_mid, hw_stub, 320, true)
    T.check(resized_ok == true and hw_stub.height == 320 and box_stub._laid_h == 320
        and box_stub.page_count == 3 and sb_stub.enable == true and sb_stub.height == 320
        and freed_bb == true and updated_sb == true and reset_hg == true,
        "resizeHtmlWidget allow_overflow=true shrinks multi-page HTML and enables scrollbar")

    -- Screen edge mode remains untouched and ignores selection boxes.
    local p_edge_mode = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        card_height_ratio = 0.50,
        fixed_height = true,
        html_body = "<p>Edge.</p>",
        anchor_top = true,
        boxes = { { x = 600, y = mid_y, w = 180, h = mid_h } },
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p_edge_mode.card_y == kobo_edge
        and p_edge_mode.height == math.floor(SCREEN_H * 0.50) - kobo_edge,
        "screen_edge ignores selection boxes and keeps full configured height")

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
    T.check(pos_row ~= nil and #pos_row.sub_item_table == 5,
        "Appearance Popup position submenu has 5 options (Near word, Screen edge, Top, Center, Bottom)")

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
    T.check(p_rk_bot._close_button.icon_width == 22 * SCALE
        and p_rk_bot._close_button:getSize().h == 30 * SCALE
        and p_rk_bot._close_button:getSize().w >= 40 * SCALE,
        "Kindle review Close icon is 22dp (30dp height) with >=40dp touch width")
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

-- 11. Pin Close right in Kindle style (Option B: always flush-right "×" icon)
do
    local pinned_calls, auto_close_calls = 0, 0
    local function pinnedCb() pinned_calls = pinned_calls + 1 end
    local function autoCloseCb() auto_close_calls = auto_close_calls + 1 end

    local p_pinned = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Definition.</p>",
        pin_close_right = true,
        kindle_top_bar_height = C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
        kindle_bottom_bar_height = C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { label = "Highlight", callback = noop },
            { label = "Wikipedia", callback = noop },
        },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/custom/close-popup.svg",
            callback = pinnedCb,
        },
        close_preview_callback = autoCloseCb,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_pinned._close_button ~= nil and p_pinned._top_close_button == p_pinned._close_button,
        "Kindle 40% with pin_close_right=true pins Close button right")
    T.check(p_pinned._close_button.align == "right" and p_pinned._close_button.padding_right == 0,
        "Kindle pinned Close aligns flush right with padding_right = 0")
    T.check(p_pinned._close_button.icon_file == "/custom/close-popup.svg",
        "Kindle pinned Close uses ACTION_CLOSE_POPUP icon_file")
    T.check(p_pinned._kindle_tab_metrics ~= nil
        and p_pinned._close_button:getSize().h == p_pinned._kindle_tab_metrics.slot_h
        and p_pinned._close_button.icon_offset_y == p_pinned._kindle_tab_metrics.icon_offset_y,
        "Kindle pinned Close shares tab slot_h and optical icon_offset_y")
    p_pinned._close_button.callback()
    T.check(pinned_calls == 1 and auto_close_calls == 0,
        "Kindle pinned Close invokes ACTION_CLOSE_POPUP callback (popCard) instead of onClosePreview")

    -- Fallback icon when kindle_pinned_close carries no icon_file (e.g. Text mode)
    local p_pinned_fb = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Definition.</p>",
        pin_close_right = true,
        kindle_tabs = { { label = "Dictionary", active = true }, { label = "Highlight", callback = noop } },
        kindle_pinned_close = { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = pinnedCb },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_pinned_fb._close_button ~= nil
        and (p_pinned_fb._close_button.icon_file ~= nil or p_pinned_fb._close_button.icon == C.ICON_CLOSE),
        "Kindle pinned Close falls back to Close icon when icon_file is absent")

    -- pin_close_right = false keeps ACTION_CLOSE_POPUP inline in kindle_tabs
    local p_unpinned = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Definition.</p>",
        pin_close_right = false,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { label = "Close popup", callback = pinnedCb },
            { label = "Highlight", callback = noop },
        },
        kindle_pinned_close = { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = pinnedCb },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_unpinned._close_button == nil and #p_unpinned.kindle_tabs == 3
        and p_unpinned.kindle_tabs[2].label == "Close popup",
        "Kindle pin_close_right=false keeps Close popup inline right after Dictionary")

    -- >= 85% card: user's pinned Close wins with no duplicate automatic Close button
    local p_tall_dup = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 1.00,
        html_body = "<p>Long definition.</p>",
        pin_close_right = true,
        close_icon_file = "/custom/auto-close.svg",
        kindle_tabs = { { label = "Dictionary", active = true }, { label = "Highlight", callback = noop } },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/custom/pinned-close.svg",
            callback = pinnedCb,
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_tall_dup._has_auto_close == false
        and p_tall_dup._close_button ~= nil
        and p_tall_dup._close_button.icon_file == "/custom/pinned-close.svg",
        "Kindle >= 85% keeps single user pinned Close button without adding automatic Close")

    -- Cascade breadcrumb (row 1) + Kindle tabs (row 2): pinned Close sits on row 1
    pinned_calls = 0
    local p_crumb = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Nested definition.</p>",
        pin_close_right = true,
        breadcrumb_labels = { "alpha", "beta" },
        breadcrumb_callback = noop,
        kindle_tabs = { { label = "Dictionary", active = true }, { label = "Highlight", callback = noop } },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            label = "Close popup",
            icon_file = "/custom/close-popup.svg",
            callback = pinnedCb,
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_crumb._close_button ~= nil and p_crumb._close_button.icon_file == "/custom/close-popup.svg",
        "Kindle with breadcrumb keeps pinned Close on row 1")
    p_crumb._close_button.callback()
    T.check(pinned_calls == 1, "Kindle breadcrumb pinned Close invokes action callback")

    -- Minimal mode clears kindle_pinned_close and shows no Close button
    local p_min_pin = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        minimal = true,
        html_body = "<p>Minimal.</p>",
        pin_close_right = true,
        kindle_tabs = { { label = "Dictionary", active = true } },
        kindle_pinned_close = { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = pinnedCb },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_min_pin.kindle_pinned_close == nil and p_min_pin._close_button == nil,
        "Minimal mode clears kindle_pinned_close and omits Close button")

    -- Overflowing tabs + pinned Close shrink within remaining width without overlap
    local p_overflow = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Overflow.</p>",
        pin_close_right = true,
        kindle_top_bar_height = C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { label = "Highlight", callback = noop },
            { label = "Fulltext search", callback = noop },
            { label = "Wikipedia", callback = noop },
            { label = "Translate", callback = noop },
            { label = "WordReference", callback = noop },
        },
        kindle_pinned_close = { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = pinnedCb },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        actions = {},
    })
    T.check(p_overflow._close_button ~= nil and p_overflow.container:getSize().w == SCREEN_W,
        "Kindle overflowing tabs with pinned Close stay within exact screen width")
    local layout_k = Styles.getPopupStyleLayout(C.POPUP_STYLE_KINDLE)
    local content_w = SCREEN_W - layout_k.content_padding_left - layout_k.content_padding_right
    local top_row = p_overflow.container[1][1]
    T.check(top_row and top_row:getSize().w <= content_w + layout_k.content_padding_left + layout_k.content_padding_right,
        "Kindle top row with overflowing tabs + pinned Close never overflows card width")
end

-- 11. Unified Pin Close right across Classic, Kobo, Kobo Compact, and Kindle:
--     footer bar flush-right, icon-only in Text mode, inset vertical divider,
--     Kobo safety gap + crowded divider, 0 other buttons, >=85% deduplication,
--     custom icon priority, unpinned text auto-width, and Minimal mode.
do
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

    local function containsWidget(node, target, seen)
        seen = seen or {}
        if node == target then return true end
        if type(node) ~= "table" or seen[node] then return false end
        seen[node] = true
        for i = 1, #node do
            if containsWidget(node[i], target, seen) then return true end
        end
        if node.frame and containsWidget(node.frame, target, seen) then return true end
        return false
    end

    local function countWidgetsByPredicate(node, pred, seen)
        seen = seen or {}
        if type(node) ~= "table" or seen[node] then return 0 end
        seen[node] = true
        local n = pred(node) and 1 or 0
        for i = 1, #node do
            n = n + countWidgetsByPredicate(node[i], pred, seen)
        end
        if node.frame then n = n + countWidgetsByPredicate(node.frame, pred, seen) end
        if node.label_widget then n = n + countWidgetsByPredicate(node.label_widget, pred, seen) end
        return n
    end

    local function findLines(node, out, seen)
        out = out or {}
        seen = seen or {}
        if type(node) ~= "table" or seen[node] then return out end
        seen[node] = true
        if node.dimen and node.background ~= nil and node.dimen.w and node.dimen.h and node.dimen.w < 10 * SCALE then
            table.insert(out, node)
        end
        for i = 1, #node do
            findLines(node[i], out, seen)
        end
        return out
    end

    local classic_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC)
    local kobo_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO)
    local classic_inner_w = SCREEN_W - 2 * classic_layout.card_outer_side_margin - 4
    local kobo_inner_w = SCREEN_W - 2 * kobo_layout.card_outer_side_margin - 4

    -- Classic < 85%, pin_close_right = true, Text display mode -> icon "×" + inset divider
    local classic_calls = 0
    local p_classic_pin = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Classic def.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true,
              callback = function() classic_calls = classic_calls + 1 end },
            { id = C.ACTION_WIKIPEDIA, spec = { text = "Wikipedia" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local c_footer = p_classic_pin:makeButtons(classic_inner_w)
    T.check(p_classic_pin._close_button ~= nil, "Classic <85% pin_close_right=true promotes _close_button")
    T.check(p_classic_pin._close_button.text == nil and p_classic_pin._close_button.icon_file ~= nil
        and p_classic_pin._close_button.icon_file:match("Close%.svg$"),
        "Classic pinned Close renders Close.svg icon even in Text mode")
    T.check(p_classic_pin._close_button.align == "center"
        and p_classic_pin._close_button:getSize().w >= 44 * SCALE
        and p_classic_pin._close_button:getSize().h >= 44 * SCALE,
        "Classic pinned Close is centered with >=44dp hit target")
    T.check(c_footer:getSize().w == classic_inner_w,
        "Classic footer with pinned Close fills exact inner_card_width")
    local c_lines = findLines(c_footer)
    T.check(#c_lines == 2 and c_lines[1].dimen.h == 46 * SCALE and c_lines[2].dimen.h < 46 * SCALE,
        "Classic pinned Close uses inset vertical divider shorter than full button height")
    p_classic_pin._close_button:onTapSelectButton()
    T.check(classic_calls == 1, "Classic pinned Close invokes original ACTION_CLOSE_POPUP callback")

    -- Classic < 85%, pin_close_right = true, 0 other buttons (only ACTION_CLOSE_POPUP)
    local p_classic_only = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Only close.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local c_only_footer = p_classic_only:makeButtons(classic_inner_w)
    T.check(c_only_footer:getSize().w == classic_inner_w and #findLines(c_only_footer) == 0
        and containsWidget(c_only_footer[2], p_classic_only._close_button),
        "Classic with only ACTION_CLOSE_POPUP renders flush-right with no stray divider")

    -- Classic < 85%, pin_close_right = false -> inline, no _close_button
    local p_classic_inline = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Inline.</p>",
        pin_close_right = false,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local c_inline_footer = p_classic_inline:makeButtons(classic_inner_w)
    T.check(p_classic_inline._close_button == nil and c_inline_footer:getSize().w == classic_inner_w,
        "Classic pin_close_right=false keeps ACTION_CLOSE_POPUP inline")

    -- Classic < 85%, crowded long labels + pinned Close still fit exact inner_card_width
    local p_classic_crowd = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Crowded.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "a1", spec = { text = "Very Long Label One" }, callback = noop },
            { id = "a2", spec = { text = "Very Long Label Two" }, callback = noop },
            { id = "a3", spec = { text = "Very Long Label Three" }, callback = noop },
            { id = "a4", spec = { text = "Very Long Label Four" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local c_crowd_footer = p_classic_crowd:makeButtons(classic_inner_w)
    T.check(c_crowd_footer:getSize().w == classic_inner_w and p_classic_crowd._close_button ~= nil,
        "Classic crowded labels reserve pinned Close + divider within exact inner_card_width")

    -- Kobo < 85%, spacious pin_close_right = true -> flush-right at content_padding_right, no divider
    local kobo_calls = 0
    local p_kobo_pin = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Kobo def.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true,
              callback = function() kobo_calls = kobo_calls + 1 end },
            { id = C.ACTION_WIKIPEDIA, spec = { icon = "appbar.settings" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local k_footer = p_kobo_pin:makeButtons(kobo_inner_w)
    T.check(p_kobo_pin._close_button ~= nil and p_kobo_pin._close_button.align == "right"
        and p_kobo_pin._close_button.padding_right == 0
        and p_kobo_pin._close_button:getSize().w >= 44 * SCALE
        and p_kobo_pin._close_button:getSize().h >= 44 * SCALE,
        "Kobo <85% pinned Close is flush-right with >=44dp hit target")
    T.check(p_kobo_pin._close_button.text == nil and p_kobo_pin._close_button.icon_file ~= nil
        and p_kobo_pin._close_button.icon_file:match("Close%.svg$"),
        "Kobo pinned Close renders Close.svg icon even in Text mode")
    T.check(k_footer:getSize().w == kobo_inner_w and #findLines(k_footer) == 0,
        "Kobo spacious footer fills exact inner_card_width with no divider")
    T.check(k_footer[3].width >= 12 * SCALE, "Kobo spacious footer preserves >=12dp gap before Close")
    p_kobo_pin._close_button:onTapSelectButton()
    T.check(kobo_calls == 1, "Kobo pinned Close invokes original callback")

    -- Kobo < 85%, 0 other buttons -> flush-right at content_padding_right
    local p_kobo_only = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Only close.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local k_only_footer = p_kobo_only:makeButtons(kobo_inner_w)
    T.check(k_only_footer:getSize().w == kobo_inner_w and #findLines(k_only_footer) == 0,
        "Kobo with only ACTION_CLOSE_POPUP keeps exact inner_card_width with no divider")

    -- Kobo < 85%, crowded near-full row inserts inset divider and preserves safety gap
    local kobo_crowded_actions = {}
    for i = 1, 10 do
        table.insert(kobo_crowded_actions, { id = "k" .. i, spec = { text = "Button" .. i }, callback = noop })
    end
    table.insert(kobo_crowded_actions, {
        id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop,
    })
    local p_kobo_crowd = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Crowded Kobo.</p>",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = kobo_crowded_actions,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local k_crowd_footer = p_kobo_crowd:makeButtons(kobo_inner_w)
    local k_crowd_lines = findLines(k_crowd_footer)
    T.check(k_crowd_footer:getSize().w == kobo_inner_w and #k_crowd_lines == 1
        and k_crowd_lines[1].dimen.h < 44 * SCALE,
        "Kobo crowded footer inserts inset vertical divider before pinned Close within inner_card_width")

    -- Kobo < 85%, pin_close_right = false -> inline
    local p_kobo_inline = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Inline Kobo.</p>",
        pin_close_right = false,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local k_inline_footer = p_kobo_inline:makeButtons(kobo_inner_w)
    T.check(p_kobo_inline._close_button == nil and k_inline_footer:getSize().w == kobo_inner_w,
        "Kobo pin_close_right=false keeps ACTION_CLOSE_POPUP inline")

    -- Kobo Compact < 85% in Text mode: pinned uses Close.svg icon; unpinned uses auto_width text
    local p_kc_text_pin = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>KC text pin.</p>",
        header_word = "Word",
        pin_close_right = true,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p_kc_text_pin._close_button ~= nil
        and p_kc_text_pin._close_button.text == nil
        and p_kc_text_pin._close_button.icon_file ~= nil
        and p_kc_text_pin._close_button.icon_file:match("Close%.svg$")
        and p_kc_text_pin._close_button:getSize().h >= 44 * SCALE,
        "Kobo Compact pinned Close uses Close.svg icon (>=44dp) even in Text mode")

    local p_kc_text_unpin = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>KC text unpin.</p>",
        header_word = "Word",
        pin_close_right = false,
        button_icon_size = 24 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local inline_close_found = countWidgetsByPredicate(p_kc_text_unpin.container, function(w)
        return w.text == "Close popup" and w.auto_width == true and w.no_truncate == true
    end)
    T.check(p_kc_text_unpin._close_button == nil and inline_close_found == 1,
        "Kobo Compact unpinned Text Close popup renders auto_width without truncation")

    -- >= 85% deduplication across ALL 4 styles + icon priority
    local function countCloseLike(popup)
        return countWidgetsByPredicate(popup.container, function(w)
            if w == popup._close_button then
                return true
            end
            if w.label_widget ~= nil then
                local lw = w.label_widget
                return lw.text == "Close popup"
                    or (type(lw.file) == "string" and (
                        lw.file:match("close%-popup%.svg$")
                        or lw.file:match("Close%.svg$")
                        or lw.file:match("auto%-close%.svg$")
                    ))
            end
            if w.icon_file ~= nil and type(w.icon_file) == "string"
                and (w.icon_file:match("close%-popup%.svg$")
                    or w.icon_file:match("Close%.svg$")
                    or w.icon_file:match("auto%-close%.svg$")) then
                return true
            end
            return w.onTapBreadcrumbWord ~= nil and w.text == "Close popup"
        end)
    end

    for _, style_id in ipairs({
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }) do
        local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
        local p_dedup_custom = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.90,
            html_body = "<p>Tall.</p>",
            header_word = "Word",
            close_icon_file = "/custom/auto-close.svg",
            pin_close_right = true,
            kindle_tabs = is_kindle and { { label = "Dictionary", active = true }, { label = "Highlight", callback = noop } } or nil,
            kindle_pinned_close = is_kindle and {
                id = C.ACTION_CLOSE_POPUP,
                label = "Close popup",
                icon_file = "/custom/close-popup.svg",
                is_custom_icon = true,
                callback = noop,
            } or nil,
            actions = (not is_kindle) and {
                { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
                { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" },
                  pinned_icon_file = "/custom/close-popup.svg", pinned_icon_custom = true,
                  keep_open = true, callback = noop },
            } or {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(countCloseLike(p_dedup_custom) == 1
            and p_dedup_custom._close_button.icon_file == "/custom/close-popup.svg",
            style_id .. " >=85% pinned=true deduplicates to 1 Close using custom ACTION_CLOSE_POPUP icon")

        local is_classic_or_kobo = (style_id == C.POPUP_STYLE_CLASSIC or style_id == C.POPUP_STYLE_KOBO)
        local p_dedup_user_bar = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.90,
            html_body = "<p>Tall user bar.</p>",
            header_word = "Word",
            close_icon_file = "/custom/auto-close.svg",
            pin_close_right = true,
            kindle_tabs = is_kindle and { { label = "Dictionary", active = true } } or nil,
            kindle_pinned_close = is_kindle and {
                id = C.ACTION_CLOSE_POPUP,
                label = "Close popup",
                icon_file = "/bundled/Close.svg",
                is_custom_icon = false,
                callback = noop,
            } or nil,
            actions = (not is_kindle) and {
                { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
                { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" },
                  pinned_icon_file = "/bundled/Close.svg", pinned_icon_custom = nil,
                  keep_open = true, callback = noop },
            } or {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(countCloseLike(p_dedup_user_bar) == 1
            and p_dedup_user_bar._has_auto_close == false
            and p_dedup_user_bar._close_button ~= nil
            and p_dedup_user_bar._close_button.icon_file == "/bundled/Close.svg"
            and (not is_classic_or_kobo or p_dedup_user_bar._top_close_button == nil),
            style_id .. " >=85% pinned=true keeps single user bar Close icon without automatic top Close")

        local p_auto_only = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.90,
            html_body = "<p>Tall auto only.</p>",
            header_word = "Word",
            close_icon_file = "/custom/auto-close.svg",
            pin_close_right = true,
            kindle_tabs = is_kindle and { { label = "Dictionary", active = true } } or nil,
            actions = (not is_kindle) and {
                { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            } or {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(countCloseLike(p_auto_only) == 1
            and p_auto_only._has_auto_close == true
            and p_auto_only._close_button ~= nil
            and p_auto_only._close_button.icon_file == "/custom/auto-close.svg",
            style_id .. " >=85% without ACTION_CLOSE_POPUP renders automatic Close using custom close_icon_file")

        local p_unpin_tall = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.90,
            html_body = "<p>Tall unpin.</p>",
            header_word = "Word",
            close_icon_file = "/custom/auto-close.svg",
            pin_close_right = false,
            kindle_tabs = is_kindle and {
                { label = "Dictionary", active = true },
                { id = C.ACTION_CLOSE_POPUP, label = "Close popup",
                  icon_file = "/custom/close-popup.svg", is_custom_icon = true, callback = noop },
            } or nil,
            actions = (not is_kindle) and {
                { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
                { id = C.ACTION_CLOSE_POPUP, spec = { icon_file = "/custom/close-popup.svg" },
                  pinned_icon_file = "/custom/close-popup.svg", pinned_icon_custom = true,
                  keep_open = true, callback = noop },
            } or {},
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        local inline_custom_icon_count = countWidgetsByPredicate(p_unpin_tall.container, function(w)
            return (w.label_widget ~= nil and w.label_widget.file == "/custom/close-popup.svg")
                or w.icon_file == "/custom/close-popup.svg"
        end)
        T.check(countCloseLike(p_unpin_tall) == 1
            and p_unpin_tall._has_auto_close == false
            and p_unpin_tall._close_button == nil
            and p_unpin_tall._top_close_button == nil
            and inline_custom_icon_count == 1,
            style_id .. " >=85% pinned=false keeps single inline Close with custom icon and no automatic top Close")

        local p_min_style = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.90,
            minimal = true,
            html_body = "<p>Minimal.</p>",
            header_word = "Word",
            pin_close_right = true,
            kindle_tabs = is_kindle and { { label = "Dictionary", active = true } } or nil,
            kindle_pinned_close = is_kindle and { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = noop } or nil,
            actions = {
                { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" }, keep_open = true, callback = noop },
            },
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_min_style._close_button == nil and countCloseLike(p_min_style) == 0,
            style_id .. " Minimal mode suppresses pinned and auto Close buttons")
    end

    -- Kobo Compact >= 85% WITH short breadcrumb: breadcrumb fits inline in header,
    -- deduplicating to 1 Close in header (custom icon inherited).
    local p_kc_crumb_tall = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>KC crumb tall.</p>",
        header_word = "Word",
        breadcrumb_labels = { "alpha", "beta" },
        breadcrumb_callback = noop,
        close_icon_file = "/custom/auto-close.svg",
        pin_close_right = true,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" },
              pinned_icon_file = "/custom/close-popup.svg", pinned_icon_custom = true,
              keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p_kc_crumb_tall._inline_breadcrumb == true
        and countCloseLike(p_kc_crumb_tall) == 1
        and p_kc_crumb_tall._top_close_button == nil
        and p_kc_crumb_tall._close_button ~= nil
        and p_kc_crumb_tall._close_button.icon_file == "/custom/close-popup.svg",
        "Kobo Compact >=85% with short breadcrumb puts breadcrumb inline and deduplicates to 1 Close in header")

    -- Kobo Compact >= 85% WITH long breadcrumb that overflows header center:
    -- with user ACTION_CLOSE_POPUP enabled, pinned Close stays on header row 1
    -- (using its custom icon) without adding an automatic Close on the breadcrumb row;
    -- when ACTION_CLOSE_POPUP is off, automatic Close sits on the breadcrumb row.
    local p_kc_crumb_long_tall = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>KC crumb long tall.</p>",
        header_word = "incomprehensibility",
        breadcrumb_labels = { "antidisestablishmentarianism", "electroencephalography", "incomprehensibility" },
        breadcrumb_callback = noop,
        close_icon_file = "/custom/auto-close.svg",
        pin_close_right = true,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_WIKIPEDIA, spec = { text = "Wiki" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { text = "Close popup" },
              pinned_icon_file = "/custom/close-popup.svg", pinned_icon_custom = true,
              keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p_kc_crumb_long_tall._inline_breadcrumb == false
        and countCloseLike(p_kc_crumb_long_tall) == 1
        and p_kc_crumb_long_tall._has_auto_close == false
        and p_kc_crumb_long_tall._top_close_button == nil
        and p_kc_crumb_long_tall._close_button ~= nil
        and p_kc_crumb_long_tall._close_button.icon_file == "/custom/close-popup.svg",
        "Kobo Compact >=85% with long breadcrumb keeps single user Close on header row with custom icon")

    local p_kc_crumb_long_auto = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>KC crumb long auto.</p>",
        header_word = "incomprehensibility",
        breadcrumb_labels = { "antidisestablishmentarianism", "electroencephalography", "incomprehensibility" },
        breadcrumb_callback = noop,
        close_icon_file = "/custom/auto-close.svg",
        pin_close_right = true,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_WIKIPEDIA, spec = { text = "Wiki" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(p_kc_crumb_long_auto._inline_breadcrumb == false
        and countCloseLike(p_kc_crumb_long_auto) == 1
        and p_kc_crumb_long_auto._has_auto_close == true
        and p_kc_crumb_long_auto._top_close_button == p_kc_crumb_long_auto._close_button
        and p_kc_crumb_long_auto._close_button.icon_file == "/custom/auto-close.svg",
        "Kobo Compact >=85% with long breadcrumb and Close popup off places automatic Close on breadcrumb row")

    -- Kindle >= 85%, pin_close_right = false, exact preview.lua shape:
    -- Close popup lives in kindle_tabs (never duplicated in actions) and stays
    -- inline in kindle_tabs with no automatic top-right Close.
    local p_kindle_unpin_preview_shape = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>Kindle tall unpin preview shape.</p>",
        close_icon_file = "/custom/auto-close.svg",
        pin_close_right = false,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { id = C.ACTION_CLOSE_POPUP, label = "Close popup", callback = noop },
            { label = "Highlight", callback = noop },
        },
        actions = {},
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    T.check(countCloseLike(p_kindle_unpin_preview_shape) == 1
        and p_kindle_unpin_preview_shape._has_auto_close == false
        and p_kindle_unpin_preview_shape._close_button == nil
        and p_kindle_unpin_preview_shape._top_close_button == nil,
        "Kindle >=85% pinned=false keeps Close popup inline in kindle_tabs with no automatic top Close")

    U_mod.fileExists = orig_file_exists
end

local function findButtons(node, out, seen)
    out = out or {}
    seen = seen or {}
    if type(node) ~= "table" or seen[node] then return out end
    seen[node] = true
    if node.frame and node.label_widget then
        table.insert(out, node)
        return out
    end
    for i = 1, #node do
        findButtons(node[i], out, seen)
    end
    return out
end

local function buttonInkRange(btn, start_x)
    local bw = btn:getSize().w
    local pl = btn.padding_left ~= nil and btn.padding_left or (5 * SCALE)
    local pr = btn.padding_right ~= nil and btn.padding_right or (5 * SCALE)
    local iw = math.max(1, bw - pl - pr)
    local lw = btn.label_widget:getSize().w
    local lx
    if btn.align == "right" then
        lx = start_x + pl + math.max(0, iw - lw)
    elseif btn.align == "left" then
        lx = start_x + pl
    else
        lx = start_x + pl + math.floor(math.max(0, iw - lw) / 2)
    end
    return lx, lx + lw
end

-- Walk direct HorizontalGroup children (unwrapping centerVertically VerticalGroups).
local function unwrapHChild(node)
    if type(node) == "table" and node.align == "left" and #node == 3 and node[1].getSize and node[1]:getSize().w == 0 then
        return node[2]
    end
    return node
end

-- 12. Optical margin alignment, visual divider centering, Kobo Compact Close
--     consistency, and Mixed-mode edge-gap parity (with >=44dp Close targets).
do
    local pad_b = 5 * SCALE
    local kobo_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO)
    local classic_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC)
    local kobo_inner_w = SCREEN_W - 2 * kobo_layout.card_outer_side_margin - 4
    local classic_inner_w = SCREEN_W - 2 * classic_layout.card_outer_side_margin - 4

    -- 12a. Kobo compact_left: first button padding_left == 0, internal gap unchanged
    local p_kobo_align = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Kobo align.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "b1", spec = { icon = "appbar.search" }, callback = noop },
            { id = "b2", spec = { icon = "appbar.settings" }, callback = noop },
            { id = "b3", spec = { icon = "appbar.search" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local k_align_footer = p_kobo_align:makeButtons(kobo_inner_w)
    local k_btns = findButtons(k_align_footer)
    T.check(#k_btns == 3 and k_btns[1].padding_left == 0 and k_btns[2].padding_left == nil,
        "Kobo compact_left sets padding_left = 0 only on the first button")
    local k_x0_l, k_x0_r = buttonInkRange(k_btns[1], kobo_layout.content_padding_left)
    local k_span = kobo_layout.button_compact_gap
    local k_x1_l = buttonInkRange(k_btns[2], kobo_layout.content_padding_left + k_btns[1]:getSize().w + k_span)
    T.check(k_x0_l == kobo_layout.content_padding_left
        and (k_x1_l - k_x0_r) == (k_span + 2 * pad_b),
        "Kobo first icon aligns flush to content_padding_left while keeping internal icon gap unchanged")

    -- 12b. Kobo Compact: row 1 without Close (last padding_right=0),
    --      row 2 wrap (first padding_left=0, last padding_right=0),
    --      and auto Close matches pinned Close (<=24dp icon, >=44dp height).
    local p_kc_no_close = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>KC no close.</p>",
        header_word = "Word",
        header_font_face = { size = 38 },
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "a1", spec = { icon = "appbar.search" }, callback = noop },
            { id = "a2", spec = { icon = "appbar.settings" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local kc_hdr_nc = p_kc_no_close:makeHeaderWithButtons(900, false)
    local kc_nc_btns = findButtons(kc_hdr_nc)
    T.check(#kc_nc_btns == 2 and kc_nc_btns[1].padding_left == nil
        and kc_nc_btns[2].padding_right == 0 and kc_hdr_nc:getSize().w == 900,
        "Kobo Compact single row without Close strips padding_right on last button only")

    local kc_wrap_actions = {}
    for i = 1, 12 do
        table.insert(kc_wrap_actions, { id = "w" .. i, spec = { icon = "appbar.search" }, callback = noop })
    end
    table.insert(kc_wrap_actions, {
        id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop,
    })
    local p_kc_wrap_opt = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>KC wrap opt.</p>",
        header_word = "Mirabelle Leicester",
        header_font_face = { size = 38 },
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = kc_wrap_actions,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local kc_hdr_wrap = p_kc_wrap_opt:makeHeaderWithButtons(900, false)
    local kc_row2_btns = findButtons(kc_hdr_wrap[3])
    T.check(#kc_row2_btns == 12 and kc_row2_btns[1].padding_left == 0
        and kc_row2_btns[12].padding_right == 0 and kc_row2_btns[2].padding_left == nil
        and kc_row2_btns[2].padding_right == nil and kc_hdr_wrap[3]:getSize().w == 900,
        "Kobo Compact row 2 strips outer padding_left/padding_right while keeping internal buttons symmetric")

    local p_kc_auto_close = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.90,
        html_body = "<p>KC auto close.</p>",
        header_word = "Word",
        header_font_face = { size = 38 },
        button_icon_size = 30 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "a1", spec = { icon = "appbar.search" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local kc_auto_hdr = p_kc_auto_close:makeHeaderWithButtons(900, true)
    T.check(p_kc_auto_close._close_button ~= nil
        and p_kc_auto_close._close_button.icon_width == 30 * SCALE
        and p_kc_auto_close._close_button:getSize().w >= 44 * SCALE
        and p_kc_auto_close._close_button:getSize().h >= 44 * SCALE
        and #kc_auto_hdr == 4,
        "Kobo Compact auto Close matches button_icon_size (30dp), enforces >=44dp height, and keeps #hdr_single == 4")

    -- 12c. Classic pinned Close: divider visually centered between icLast and "×"
    --      while pinned Close stays fixed at 44dp and icLast center stays invariant.
    local p_classic_mid = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Classic mid.</p>",
        pin_close_right = true,
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "c1", spec = { icon = "appbar.search" }, callback = noop },
            { id = "c2", spec = { icon = "appbar.search" }, callback = noop },
            { id = "c3", spec = { icon = "appbar.search" }, callback = noop },
            { id = "c4", spec = { icon = "appbar.search" }, callback = noop },
            { id = "c5", spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local cm_footer = p_classic_mid:makeButtons(classic_inner_w)
    T.check(cm_footer:getSize().w == classic_inner_w
        and p_classic_mid._close_button:getSize().w == 44 * SCALE,
        "Classic pinned Close keeps fixed 44dp width and fills exact inner_card_width")
    local cx = 0
    local prev_btn_range, div_l, div_r, pin_range
    local last_btn_pos = nil
    local btn_seen = 0
    for _, raw in ipairs(cm_footer) do
        local ch = unwrapHChild(raw)
        local cw = ch:getSize().w
        if ch.frame and ch.label_widget then
            if ch == p_classic_mid._close_button then
                pin_range = { buttonInkRange(ch, cx) }
            else
                btn_seen = btn_seen + 1
                prev_btn_range = { buttonInkRange(ch, cx) }
                if btn_seen == 5 then
                    last_btn_pos = { cx, cw, prev_btn_range[1], prev_btn_range[2] }
                end
            end
        elseif ch.dimen and ch.background ~= nil and ch.dimen.w < 10 * SCALE then
            div_l, div_r = cx, cx + cw
        end
        cx = cx + cw
    end
    local c_left_vis = div_l - prev_btn_range[2]
    local c_right_vis = pin_range[1] - div_r
    T.check(math.abs(c_left_vis - c_right_vis) <= 1,
        string.format("Classic inset divider visually centered (left=%d, right=%d)", c_left_vis, c_right_vis))
    -- Confirm icLast center matches the unshifted 5-button slot grid
    local sep_w_c = classic_layout.button_row_separator_width
    local avail_c = classic_inner_w - sep_w_c * 4 - (44 * SCALE + sep_w_c)
    local slot_c = math.floor(avail_c / 5)
    local rem_c = avail_c - slot_c * 5
    local orig_last_x = 0
    for i = 1, 4 do
        orig_last_x = orig_last_x + slot_c + (i <= rem_c and 1 or 0) + sep_w_c
    end
    local orig_last_w = slot_c + (5 <= rem_c and 1 or 0)
    local orig_last_ic_l = orig_last_x + pad_b + math.floor((orig_last_w - 2 * pad_b - 26 * SCALE) / 2)
    T.check(last_btn_pos ~= nil and last_btn_pos[3] == orig_last_ic_l,
        "Classic divider shift preserves last action icon X position exactly")

    -- 12d. Kobo crowded pinned Close: divider visually centered toward midpoint
    local kc_actions = {}
    for i = 1, 10 do
        table.insert(kc_actions, { id = "kc" .. i, spec = { text = "Button" .. i }, callback = noop })
    end
    table.insert(kc_actions, {
        id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop,
    })
    local p_kobo_div = Popup:new({
        style_id = C.POPUP_STYLE_KOBO,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Kobo crowded div.</p>",
        pin_close_right = true,
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = kc_actions,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local kd_footer = p_kobo_div:makeButtons(kobo_inner_w)
    local kx = 0
    local kd_div_l, kd_div_r, kd_last_r, kd_pin_l
    local kd_group = unwrapHChild(kd_footer[2])
    local kd_grp_x = kd_footer[1]:getSize().w
    local gx = kd_grp_x
    for _, gch in ipairs(kd_group) do
        local gw = gch:getSize().w
        if gch.frame and gch.label_widget then
            local _, gr = buttonInkRange(gch, gx)
            kd_last_r = gr
        end
        gx = gx + gw
    end
    for _, raw in ipairs(kd_footer) do
        local ch = unwrapHChild(raw)
        local cw = ch:getSize().w
        if ch.dimen and ch.background ~= nil and ch.dimen.w < 10 * SCALE then
            kd_div_l, kd_div_r = kx, kx + cw
        elseif ch == p_kobo_div._close_button then
            kd_pin_l = buttonInkRange(ch, kx)
        end
        kx = kx + cw
    end
    T.check(kd_div_l ~= nil and kd_pin_l ~= nil and kd_footer:getSize().w == kobo_inner_w,
        "Kobo crowded footer renders divider within exact inner_card_width")
    if kd_div_l and kd_pin_l then
        local kd_left_vis = kd_div_l - kd_last_r
        local kd_right_vis = kd_pin_l - kd_div_r
        local kd_clamped = (kd_div_r == kx - kobo_layout.content_padding_right - p_kobo_div._close_button:getSize().w)
        T.check(kd_left_vis >= kd_right_vis - (kd_clamped and 4 * SCALE or 1)
            and kd_left_vis <= kd_right_vis + 1,
            string.format("Kobo crowded divider centers visually between last button and Close (left=%d, right=%d)", kd_left_vis, kd_right_vis))
        T.check(kd_left_vis > pad_b + 4 * SCALE,
            "Kobo crowded divider no longer hugs last button's right edge")
    end

    -- 12e. Classic / Kindle Mixed mode: ic<->ic and ic<->txt edge gaps match (<=1px)
    local p_mixed = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Mixed.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "m1", spec = { icon = "appbar.search" }, callback = noop },
            { id = "m2", spec = { icon = "appbar.search" }, callback = noop },
            { id = "m3", spec = { text = "W" }, callback = noop },
            { id = "m4", spec = { text = "Translate" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local mx_footer = p_mixed:makeButtons(classic_inner_w)
    local mx = 0
    local m_ranges = {}
    for _, raw in ipairs(mx_footer) do
        local ch = unwrapHChild(raw)
        if ch.frame and ch.label_widget then
            table.insert(m_ranges, { buttonInkRange(ch, mx) })
        end
        mx = mx + ch:getSize().w
    end
    local gap_ii = m_ranges[2][1] - m_ranges[1][2]
    local gap_iw = m_ranges[3][1] - m_ranges[2][2]
    local gap_wt = m_ranges[4][1] - m_ranges[3][2]
    T.check(math.abs(gap_ii - gap_iw) <= 1 and math.abs(gap_ii - gap_wt) <= 1,
        string.format("Classic Mixed mode equalizes edge gaps (ic-ic=%d, ic-W=%d, W-Translate=%d)", gap_ii, gap_iw, gap_wt))

    -- Overflow check: short label "W" stays unclipped beside wide labels
    local p_mixed_ov = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Mixed overflow.</p>",
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "o1", spec = { text = "Very Long Action Label One" }, callback = noop },
            { id = "o2", spec = { text = "Very Long Action Label Two" }, callback = noop },
            { id = "o3", spec = { text = "Very Long Action Label Three" }, callback = noop },
            { id = "o4", spec = { text = "W" }, callback = noop },
        },
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
    })
    local ov_footer = p_mixed_ov:makeButtons(520)
    local ov_btns = findButtons(ov_footer)
    local w_btn = ov_btns[4]
    T.check(ov_footer:getSize().w == 520 and w_btn and w_btn.label_widget.text == "W"
        and w_btn:getSize().w >= w_btn.label_widget:getSize().w,
        "Classic Mixed overflow keeps short label 'W' legible inside card width")
end

-- 13. End-to-end FloatingDictionary:showReviewPopup() checks:
--     canonical < > order (inverted/incomplete saved order), id + hold_callback,
--     Kobo Compact row 1 and row 2 wrap right alignment, compact title_btn_h,
--     kindle_bottom_bar_height, and ACTION_CLOSE_POPUP custom icon inheritance.
do
    local req = package.loaded["floatingdictionary._require"]
    local U_mod = req("modules/utils")
    local orig_file_exists = U_mod.fileExists
    local orig_settings = G_reader_settings
    local store = {}

    U_mod.fileExists = function(path)
        local fh = io.open(path, "rb")
        if fh then
            fh:close()
            return true
        end
        return false
    end
    G_reader_settings = {
        readSetting = function(_, k) return store[k] end,
        saveSetting = function(_, k, v) store[k] = v end,
        isTrue = function(_, k) return store[k] == true end,
        nilOrTrue = function(_, k) return store[k] ~= false end,
    }

    local owner = {
        path = T.plugin,
        popup_stack = {},
        cascade_history = {},
        review_popup_stack = {},
        getDictionaryRankMap = function() return {} end,
        getInterfaceFontSize = function() return 20 end,
        getExternalActions = function() return {} end,
    }
    req("modules/button_settings").attach(owner)
    req("modules/appearance_settings").attach(owner)
    req("modules/preview").attach(owner)
    local function currentReview()
        return owner.review_popup_stack[#owner.review_popup_stack]
    end
    -- Ensure custom icon validation accepts synthetic paths in this test.
    local orig_get_custom = owner.getActionCustomIcon
    local custom_icons_by_id = {}
    owner.getActionCustomIcon = function(self, action_id)
        if custom_icons_by_id[action_id] ~= nil then
            return custom_icons_by_id[action_id] or nil
        end
        return orig_get_custom(self, action_id)
    end

    local results = {
        { word = "lexicon", dict = "Dict A", definition = "<p>Definition A</p>" },
        { word = "lexicon", dict = "Dict B", definition = "<p>Definition B</p>" },
        { word = "lexicon", dict = "Dict C", definition = "<p>Definition C</p>" },
    }

    -- 13a. Inverted saved order still emits { prev, next }
    store[C.SETTING_ACTIONS_ORDER] = { C.ACTION_NAV_NEXT, C.ACTION_NAV_PREV }
    owner:setPopupStyle(C.POPUP_STYLE_KOBO_COMPACT)
    owner:showReviewPopup("lexicon", results)
    local rp = currentReview()
    T.check(rp ~= nil and #rp.actions == 2
        and rp.actions[1].id == C.ACTION_NAV_PREV
        and rp.actions[2].id == C.ACTION_NAV_NEXT,
        "showReviewPopup keeps { prev, next } canonical order with inverted SETTING_ACTIONS_ORDER")

    -- 13b. Incomplete saved order (migration missing ACTION_NAV_PREV) still emits { prev, next }
    store[C.SETTING_ACTIONS_ORDER] = { C.ACTION_NAV_NEXT }
    owner:showReviewPopup("lexicon", results)
    rp = currentReview()
    T.check(rp ~= nil and #rp.actions == 2
        and rp.actions[1].id == C.ACTION_NAV_PREV
        and rp.actions[2].id == C.ACTION_NAV_NEXT,
        "showReviewPopup keeps { prev, next } canonical order with incomplete SETTING_ACTIONS_ORDER")

    -- 13c. tap and hold_callback jump between adjacent / first / last entries
    T.check(type(rp.actions[1].hold_callback) == "function"
        and type(rp.actions[2].hold_callback) == "function",
        "showReviewPopup attaches hold_callback to both prev and next buttons")
    rp.actions[2].callback()
    T.check(currentReview().header_counter == " · 2/3",
        "showReviewPopup next tap advances from 1/3 to 2/3")
    currentReview().actions[2].hold_callback()
    T.check(currentReview().header_counter == " · 3/3",
        "showReviewPopup next hold jumps to last entry (3/3)")
    currentReview().actions[1].callback()
    T.check(currentReview().header_counter == " · 2/3",
        "showReviewPopup prev tap moves back from 3/3 to 2/3")
    currentReview().actions[1].hold_callback()
    T.check(currentReview().header_counter == " · 1/3",
        "showReviewPopup prev hold jumps to first entry (1/3)")

    -- 13d. Kobo Compact row 1 (fits) and row 2 wrap (long word) alignment + compact title_btn_h
    rp = currentReview()
    local kc_title_close = rp._close_button
    T.check(kc_title_close ~= nil and kc_title_close:getSize().h < 44 * SCALE,
        "Word to review keeps compact title_btn_h (< 44dp)")
    local kc_hdr_row1 = rp:makeHeaderWithButtons(900, false)
    local row1_btns = findButtons(kc_hdr_row1)
    T.check(#kc_hdr_row1 == 3 and #row1_btns == 2 and row1_btns[2].padding_right == 0
        and kc_hdr_row1:getSize().w == 900,
        "Kobo Compact review row 1 aligns < > flush right under title Close")

    local long_word = string.rep("supercalifragilistic", 3)
    owner:showReviewPopup(long_word, results)
    rp = currentReview()
    local wrap_w = 320
    local kc_hdr_row2 = rp:makeHeaderWithButtons(wrap_w, false)
    local row2_group = kc_hdr_row2[3]
    local row2_btns = findButtons(row2_group)
    T.check(#kc_hdr_row2 == 3 and row2_group ~= nil and #row2_group == 2
        and row2_group[1].width ~= nil and row2_group[1].width > 0
        and #row2_btns == 2 and row2_btns[1].padding_left == nil and row2_btns[2].padding_right == 0
        and row2_group:getSize().w == wrap_w,
        "Kobo Compact review row 2 wrap puts HorizontalSpan before < > so arrows stay right-aligned under Close")
    T.check(rp.kindle_bottom_bar_height == nil,
        "Non-Kindle showReviewPopup leaves kindle_bottom_bar_height nil")

    -- 13e. Kindle style passes kindle_bottom_bar_height
    owner:setPopupStyle(C.POPUP_STYLE_KINDLE)
    store[C.SETTING_KINDLE_BOTTOM_BAR_HEIGHT] = 30
    owner:showReviewPopup("lexicon", results)
    rp = currentReview()
    T.check(rp.kindle_bottom_bar_height == 30
        and rp.button_row_height == 30 * SCALE,
        "Kindle showReviewPopup passes and applies kindle_bottom_bar_height")

    -- 13f. Custom ACTION_CLOSE_POPUP icon inheritance (takes precedence over ACTION_CLOSE)
    custom_icons_by_id[C.ACTION_CLOSE] = "/custom/auto_close.svg"
    custom_icons_by_id[C.ACTION_CLOSE_POPUP] = false
    owner:showReviewPopup("lexicon", results)
    rp = currentReview()
    T.check(rp.close_icon_file == "/custom/auto_close.svg"
        and rp._close_button.icon_file == "/custom/auto_close.svg",
        "showReviewPopup falls back to ACTION_CLOSE custom icon when ACTION_CLOSE_POPUP has none")

    custom_icons_by_id[C.ACTION_CLOSE_POPUP] = "/custom/popup_close.svg"
    owner:showReviewPopup("lexicon", results)
    rp = currentReview()
    T.check(rp.close_icon_file == "/custom/popup_close.svg"
        and rp._close_button.icon_file == "/custom/popup_close.svg",
        "showReviewPopup inherits custom ACTION_CLOSE_POPUP icon over ACTION_CLOSE")

    U_mod.fileExists = orig_file_exists
    G_reader_settings = orig_settings
end

-- 14. Optical Close icon sizing across all 4 styles, Kindle min top-bar clamp,
--     inset divider height/centering at 26dp, and Word to review title bar.
do
    local all_styles = {
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }
    for _, style_id in ipairs(all_styles) do
        for _, ic_dp in ipairs({ 26, 30 }) do
            local ic_px = ic_dp * SCALE
            local row_h = (ic_dp == 30 and 55 or 46) * SCALE
            -- Pinned Close (<85%)
            local pinned_opts = {
                style_id = style_id,
                border_thickness = 2,
                card_height_ratio = 0.40,
                html_body = "<p>Pinned.</p>",
                header_word = "lexicon",
                pin_close_right = true,
                button_icon_size = ic_px,
                button_row_height = row_h,
                actions = {
                    { id = C.ACTION_HIGHLIGHT, spec = { icon = "appbar.search" }, callback = noop },
                    { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
                },
            }
            if style_id == C.POPUP_STYLE_KINDLE then
                pinned_opts.kindle_tabs = {
                    { label = "Dictionary", active = true },
                    { id = C.ACTION_HIGHLIGHT, label = "Highlight", icon = "appbar.search", callback = noop },
                }
                pinned_opts.kindle_pinned_close = {
                    id = C.ACTION_CLOSE_POPUP,
                    icon = C.ICON_CLOSE,
                    callback = noop,
                }
            end
            local p_pin = Popup:new(pinned_opts)
            T.check(p_pin._close_button ~= nil
                and p_pin._close_button.icon_width == ic_px
                and p_pin._close_button.icon_height == ic_px,
                string.format("%s pinned Close matches icon_size=%ddp", style_id, ic_dp))

            -- Auto Close (>=85%)
            local auto_opts = {
                style_id = style_id,
                border_thickness = 2,
                card_height_ratio = 0.90,
                html_body = "<p>Auto.</p>",
                header_word = "lexicon",
                button_icon_size = ic_px,
                button_row_height = row_h,
                actions = {
                    { id = C.ACTION_HIGHLIGHT, spec = { icon = "appbar.search" }, callback = noop },
                },
            }
            if style_id == C.POPUP_STYLE_KINDLE then
                auto_opts.kindle_tabs = {
                    { label = "Dictionary", active = true },
                    { id = C.ACTION_HIGHLIGHT, label = "Highlight", icon = "appbar.search", callback = noop },
                }
            end
            local p_auto = Popup:new(auto_opts)
            T.check(p_auto._close_button ~= nil
                and p_auto._close_button.icon_width == ic_px
                and p_auto._close_button.icon_height == ic_px,
                string.format("%s >=85%% auto Close matches icon_size=%ddp", style_id, ic_dp))
        end

        -- Word to review: uniform 22dp Close icon, 30dp title button height
        local p_rev = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.40,
            html_body = "<p>Review.</p>",
            header_word = "lexicon",
            button_icon_size = 26 * SCALE,
            button_row_height = 46 * SCALE,
            center_on_screen = style_id ~= C.POPUP_STYLE_KINDLE,
            custom_title = "Word to review",
            actions = {
                { id = C.ACTION_NAV_PREV, spec = { icon = "chevron.left" }, callback = noop },
                { id = C.ACTION_NAV_NEXT, spec = { icon = "chevron.right" }, callback = noop },
            },
        })
        T.check(p_rev._close_button ~= nil
            and p_rev._close_button.icon_width == 22 * SCALE
            and p_rev._close_button.icon_height == 22 * SCALE
            and p_rev._close_button:getSize().h == 30 * SCALE,
            style_id .. " Word to review Close is 22dp icon inside 30dp height")
    end

    -- Kindle footer fallback (no kindle_tabs) also uncaps pinned Close
    local p_kindle_footer = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Kindle footer fallback.</p>",
        pin_close_right = true,
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = C.ACTION_HIGHLIGHT, spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
        },
    })
    T.check(p_kindle_footer._close_button ~= nil
        and p_kindle_footer._close_button.icon_width == 26 * SCALE,
        "Kindle footer fallback pinned Close matches 26dp icon_size")

    -- Kindle defer_kindle_close at min kindle_top_bar_height = 24dp follows shrunk tab icon_size
    local p_k_min = Popup:new({
        style_id = C.POPUP_STYLE_KINDLE,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Min bar.</p>",
        pin_close_right = true,
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        kindle_top_bar_height = 24,
        kindle_tabs = {
            { label = "Dictionary", active = true },
            { id = C.ACTION_HIGHLIGHT, label = "Highlight", icon = "appbar.search", callback = noop },
        },
        kindle_pinned_close = {
            id = C.ACTION_CLOSE_POPUP,
            icon = C.ICON_CLOSE,
            callback = noop,
        },
    })
    T.check(p_k_min._kindle_tab_metrics ~= nil
        and p_k_min._kindle_tab_metrics.icon_size == 16 * SCALE
        and p_k_min._close_button ~= nil
        and p_k_min._close_button.icon_width == 16 * SCALE
        and p_k_min._close_button:getSize().h == p_k_min._kindle_tab_metrics.slot_h,
        "Kindle defer_kindle_close at top bar 24dp shrinks to tab icon_size (16dp) and matches slot_h")

    -- Classic inset divider at 26dp: height == 30dp and centered within <=1px
    local classic_w_14 = SCREEN_W - 2 * Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC).card_outer_side_margin - 4
    local p_div_26 = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        html_body = "<p>Divider 26.</p>",
        pin_close_right = true,
        button_icon_size = 26 * SCALE,
        button_row_height = 46 * SCALE,
        actions = {
            { id = "d1", spec = { icon = "appbar.search" }, callback = noop },
            { id = "d2", spec = { icon = "appbar.search" }, callback = noop },
            { id = "d3", spec = { icon = "appbar.search" }, callback = noop },
            { id = "d4", spec = { icon = "appbar.search" }, callback = noop },
            { id = "d5", spec = { icon = "appbar.search" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = C.ICON_CLOSE }, keep_open = true, callback = noop },
        },
    })
    local f_div = p_div_26:makeButtons(classic_w_14)
    local dx = 0
    local prev_r, d_l, d_r, d_h, pin_l
    for _, raw in ipairs(f_div) do
        local ch = unwrapHChild(raw)
        local cw = ch:getSize().w
        if ch.frame and ch.label_widget then
            if ch == p_div_26._close_button then
                pin_l = buttonInkRange(ch, dx)
            else
                local _, r = buttonInkRange(ch, dx)
                prev_r = r
            end
        elseif ch.dimen and ch.background ~= nil and ch.dimen.w < 10 * SCALE then
            d_l, d_r, d_h = dx, dx + cw, ch.dimen.h
        end
        dx = dx + cw
    end
    T.check(d_h == 30 * SCALE and prev_r ~= nil and pin_l ~= nil
        and math.abs((d_l - prev_r) - (pin_l - d_r)) <= 1,
        string.format("Classic inset divider at 26dp is 30dp tall and centered (h=%s, L=%s, R=%s)",
            tostring(d_h), tostring(d_l and prev_r and (d_l - prev_r)), tostring(pin_l and d_r and (pin_l - d_r))))
end

-- 15. Near word tall-card regression matrix (40/50/80/85/100%) + full
--     Customize appearance matrix across all 5 positions, 4 styles, 6 heights,
--     fixed_height ON/OFF, minimal ON/OFF, border thickness/darkness, font size.
do
    local near_gap = math.floor(8 * SCALE)
    local long_lines_15 = {}
    for i = 1, 80 do
        long_lines_15[i] = "<p>Sense " .. i .. ": a detailed multi-line dictionary entry with usage examples.</p>"
    end
    local long_html_15 = table.concat(long_lines_15)
    local short_html_15 = "<p>Brief.</p>"

    -- 15a. Explicit near_word matrix (edge words + midpoint words, fixed & auto-fit)
    local word_cases = {
        { name = "near_top",      box = { x = 200, y = 120,  w = 160, h = 40 }, anchor = false },
        { name = "above_center",  box = { x = 200, y = 700,  w = 160, h = 42 }, anchor = false },
        { name = "center",        box = { x = 200, y = 825,  w = 160, h = 42 }, anchor = true  },
        { name = "below_center",  box = { x = 200, y = 920,  w = 160, h = 42 }, anchor = true  },
        { name = "near_bottom",   box = { x = 200, y = 1480, w = 160, h = 40 }, anchor = true  },
        { name = "fractional",    box = { x = 200, y = 240.4, w = 160, h = 40.3 }, anchor = false },
        { name = "wrong_anchor",  box = { x = 200, y = 700,  w = 160, h = 42 }, anchor = true  },
    }
    local near_ratios = { 0.40, 0.50, 0.80, 0.85, 1.00 }
    local near_styles = {
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
    }
    local near_ok, near_total = 0, 0
    for _, style_id in ipairs(near_styles) do
        local layout = Styles.getPopupStyleLayout(style_id)
        local edge = layout.card_outer_bottom_margin
        for _, ratio in ipairs(near_ratios) do
            local is_tall = ratio >= C.CARD_FULLSCREEN_CLOSE_RATIO
            local top_m = is_tall and math.max(edge, C.CARD_FULLSCREEN_TOP_CLEARANCE) or edge
            local max_bottom = SCREEN_H - edge
            local expected_h = math.min(math.floor(SCREEN_H * ratio) - edge, max_bottom - top_m)
            for _, fixed_h in ipairs({ true, false }) do
                local body = fixed_h and short_html_15 or long_html_15
                for _, wc in ipairs(word_cases) do
                    near_total = near_total + 1
                    local closed = 0
                    local p = Popup:new({
                        style_id = style_id,
                        border_thickness = 2,
                        card_height_ratio = ratio,
                        fixed_height = fixed_h,
                        html_body = body,
                        header_word = "conventional",
                        button_icon_size = math.floor(24 * 0.8 * SCALE),
                        button_row_height = math.floor(46 * 0.8 * SCALE),
                        actions = { { spec = { icon = "appbar.search" }, callback = noop } },
                        anchor_top = wc.anchor,
                        boxes = { wc.box },
                        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
                        close_preview_callback = function() closed = closed + 1; return true end,
                    })
                    local sel_y0 = math.floor(wc.box.y)
                    local sel_y1 = math.ceil(wc.box.y + wc.box.h)
                    local avail_above = sel_y0 - near_gap - top_m
                    local avail_below = max_bottom - (sel_y1 + near_gap)
                    local fits_top = expected_h <= avail_above
                    local fits_bottom = expected_h <= avail_below
                    local prefer_top = (avail_above > avail_below)
                        or (avail_above == avail_below and wc.anchor)

                    local ok_h = (p.height == expected_h) and (p.container:getSize().h == expected_h)
                    local ok_pos
                    if fits_top and fits_bottom then
                        local exp_y = prefer_top and (sel_y0 - near_gap - expected_h) or (sel_y1 + near_gap)
                        ok_pos = (p.card_y == exp_y) and (p.anchor_top == prefer_top)
                    elseif fits_top then
                        ok_pos = (p.card_y == sel_y0 - near_gap - expected_h) and (p.anchor_top == true)
                    elseif fits_bottom then
                        ok_pos = (p.card_y == sel_y1 + near_gap) and (p.anchor_top == false)
                    else
                        local exp_y = prefer_top and top_m or (max_bottom - expected_h)
                        ok_pos = (p.card_y == exp_y) and (p.anchor_top == prefer_top)
                    end
                    local ok_bounds = (p.card_y >= top_m) and (p.card_y + p.height <= max_bottom)
                    local swipe_dir = p.anchor_top and "north" or "south"
                    local ok_swipe = p:onSwipeFollow(nil, { direction = swipe_dir }) == true and closed == 1
                    if ok_h and ok_pos and ok_bounds and ok_swipe then
                        near_ok = near_ok + 1
                    else
                        T.check(false, string.format(
                            "near_word %s %.0f%% fix=%s %s: h=%d(exp %d) y=%d bounds=%s pos=%s swipe=%s",
                            style_id, ratio * 100, tostring(fixed_h), wc.name,
                            p.height, expected_h, p.card_y, tostring(ok_bounds), tostring(ok_pos), tostring(ok_swipe)))
                    end
                end
            end
        end
    end
    T.check(near_ok == near_total,
        string.format("near_word tall-card matrix passed %d/%d cases", near_ok, near_total))

    -- 15b. near_word with short content + auto-fit shrinks first, then hugs word with 8dp gap
    local p_short_85 = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.85,
        fixed_height = false,
        html_body = short_html_15,
        header_word = "conventional",
        anchor_top = true,
        boxes = { { x = 200, y = 120, w = 160, h = 40 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_short_85.height < math.floor(SCREEN_H * 0.50)
        and p_short_85.card_y == 160 + near_gap
        and p_short_85.anchor_top == false,
        "near_word 85% auto-fit shrinks short entry and places it 8dp below word")

    -- 15c. Zero-height box is ignored cleanly and falls back to screen edge
    local p_zero_box = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        border_thickness = 2,
        card_height_ratio = 0.40,
        fixed_height = true,
        html_body = short_html_15,
        anchor_top = false,
        boxes = { { x = 200, y = 500, w = 160, h = 0 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    local classic_edge_15 = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC).card_outer_bottom_margin
    T.check(p_zero_box.card_y == SCREEN_H - classic_edge_15 - p_zero_box.height,
        "near_word ignores zero-height box and falls back to edge")

    -- 15d. Full Customize appearance matrix across all 5 positions, 4 styles,
    --      6 heights (20/30/50/80/85/100%), fixed ON/OFF, minimal ON/OFF,
    --      border thickness (0/2/10), border darkness (0.0/1.0), font size (12/20/44).
    local all_positions = {
        C.POPUP_POSITION_NEAR_WORD,
        C.POPUP_POSITION_SCREEN_EDGE,
        C.POPUP_POSITION_TOP,
        C.POPUP_POSITION_CENTER,
        C.POPUP_POSITION_BOTTOM,
    }
    local all_styles = {
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }
    local all_heights = { 0.20, 0.30, 0.50, 0.80, 0.85, 1.00 }
    local matrix_ok, matrix_total = 0, 0
    for _, style_id in ipairs(all_styles) do
        local layout = Styles.getPopupStyleLayout(style_id)
        local edge = layout.card_outer_bottom_margin
        local exp_w = SCREEN_W - 2 * layout.card_outer_side_margin
        local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
        for _, pos_mode in ipairs(all_positions) do
            -- Match getPopupPositionMode(): Kindle never runs near_word.
            if not (is_kindle and pos_mode == C.POPUP_POSITION_NEAR_WORD) then
                for _, ratio in ipairs(all_heights) do
                    local is_tall = ratio >= C.CARD_FULLSCREEN_CLOSE_RATIO
                    local top_m = is_tall and math.max(edge, C.CARD_FULLSCREEN_TOP_CLEARANCE) or edge
                    local max_avail = SCREEN_H - top_m - edge
                    local exp_max_h = math.min(math.floor(SCREEN_H * ratio) - edge, max_avail)
                    for _, fixed_h in ipairs({ false, true }) do
                        for _, minimal in ipairs({ false, true }) do
                            local border_set = (ratio == 0.20 or ratio == 1.00) and { 0, 2, 10 } or { 2 }
                            local font_set = (ratio == 0.20 or ratio == 1.00) and { 12, 20, 44 } or { 20 }
                            for _, border in ipairs(border_set) do
                                local dark = (border == 10) and 0.0 or 1.0
                                local bcolor = math.floor((1 - dark) * 255 + 0.5)
                                for _, font_pt in ipairs(font_set) do
                                    matrix_total = matrix_total + 1
                                    local opts = {
                                        style_id = style_id,
                                        border_thickness = border,
                                        border_color = bcolor,
                                        card_height_ratio = ratio,
                                        fixed_height = fixed_h,
                                        minimal = minimal,
                                        doc_font_size = font_pt * SCALE,
                                        button_icon_size = math.floor(24 * (font_pt / 20) * SCALE),
                                        button_row_height = math.floor(46 * (font_pt / 20) * SCALE),
                                        html_body = fixed_h and short_html_15 or long_html_15,
                                        header_word = "conventional",
                                        actions = {
                                            { spec = { icon = "appbar.search" }, callback = noop },
                                            { spec = { icon = "appbar.settings" }, callback = noop },
                                        },
                                        anchor_top = (pos_mode == C.POPUP_POSITION_TOP),
                                        boxes = { { x = 200, y = 825, w = 160, h = 42 } },
                                        popup_position_mode = pos_mode,
                                    }
                                    if is_kindle then
                                        opts.kindle_top_bar_height = (font_pt == 44) and 90 or 40
                                        opts.kindle_bottom_bar_height = (font_pt == 44) and 96 or 46
                                        opts.kindle_tabs = {
                                            { label = "Dictionary", active = true },
                                            { label = "Highlight", active = false, callback = noop },
                                        }
                                    end
                                    local p = Popup:new(opts)
                                    local csz = p.container:getSize()
                                    local ok_w = (csz.w == exp_w)
                                    local ok_html = p.htmlwidget and p.htmlwidget.height >= 40 * SCALE
                                    local ok_h = (p.height == csz.h)
                                        and (p.height >= exp_max_h)
                                        and (p.height <= max_avail or (font_pt == 44 and ratio == 0.20))
                                    if fixed_h and ratio >= 0.30 then
                                        ok_h = ok_h and (p.height == exp_max_h)
                                    end
                                    local ok_bounds = (p.height > max_avail)
                                        or (p.card_y >= top_m and p.card_y + p.height <= SCREEN_H - edge)
                                    local ok_close = minimal and (p._close_button == nil)
                                        or ((not minimal) and ((p._close_button ~= nil) == is_tall))
                                    local ok_pos = true
                                    if pos_mode == C.POPUP_POSITION_TOP then
                                        ok_pos = (p.card_y == top_m and p.anchor_top == true)
                                    elseif pos_mode == C.POPUP_POSITION_BOTTOM then
                                        ok_pos = (p.card_y == SCREEN_H - edge - p.height and p.anchor_top == false)
                                    elseif pos_mode == C.POPUP_POSITION_CENTER then
                                        local exp_cy = (top_m > edge)
                                            and (top_m + math.max(0, math.floor((max_avail - p.height) / 2)))
                                            or math.max(0, math.floor((SCREEN_H - p.height) / 2))
                                        ok_pos = (p.center_on_screen == true and p.card_y == exp_cy)
                                    end
                                    local ok_kindle_rules = true
                                    if is_kindle then
                                        local rows = p.container[1]
                                        local first_is_line = rows[1] and rows[1].dimen and rows[1].dimen.w == SCREEN_W
                                        local last_is_line = rows[#rows] and rows[#rows].dimen and rows[#rows].dimen.w == SCREEN_W
                                        local exp_thick = math.max(1, border)
                                        if pos_mode == C.POPUP_POSITION_CENTER then
                                            ok_kindle_rules = first_is_line and last_is_line
                                                and rows[1].dimen.h == exp_thick and rows[#rows].dimen.h == exp_thick
                                        elseif pos_mode == C.POPUP_POSITION_TOP and not is_tall then
                                            ok_kindle_rules = (not first_is_line) and last_is_line
                                                and rows[#rows].dimen.h == exp_thick
                                        else
                                            ok_kindle_rules = first_is_line and (not last_is_line)
                                                and rows[1].dimen.h == exp_thick
                                        end
                                    end
                                    if ok_w and ok_html and ok_h and ok_bounds and ok_close and ok_pos and ok_kindle_rules then
                                        matrix_ok = matrix_ok + 1
                                    else
                                        T.check(false, string.format(
                                            "matrix FAIL %s %s %.0f%% fix=%s min=%s b=%d f=%d: w=%s html=%s h=%d(exp %d) bounds=%s close=%s pos=%s krule=%s",
                                            style_id, pos_mode, ratio * 100, tostring(fixed_h), tostring(minimal),
                                            border, font_pt, tostring(ok_w), tostring(ok_html),
                                            p.height, exp_max_h, tostring(ok_bounds), tostring(ok_close),
                                            tostring(ok_pos), tostring(ok_kindle_rules)))
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    T.check(matrix_ok == matrix_total,
        string.format("PopupWidget full appearance matrix passed %d/%d combinations", matrix_ok, matrix_total))
end

-- 16. Unified 3-band position availability (<=50%, 55%-80%, >=85%) across
--     Fixed ON/OFF, Popup geometry on 1264x1680 (S=2), and e-ink resolutions.
do
    local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
    local short_html_16 = "<p>Brief.</p>"
    local near_gap_16 = math.floor(8 * SCALE)

    -- 16a. Band 1 (<=50%): all 5 enabled (non-Kindle), Fixed ON & OFF; near_word
    --      hugs the selection cleanly with the 8dp gap even at 50%.
    for _, fixed_h in ipairs({ false, true }) do
        local avail_50 = AppearanceSettings.getPositionAvailability(0.50, fixed_h, C.POPUP_STYLE_CLASSIC)
        T.check(avail_50[C.POPUP_POSITION_NEAR_WORD] == true
            and avail_50[C.POPUP_POSITION_SCREEN_EDGE] == true
            and avail_50[C.POPUP_POSITION_TOP] == true
            and avail_50[C.POPUP_POSITION_CENTER] == true
            and avail_50[C.POPUP_POSITION_BOTTOM] == true,
            "1264x1680 50% fix=" .. tostring(fixed_h) .. " Classic: all 5 modes enabled")
    end
    local p50_near = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.50,
        fixed_height = true,
        html_body = short_html_16,
        boxes = { { x = 100, y = 200, w = 120, h = 40 } },
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p50_near.card_y == 240 + near_gap_16,
        "1264x1680 50% fixed: near_word hugs selection with 8dp gap")

    -- 16b. Band 2 (55%-80%): near_word disabled, screen_edge/top/center/bottom
    --      enabled for both Fixed ON & OFF, and top/center/bottom stay clearly distinct.
    for _, ratio in ipairs({ 0.55, 0.80 }) do
        for _, fixed_h in ipairs({ false, true }) do
            local avail = AppearanceSettings.getPositionAvailability(ratio, fixed_h, C.POPUP_STYLE_CLASSIC)
            T.check(avail[C.POPUP_POSITION_NEAR_WORD] == false
                and avail[C.POPUP_POSITION_SCREEN_EDGE] == true
                and avail[C.POPUP_POSITION_TOP] == true
                and avail[C.POPUP_POSITION_CENTER] == true
                and avail[C.POPUP_POSITION_BOTTOM] == true,
                string.format("1264x1680 %.0f%% fix=%s: near_word disabled, other 4 enabled",
                    ratio * 100, tostring(fixed_h)))
        end
    end
    local p80_top = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.80,
        fixed_height = true,
        html_body = short_html_16,
        popup_position_mode = C.POPUP_POSITION_TOP,
    })
    local p80_center = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.80,
        fixed_height = true,
        html_body = short_html_16,
        popup_position_mode = C.POPUP_POSITION_CENTER,
    })
    local p80_bottom = Popup:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        card_height_ratio = 0.80,
        fixed_height = true,
        html_body = short_html_16,
        popup_position_mode = C.POPUP_POSITION_BOTTOM,
    })
    T.check(p80_top.card_y < p80_center.card_y and p80_center.card_y < p80_bottom.card_y,
        string.format("1264x1680 fixed 80%%: top/center/bottom remain distinct (%d < %d < %d)",
            p80_top.card_y, p80_center.card_y, p80_bottom.card_y))

    -- 16c. Band 3 (>=85%): all 5 disabled for every style and both Fixed ON & OFF;
    --      at 100% fixed all 5 modes also collapse to identical card_y & height.
    for _, style_id in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KINDLE }) do
        for _, ratio in ipairs({ 0.85, 0.90, 0.95, 1.00 }) do
            for _, fixed_h in ipairs({ false, true }) do
                local avail = AppearanceSettings.getPositionAvailability(ratio, fixed_h, style_id)
                T.check(not avail[C.POPUP_POSITION_NEAR_WORD]
                    and not avail[C.POPUP_POSITION_SCREEN_EDGE]
                    and not avail[C.POPUP_POSITION_TOP]
                    and not avail[C.POPUP_POSITION_CENTER]
                    and not avail[C.POPUP_POSITION_BOTTOM],
                    string.format("%s %.0f%% fix=%s: all 5 position modes disabled",
                        style_id, ratio * 100, tostring(fixed_h)))
            end
        end

        local ys, hs = {}, {}
        for _, mode in ipairs({
            C.POPUP_POSITION_NEAR_WORD,
            C.POPUP_POSITION_SCREEN_EDGE,
            C.POPUP_POSITION_TOP,
            C.POPUP_POSITION_CENTER,
            C.POPUP_POSITION_BOTTOM,
        }) do
            local p100 = Popup:new({
                style_id = style_id,
                card_height_ratio = 1.00,
                fixed_height = true,
                html_body = short_html_16,
                boxes = { { x = 100, y = 200, w = 120, h = 40 } },
                popup_position_mode = mode,
            })
            ys[#ys + 1] = p100.card_y
            hs[#hs + 1] = p100.height
        end
        local all_eq = true
        for i = 2, #ys do
            if ys[i] ~= ys[1] or hs[i] ~= hs[1] then all_eq = false end
        end
        T.check(all_eq, style_id .. " 1264x1680 fixed 100%: all 5 modes yield identical card_y and height")
    end

    -- 16d. Resolution-invariant thresholds across Kindle/Kobo e-ink screens
    --      (600x800, 1072x1448, 1236x1648, 1264x1680, 1440x1920, landscape 800x600).
    local orig_h, orig_s = SCREEN_H, SCALE
    local dev_screen = package.loaded["device"].screen
    local orig_get_h, orig_scale = dev_screen.getHeight, dev_screen.scaleBySize
    for _, res in ipairs({
        { name = "600x800",   h = 800,  s = 1.0 },
        { name = "1072x1448", h = 1448, s = 1.79 },
        { name = "1236x1648", h = 1648, s = 2.06 },
        { name = "1264x1680", h = 1680, s = 2.11 },
        { name = "1440x1920", h = 1920, s = 2.40 },
        { name = "800x600",   h = 600,  s = 1.0 },
    }) do
        SCREEN_H, SCALE = res.h, res.s
        dev_screen.getHeight = function() return res.h end
        dev_screen.scaleBySize = function(_, n) return math.floor(n * res.s + 0.5) end
        local a50 = AppearanceSettings.getPositionAvailability(0.50, false, C.POPUP_STYLE_CLASSIC)
        local a55 = AppearanceSettings.getPositionAvailability(0.55, true, C.POPUP_STYLE_CLASSIC)
        local a80 = AppearanceSettings.getPositionAvailability(0.80, false, C.POPUP_STYLE_CLASSIC)
        local a85 = AppearanceSettings.getPositionAvailability(0.85, false, C.POPUP_STYLE_CLASSIC)
        T.check(a50[C.POPUP_POSITION_NEAR_WORD] == true
            and a55[C.POPUP_POSITION_NEAR_WORD] == false
            and a55[C.POPUP_POSITION_SCREEN_EDGE] == true
            and a80[C.POPUP_POSITION_TOP] == true
            and a85[C.POPUP_POSITION_SCREEN_EDGE] == false
            and a85[C.POPUP_POSITION_TOP] == false,
            "resolution " .. res.name .. ": uniform 3-band availability (<=50%, 55%-80%, >=85%)")
    end
    SCREEN_H, SCALE = orig_h, orig_s
    dev_screen.getHeight = orig_get_h
    dev_screen.scaleBySize = orig_scale
end

-- 17. Inline cascade breadcrumbs (Kobo Compact) + dynamic top-row fallback + toggle
do
    local clicked_idx = nil
    local kc_icons = {}
    for i = 1, 5 do
        table.insert(kc_icons, {
            id = "act_" .. i,
            spec = { icon_file = "/fake/icon" .. i .. ".svg" },
            callback = noop,
        })
    end

    local p_kc_no_bc = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.34,
        html_body = "<p>Definition of wail.</p>",
        header_word = "wail",
        header_counter = " · 1/3",
        actions = kc_icons,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    local p_kc_inline = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.34,
        html_body = "<p>Definition of wail.</p>",
        header_word = "wail",
        header_counter = " · 1/3",
        breadcrumb_labels = { "Bawling", "wail" },
        breadcrumb_callback = function(idx) clicked_idx = idx end,
        actions = kc_icons,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    local kc_layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT)
    local expected_kc_w = SCREEN_W - 2 * kc_layout.card_outer_side_margin
    T.check(p_kc_inline._inline_breadcrumb == true,
        "Kobo Compact places short 'Bawling -> wail' trail inline in header alongside 5 icons")
    T.check(p_kc_inline.height == p_kc_no_bc.height,
        "inline breadcrumb adds zero extra vertical height compared to depth-1 Kobo Compact card")
    T.check(p_kc_inline.container:getSize().w == expected_kc_w,
        "inline breadcrumb does not widen Kobo Compact card frame")

    -- Find the BreadcrumbWord inside the popup tree and verify tap fires callback(1)
    local function findBreadcrumbWord(node, seen)
        seen = seen or {}
        if type(node) ~= "table" or seen[node] then return nil end
        seen[node] = true
        if node.text == "Bawling" and type(node.onTapBreadcrumbWord) == "function" then
            return node
        end
        for i = 1, #node do
            local hit = findBreadcrumbWord(node[i], seen)
            if hit then return hit end
        end
        return nil
    end
    local bc_word = findBreadcrumbWord(p_kc_inline.container)
    T.check(bc_word ~= nil, "inline breadcrumb keeps tappable BreadcrumbWord widget")
    T.check(bc_word and bc_word.dimen and bc_word.dimen.h >= 34,
        "inline BreadcrumbWord expands vertical touch target to header row height")
    if bc_word then
        bc_word:onTapBreadcrumbWord()
    end
    T.check(clicked_idx == 1, "tapping inline BreadcrumbWord invokes breadcrumb_callback(1)")

    -- 24dp anti-crowding guard: dense 9-icon header on a narrow 600px screen
    -- refuses inline even for a short 2-word trail and moves cleanly to top row.
    do
        local orig_w = SCREEN_W
        local dev_screen = package.loaded["device"].screen
        local orig_get_w = dev_screen.getWidth
        SCREEN_W = 600
        dev_screen.getWidth = function() return 600 end
        local dense_icons = {}
        for i = 1, 9 do
            table.insert(dense_icons, {
                id = "d_act_" .. i,
                spec = { icon_file = "/fake/dicon" .. i .. ".svg" },
                callback = noop,
            })
        end
        local p_dense = Popup:new({
            style_id = C.POPUP_STYLE_KOBO_COMPACT,
            border_thickness = 2,
            card_height_ratio = 0.40,
            html_body = "<p>Dense setup.</p>",
            header_word = "legge",
            header_counter = " · 1/5",
            breadcrumb_labels = { "soprannaturali", "legge" },
            breadcrumb_callback = noop,
            actions = dense_icons,
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
        })
        T.check(p_dense._inline_breadcrumb == false,
            "dense 9-icon Kobo Compact header rejects cramped inline breadcrumb (24dp guard) and uses top row")
        SCREEN_W = orig_w
        dev_screen.getWidth = orig_get_w
    end

    -- Dynamic fallback: long trail overflows header center slot and moves to separate top row
    local p_kc_fallback = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        border_thickness = 2,
        card_height_ratio = 0.50,
        html_body = "<p>Definition of wail.</p>",
        header_word = "wail",
        header_counter = " · 1/3",
        breadcrumb_labels = {
            "antidisestablishmentarianism",
            "electroencephalography",
            "counterrevolutionary",
            "disproportionately",
            "unquestionably",
            "incomprehensibility",
            "wail",
        },
        breadcrumb_callback = noop,
        actions = kc_icons,
        anchor_top = false,
        popup_position_mode = C.POPUP_POSITION_NEAR_WORD,
    })
    T.check(p_kc_fallback._inline_breadcrumb == false,
        "Kobo Compact falls back to separate top row when breadcrumb trail is too wide for header center")
    T.check(p_kc_fallback.height > p_kc_inline.height,
        "fallback top-row breadcrumb adds top-bar height as expected")

    -- Non-Kobo-Compact styles keep breadcrumbs in the top bar (never inline)
    for _, style_id in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KINDLE }) do
        local p_other = Popup:new({
            style_id = style_id,
            border_thickness = 2,
            card_height_ratio = 0.45,
            html_body = "<p>Definition.</p>",
            breadcrumb_labels = { "alpha", "beta" },
            breadcrumb_callback = noop,
            actions = { { id = C.ACTION_HIGHLIGHT, spec = { text = "Highlight" }, callback = noop } },
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE,
        })
        T.check(p_other._inline_breadcrumb == false,
            style_id .. " keeps breadcrumbs in top bar instead of inline")
    end

    -- Toggle Show cascade breadcrumbs in AppearanceSettings + Preview.renderCascadeFrame
    local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
    local Preview = package.loaded["floatingdictionary._require"]("modules/preview")
    local prev_settings = G_reader_settings
    local store = {}
    G_reader_settings = {
        readSetting = function(_, k) return store[k] end,
        saveSetting = function(_, k, v) store[k] = v end,
        isTrue = function(_, k) return store[k] == true end,
        nilOrTrue = function(_, k) return store[k] ~= false end,
    }
    local bc_owner = setmetatable({
        popup_stack = {},
        cascade_history = {
            { word = "Bawling", results = { { word = "Bawling", dict = "D", definition = "crying" } } },
            { word = "wail", results = { { word = "wail", dict = "D", definition = "loud cry" } } },
        },
        cascade_anchor_top = false,
        cascade_dict_self = {},
        getPopupStyle = function() return C.POPUP_STYLE_KOBO_COMPACT end,
        getCardHeightRatio = function() return 0.34 end,
        isCardHeightFixed = function() return false end,
        getPopupPositionMode = function() return C.POPUP_POSITION_NEAR_WORD end,
        getPopupFontSize = function() return C.POPUP_FONT_SIZE_DEFAULT end,
        getInterfaceFontSize = function() return C.UI_FONT_SIZE end,
        getPopupBorderThickness = function() return 2 end,
        getPopupBorderColor = function() return 0 end,
        getFontFamilyOverride = function() return nil end,
        isMinimalModeEnabled = function() return false end,
        isKindleTabIconsEnabled = function() return false end,
        isPinCloseRightEnabled = function() return true end,
        getKindleTopBarHeight = function() return C.KINDLE_TOP_BAR_HEIGHT_DEFAULT end,
        getKindleBottomBarHeight = function() return C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT end,
        getDictionaryRankMap = function() return nil end,
        getSearchText = function(_, w) return w end,
        getVisibleActions = function() return {} end,
        getActionCustomIcon = function() return nil end,
        getActionIconSpec = function() return { text = "x" } end,
        keepActionMenuOnTop = function() end,
    }, { __index = setmetatable({}, { __index = Preview }) })
    AppearanceSettings.attach(bc_owner)
    Preview.attach(bc_owner)

    T.check(bc_owner:isBreadcrumbsEnabled() == true, "isBreadcrumbsEnabled defaults to true")
    bc_owner:renderCascadeFrame(false, false)
    T.check(bc_owner.current_popup and bc_owner.current_popup.breadcrumb_labels ~= nil
        and #bc_owner.current_popup.breadcrumb_labels == 2,
        "renderCascadeFrame passes breadcrumb_labels when breadcrumbs are enabled")

    bc_owner:setBreadcrumbsEnabled(false)
    T.check(bc_owner:isBreadcrumbsEnabled() == false, "setBreadcrumbsEnabled(false) disables breadcrumbs")
    bc_owner:renderCascadeFrame(false, false)
    T.check(bc_owner.current_popup and bc_owner.current_popup.breadcrumb_labels == nil
        and bc_owner.current_popup._inline_breadcrumb == false,
        "renderCascadeFrame omits breadcrumb_labels when breadcrumbs are disabled")

    -- CardRenderer.createPopup re-evaluates position availability for custom card_height_ratio
    local CardRenderer = dofile(T.plugin .. "/modules/card_renderer.lua")
    local payload = {
        html_body = "<p>Wiki summary</p>",
        css = "",
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        minimal = false,
        header_word = "Rome",
    }
    local p_wiki_75 = CardRenderer.createPopup(bc_owner, payload, { card_height_ratio = 0.75 })
    T.check(p_wiki_75.card_height_ratio == 0.75
        and p_wiki_75.popup_position_mode == C.POPUP_POSITION_SCREEN_EDGE,
        "CardRenderer.createPopup downgrades near_word to screen_edge when Wikipedia card height is 75% (>50%)")
    local p_wiki_34 = CardRenderer.createPopup(bc_owner, payload, { card_height_ratio = 0.34 })
    T.check(p_wiki_34.popup_position_mode == C.POPUP_POSITION_NEAR_WORD,
        "CardRenderer.createPopup keeps near_word when Wikipedia card height is 34% (<=50%)")

    -- Popup corners: resolveCardRadius + CardRenderer.createPopup + FloatingActionMenu
    local Styles = dofile(T.plugin .. "/modules/styles.lua")
    local OverlayWidgets = dofile(T.plugin .. "/modules/overlay_widgets.lua")
    local FloatingActionMenu = OverlayWidgets.FloatingActionMenu
    T.check(Styles.resolveCardRadius(C.POPUP_STYLE_CLASSIC, C.POPUP_CORNERS_DEFAULT) == C.CARD_RADIUS
        and Styles.resolveCardRadius(C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_DEFAULT) == 0
        and Styles.resolveCardRadius(C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_CORNERS_DEFAULT) == 0
        and Styles.resolveCardRadius(C.POPUP_STYLE_KINDLE, C.POPUP_CORNERS_DEFAULT) == 0,
        "resolveCardRadius matches each style default")
    T.check(Styles.resolveCardRadius(C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_CORNERS_ROUNDED) == C.CARD_RADIUS
        and Styles.resolveCardRadius(C.POPUP_STYLE_KOBO, C.POPUP_CORNERS_ROUNDED) == C.CARD_RADIUS
        and Styles.resolveCardRadius(C.POPUP_STYLE_CLASSIC, C.POPUP_CORNERS_SQUARE) == 0
        and Styles.resolveCardRadius(C.POPUP_STYLE_KINDLE, C.POPUP_CORNERS_ROUNDED) == 0,
        "resolveCardRadius honors rounded/square overrides and keeps Kindle square")

    bc_owner:setPopupCorners(C.POPUP_CORNERS_ROUNDED)
    local p_kobo_round = CardRenderer.createPopup(bc_owner, payload, { card_height_ratio = 0.34 })
    T.check(p_kobo_round.container.radius == C.CARD_RADIUS,
        "CardRenderer.createPopup gives Kobo Compact rounded corners when Rounded is set")
    local p_kindle_round = CardRenderer.createPopup(bc_owner, {
        html_body = "<p>Def</p>", css = "", style_id = C.POPUP_STYLE_KINDLE, minimal = false,
    }, { card_height_ratio = 0.34 })
    T.check(p_kindle_round.container.radius == 0,
        "CardRenderer.createPopup keeps Kindle square even when Rounded is set")

    bc_owner:setPopupCorners(C.POPUP_CORNERS_SQUARE)
    local p_classic_sq = CardRenderer.createPopup(bc_owner, {
        html_body = "<p>Def</p>", css = "", style_id = C.POPUP_STYLE_CLASSIC, minimal = false,
    }, { card_height_ratio = 0.34 })
    T.check(p_classic_sq.container.radius == 0,
        "CardRenderer.createPopup gives Classic square corners when Square is set")

    local sm_round = FloatingActionMenu:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        corner_mode = C.POPUP_CORNERS_ROUNDED,
        actions = { { text = "Highlight", callback = function() end } },
    })
    local sm_square = FloatingActionMenu:new({
        style_id = C.POPUP_STYLE_CLASSIC,
        corner_mode = C.POPUP_CORNERS_SQUARE,
        actions = { { text = "Highlight", callback = function() end } },
    })
    local sm_kindle = FloatingActionMenu:new({
        style_id = C.POPUP_STYLE_KINDLE,
        corner_mode = C.POPUP_CORNERS_ROUNDED,
        actions = { { text = "Highlight", callback = function() end } },
    })
    T.check(sm_round.card.radius == C.CARD_RADIUS and sm_square.card.radius == 0 and sm_kindle.card.radius == 0,
        "FloatingActionMenu honors rounded/square corners and keeps Kindle square")
    local first_row_btn = sm_round.card[1] and sm_round.card[1][1] and sm_round.card[1][1][2]
    T.check(first_row_btn and first_row_btn.frame and first_row_btn.frame.background == nil,
        "PreviewButton inside FloatingActionMenu keeps transparent background so it never clips rounded borders")

    G_reader_settings = prev_settings
end

T.finish("test_popup_layout")
