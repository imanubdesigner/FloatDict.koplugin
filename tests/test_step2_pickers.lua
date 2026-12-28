--[[--
Tests for Step 2 (P1):
  - showCardHeightDialog() opens SpinWidget (20..100 %, step 5, hold_step 10)
    instead of InputDialog, persists ratio, flushes, and refreshes Appearance menu
  - ReorderListPopup shared modal with StrictColor8/RGB32, high-contrast disabled
    arrows, in-place setDirty rebuild, pagination/swipe, page following, cleanup,
    and single flush on close
  - Dictionary order menu row opens ReorderListPopup directly with inline ↑/↓
    and Reset to default footer button
  - Small menu buttons menu row opens ReorderListPopup directly with Selected
    (↑/↓/×) + Available (checkbox, SMALL_MENU_MAX_BUTTONS cap, external label tap)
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
    realpath = function(p) return p end,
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
package.loaded["ui/widget/horizontalgroup"] = { new = function(_, o) return o end }
package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) return o end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o end }
package.loaded["fontlist"] = {}
package.loaded["datastorage"] = { getDataDir = function() return "/tmp" end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["ui/widget/inputdialog"] = {
    new = function(_, o)
        o._is_input = true
        o.onShowKeyboard = function() end
        return o
    end,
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

package.loaded["ui/font"] = {
    getFace = function(_, name, size) return { name = name, size = size } end,
}

local freed_text = 0
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o.getSize = function() return { w = math.max(10, #(o.text or "") * 6), h = 16 } end
        o.paintTo = function(self, bb, x, y)
            if bb and bb.texts then table.insert(bb.texts, { text = self.text, x = x, y = y }) end
        end
        o.free = function(self)
            if not self._freed then self._freed = true; freed_text = freed_text + 1 end
        end
        return o
    end,
}

package.loaded["floatingdictionary.modules/button_widgets"] = { PreviewButton = { new = function(_, o) return o end } }
package.loaded["floatingdictionary.modules/overlay_widgets"] = { FloatingDictionaryButtonSettingsPopup = { new = function(_, o) return o end } }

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
dofile(T.plugin .. "/modules/dictionaries.lua").attach(Plugin)
dofile(T.plugin .. "/modules/button_settings.lua").attach(Plugin)

local installed_dicts = {}
for i = 1, 14 do installed_dicts[i] = string.format("Dict %02d", i) end
local ext_actions = {
    { id = "ext:ai", label = "AI Dict", short_label = "AI", kind = "external_button", source_plugin = "AI" },
}
local notifications = {}
local plugin = setmetatable({
    _ext_actions = ext_actions,
    _ext_actions_by_id = { ["ext:ai"] = ext_actions[1] },
    plugin_icon_cache = {},
    getInstalledDictionaryNames = function() return installed_dicts end,
    invalidateInstalledDictionariesCache = function() end,
    getExternalActions = function(self) self._ext_actions = ext_actions; return ext_actions end,
    notify = function(_, msg) table.insert(notifications, msg) end,
    isFastDictEnabled = function() return true end,
}, Plugin)

local fake_bb = {
    paintRect = function() end,
    paintRectRGB32 = function() end,
    paintRoundedRect = function() end,
    paintRoundedRectRGB32 = function() end,
    paintBorder = function() end,
    texts = {},
}

local function tapBoxAt(pop, x, y)
    pop:onTap(nil, { pos = Geom:new({ x = pop.ox + x, y = pop.oy + y }) })
end

-- 1. showCardHeightDialog uses SpinWidget (20..100 %, step 5, hold_step 10)
shown_widgets = {}
flush_calls = 0
local tm_updates = 0
local fake_tm = { item_table = {}, updateItems = function() tm_updates = tm_updates + 1 end }
plugin:showCardHeightDialog(fake_tm)
T.check(#shown_widgets == 1 and shown_widgets[1]._is_spin == true, "showCardHeightDialog opens SpinWidget (not InputDialog)")
local ch_spin = shown_widgets[1]
T.check(ch_spin.value_min == 20 and ch_spin.value_max == 100 and ch_spin.value_step == 5 and ch_spin.value_hold_step == 10,
    "card height SpinWidget uses 20..100 step 5 hold 10")
T.check(ch_spin.unit == "%", "card height SpinWidget displays % unit")
ch_spin.callback({ value = 90 })
T.check(math.abs(plugin:getCardHeightRatio() - 0.90) < 0.001 and flush_calls == 1 and tm_updates == 1,
    "card height SpinWidget persists, flushes, and refreshes menu")
local has_close_icon = false
for _i, item in ipairs(fake_tm.item_table) do
    local t = item.text or (item.text_func and item.text_func()) or ""
    if t:find("Close button icon", 1, true) then has_close_icon = true end
end
T.check(has_close_icon, "Appearance menu refreshed live with Close button icon at 90%")

-- 2. Dictionary order opens ReorderListPopup with inline ↑/↓ + Reset to default
local dict_menu = plugin:genDictionaryMenu()
T.check(type(dict_menu[1].callback) == "function" and dict_menu[1].sub_item_table_func == nil,
    "Dictionary order row opens ReorderListPopup directly")
shown_widgets = {}
closed_widgets = {}
dirty_calls = {}
flush_calls = 0
dict_menu[1].callback(fake_tm)
local dpop = shown_widgets[1]
T.check(dpop ~= nil and dpop.H <= math.floor(800 * 0.88), "Dictionary order popup fits 800dp screen")
local d_pages = math.ceil(#installed_dicts / dpop.per_page)
T.check(d_pages >= 2 and dpop.page == 1, "Dictionary order paginates 14 dicts at 800dp")

-- Disabled ↑ on row 1 uses mid-gray COLOR_GRAY
local first_up_fg = nil
for _i, w in ipairs(dpop._widgets) do
    if w.text == "↑" then first_up_fg = w.fgcolor; break end
end
T.check(first_up_fg and first_up_fg.color8 == bb_mod.COLOR_GRAY.color8, "disabled ↑ in ReorderListPopup uses COLOR_GRAY")

-- Tap ↓ on row 1 swaps Dict 01 and Dict 02 in-place
local dlist_top = dpop.pad + dpop.header_h + 6 + dpop.hint_h + dpop.hint_gap
local closes_before = #closed_widgets
dirty_calls = {}
tapBoxAt(dpop, dpop.pad + dpop.inner_w - 22, dlist_top + 12)
T.check(plugin:getDictionaryOrderSetting()[1] == "Dict 02" and plugin:getDictionaryOrderSetting()[2] == "Dict 01",
    "inline ↓ swaps Dict 01 and Dict 02")
T.check(#closed_widgets == closes_before and #dirty_calls == 1, "Dictionary order reorder repaints in-place")

-- Swipe west to page 2, move first dict on page 2 up -> follows back to page 1
dpop:onSwipe(nil, { pos = Geom:new({ x = dpop.ox + 20, y = dpop.oy + 20 }), direction = "west" })
T.check(dpop.page == 2, "west swipe advances Dictionary order to page 2")
local up_x_p2 = dpop.pad + dpop.inner_w - 2 * 44 + 10
tapBoxAt(dpop, up_x_p2, dlist_top + 12)
T.check(dpop.page == 1, "moving first dict of page 2 up follows it back to page 1")

-- Paint smoke check + Reset to default footer button
dpop:paintTo(fake_bb, 0, 0)
T.check(plugin:hasCustomDictionaryOrder() == true, "custom dictionary order recorded")
local footer_y = dlist_top + dpop.list_h + dpop.pager_h + 12
tapBoxAt(dpop, dpop.pad + 20, footer_y)
T.check(plugin:hasCustomDictionaryOrder() == false, "Reset to default clears custom dictionary order")

local ft_before = freed_text
flush_calls = 0
tm_updates = 0
dpop:onClose()
T.check(flush_calls == 1 and tm_updates == 1 and freed_text > ft_before,
    "closing Dictionary order popup flushes once, refreshes menu, and frees widgets")

-- 3. Small menu buttons opens ReorderListPopup with Selected (↑/↓/×) + Available (checkbox + external label)
local ctx_menu = plugin:genContextMenuSettingsMenu()
T.check(type(ctx_menu[2].callback) == "function" and ctx_menu[2].sub_item_table_func == nil,
    "Small menu buttons row opens ReorderListPopup directly")
shown_widgets = {}
notifications = {}
ctx_menu[2].callback(fake_tm)
local spop = shown_widgets[1]
T.check(spop ~= nil and spop.H <= math.floor(800 * 0.88), "Small menu buttons popup fits 800dp screen")
spop:paintTo(fake_bb, 0, 0)

local srows = spop.get_rows()
local selected_count_before = #plugin:getSmallMenuButtonIds()
T.check(srows[1].kind == "heading" and srows[1].text == string.format("Selected (%d/%d)", selected_count_before, C.SMALL_MENU_MAX_BUTTONS),
    "Small menu popup shows Selected (N/max) heading")

-- FloatDict heading groups all checked items first, followed by unchecked items,
-- with separator_dark on the boundary row. External plugin gets its own heading.
local avail_heading_idx, ext_heading_idx
for i, row in ipairs(srows) do
    if row.kind == "heading" and row.text == "FloatDict" then
        avail_heading_idx = i
    elseif row.kind == "heading" and row.text == "AI" then
        ext_heading_idx = i
    end
end
T.check(avail_heading_idx ~= nil and ext_heading_idx ~= nil and ext_heading_idx > avail_heading_idx,
    "FloatDict heading precedes external plugin heading")
local saw_unchecked = false
local saw_boundary_sep = false
local interleaved = false
for i = avail_heading_idx + 1, #srows do
    local row = srows[i]
    if row.kind == "heading" then break end
    if row.kind == "available" then
        if not row.checked then
            saw_unchecked = true
        elseif saw_unchecked then
            interleaved = true
        end
        if row.separator_dark then
            saw_boundary_sep = true
        end
    end
end
T.check(not interleaved and saw_unchecked and saw_boundary_sep,
    "Available buttons groups checked rows first with dark boundary separator")

-- Disabled ↑ on Selected row 1 and ↓ on last Selected row use COLOR_GRAY
local sel_up_fg, sel_down_fg
for _i, w in ipairs(spop._widgets) do
    if w.text == "↑" and not sel_up_fg then sel_up_fg = w.fgcolor end
    if w.text == "↓" then sel_down_fg = w.fgcolor end
end
T.check(sel_up_fg and sel_up_fg.color8 == bb_mod.COLOR_GRAY.color8
    and sel_down_fg and sel_down_fg.color8 == bb_mod.COLOR_GRAY.color8,
    "disabled ↑ on row 1 and ↓ on last Selected row use COLOR_GRAY")

-- Toggling checkbox or removing via × stays on the current page (no auto-jump)
spop:setPage(2)
local page_before_toggle = spop.page
T.check(page_before_toggle == 2, "Small menu popup switches to page 2")
local p2_avail
for _i, row in ipairs(spop.get_rows()) do
    if row.kind == "available" and not row.checked then p2_avail = row; break end
end
T.check(p2_avail ~= nil, "found unchecked available row to toggle")
p2_avail.on_toggle(spop)
T.check(spop.page == 2, "toggling checkbox in Available buttons stays on page 2")
spop.get_rows()[2].on_remove(spop)
T.check(spop.page == 2, "removing via × in Selected stays on page 2")
spop:setPage(1)

-- Move first selected down via row callback, then remove it via on_remove
srows = spop.get_rows()
local first_sel_row = srows[2]
local second_sel_row = srows[3]
T.check(first_sel_row.kind == "selected" and first_sel_row.show_remove == true,
    "selected rows show inline ↑/↓/× controls")
first_sel_row.on_down(spop)
T.check(plugin:getSmallMenuButtonIds()[1] == second_sel_row.id, "Small menu inline ↓ reorders active buttons")
local rm_id = plugin:getSmallMenuButtonIds()[1]
spop.get_rows()[2].on_remove(spop)
T.check(not plugin:isSmallMenuButtonEnabled(rm_id), "Small menu × removes active button")

-- Fill to max and verify cap notifies cleanly
for _i, row in ipairs(spop.get_rows()) do
    if row.kind == "available" and not row.checked then
        row.on_toggle(spop)
    end
end
T.check(#plugin:getSmallMenuButtonIds() == C.SMALL_MENU_MAX_BUTTONS, "Small menu respects SMALL_MENU_MAX_BUTTONS")
T.check(#notifications > 0, "exceeding SMALL_MENU_MAX_BUTTONS notifies user")

-- External plugin button row keeps tap-to-edit custom text label (InputDialog)
local ext_row = nil
for _i, row in ipairs(spop.get_rows()) do
    if row.id == "ext:ai" and row.kind == "available" then ext_row = row; break end
end
T.check(ext_row ~= nil and type(ext_row.on_tap) == "function", "external small menu row keeps custom label tap handler")
shown_widgets = {}
ext_row.on_tap(spop)
T.check(#shown_widgets == 1 and shown_widgets[1]._is_input == true, "external small menu label opens InputDialog")
spop:onClose()

T.finish("test_step2_pickers")
