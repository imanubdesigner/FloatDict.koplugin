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
local min_y = style_y + ed.seg_h + 6 + ed.seg_h + 4 + 10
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
local anim_box_y = ed.pad + ed.header_h + 6 + ed.preview_h + 6 + ed.seg_h + 6 + ed.seg_h + 4 + ed.toggle_h
local anim_hit = nil
for _i, hb in ipairs(ed._hit_boxes) do
    if hb.y == anim_box_y then anim_hit = hb end
end
T.check(anim_hit ~= nil, "Card transition animations hit-box exists directly after Fixed card height")

-- Steppers: Card height, Font size, Border thickness, Border darkness
local step_top = ed.pad + ed.header_h + 6 + ed.preview_h + 6 + ed.seg_h + 6 + ed.seg_h + 4 + 2 * ed.toggle_h + 4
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
local top_bar_y = step_top + 4 * ed.row_h
for _i, w in ipairs(ed._widgets) do
    if w.text == "Top bar height" then top_bar_label_fg = w.fgcolor; break end
end
for _i, b in ipairs(ed._hit_boxes) do
    if b.y == top_bar_y then top_bar_hits = top_bar_hits + 1 end
end
T.check(top_bar_label_fg and top_bar_label_fg.color8 == bb_mod.COLOR_GRAY.color8 and top_bar_hits == 0,
    "Top bar height row stays visible in COLOR_GRAY and non-clickable in Classic mode")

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

T.finish("test_step3_appearance")
