--[[--
Tests for modules/picker_ui.lua and modules/button_bar_editor.lua:
  - PickerUI safeGetFace fallback + strict LuaJIT FFI Color8/RGB32 guards
  - Buttons & Icons row 3 opens ButtonBarEditor directly
  - Inline segmented Button display (Icons | Text | Mixed) and Icon set
    (Line | Duotone | Custom) with Text-mode disable & custom folder trigger
  - Live bar preview renders real IconWidgets (via resolveIconFile), scrolls
    with overflow arrows, and shows "No buttons shown" when empty
  - Direct Shown checkbox toggle, inline ↑/↓ reorder skipping Hidden slots,
    page following across boundaries, and in-place setDirty rebuild
  - Mini-inspector ButtonDialog (Shown, Use icon, Icon, Reset icon, Text label,
    Move to position... via SpinWidget)
  - Shared Font tab via showButtonSettingsMenu(), live callback, cleanup,
    and single flush on close
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local ffi = require("ffi")
local StrictColor8 = ffi.metatype("struct { uint8_t color8; }", {
    __eq = function(a, b)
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
        return (fmt:gsub("%%(%d+)", function(n)
            return tostring(args[tonumber(n)] or "")
        end))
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
package.loaded["ui/gesturerange"] = { new = function(_, o) return o end }
package.loaded["ui/widget/horizontalgroup"] = { new = function(_, o) return o end }
package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) return o end }
package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) o.onShowKeyboard = function() end; return o end }

local Size = require("ui/size")
Size.border = { thin = 1 }
Size.line = { thin = 1, medium = 2, thick = 3 }
Size.padding = { button = 4, default = 8 }

local missing_font = false
package.loaded["ui/font"] = {
    getFace = function(_, name, size)
        if name == "Noto Sans" then
            error("invalid font name passed to Font:getFace")
        end
        if missing_font and name == "tfont" then
            return nil
        end
        return { name = name, size = size }
    end,
}

local freed_text = 0
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o.getSize = function() return { w = math.max(10, #(o.text or "") * 6), h = 16 } end
        o.paintTo = function(self, bb, x, y)
            if bb and bb.texts then
                table.insert(bb.texts, { text = self.text, x = x, y = y })
            end
        end
        o.free = function(self)
            if not self._freed then
                self._freed = true
                freed_text = freed_text + 1
            end
        end
        return o
    end,
}

local created_icons = {}
local freed_icons = 0
local fail_icon_file = nil
package.loaded["ui/widget/iconwidget"] = {
    new = function(_, o)
        if fail_icon_file and o.file == fail_icon_file then
            error("corrupt svg")
        end
        table.insert(created_icons, o)
        o.paintTo = function(_, bb, x, y)
            if bb and bb.icons then
                table.insert(bb.icons, { file = o.file, dim = o.dim, x = x, y = y })
            end
        end
        o.free = function(self)
            if not self._freed then
                self._freed = true
                freed_icons = freed_icons + 1
            end
        end
        return o
    end,
}

local resolved_paths = {}
package.loaded["floatingdictionary.modules/button_widgets"] = {
    PreviewButton = { new = function(_, o) return o end },
    resolveIconFile = function(path)
        table.insert(resolved_paths, path)
        return path .. ".resolved"
    end,
}
package.loaded["floatingdictionary.modules/overlay_widgets"] = {
    FloatingDictionaryButtonSettingsPopup = { new = function(_, o) return o end },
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

package.loaded["ui/widget/buttondialog"] = { new = function(_, o) return o end }
package.loaded["ui/widget/spinwidget"] = {
    new = function(_, o)
        o._is_spin = true
        return o
    end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(p, field)
        if p == "/custom/my-icons" then
            if field == "mode" then return "directory" end
            return { mode = "directory" }
        end
        if type(p) == "string" and T.fileExists(p) then
            if field == "mode" then return "file" end
            return { mode = "file" }
        end
        return nil
    end,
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

-- 1. PickerUI helpers & strict FFI color safety
missing_font = true
local fb_face = PickerUI.safeGetFace("tfont", 18, "cfont")
T.check(fb_face and fb_face.name == "cfont", "safeGetFace falls back to cfont when alias returns nil")
missing_font = false

local paints = 0
local fake_bb = {
    paintRect = function() paints = paints + 1 end,
    paintRectRGB32 = function() paints = paints + 1 end,
    paintRoundedRect = function() paints = paints + 1 end,
    paintRoundedRectRGB32 = function() paints = paints + 1 end,
    paintBorder = function() paints = paints + 1 end,
    texts = {},
    icons = {},
}
PickerUI.paintFilledRect(fake_bb, true, 0, 0, 10, 10, StrictColor8(0))
PickerUI.paintRounded(fake_bb, 0, 0, 20, 20, StrictColorRGB32(1, 2, 3, 255), 4)
PickerUI.paintFrame(fake_bb, 0, 0, 20, 20, 1, StrictColor8(0), 4)
PickerUI.paintCheckbox(fake_bb, 0, 0, 20, true, StrictColor8(0), StrictColor8(255), StrictColor8(102))
PickerUI.paintCheckbox(fake_bb, 0, 0, 20, false, StrictColor8(0), StrictColor8(255), StrictColor8(102))
PickerUI.paintRadio(fake_bb, 0, 0, 18, true, StrictColor8(0), StrictColor8(102))
PickerUI.paintRadio(fake_bb, 0, 0, 18, false, StrictColor8(0), StrictColor8(102))
T.check(paints > 10, "PickerUI draws rects, rounded frames, checkbox, and radio with StrictColor8/RGB32")

-- 2. Wire real button_settings.lua onto plugin stub
local ButtonSettings = dofile(T.plugin .. "/modules/button_settings.lua")
local Plugin = {}
Plugin.__index = Plugin
ButtonSettings.attach(Plugin)

local ext_actions = {
    { id = "ext:ai", label = "AI Lookup", short_label = "AI", kind = "external_button", source_plugin = "AI_Dict" },
}
local font_picked = nil
local plugin = setmetatable({
    _ext_actions = ext_actions,
    _ext_actions_by_id = { ["ext:ai"] = ext_actions[1] },
    plugin_icon_cache = {},
    getExternalActions = function(self) self._ext_actions = ext_actions; return ext_actions end,
    isShowExternalButtonsEnabled = function() return store[C.SETTING_SHOW_EXTERNAL_BUTTONS] ~= false end,
    setShowExternalButtonsEnabled = function(_, v) store[C.SETTING_SHOW_EXTERNAL_BUTTONS] = v and true or false end,
    isExternalButtonVisible = function(_, k)
        local m = store.ext_vis or {}
        return m[k] == true
    end,
    setExternalButtonVisible = function(_, k, v)
        store.ext_vis = store.ext_vis or {}
        store.ext_vis[k] = v and true or false
    end,
    getDefaultCustomIconsDir = function() return "/default/floatingdictionary-images" end,
    getPluginIconFile = function(_, action_id) return "/default/floatingdictionary-images/" .. action_id .. ".svg" end,
    getPopupBorderThickness = function() return 1 end,
    getPopupBorderColor = function() return StrictColor8(0) end,
    genFontFamilyMenu = function()
        local out = {}
        for i = 1, 14 do
            local fname = "Font " .. i
            out[i] = {
                text = fname,
                checked_func = function() return font_picked == fname end,
                callback = function() font_picked = fname end,
            }
        end
        return out
    end,
    showCustomIconsFolderChooser = function(self, _, on_confirm)
        self._folder_chooser_opened = true
        if on_confirm then on_confirm("/custom/my-icons") end
    end,
}, Plugin)

-- 3. genButtonsAndIconsMenu keeps 3 rows, row 3 opens ButtonBarEditor directly
local bi_menu = plugin:genButtonsAndIconsMenu()
T.check(#bi_menu == 3, "Buttons & Icons keeps 3 rows")
T.check(type(bi_menu[3].callback) == "function" and bi_menu[3].sub_item_table_func == nil,
    "Dictionary bar buttons row opens ButtonBarEditor directly")

local gear_menu = { title = "Gear menu" }
local floatdict_menu = { title = "Floating Dictionary" }
local tm_updates = 0
local fake_tm = {
    item_table = bi_menu,
    item_table_stack = { gear_menu, floatdict_menu },
    updateItems = function() tm_updates = tm_updates + 1 end,
}
shown_widgets = {}
closed_widgets = {}
dirty_calls = {}
created_icons = {}
resolved_paths = {}
flush_calls = 0

bi_menu[3].callback(fake_tm)
local editor = shown_widgets[1]
T.check(editor ~= nil and editor.show_font_tab == false, "Settings entry opens ButtonBarEditor without Font tab")
T.check(editor.H <= math.floor(800 * 0.90), "ButtonBarEditor fits within 90% of 800dp height")
T.check(editor.row_h >= 44 and editor.footer_h >= 44, "ButtonBarEditor touch targets >= 44dp")
T.check(#created_icons > 0 and #resolved_paths > 0, "ButtonBarEditor renders real SVG IconWidgets via resolveIconFile")

-- Corrupt SVG falls back cleanly to text badge without crashing
fail_icon_file = "/default/floatingdictionary-images/" .. plugin:getVisibleActions()[1].id .. ".svg.resolved"
editor:rebuild()
T.check(not editor._closed, "corrupt SVG icon falls back cleanly without crashing")
fail_icon_file = nil

-- Segmented Button display: Icons -> Text -> Mixed (in-place setDirty, zero close/reopen)
local function tapBoxAt(ed, x, y)
    ed:onTap(nil, { pos = Geom:new({ x = ed.ox + x, y = ed.oy + y }) })
end

local ctx_y = editor.pad + editor.header_h + 6
local disp_y = ctx_y + editor.ctx_bar_h + editor.ctx_bar_gap + 10
local set_y = disp_y + editor.seg_h + 6
local seg_mid_w = math.floor(editor.inner_w / 3)
local closes_before = #closed_widgets
dirty_calls = {}
tapBoxAt(editor, editor.pad + seg_mid_w + 10, disp_y) -- "Text"
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT, "segmented Text sets BUTTON_DISPLAY_TEXT")
T.check(#closed_widgets == closes_before and #dirty_calls == 1, "segmented change repaints in-place without close/reopen")

-- Icon set segmented is disabled in Text mode
tapBoxAt(editor, editor.pad + seg_mid_w + 10, set_y) -- "Duotone" while disabled
T.check(plugin:getIconSet() == C.ICON_SET_LINE, "Icon set segmented ignored while Button display is Text")

-- Switch back to Icons, then tap Custom (triggers folder chooser)
tapBoxAt(editor, editor.pad + 10, disp_y)
T.check(plugin:getButtonDisplay() == C.BUTTON_DISPLAY_ICONS, "segmented Icons restores Icons mode")
tapBoxAt(editor, editor.pad + 2 * seg_mid_w + 10, set_y)
T.check(plugin._folder_chooser_opened == true, "tapping Custom without folder opens folder chooser")
T.check(plugin:getIconSet() == C.ICON_SET_CUSTOM, "folder chooser confirms and activates Custom icon set")

-- Paint smoke check (live preview keeps solid black icons; inactive row dims icon + chevron)
local lighten_calls = 0
fake_bb.lightenRect = function() lighten_calls = lighten_calls + 1 end
fake_bb.texts = {}
fake_bb.icons = {}
local hidden_id = plugin:getVisibleActions()[1].id
plugin:setActionVisible(hidden_id, false)
editor:followAction(hidden_id)
editor:rebuild()
editor:paintTo(fake_bb, 0, 0)
T.check(#fake_bb.icons > 0 and #fake_bb.texts > 0, "ButtonBarEditor paints real SVG icons and text labels")
local preview_y_limit = editor.pad + editor.header_h + 6 + editor.ctx_bar_h + editor.ctx_bar_gap + editor.seg_h + 6 + editor.seg_h + 8 + editor.preview_h
local preview_has_dim = false
for _i, ic in ipairs(fake_bb.icons) do
    if ic.y < preview_y_limit and ic.dim then
        preview_has_dim = true
    end
end
T.check(not preview_has_dim, "top preview strip keeps all icons undimmed (solid black)")
local inactive_chev_fg = nil
for _i, w in ipairs(editor._widgets) do
    if w.text == "›" and w.fgcolor and w.fgcolor.color8 == bb_mod.COLOR_GRAY.color8 then
        inactive_chev_fg = w.fgcolor
        break
    end
end
T.check(inactive_chev_fg and lighten_calls > 0,
    "inactive row attenuates SVG icon via lightenRect and renders chevron in COLOR_GRAY")
plugin:setActionVisible(hidden_id, true)
editor.buttons_page = 1
editor:rebuild()
fake_bb.lightenRect = nil

-- Direct checkbox toggle hides first visible action in 1 tap
local first_vis_before = plugin:getVisibleActions()[1].id
local list_top = editor.pad + editor.header_h + 6 + editor.ctx_bar_h + editor.ctx_bar_gap + editor.seg_h + 6 + editor.seg_h + 8 + editor.preview_h + 8

-- Verify disabled ↑ arrow contrast on row 1 (mid-gray, not faint GRAY_E)
local first_row_up_fg = nil
for _i, w in ipairs(editor._widgets) do
    if w.text == "↑" then
        first_row_up_fg = w.fgcolor
        break
    end
end
T.check(first_row_up_fg and first_row_up_fg.color8 == bb_mod.COLOR_GRAY.color8,
    "disabled ↑ arrow uses higher-contrast COLOR_GRAY on e-ink")

-- Verify non-overlapping checkbox, center inspector (icon + name), ↑, and ↓ hit-boxes on row 1
local row1_boxes = {}
for _i, b in ipairs(editor._hit_boxes) do
    if b.y == list_top and b.h == editor.row_h then
        table.insert(row1_boxes, b)
    end
end
table.sort(row1_boxes, function(a, b) return a.x < b.x end)
T.check(#row1_boxes == 3, "row 1 exposes checkbox, center inspector, and ↓ hit-boxes (↑ disabled)")
T.check(row1_boxes[1].x + row1_boxes[1].w < row1_boxes[2].x
    and row1_boxes[2].x + row1_boxes[2].w < row1_boxes[3].x,
    "checkbox, center inspector, and ↓ hit-boxes are cleanly separated")
shown_widgets = {}
tapBoxAt(editor, row1_boxes[2].x + 8, list_top + 12) -- icon side of center area
T.check(#shown_widgets == 1 and type(shown_widgets[1].buttons) == "table",
    "tapping icon inside center row opens mini-inspector")
shown_widgets = {}
tapBoxAt(editor, row1_boxes[2].x + row1_boxes[2].w - 8, list_top + 12) -- name/chevron side
T.check(#shown_widgets == 1 and type(shown_widgets[1].buttons) == "table",
    "tapping name/chevron inside center row opens mini-inspector")

editor.buttons_page = 1
editor:rebuild()
tapBoxAt(editor, editor.pad + 12, list_top + 12)
T.check(plugin:isActionVisible(first_vis_before) == false, "row checkbox hides button in 1 tap")
T.check(editor.buttons_page == 1, "checkbox hide stays on current page 1 instead of jumping to hidden section")
-- Restore it explicitly and verify page 1 stays selected.
plugin:setActionVisible(first_vis_before, true)
editor:rebuild()
T.check(plugin:isActionVisible(first_vis_before) == true and editor.buttons_page == 1,
    "restoring hidden button returns it to active section on page 1")

-- Tapping checkbox on page 2 also stays on page 2 and refreshes the preview strip immediately.
local prev_page_boxes = editor.per_page
editor.per_page = 3
editor.buttons_page = 2
editor:rebuild()
local saved_p2_vis = {}
for _i, a in ipairs(plugin:getOrderedActions()) do
    saved_p2_vis[a.id] = plugin:isActionVisible(a.id)
end
local vis_count_before_p2 = #plugin:getVisibleActions()
local function countPreviewStripIcons()
    fake_bb.icons = {}
    editor:paintTo(fake_bb, 0, 0)
    local min_y
    for _i, ic in ipairs(fake_bb.icons) do
        if not min_y or ic.y < min_y then min_y = ic.y end
    end
    if not min_y then return 0 end
    local count = 0
    for _i, ic in ipairs(fake_bb.icons) do
        if math.abs(ic.y - min_y) <= 4 then count = count + 1 end
    end
    return count
end
local strip_icons_before = countPreviewStripIcons()
tapBoxAt(editor, editor.pad + 12, list_top + 12)
T.check(editor.buttons_page == 2, "checkbox toggle on page 2 stays on page 2")
T.check(#plugin:getVisibleActions() == vis_count_before_p2 - 1,
    "checkbox toggle immediately updates visible actions driving the top preview strip")
local strip_icons_after = countPreviewStripIcons()
T.check(strip_icons_after == strip_icons_before - 1,
    "top preview strip drops the hidden button immediately after checkbox toggle")
-- Restore exact visibility snapshot for subsequent tests.
for id, vis in pairs(saved_p2_vis) do
    plugin:setActionVisible(id, vis)
end
editor.per_page = prev_page_boxes
editor.buttons_page = 1
editor:rebuild()

-- Inline reorder ↓ shifts first visible action to slot 2
local vis_before_move = plugin:getVisibleActions()
local id1, id2 = vis_before_move[1].id, vis_before_move[2].id
local down_x = editor.pad + editor.inner_w - 22
tapBoxAt(editor, down_x, list_top + 12)
local vis_after_move = plugin:getVisibleActions()
T.check(vis_after_move[1].id == id2 and vis_after_move[2].id == id1, "inline ↓ swaps first two visible buttons")

-- Mini-inspector ButtonDialog + Move to position... via SpinWidget
shown_widgets = {}
local inspector = plugin:openButtonInspector(id1, editor)
T.check(inspector ~= nil and type(inspector.buttons) == "table", "openButtonInspector shows ButtonDialog")
local move_btn
for _i, row in ipairs(inspector.buttons) do
    for _j, btn in ipairs(row) do
        if btn.text == "Move to position..." then move_btn = btn end
    end
end
T.check(move_btn ~= nil, "mini-inspector exposes Move to position...")
shown_widgets = {}
move_btn.callback()
T.check(#shown_widgets == 1 and shown_widgets[1]._is_spin == true, "Move to position... opens SpinWidget")
shown_widgets[1].callback({ value = 1 })
T.check(plugin:getVisibleActions()[1].id == id1, "SpinWidget Move to position... moves button back to slot 1")

-- Preview strip shows empty state when all actions are hidden
local saved_vis = {}
for _i, a in ipairs(plugin:getVisibleActions()) do
    saved_vis[#saved_vis + 1] = a.id
    plugin:setActionVisible(a.id, false)
end
editor:rebuild()
fake_bb.texts = {}
editor:paintTo(fake_bb, 0, 0)
local saw_empty = false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "No buttons shown" then saw_empty = true end
end
T.check(saw_empty, "live preview strip shows 'No buttons shown' when all buttons hidden")
for _i, id in ipairs(saved_vis) do plugin:setActionVisible(id, true) end

-- Closing flushes once, frees widgets, and refreshes touchmenu
local ft_before, fi_before = freed_text, freed_icons
flush_calls = 0
tm_updates = 0
editor:onClose()
T.check(flush_calls == 1, "closing ButtonBarEditor flushes settings once")
T.check(tm_updates == 1, "closing ButtonBarEditor refreshes current touchmenu")
T.check(#fake_tm.item_table_stack == 2
    and fake_tm.item_table_stack[1] == gear_menu
    and fake_tm.item_table_stack[2] == floatdict_menu
    and fake_tm.item_table ~= nil and fake_tm.item_table ~= bi_menu
    and fake_tm.item_table[3].text == "Dictionary bar buttons",
    "closing ButtonBarEditor updates item_table without overwriting item_table_stack parent")
T.check(freed_text > ft_before and freed_icons > fi_before, "onCloseWidget frees TextWidgets and IconWidgets")

-- 4. Card gear button entry point includes Font tab with live callback
local card_refreshes = 0
shown_widgets = {}
local gear_editor = plugin:showButtonSettingsMenu(function() card_refreshes = card_refreshes + 1 end)
T.check(gear_editor.show_font_tab == true, "showButtonSettingsMenu enables Font tab")
local tab_y = gear_editor.pad + gear_editor.header_h + 6 + 10
tapBoxAt(gear_editor, gear_editor.pad + math.floor(gear_editor.inner_w * 0.75), tab_y)
T.check(gear_editor.current_tab == "font", "tapping Font tab switches to Font view")
local font_y = gear_editor.pad + gear_editor.header_h + 6 + gear_editor.tab_h + gear_editor.tab_gap + gear_editor.preview_h + 8 + 10
tapBoxAt(gear_editor, gear_editor.pad + 30, font_y)
T.check(font_picked == "Font 1" and card_refreshes == 1, "selecting font updates setting and refreshes card live")
fake_bb.texts = {}
gear_editor:paintTo(fake_bb, 0, 0)
local saw_font_sample = false
for _i, t in ipairs(fake_bb.texts) do
    if t.text == "lexicon" then saw_font_sample = true end
end
T.check(saw_font_sample, "Font tab renders live 'lexicon' sample banner")
gear_editor:onClose()

-- 5. Partitioned list groups active 1..N before hidden rows without mutating saved order
do
    local saved_order_before = {}
    for i, id in ipairs(plugin:getActionOrderSetting()) do
        saved_order_before[i] = id
    end
    local saved_vis_before = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do
        saved_vis_before[a.id] = plugin:isActionVisible(a.id)
    end

    -- Interleave hidden and active items in the persisted order:
    -- pos 1: active, pos 2: hidden, pos 3: active, pos 4: hidden, pos 5: active, rest: hidden
    local all_ids = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do
        all_ids[#all_ids + 1] = a.id
    end
    local active_set = {
        [all_ids[1]] = true,
        [all_ids[3]] = true,
        [all_ids[5]] = true,
    }
    for _i, id in ipairs(all_ids) do
        plugin:setActionVisible(id, active_set[id] == true)
    end
    local persisted_before = {}
    for i, id in ipairs(plugin:getActionOrderSetting()) do
        persisted_before[i] = id
    end

    shown_widgets = {}
    local part_editor = plugin:showButtonBarEditor(nil)
    part_editor.buttons_page = 1
    part_editor:rebuild()
    fake_bb.texts = {}
    part_editor:paintTo(fake_bb, 0, 0)

    -- Collect numbered labels ("1. ...", "2. ...", "3. ...") rendered on page 1.
    local numbered_rows = {}
    for _i, t in ipairs(fake_bb.texts) do
        local num = type(t.text) == "string" and t.text:match("^(%d+)%. ")
        if num then
            numbered_rows[#numbered_rows + 1] = { n = tonumber(num), text = t.text, y = t.y }
        end
    end
    table.sort(numbered_rows, function(a, b) return a.y < b.y end)
    T.check(#numbered_rows == 3
        and numbered_rows[1].n == 1
        and numbered_rows[2].n == 2
        and numbered_rows[3].n == 3,
        "partitioned editor renders active buttons 1, 2, 3 contiguously at the top")
    T.check(numbered_rows[2].y - numbered_rows[1].y == part_editor.row_h
        and numbered_rows[3].y - numbered_rows[2].y == part_editor.row_h,
        "active rows 1..3 have zero hidden rows interleaved between them")

    -- Derive list_top directly from row 1's checkbox hit-box (narrow left column).
    local list_top
    for _i, hb in ipairs(part_editor._hit_boxes) do
        if hb.x == part_editor.pad and hb.w < 100 and hb.h == part_editor.row_h then
            if not list_top or hb.y < list_top then
                list_top = hb.y
            end
        end
    end
    T.check(list_top ~= nil, "found list_top from row 1 checkbox hit-box")

    -- Group boundary draws a darker divider under the last active row (row 3).
    local BB = package.loaded["ffi/blitbuffer"]
    local prev_paint_rect = fake_bb.paintRect
    local row_dividers = {}
    fake_bb.paintRect = function(_, x, y, w, h, color)
        if w == part_editor.inner_w and h <= 2 then
            row_dividers[#row_dividers + 1] = { y = y, is_dark = (color == (BB.COLOR_DARK_GRAY or BB.COLOR_BLACK)) }
        end
        if prev_paint_rect then prev_paint_rect(fake_bb, x, y, w, h, color) end
    end
    part_editor:paintTo(fake_bb, 0, 0)
    fake_bb.paintRect = prev_paint_rect
    -- row_dividers[1] is the header separator; rows 1..3 start at index 2.
    T.check(#row_dividers >= 5
        and not row_dividers[2].is_dark
        and not row_dividers[3].is_dark
        and row_dividers[4].is_dark
        and not row_dividers[5].is_dark,
        "darker separator line marks boundary between active and hidden groups")

    -- Tapping ↓ on active row 1 swaps it with active row 2 while leaving hidden slots untouched.
    local down_x = part_editor.pad + part_editor.inner_w - 10
    tapBoxAt(part_editor, down_x, list_top + 10)
    local vis_now = plugin:getVisibleActions()
    T.check(vis_now[1].id == all_ids[3] and vis_now[2].id == all_ids[1],
        "moving active row 1 down swaps directly with adjacent active row 2")
    -- Reordering active rows leaves persisted hidden slots untouched.
    local persisted_after = plugin:getActionOrderSetting()
    T.check(persisted_after[2] == persisted_before[2] and persisted_after[4] == persisted_before[4],
        "reordering active rows leaves persisted hidden slots untouched")

    -- Hold ↓ on active row 1 jumps directly to last active slot (index 3);
    -- hold ↑ on active row 3 jumps directly back to first active slot (index 1).
    local function holdBoxAt(ed, x, y)
        ed:onHold(nil, { pos = Geom:new({ x = ed.ox + x, y = ed.oy + y }) })
    end
    holdBoxAt(part_editor, down_x, list_top + 10)
    vis_now = plugin:getVisibleActions()
    T.check(vis_now[1].id == all_ids[1] and vis_now[2].id == all_ids[5] and vis_now[3].id == all_ids[3],
        "holding ↓ on active row 1 jumps directly to last active slot")
    local up_x = part_editor.pad + part_editor.inner_w - 44 - 10
    holdBoxAt(part_editor, up_x, list_top + 2 * part_editor.row_h + 10)
    vis_now = plugin:getVisibleActions()
    T.check(vis_now[1].id == all_ids[3] and vis_now[2].id == all_ids[1] and vis_now[3].id == all_ids[5],
        "holding ↑ on last active row jumps directly to first active slot")
    persisted_after = plugin:getActionOrderSetting()
    T.check(persisted_after[2] == persisted_before[2] and persisted_after[4] == persisted_before[4],
        "hold reorder leaves persisted hidden slots untouched")

    -- With 2 rows per page, holding ↓ on row 1 follows it to page 2.
    part_editor.per_page = 2
    part_editor.buttons_page = 1
    part_editor:rebuild()
    holdBoxAt(part_editor, down_x, list_top + 10)
    T.check(part_editor.buttons_page == 2,
        "holding ↓ to last active slot updates pagination via followAction")

    -- followAction tracks a hidden item to the tail page of the partitioned list.
    part_editor.per_page = 3
    part_editor:followAction(all_ids[2])
    T.check(part_editor.buttons_page >= 2,
        "followAction jumps to hidden section page after partitioning")

    -- Restore original visibility and order.
    plugin:setActionOrderSetting(saved_order_before)
    for id, vis in pairs(saved_vis_before) do
        plugin:setActionVisible(id, vis)
    end
    part_editor:onClose()
end

-- 6. Pin Close right toggle: pinned Close omits row number/arrows and renders
--    separated on the right of the preview strip; unpinned enters 1..N inline.
do
    local saved_order = {}
    for i, id in ipairs(plugin:getActionOrderSetting()) do saved_order[i] = id end
    local saved_vis = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do saved_vis[a.id] = plugin:isActionVisible(a.id) end

    T.check(plugin:isPinCloseRightEnabled() == true, "pin_close_right defaults to true")

    local test_order = { C.ACTION_HIGHLIGHT, C.ACTION_CLOSE_POPUP, C.ACTION_WIKIPEDIA }
    for _i, a in ipairs(plugin:getOrderedActions()) do
        plugin:setActionVisible(a.id, a.id == C.ACTION_HIGHLIGHT or a.id == C.ACTION_CLOSE_POPUP or a.id == C.ACTION_WIKIPEDIA)
    end
    plugin:setActionOrderSetting(test_order)

    local pin_ed = plugin:showButtonBarEditor(nil)
    pin_ed.buttons_page = 1
    pin_ed:rebuild()
    fake_bb.texts = {}
    pin_ed:paintTo(fake_bb, 0, 0)

    local saw_close_numbered, saw_close_plain, saw_pin_label = false, false, false
    local saw_wiki_num
    for _i, t in ipairs(fake_bb.texts) do
        if type(t.text) == "string" then
            if t.text:find("^%d+%. Close popup$") then saw_close_numbered = true end
            if t.text == "Close popup" then saw_close_plain = true end
            if t.text == "Pin Close right" then saw_pin_label = true end
            if t.text:find("^2%. Wikipedia$") then saw_wiki_num = true end
        end
    end
    T.check(saw_pin_label, "footer renders Pin Close right checkbox")
    T.check(not saw_close_numbered and saw_close_plain and saw_wiki_num,
        "when pinned right, Close popup is unnumbered and Wikipedia is numbered 2")

    -- Tap ↓ on row 1 (Highlight) swaps past pinned Close straight to Wikipedia
    local list_top
    for _i, hb in ipairs(pin_ed._hit_boxes) do
        if hb.x == pin_ed.pad and hb.w < 100 and hb.h == pin_ed.row_h then
            if not list_top or hb.y < list_top then list_top = hb.y end
        end
    end
    tapBoxAt(pin_ed, pin_ed.pad + pin_ed.inner_w - 10, list_top + 10)
    local order_after_skip = plugin:getActionOrderSetting()
    T.check(order_after_skip[1] == C.ACTION_WIKIPEDIA and order_after_skip[2] == C.ACTION_CLOSE_POPUP and order_after_skip[3] == C.ACTION_HIGHLIGHT,
        "reordering skips pinned Close popup instead of swapping with it")

    -- Uncheck Pin Close right via footer checkbox hit-box
    local done_w = math.max(110, math.floor(pin_ed.inner_w * 0.34))
    local left_area_w = (pin_ed.inner_w - done_w) - 10
    local pin_tap_x = pin_ed.pad + math.floor(left_area_w * 0.46) + 20
    local footer_tap_y = pin_ed.H - pin_ed.pad - math.floor(pin_ed.footer_h / 2)
    tapBoxAt(pin_ed, pin_tap_x, footer_tap_y)
    T.check(plugin:isPinCloseRightEnabled() == false, "tapping Pin Close right toggles setting to false")

    fake_bb.texts = {}
    pin_ed:paintTo(fake_bb, 0, 0)
    local saw_close_inline = false
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "2. Close popup" then saw_close_inline = true end
    end
    T.check(saw_close_inline, "when unpinned, Close popup enters numbered 1..N list at its saved position")

    -- Restore
    plugin:setPinCloseRightEnabled(true)
    plugin:setActionOrderSetting(saved_order)
    for id, vis in pairs(saved_vis) do plugin:setActionVisible(id, vis) end
    pin_ed:onClose()
end

-- 7. Grouped hidden headings in ButtonBarEditor: compact height, alphabetical
--    plugin order, "(plugins off)" on heading, exact Y hit-testing after
--    multiple headings, non-interactive headings, and anti-orphan pagination.
do
    local saved_ext_fn = plugin.getExternalActions
    local saved_ext_by_id = plugin._ext_actions_by_id
    local saved_ext_enabled = plugin:isShowExternalButtonsEnabled()
    local saved_order = {}
    for i, id in ipairs(plugin:getActionOrderSetting()) do saved_order[i] = id end
    local saved_vis = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do saved_vis[a.id] = plugin:isActionVisible(a.id) end
    local saved_inspector = plugin.openButtonInspector
    local inspector_calls = {}
    plugin.openButtonInspector = function(_, id) inspector_calls[#inspector_calls + 1] = id end

    local multi_ext = {
        { id = "ext:xray_lookup", label = "X-Ray", short_label = "X-Ray", kind = "external_button", source_plugin = "X-Ray" },
        { id = "ext:wordreference", label = "WordReference", short_label = "WR", kind = "external_button", source_plugin = "WordReference" },
        { id = "ext:aidictionary_3", label = "AI Dictionary", short_label = "AI Dict", kind = "external_button", source_plugin = "AI Dictionary" },
        { id = "ext:aidictionary_1", label = "AI Explain", short_label = "AI Explain", kind = "external_button", source_plugin = "AI Dictionary" },
        { id = "ext:assistant_dictionary", label = "Dictionary (AI)", short_label = "Dict (AI)", kind = "external_button", source_plugin = "AI Assistant" },
        { id = "ext:forgot", label = "Forgot", short_label = "Forgot", kind = "external_button", source_plugin = "Vocabulary Builder" },
    }
    local multi_by_id = {}
    for _i, a in ipairs(multi_ext) do multi_by_id[a.id] = a end
    plugin._ext_actions = multi_ext
    plugin._ext_actions_by_id = multi_by_id
    plugin.getExternalActions = function(self)
        self._ext_actions = multi_ext
        self._ext_actions_by_id = multi_by_id
        return multi_ext
    end

    -- Active: Highlight + AI Dictionary (same action/plugin name -> "(Plugin)") + Dictionary (AI)
    plugin:setShowExternalButtonsEnabled(true)
    plugin:setActionOrderSetting({
        C.ACTION_HIGHLIGHT,
        "ext:aidictionary_3",
        "ext:assistant_dictionary",
        C.ACTION_WIKIPEDIA,
        "ext:xray_lookup",
        "ext:forgot",
        "ext:wordreference",
        "ext:aidictionary_1",
    })
    for _i, a in ipairs(plugin:getOrderedActions()) do
        plugin:setActionVisible(a.id, a.id == C.ACTION_HIGHLIGHT or a.id == "ext:aidictionary_3" or a.id == "ext:assistant_dictionary")
    end

    local ed = plugin:showButtonBarEditor(nil)
    ed.per_page = 30 -- fit active + all hidden FloatDict & plugin headings on one page
    ed.buttons_page = 1
    ed:rebuild()
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)

    local saw_aidict_plugin, saw_asst_label = false, false
    local heading_ys = {}
    local row_ys = {}
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "2. AI Dictionary (Plugin)" then saw_aidict_plugin = true end
        if t.text == "3. Dictionary (AI) (AI Assistant)" then saw_asst_label = true end
        if t.text == "Hidden · FloatDict"
            or t.text == "AI Dictionary"
            or t.text == "Vocabulary Builder"
            or t.text == "WordReference"
            or t.text == "X-Ray" then
            heading_ys[t.text] = t.y
        end
        if t.text == "AI Explain" or t.text == "Forgot" or t.text == "WordReference" then
            -- disambiguate WordReference row vs heading by lowest y
            if not row_ys[t.text] or t.y > row_ys[t.text] then
                row_ys[t.text] = t.y
            end
        end
    end
    T.check(saw_aidict_plugin and saw_asst_label,
        "active external rows use Action (Plugin) and AI Dictionary (Plugin) when names match")
    T.check(heading_ys["Hidden · FloatDict"] ~= nil
        and heading_ys["AI Dictionary"] ~= nil
        and heading_ys["Vocabulary Builder"] ~= nil
        and heading_ys["WordReference"] ~= nil
        and heading_ys["X-Ray"] ~= nil,
        "hidden section renders FloatDict and alphabetical plugin group headings")
    T.check(heading_ys["Hidden · FloatDict"] < heading_ys["AI Dictionary"]
        and heading_ys["AI Dictionary"] < heading_ys["Vocabulary Builder"]
        and heading_ys["Vocabulary Builder"] < heading_ys["WordReference"]
        and heading_ys["WordReference"] < heading_ys["X-Ray"],
        "hidden group headings are ordered FloatDict then alphabetical plugin names")

    -- Derive list_top from first active row checkbox hit-box; verify exact hit-testing
    -- after compact headings (row 1..3 + heading + hidden core rows + heading + AI Explain)
    local list_top
    for _i, hb in ipairs(ed._hit_boxes) do
        if hb.x == ed.pad and hb.w < 100 and hb.h == ed.row_h then
            if not list_top or hb.y < list_top then list_top = hb.y end
        end
    end
    local ai_explain_hb
    for _i, hb in ipairs(ed._hit_boxes) do
        local ly = row_ys["AI Explain"] and (row_ys["AI Explain"] - ed.oy) or nil
        if hb.x > ed.pad and hb.h == ed.row_h and ly and ly >= hb.y and ly < hb.y + hb.h then
            ai_explain_hb = hb
            break
        end
    end
    local forgot_hb
    for _i, hb in ipairs(ed._hit_boxes) do
        local ly = row_ys["Forgot"] and (row_ys["Forgot"] - ed.oy) or nil
        if hb.x > ed.pad and hb.h == ed.row_h and ly and ly >= hb.y and ly < hb.y + hb.h then
            forgot_hb = hb
            break
        end
    end
    T.check(ai_explain_hb ~= nil and forgot_hb ~= nil,
        "found exact hit-boxes aligned to painted Y after multiple compact headings")
    T.check(forgot_hb.y - (ai_explain_hb.y + ed.row_h) == ed.heading_h,
        "compact heading_h separates AI Explain and Forgot hit-boxes with zero Y drift")

    -- Now verify exact hit-testing on a real multi-page geometry (per_page = 10)
    -- so AI Explain, the compact Vocabulary Builder heading, and Forgot share one page.
    ed.per_page = 10
    ed:followAction("ext:forgot")
    ed:rebuild()
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)
    local real_row_ys = {}
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "AI Explain" or t.text == "Forgot" then
            real_row_ys[t.text] = t.y
        end
    end
    local real_explain_hb, real_forgot_hb
    for _i, hb in ipairs(ed._hit_boxes) do
        local ly_e = real_row_ys["AI Explain"] and (real_row_ys["AI Explain"] - ed.oy) or nil
        local ly_f = real_row_ys["Forgot"] and (real_row_ys["Forgot"] - ed.oy) or nil
        if hb.x > ed.pad and hb.h == ed.row_h then
            if ly_e and ly_e >= hb.y and ly_e < hb.y + hb.h then real_explain_hb = hb end
            if ly_f and ly_f >= hb.y and ly_f < hb.y + hb.h then real_forgot_hb = hb end
        end
    end
    T.check(real_explain_hb ~= nil and real_forgot_hb ~= nil
        and real_forgot_hb.y - (real_explain_hb.y + ed.row_h) == ed.heading_h,
        "real-page hit-boxes align to painted Y with exact heading_h gap")

    inspector_calls = {}
    local heading_tap_y = real_explain_hb.y + ed.row_h + math.floor(ed.heading_h / 2)
    tapBoxAt(ed, ed.pad + 60, heading_tap_y)
    T.check(#inspector_calls == 0, "tapping compact plugin heading row is a no-op")

    tapBoxAt(ed, real_forgot_hb.x + 20, real_forgot_hb.y + math.floor(ed.row_h / 2))
    T.check(inspector_calls[1] == "ext:forgot",
        "tapping row label after multiple compact headings opens inspector for exact action ext:forgot")
    tapBoxAt(ed, ed.pad + 12, real_forgot_hb.y + math.floor(ed.row_h / 2))
    T.check(plugin:isActionVisible("ext:forgot") == true,
        "tapping checkbox after multiple compact headings toggles exact action ext:forgot")

    -- When Other plugins is OFF, "(plugins off)" moves onto external group headings
    plugin:setShowExternalButtonsEnabled(false)
    plugin:setActionVisible("ext:forgot", false)
    ed:rebuild()
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)
    local saw_heading_off, saw_row_off = false, false
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "AI Dictionary (plugins off)" then saw_heading_off = true end
        if type(t.text) == "string" and t.text:find("^AI Explain %(plugins off%)") then saw_row_off = true end
    end
    T.check(saw_heading_off and not saw_row_off,
        "when Other plugins is OFF, (plugins off) appears on group heading rather than each row")

    -- Anti-orphan pagination: small page height never leaves a heading alone at page bottom
    ed.per_page = 3
    ed.buttons_page = 1
    ed:rebuild()
    for p_idx = 1, 6 do
        ed:setPage(p_idx)
        if ed.buttons_page ~= p_idx then break end
        fake_bb.texts = {}
        ed:paintTo(fake_bb, 0, 0)
        local max_y, max_is_heading = -1, false
        for _i, t in ipairs(fake_bb.texts) do
            local ly = t.y and (t.y - ed.oy) or nil
            if ly and ly >= list_top and ly < list_top + ed.per_page * ed.row_h then
                local is_h = (t.text == "Hidden · FloatDict"
                    or t.text == "AI Assistant (plugins off)"
                    or t.text == "AI Dictionary (plugins off)"
                    or t.text == "Vocabulary Builder (plugins off)"
                    or t.text == "WordReference (plugins off)"
                    or t.text == "X-Ray (plugins off)")
                if ly > max_y then
                    max_y = ly
                    max_is_heading = is_h
                end
            end
        end
        T.check(not max_is_heading, "page " .. p_idx .. " never leaves an orphaned heading at bottom")
    end

    -- Restore
    ed:onClose()
    plugin.openButtonInspector = saved_inspector
    plugin.getExternalActions = saved_ext_fn
    plugin._ext_actions_by_id = saved_ext_by_id
    plugin:setShowExternalButtonsEnabled(saved_ext_enabled)
    plugin:setActionOrderSetting(saved_order)
    for id, vis in pairs(saved_vis) do plugin:setActionVisible(id, vis) end
end

-- 8. Conditional Kindle tab-icons row + Dictionary tab icon picker + text preview strip
do
    local saved_order = {}
    for i, id in ipairs(plugin:getActionOrderSetting()) do saved_order[i] = id end
    local saved_vis = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do saved_vis[a.id] = plugin:isActionVisible(a.id) end
    local saved_style_fn = plugin.getPopupStyle
    local saved_k_get = plugin.isKindleTabIconsEnabled
    local saved_k_set = plugin.setKindleTabIconsEnabled
    local saved_picker = plugin.showActionCustomIconPicker
    local saved_display = plugin:getButtonDisplay()

    -- Classic / missing appearance helpers: Kindle bar stays hidden without crashing
    local plain_ed = plugin:showButtonBarEditor(nil)
    T.check(plain_ed:isKindleStyle() == false and plain_ed:getKindleBarChromeHeight() == 0,
        "Kindle bar hidden when popup style is unset/Classic")
    fake_bb.texts = {}
    plain_ed:paintTo(fake_bb, 0, 0)
    local plain_has_kindle = false
    for _i, t in ipairs(fake_bb.texts) do
        if type(t.text) == "string" and (t.text == "Use icons for Kindle tabs" or t.text:find("Dictionary tab icon:", 1, true)) then
            plain_has_kindle = true
        end
    end
    T.check(not plain_has_kindle, "Classic ButtonBarEditor omits Kindle tab icon controls")
    plain_ed:onClose()

    -- Kindle style with Use icons for Kindle tabs OFF (default), even while global display is Icons
    local picked_icon_id, picked_shim = nil, nil
    plugin:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)
    plugin.getPopupStyle = function() return C.POPUP_STYLE_KINDLE end
    plugin.isKindleTabIconsEnabled = function() return store[C.SETTING_KINDLE_TAB_ICONS] == true end
    plugin.setKindleTabIconsEnabled = function(_, v) store[C.SETTING_KINDLE_TAB_ICONS] = v and true or false end
    plugin.showActionCustomIconPicker = function(_, action_id, shim)
        picked_icon_id = action_id
        picked_shim = shim
    end
    store[C.SETTING_KINDLE_TAB_ICONS] = false
    plugin:setActionOrderSetting({ C.ACTION_NAV_PREV, C.ACTION_HIGHLIGHT, C.ACTION_WIKIPEDIA, C.ACTION_NAV_NEXT })
    for _i, a in ipairs(plugin:getOrderedActions()) do
        plugin:setActionVisible(a.id, a.id == C.ACTION_NAV_PREV or a.id == C.ACTION_HIGHLIGHT
            or a.id == C.ACTION_WIKIPEDIA or a.id == C.ACTION_NAV_NEXT)
    end

    local ked = plugin:showButtonBarEditor(nil, { show_font_tab = true })
    T.check(ked:isKindleStyle() == true and ked:getKindleBarChromeHeight() == 36,
        "Kindle ButtonBarEditor adds dedicated 36px conditional bar")
    T.check(ked.H <= math.floor(800 * 0.90), "Kindle ButtonBarEditor stays within 90% of 800dp height")

    local kindle_bar_y = ked.pad + ked.header_h + 6 + ked.tab_h + ked.tab_gap + ked.ctx_bar_h + ked.ctx_bar_gap + ked.seg_h + 6 + ked.seg_h + 8
    local preview_y_top = kindle_bar_y + ked:getKindleBarChromeHeight()
    local preview_y_bot = preview_y_top + ked.preview_h
    local list_top_k = preview_y_bot + 8

    fake_bb.texts = {}
    fake_bb.icons = {}
    ked:paintTo(fake_bb, 0, 0)

    local saw_toggle, saw_dict_btn, saw_dict_tab, saw_hl_tab, saw_wiki_tab, saw_prev_tab = false, false, false, false, false, false
    local preview_icons = 0
    local nav_row_icons = 0
    local tab_row_icons = 0
    for _i, t in ipairs(fake_bb.texts) do
        local ly = t.y and (t.y - ked.oy) or nil
        if t.text == "Use icons for Kindle tabs" then saw_toggle = true end
        if t.text == "Dictionary tab icon: none" then saw_dict_btn = true end
        if ly and ly >= preview_y_top and ly < preview_y_bot then
            if t.text == "Dictionary" then saw_dict_tab = true end
            if t.text == "Highlight" then saw_hl_tab = true end
            if t.text == "Wikipedia" then saw_wiki_tab = true end
            if t.text == "Previous result" then saw_prev_tab = true end
        end
    end
    for _i, ic in ipairs(fake_bb.icons) do
        local ly = ic.y and (ic.y - ked.oy) or nil
        if ly and ly >= preview_y_top and ly < preview_y_bot then
            preview_icons = preview_icons + 1
        elseif ly and ly >= list_top_k and ly < list_top_k + 4 * ked.row_h then
            local row_idx = math.floor((ly - list_top_k) / ked.row_h) + 1
            if row_idx == 1 or row_idx == 4 then
                nav_row_icons = nav_row_icons + 1
            else
                tab_row_icons = tab_row_icons + 1
            end
        end
    end
    T.check(saw_toggle and saw_dict_btn, "Kindle bar renders Use icons checkbox and Dictionary tab icon button")
    T.check(saw_dict_tab and saw_hl_tab and saw_wiki_tab and not saw_prev_tab and preview_icons == 0,
        "Kindle OFF preview strip shows Dictionary + full-word tab labels (no nav arrows or SVG icons)")
    T.check(nav_row_icons == 2 and tab_row_icons == 0,
        "Kindle OFF list rows keep icons for nav arrows and text badges for tab actions")

    -- Tapping Dictionary tab icon while checkbox is OFF does nothing
    local btn_x = ked.pad + math.floor(ked.inner_w * 0.54) + 20
    tapBoxAt(ked, btn_x, kindle_bar_y + 10)
    T.check(picked_icon_id == nil, "Dictionary tab icon button ignored when Use icons for Kindle tabs is OFF")

    -- Toggling Use icons for Kindle tabs ON enables button + switches preview back to icons
    tapBoxAt(ked, ked.pad + 20, kindle_bar_y + 10)
    T.check(store[C.SETTING_KINDLE_TAB_ICONS] == true, "tapping Use icons for Kindle tabs enables setting")
    fake_bb.icons = {}
    ked:paintTo(fake_bb, 0, 0)
    local preview_icons_on = 0
    for _i, ic in ipairs(fake_bb.icons) do
        local ly = ic.y and (ic.y - ked.oy) or nil
        if ly and ly >= preview_y_top and ly < preview_y_bot then
            preview_icons_on = preview_icons_on + 1
        end
    end
    T.check(preview_icons_on > 0, "Kindle ON preview strip switches back to SVG icons")

    tapBoxAt(ked, btn_x, kindle_bar_y + 10)
    T.check(picked_icon_id == C.ACTION_KINDLE_DICTIONARY and picked_shim ~= nil,
        "Dictionary tab icon button opens picker for ACTION_KINDLE_DICTIONARY when ON")

    -- Font tab height stays synchronized with Kindle top chrome (no overflow into pager/footer)
    local tab_y = ked.pad + ked.header_h + 6 + 10
    tapBoxAt(ked, ked.pad + math.floor(ked.inner_w * 0.75), tab_y)
    local font_rows_cap = ked:getFontPageSize()
    local font_body_bottom = ked.pad + ked.header_h + 6 + ked.tab_h + ked.tab_gap + ked.preview_h + 8 + font_rows_cap * ked.row_h
    local pager_top = ked.H - ked.pad - ked.footer_h - 6 - ked.pager_h
    T.check(ked.current_tab == "font" and font_body_bottom <= pager_top,
        "Font tab rows stay strictly above pager when Kindle bar is active")

    -- Pin Close right in Kindle preview strip (Option B: S(48) "×" icon slot, nav arrows filtered in icon mode)
    plugin:setActionOrderSetting({ C.ACTION_CLOSE_POPUP, C.ACTION_NAV_PREV, C.ACTION_HIGHLIGHT, C.ACTION_WIKIPEDIA, C.ACTION_NAV_NEXT })
    for _i, a in ipairs(plugin:getOrderedActions()) do
        plugin:setActionVisible(a.id, a.id == C.ACTION_CLOSE_POPUP or a.id == C.ACTION_NAV_PREV
            or a.id == C.ACTION_HIGHLIGHT or a.id == C.ACTION_WIKIPEDIA or a.id == C.ACTION_NAV_NEXT)
    end
    plugin:setPinCloseRightEnabled(true)
    store[C.SETTING_KINDLE_TAB_ICONS] = false
    ked:onClose()

    local kpin = plugin:showButtonBarEditor(nil, { show_font_tab = true })
    local kp_bar_y = kpin.pad + kpin.header_h + 6 + kpin.tab_h + kpin.tab_gap + kpin.ctx_bar_h + kpin.ctx_bar_gap + kpin.seg_h + 6 + kpin.seg_h + 8
    local kp_top = kp_bar_y + kpin:getKindleBarChromeHeight()
    local kp_bot = kp_top + kpin.preview_h
    fake_bb.texts = {}
    fake_bb.icons = {}
    kpin:paintTo(fake_bb, 0, 0)
    local saw_close_tab_text, right_icon_x = false, nil
    local kp_preview_icons = 0
    for _i, t in ipairs(fake_bb.texts) do
        local ly = t.y and (t.y - kpin.oy) or nil
        if ly and ly >= kp_top and ly < kp_bot and t.text == "Close popup" then
            saw_close_tab_text = true
        end
    end
    for _i, ic in ipairs(fake_bb.icons) do
        local ly = ic.y and (ic.y - kpin.oy) or nil
        if ly and ly >= kp_top and ly < kp_bot then
            kp_preview_icons = kp_preview_icons + 1
            right_icon_x = ic.x - kpin.ox
        end
    end
    T.check(not saw_close_tab_text and kp_preview_icons == 1
        and right_icon_x ~= nil and right_icon_x >= kpin.pad + kpin.inner_w - 48,
        "Kindle OFF text preview pins Close popup right as S(48) icon (Option B)")

    -- Turn Use icons for Kindle tabs ON: nav arrows stay excluded from top preview strip
    store[C.SETTING_KINDLE_TAB_ICONS] = true
    kpin:rebuild()
    fake_bb.icons = {}
    kpin:paintTo(fake_bb, 0, 0)
    local on_preview_icons = 0
    for _i, ic in ipairs(fake_bb.icons) do
        local ly = ic.y and (ic.y - kpin.oy) or nil
        if ly and ly >= kp_top and ly < kp_bot then
            on_preview_icons = on_preview_icons + 1
        end
    end
    T.check(on_preview_icons == 3,
        "Kindle ON icon preview shows Highlight + Wikipedia + pinned Close (excludes nav_prev/nav_next)")

    -- Unpin Close right: Close popup enters left text tabs right after Dictionary
    store[C.SETTING_KINDLE_TAB_ICONS] = false
    plugin:setPinCloseRightEnabled(false)
    kpin:rebuild()
    fake_bb.texts = {}
    fake_bb.icons = {}
    kpin:paintTo(fake_bb, 0, 0)
    local close_tab_x, dict_tab_x, unpinned_icons = nil, nil, 0
    for _i, t in ipairs(fake_bb.texts) do
        local ly = t.y and (t.y - kpin.oy) or nil
        if ly and ly >= kp_top and ly < kp_bot then
            if t.text == "Dictionary" then dict_tab_x = t.x - kpin.ox end
            if t.text == "Close popup" then close_tab_x = t.x - kpin.ox end
        end
    end
    for _i, ic in ipairs(fake_bb.icons) do
        local ly = ic.y and (ic.y - kpin.oy) or nil
        if ly and ly >= kp_top and ly < kp_bot then
            unpinned_icons = unpinned_icons + 1
        end
    end
    T.check(dict_tab_x ~= nil and close_tab_x ~= nil and close_tab_x > dict_tab_x and unpinned_icons == 0,
        "Kindle unpinned Close popup enters text tab strip after Dictionary with no pinned icon")

    -- Classic and Kobo preview strips in Text mode always render pinned Close as an icon (or custom icon)
    local orig_file_exists = U.fileExists
    U.fileExists = function(path)
        local fh = io.open(path, "rb")
        if fh then
            fh:close()
            return true
        end
        return false
    end
    local custom_close_path = T.plugin .. "/floatingdictionary-images/Settings.svg"
    for _, style_id in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO }) do
        plugin.getPopupStyle = function() return style_id end
        plugin:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
        plugin:setPinCloseRightEnabled(true)
        local st_ed = plugin:showButtonBarEditor(nil, { show_font_tab = true })
        local sp_top = st_ed.pad + st_ed.header_h + 6 + st_ed.tab_h + st_ed.tab_gap + st_ed.ctx_bar_h + st_ed.ctx_bar_gap + st_ed.seg_h + 6 + st_ed.seg_h + 8
        local sp_bot = sp_top + st_ed.preview_h
        fake_bb.texts = {}
        fake_bb.icons = {}
        st_ed:paintTo(fake_bb, 0, 0)
        local saw_text_close, preview_icons, pinned_x = false, 0, nil
        for _i, t in ipairs(fake_bb.texts) do
            local ly = t.y and (t.y - st_ed.oy) or nil
            if ly and ly >= sp_top and ly < sp_bot and t.text == "C" then
                saw_text_close = true
            end
        end
        for _i, ic in ipairs(fake_bb.icons) do
            local ly = ic.y and (ic.y - st_ed.oy) or nil
            if ly and ly >= sp_top and ly < sp_bot then
                preview_icons = preview_icons + 1
                pinned_x = ic.x - st_ed.ox
            end
        end
        T.check(not saw_text_close and preview_icons == 1
            and pinned_x ~= nil and pinned_x >= st_ed.pad + st_ed.inner_w - 48,
            style_id .. " Text mode preview pins Close right as S(48) icon")

        local pspec, is_custom = plugin:getActionPinnedIconSpec(C.ACTION_CLOSE_POPUP)
        T.check(pspec ~= nil and pspec.icon_file ~= nil and is_custom == false,
            style_id .. " getActionPinnedIconSpec returns bundled Close icon in Text mode with is_custom=false")

        local prev_custom = store[C.SETTING_ACTION_CUSTOM_ICONS]
        store[C.SETTING_ACTION_CUSTOM_ICONS] = { [C.ACTION_CLOSE_POPUP] = custom_close_path }
        local cspec, cis_custom = plugin:getActionPinnedIconSpec(C.ACTION_CLOSE_POPUP)
        T.check(cspec ~= nil and cspec.icon_file == custom_close_path and cis_custom == true,
            style_id .. " getActionPinnedIconSpec prioritizes custom icon over Text mode with is_custom=true")
        store[C.SETTING_ACTION_CUSTOM_ICONS] = prev_custom

        -- Unpinned in Text mode enters inline text preview with no pinned icon slot
        plugin:setPinCloseRightEnabled(false)
        st_ed:rebuild()
        fake_bb.texts = {}
        fake_bb.icons = {}
        st_ed:paintTo(fake_bb, 0, 0)
        local saw_inline_close, unpin_icons = false, 0
        for _i, t in ipairs(fake_bb.texts) do
            local ly = t.y and (t.y - st_ed.oy) or nil
            if ly and ly >= sp_top and ly < sp_bot and t.text == "C" then
                saw_inline_close = true
            end
        end
        for _i, ic in ipairs(fake_bb.icons) do
            local ly = ic.y and (ic.y - st_ed.oy) or nil
            if ly and ly >= sp_top and ly < sp_bot then
                unpin_icons = unpin_icons + 1
            end
        end
        T.check(saw_inline_close and unpin_icons == 0,
            style_id .. " Text mode unpinned Close popup renders inline text with no pinned icon")
        st_ed:onClose()
    end
    U.fileExists = orig_file_exists

    -- Restore
    kpin:onClose()
    plugin:setPinCloseRightEnabled(true)
    plugin.getPopupStyle = saved_style_fn
    plugin.isKindleTabIconsEnabled = saved_k_get
    plugin.setKindleTabIconsEnabled = saved_k_set
    plugin.showActionCustomIconPicker = saved_picker
    plugin:setButtonDisplay(saved_display)
    plugin:setActionOrderSetting(saved_order)
    for id, vis in pairs(saved_vis) do plugin:setActionVisible(id, vis) end
    store[C.SETTING_KINDLE_TAB_ICONS] = false
end

-- 9. Option A: Dictionary | Translate | Wikipedia selector + Inherit from Dictionary + Dict pivot
do
    local saved_order = {}
    for _i, a in ipairs(plugin:getOrderedActions()) do saved_order[#saved_order + 1] = a.id end
    local saved_vis = {}
    for _i, id in ipairs(saved_order) do saved_vis[id] = plugin:isActionVisible(id) end
    local saved_full = store[C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON]
    local saved_tr_inh = store[C.SETTING_TRANSLATE_INHERIT_BUTTONS]
    local saved_tr_ord = store[C.SETTING_TRANSLATE_BUTTONS_ORDER]
    local saved_tr_vis = store[C.SETTING_TRANSLATE_VISIBLE_BUTTONS]
    local saved_wk_inh = store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS]
    local saved_wk_ord = store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER]
    local saved_wk_vis = store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS]

    store[C.SETTING_TRANSLATE_INHERIT_BUTTONS] = nil
    store[C.SETTING_TRANSLATE_BUTTONS_ORDER] = nil
    store[C.SETTING_TRANSLATE_VISIBLE_BUTTONS] = nil
    store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = nil
    store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER] = nil
    store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = nil

    -- Dictionary tab excludes context-only actions (Full, Language, Copy, Details)
    local dict_ids = {}
    for _i, a in ipairs(plugin:getContextOrderedActions("dictionary")) do dict_ids[a.id] = true end
    T.check(not dict_ids[C.ACTION_WIKI_FULL]
        and not dict_ids[C.ACTION_WIKI_LANG]
        and not dict_ids[C.ACTION_TRANSLATE_COPY]
        and not dict_ids[C.ACTION_TRANSLATE_DETAILS],
        "Dictionary tab stays clean without context-only Full/Language/Copy/Details")

    -- Default inherit ON for Translate and Wikipedia
    T.check(plugin:isContextInheritEnabled("translate") == true, "Translate inherits from Dictionary by default")
    T.check(plugin:isContextInheritEnabled("wikipedia") == true, "Wikipedia inherits from Dictionary by default")

    -- Enable Add Note in Dictionary -> inherited automatically in Translate & Wikipedia
    plugin:setActionVisible(C.SMALL_MENU_ACTION_ADD_NOTE, true)
    plugin:setActionVisible(C.ACTION_SEARCH_DICT, false) -- hidden in Dictionary
    T.check(plugin:isActionVisible(C.ACTION_SEARCH_DICT) == false, "Search dictionary is hidden in Dictionary tab")
    T.check(plugin:isContextActionVisible("translate", C.SMALL_MENU_ACTION_ADD_NOTE) == true,
        "Translate inherits Add Note from Dictionary")
    T.check(plugin:isContextActionVisible("wikipedia", C.SMALL_MENU_ACTION_ADD_NOTE) == true,
        "Wikipedia inherits Add Note from Dictionary")
    -- Confirmation #2: Dict pivot stays VISIBLE by default on Translate/Wikipedia even when hidden in Dictionary
    T.check(plugin:isContextActionVisible("translate", C.ACTION_SEARCH_DICT) == true,
        "Translate keeps Dict pivot visible by default while inheriting")
    T.check(plugin:isContextActionVisible("wikipedia", C.ACTION_SEARCH_DICT) == true,
        "Wikipedia keeps Dict pivot visible by default while inheriting")
    -- Context actions visible and no duplicates
    local tr_counts = {}
    for _i, a in ipairs(plugin:getContextOrderedActions("translate")) do tr_counts[a.id] = (tr_counts[a.id] or 0) + 1 end
    T.check(tr_counts[C.ACTION_TRANSLATE_COPY] == 1 and tr_counts[C.ACTION_TRANSLATE_DETAILS] == 1
        and not tr_counts[C.ACTION_TRANSLATE] and not tr_counts[C.ACTION_WIKI_FULL]
        and not tr_counts[C.ACTION_WIKI_LANG],
        "Translate lists Copy & Details once and excludes Translate/Full/Wiki Language")
    local wk_counts = {}
    for _i, a in ipairs(plugin:getContextOrderedActions("wikipedia")) do wk_counts[a.id] = (wk_counts[a.id] or 0) + 1 end
    T.check(wk_counts[C.ACTION_WIKI_FULL] == 1 and wk_counts[C.ACTION_WIKI_LANG] == 1
        and not wk_counts[C.ACTION_WIKIPEDIA]
        and not wk_counts[C.ACTION_TRANSLATE_COPY],
        "Wikipedia lists Full & Language once and excludes Wikipedia/Copy")

    -- Switching context tabs inside ButtonBarEditor renders selector + Inherit from Dictionary
    local ed = plugin:showButtonBarEditor(nil)
    ed.per_page = 30
    local ctx_tap_y = ed.pad + ed.header_h + 6 + 10
    local cell_w = math.floor(ed.inner_w / 3)
    tapBoxAt(ed, ed.pad + cell_w + 10, ctx_tap_y) -- Translate tab
    T.check(ed.bar_context == "translate", "tapping Translate switches editor bar_context")
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)
    local saw_inh, saw_copy, saw_other_plugins = false, false, false
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "Inherit from Dictionary" then saw_inh = true end
        if type(t.text) == "string" and t.text:find("Copy %(Translate%)") then saw_copy = true end
        if t.text == "Other plugins" then saw_other_plugins = true end
    end
    T.check(saw_inh and saw_copy and saw_other_plugins,
        "Translate tab shows Inherit from Dictionary + Copy (Translate) and Other plugins")

    -- Wikipedia tab also shows Other plugins checkbox in footer
    tapBoxAt(ed, ed.pad + 2 * cell_w + 10, ctx_tap_y) -- Wikipedia tab
    T.check(ed.bar_context == "wikipedia", "tapping Wikipedia switches editor bar_context")
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)
    local saw_wk_other = false
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "Other plugins" then saw_wk_other = true end
    end
    T.check(saw_wk_other, "Wikipedia tab shows Other plugins checkbox")
    tapBoxAt(ed, ed.pad + cell_w + 10, ctx_tap_y) -- back to Translate tab

    -- External plugin buttons (ext:*) inherit into Translate & Wikipedia (ON and override)
    local saved_ext_enabled = plugin:isShowExternalButtonsEnabled()
    local saved_ext_vis = plugin:isActionVisible("ext:ai")
    plugin:setShowExternalButtonsEnabled(true)
    plugin:setActionVisible("ext:ai", true)
    local tr_has_ext, wk_has_ext = false, false
    for _i, a in ipairs(plugin:getContextVisibleActions("translate")) do
        if a.id == "ext:ai" then tr_has_ext = true end
    end
    for _i, a in ipairs(plugin:getContextVisibleActions("wikipedia")) do
        if a.id == "ext:ai" then wk_has_ext = true end
    end
    T.check(tr_has_ext and wk_has_ext,
        "Translate and Wikipedia inherit visible ext:* buttons when Inherit ON")

    -- Turning Other plugins OFF removes ext:* from effective visible bars
    plugin:setShowExternalButtonsEnabled(false)
    local tr_ext_off, wk_ext_off = false, false
    for _i, a in ipairs(plugin:getContextVisibleActions("translate")) do
        if a.id == "ext:ai" then tr_ext_off = true end
    end
    for _i, a in ipairs(plugin:getContextVisibleActions("wikipedia")) do
        if a.id == "ext:ai" then wk_ext_off = true end
    end
    T.check(not tr_ext_off and not wk_ext_off,
        "Other plugins OFF hides ext:* from Translate and Wikipedia visible bars")
    -- Per-button checkbox state stays true so re-enabling restores it
    T.check(plugin:isContextActionVisible("translate", "ext:ai") == true,
        "ext:* checkbox state persists while Other plugins is OFF")
    plugin:setShowExternalButtonsEnabled(true)

    -- Toggling inherited ext:* row while Inherit ON never mutates Dictionary
    plugin:setContextActionVisible("translate", "ext:ai", false)
    T.check(plugin:isActionVisible("ext:ai") == true,
        "toggling inherited ext:* while Inherit ON never mutates Dictionary")

    -- Inherited rows are read-only while Inherit is ON (cannot accidentally mutate Dictionary)
    plugin:setContextActionVisible("translate", C.ACTION_HIGHLIGHT, false)
    T.check(plugin:isActionVisible(C.ACTION_HIGHLIGHT) == true,
        "toggling inherited row while Inherit ON never mutates Dictionary")

    -- Override mode: turning Inherit OFF snapshots effective state, lets user hide Dict independently
    plugin:setContextInheritEnabled("translate", false)
    T.check(plugin:isContextInheritEnabled("translate") == false, "Translate switches to override mode")
    T.check(type(store[C.SETTING_TRANSLATE_BUTTONS_ORDER]) == "table"
        and type(store[C.SETTING_TRANSLATE_VISIBLE_BUTTONS]) == "table",
        "disabling Inherit snapshots order and visibility")
    T.check(plugin:isContextActionVisible("translate", C.ACTION_SEARCH_DICT) == true,
        "snapshot preserves Dict pivot visible")
    T.check(plugin:isContextActionVisible("translate", "ext:ai") == true,
        "snapshot preserves ext:* button visibility in Translate override")
    plugin:setContextActionVisible("translate", "ext:ai", false)
    T.check(plugin:isContextActionVisible("translate", "ext:ai") == false
        and plugin:isActionVisible("ext:ai") == true
        and plugin:isContextActionVisible("wikipedia", "ext:ai") == true,
        "ext:* can be hidden in Translate override without affecting Dictionary or Wikipedia")
    plugin:setShowExternalButtonsEnabled(saved_ext_enabled)
    plugin:setActionVisible("ext:ai", saved_ext_vis)

    -- Wikipedia bidirectional sync for Full (in both inherit and override modes)
    plugin:setContextActionVisible("wikipedia", C.ACTION_WIKI_FULL, false)
    T.check(store[C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON] == false,
        "hiding Full in Wikipedia tab syncs SETTING_WIKIPEDIA_SHOW_FULL_BUTTON=false")
    plugin:setContextInheritEnabled("wikipedia", false)
    plugin:setContextActionVisible("wikipedia", C.ACTION_WIKI_FULL, true)
    T.check(store[C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON] == true,
        "showing Full in Wikipedia override syncs SETTING_WIKIPEDIA_SHOW_FULL_BUTTON=true")

    -- Hidden Copy/Details/Full appear under Hidden · FloatDict in their context tab
    plugin:setContextActionVisible("translate", C.ACTION_TRANSLATE_COPY, false)
    plugin:setContextActionVisible("translate", C.ACTION_TRANSLATE_DETAILS, false)
    ed:rebuild()
    fake_bb.texts = {}
    ed:paintTo(fake_bb, 0, 0)
    local hidden_y, copy_y, details_y
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "Hidden · FloatDict" then hidden_y = t.y end
        if t.text == "Copy (Translate)" then copy_y = t.y end
        if t.text == "Details (Translate)" then details_y = t.y end
    end
    T.check(hidden_y and copy_y and details_y and copy_y > hidden_y and details_y > hidden_y,
        "hidden Copy and Details sit inside Hidden · FloatDict on Translate tab")

    -- Inspector opens for context actions too
    local dlg_copy = plugin:openButtonInspector(C.ACTION_TRANSLATE_COPY, ed)
    T.check(dlg_copy ~= nil, "openButtonInspector works for Copy on Translate tab")

    ed:onClose()
    plugin:setActionOrderSetting(saved_order)
    for id, vis in pairs(saved_vis) do plugin:setActionVisible(id, vis) end
    store[C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON] = saved_full
    store[C.SETTING_TRANSLATE_INHERIT_BUTTONS] = saved_tr_inh
    store[C.SETTING_TRANSLATE_BUTTONS_ORDER] = saved_tr_ord
    store[C.SETTING_TRANSLATE_VISIBLE_BUTTONS] = saved_tr_vis
    store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = saved_wk_inh
    store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER] = saved_wk_ord
    store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = saved_wk_vis
end

-- Dedicated full-screen Wikipedia button bar editor & 2-level inheritance
do
    local saved_order = plugin:getActionOrderSetting()
    local saved_vis = {}
    for _i, a in ipairs(C.ACTIONS) do
        saved_vis[a.id] = plugin:isActionVisible(a.id)
    end
    local saved_wk_inh = store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS]
    local saved_wk_ord = store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER]
    local saved_wk_vis = store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS]
    local saved_fp_inh = store[C.SETTING_WIKIPEDIA_FULLPAGE_INHERIT_BUTTONS]
    local saved_fp_ord = store[C.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER]
    local saved_fp_vis = store[C.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS]
    local saved_fp_style = store[C.SETTING_WIKIPEDIA_FULLPAGE_STYLE]
    local saved_dict_style = store[C.SETTING_POPUP_STYLE]
    local saved_tab_icons = store[C.SETTING_KINDLE_TAB_ICONS]
    local saved_display = store[C.SETTING_BUTTON_DISPLAY]
    local saved_icon_set = store[C.SETTING_ICON_SET]
    local saved_ext_enabled = plugin:isShowExternalButtonsEnabled()
    local saved_ext_vis = plugin:isActionVisible("ext:ai")
    local saved_get_fp_style = plugin.getWikipediaFullpageStyle
    plugin.getWikipediaFullpageStyle = function()
        return store[C.SETTING_WIKIPEDIA_FULLPAGE_STYLE] or C.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT
    end
    store[C.SETTING_BUTTON_DISPLAY] = C.BUTTON_DISPLAY_ICONS
    store[C.SETTING_ICON_SET] = C.ICON_SET_LINE

    store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = nil
    store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER] = nil
    store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = nil
    store[C.SETTING_WIKIPEDIA_FULLPAGE_INHERIT_BUTTONS] = nil
    store[C.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER] = nil
    store[C.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS] = nil

    -- 1. Isolation: ACTION_WIKI_EPUB never leaks into Dictionary/Translate/Wikipedia cards
    local function containsId(list, target)
        for _i, a in ipairs(list) do
            if a.id == target then return true end
        end
        return false
    end
    T.check(not containsId(plugin:getContextOrderedActions("dictionary"), C.ACTION_WIKI_EPUB),
        "ACTION_WIKI_EPUB excluded from Dictionary")
    T.check(not containsId(plugin:getContextOrderedActions("translate"), C.ACTION_WIKI_EPUB),
        "ACTION_WIKI_EPUB excluded from Translate")
    T.check(not containsId(plugin:getContextOrderedActions("wikipedia"), C.ACTION_WIKI_EPUB),
        "ACTION_WIKI_EPUB excluded from Wikipedia card")
    T.check(containsId(plugin:getContextOrderedActions("wikipedia_fullpage"), C.ACTION_WIKI_EPUB),
        "ACTION_WIKI_EPUB present in wikipedia_fullpage")
    T.check(not containsId(plugin:getContextOrderedActions("wikipedia_fullpage"), C.ACTION_SEARCH_BOOK)
        and not containsId(plugin:getContextOrderedActions("wikipedia_fullpage"), C.ACTION_SEARCH_DICT),
        "ghost actions Search-in-book and Search-in-dict removed from wikipedia_fullpage")

    -- 2. Default 2-level inheritance (Dictionary -> Wikipedia -> Full-screen)
    T.check(plugin:isContextInheritEnabled("wikipedia_fullpage") == true,
        "wikipedia_fullpage defaults to Inherit from Wikipedia ON")
    local fp_default = plugin:getContextOrderedActions("wikipedia_fullpage")
    T.check(fp_default[#fp_default].id == C.ACTION_WIKI_EPUB,
        "ACTION_WIKI_EPUB defaults to last position in Inherit mode")
    T.check(plugin:isContextActionVisible("wikipedia_fullpage", C.ACTION_WIKI_EPUB) == true,
        "ACTION_WIKI_EPUB defaults visible")

    -- Changes in Wikipedia override propagate into Full-screen while Inherit is ON
    plugin:setContextInheritEnabled("wikipedia", false)
    plugin:setContextActionVisible("wikipedia", C.ACTION_VOCABULARY, false)
    T.check(plugin:isContextActionVisible("wikipedia_fullpage", C.ACTION_VOCABULARY) == false,
        "wikipedia_fullpage inherits Wikipedia override visibility")
    plugin:setContextActionVisible("wikipedia", C.ACTION_VOCABULARY, true)

    -- 3. Snapshot on Inherit ON -> OFF + independent ext:* & EPUB sync on re-inherit
    plugin:setShowExternalButtonsEnabled(true)
    plugin:setActionVisible("ext:ai", true)
    plugin:setContextActionVisible("wikipedia", "ext:ai", true)
    plugin:setContextInheritEnabled("wikipedia_fullpage", false)
    T.check(type(store[C.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER]) == "table"
        and type(store[C.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS]) == "table",
        "disabling wikipedia_fullpage Inherit snapshots order and visibility")
    T.check(plugin:isContextActionVisible("wikipedia_fullpage", "ext:ai") == true,
        "snapshot keeps ext:* visibility")
    plugin:setContextActionVisible("wikipedia_fullpage", "ext:ai", false)
    T.check(plugin:isContextActionVisible("wikipedia_fullpage", "ext:ai") == false
        and plugin:isContextActionVisible("wikipedia", "ext:ai") == true
        and plugin:isActionVisible("ext:ai") == true,
        "hiding ext:* in full-screen override does not affect Wikipedia or Dictionary")
    plugin:setContextActionVisible("wikipedia_fullpage", C.ACTION_WIKI_EPUB, false)
    T.check(store[C.SETTING_VISIBLE_ACTIONS][C.ACTION_WIKI_EPUB] == false,
        "hiding EPUB in full-screen override syncs SETTING_VISIBLE_ACTIONS")
    plugin:setContextInheritEnabled("wikipedia_fullpage", true)
    T.check(plugin:isContextActionVisible("wikipedia_fullpage", C.ACTION_WIKI_EPUB) == false,
        "re-enabling Inherit keeps hidden EPUB hidden instead of resurrecting it")
    plugin:setContextActionVisible("wikipedia_fullpage", C.ACTION_WIKI_EPUB, true)

    -- 4. Dedicated editor UI: Inherit from Wikipedia row, no context tabs,
    -- Kindle style reads full-screen style (not dictionary style), Wikipedia active tab,
    -- context_button included in Kindle text tabs preview, no Dictionary tab icon button
    store[C.SETTING_POPUP_STYLE] = C.POPUP_STYLE_CLASSIC
    store[C.SETTING_WIKIPEDIA_FULLPAGE_STYLE] = C.POPUP_STYLE_KINDLE
    store[C.SETTING_KINDLE_TAB_ICONS] = false

    local sentinel_menu = { { text = "Sentinel Wikipedia" } }
    local updated_count = 0
    local wiki_tm = {
        item_table = sentinel_menu,
        updateItems = function() updated_count = updated_count + 1 end,
    }
    local saved_event_mod = package.loaded["ui/event"]
    local saved_cr_mod = package.loaded["floatingdictionary.modules/card_renderer"]
    if package.loaded["ui/event"] == nil then
        package.loaded["ui/event"] = { new = function(_, ...) return { ... } end }
    end
    if package.loaded["floatingdictionary.modules/card_renderer"] == nil then
        package.loaded["floatingdictionary.modules/card_renderer"] = {
            getActionSpec = function(p, id, fallback_text)
                if type(p.getActionIconSpec) == "function" then
                    return p:getActionIconSpec(id)
                end
                return { text = fallback_text }
            end,
        }
    end
    local fp_editor = plugin:showWikiFullpageButtonBarEditor(wiki_tm)
    T.check(fp_editor.bar_context == "wikipedia_fullpage", "editor uses wikipedia_fullpage context")
    T.check(fp_editor.enable_context_tabs == false, "editor hides 3-context tab bar")
    T.check(fp_editor:hasInheritRow() == true, "editor shows Inherit row without context tabs")
    T.check(fp_editor:isKindleStyle() == true, "editor uses full-screen style for Kindle preview")
    T.check(fp_editor.on_pick_kindle_dict_icon == nil, "editor omits Dictionary tab icon picker")
    T.check(fp_editor.set_pin_close_right == nil, "editor omits Pin Close right toggle")

    fake_bb.texts = {}
    fp_editor:paintTo(fake_bb, 0, 0)
    local saw_inh_wiki, saw_dict_tab_icon, saw_wiki_active, saw_epub_tab = false, false, false, false
    for _i, t in ipairs(fake_bb.texts) do
        if t.text == "Inherit from Wikipedia" then saw_inh_wiki = true end
        if type(t.text) == "string" and t.text:find("Dictionary tab icon", 1, true) then saw_dict_tab_icon = true end
        if t.text == "Wikipedia" then saw_wiki_active = true end
        if t.text == "EPUB" then saw_epub_tab = true end
    end
    T.check(saw_inh_wiki, "editor renders Inherit from Wikipedia row")
    T.check(not saw_dict_tab_icon, "editor omits Dictionary tab icon button")
    T.check(saw_wiki_active, "Kindle preview shows Wikipedia as active tab")
    T.check(saw_epub_tab, "Kindle text tab preview includes EPUB context_button")

    -- Inspector shows EPUB footer_label and Translate Text.svg default icon
    local dlg_epub = plugin:openButtonInspector(C.ACTION_WIKI_EPUB, fp_editor)
    local saw_epub_lbl = false
    for _i, row in ipairs(dlg_epub.buttons or {}) do
        for _j, b in ipairs(row) do
            if type(b.text) == "string" and b.text:find("Text label", 1, true) and b.text:find("EPUB", 1, true) then
                saw_epub_lbl = true
            end
        end
    end
    T.check(saw_epub_lbl, "openButtonInspector displays EPUB footer_label instead of 'E'")

    local dlg_tr = plugin:openButtonInspector(C.ACTION_TRANSLATE, fp_editor)
    local saw_tr_text_icon = false
    for _i, row in ipairs(dlg_tr.buttons or {}) do
        for _j, b in ipairs(row) do
            if type(b.text) == "string" and b.text:find("Translate Text.svg", 1, true) then
                saw_tr_text_icon = true
            end
        end
    end
    T.check(saw_tr_text_icon, "openButtonInspector displays default (Translate Text.svg) in full-wiki editor")

    fp_editor:onClose()
    T.check(wiki_tm.item_table == sentinel_menu and updated_count == 1,
        "closing full-screen editor refreshes Wikipedia menu without clobbering item_table")

    plugin:setShowExternalButtonsEnabled(saved_ext_enabled)
    plugin:setActionVisible("ext:ai", saved_ext_vis)
    plugin:setActionOrderSetting(saved_order)
    for id, vis in pairs(saved_vis) do plugin:setActionVisible(id, vis) end
    store[C.SETTING_WIKIPEDIA_INHERIT_BUTTONS] = saved_wk_inh
    store[C.SETTING_WIKIPEDIA_BUTTONS_ORDER] = saved_wk_ord
    store[C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS] = saved_wk_vis
    store[C.SETTING_WIKIPEDIA_FULLPAGE_INHERIT_BUTTONS] = saved_fp_inh
    store[C.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER] = saved_fp_ord
    store[C.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS] = saved_fp_vis
    store[C.SETTING_WIKIPEDIA_FULLPAGE_STYLE] = saved_fp_style
    store[C.SETTING_POPUP_STYLE] = saved_dict_style
    store[C.SETTING_KINDLE_TAB_ICONS] = saved_tab_icons
    store[C.SETTING_BUTTON_DISPLAY] = saved_display
    store[C.SETTING_ICON_SET] = saved_icon_set
    plugin.getWikipediaFullpageStyle = saved_get_fp_style
    package.loaded["ui/event"] = saved_event_mod
    package.loaded["floatingdictionary.modules/card_renderer"] = saved_cr_mod
end

-- ACTION_COPY: hidden by default, allowed in Dictionary/Wikipedia/Full-screen,
-- excluded from Translate (where ACTION_TRANSLATE_COPY remains the sole Copy).
do
    local copy_def = C.ACTION_BY_ID[C.ACTION_COPY]
    T.check(copy_def ~= nil, "ACTION_COPY registered in C.ACTIONS")
    T.check(copy_def.default_hidden == true, "ACTION_COPY is hidden by default")
    T.check(copy_def.kind == nil, "ACTION_COPY has no kind so it joins Dictionary and Small Menu candidates")
    T.check(C.WIKIPEDIA_ALLOWED_ACTIONS[C.ACTION_COPY] == true, "ACTION_COPY allowed in Wikipedia")
    T.check(C.WIKIPEDIA_FULLPAGE_ALLOWED_ACTIONS[C.ACTION_COPY] == true, "ACTION_COPY allowed in Wikipedia full-screen")
    T.check(C.TRANSLATE_ALLOWED_ACTIONS[C.ACTION_COPY] == nil, "ACTION_COPY excluded from Translate to avoid duplicate Copy")
    T.check(C.TRANSLATE_ALLOWED_ACTIONS[C.ACTION_TRANSLATE_COPY] == true, "ACTION_TRANSLATE_COPY remains sole Copy in Translate")
    T.check(C.DEFAULT_BUNDLE_ICONS[C.ACTION_COPY] == "Copy", "ACTION_COPY maps to bundled Copy SVG")
end

T.finish("test_button_bar_editor")
