--[[--
Tests for modules/highlight_styles.lua and modules/highlight_style_picker.lua:
  - backward-compatible loading of saved thickness & darkness settings
  - positional style_id resolution across live language changes
  - 1-level genMergedHighlightStylesMenu() (picker row + global items)
  - HighlightStylePicker flow: tap tile selects without closing, draft
    Thickness/Darkness steppers clamp cleanly with no float drift, Cancel
    discards drafts, Use style commits and flushes once, Set default button
    and tile long-press both update highlight_drawing_style immediately
  - SpinWidget (no InputDialog) for Thickness & Darkness
  - 600x800 layout bounds, pagination stability, swipe, and widget cleanup
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

-- Minimal KOReader runtime stubs needed by highlight_styles + highlight_style_picker
local store = {
    floatingdictionary_fancy_highlight_thickness = {
        grid = 5,
        wavy_underline = 3,
    },
    floatingdictionary_underline_darkness = {
        grid = 0.4,
        wavy_underline = 0.7,
    },
    highlight_drawing_style = "lighten",
}
local flush_calls = 0
G_reader_settings = {
    readSetting = function(_, k) return store[k] end,
    saveSetting = function(_, k, v) store[k] = v end,
    flush = function() flush_calls = flush_calls + 1 end,
}

local ffi = require("ffi")
local StrictColor8 = ffi.metatype("struct { uint8_t color8; }", {
    __eq = function(a, b)
        -- Mirrors ffi/blitbuffer.lua:601 where comparing a Color cdata against nil crashes.
        return a.color8 == b.color8
    end,
})
local StrictColorRGB32 = ffi.metatype("struct { uint8_t r, g, b, a; }", {
    __eq = function(a, b)
        return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a
    end,
})

local bb_mod = package.loaded["ffi/blitbuffer"] or require("ffi/blitbuffer")
bb_mod.COLOR_WHITE = StrictColor8(255)

package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n)
            return tostring(args[tonumber(n)] or "")
        end))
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
        if o.init then
            o:init()
        end
        return o
    end,
}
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

local shown_widgets = {}
local closed_widgets = {}
local dirty_calls = {}
local UIManager = {
    show = function(_, w) table.insert(shown_widgets, w) end,
    close = function(_, w)
        table.insert(closed_widgets, w)
        if w and w.onCloseWidget then
            w:onCloseWidget()
        end
    end,
    setDirty = function(_, w, mode)
        table.insert(dirty_calls, { widget = w, mode = mode })
    end,
}
package.loaded["ui/uimanager"] = UIManager

local Event = { new = function(_, name, args) return { name = name, args = args } end }
package.loaded["ui/event"] = Event

local Size = require("ui/size")
Size.line = { thin = 1, medium = 2, thick = 3 }
Size.padding = { button = 4, default = 8 }
Size.border = { thin = 1 }

package.loaded["ui/widget/spinwidget"] = {
    new = function(_, spec)
        spec._is_spin = true
        return spec
    end,
}
package.loaded["ui/widget/notification"] = {
    new = function(_, spec)
        spec._is_notification = true
        return spec
    end,
}
package.loaded["ui/widget/inputdialog"] = {
    new = function() error("InputDialog must not be used for Thickness") end,
}

local Geom = {}
function Geom:new(o)
    o = o or {}
    o.x = o.x or 0
    o.y = o.y or 0
    o.w = o.w or 0
    o.h = o.h or 0
    setmetatable(o, { __index = self })
    return o
end
function Geom:notIntersectWith(other)
    return self.x < other.x or self.x >= other.x + other.w
        or self.y < other.y or self.y >= other.y + other.h
end
package.loaded["ui/geometry"] = Geom

package.loaded["ui/gesturerange"] = {
    new = function(_, o) return o end,
}

local valid_font_names = {
    cfont = true,
    tfont = true,
    smallinfofont = true,
    ["noto/NotoSerif-Regular.ttf"] = true,
}
local font_calls = {}
local missing_serif = false
package.loaded["ui/font"] = {
    getFace = function(_, name, size)
        table.insert(font_calls, { name = name, size = size })
        if not valid_font_names[name] then
            error("invalid KOReader font name: " .. tostring(name))
        end
        if missing_serif and name == "noto/NotoSerif-Regular.ttf" then
            return nil
        end
        return { name = name, size = size }
    end,
}

local widgets_freed = 0
local TextWidget = {}
function TextWidget:new(o)
    o = o or {}
    o.freed = false
    setmetatable(o, { __index = self })
    return o
end
function TextWidget:getSize()
    return { w = math.max(10, #(self.text or "") * 6), h = 16 }
end
function TextWidget:paintTo(bb, x, y)
    if bb and bb.texts then
        table.insert(bb.texts, { text = self.text, x = x, y = y, fg = self.fgcolor })
    end
end
function TextWidget:free()
    if not self.freed then
        self.freed = true
        widgets_freed = widgets_freed + 1
    end
end
package.loaded["ui/widget/textwidget"] = TextWidget

local device = require("device")
device.isTouchDevice = function() return true end
device.hasKeys = function() return true end
device.input = { group = { Back = "Back" } }

-- Registered stock 4 + 15 fancy styles, with ReaderView stub
local registered_styles = {
    { "Lighten", "lighten" },
    { "Underline", "underscore" },
    { "Strikethrough", "strikeout" },
    { "Invert", "invert" },
}
local ReaderHighlight = {
    getHighlightStyles = function() return registered_styles end,
}
package.loaded["apps/reader/modules/readerhighlight"] = ReaderHighlight
package.loaded["apps/reader/modules/readerview"] = {
    drawHighlightRect = function() end,
}

local HighlightStyles = dofile(T.plugin .. "/modules/highlight_styles.lua")
package.loaded["floatingdictionary.modules/highlight_styles"] = HighlightStyles

local plugin = {}
HighlightStyles.attach(plugin)

-- Build fake ReaderHighlight with translated labels (simulates plugin lang != KOReader lang)
local active_drawer = "lighten"
local selection_color_calls = 0
local events_fired = {}
local fake_dialog = { name = "reader_dialog" }
local native_sub_items = {}
for idx, st in ipairs(registered_styles) do
    local style_id = st[2]
    local translated_label = "TR_" .. style_id
    table.insert(native_sub_items, {
        text_func = function()
            if store.highlight_drawing_style == style_id then
                return translated_label .. "   ★"
            end
            return translated_label
        end,
        checked_func = function() return active_drawer == style_id end,
        radio = true,
        callback = function()
            active_drawer = style_id
            selection_color_calls = selection_color_calls + 1
        end,
        hold_callback = function(tm)
            store.highlight_drawing_style = style_id
            if tm and tm.updateItems then
                tm:updateItems()
            end
        end,
    })
end
table.insert(native_sub_items, { text = "Highlight color: gray" })
table.insert(native_sub_items, { text = "Gray highlight opacity: 0.2" })
table.insert(native_sub_items, { text = "Highlight line height: 100 %" })
table.insert(native_sub_items, { text = "Note marker: none" })
table.insert(native_sub_items, {
    text = "Apply current style and color to all highlights",
    callback = function()
        UIManager:show({
            ok_callback = function() end,
        })
    end,
})
table.insert(native_sub_items, { text = "Write highlights into PDF: off" })

local fake_highlight = {
    view = { highlight = { saved_drawer = active_drawer, saved_color = "gray" } },
    _fallback_drawer = "lighten",
    dialog = fake_dialog,
    ui = {
        annotation = { annotations = { { drawer = "lighten" } } },
        handleEvent = function(_, ev) table.insert(events_fired, ev) end,
    },
    setSelectionColor = function()
        selection_color_calls = selection_color_calls + 1
    end,
    addToMainMenu = function(_, menu_items)
        menu_items.highlight_options = {
            text = "Highlights",
            sub_item_table = native_sub_items,
        }
    end,
}
-- Keep fake_highlight.view.highlight.saved_drawer synced when callbacks update active_drawer
for _idx, item in ipairs(native_sub_items) do
    if item.radio then
        local orig_cb = item.callback
        item.callback = function()
            orig_cb()
            fake_highlight.view.highlight.saved_drawer = active_drawer
        end
    end
end

plugin.ui = { highlight = fake_highlight }
plugin:patchHighlightMenu()
local captured_menu = {}
fake_highlight:addToMainMenu(captured_menu)
T.check(captured_menu.highlight_options == nil, "native Highlights menu absorbed")

-- 1. Backward compatibility: previously saved thickness/darkness preserved
T.check(plugin:getLineThickness("grid") == 5, "saved thickness for grid loaded")
T.check(plugin:getLineThickness("wavy_underline") == 3, "saved thickness for wavy_underline loaded")
T.check(plugin:getLineThickness("plain_underline") == 2, "unsaved thickness falls back to default")
T.check(math.abs(plugin:getLineDarkness("grid") - 0.4) < 0.001, "saved darkness for grid loaded")
T.check(math.abs(plugin:getLineDarkness("wavy_underline") - 0.7) < 0.001, "saved darkness for wavy_underline loaded")
T.check(math.abs(plugin:getLineDarkness("plain_underline") - 1.0) < 0.001, "unsaved darkness defaults to 1.0")

-- 2. Positional matching works even when labels are translated
local entries = plugin:collectHighlightStyleEntries()
T.check(#entries == 19, "all 19 styles collected (4 native + 15 fancy)")
local grid_entry, solid_entry, lighten_entry
for _idx, e in ipairs(entries) do
    if e.id == "grid" then grid_entry = e end
    if e.id == "solid_light" then solid_entry = e end
    if e.id == "lighten" then lighten_entry = e end
end
T.check(grid_entry ~= nil and grid_entry.adjustable == true, "grid resolved positionally despite TR_ label")
T.check(solid_entry ~= nil and solid_entry.adjustable == false and solid_entry.fixed_kind == "solid", "solid_light marked fixed solid")
T.check(lighten_entry ~= nil and lighten_entry.adjustable == false and lighten_entry.fixed_kind == "native", "lighten marked fixed native")
T.check(type(grid_entry.hold_callback) == "function", "hold_callback preserved on fancy styles")

-- 3. 1-level menu: picker row + global items (no radio rows, hidden prefixes removed)
local menu = plugin:genMergedHighlightStylesMenu()
T.check(#menu == 3, "menu has 1 picker row + Apply to all + PDF write-in (got " .. #menu .. ")")
T.check(menu[1].text_func() == "Highlight style: TR_lighten", "row 1 shows active style name")
T.check(menu[2].text == "Apply current style and color to all highlights", "Apply to all placed right after picker row")
T.check(menu[3].text == "Write highlights into PDF: off", "PDF write-in preserved")

-- Apply to all still fires AnnotationsModified after ConfirmBox ok_callback
shown_widgets = {}
menu[2].callback()
T.check(#shown_widgets == 1 and type(shown_widgets[1].ok_callback) == "function", "Apply to all showed ConfirmBox")
shown_widgets[1].ok_callback()
T.check(#events_fired == 1 and events_fired[1].name == "AnnotationsModified", "Apply to all fires AnnotationsModified")

-- 4. drawCustomShape override does not mutate saved LINE_THICKNESS/LINE_DARKNESS
local rects = {}
local fake_bb = {
    paintRect = function(_, x, y, w, h, c) table.insert(rects, { x = x, y = y, w = w, h = h, c = c }) end,
    paintRectRGB32 = function(_, x, y, w, h, c) table.insert(rects, { x = x, y = y, w = w, h = h, c = c }) end,
    paintRoundedRect = function(_, x, y, w, h, c) table.insert(rects, { x = x, y = y, w = w, h = h, c = c }) end,
    paintRoundedRectRGB32 = function(_, x, y, w, h, c) table.insert(rects, { x = x, y = y, w = w, h = h, c = c }) end,
    multiplyRectRGB = function(_, x, y, w, h, c) table.insert(rects, { x = x, y = y, w = w, h = h, c = c }) end,
    paintBorder = function() end,
    darkenRect = function() end,
    texts = {},
}
HighlightStyles.drawCustomShape(fake_bb, true, 0, 0, 40, 20, "plain_underline", StrictColor8(153), 9, 0.2)
T.check(#rects > 0 and rects[1].h == 9, "preview override renders requested thickness")
T.check(rects[1].c.color8 == math.floor((1 - 0.2) * 255 + 0.5), "preview override renders requested darkness")
-- Second draw hits PREVIEW_COLOR_CACHE with StrictColor8 (must not trigger __eq against nil)
HighlightStyles.drawCustomShape(fake_bb, true, 0, 0, 40, 20, "plain_underline", StrictColor8(153), 9, 0.2)
T.check(#rects == 2, "cached preview Color8 redraws without __eq(color, nil) crash")
T.check(plugin:getLineThickness("plain_underline") == 2, "override does not mutate saved thickness")
T.check(math.abs(plugin:getLineDarkness("plain_underline") - 1.0) < 0.001, "override does not mutate saved darkness")

-- 5. Helper to find hitbox by tapping inside picker
local function tapBox(picker, pred)
    for _idx, b in ipairs(picker._hit_boxes) do
        if pred(b) then
            local ges = { pos = Geom:new({ x = picker.ox + b.x + 1, y = picker.oy + b.y + 1 }) }
            picker:onTap(nil, ges)
            return true
        end
    end
    return false
end

local function makePicker(tm)
    shown_widgets = {}
    closed_widgets = {}
    dirty_calls = {}
    flush_calls = 0
    return plugin:showHighlightStylePicker(tm)
end

-- 5a. Layout bounds at 600x800, paint smoke check, and Cancel discards drafts
local tm_updates = 0
local fake_tm = { updateItems = function() tm_updates = tm_updates + 1 end }
font_calls = {}
local picker = makePicker(fake_tm)
T.check(#font_calls > 0, "picker requested valid KOReader font aliases")
T.check(picker.f_title ~= nil and picker.f_body ~= nil and picker.f_small ~= nil, "UI font faces resolved non-nil")
T.check(picker.f_sample_sm ~= nil and picker.f_sample_lg ~= nil, "sample font faces resolved non-nil")
T.check(picker.H <= math.floor(800 * 0.90), "picker fits within 90% of 800dp height")
T.check(picker.tile_h >= 44, "tile touch target >= 44dp")
T.check(picker.stepper_row_h >= 44, "stepper touch target >= 44dp")
T.check(picker.footer_h >= 44, "footer button touch target >= 44dp")
local h_page1 = picker.H
picker:paintTo(fake_bb, 0, 0)
T.check(#fake_bb.texts > 0, "picker paints visible text widgets")

if picker.show_pager then
    picker:onSwipe(nil, { pos = Geom:new({ x = picker.ox + 20, y = picker.oy + 20 }), direction = "west" })
    T.check(picker.page == 2, "west swipe advances to page 2")
    T.check(picker.H == h_page1, "card height stays constant across pages")
    picker:onSwipe(nil, { pos = Geom:new({ x = picker.ox + 20, y = picker.oy + 20 }), direction = "east" })
    T.check(picker.page == 1, "east swipe returns to page 1")
end

-- Select grid (does NOT close, does NOT mutate saved_drawer)
picker:selectStyle("grid")
T.check(picker._closed ~= true, "selecting tile keeps picker open")
T.check(active_drawer == "lighten", "selecting tile does not mutate saved_drawer yet")
picker:adjustThickness(3)
picker:adjustDarkness(-0.1)
T.check(picker.draft_thickness.grid == 8, "stepper increased draft thickness to 8")
T.check(picker.draft_darkness.grid == 0.3, "stepper decreased draft darkness cleanly to 0.3 (no float drift)")
picker:adjustThickness(100)
T.check(picker.draft_thickness.grid == 20, "thickness clamped at 20")
picker:adjustDarkness(-10)
T.check(picker.draft_darkness.grid == 0.0, "darkness clamped at 0.0")

-- Tap outside card -> Cancel, discard drafts, zero flush
local freed_before = widgets_freed
picker:onTap(nil, { pos = Geom:new({ x = 0, y = 0 }) })
T.check(picker._closed == true, "tap outside closes picker")
T.check(widgets_freed > freed_before, "onCloseWidget freed TextWidgets")
T.check(active_drawer == "lighten", "Cancel preserves original saved_drawer")
T.check(plugin:getLineThickness("grid") == 5, "Cancel discards draft thickness")
T.check(math.abs(plugin:getLineDarkness("grid") - 0.4) < 0.001, "Cancel discards draft darkness")
T.check(flush_calls == 0, "Cancel never flushes settings")

-- 5b. Set default via button & via long-press on tile (writes immediately + flush)
picker = makePicker(fake_tm)
picker:selectStyle("grid")
local def_btn_hit = tapBox(picker, function(b)
    return b.y > picker.header_h + picker.grid_h + (picker.show_pager and picker.pager_h or 0)
        and b.x > picker.W / 2 and b.h == picker.inspector_preview_h
end)
T.check(def_btn_hit, "Set default button hit-box found")
T.check(store.highlight_drawing_style == "grid", "Set default button updated highlight_drawing_style")
T.check(active_drawer == "lighten", "Set default does not change current book saved_drawer")
T.check(flush_calls == 1, "Set default flushed immediately")
T.check(picker.default_style == "grid", "picker star badge moved to grid")

-- Long-press tile -> sets default immediately
picker:setPage(1)
flush_calls = 0
local held = false
for _idx, b in ipairs(picker._hit_boxes) do
    if b.on_hold then
        picker:onHold(nil, { pos = Geom:new({ x = picker.ox + b.x + 1, y = picker.oy + b.y + 1 }) })
        held = true
        break
    end
end
T.check(held, "tile long-press handler invoked")
T.check(store.highlight_drawing_style == entries[1].id, "tile long-press updated highlight_drawing_style")
T.check(flush_calls == 1, "tile long-press flushed immediately")

-- 5c. SpinWidget fallback for Thickness (no InputDialog) & Use style commits once
picker = makePicker(fake_tm)
picker:selectStyle("grid")
picker:adjustThickness(2) -- draft 5 -> 7
picker:adjustDarkness(0.1) -- draft 0.4 -> 0.5
shown_widgets = {}
plugin:showFancyHighlightThicknessDialog("grid", "Grid", nil, function(v)
    picker:setDraftThickness("grid", v)
end, picker.draft_thickness.grid)
T.check(#shown_widgets == 1 and shown_widgets[1]._is_spin == true, "Thickness opens SpinWidget (not InputDialog)")
T.check(shown_widgets[1].value == 7, "Thickness SpinWidget opens at current draft value")
shown_widgets[1].callback({ value = 9 })
T.check(picker.draft_thickness.grid == 9 and plugin:getLineThickness("grid") == 5, "SpinWidget updates draft only inside picker")

flush_calls = 0
dirty_calls = {}
tm_updates = 0
picker:confirmApply()
T.check(active_drawer == "grid", "Use style applied selected style callback")
T.check(plugin:getLineThickness("grid") == 9, "Use style saved draft thickness")
T.check(math.abs(plugin:getLineDarkness("grid") - 0.5) < 0.001, "Use style saved draft darkness")
T.check(flush_calls == 1, "Use style flushed settings exactly once")
T.check(tm_updates == 1, "Use style refreshed touchmenu")
local dialog_dirty = false
for _idx, d in ipairs(dirty_calls) do
    if d.widget == fake_dialog then dialog_dirty = true end
end
T.check(dialog_dirty, "Use style marked reader dialog dirty")
T.check(menu[1].text_func() == "Highlight style: TR_grid", "menu row updates live to newly applied style")

-- 5d. Standalone SpinWidget methods still persist immediately when called directly
flush_calls = 0
shown_widgets = {}
plugin:showFancyHighlightThicknessDialog("wavy_underline", "Wavy underline", fake_tm)
shown_widgets[1].callback({ value = 6 })
T.check(plugin:getLineThickness("wavy_underline") == 6 and flush_calls == 1, "standalone thickness SpinWidget saves and flushes")

flush_calls = 0
shown_widgets = {}
plugin:showLineDarknessDialog("wavy_underline", "Wavy underline", fake_tm)
shown_widgets[1].callback({ value = 0.2 })
T.check(math.abs(plugin:getLineDarkness("wavy_underline") - 0.2) < 0.001 and flush_calls == 1, "standalone darkness SpinWidget saves and flushes")

-- 5e. Fallback when optional serif sample font is missing
missing_serif = true
local fallback_picker = makePicker(fake_tm)
T.check(fallback_picker.f_sample_sm ~= nil and fallback_picker.f_sample_sm.name == "cfont", "missing serif falls back to cfont")
T.check(fallback_picker.f_sample_lg ~= nil and fallback_picker.f_sample_lg.name == "cfont", "missing large serif falls back to cfont")
fallback_picker:onClose()
missing_serif = false

-- 5f. Color screen sample uses FloatDict sage (#91b5a4) and paints with StrictColor8/RGB32 without __eq(color, nil) crash
local orig_is_color = device.screen.isColorScreen
device.screen.isColorScreen = function() return true end
local color_picker = makePicker(fake_tm)
color_picker.sample_color = nil
local sage = color_picker:getSampleFillColor()
T.check(ffi.istype(StrictColorRGB32, sage) and sage.r == 0x91 and sage.g == 0xB5 and sage.b == 0xA4,
    "color screen default sample uses FloatDict sage #91b5a4")
color_picker:paintTo(fake_bb, 0, 0)
color_picker.sample_color = StrictColor8(153)
color_picker:paintTo(fake_bb, 0, 0)
color_picker:onClose()
device.screen.isColorScreen = orig_is_color

T.finish("test_highlight_styles")
