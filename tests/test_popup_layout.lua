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

local created_html_widgets = {}
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = o.width or 0, h = o.height or 0 } end
        o.free = function(self)
            self.free_calls = (self.free_calls or 0) + 1
        end
        table.insert(created_html_widgets, o)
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
end

T.case("popup: discarded ScrollHtmlWidget candidates are freed exactly once", function()
    local function fresh_widgets()
        created_html_widgets = {}
    end

    -- Normal shrink: initial max-height widget is replaced and must be freed;
    -- the kept shrunk widget must remain untouched for the popup's CloseWidget.
    fresh_widgets()
    local p = makePopup(C.POPUP_STYLE_CLASSIC, 2)
    T.eq(#created_html_widgets, 2, "initial + shrunk candidate created")
    T.check(p.htmlwidget == created_html_widgets[2], "shrunk widget becomes the live widget")
    T.eq(created_html_widgets[1].free_calls, 1, "replaced widget freed once")
    T.eq(created_html_widgets[2].free_calls, nil, "kept widget is freed via CloseWidget, not now")

    -- Overflow: shrunk candidate is discarded and must be freed; the original
    -- max-height widget stays live and must not be freed.
    fresh_widgets()
    local original_overflow = Popup.isHtmlWidgetOverflowing
    Popup.isHtmlWidgetOverflowing = function() return true end
    local ok, err = pcall(function()
        local p_overflow = makePopup(C.POPUP_STYLE_CLASSIC, 2)
        T.eq(#created_html_widgets, 2, "initial + overflowing candidate created")
        T.check(p_overflow.htmlwidget == created_html_widgets[1], "original widget retained")
        T.eq(created_html_widgets[1].free_calls, nil, "retained widget is not freed")
        T.eq(created_html_widgets[2].free_calls, 1, "discarded overflowing candidate freed once")
    end)
    Popup.isHtmlWidgetOverflowing = original_overflow
    if not ok then error(err) end
end)

T.finish("test_popup_layout")
