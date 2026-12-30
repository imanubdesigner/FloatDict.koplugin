local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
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

local AppearanceSettings = requireLocal("modules/appearance_settings")
local C = requireLocal("modules/constants")
local L10n = requireLocal("l10n")
local PickerUI = requireLocal("modules/picker_ui")
local Styles = requireLocal("modules/styles")
local _ = L10n.gettext
local Screen = Device.screen

local S = PickerUI.S
local safeGetFace = PickerUI.safeGetFace
local paintFilledRect = PickerUI.paintFilledRect
local paintRounded = PickerUI.paintRounded
local paintFrame = PickerUI.paintFrame
local paintCheckbox = PickerUI.paintCheckbox
local flushSettings = PickerUI.flushSettings

local function paintDashedFrame(bb, x, y, w, h, thick, color, dash, gap)
	local is_c8 = Blitbuffer.isColor8(color)
	local step = dash + gap
	for dx = 0, w - 1, step do
		local seg = math.min(dash, w - dx)
		paintFilledRect(bb, is_c8, x + dx, y, seg, thick, color)
		paintFilledRect(bb, is_c8, x + dx, y + h - thick, seg, thick, color)
	end
	for dy = 0, h - 1, step do
		local seg = math.min(dash, h - dy)
		paintFilledRect(bb, is_c8, x, y + dy, thick, seg, color)
		paintFilledRect(bb, is_c8, x + w - thick, y + dy, thick, seg, color)
	end
end

local function roundDarkness(value)
	local clamped = math.max(C.POPUP_BORDER_DARKNESS_MIN, math.min(C.POPUP_BORDER_DARKNESS_MAX, value))
	return math.floor(clamped * 10 + 0.5) / 10
end

local function findFontSizeIndex(size)
	for i, candidate in ipairs(C.POPUP_FONT_SIZES) do
		if candidate == size then
			return i
		end
	end
	return 1
end

-- Visual editor for popup appearance with a live wireframe preview of the card
-- (style corners/bars, Near/Edge position, proportional height, real border
-- thickness/darkness, scaled sample word, and Minimal mode), inline segmented
-- controls for Style/Position, and -/value/+ steppers (tap value -> SpinWidget).
-- Changes apply directly through the plugin's existing setters and flush once on close.
local PopupAppearanceEditor = InputContainer:extend({
	name = "floatingdictionary_popup_appearance_editor",
	get_style = nil,
	set_style = nil,
	get_position = nil,
	set_position = nil,
	is_minimal = nil,
	set_minimal = nil,
	is_fixed_height = nil,
	set_fixed_height = nil,
	is_animations_enabled = nil,
	set_animations_enabled = nil,
	is_breadcrumbs_enabled = nil,
	set_breadcrumbs_enabled = nil,
	get_card_height = nil,
	set_card_height = nil,
	get_font_size = nil,
	set_font_size = nil,
	get_border_thickness = nil,
	set_border_thickness = nil,
	get_border_darkness = nil,
	set_border_darkness = nil,
	get_border_color = nil,
	get_corners = nil,
	set_corners = nil,
	get_kindle_top_height = nil,
	set_kindle_top_height = nil,
	get_kindle_bottom_height = nil,
	set_kindle_bottom_height = nil,
	get_active_font_face_info = nil, -- optional function() -> filename, faceindex
	on_open_dialog = nil,            -- function(kind, editor)
	on_open_buttons = nil,           -- optional function() triggered by footer "Buttons & Icons…"
	on_close = nil,
})

function PopupAppearanceEditor:init()
	local sw, sh = Screen:getWidth(), Screen:getHeight()
	self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

	if Device.isTouchDevice and Device:isTouchDevice() then
		self.ges_events = {
			Tap = { GestureRange:new({ ges = "tap", range = self.dimen }) },
		}
	end
	if Device.hasKeys and Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
		self.key_events = {
			Close = { { Device.input.group.Back } },
		}
	end

	self.f_title = safeGetFace("tfont", 19, "cfont")
	self.f_body = safeGetFace("cfont", 16, "smallinfofont")
	self.f_small = safeGetFace("smallinfofont", 13, "cfont")
	self.f_seg = safeGetFace("smallinfofont", 12, "cfont")

	self._widgets = {}
	self._hit_boxes = {}
	self._draw_items = {}

	self.W = math.min(math.floor(sw * 0.92), S(620))
	self.pad = S(10)
	self.inner_w = self.W - 2 * self.pad
	self.header_h = S(36)
	self.preview_h = S(130)
	self.hint_h = S(18) -- taken from the preview: total height unchanged
	self.seg_h = S(34)
	self.toggle_h = S(44)
	self.row_h = S(44)
	self.footer_h = S(46)
	self.max_h = math.floor(sh * 0.94)

	-- Fixed outer geometry sized for the tallest state (6 steppers + Corners
	-- row) so switching styles or toggling Minimal mode never resizes or
	-- ghosts. On short screens the preview gives up height first so no row
	-- is clipped.
	local overflow = self:computeCardHeight(7) - self.max_h
	if overflow > 0 then
		self.preview_h = math.max(S(78), self.preview_h - overflow)
	end
	self.H = math.min(self.max_h, self:computeCardHeight(7))
	self.ox = math.floor((sw - self.W) / 2)
	self.oy = math.floor((sh - self.H) / 2)
	self.card = {
		dimen = Geom:new({ x = self.ox, y = self.oy, w = self.W, h = self.H }),
	}

	self:build()
end

function PopupAppearanceEditor:keep(widget)
	self._widgets[#self._widgets + 1] = widget
	return widget
end

function PopupAppearanceEditor:freeWidgets()
	for _idx, w in ipairs(self._widgets) do
		if w and w.free then
			pcall(w.free, w)
		end
	end
	self._widgets = {}
end

function PopupAppearanceEditor:textw(text, face, max_width, color)
	return self:keep(TextWidget:new({
		text = text,
		face = face,
		max_width = max_width,
		fgcolor = color or Blitbuffer.COLOR_BLACK,
		padding = 0,
	}))
end

function PopupAppearanceEditor:addHitBox(x, y, w, h, on_tap)
	if on_tap then
		self._hit_boxes[#self._hit_boxes + 1] = {
			x = x,
			y = y,
			w = w,
			h = h,
			on_tap = on_tap,
		}
	end
end

function PopupAppearanceEditor:computeCardHeight(stepper_count)
	return 2 * self.pad
		+ self.header_h + S(6)
		+ self.preview_h + S(6)
		+ self.seg_h + S(6)
		+ self.seg_h + self.hint_h + S(4)
		+ 2 * self.toggle_h + S(4)
		+ stepper_count * self.row_h
		+ S(8) + self.footer_h
end

function PopupAppearanceEditor:buildSegmented(y, h, options, disabled, x_override, w_override)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_fg = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local r = S(8)
	local n = #options
	local seg_w = w_override or self.inner_w
	local cell_w = math.floor(seg_w / n)
	local x0 = x_override or self.pad
	local labels = {}

	for i, opt in ipairs(options) do
		local sx = x0 + (i - 1) * cell_w
		local sw = (i == n) and (seg_w - (n - 1) * cell_w) or cell_w
		local opt_disabled = disabled or opt.disabled
		local fg = opt.selected and white or (opt_disabled and disabled_fg or black)
		labels[i] = self:textw(opt.text, self.f_seg, sw - S(6), fg)
		if not opt_disabled and opt.on_tap then
			self:addHitBox(sx, y, sw, h, opt.on_tap)
		end
	end

	local seg_y = y
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + x0, oy + seg_y, seg_w, h, white, r)
		for i, opt in ipairs(options) do
			local sx = ox + x0 + (i - 1) * cell_w
			local sw = (i == n) and (seg_w - (n - 1) * cell_w) or cell_w
			local opt_disabled = disabled or opt.disabled
			if opt.selected then
				local fill = opt_disabled and dark_gray or black
				if i == 1 or i == n then
					paintRounded(bb, sx, oy + seg_y, sw, h, fill, r)
					local half = math.floor(sw / 2)
					if i == 1 and n > 1 then
						paintFilledRect(bb, Blitbuffer.isColor8(fill), sx + half, oy + seg_y, sw - half, h, fill)
					elseif i == n and n > 1 then
						paintFilledRect(bb, Blitbuffer.isColor8(fill), sx, oy + seg_y, half, h, fill)
					end
				else
					paintFilledRect(bb, Blitbuffer.isColor8(fill), sx, oy + seg_y, sw, h, fill)
				end
			end
			if i > 1 then
				local sep_c = disabled and disabled_fg or dark_gray
				paintFilledRect(bb, Blitbuffer.isColor8(sep_c), sx, oy + seg_y, thin, h, sep_c)
			end
			local tw = labels[i]
			local tsz = tw:getSize()
			tw:paintTo(bb, sx + math.floor((sw - tsz.w) / 2), oy + seg_y + math.floor((h - tsz.h) / 2))
		end
		paintFrame(bb, ox + x0, oy + seg_y, seg_w, h, thin, disabled and disabled_fg or black, r)
	end

	return y + h
end

function PopupAppearanceEditor:buildWireframePreview(y, style_id, pos_mode, minimal, ratio, font_pt, border_thick, border_color, top_bar_h, bot_bar_h, fixed_height, corner_mode)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local mid_gray = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or mid_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local layout = Styles.getPopupStyleLayout(style_id)
	local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
	local is_kobo_compact = (style_id == C.POPUP_STYLE_KOBO_COMPACT)
	local is_kobo = (style_id == C.POPUP_STYLE_KOBO)
	local is_top = (pos_mode == C.POPUP_POSITION_TOP)
	local is_center = (pos_mode == C.POPUP_POSITION_CENTER)
	local is_bottom = (pos_mode == C.POPUP_POSITION_BOTTOM)
	local is_near = (pos_mode == C.POPUP_POSITION_NEAR_WORD) and not is_kindle
	local is_auto_edge = (pos_mode == C.POPUP_POSITION_SCREEN_EDGE)
	local is_edge = is_auto_edge or is_top or is_bottom or (is_kindle and not is_center)
	-- Screen edge is drawn with a selection low on the page, so the card docks
	-- at the top and reads differently from Bottom.
	local docked_top = is_top or is_auto_edge

	local px = self.pad
	local py = y
	local pw = self.inner_w
	local ph = self.preview_h
	local outer_r = S(8)

	local side_inset = is_kindle and 0 or (is_kobo or is_kobo_compact) and S(10) or S(16)
	local card_w = pw - 2 * side_inset
	local resolved_r = Styles.resolveCardRadius(style_id, corner_mode)
	local card_r = (resolved_r > 0) and math.min(S(10), resolved_r) or 0
	local draw_thick = math.max(0, math.min(S(8), border_thick))
	local is_tall_band = ratio >= C.CARD_FULLSCREEN_CLOSE_RATIO
	local top_border_h, bot_border_h, side_border_w
	if layout.top_border_only then
		side_border_w = 0
		if is_center then
			top_border_h = draw_thick
			bot_border_h = draw_thick
		elseif docked_top and not is_tall_band then
			top_border_h = 0
			bot_border_h = draw_thick
		else
			top_border_h = draw_thick
			bot_border_h = 0
		end
	else
		side_border_w = draw_thick
		top_border_h = draw_thick
		bot_border_h = draw_thick
	end
	local pad_x = S(12) + side_border_w
	local top_h = (is_kindle and not minimal) and math.max(S(18), math.min(S(30), math.floor(top_bar_h * 0.50))) or 0
	local bot_h = (is_kindle and not minimal) and math.max(S(16), math.min(S(28), math.floor(bot_bar_h * 0.44))) or 0
	local std_bar_h = (not minimal and not is_kindle and not is_kobo_compact) and S(16) or 0

	local kindle_tab_face = safeGetFace("smalltfont", 11, "cfont")
	local kindle_dict_tw = (top_h > 0) and self:textw(_("Dictionary"), kindle_tab_face, math.floor(card_w * 0.42), black) or nil
	local kindle_arrow_face = safeGetFace("tfont", 13, "cfont")
	local kindle_left_tw = (bot_h > 0) and self:textw(">", kindle_arrow_face, math.floor(card_w / 2), black) or nil
	local kindle_right_tw = (bot_h > 0) and self:textw("<", kindle_arrow_face, math.floor(card_w / 2), black) or nil

	local preview_word_pt = math.max(11, math.min(20, math.floor(font_pt * 0.68 + 0.5)))
	local preview_def_pt = math.max(9, math.min(15, math.floor(font_pt * 0.50 + 0.5)))
	local font_file, font_idx
	if self.get_active_font_face_info then
		font_file, font_idx = self.get_active_font_face_info()
	end
	local word_face = safeGetFace(font_file or "tfont", preview_word_pt, "cfont", font_idx)
	local def_face = safeGetFace(font_file or "cfont", preview_def_pt, "cfont", font_idx)
	local max_text_w = math.max(S(30), card_w - 2 * side_border_w - S((is_kobo_compact and not minimal) and 68 or 24))
	local word_tw = self:textw(_("lexicon"), word_face, max_text_w, black)
	local def_tw = self:textw(_("n. words of a language"), def_face, math.max(S(30), card_w - 2 * pad_x), dark_gray)

	local wsz = word_tw:getSize()
	local dsz = def_tw:getSize()
	local content_min_h = wsz.h + dsz.h + S(16) + top_h + bot_h + std_bar_h + ((not minimal and not is_kindle) and S(6) or 0) + top_border_h + bot_border_h
	local min_card_h = math.max(S(minimal and 50 or 72), content_min_h)
	local edge_px = is_kindle and 0 or math.max(1, math.floor(ph * 0.012 + 0.5))
	local top_margin_px = is_tall_band and math.max(edge_px, S(5)) or edge_px
	local bot_margin_px = edge_px
	local max_card_h = math.max(1, ph - top_margin_px - bot_margin_px)
	local prop_h = math.min(math.max(1, math.floor(ph * ratio) - bot_margin_px), max_card_h)
	local min_eff_card_h = math.min(max_card_h, min_card_h)
	local card_h = math.max(min_eff_card_h, math.min(max_card_h, prop_h))
	local card_x = px + side_inset
	local card_y
	-- Sample selected word, shown only for the two modes that depend on it
	-- (omitted when all positions are locked or when the preview is too short
	-- to keep min_eff_card_h without overflowing inner text).
	local mark_h, mark_gap = S(8), S(4)
	local mark_y
	if is_near and ratio < C.POSITION_LOCK_CARD_RATIO then
		local room_above = py + ph - bot_margin_px - min_eff_card_h - mark_h - mark_gap
		if room_above >= py + top_margin_px then
			mark_y = math.min(py + top_margin_px + S(6), room_above)
			card_h = math.max(min_eff_card_h, math.min(card_h, py + ph - bot_margin_px - mark_y - mark_h - mark_gap))
		end
	end
	if mark_y and is_near then
		card_y = mark_y + mark_h + mark_gap
	elseif docked_top then
		card_y = py + top_margin_px
	elseif is_edge then
		card_y = py + ph - bot_margin_px - card_h
	else
		card_y = py + top_margin_px + math.floor((max_card_h - card_h) / 2)
	end

	local max_box_h = card_h
	local max_box_y = card_y
	local show_max_outline = (not fixed_height) and (max_box_h > min_eff_card_h)
	if show_max_outline then
		card_h = min_eff_card_h
		if (mark_y and is_near) or docked_top then
			card_y = max_box_y
		elseif is_edge then
			card_y = max_box_y + max_box_h - card_h
		else
			card_y = max_box_y + math.floor((max_box_h - card_h) / 2)
		end
	end

	if is_auto_edge and ratio < C.POSITION_LOCK_CARD_RATIO then
		local below = py + top_margin_px + max_box_h + mark_gap
		if below + mark_h <= py + ph - bot_margin_px then
			mark_y = math.max(below, py + math.floor(ph * 0.78))
			mark_y = math.min(mark_y, py + ph - bot_margin_px - mark_h)
		end
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local bx, by = ox + px, oy + py
		-- Clean empty simulated screen backdrop (no fake book lines)
		paintRounded(bb, bx, by, pw, ph, light_gray, outer_r)

		local cx, cy = ox + card_x, oy + card_y
		if mark_y then
			paintRounded(bb, cx + S(24), oy + mark_y, S(46), mark_h, black, S(2))
		end
		if show_max_outline then
			paintDashedFrame(bb, cx, oy + max_box_y, card_w, max_box_h, thin, dark_gray, S(4), S(3))
		end
		-- Subtle drop shadow on floating cards (not full-bleed Kindle, edge-docked, or tall band)
		if not is_edge and not is_kindle and not is_tall_band then
			local sh_off = math.max(2, S(3))
			paintRounded(bb, cx + sh_off, cy + sh_off, card_w, card_h, mid_gray, card_r)
		end

		paintRounded(bb, cx, cy, card_w, card_h, white, card_r)

		local inner_top = cy + math.max(S(6), top_border_h + S(4))
		local inner_bottom = cy + card_h - math.max(S(6), bot_border_h + S(4))

		-- Kindle top tab bar: bold "Dictionary" underlined + mini icon slots on right
		if top_h > 0 and kindle_dict_tw then
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), cx, cy + top_border_h, card_w, top_h, light_gray)
			local dtsz = kindle_dict_tw:getSize()
			local dt_x = cx + S(12)
			local dt_y = cy + top_border_h + math.floor((top_h - dtsz.h) / 2) - S(1)
			kindle_dict_tw:paintTo(bb, dt_x, dt_y)
			local ul_h = math.max(2, S(2))
			paintFilledRect(bb, Blitbuffer.isColor8(black), dt_x, cy + top_border_h + top_h - ul_h, dtsz.w, ul_h, black)

			local icon_w, icon_h, icon_gap = S(10), S(8), S(12)
			local icons_end_x = cx + card_w - S(12)
			local icons_start_limit = dt_x + dtsz.w + S(14)
			local icon_y = cy + top_border_h + math.floor((top_h - icon_h) / 2)
			for i = 0, 3 do
				local ix = icons_end_x - icon_w - i * (icon_w + icon_gap)
				if ix >= icons_start_limit then
					paintRounded(bb, ix, icon_y, icon_w, icon_h, dark_gray, S(2))
				end
			end
			paintFilledRect(bb, Blitbuffer.isColor8(mid_gray), cx, cy + top_border_h + top_h, card_w, thin, mid_gray)
			inner_top = cy + top_border_h + top_h + S(5)
		end

		-- Bottom bar region (Kindle: ">" left half and "<" right half; Classic/Kobo: action bar)
		if bot_h > 0 and kindle_left_tw and kindle_right_tw then
			local bar_y = cy + card_h - bot_border_h - bot_h
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), cx, bar_y, card_w, bot_h, light_gray)
			paintFilledRect(bb, Blitbuffer.isColor8(mid_gray), cx, bar_y, card_w, thin, mid_gray)
			local half_w = math.floor(card_w / 2)
			local lsz = kindle_left_tw:getSize()
			local rsz = kindle_right_tw:getSize()
			kindle_left_tw:paintTo(bb, cx + math.floor((half_w - lsz.w) / 2), bar_y + math.floor((bot_h - lsz.h) / 2))
			kindle_right_tw:paintTo(bb, cx + half_w + math.floor((card_w - half_w - rsz.w) / 2), bar_y + math.floor((bot_h - rsz.h) / 2))
			inner_bottom = bar_y - S(4)
		elseif std_bar_h > 0 then
			local bar_y = cy + card_h - std_bar_h - bot_border_h
			local bar_inner_w = math.max(1, card_w - 2 * side_border_w)
			paintFilledRect(bb, Blitbuffer.isColor8(mid_gray), cx + side_border_w, bar_y, bar_inner_w, thin, mid_gray)
			if style_id == C.POPUP_STYLE_CLASSIC then
				local btn_count = 5
				local step = math.floor(bar_inner_w / btn_count)
				for i = 1, btn_count - 1 do
					paintFilledRect(bb, Blitbuffer.isColor8(mid_gray), cx + side_border_w + i * step, bar_y, thin, std_bar_h, mid_gray)
				end
				for i = 0, btn_count - 1 do
					local slot_cx = cx + side_border_w + i * step + math.floor((step - S(8)) / 2)
					paintRounded(bb, slot_cx, bar_y + math.floor((std_bar_h - S(6)) / 2), S(8), S(6), dark_gray, S(2))
				end
			else
				for i = 0, 3 do
					paintRounded(bb, cx + pad_x + i * S(20), bar_y + math.floor((std_bar_h - S(7)) / 2), S(10), S(7), dark_gray, S(2))
				end
			end
			inner_bottom = bar_y - S(4)
		end

		-- Headword + inline header buttons for Kobo Compact
		if is_kobo_compact and not minimal then
			for i = 0, 2 do
				paintRounded(bb, cx + card_w - side_border_w - S(18) - i * S(15), inner_top + math.floor((wsz.h - S(8)) / 2), S(10), S(8), dark_gray, S(2))
			end
		end
		if inner_top + wsz.h <= inner_bottom then
			word_tw:paintTo(bb, cx + pad_x, inner_top)
			inner_top = inner_top + wsz.h + S(3)
		end

		-- Divider under headword (Classic, Kobo, Kobo Compact)
		if not minimal and not is_kindle and inner_top + thin < inner_bottom then
			paintFilledRect(bb, Blitbuffer.isColor8(mid_gray), cx + pad_x, inner_top, math.max(1, card_w - 2 * pad_x), thin, mid_gray)
			inner_top = inner_top + S(4)
		end

		-- Real scaled definition line
		if inner_top + dsz.h <= inner_bottom then
			def_tw:paintTo(bb, cx + pad_x, inner_top)
		end

		-- Card border (top_border_only for Kindle: bottom edge when pinned top
		-- below 85%, both rules when centered, top edge otherwise; full frame
		-- for Classic/Kobo/Kobo Compact)
		if draw_thick > 0 then
			if layout.top_border_only then
				if top_border_h > 0 then
					paintFilledRect(bb, Blitbuffer.isColor8(border_color), cx, cy, card_w, top_border_h, border_color)
				end
				if bot_border_h > 0 then
					paintFilledRect(bb, Blitbuffer.isColor8(border_color), cx, cy + card_h - bot_border_h, card_w, bot_border_h, border_color)
				end
			else
				paintFrame(bb, cx, cy, card_w, card_h, draw_thick, border_color, card_r)
			end
		end
		paintFrame(bb, bx, by, pw, ph, thin, dark_gray, outer_r)
	end

	return y + ph
end

function PopupAppearanceEditor:buildStepperRow(y, label_text, value_text, can_dec, can_inc, on_dec, on_inc, on_tap_val, row_disabled)
	local black = Blitbuffer.COLOR_BLACK
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_arrow = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local row_h = self.row_h
	local btn_w = S(44)
	local btn_h = row_h - S(8)
	local by_off = y + S(4)
	local val_w = S(78)
	local ctrl_gap = S(4)
	local ctrl_w = 2 * btn_w + val_w + 2 * ctrl_gap
	local label_w = math.max(S(40), self.inner_w - ctrl_w - S(8))
	local dec_x = self.pad + self.inner_w - ctrl_w
	local val_x = dec_x + btn_w + ctrl_gap
	local inc_x = val_x + val_w + ctrl_gap

	local dec_active = (not row_disabled) and can_dec
	local inc_active = (not row_disabled) and can_inc
	local fg = row_disabled and disabled_arrow or black
	local val_border = row_disabled and disabled_arrow or dark_gray

	local label_tw = self:textw(label_text, self.f_body, label_w, fg)
	local dec_tw = self:textw("−", self.f_title, btn_w, dec_active and black or disabled_arrow)
	local val_tw = self:textw(value_text, self.f_small, val_w - S(6), fg)
	local inc_tw = self:textw("+", self.f_title, btn_w, inc_active and black or disabled_arrow)

	if dec_active then
		self:addHitBox(dec_x, y, btn_w, row_h, on_dec)
	end
	if (not row_disabled) and on_tap_val then
		self:addHitBox(val_x, y, val_w, row_h, on_tap_val)
	end
	if inc_active then
		self:addHitBox(inc_x, y, btn_w, row_h, on_inc)
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local lsz = label_tw:getSize()
		label_tw:paintTo(bb, ox + self.pad, oy + y + math.floor((row_h - lsz.h) / 2))

		paintFrame(bb, ox + dec_x, oy + by_off, btn_w, btn_h, thin, dec_active and black or disabled_arrow, S(6))
		local dsz = dec_tw:getSize()
		dec_tw:paintTo(bb, ox + dec_x + math.floor((btn_w - dsz.w) / 2), oy + by_off + math.floor((btn_h - dsz.h) / 2))

		paintFrame(bb, ox + val_x, oy + by_off, val_w, btn_h, thin, val_border, S(6))
		local vsz = val_tw:getSize()
		val_tw:paintTo(bb, ox + val_x + math.floor((val_w - vsz.w) / 2), oy + by_off + math.floor((btn_h - vsz.h) / 2))

		paintFrame(bb, ox + inc_x, oy + by_off, btn_w, btn_h, thin, inc_active and black or disabled_arrow, S(6))
		local isz = inc_tw:getSize()
		inc_tw:paintTo(bb, ox + inc_x + math.floor((btn_w - isz.w) / 2), oy + by_off + math.floor((btn_h - isz.h) / 2))
	end
end

function PopupAppearanceEditor:buildSegmentedRow(y, label_text, options, row_disabled)
	local black = Blitbuffer.COLOR_BLACK
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_fg = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local row_h = self.row_h
	local ctrl_h = row_h - S(8)
	local ctrl_w = math.min(math.floor(self.inner_w * 0.62), S(310))
	local ctrl_x = self.pad + self.inner_w - ctrl_w
	local label_w = math.max(S(40), self.inner_w - ctrl_w - S(8))
	local label_tw = self:textw(label_text, self.f_body, label_w, row_disabled and disabled_fg or black)

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local lsz = label_tw:getSize()
		label_tw:paintTo(bb, ox + self.pad, oy + y + math.floor((row_h - lsz.h) / 2))
	end
	self:buildSegmented(y + S(4), ctrl_h, options, row_disabled, ctrl_x, ctrl_w)
end

function PopupAppearanceEditor:build()
	self:freeWidgets()
	self._hit_boxes = {}
	self._draw_items = {}

	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray

	local style_id = self.get_style and self.get_style() or C.POPUP_STYLE_DEFAULT
	local is_kindle = (style_id == C.POPUP_STYLE_KINDLE)
	local pos_mode = self.get_position and self.get_position() or C.POPUP_POSITION_NEAR_WORD
	local minimal = self.is_minimal and self.is_minimal() or false
	local fixed_height = self.is_fixed_height and self.is_fixed_height() or false
	local animations = self.is_animations_enabled and self.is_animations_enabled() or false
	local breadcrumbs = self.is_breadcrumbs_enabled == nil and true or (self.is_breadcrumbs_enabled() and true or false)
	local ratio = self.get_card_height and self.get_card_height() or C.PANEL_MAX_HEIGHT_RATIO
	local ratio_pct = math.floor(ratio * 100 + 0.5)
	local font_pt = self.get_font_size and self.get_font_size() or C.POPUP_FONT_SIZE_DEFAULT
	local border_thick = self.get_border_thickness and self.get_border_thickness() or C.POPUP_BORDER_THICKNESS_DEFAULT
	local border_dark = self.get_border_darkness and self.get_border_darkness() or C.POPUP_BORDER_DARKNESS_DEFAULT
	local border_pct = math.floor(border_dark * 100 + 0.5)
	local border_color = self.get_border_color and self.get_border_color() or black
	local corner_mode = self.get_corners and self.get_corners() or C.POPUP_CORNERS_DEFAULT
	self._card_radius = Styles.resolveCardRadius(style_id, corner_mode)
	local top_bar_h = self.get_kindle_top_height and self.get_kindle_top_height() or C.KINDLE_TOP_BAR_HEIGHT_DEFAULT
	local bot_bar_h = self.get_kindle_bottom_height and self.get_kindle_bottom_height() or C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT

	local show_kindle_bars = is_kindle and not minimal

	local y = self.pad

	-- Header
	local close_w = S(44)
	local header_y = y
	local title_tw = self:textw(_("Customize appearance"), self.f_title, self.inner_w - close_w - S(6), black)
	local close_tw = self:textw("✕", self.f_body, close_w, black)
	local header_line_y = header_y + self.header_h - 1
	self:addHitBox(self.pad + self.inner_w - close_w, header_y, close_w, self.header_h, function()
		self:onClose()
	end)
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local tsz = title_tw:getSize()
		local csz = close_tw:getSize()
		title_tw:paintTo(bb, ox + self.pad, oy + header_y + math.floor((self.header_h - tsz.h) / 2))
		close_tw:paintTo(bb, ox + self.pad + self.inner_w - close_w + math.floor((close_w - csz.w) / 2), oy + header_y + math.floor((self.header_h - csz.h) / 2))
		paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, oy + header_line_y, self.inner_w, 1, light_gray)
	end
	y = header_y + self.header_h + S(6)

	local pos_avail = AppearanceSettings.getPositionAvailability(ratio, fixed_height, style_id)
	local all_pos_disabled = not (
		pos_avail[C.POPUP_POSITION_NEAR_WORD]
		or pos_avail[C.POPUP_POSITION_SCREEN_EDGE]
		or pos_avail[C.POPUP_POSITION_TOP]
		or pos_avail[C.POPUP_POSITION_CENTER]
		or pos_avail[C.POPUP_POSITION_BOTTOM]
	)
	local effective_pos_mode = pos_mode
	if not pos_avail[effective_pos_mode] then
		effective_pos_mode = C.POPUP_POSITION_SCREEN_EDGE
	end

	-- Wireframe live preview
	y = self:buildWireframePreview(y, style_id, effective_pos_mode, minimal, ratio, font_pt, border_thick, border_color, top_bar_h, bot_bar_h, fixed_height, corner_mode) + S(6)

	-- Segmented: Style
	local style_opts = {}
	for _idx, st in ipairs(Styles.POPUP_STYLES) do
		local st_id = st.id
		table.insert(style_opts, {
			text = st.text,
			selected = style_id == st_id,
			on_tap = function()
				if style_id ~= st_id and self.set_style then
					self.set_style(st_id)
					self:rebuild()
				end
			end,
		})
	end
	y = self:buildSegmented(y, self.seg_h, style_opts, false) + S(6)

	-- Segmented: Position (driven by AppearanceSettings.getPositionAvailability)
	y = self:buildSegmented(y, self.seg_h, {
		{
			text = _("Near word"),
			selected = effective_pos_mode == C.POPUP_POSITION_NEAR_WORD,
			disabled = not pos_avail[C.POPUP_POSITION_NEAR_WORD],
			on_tap = function()
				if pos_mode ~= C.POPUP_POSITION_NEAR_WORD and self.set_position then
					self.set_position(C.POPUP_POSITION_NEAR_WORD)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Screen edge"),
			selected = effective_pos_mode == C.POPUP_POSITION_SCREEN_EDGE,
			disabled = not pos_avail[C.POPUP_POSITION_SCREEN_EDGE],
			on_tap = function()
				-- No "already selected" guard: Screen edge may be highlighted
				-- only as the Near word fallback, and a tap must save it.
				if self.set_position then
					self.set_position(C.POPUP_POSITION_SCREEN_EDGE)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Top"),
			selected = effective_pos_mode == C.POPUP_POSITION_TOP,
			disabled = not pos_avail[C.POPUP_POSITION_TOP],
			on_tap = function()
				if pos_mode ~= C.POPUP_POSITION_TOP and self.set_position then
					self.set_position(C.POPUP_POSITION_TOP)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Center"),
			selected = effective_pos_mode == C.POPUP_POSITION_CENTER,
			disabled = not pos_avail[C.POPUP_POSITION_CENTER],
			on_tap = function()
				if pos_mode ~= C.POPUP_POSITION_CENTER and self.set_position then
					self.set_position(C.POPUP_POSITION_CENTER)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Bottom"),
			selected = effective_pos_mode == C.POPUP_POSITION_BOTTOM,
			disabled = not pos_avail[C.POPUP_POSITION_BOTTOM],
			on_tap = function()
				if pos_mode ~= C.POPUP_POSITION_BOTTOM and self.set_position then
					self.set_position(C.POPUP_POSITION_BOTTOM)
					self:rebuild()
				end
			end,
		},
	}, all_pos_disabled)

	-- Reason for disabled positions (row always reserved: no layout jumps)
	local hint = AppearanceSettings.getPositionHint(ratio, style_id)
	if hint then
		local hint_y = y
		local hint_tw = self:textw(hint, self.f_small, self.inner_w, black)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local hsz = hint_tw:getSize()
			hint_tw:paintTo(bb, ox + self.pad, oy + hint_y + math.floor((self.hint_h - hsz.h) / 2))
		end
	end
	y = y + self.hint_h + S(4)

	-- Minimal mode & Fixed card height toggles (row 1), followed by
	-- Card transition animations & Cascade breadcrumbs (row 2), keeping
	-- the fixed card height unchanged for 600x800 screens.
	local tog_y = y
	local check_sz = S(20)
	local half_w = math.floor(self.inner_w / 2)
	local right_x = self.pad + half_w
	local right_w = self.inner_w - half_w
	local min_tw = self:textw(_("Minimal mode"), self.f_body, half_w - check_sz - S(16), black)
	local fix_tw = self:textw(_("Fixed card height"), self.f_body, right_w - check_sz - S(16), black)
	local anim_y = tog_y + self.toggle_h
	local anim_tw = self:textw(_("Card transition animations"), self.f_body, half_w - check_sz - S(16), black)
	local bc_tw = self:textw(_("Cascade breadcrumbs"), self.f_body, right_w - check_sz - S(16), black)
	self:addHitBox(self.pad, tog_y, half_w, self.toggle_h, function()
		if self.set_minimal then
			self.set_minimal(not minimal)
			self:rebuild()
		end
	end)
	self:addHitBox(right_x, tog_y, right_w, self.toggle_h, function()
		if self.set_fixed_height then
			self.set_fixed_height(not fixed_height)
			self:rebuild()
		end
	end)
	self:addHitBox(self.pad, anim_y, half_w, self.toggle_h, function()
		if self.set_animations_enabled then
			self.set_animations_enabled(not animations)
			self:rebuild()
		end
	end)
	self:addHitBox(right_x, anim_y, right_w, self.toggle_h, function()
		if self.set_breadcrumbs_enabled then
			self.set_breadcrumbs_enabled(not breadcrumbs)
			self:rebuild()
		end
	end)
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local check_y = oy + tog_y + math.floor((self.toggle_h - check_sz) / 2)
		paintCheckbox(bb, ox + self.pad, check_y, check_sz, minimal, black, white, dark_gray)
		local msz = min_tw:getSize()
		min_tw:paintTo(bb, ox + self.pad + check_sz + S(10), oy + tog_y + math.floor((self.toggle_h - msz.h) / 2))

		paintCheckbox(bb, ox + right_x, check_y, check_sz, fixed_height, black, white, dark_gray)
		local fsz = fix_tw:getSize()
		fix_tw:paintTo(bb, ox + right_x + check_sz + S(10), oy + tog_y + math.floor((self.toggle_h - fsz.h) / 2))

		local anim_check_y = oy + anim_y + math.floor((self.toggle_h - check_sz) / 2)
		paintCheckbox(bb, ox + self.pad, anim_check_y, check_sz, animations, black, white, dark_gray)
		local asz = anim_tw:getSize()
		anim_tw:paintTo(bb, ox + self.pad + check_sz + S(10), oy + anim_y + math.floor((self.toggle_h - asz.h) / 2))

		paintCheckbox(bb, ox + right_x, anim_check_y, check_sz, breadcrumbs, black, white, dark_gray)
		local bsz = bc_tw:getSize()
		bc_tw:paintTo(bb, ox + right_x + check_sz + S(10), oy + anim_y + math.floor((self.toggle_h - bsz.h) / 2))

		paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, oy + anim_y + self.toggle_h - 1, self.inner_w, 1, light_gray)
	end
	y = anim_y + self.toggle_h + S(4)

	-- Inline steppers (tap value -> SpinWidget)
	local min_pct = math.floor(C.CARD_HEIGHT_RATIO_MIN * 100 + 0.5)
	local max_pct = math.floor(C.CARD_HEIGHT_RATIO_MAX * 100 + 0.5)
	self:buildStepperRow(
		y,
		fixed_height and _("Card height") or _("Max card height (auto-fit)"),
		T(_("%1 %"), ratio_pct),
		ratio_pct > min_pct,
		ratio_pct < max_pct,
		function()
			if self.set_card_height then
				self.set_card_height(math.max(min_pct, ratio_pct - 5) / 100)
				self:rebuild()
			end
		end,
		function()
			if self.set_card_height then
				self.set_card_height(math.min(max_pct, ratio_pct + 5) / 100)
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("card_height", self) end
		end
	)
	y = y + self.row_h

	local font_idx = findFontSizeIndex(font_pt)
	self:buildStepperRow(
		y,
		_("Font size"),
		T(_("%1 pt"), font_pt),
		font_idx > 1,
		font_idx < #C.POPUP_FONT_SIZES,
		function()
			if self.set_font_size and font_idx > 1 then
				self.set_font_size(C.POPUP_FONT_SIZES[font_idx - 1])
				self:rebuild()
			end
		end,
		function()
			if self.set_font_size and font_idx < #C.POPUP_FONT_SIZES then
				self.set_font_size(C.POPUP_FONT_SIZES[font_idx + 1])
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("font_size", self) end
		end
	)
	y = y + self.row_h

	self:buildStepperRow(
		y,
		_("Border thickness"),
		T(_("%1 px"), border_thick),
		border_thick > C.POPUP_BORDER_THICKNESS_MIN,
		border_thick < C.POPUP_BORDER_THICKNESS_MAX,
		function()
			if self.set_border_thickness then
				self.set_border_thickness(border_thick - 1)
				self:rebuild()
			end
		end,
		function()
			if self.set_border_thickness then
				self.set_border_thickness(border_thick + 1)
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("border_thickness", self) end
		end
	)
	y = y + self.row_h

	self:buildStepperRow(
		y,
		_("Border darkness"),
		T(_("%1 %"), border_pct),
		border_dark > C.POPUP_BORDER_DARKNESS_MIN + 0.001,
		border_dark < C.POPUP_BORDER_DARKNESS_MAX - 0.001,
		function()
			if self.set_border_darkness then
				self.set_border_darkness(roundDarkness(border_dark - C.POPUP_BORDER_DARKNESS_STEP))
				self:rebuild()
			end
		end,
		function()
			if self.set_border_darkness then
				self.set_border_darkness(roundDarkness(border_dark + C.POPUP_BORDER_DARKNESS_STEP))
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("border_darkness", self) end
		end
	)
	y = y + self.row_h

	local eff_corners = is_kindle and C.POPUP_CORNERS_SQUARE or corner_mode
	self:buildSegmentedRow(y, _("Corners"), {
		{
			text = _("Style"),
			selected = eff_corners == C.POPUP_CORNERS_DEFAULT,
			on_tap = function()
				if corner_mode ~= C.POPUP_CORNERS_DEFAULT and self.set_corners then
					self.set_corners(C.POPUP_CORNERS_DEFAULT)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Rounded"),
			selected = eff_corners == C.POPUP_CORNERS_ROUNDED,
			on_tap = function()
				if corner_mode ~= C.POPUP_CORNERS_ROUNDED and self.set_corners then
					self.set_corners(C.POPUP_CORNERS_ROUNDED)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Square"),
			selected = eff_corners == C.POPUP_CORNERS_SQUARE,
			on_tap = function()
				if corner_mode ~= C.POPUP_CORNERS_SQUARE and self.set_corners then
					self.set_corners(C.POPUP_CORNERS_SQUARE)
					self:rebuild()
				end
			end,
		},
	}, is_kindle)
	y = y + self.row_h

	local kindle_bars_disabled = not show_kindle_bars
	self:buildStepperRow(
		y,
		_("Top bar height"),
		T(_("%1 px"), top_bar_h),
		top_bar_h > C.KINDLE_TOP_BAR_HEIGHT_MIN,
		top_bar_h < C.KINDLE_TOP_BAR_HEIGHT_MAX,
		function()
			if self.set_kindle_top_height then
				self.set_kindle_top_height(top_bar_h - 2)
				self:rebuild()
			end
		end,
		function()
			if self.set_kindle_top_height then
				self.set_kindle_top_height(top_bar_h + 2)
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("kindle_top", self) end
		end,
		kindle_bars_disabled
	)
	y = y + self.row_h

	self:buildStepperRow(
		y,
		_("Bottom bar height"),
		T(_("%1 px"), bot_bar_h),
		bot_bar_h > C.KINDLE_BOTTOM_BAR_HEIGHT_MIN,
		bot_bar_h < C.KINDLE_BOTTOM_BAR_HEIGHT_MAX,
		function()
			if self.set_kindle_bottom_height then
				self.set_kindle_bottom_height(bot_bar_h - 2)
				self:rebuild()
			end
		end,
		function()
			if self.set_kindle_bottom_height then
				self.set_kindle_bottom_height(bot_bar_h + 2)
				self:rebuild()
			end
		end,
		function()
			if self.on_open_dialog then self.on_open_dialog("kindle_bottom", self) end
		end,
		kindle_bars_disabled
	)

	-- Footer pinned to the bottom of the fixed card frame (zero jump/ghosting)
	local fy = self.H - self.pad - self.footer_h
	local fh = self.footer_h
	local thin = math.max(1, Size.border and Size.border.thin or 1)

	if self.on_open_buttons then
		local btn_gap = S(10)
		local left_w = math.floor((self.inner_w - btn_gap) * 0.56)
		local done_w = self.inner_w - btn_gap - left_w
		local done_x = self.pad + left_w + btn_gap
		local btns_tw = self:textw(_("Buttons & Icons") .. "…", self.f_small, left_w - S(12), black)
		local done_tw = self:textw(_("Done"), self.f_body, done_w - S(12), white)
		self:addHitBox(self.pad, fy, left_w, fh, function()
			local cb = self.on_open_buttons
			self:close()
			if cb then
				cb()
			end
		end)
		self:addHitBox(done_x, fy, done_w, fh, function()
			self:onClose()
		end)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			paintRounded(bb, ox + self.pad, oy + fy, left_w, fh, white, S(8))
			paintFrame(bb, ox + self.pad, oy + fy, left_w, fh, thin, black, S(8))
			local bsz = btns_tw:getSize()
			btns_tw:paintTo(bb, ox + self.pad + math.floor((left_w - bsz.w) / 2), oy + fy + math.floor((fh - bsz.h) / 2))

			paintRounded(bb, ox + done_x, oy + fy, done_w, fh, black, S(8))
			local dsz = done_tw:getSize()
			done_tw:paintTo(bb, ox + done_x + math.floor((done_w - dsz.w) / 2), oy + fy + math.floor((fh - dsz.h) / 2))
		end
	else
		local done_tw = self:textw(_("Done"), self.f_body, self.inner_w - S(16), white)
		self:addHitBox(self.pad, fy, self.inner_w, fh, function()
			self:onClose()
		end)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			paintRounded(bb, ox + self.pad, oy + fy, self.inner_w, fh, black, S(8))
			local dsz = done_tw:getSize()
			done_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - dsz.w) / 2), oy + fy + math.floor((fh - dsz.h) / 2))
		end
	end
end

function PopupAppearanceEditor:rebuild()
	local prev_radius = self._card_radius
	self:build()
	-- When outer corners grow from square (0) to rounded (>0), repaint the
	-- underlying layer inside self.card.dimen so no square corner remnants
	-- stay behind the rounded arc on e-ink.
	local radius_grew = (self._card_radius or 0) > (prev_radius or 0)
	UIManager:setDirty(radius_grew and "all" or self, function()
		return "ui", self.card.dimen, true
	end)
end

function PopupAppearanceEditor:paintTo(bb, x, y)
	local ox = (x or 0) + self.ox
	local oy = (y or 0) + self.oy
	local card_r = self._card_radius ~= nil and self._card_radius or C.CARD_RADIUS
	paintRounded(bb, ox, oy, self.W, self.H, Blitbuffer.COLOR_WHITE, card_r)
	for _idx, draw_fn in ipairs(self._draw_items) do
		draw_fn(bb, ox, oy)
	end
	paintFrame(bb, ox, oy, self.W, self.H, math.max(1, Size.border and Size.border.thin or 1), Blitbuffer.COLOR_BLACK, card_r)
end

function PopupAppearanceEditor:hitTest(ges)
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

function PopupAppearanceEditor:onTap(_arg, ges)
	local box, inside = self:hitTest(ges)
	if not inside then
		return self:onClose()
	end
	if box and box.on_tap then
		box.on_tap()
	end
	return true
end

function PopupAppearanceEditor:onShow()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end

function PopupAppearanceEditor:onClose()
	self:close()
	return true
end

function PopupAppearanceEditor:close()
	if self._closed then
		return
	end
	self._closed = true
	flushSettings()
	UIManager:close(self)
	if self.on_close then
		self.on_close()
	end
end

function PopupAppearanceEditor:onCloseWidget()
	self._closed = true
	self:freeWidgets()
	UIManager:setDirty(self, function()
		return "partial", self.card.dimen
	end)
end

return PopupAppearanceEditor
