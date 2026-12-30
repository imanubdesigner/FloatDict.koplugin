--[[--
Tests for Step 3 (P1/P2):
  - Appearance -> Customize appearance opens PopupAppearanceEditor with live
    wireframe card preview, inline Style/Position segmented controls, Minimal
    mode toggle, and inline steppers (plus Top/Bottom bar height in Kindle)
  - Tapping a stepper value opens the corresponding SpinWidget dialog
  - Strict LuaJIT FFI Color8/RGB32 safety during paintTo across all 4 styles
  - Appearance -> Preview font opens ButtonBarEditor in font_only mode with
    live "lexicon" sample banner using safeGetFace (fallback on broken font)
  - Fits cleanly on 600x800, frees widgets on close, flushes once on close
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local ffi = require("ffi")
local StrictColor8 = ffi.metatype("struct { uint8_t color8; }", {
    __eq = function(a, b) return a.color8 == b.color8 end,
})
local StrictColorRGB32 = ffi.metatype("struct { uint8_t r, g, b, a; }", {
    __eq = function(a, b) return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a end,
})

local bb_mod = package.loaded["ffi/blitbuffer"] or require("ffi/blitbuffer")
bb_mod.COLOR_WHITE = StrictColor8(255)
bb_mod.COLOR_GRAY_E = StrictColor8(238)
bb_mod.COLOR_LIGHT_GRAY = StrictColor8(204)
bb_mod.COLOR_GRAY_9 = StrictColor8(153)
bb_mod.COLOR_GRAY_4 = StrictColor8(68)
bb_mod.COLOR_DARK_GRAY = StrictColor8(102)
bb_mod.COLOR_GRAY = StrictColor8(128)
bb_mod.COLOR_BLACK = StrictColor8(0)
bb_mod.isColor8 = function(c) return ffi.istype(StrictColor8, c) end
bb_mod.Color8 = function(v) return StrictColor8(v) end
bb_mod.ColorRGB32 = function(r, g, b, a) return StrictColorRGB32(r, g, b, a) end

package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n) return tostring(args[tonumber(n)] or "") end))
    end,
}

package.loaded["ui/widget/container/inputcontainer"] = {
    extend = function(base, t)
        t = t or {}
        setmetatable(t, { __index = base })
        t.__index = t
        return t
    end,
    new = function(cls, o)
        o = o or {}
        setmetatable(o, { __index = cls })
        if o.init then o:init() end
        return o
    end,
}

local Geom = {}
function Geom:new(o)
    o = o or {}
    o.x = o.x or 0; o.y = o.y or 0; o.w = o.w or 0; o.h = o.h or 0
    setmetatable(o, { __index = self })
    return o
end
function Geom:notIntersectWith(other)
    return self.x < other.x or self.x >= other.x + other.w
        or self.y < other.y or self.y >= other.y + other.h
end
package.loaded["ui/geometry"] = Geom
package.loaded["ui/gesturerange"] = { new = function(_, o) return o end }
package.loaded["fontlist"] = {
    getLocalizedFontName = function(_, file) return file end,
}
package.loaded["ui/widget/spinwidget"] = {
    new = function(_, o)
        o._is_spin = true
        return o
    end,
}

local Size = require("ui/size")
Size.border = { thin = 1 }
Size.line = { thin = 1, medium = 2, thick = 3 }
Size.padding = { button = 4, default = 8 }

local font_calls = {}
package.loaded["ui/font"] = {
    getFace = function(_, name, size, idx)
        table.insert(font_calls, { name = name, size = size, idx = idx })
        if name == "/broken/font.ttf" then
            error("freetype failed")
        end
        return { name = name, size = size, idx = idx }
    end,
}

local freed_text = 0
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o.getSize = function() return { w = math.max(10, #(o.text or "") * 6), h = 16 } end
        o.paintTo = function(self, bb, x, y)
            if bb and bb.texts then table.insert(bb.texts, { text = self.text, face = self.face, x = x, y = y }) end
        end
        o.free = function(self)
            if not self._freed then self._freed = true; freed_text = freed_text + 1 end
        end
        return o
    end,
}

package.loaded["document/credocument"] = {
    engineInit = function()
        return {
            getFontFaces = function() return { "BrokenFont", "GoodFont" } end,
            getFontFaceFilenameAndFaceIndex = function(name)
                if name == "BrokenFont" then return "/broken/font.ttf", 0 end
                return "/fonts/GoodFont.ttf", 0
            end,
        }
    end,
}

local shown_widgets = {}
local closed_widgets = {}
local dirty_calls = {}
package.loaded["ui/uimanager"] = {
    show = function(_, w) table.insert(shown_widgets, w) end,
    close = function(_, w)
        table.insert(closed_widgets, w)
        if w and w.onCloseWidget then w:onCloseWidget() end
    end,
    setDirty = function(_, w, mode) table.insert(dirty_calls, { widget = w, mode = mode }) end,
}

local device = require("device")
device.isTouchDevice = function() return true end
device.hasKeys = function() return true end
device.input = { group = { Back = "Back" } }

local store = {}
local flush_calls = 0
G_reader_settings = {
    readSetting = function(_, k) return store[k] end,
    saveSetting = function(_, k, v) store[k] = v end,
    delSetting = function(_, k) store[k] = nil end,
    nilOrTrue = function(_, k) return store[k] ~= false end,
    isTrue = function(_, k) return store[k] == true end,
    flush = function() flush_calls = flush_calls + 1 end,
}

local C = dofile(T.plugin .. "/modules/constants.lua")
package.loaded["floatingdictionary.modules/constants"] = C
local U = dofile(T.plugin .. "/modules/utils.lua")
package.loaded["floatingdictionary.modules/utils"] = U
local PickerUI = dofile(T.plugin .. "/modules/picker_ui.lua")
package.loaded["floatingdictionary.modules/picker_ui"] = PickerUI
local Styles = dofile(T.plugin .. "/modules/styles.lua")
package.loaded["floatingdictionary.modules/styles"] = Styles

local Plugin = {}
Plugin.__index = Plugin
dofile(T.plugin .. "/modules/appearance_settings.lua").attach(Plugin)
local opened_buttons_editor = 0
local plugin = setmetatable({
    showButtonBarEditor = function() opened_buttons_editor = opened_buttons_editor + 1 end,
}, Plugin)

local fake_bb = {
    paintRect = function() end,
    paintRectRGB32 = function() end,
    paintRoundedRect = function() end,
    paintRoundedRectRGB32 = function() end,
    paintBorder = function() end,
    texts = {},
}

local function tapBoxAt(ed, x, y)
    ed:onTap(nil, { pos = Geom:new({ x = ed.ox + x, y = ed.oy + y }) })
end

-- 1. Appearance menu row 1 opens PopupAppearanceEditor; row 3 opens font_only picker
local app_menu = plugin:genAppearanceMenu()
T.check(app_menu[1].text == "Customize appearance" and type(app_menu[1].callback) == "function",
    "Appearance row 1 is Customize appearance")
T.check(app_menu[3].text_func() == "Preview font" and type(app_menu[3].callback) == "function",
    "Appearance row 3 Preview font opens visual font picker")

-- 2. PopupAppearanceEditor: layout, wireframe across all 4 styles, inline controls
local tm_updates = 0
local fake_tm = { item_table = {}, updateItems = function() tm_updates = tm_updates + 1 end }
shown_widgets = {}
closed_widgets = {}
dirty_calls = {}
flush_calls = 0
app_menu[1].callback(fake_tm)
local ed = shown_widgets[1]
T.check(ed ~= nil and ed.H <= math.floor(800 * 0.94), "PopupAppearanceEditor fits 800dp screen in Classic mode")
local h_classic = ed.H
ed:paintTo(fake_bb, 0, 0)

-- Style segmented: switch Classic -> Kobo -> Kobo Compact -> Kindle
local style_y = ed.pad + ed.header_h + 6 + ed.preview_h + 6 + 10
local seg4_w = math.floor(ed.inner_w / 4)
local closes_before = #closed_widgets
tapBoxAt(ed, ed.pad + seg4_w + 10, style_y)
T.check(plugin:getPopupStyle() == C.POPUP_STYLE_KOBO, "Style segmented selects Kobo")
ed:paintTo(fake_bb, 0, 0)
tapBoxAt(ed, ed.pad + 2 * seg4_w + 10, style_y)
T.check(plugin:getPopupStyle() == C.POPUP_STYLE_KOBO_COMPACT, "Style segmented selects Kobo Compact")
ed:paintTo(fake_bb, 0, 0)
tapBoxAt(ed, ed.pad + 3 * seg4_w + 10, style_y)
T.check(plugin:getPopupStyle() == C.POPUP_STYLE_KINDLE, "Style segmented selects Kindle")
T.check(ed.H == h_classic and ed.H <= math.floor(800 * 0.94),
    "PopupAppearanceEditor keeps fixed height across Classic and Kindle (zero ghosting)")
T.check(#closed_widgets == closes_before, "style switches rebuild in-place without close/reopen")
fake_bb.texts = {}
ed:paintTo(fake_bb, 0, 0)
local saw_word, saw_def, saw_dict, saw_gt, saw_lt = false, false, false, false, false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "lexicon" then saw_word = true end
    if t.text == "n. words of a language" then saw_def = true end
    if t.text == "Dictionary" then saw_dict = true end
    if t.text == ">" then saw_gt = true end
    if t.text == "<" then saw_lt = true end
end
T.check(saw_word and saw_def, "preview renders headword 'lexicon' and definition line")
T.check(saw_dict and saw_gt and saw_lt, "Kindle preview renders Dictionary tab and '>' / '<' nav arrows")

-- Minimal mode toggle hides Kindle bar steppers while keeping outer frame fixed
local min_y = style_y + ed.seg_h + 6 + ed.seg_h + ed.hint_h + 4 + 10
local oy_before = ed.oy
tapBoxAt(ed, ed.pad + 20, min_y)
T.check(plugin:isMinimalModeEnabled() == true and ed.H == h_classic and ed.oy == oy_before,
    "Minimal mode hides Kindle bar steppers without resizing or moving outer card")
fake_bb.texts = {}
ed:paintTo(fake_bb, 0, 0)
local min_has_chrome = false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "Dictionary" or t.text == ">" or t.text == "<" then min_has_chrome = true end
end
T.check(not min_has_chrome, "Minimal mode hides Kindle Dictionary tab and nav arrows in preview")
tapBoxAt(ed, ed.pad + 20, min_y)
T.check(plugin:isMinimalModeEnabled() == false, "tapping Minimal mode again restores bars")

-- Position segmented: Near word disabled in Kindle, Top/Center/Bottom stay selectable
local pos_y = style_y + ed.seg_h + 6 + 10
local seg5_w = math.floor(ed.inner_w / 5)
tapBoxAt(ed, ed.pad + 2 * seg5_w + 10, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_TOP, "Position segmented selects Top even in Kindle mode")
tapBoxAt(ed, ed.pad + 3 * seg5_w + 10, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_CENTER, "Position segmented selects Center even in Kindle mode")
local orig_rect_ck = fake_bb.paintRect
local kindle_center_rules = 0
fake_bb.paintRect = function(_, _, _, w, h)
    if w == ed.inner_w and h >= 1 and h <= 8 then kindle_center_rules = kindle_center_rules + 1 end
end
ed:paintTo(fake_bb, 0, 0)
fake_bb.paintRect = orig_rect_ck
T.check(kindle_center_rules >= 2, "Kindle Center preview draws both top and bottom rules (" .. kindle_center_rules .. ")")
tapBoxAt(ed, ed.pad + 4 * seg5_w + 10, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_BOTTOM, "Position segmented selects Bottom even in Kindle mode")
tapBoxAt(ed, ed.pad + seg5_w + 10, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE, "Position segmented selects Screen edge")
tapBoxAt(ed, ed.pad + 10, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE, "Near word stays disabled in Kindle mode")

-- Switch back to Classic to test Near word / Screen edge / Fixed card height
tapBoxAt(ed, ed.pad + 10, style_y)
T.check(plugin:getPopupStyle() == C.POPUP_STYLE_CLASSIC, "switched back to Classic")
tapBoxAt(ed, ed.pad + 20, pos_y)
T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_NEAR_WORD, "Position segmented selects Near word")
local fix_x = ed.pad + math.floor(ed.inner_w / 2) + 20
local function hasWidgetText(editor, expected)
    for _i, w in ipairs(editor._widgets) do
        if w.text == expected then return true end
    end
    return false
end
T.check(hasWidgetText(ed, "Max card height (auto-fit)"), "stepper shows Max card height (auto-fit) when Fixed card height is OFF")
local prev_ratio = plugin:getCardHeightRatio()
plugin:setCardHeightRatio(1.00)
ed:rebuild()
local rect_count_auto, rect_count_fixed = 0, 0
local orig_paint_rect = fake_bb.paintRect
fake_bb.paintRect = function() rect_count_auto = rect_count_auto + 1 end
ed:paintTo(fake_bb, 0, 0)
tapBoxAt(ed, fix_x, min_y)
T.check(plugin:isCardHeightFixed() == true, "Fixed card height checkbox enables fixed height")
T.check(hasWidgetText(ed, "Card height"), "stepper shows Card height when Fixed card height is ON")
fake_bb.paintRect = function() rect_count_fixed = rect_count_fixed + 1 end
ed:paintTo(fake_bb, 0, 0)
fake_bb.paintRect = orig_paint_rect
T.check(rect_count_auto > rect_count_fixed + 10,
    "auto-fit wireframe draws dashed max-height outline (" .. rect_count_auto .. " > " .. rect_count_fixed .. ")")
plugin:setCardHeightRatio(prev_ratio)
tapBoxAt(ed, fix_x, min_y)
T.check(plugin:isCardHeightFixed() == false, "Fixed card height checkbox disables fixed height")

-- Appearance menu row 7/8 dynamic label + refresh + SpinWidget title/info
local app_menu_auto = plugin:genAppearanceMenu()
T.check(app_menu_auto[7].text_func():find("Max card height:", 1, true) ~= nil
    and app_menu_auto[7].text_func():find("(auto-fit)", 1, true) ~= nil,
    "Appearance row 7 shows Max card height (auto-fit) when Fixed card height is OFF")
T.check(app_menu_auto[8].keep_menu_open == true,
    "Appearance Fixed card height keeps menu open to refresh row 7 label")
shown_widgets = {}
plugin:showCardHeightDialog(fake_tm)
T.check(shown_widgets[1].title_text == "Max card height"
    and shown_widgets[1].info_text:find("Short definitions shrink", 1, true) ~= nil,
    "SpinWidget uses Max card height title and auto-fit info when Fixed card height is OFF")
local tm_before_fix = tm_updates
app_menu_auto[8].callback(fake_tm)
T.check(plugin:isCardHeightFixed() == true and tm_updates == tm_before_fix + 1,
    "toggling Fixed card height refreshes TouchMenu items")
T.check(fake_tm.item_table[7].text_func():find("Card height:", 1, true) == 1,
    "Appearance row 7 switches to Card height: %1 % of screen when Fixed card height is ON")
shown_widgets = {}
plugin:showCardHeightDialog(fake_tm)
T.check(shown_widgets[1].title_text == "Card height",
    "SpinWidget switches back to Card height title when Fixed card height is ON")
plugin:setCardHeightFixed(false)
ed:rebuild()

-- Card transition animations checkbox (directly below Minimal mode / Fixed card height)
local anim_y = min_y + ed.toggle_h
T.check(plugin:areAnimationsEnabled() == true, "animations start enabled by default")
tapBoxAt(ed, ed.pad + 20, anim_y)
T.check(plugin:areAnimationsEnabled() == false, "Card transition animations checkbox disables animations")
tapBoxAt(ed, ed.pad + 20, anim_y)
T.check(plugin:areAnimationsEnabled() == true, "Card transition animations checkbox re-enables animations")
tapBoxAt(ed, ed.pad + 20, anim_y)
T.check(plugin:areAnimationsEnabled() == false, "animations stay false before Done flush")

-- Bidirectional sync: changing setting externally reflects on rebuild
plugin:setAnimationsEnabled(true)
ed:rebuild()
tapBoxAt(ed, ed.pad + 20, anim_y)
T.check(plugin:areAnimationsEnabled() == false, "external animation change reflects after rebuild")
local anim_box_y = ed.pad + ed.header_h + 6 + ed.preview_h + 6 + ed.seg_h + 6 + ed.seg_h + ed.hint_h + 4 + ed.toggle_h
local anim_hit = nil
for _i, hb in ipairs(ed._hit_boxes) do
    if hb.y == anim_box_y then anim_hit = hb end
end
T.check(anim_hit ~= nil, "Card transition animations hit-box exists directly after Fixed card height")

-- Cascade breadcrumbs checkbox (side-by-side with Card transition animations on row 2, zero extra height)
local bc_x = ed.pad + math.floor(ed.inner_w / 2) + 20
T.check(plugin:isBreadcrumbsEnabled() == true, "cascade breadcrumbs start enabled by default")
tapBoxAt(ed, bc_x, anim_y)
T.check(plugin:isBreadcrumbsEnabled() == false, "Cascade breadcrumbs checkbox disables breadcrumbs")
tapBoxAt(ed, bc_x, anim_y)
T.check(plugin:isBreadcrumbsEnabled() == true, "Cascade breadcrumbs checkbox re-enables breadcrumbs")

-- Steppers: Card height, Font size, Border thickness, Border darkness
local step_top = ed.pad + ed.header_h + 6 + ed.preview_h + 6 + ed.seg_h + 6 + ed.seg_h + ed.hint_h + 4 + 2 * ed.toggle_h + 4
local inc_x = ed.pad + ed.inner_w - 20
local dec_x = ed.pad + ed.inner_w - 44 - 4 - 78 - 4 - 22
local val_x = ed.pad + ed.inner_w - 44 - 4 - 39

local h_before = math.floor(plugin:getCardHeightRatio() * 100 + 0.5)
tapBoxAt(ed, inc_x, step_top + 12)
T.check(math.floor(plugin:getCardHeightRatio() * 100 + 0.5) == h_before + 5, "Card height + steps by 5%")

local fs_before = plugin:getPopupFontSize()
tapBoxAt(ed, inc_x, step_top + ed.row_h + 12)
T.check(plugin:getPopupFontSize() > fs_before, "Font size + advances to next POPUP_FONT_SIZES step")

local bt_before = plugin:getPopupBorderThickness()
tapBoxAt(ed, inc_x, step_top + 2 * ed.row_h + 12)
T.check(plugin:getPopupBorderThickness() == bt_before + 1, "Border thickness + increments by 1 px")

tapBoxAt(ed, dec_x, step_top + 3 * ed.row_h + 12)
T.check(math.abs(plugin:getPopupBorderDarkness() - 0.9) < 0.001, "Border darkness - steps cleanly to 0.9")

-- Tapping value opens SpinWidget dialog
shown_widgets = {}
tapBoxAt(ed, val_x, step_top + 12)
T.check(#shown_widgets == 1 and shown_widgets[1]._is_spin == true, "tapping Card height value opens SpinWidget")

-- Kindle bar rows stay visible (disabled in COLOR_GRAY) in Classic mode (zero empty gap)
local top_bar_label_fg, top_bar_hits = nil, 0
local top_bar_y = step_top + 5 * ed.row_h
for _i, w in ipairs(ed._widgets) do
    if w.text == "Top bar height" then top_bar_label_fg = w.fgcolor; break end
end
for _i, b in ipairs(ed._hit_boxes) do
    if b.y == top_bar_y then top_bar_hits = top_bar_hits + 1 end
end
T.check(top_bar_label_fg and top_bar_label_fg.color8 == bb_mod.COLOR_GRAY.color8 and top_bar_hits == 0,
    "Top bar height row stays visible in COLOR_GRAY and non-clickable in Classic mode")

-- Corners segmented row (Style / Rounded / Square) right after Border darkness
do
    local corners_y = step_top + 4 * ed.row_h + 4
    local ctrl_w = math.min(math.floor(ed.inner_w * 0.62), 310)
    local ctrl_x = ed.pad + ed.inner_w - ctrl_w
    local cell_w = math.floor(ctrl_w / 3)

    local function captureCardFrameRadius(editor)
        local captured = nil
        local orig_border = fake_bb.paintBorder
        fake_bb.paintBorder = function(_, _, _, w, _, _, _, r)
            -- Card frame in preview is narrower than ed.inner_w (outer preview box)
            -- and wider than buttons (ctrl_w <= 310); in Kobo/Classic card_w >= 500
            if w > ctrl_w and w < ed.inner_w then
                captured = r
            end
        end
        editor:paintTo(fake_bb, 0, 0)
        fake_bb.paintBorder = orig_border
        return captured
    end

    local function captureOuterFrameRadius(editor)
        local captured = nil
        local orig_border = fake_bb.paintBorder
        fake_bb.paintBorder = function(_, _, _, w, h, _, _, r)
            if w == editor.W and h == editor.H then
                captured = r
            end
        end
        editor:paintTo(fake_bb, 0, 0)
        fake_bb.paintBorder = orig_border
        return captured
    end

    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_DEFAULT, "Popup corners defaults to style default")
    plugin:setPopupStyle(C.POPUP_STYLE_KOBO_COMPACT)
    ed:rebuild()
    T.check(captureCardFrameRadius(ed) == 0 and captureOuterFrameRadius(ed) == 0,
        "Kobo Compact preview and outer appearance modal have square corners on Style default")

    -- Tap "Rounded" segment: outer corners grow 0 -> CARD_RADIUS so rebuild dirties "all"
    local dirty_targets = {}
    local orig_sd = package.loaded["ui/uimanager"].setDirty
    package.loaded["ui/uimanager"].setDirty = function(_, target, ...)
        dirty_targets[#dirty_targets + 1] = target
        return orig_sd(_, target, ...)
    end
    tapBoxAt(ed, ctrl_x + cell_w + 10, corners_y + 10)
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_ROUNDED, "Corners segmented selects Rounded")
    local r_kobo_rounded = captureCardFrameRadius(ed)
    T.check(r_kobo_rounded and r_kobo_rounded > 0 and captureOuterFrameRadius(ed) == C.CARD_RADIUS,
        "Kobo Compact preview and outer appearance modal render rounded corners when Rounded is selected")
    T.check(dirty_targets[#dirty_targets] == "all",
        "growing outer modal corners from square to rounded calls UIManager:setDirty('all', ...) to clear corner ghosts")

    -- Switch to Classic and tap "Square" (shrinking radius keeps scoped setDirty(ed, ...))
    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    ed:rebuild()
    T.check(captureCardFrameRadius(ed) > 0 and captureOuterFrameRadius(ed) == C.CARD_RADIUS,
        "Classic preview and outer modal render rounded corners when Rounded is selected")
    dirty_targets = {}
    tapBoxAt(ed, ctrl_x + 2 * cell_w + 10, corners_y + 10)
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_SQUARE, "Corners segmented selects Square")
    T.check(captureCardFrameRadius(ed) == 0 and captureOuterFrameRadius(ed) == 0,
        "Classic preview and outer modal render square corners when Square is selected")
    T.check(dirty_targets[#dirty_targets] == ed,
        "shrinking outer modal corners to square keeps scoped UIManager:setDirty(self, ...)")
    package.loaded["ui/uimanager"].setDirty = orig_sd

    -- Tap "Style" (default) restores Classic rounded
    tapBoxAt(ed, ctrl_x + 10, corners_y + 10)
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_DEFAULT, "Corners segmented restores Style default")
    T.check(captureCardFrameRadius(ed) > 0, "Classic preview restores rounded corners on Style default")

    -- Kindle disables Corners row while preserving saved Rounded preference
    plugin:setPopupCorners(C.POPUP_CORNERS_ROUNDED)
    plugin:setPopupStyle(C.POPUP_STYLE_KINDLE)
    ed:rebuild()
    local corners_hits = 0
    for _i, hb in ipairs(ed._hit_boxes) do
        if hb.y == corners_y then corners_hits = corners_hits + 1 end
    end
    T.check(corners_hits == 0, "Corners segmented row is non-clickable in Kindle mode")
    tapBoxAt(ed, ctrl_x + 2 * cell_w + 10, corners_y + 10)
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_ROUNDED,
        "Kindle mode preserves saved Rounded corner preference untouched")

    -- Appearance TouchMenu entry reflects mode & disables in Kindle
    local km = plugin:genAppearanceMenu()
    local corners_item = nil
    for _i, it in ipairs(km) do
        if type(it.text_func) == "function" and it.text_func():find("Popup corners:", 1, true) then
            corners_item = it
            break
        end
    end
    T.check(corners_item ~= nil and corners_item.enabled_func() == false
        and corners_item.text_func() == "Popup corners: Square (Kindle)",
        "Appearance TouchMenu disables Popup corners and labels Square (Kindle) in Kindle mode")
    plugin:setPopupStyle(C.POPUP_STYLE_KOBO_COMPACT)
    T.check(corners_item.enabled_func() == true
        and corners_item.text_func() == "Popup corners: Rounded",
        "Appearance TouchMenu enables Popup corners and shows Rounded in Kobo Compact")
    corners_item.sub_item_table[1].callback()
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_DEFAULT
        and corners_item.text_func() == "Popup corners: Style default",
        "Appearance TouchMenu radio restores Style default")

    -- Invalid saved value falls back safely to default
    store[C.SETTING_POPUP_CORNERS] = "bogus"
    T.check(plugin:getPopupCorners() == C.POPUP_CORNERS_DEFAULT, "Invalid saved corner mode falls back to default")
    plugin:setPopupCorners(C.POPUP_CORNERS_DEFAULT)
    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    ed:rebuild()
end

-- Footer Buttons & Icons… flushes, closes Customize appearance, and opens ButtonBarEditor
local footer_y = ed.H - ed.pad - ed.footer_h + 10
flush_calls = 0
opened_buttons_editor = 0
tapBoxAt(ed, ed.pad + 20, footer_y)
T.check(ed._closed == true and flush_calls == 1 and opened_buttons_editor == 1,
    "footer Buttons & Icons… flushes, closes editor, and opens ButtonBarEditor")

-- Reopen editor to test Done button close & widget cleanup
ed = plugin:showPopupAppearanceEditor(fake_tm)
local ft_before = freed_text
flush_calls = 0
tm_updates = 0
ed:onClose()
T.check(flush_calls == 1 and tm_updates == 1 and freed_text > ft_before,
    "closing PopupAppearanceEditor flushes once, refreshes menu, and frees widgets")

-- 3. Preview font opens ButtonBarEditor in font_only mode with live lexicon sample & safe fallback
plugin:setFontFamilyOverride("BrokenFont")
shown_widgets = {}
font_calls = {}
local fpop = plugin:showFontPickerPopup(fake_tm)
T.check(fpop.font_only == true and fpop.current_tab == "font", "showFontPickerPopup uses font_only mode")
fake_bb.texts = {}
fpop:paintTo(fake_bb, 0, 0)
local saw_lexicon_fb = false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "lexicon" and t.face and t.face.name == "cfont" then
        saw_lexicon_fb = true
    end
end
T.check(saw_lexicon_fb, "broken font safely falls back to cfont in live 'lexicon' sample banner")

plugin:setFontFamilyOverride("GoodFont")
fpop:rebuild()
fake_bb.texts = {}
fpop:paintTo(fake_bb, 0, 0)
local saw_good_face = false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "lexicon" and t.face and t.face.name == "/fonts/GoodFont.ttf" then
        saw_good_face = true
    end
end
T.check(saw_good_face, "valid font renders live 'lexicon' sample using font file path")
fpop:onClose()

-- 4. Full preview matrix audit: 4 styles x 5 positions x 6 heights x fixed ON/OFF
--    x minimal ON/OFF x border thickness (0/2/10) x darkness (0.0/1.0)
--    x font size (12/20/44) x Kindle bar bounds (24/26, 40/46, 90/96).
--    Checks screen bounds, zero text/bar/border overlap, Kindle rule placement,
--    top clearance at >=85%, and exact height proportions (no 0.32..0.94 clamp).
do
    local matrix_ed = plugin:showPopupAppearanceEditor(fake_tm)
    local px = matrix_ed.pad
    local py = matrix_ed.pad + matrix_ed.header_h + 6
    local pw = matrix_ed.inner_w
    local ph = matrix_ed.preview_h
    local preview_styles = {
        C.POPUP_STYLE_CLASSIC,
        C.POPUP_STYLE_KOBO,
        C.POPUP_STYLE_KOBO_COMPACT,
        C.POPUP_STYLE_KINDLE,
    }
    local preview_positions = {
        C.POPUP_POSITION_NEAR_WORD,
        C.POPUP_POSITION_SCREEN_EDGE,
        C.POPUP_POSITION_TOP,
        C.POPUP_POSITION_CENTER,
        C.POPUP_POSITION_BOTTOM,
    }
    local preview_heights = { 0.20, 0.30, 0.50, 0.80, 0.85, 1.00 }
    local orig_rect = fake_bb.paintRect
    local orig_rrect = fake_bb.paintRoundedRect
    local orig_border = fake_bb.paintBorder
    local m_ok, m_total = 0, 0

    for _, style_id in ipairs(preview_styles) do
        local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
        local exp_card_w = pw - 2 * (is_kindle and 0 or (style_id == C.POPUP_STYLE_CLASSIC and 16 or 10))
        local heights_by_pos = {}
        for _, pos_mode in ipairs(preview_positions) do
            heights_by_pos[pos_mode] = {}
            for _, ratio in ipairs(preview_heights) do
                for _, fixed_h in ipairs({ false, true }) do
                    for _, minimal in ipairs({ false, true }) do
                        local border_list = (ratio == 0.20 or ratio == 1.00) and { 0, 2, 10 } or { 2 }
                        local font_list = (ratio == 0.20 or ratio == 1.00) and { 12, 20, 44 } or { 20 }
                        for _, bt in ipairs(border_list) do
                            local dark = (bt == 10) and 0.0 or 1.0
                            for _, fpt in ipairs(font_list) do
                                m_total = m_total + 1
                                plugin:setPopupStyle(style_id)
                                plugin:setPopupPositionMode(pos_mode)
                                plugin:setCardHeightRatio(ratio)
                                plugin:setCardHeightFixed(fixed_h)
                                plugin:setMinimalModeEnabled(minimal)
                                plugin:setPopupBorderThickness(bt)
                                plugin:setPopupBorderDarkness(dark)
                                plugin:setPopupFontSize(fpt)
                                plugin:setKindleTopBarHeight((fpt == 44) and 90 or ((fpt == 12) and 24 or 40))
                                plugin:setKindleBottomBarHeight((fpt == 44) and 96 or ((fpt == 12) and 26 or 46))
                                matrix_ed:rebuild()

                                local rects, card_rect = {}, nil
                                local white_val = bb_mod.COLOR_WHITE.color8
                                local border_val = math.floor((1 - dark) * 255 + 0.5)
                                local ox, oy = matrix_ed.ox, matrix_ed.oy
                                fake_bb.texts = {}
                                local function captureRect(x, y, w, h, c)
                                    local r = { x = x - ox, y = y - oy, w = w, h = h, c = c and c.color8 }
                                    table.insert(rects, r)
                                    if r.w == exp_card_w and r.c == white_val
                                        and r.y >= py and r.y + r.h <= py + ph then
                                        card_rect = r
                                    end
                                end
                                fake_bb.paintRect = function(_, x, y, w, h, c)
                                    captureRect(x, y, w, h, c)
                                end
                                fake_bb.paintRoundedRect = function(_, x, y, w, h, c, _r)
                                    captureRect(x, y, w, h, c)
                                end
                                fake_bb.paintBorder = function() end
                                matrix_ed:paintTo(fake_bb, 0, 0)

                                local ok_card = card_rect ~= nil
                                    and card_rect.x >= px and card_rect.x + card_rect.w <= px + pw
                                    and card_rect.y >= py and card_rect.y + card_rect.h <= py + ph
                                local ok_top_clr = true
                                if ok_card and pos_mode == C.POPUP_POSITION_TOP and ratio >= C.CARD_FULLSCREEN_CLOSE_RATIO then
                                    ok_top_clr = (card_rect.y >= py + 5)
                                end
                                local ok_overlap = true
                                local top_bar_end, bot_bar_start
                                local draw_t = math.max(0, math.min(8, bt))
                                if is_kindle and not minimal and ok_card then
                                    local lg_val = bb_mod.COLOR_GRAY_E.color8
                                    for _, r in ipairs(rects) do
                                        if r.w == exp_card_w and r.c == lg_val and r.y >= card_rect.y and r.y + r.h <= card_rect.y + card_rect.h then
                                            if r.y <= card_rect.y + draw_t + 1 then
                                                top_bar_end = r.y + r.h
                                            else
                                                bot_bar_start = r.y
                                            end
                                        end
                                    end
                                    -- Verify Kindle top/center border rules never overlap the bottom bar.
                                    if draw_t > 0 and bot_bar_start then
                                        for _, r in ipairs(rects) do
                                            if r.w == exp_card_w and r.h == draw_t and r.c == border_val then
                                                if r.y >= card_rect.y and r.y < bot_bar_start + (card_rect.y + card_rect.h - bot_bar_start) then
                                                    local hits_bot_bar = (r.y < card_rect.y + card_rect.h - draw_t)
                                                        and (r.y + r.h > bot_bar_start)
                                                    if hits_bot_bar then
                                                        ok_overlap = false
                                                    end
                                                end
                                            end
                                        end
                                    end
                                    for _, t in ipairs(fake_bb.texts) do
                                        if t.text == "lexicon" or t.text == "n. words of a language" then
                                            local ty = t.y - oy
                                            if top_bar_end and ty < top_bar_end then ok_overlap = false end
                                            if bot_bar_start and ty + 16 > bot_bar_start then ok_overlap = false end
                                        end
                                    end
                                end
                                if fixed_h and not minimal and bt == 2 and fpt == 20 and ok_card then
                                    heights_by_pos[pos_mode][ratio] = card_rect.h
                                end
                                if ok_card and ok_top_clr and ok_overlap then
                                    m_ok = m_ok + 1
                                else
                                    T.check(false, string.format(
                                        "preview FAIL %s %s %.0f%% fix=%s min=%s bt=%d f=%d: card=%s top_clr=%s overlap=%s",
                                        style_id, pos_mode, ratio * 100, tostring(fixed_h), tostring(minimal),
                                        bt, fpt, tostring(ok_card), tostring(ok_top_clr), tostring(ok_overlap)))
                                end
                            end
                        end
                    end
                end
            end
            local hs = heights_by_pos[pos_mode]
            if hs[0.50] and hs[0.80] and hs[0.85] and hs[1.00] then
                T.check(hs[0.50] < hs[0.80] and hs[0.80] < hs[0.85] and hs[0.85] < hs[1.00],
                    string.format("preview %s %s heights increase strictly (%.0f<%.0f<%.0f<%.0f)",
                        style_id, pos_mode, hs[0.50], hs[0.80], hs[0.85], hs[1.00]))
                local expected_100 = ph - 5 - (is_kindle and 0 or math.max(1, math.floor(ph * 0.012 + 0.5)))
                T.check(hs[1.00] == expected_100,
                    string.format("preview %s %s 100%% fills safe viewport (%d == %d)",
                        style_id, pos_mode, hs[1.00], expected_100))
            end
        end
    end

    fake_bb.paintRect = orig_rect
    fake_bb.paintRoundedRect = orig_rrect
    fake_bb.paintBorder = orig_border
    matrix_ed:onClose()
    T.check(m_ok == m_total, string.format("PopupAppearanceEditor matrix passed %d/%d combinations", m_ok, m_total))
end

-- 5. Centralized 3-band position availability (<=50%, 55%-80%, >=85%),
--    Fixed ON/OFF parity, hints, TouchMenu compact suffixes, and wireframe sync
do
    local AppearanceSettings = dofile(T.plugin .. "/modules/appearance_settings.lua")
    local all_pos_modes = {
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

    -- Same 3-band rule for both Fixed card height OFF and ON:
    --   <= 0.50: all 5 enabled (Near word non-Kindle only)
    --   0.55..0.80 (>0.50 and <0.85): Near word disabled, other 4 enabled
    --   >= 0.85: all 5 disabled
    for _, style_id in ipairs(all_styles) do
        local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
        for _, ratio in ipairs({ 0.20, 0.50, 0.55, 0.80, 0.85, 0.90, 0.95, 1.00 }) do
            local exp_movable = (ratio < C.POSITION_LOCK_CARD_RATIO)
            local exp_near = (not is_kindle) and (ratio <= C.NEAR_WORD_MAX_CARD_RATIO)
            for _, fixed_h in ipairs({ false, true }) do
                local avail = AppearanceSettings.getPositionAvailability(ratio, fixed_h, style_id)
                T.check(avail[C.POPUP_POSITION_NEAR_WORD] == exp_near
                    and avail[C.POPUP_POSITION_SCREEN_EDGE] == exp_movable
                    and avail[C.POPUP_POSITION_TOP] == exp_movable
                    and avail[C.POPUP_POSITION_CENTER] == exp_movable
                    and avail[C.POPUP_POSITION_BOTTOM] == exp_movable,
                    string.format("availability %s %.0f%% fix=%s (near=%s movable=%s)",
                        style_id, ratio * 100, tostring(fixed_h), tostring(exp_near), tostring(exp_movable)))
            end
        end
    end

    -- Hint text across all 4 states
    T.check(AppearanceSettings.getPositionHint(0.50, C.POPUP_STYLE_CLASSIC) == nil,
        "Classic 50% has no disabled-position hint")
    T.check(AppearanceSettings.getPositionHint(0.50, C.POPUP_STYLE_KINDLE)
        == "Near word is not available in Kindle style",
        "Kindle 50% explains Near word is unavailable in Kindle style")
    T.check(AppearanceSettings.getPositionHint(0.55, C.POPUP_STYLE_CLASSIC)
        == "Near word: card height up to 50 %",
        "Classic 55% explains Near word cap at 50 %")
    T.check(AppearanceSettings.getPositionHint(0.85, C.POPUP_STYLE_CLASSIC)
        == "Position has no effect from 85 % card height",
        "Classic 85% explains position lock from 85 %")
    T.check(AppearanceSettings.getPositionHint(0.95, C.POPUP_STYLE_KINDLE)
        == "Position has no effect from 85 % card height",
        "Kindle 95% explains position lock from 85 %")

    -- Edge-case guards: nil/out-of-range ratio
    local avail_nil = AppearanceSettings.getPositionAvailability(nil, false, nil)
    T.check(avail_nil[C.POPUP_POSITION_NEAR_WORD] == true and avail_nil[C.POPUP_POSITION_BOTTOM] == true,
        "getPositionAvailability handles nil ratio/style safely")

    -- Consistent fallback to screen_edge whenever saved mode is unavailable,
    -- while preserving the saved preference in G_reader_settings (Fixed ON & OFF)
    for _, fixed_h in ipairs({ false, true }) do
        plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
        plugin:setCardHeightFixed(fixed_h)

        plugin:setPopupPositionMode(C.POPUP_POSITION_NEAR_WORD)
        plugin:setCardHeightRatio(0.55)
        T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE
            and store[C.SETTING_POPUP_POSITION_MODE] == C.POPUP_POSITION_NEAR_WORD,
            "Classic 55% fix=" .. tostring(fixed_h) .. " falls back near_word -> screen_edge without mutating store")
        plugin:setCardHeightRatio(0.50)
        T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_NEAR_WORD,
            "lowering to 50% fix=" .. tostring(fixed_h) .. " restores saved near_word")

        for _, pinned in ipairs({ C.POPUP_POSITION_TOP, C.POPUP_POSITION_CENTER, C.POPUP_POSITION_BOTTOM }) do
            plugin:setPopupPositionMode(pinned)
            plugin:setCardHeightRatio(0.80)
            T.check(plugin:getPopupPositionMode() == pinned,
                "Classic 80% fix=" .. tostring(fixed_h) .. " honors " .. pinned)
            plugin:setCardHeightRatio(0.85)
            T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE
                and store[C.SETTING_POPUP_POSITION_MODE] == pinned,
                "Classic 85% fix=" .. tostring(fixed_h) .. " falls back " .. pinned .. " -> screen_edge preserving store")
            plugin:setCardHeightRatio(0.95)
            T.check(plugin:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE,
                "Classic 95% fix=" .. tostring(fixed_h) .. " falls back " .. pinned .. " -> screen_edge")
            plugin:setCardHeightRatio(0.80)
            T.check(plugin:getPopupPositionMode() == pinned,
                "lowering to 80% fix=" .. tostring(fixed_h) .. " restores saved " .. pinned)
        end
    end

    -- Live sync between PopupAppearanceEditor segment hit-boxes/colors/hints
    -- and TouchMenu enabled_func + compact text_func suffixes
    local avail_menu = plugin:genAppearanceMenu()
    local pos_sub = avail_menu[6].sub_item_table
    local avail_ed = plugin:showPopupAppearanceEditor(fake_tm)
    local seg_pos_y = avail_ed.pad + avail_ed.header_h + 6 + avail_ed.preview_h + 6 + avail_ed.seg_h + 6
    local function countPosHits(editor)
        local n = 0
        for _, hb in ipairs(editor._hit_boxes) do
            if hb.y == seg_pos_y then n = n + 1 end
        end
        return n
    end
    local function posLabelColors(editor)
        local colors = {}
        local names = { "Near word", "Screen edge", "Top", "Center", "Bottom" }
        for _, w in ipairs(editor._widgets) do
            for i, name in ipairs(names) do
                if w.text == name then colors[i] = w.fgcolor end
            end
        end
        return colors
    end

    local sync_cases = {
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.50, fixed = false, exp_hits = 5, exp_suffix = nil },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.50, fixed = true,  exp_hits = 5, exp_suffix = nil },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.55, fixed = false, exp_hits = 4, exp_suffix = "(≤ 50 %)" },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.80, fixed = true,  exp_hits = 4, exp_suffix = "(≤ 50 %)" },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.85, fixed = false, exp_hits = 0, exp_suffix = "(< 85 %)" },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 0.90, fixed = true,  exp_hits = 0, exp_suffix = "(< 85 %)" },
        { style = C.POPUP_STYLE_CLASSIC, ratio = 1.00, fixed = false, exp_hits = 0, exp_suffix = "(< 85 %)" },
        { style = C.POPUP_STYLE_KINDLE,  ratio = 0.50, fixed = false, exp_hits = 4, exp_suffix = "(Kindle)" },
        { style = C.POPUP_STYLE_KINDLE,  ratio = 0.80, fixed = true,  exp_hits = 4, exp_suffix = "(Kindle)" },
        { style = C.POPUP_STYLE_KINDLE,  ratio = 0.85, fixed = false, exp_hits = 0, exp_suffix = "(< 85 %)" },
    }
    plugin:setPopupPositionMode(C.POPUP_POSITION_TOP)
    for _, sc in ipairs(sync_cases) do
        plugin:setPopupStyle(sc.style)
        plugin:setCardHeightRatio(sc.ratio)
        plugin:setCardHeightFixed(sc.fixed)
        avail_ed:rebuild()
        local expected = AppearanceSettings.getPositionAvailability(sc.ratio, sc.fixed, sc.style)
        local eff_mode = plugin:getPopupPositionMode()
        local hits = countPosHits(avail_ed)
        local colors = posLabelColors(avail_ed)
        local menu_ok = true
        local suffix_ok = true
        local colors_ok = true
        for i, mode in ipairs(all_pos_modes) do
            if pos_sub[i].enabled_func() ~= expected[mode] then
                menu_ok = false
            end
            local label_txt = pos_sub[i].text_func()
            if expected[mode] then
                if label_txt:find("%(< 85 %%%)") or label_txt:find("%(≤ 50 %%%)") or label_txt:find("%(Kindle%)") then
                    suffix_ok = false
                end
            elseif sc.exp_suffix and not label_txt:find(sc.exp_suffix, 1, true) then
                suffix_ok = false
            end
            local is_selected = (eff_mode == mode)
            if is_selected then
                if not (colors[i] and colors[i].color8 == bb_mod.COLOR_WHITE.color8) then
                    colors_ok = false
                end
            else
                local is_dim = colors[i] and colors[i].color8 == bb_mod.COLOR_GRAY.color8
                if is_dim == expected[mode] then
                    colors_ok = false
                end
            end
        end
        local expected_hint = AppearanceSettings.getPositionHint(sc.ratio, sc.style)
        local hint_ok = (expected_hint == nil)
        if expected_hint then
            for _, w in ipairs(avail_ed._widgets) do
                if w.text == expected_hint then hint_ok = true end
            end
        end
        T.check(hits == sc.exp_hits and menu_ok and suffix_ok and colors_ok and hint_ok,
            string.format("sync %s %.0f%% fix=%s: hits=%d(exp %d) menu=%s suffix=%s colors=%s hint=%s",
                sc.style, sc.ratio * 100, tostring(sc.fixed), hits, sc.exp_hits,
                tostring(menu_ok), tostring(suffix_ok), tostring(colors_ok), tostring(hint_ok)))
    end

    -- Tapping Screen edge while highlighted as Near word fallback actually saves screen_edge
    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    plugin:setPopupPositionMode(C.POPUP_POSITION_NEAR_WORD)
    plugin:setCardHeightRatio(0.60)
    plugin:setCardHeightFixed(false)
    avail_ed:rebuild()
    local s5w = math.floor(avail_ed.inner_w / 5)
    tapBoxAt(avail_ed, avail_ed.pad + s5w + 10, seg_pos_y + 10)
    T.check(store[C.SETTING_POPUP_POSITION_MODE] == C.POPUP_POSITION_SCREEN_EDGE,
        "tapping Screen edge while active as Near word fallback persists screen_edge")

    -- Wireframe word marker: drawn for Near word (<=50%) and Screen edge (55%-80%),
    -- omitted for Top/Center/Bottom and omitted when locked (>=85%)
    local function countWordMarks(editor)
        local n = 0
        local orig_rr = fake_bb.paintRoundedRect
        fake_bb.paintRoundedRect = function(_, _, _, w, h, c)
            if w == 46 and h == 8 and c and c.color8 == bb_mod.COLOR_BLACK.color8 then
                n = n + 1
            end
        end
        editor:paintTo(fake_bb, 0, 0)
        fake_bb.paintRoundedRect = orig_rr
        return n
    end
    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    plugin:setCardHeightFixed(true)
    plugin:setPopupPositionMode(C.POPUP_POSITION_NEAR_WORD)
    plugin:setCardHeightRatio(0.45)
    avail_ed:rebuild()
    T.check(countWordMarks(avail_ed) == 1, "wireframe draws word marker for Near word at 45%")
    plugin:setPopupPositionMode(C.POPUP_POSITION_SCREEN_EDGE)
    plugin:setCardHeightRatio(0.75)
    avail_ed:rebuild()
    T.check(countWordMarks(avail_ed) == 1, "wireframe draws word marker for Screen edge at 75%")
    plugin:setCardHeightRatio(0.85)
    avail_ed:rebuild()
    T.check(countWordMarks(avail_ed) == 0, "wireframe hides word marker at 85% when positions are locked")
    plugin:setPopupPositionMode(C.POPUP_POSITION_TOP)
    plugin:setCardHeightRatio(0.45)
    avail_ed:rebuild()
    T.check(countWordMarks(avail_ed) == 0, "wireframe hides word marker for Top")

    -- Tapping dimmed segments at 85% / 100% does not mutate saved position
    plugin:setPopupStyle(C.POPUP_STYLE_CLASSIC)
    plugin:setPopupPositionMode(C.POPUP_POSITION_CENTER)
    plugin:setCardHeightRatio(0.85)
    plugin:setCardHeightFixed(false)
    avail_ed:rebuild()
    tapBoxAt(avail_ed, avail_ed.pad + 10, seg_pos_y + 10)
    tapBoxAt(avail_ed, avail_ed.pad + 4 * s5w + 10, seg_pos_y + 10)
    T.check(store[C.SETTING_POPUP_POSITION_MODE] == C.POPUP_POSITION_CENTER,
        "tapping dimmed position segments at 85% auto-fit leaves saved mode unchanged")

    avail_ed:onClose()
end

T.finish("test_step3_appearance")
