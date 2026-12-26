local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Notification = require("ui/widget/notification")
local Size = require("ui/size")
local T = require("ffi/util").template
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")

local function requireLocal(name)
	local loader = package.loaded["floatingdictionary._require"]
	if loader then
		return loader(name)
	end
	local key = "floatingdictionary." .. name
	if package.loaded[key] == nil then
		local root = (debug.getinfo(1, "S").source or ""):match("^@(.*/)modules/[^/]+$") or ""
		package.loaded[key] = assert(dofile(root .. name .. ".lua"))
	end
	return package.loaded[key]
end

local C = requireLocal("modules/constants")
local L10n = requireLocal("l10n")
local _ = L10n.gettext
local Screen = Device.screen

local function S(v)
	return Screen:scaleBySize(v)
end

local function safeGetFace(name, size, fallback)
	local face = Font:getFace(name, size)
	if face then
		return face
	end
	return Font:getFace(fallback or "cfont", size)
end

local COLS = 3
local THICKNESS_STEP = 1
local DARKNESS_STEP = 0.1

local function roundDarkness(value, min_v, max_v)
	local clamped = math.max(min_v, math.min(max_v, value))
	return math.floor(clamped * 10 + 0.5) / 10
end

local function paintFilledRect(bb, is_color8, x, y, w, h, color)
	if w <= 0 or h <= 0 or not color then
		return
	end
	if is_color8 then
		bb:paintRect(x, y, w, h, color)
	else
		bb:paintRectRGB32(x, y, w, h, color)
	end
end

local function paintRounded(bb, x, y, w, h, color, radius)
	if w <= 0 or h <= 0 or not color then
		return
	end
	local is_color8 = Blitbuffer.isColor8(color)
	local r = math.min(radius or 0, math.floor(w / 2), math.floor(h / 2))
	if r > 0 and is_color8 and bb.paintRoundedRect then
		bb:paintRoundedRect(x, y, w, h, color, r)
	elseif r > 0 and not is_color8 and bb.paintRoundedRectRGB32 then
		bb:paintRoundedRectRGB32(x, y, w, h, color, r)
	else
		paintFilledRect(bb, is_color8, x, y, w, h, color)
	end
end

local function paintFrame(bb, x, y, w, h, bw, color, radius)
	if bw <= 0 or w <= 0 or h <= 0 or not color then
		return
	end
	local r = math.min(radius or 0, math.floor(w / 2), math.floor(h / 2))
	if bb.paintBorder then
		bb:paintBorder(x, y, w, h, bw, color, r)
	else
		local is_color8 = Blitbuffer.isColor8(color)
		paintFilledRect(bb, is_color8, x, y, w, bw, color)
		paintFilledRect(bb, is_color8, x, y + h - bw, w, bw, color)
		paintFilledRect(bb, is_color8, x, y, bw, h, color)
		paintFilledRect(bb, is_color8, x + w - bw, y, bw, h, color)
	end
end

-- Visual grid picker + inline Thickness/Darkness inspector for highlight styles.
-- Draft edits stay local to this widget until the user confirms with "Use style",
-- so Cancel / tap-outside / Back never mutate saved Thickness/Darkness or saved_drawer.
-- Setting the global default style (long-press tile or "Set default" button) writes
-- immediately, matching KOReader's stock hold_callback behavior.
local HighlightStylePicker = InputContainer:extend({
	name = "floatingdictionary_highlight_style_picker",
	styles = nil,              -- ordered array of { id, name, adjustable, fixed_kind, callback, hold_callback }
	selected_id = nil,
	default_style = nil,
	thickness_map = nil,       -- initial LINE_THICKNESS snapshot source
	darkness_map = nil,        -- initial LINE_DARKNESS snapshot source
	thickness_min = 1,
	thickness_max = 20,
	darkness_min = 0.0,
	darkness_max = 1.0,
	draw_custom_shape = nil,   -- function(bb, is_color8, x, y, w, h, drawer, color, thick, dark) -> bool
	sample_color = nil,        -- Blitbuffer color used for lighten / solid_* previews
	border_thickness = nil,
	border_color = nil,
	on_apply = nil,            -- function(selected_entry, dirty_thickness, dirty_darkness)
	on_set_default = nil,      -- function(entry)
	on_open_thickness = nil,   -- function(entry, current_val, on_pick)
	on_open_darkness = nil,    -- function(entry, current_val, on_pick)
	close_callback = nil,
})

function HighlightStylePicker:init()
	self.styles = self.styles or {}
	self.draft_thickness = {}
	self.draft_darkness = {}
	self.dirty_thickness = {}
	self.dirty_darkness = {}
	for _idx, entry in ipairs(self.styles) do
		if entry.adjustable then
			local t = self.thickness_map and self.thickness_map[entry.id]
			if type(t) ~= "number" then
				t = 2
			end
			self.draft_thickness[entry.id] = math.floor(math.max(self.thickness_min, math.min(self.thickness_max, t)) + 0.5)
			local d = self.darkness_map and self.darkness_map[entry.id]
			if type(d) ~= "number" then
				d = 1.0
			end
			self.draft_darkness[entry.id] = roundDarkness(d, self.darkness_min, self.darkness_max)
		end
	end

	self._by_id = {}
	for idx, entry in ipairs(self.styles) do
		self._by_id[entry.id] = { entry = entry, index = idx }
	end
	if not self.selected_id or not self._by_id[self.selected_id] then
		self.selected_id = self.styles[1] and self.styles[1].id or nil
	end

	local sw, sh = Screen:getWidth(), Screen:getHeight()
	self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

	if Device.isTouchDevice and Device:isTouchDevice() then
		self.ges_events = {
			Tap = { GestureRange:new({ ges = "tap", range = self.dimen }) },
			Hold = { GestureRange:new({ ges = "hold", range = self.dimen }) },
			Swipe = { GestureRange:new({ ges = "swipe", range = self.dimen }) },
		}
	end
	if Device.hasKeys and Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
		self.key_events = {
			Close = { { Device.input.group.Back } },
		}
	end

	self.border_thickness = self.border_thickness or C.POPUP_BORDER_THICKNESS_DEFAULT
	self.border_color = self.border_color or Blitbuffer.COLOR_BLACK

	self.f_title = safeGetFace("tfont", 20, "cfont")
	self.f_body = safeGetFace("cfont", 16, "smallinfofont")
	self.f_small = safeGetFace("smallinfofont", 13, "cfont")
	self.f_sample_sm = safeGetFace("noto/NotoSerif-Regular.ttf", 15, "cfont")
	self.f_sample_lg = safeGetFace("noto/NotoSerif-Regular.ttf", 19, "cfont")

	self._widgets = {}
	self._hit_boxes = {}

	-- Compute fixed grid pagination metrics once from screen dimensions so card
	-- height never jumps when flipping between pages or selecting styles.
	self.W = math.min(math.floor(sw * 0.92), S(620))
	self.pad = S(14)
	self.inner_w = self.W - 2 * self.pad
	self.gap = S(6)
	self.tile_w = math.floor((self.inner_w - (COLS - 1) * self.gap) / COLS)
	self.tile_h = math.max(S(48), S(56))

	self.header_h = S(38)
	self.pager_h = S(44)
	self.inspector_preview_h = S(44)
	self.stepper_row_h = S(44)
	self.inspector_gap = S(8)
	self.inspector_h = S(10) + self.inspector_preview_h + self.inspector_gap + 2 * self.stepper_row_h + S(6)
	self.footer_h = S(48)

	local max_h = math.floor(sh * 0.90)
	local base_chrome = 2 * self.pad + self.header_h + S(8) + self.inspector_h + S(10) + self.footer_h + S(6)
	local max_grid_without_pager = max_h - base_chrome
	local max_rows_no_pager = math.max(1, math.min(7, math.floor((max_grid_without_pager + self.gap) / (self.tile_h + self.gap))))
	local total_styles = #self.styles
	local max_rows_all = math.max(1, math.ceil(total_styles / COLS))

	if max_rows_all <= max_rows_no_pager then
		self.rows_per_page = max_rows_all
		self.total_pages = 1
		self.show_pager = false
	else
		local max_grid_with_pager = max_h - base_chrome - self.pager_h - S(4)
		self.rows_per_page = math.max(1, math.min(7, math.floor((max_grid_with_pager + self.gap) / (self.tile_h + self.gap))))
		self.per_page = COLS * self.rows_per_page
		self.total_pages = math.max(1, math.ceil(total_styles / self.per_page))
		self.show_pager = self.total_pages > 1
	end
	self.per_page = COLS * self.rows_per_page
	self.grid_h = self.rows_per_page * self.tile_h + math.max(0, self.rows_per_page - 1) * self.gap

	local pager_block = self.show_pager and (self.pager_h + S(4)) or 0
	self.H = base_chrome + self.grid_h + pager_block
	self.ox = math.floor((sw - self.W) / 2)
	self.oy = math.floor((sh - self.H) / 2)
	self.card = {
		dimen = Geom:new({ x = self.ox, y = self.oy, w = self.W, h = self.H }),
	}

	local info = self.selected_id and self._by_id[self.selected_id]
	self.page = info and (math.floor((info.index - 1) / self.per_page) + 1) or 1

	self:build()
end

function HighlightStylePicker:keep(widget)
	self._widgets[#self._widgets + 1] = widget
	return widget
end

function HighlightStylePicker:freeWidgets()
	for _idx, w in ipairs(self._widgets) do
		if w and w.free then
			pcall(w.free, w)
		end
	end
	self._widgets = {}
end

function HighlightStylePicker:textw(text, face, max_width, color)
	return self:keep(TextWidget:new({
		text = text,
		face = face,
		max_width = max_width,
		fgcolor = color or Blitbuffer.COLOR_BLACK,
		padding = 0,
	}))
end

function HighlightStylePicker:addHitBox(x, y, w, h, on_tap, on_hold)
	self._hit_boxes[#self._hit_boxes + 1] = {
		x = x,
		y = y,
		w = w,
		h = h,
		on_tap = on_tap,
		on_hold = on_hold,
	}
end

function HighlightStylePicker:getSelectedEntry()
	local info = self.selected_id and self._by_id[self.selected_id]
	return info and info.entry or nil
end

function HighlightStylePicker:selectStyle(style_id)
	if not self._by_id[style_id] or self.selected_id == style_id then
		return
	end
	self.selected_id = style_id
	self:rebuild()
end

function HighlightStylePicker:setPage(page)
	local target = math.max(1, math.min(self.total_pages, page))
	if target == self.page then
		return
	end
	self.page = target
	self:rebuild()
end

function HighlightStylePicker:adjustThickness(delta)
	local entry = self:getSelectedEntry()
	if not entry or not entry.adjustable then
		return
	end
	local cur = self.draft_thickness[entry.id] or self.thickness_min
	local next_val = math.floor(math.max(self.thickness_min, math.min(self.thickness_max, cur + delta)) + 0.5)
	if next_val == cur then
		return
	end
	self.draft_thickness[entry.id] = next_val
	self.dirty_thickness[entry.id] = next_val
	self:rebuild()
end

function HighlightStylePicker:setDraftThickness(style_id, value)
	if not self._by_id[style_id] or not self._by_id[style_id].entry.adjustable then
		return
	end
	local clamped = math.floor(math.max(self.thickness_min, math.min(self.thickness_max, value)) + 0.5)
	self.draft_thickness[style_id] = clamped
	self.dirty_thickness[style_id] = clamped
	self:rebuild()
end

function HighlightStylePicker:adjustDarkness(delta)
	local entry = self:getSelectedEntry()
	if not entry or not entry.adjustable then
		return
	end
	local cur = self.draft_darkness[entry.id]
	if type(cur) ~= "number" then
		cur = self.darkness_max
	end
	local next_val = roundDarkness(cur + delta, self.darkness_min, self.darkness_max)
	if next_val == cur then
		return
	end
	self.draft_darkness[entry.id] = next_val
	self.dirty_darkness[entry.id] = next_val
	self:rebuild()
end

function HighlightStylePicker:setDraftDarkness(style_id, value)
	if not self._by_id[style_id] or not self._by_id[style_id].entry.adjustable then
		return
	end
	local clamped = roundDarkness(value, self.darkness_min, self.darkness_max)
	self.draft_darkness[style_id] = clamped
	self.dirty_darkness[style_id] = clamped
	self:rebuild()
end

function HighlightStylePicker:applyDefaultStyle(style_id)
	local info = self._by_id[style_id]
	if not info then
		return
	end
	local entry = info.entry
	if self.on_set_default then
		self.on_set_default(entry)
	end
	self.default_style = style_id
	UIManager:show(Notification:new({
		text = T(_("Default highlight style: %1"), entry.name),
	}))
	self:rebuild()
end

function HighlightStylePicker:confirmApply()
	local entry = self:getSelectedEntry()
	local dirty_thickness = self.dirty_thickness
	local dirty_darkness = self.dirty_darkness
	self:close()
	if self.on_apply then
		self.on_apply(entry, dirty_thickness, dirty_darkness)
	end
end

-- Never compare Blitbuffer cdata colors with `== nil` / `~= nil`: in LuaJIT
-- that invokes ffi/blitbuffer's __eq metamethod and crashes on a nil operand.
function HighlightStylePicker:getSampleFillColor()
	if self.sample_color then
		return self.sample_color
	end
	if Screen.isColorScreen and Screen:isColorScreen() and Blitbuffer.ColorRGB32 then
		-- Soft FloatDict brand sage (#91b5a4) keeps black sample ink legible.
		return Blitbuffer.ColorRGB32(0x91, 0xB5, 0xA4, 0xFF)
	end
	return Blitbuffer.COLOR_GRAY_9 or Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_DARK_GRAY
end

function HighlightStylePicker:paintSample(bb, text_widget, x, y, box_w, box_h, entry, clamp_thick_to)
	local style_id = entry.id
	local sz = text_widget:getSize()
	local pad_x = S(4)
	local sx = x + math.floor((box_w - sz.w) / 2)
	local sy = y + math.max(0, math.floor((box_h - sz.h) / 2) - S(1))
	local rx = math.max(x + S(2), sx - pad_x)
	local rw = math.min(box_w - S(4), sz.w + 2 * pad_x)
	local ry = math.max(y + S(1), sy - S(1))
	local rh = math.min(box_h - S(2), sz.h + S(2))

	local fill_color = self:getSampleFillColor()
	local is_color8 = not fill_color or Blitbuffer.isColor8(fill_color)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local line_gray = Blitbuffer.COLOR_GRAY_4 or Blitbuffer.COLOR_DARK_GRAY or black

	if style_id == "lighten" then
		if not is_color8 and bb.multiplyRectRGB then
			bb:multiplyRectRGB(rx, ry, rw, rh, fill_color)
		elseif is_color8 and bb.darkenRect then
			bb:darkenRect(rx, ry, rw, rh, 0.25)
		else
			paintFilledRect(bb, true, rx, ry, rw, rh, Blitbuffer.COLOR_LIGHT_GRAY or fill_color)
		end
	elseif style_id == "invert" then
		paintFilledRect(bb, Blitbuffer.isColor8(black), rx, ry, rw, rh, black)
	elseif entry.adjustable and self.draw_custom_shape then
		local thick = self.draft_thickness[style_id]
		if clamp_thick_to and type(thick) == "number" then
			thick = math.min(thick, clamp_thick_to)
		end
		local dark = self.draft_darkness[style_id]
		self.draw_custom_shape(bb, is_color8, rx, ry, rw, rh, style_id, fill_color, thick, dark)
	elseif self.draw_custom_shape then
		self.draw_custom_shape(bb, is_color8, rx, ry, rw, rh, style_id, fill_color)
	end

	text_widget.fgcolor = (style_id == "invert") and white or black
	text_widget:paintTo(bb, sx, sy)

	if style_id == "underscore" then
		local line_h = math.max(1, Size.line and Size.line.thick or S(2))
		local line_color = is_color8 and line_gray or fill_color
		paintFilledRect(bb, Blitbuffer.isColor8(line_color), rx, ry + rh - 1, rw, line_h, line_color)
	elseif style_id == "strikeout" then
		local line_h = math.max(1, Size.line and Size.line.medium or S(1))
		local line_color = is_color8 and black or fill_color
		paintFilledRect(bb, Blitbuffer.isColor8(line_color), rx, ry + math.floor(rh * 0.55), rw, line_h, line_color)
	end
end

function HighlightStylePicker:build()
	self:freeWidgets()
	self._hit_boxes = {}
	self._draw_items = {}

	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local bold_border = math.max(2, S(3))
	local tile_r = S(8)
	local sample_text = _("lexicon")

	local y = self.pad

	-- Header
	local title_tw = self:textw(_("Highlight styles"), self.f_title, self.inner_w, black)
	local header_y = y
	local title_y = header_y + math.floor((self.header_h - title_tw:getSize().h) / 2)
	local header_line_y = header_y + self.header_h - 1
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		title_tw:paintTo(bb, ox + self.pad, oy + title_y)
		paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, oy + header_line_y, self.inner_w, 1, light_gray)
	end
	y = header_y + self.header_h + S(8)

	-- 3-column paginated style grid
	local start_idx = (self.page - 1) * self.per_page + 1
	local end_idx = math.min(#self.styles, start_idx + self.per_page - 1)
	local grid_top = y
	local max_tile_thick = math.max(2, S(6))

	for idx = start_idx, end_idx do
		local entry = self.styles[idx]
		local local_idx = idx - start_idx
		local row = math.floor(local_idx / COLS)
		local col = local_idx % COLS
		local tx = self.pad + col * (self.tile_w + self.gap)
		local ty = grid_top + row * (self.tile_h + self.gap)
		local is_selected = (entry.id == self.selected_id)
		local is_default = (entry.id == self.default_style)
		local label_str = is_default and (entry.name .. " ★") or entry.name
		local sample_tw = self:textw(sample_text, self.f_sample_sm, self.tile_w - S(12), black)
		local label_tw = self:textw(label_str, self.f_small, self.tile_w - S(8), is_selected and black or dark_gray)
		local sample_area_h = math.max(S(24), self.tile_h - label_tw:getSize().h - S(8))

		local entry_id = entry.id
		self:addHitBox(
			tx, ty, self.tile_w, self.tile_h,
			function() self:selectStyle(entry_id) end,
			function() self:applyDefaultStyle(entry_id) end
		)

		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ax, ay = ox + tx, oy + ty
			paintRounded(bb, ax, ay, self.tile_w, self.tile_h, white, tile_r)
			self:paintSample(bb, sample_tw, ax, ay + S(2), self.tile_w, sample_area_h, entry, max_tile_thick)
			local lsz = label_tw:getSize()
			label_tw:paintTo(bb, ax + math.floor((self.tile_w - lsz.w) / 2), ay + self.tile_h - lsz.h - S(4))
			paintFrame(bb, ax, ay, self.tile_w, self.tile_h, is_selected and bold_border or thin, is_selected and black or dark_gray, tile_r)
		end
	end
	y = grid_top + self.grid_h

	-- Optional pager row (fixed height when total_pages > 1)
	if self.show_pager then
		y = y + S(4)
		local py = y
		local btn_w = S(56)
		local btn_h = self.pager_h
		local can_prev = self.page > 1
		local can_next = self.page < self.total_pages
		local prev_tw = self:textw("‹", self.f_title, btn_w, can_prev and black or light_gray)
		local next_tw = self:textw("›", self.f_title, btn_w, can_next and black or light_gray)
		local page_tw = self:textw(T(_("%1/%2"), self.page, self.total_pages), self.f_small, self.inner_w - 2 * btn_w, dark_gray)
		local prev_x = self.pad
		local next_x = self.pad + self.inner_w - btn_w

		if can_prev then
			self:addHitBox(prev_x, py, btn_w, btn_h, function() self:setPage(self.page - 1) end)
		end
		if can_next then
			self:addHitBox(next_x, py, btn_w, btn_h, function() self:setPage(self.page + 1) end)
		end

		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local psz = prev_tw:getSize()
			local nsz = next_tw:getSize()
			local csz = page_tw:getSize()
			paintFrame(bb, ox + prev_x, oy + py + S(4), btn_w, btn_h - S(8), thin, can_prev and black or light_gray, S(6))
			prev_tw:paintTo(bb, ox + prev_x + math.floor((btn_w - psz.w) / 2), oy + py + math.floor((btn_h - psz.h) / 2))
			page_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - csz.w) / 2), oy + py + math.floor((btn_h - csz.h) / 2))
			paintFrame(bb, ox + next_x, oy + py + S(4), btn_w, btn_h - S(8), thin, can_next and black or light_gray, S(6))
			next_tw:paintTo(bb, ox + next_x + math.floor((btn_w - nsz.w) / 2), oy + py + math.floor((btn_h - nsz.h) / 2))
		end
		y = y + self.pager_h
	end

	-- Inspector divider + fixed-height inline controls
	y = y + S(10)
	local div_y = y
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintFilledRect(bb, Blitbuffer.isColor8(dark_gray), ox + self.pad, oy + div_y, self.inner_w, thin, dark_gray)
	end
	y = y + S(10)

	local sel = self:getSelectedEntry()
	if sel then
		local is_default = (sel.id == self.default_style)
		local def_label = is_default and ("★ " .. _("Default")) or _("Set default")
		local def_tw = self:textw(def_label, self.f_small, math.floor(self.inner_w * 0.42), is_default and white or black)
		local def_w = math.max(S(96), def_tw:getSize().w + S(20))
		local def_h = self.inspector_preview_h
		local def_x = self.pad + self.inner_w - def_w
		local prev_w = self.inner_w - def_w - S(10)
		local prev_y = y

		local lg_sample = self:textw(sample_text, self.f_sample_lg, prev_w - S(12), black)
		local sel_id = sel.id
		if not is_default then
			self:addHitBox(def_x, prev_y, def_w, def_h, function() self:applyDefaultStyle(sel_id) end)
		end

		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local px, py = ox + self.pad, oy + prev_y
			paintRounded(bb, px, py, prev_w, def_h, white, S(8))
			paintFrame(bb, px, py, prev_w, def_h, thin, dark_gray, S(8))
			self:paintSample(bb, lg_sample, px, py, prev_w, def_h, sel, nil)

			local bx, by = ox + def_x, oy + prev_y
			if is_default then
				paintRounded(bb, bx, by, def_w, def_h, black, S(8))
			else
				paintRounded(bb, bx, by, def_w, def_h, white, S(8))
				paintFrame(bb, bx, by, def_w, def_h, thin, black, S(8))
			end
			local dsz = def_tw:getSize()
			def_tw:paintTo(bb, bx + math.floor((def_w - dsz.w) / 2), by + math.floor((def_h - dsz.h) / 2))
		end

		y = y + self.inspector_preview_h + self.inspector_gap

		if sel.adjustable then
			local thick_val = self.draft_thickness[sel.id] or 2
			local dark_val = self.draft_darkness[sel.id]
			if type(dark_val) ~= "number" then
				dark_val = 1.0
			end
			local dark_pct = math.floor(dark_val * 100 + 0.5)

			self:buildStepperRow(
				y,
				_("Thickness"),
				T(_("%1 px"), thick_val),
				thick_val > self.thickness_min,
				thick_val < self.thickness_max,
				function() self:adjustThickness(-THICKNESS_STEP) end,
				function() self:adjustThickness(THICKNESS_STEP) end,
				function()
					if self.on_open_thickness then
						self.on_open_thickness(sel, thick_val, function(v)
							self:setDraftThickness(sel.id, v)
						end)
					end
				end
			)
			y = y + self.stepper_row_h

			self:buildStepperRow(
				y,
				_("Darkness"),
				T(_("%1 %"), dark_pct),
				dark_val > self.darkness_min + 0.001,
				dark_val < self.darkness_max - 0.001,
				function() self:adjustDarkness(-DARKNESS_STEP) end,
				function() self:adjustDarkness(DARKNESS_STEP) end,
				function()
					if self.on_open_darkness then
						self.on_open_darkness(sel, dark_val, function(v)
							self:setDraftDarkness(sel.id, v)
						end)
					end
				end
			)
			y = y + self.stepper_row_h
		else
			local note_text = sel.fixed_kind == "solid"
				and _("Fixed stripe density")
				or _("Fixed KOReader style")
			local note_tw = self:textw(note_text, self.f_small, self.inner_w, dark_gray)
			local note_area_h = 2 * self.stepper_row_h
			local note_y = y + math.floor((note_area_h - note_tw:getSize().h) / 2)
			self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
				local nsz = note_tw:getSize()
				note_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - nsz.w) / 2), oy + note_y)
			end
			y = y + note_area_h
		end
	else
		y = y + self.inspector_h - S(10)
	end

	-- Footer: Cancel / Use style
	y = y + S(12)
	local btn_gap = S(10)
	local fw = math.floor((self.inner_w - btn_gap) / 2)
	local fw_r = self.inner_w - btn_gap - fw
	local fx_l = self.pad
	local fx_r = self.pad + fw + btn_gap
	local fy = y
	local fh = self.footer_h
	local cancel_tw = self:textw(_("Cancel"), self.f_body, fw - S(12), black)
	local apply_tw = self:textw(_("Use style"), self.f_body, fw_r - S(12), white)

	self:addHitBox(fx_l, fy, fw, fh, function() self:onClose() end)
	self:addHitBox(fx_r, fy, fw_r, fh, function() self:confirmApply() end)

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local lx, rx, by = ox + fx_l, ox + fx_r, oy + fy
		paintRounded(bb, lx, by, fw, fh, white, S(8))
		paintFrame(bb, lx, by, fw, fh, thin, black, S(8))
		local csz = cancel_tw:getSize()
		cancel_tw:paintTo(bb, lx + math.floor((fw - csz.w) / 2), by + math.floor((fh - csz.h) / 2))

		paintRounded(bb, rx, by, fw_r, fh, black, S(8))
		local asz = apply_tw:getSize()
		apply_tw:paintTo(bb, rx + math.floor((fw_r - asz.w) / 2), by + math.floor((fh - asz.h) / 2))
	end
end

function HighlightStylePicker:buildStepperRow(y, label_text, value_text, can_dec, can_inc, on_dec, on_inc, on_tap_val)
	local black = Blitbuffer.COLOR_BLACK
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local row_h = self.stepper_row_h
	local btn_w = S(46)
	local btn_h = row_h - S(6)
	local by_off = y + S(3)
	local val_w = S(78)
	local ctrl_gap = S(4)
	local ctrl_w = 2 * btn_w + val_w + 2 * ctrl_gap
	local label_w = self.inner_w - ctrl_w - S(8)
	local dec_x = self.pad + self.inner_w - ctrl_w
	local val_x = dec_x + btn_w + ctrl_gap
	local inc_x = val_x + val_w + ctrl_gap

	local label_tw = self:textw(label_text, self.f_body, label_w, black)
	local dec_tw = self:textw("−", self.f_title, btn_w, can_dec and black or light_gray)
	local val_tw = self:textw(value_text, self.f_body, val_w - S(6), black)
	local inc_tw = self:textw("+", self.f_title, btn_w, can_inc and black or light_gray)

	if can_dec then
		self:addHitBox(dec_x, y, btn_w, row_h, on_dec)
	end
	if on_tap_val then
		self:addHitBox(val_x, y, val_w, row_h, on_tap_val)
	end
	if can_inc then
		self:addHitBox(inc_x, y, btn_w, row_h, on_inc)
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local lsz = label_tw:getSize()
		label_tw:paintTo(bb, ox + self.pad, oy + y + math.floor((row_h - lsz.h) / 2))

		paintFrame(bb, ox + dec_x, oy + by_off, btn_w, btn_h, thin, can_dec and black or light_gray, S(6))
		local dsz = dec_tw:getSize()
		dec_tw:paintTo(bb, ox + dec_x + math.floor((btn_w - dsz.w) / 2), oy + by_off + math.floor((btn_h - dsz.h) / 2))

		paintFrame(bb, ox + val_x, oy + by_off, val_w, btn_h, thin, dark_gray, S(6))
		local vsz = val_tw:getSize()
		val_tw:paintTo(bb, ox + val_x + math.floor((val_w - vsz.w) / 2), oy + by_off + math.floor((btn_h - vsz.h) / 2))

		paintFrame(bb, ox + inc_x, oy + by_off, btn_w, btn_h, thin, can_inc and black or light_gray, S(6))
		local isz = inc_tw:getSize()
		inc_tw:paintTo(bb, ox + inc_x + math.floor((btn_w - isz.w) / 2), oy + by_off + math.floor((btn_h - isz.h) / 2))
	end
end

function HighlightStylePicker:rebuild()
	self:build()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen, true
	end)
end

function HighlightStylePicker:paintTo(bb, x, y)
	local ox = (x or 0) + self.ox
	local oy = (y or 0) + self.oy
	paintRounded(bb, ox, oy, self.W, self.H, Blitbuffer.COLOR_WHITE, C.CARD_RADIUS)
	for _idx, draw_fn in ipairs(self._draw_items) do
		draw_fn(bb, ox, oy)
	end
	paintFrame(bb, ox, oy, self.W, self.H, self.border_thickness, self.border_color, C.CARD_RADIUS)
end

function HighlightStylePicker:hitTest(ges)
	local pos = ges and ges.pos
	if not pos then
		return nil, false
	end
	if self.card and self.card.dimen and pos:notIntersectWith(self.card.dimen) then
		return nil, false
	end
	local lx = pos.x - self.ox
	local ly = pos.y - self.oy
	for idx = #self._hit_boxes, 1, -1 do
		local b = self._hit_boxes[idx]
		if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then
			return b, true
		end
	end
	return nil, true
end

function HighlightStylePicker:onTap(_arg, ges)
	local box, inside = self:hitTest(ges)
	if not inside then
		return self:onClose()
	end
	if box and box.on_tap then
		box.on_tap()
	end
	return true
end

function HighlightStylePicker:onHold(_arg, ges)
	local box, inside = self:hitTest(ges)
	if inside and box and box.on_hold then
		box.on_hold()
	end
	return true
end

function HighlightStylePicker:onSwipe(_arg, ges)
	if not self.show_pager then
		return true
	end
	local inside = select(2, self:hitTest(ges))
	if not inside then
		return true
	end
	local dir = ges and ges.direction
	if dir == "west" then
		self:setPage(self.page + 1)
	elseif dir == "east" then
		self:setPage(self.page - 1)
	end
	return true
end

function HighlightStylePicker:onShow()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end

function HighlightStylePicker:onClose()
	self:close()
	return true
end

function HighlightStylePicker:close()
	if self._closed then
		return
	end
	self._closed = true
	UIManager:close(self)
	if self.close_callback then
		self.close_callback()
	end
end

function HighlightStylePicker:onCloseWidget()
	self._closed = true
	self:freeWidgets()
	UIManager:setDirty(self, function()
		return "partial", self.card.dimen
	end)
end

return HighlightStylePicker
