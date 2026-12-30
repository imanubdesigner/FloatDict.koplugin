local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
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
local PickerUI = requireLocal("modules/picker_ui")
local _ = L10n.gettext
local Screen = Device.screen

local S = PickerUI.S
local safeGetFace = PickerUI.safeGetFace
local paintFilledRect = PickerUI.paintFilledRect
local paintRounded = PickerUI.paintRounded
local paintFrame = PickerUI.paintFrame
local paintCheckbox = PickerUI.paintCheckbox
local flushSettings = PickerUI.flushSettings

-- Shared paginated reorder/toggle modal used by Dictionary order and Small menu
-- buttons. Uses in-place rebuild() + region-scoped UIManager:setDirty to avoid
-- e-ink flicker. Disabled arrows use mid-gray so they remain visible on white.
--
-- Row kinds returned by get_rows():
--   { kind = "heading", text }
--   { kind = "empty", text }
--   { kind = "selected", id, label, can_up, can_down, show_remove, on_up, on_down, on_remove, on_tap }
--   { kind = "available", id, label, checked, enabled, separator_dark, on_toggle, on_tap }
local ReorderListPopup = InputContainer:extend({
	name = "floatingdictionary_reorder_list_popup",
	title = nil,
	hint = nil,
	hint_func = nil,
	empty_text = nil,
	get_rows = nil,
	footer_left = nil, -- optional { text, text_func, enabled_func, on_tap }
	tabs = nil, -- optional array of { id, text, text_func, hint, hint_func, empty_text, get_rows, footer_left }
	active_tab = nil,
	border_thickness = nil,
	border_color = nil,
	on_close = nil,
})

function ReorderListPopup:init()
	local sw, sh = Screen:getWidth(), Screen:getHeight()
	self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

	if Device.isTouchDevice and Device:isTouchDevice() then
		self.ges_events = {
			Tap = { GestureRange:new({ ges = "tap", range = self.dimen }) },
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
	self.title = self.title or ""

	self.f_title = safeGetFace("tfont", 19, "cfont")
	self.f_body = safeGetFace("cfont", 16, "smallinfofont")
	self.f_small = safeGetFace("smallinfofont", 13, "cfont")
	self.f_heading = safeGetFace("smalltfont", 14, "cfont")

	self._widgets = {}
	self._hit_boxes = {}
	self._draw_items = {}
	self._tab_pages = {}
	self.page = 1

	self.has_tabs = type(self.tabs) == "table" and #self.tabs > 1
	if self.has_tabs then
		local valid_initial = false
		for _, tab in ipairs(self.tabs) do
			if tab.id == self.active_tab then
				valid_initial = true
				break
			end
		end
		if not valid_initial then
			self.active_tab = self.tabs[1].id
		end
	end

	self.W = math.min(math.floor(sw * 0.92), S(620))
	self.pad = S(12)
	self.inner_w = self.W - 2 * self.pad

	self.header_h = S(40)
	self.tab_h = self.has_tabs and S(38) or 0
	self.tab_gap = self.has_tabs and S(8) or 0
	local has_hint = (self.hint ~= nil) or (type(self.hint_func) == "function")
	if not has_hint and self.has_tabs then
		for _, tab in ipairs(self.tabs) do
			if tab.hint ~= nil or type(tab.hint_func) == "function" then
				has_hint = true
				break
			end
		end
	end
	self.hint_h = has_hint and S(24) or 0
	self.hint_gap = has_hint and S(4) or 0
	self.row_h = math.max(S(44), S(48))
	self.pager_h = S(44)
	self.footer_h = S(46)

	local max_h = math.floor(sh * 0.88)
	local fixed_chrome = 2 * self.pad + self.header_h + S(6) + self.tab_h + self.tab_gap + self.hint_h + self.hint_gap + self.pager_h + S(6) + self.footer_h
	local avail_rows_h = max_h - fixed_chrome
	self.per_page = math.max(4, math.min(10, math.floor(avail_rows_h / self.row_h)))
	self.list_h = self.per_page * self.row_h
	self.H = fixed_chrome + self.list_h
	self.ox = math.floor((sw - self.W) / 2)
	self.oy = math.floor((sh - self.H) / 2)
	self.card = {
		dimen = Geom:new({ x = self.ox, y = self.oy, w = self.W, h = self.H }),
	}

	self:build()
end

function ReorderListPopup:keep(widget)
	self._widgets[#self._widgets + 1] = widget
	return widget
end

function ReorderListPopup:freeWidgets()
	for _idx, w in ipairs(self._widgets) do
		if w and w.free then
			pcall(w.free, w)
		end
	end
	self._widgets = {}
end

function ReorderListPopup:textw(text, face, max_width, color)
	return self:keep(TextWidget:new({
		text = text,
		face = face,
		max_width = max_width,
		fgcolor = color or Blitbuffer.COLOR_BLACK,
		padding = 0,
	}))
end

function ReorderListPopup:addHitBox(x, y, w, h, on_tap)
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

function ReorderListPopup:getActiveTab()
	if not self.has_tabs then
		return nil
	end
	for _, tab in ipairs(self.tabs) do
		if tab.id == self.active_tab then
			return tab
		end
	end
	return self.tabs[1]
end

function ReorderListPopup:setActiveTab(tab_id)
	if not self.has_tabs or tab_id == self.active_tab then
		return
	end
	local found = false
	for _, tab in ipairs(self.tabs) do
		if tab.id == tab_id then
			found = true
			break
		end
	end
	if not found then
		return
	end
	if self.active_tab then
		self._tab_pages[self.active_tab] = self.page
	end
	self.active_tab = tab_id
	self.page = self._tab_pages[tab_id] or 1
	self:rebuild()
end

function ReorderListPopup:getRowsList()
	local tab = self:getActiveTab()
	local getter = (tab and tab.get_rows) or self.get_rows
	return (getter and getter(self)) or {}
end

function ReorderListPopup:followId(target_id, target_kind)
	if not target_id then
		return
	end
	local rows = self:getRowsList()
	for idx, row in ipairs(rows) do
		if row.id == target_id and (not target_kind or row.kind == target_kind) then
			self.page = math.floor((idx - 1) / self.per_page) + 1
			return
		end
	end
end

function ReorderListPopup:setPage(page)
	local rows = self:getRowsList()
	local total = math.max(1, math.ceil(#rows / self.per_page))
	local target = math.max(1, math.min(total, page))
	if target ~= self.page then
		self.page = target
		self:rebuild()
	end
end

function ReorderListPopup:buildRow(row, row_y)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_arrow = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local row_h = self.row_h
	local arrow_w = S(44)
	local gutter = S(4)

	if row.kind == "heading" then
		local h_tw = self:textw(row.text or "", self.f_heading, self.inner_w - S(8), dark_gray)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ry = oy + row_y
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + S(2), self.inner_w, row_h - S(4), light_gray)
			local hsz = h_tw:getSize()
			h_tw:paintTo(bb, ox + self.pad + S(8), ry + math.floor((row_h - hsz.h) / 2))
		end
		return
	end

	if row.kind == "empty" then
		local e_tw = self:textw(row.text or "", self.f_small, self.inner_w - S(16), dark_gray)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ry = oy + row_y
			local esz = e_tw:getSize()
			e_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - esz.w) / 2), ry + math.floor((row_h - esz.h) / 2))
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + row_h - 1, self.inner_w, 1, light_gray)
		end
		return
	end

	if row.kind == "selected" then
		local slots = row.show_remove and 3 or 2
		local controls_w = slots * arrow_w + gutter
		local chevron_w = row.on_tap and S(18) or 0
		local label_w = math.max(S(40), self.inner_w - controls_w - chevron_w - S(8))
		local label_tw = self:textw(row.label or "", self.f_body, label_w, black)
		local chev_tw = row.on_tap and self:textw("›", self.f_title, chevron_w, dark_gray) or nil

		if row.on_tap then
			self:addHitBox(self.pad, row_y, label_w + chevron_w + S(4), row_h, function()
				row.on_tap(self)
			end)
		end

		local right_x = self.pad + self.inner_w - slots * arrow_w
		local up_x = right_x
		local down_x = right_x + arrow_w
		local rm_x = right_x + 2 * arrow_w

		local up_tw = self:textw("↑", self.f_body, arrow_w, row.can_up and black or disabled_arrow)
		local down_tw = self:textw("↓", self.f_body, arrow_w, row.can_down and black or disabled_arrow)
		local rm_tw = row.show_remove and self:textw("×", self.f_title, arrow_w, black) or nil

		if row.can_up and row.on_up then
			self:addHitBox(up_x, row_y, arrow_w, row_h, function()
				row.on_up(self)
			end)
		end
		if row.can_down and row.on_down then
			self:addHitBox(down_x, row_y, arrow_w, row_h, function()
				row.on_down(self)
			end)
		end
		if row.show_remove and row.on_remove then
			self:addHitBox(rm_x, row_y, arrow_w, row_h, function()
				row.on_remove(self)
			end)
		end

		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ry = oy + row_y
			local lsz = label_tw:getSize()
			label_tw:paintTo(bb, ox + self.pad + S(4), ry + math.floor((row_h - lsz.h) / 2))
			if chev_tw then
				local csz = chev_tw:getSize()
				chev_tw:paintTo(bb, ox + self.pad + S(4) + label_w, ry + math.floor((row_h - csz.h) / 2))
			end
			local usz = up_tw:getSize()
			up_tw:paintTo(bb, ox + up_x + math.floor((arrow_w - usz.w) / 2), ry + math.floor((row_h - usz.h) / 2))
			local dsz = down_tw:getSize()
			down_tw:paintTo(bb, ox + down_x + math.floor((arrow_w - dsz.w) / 2), ry + math.floor((row_h - dsz.h) / 2))
			if rm_tw then
				local rsz = rm_tw:getSize()
				rm_tw:paintTo(bb, ox + rm_x + math.floor((arrow_w - rsz.w) / 2), ry + math.floor((row_h - rsz.h) / 2))
			end
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + row_h - 1, self.inner_w, 1, light_gray)
		end
		return
	end

	-- "available" toggle row
	local is_enabled = row.enabled ~= false
	local check_col_w = S(44)
	local check_sz = S(20)
	local chevron_w = row.on_tap and S(18) or 0
	local tap_x = self.pad + check_col_w + gutter
	local label_w = math.max(S(40), self.inner_w - check_col_w - gutter - chevron_w - S(4))
	local label_color = is_enabled and (row.checked and black or dark_gray) or disabled_arrow
	local label_tw = self:textw(row.label or "", self.f_body, label_w, label_color)
	local chev_tw = row.on_tap and self:textw("›", self.f_title, chevron_w, is_enabled and dark_gray or disabled_arrow) or nil

	if is_enabled and row.on_toggle then
		self:addHitBox(self.pad, row_y, check_col_w, row_h, function()
			row.on_toggle(self)
		end)
	end
	if is_enabled and row.on_tap then
		self:addHitBox(tap_x, row_y, label_w + chevron_w + S(4), row_h, function()
			row.on_tap(self)
		end)
	elseif is_enabled and row.on_toggle then
		self:addHitBox(tap_x, row_y, label_w + S(4), row_h, function()
			row.on_toggle(self)
		end)
	end

	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local sep_color = row.separator_dark and dark_gray or light_gray
	local sep_h = row.separator_dark and math.max(1, thin) or 1
	local check_fill = is_enabled and black or disabled_arrow
	local check_border = is_enabled and dark_gray or disabled_arrow
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local ry = oy + row_y
		paintCheckbox(
			bb,
			ox + self.pad + math.floor((check_col_w - check_sz) / 2),
			ry + math.floor((row_h - check_sz) / 2),
			check_sz,
			row.checked and true or false,
			check_fill,
			white,
			check_border
		)
		local lsz = label_tw:getSize()
		label_tw:paintTo(bb, ox + tap_x, ry + math.floor((row_h - lsz.h) / 2))
		if chev_tw then
			local csz = chev_tw:getSize()
			chev_tw:paintTo(bb, ox + tap_x + label_w + S(2), ry + math.floor((row_h - csz.h) / 2))
		end
		paintFilledRect(bb, Blitbuffer.isColor8(sep_color), ox + self.pad, ry + row_h - sep_h, self.inner_w, sep_h, sep_color)
	end
end

function ReorderListPopup:buildPager(y, page, total_pages)
	local black = Blitbuffer.COLOR_BLACK
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_arrow = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	if total_pages <= 1 then
		return y + self.pager_h
	end
	local py = y + S(2)
	local btn_w = S(56)
	local btn_h = self.pager_h - S(4)
	local can_prev = page > 1
	local can_next = page < total_pages
	local prev_tw = self:textw("‹", self.f_title, btn_w, can_prev and black or disabled_arrow)
	local next_tw = self:textw("›", self.f_title, btn_w, can_next and black or disabled_arrow)
	local page_tw = self:textw(string.format("%d / %d", page, total_pages), self.f_small, self.inner_w - 2 * btn_w, dark_gray)
	local prev_x = self.pad
	local next_x = self.pad + self.inner_w - btn_w

	if can_prev then
		self:addHitBox(prev_x, py, btn_w, btn_h, function() self:setPage(page - 1) end)
	end
	if can_next then
		self:addHitBox(next_x, py, btn_w, btn_h, function() self:setPage(page + 1) end)
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local psz = prev_tw:getSize()
		local nsz = next_tw:getSize()
		local csz = page_tw:getSize()
		paintFrame(bb, ox + prev_x, oy + py, btn_w, btn_h, thin, can_prev and black or disabled_arrow, S(6))
		prev_tw:paintTo(bb, ox + prev_x + math.floor((btn_w - psz.w) / 2), oy + py + math.floor((btn_h - psz.h) / 2))
		page_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - csz.w) / 2), oy + py + math.floor((btn_h - csz.h) / 2))
		paintFrame(bb, ox + next_x, oy + py, btn_w, btn_h, thin, can_next and black or disabled_arrow, S(6))
		next_tw:paintTo(bb, ox + next_x + math.floor((btn_w - nsz.w) / 2), oy + py + math.floor((btn_h - nsz.h) / 2))
	end

	return y + self.pager_h
end

function ReorderListPopup:buildTabs(y)
	if not self.has_tabs then
		return y
	end
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local r = S(8)
	local n = #self.tabs
	local h = self.tab_h
	local cell_w = math.floor(self.inner_w / n)
	local x0 = self.pad
	local labels = {}

	for i, tab in ipairs(self.tabs) do
		local sx = x0 + (i - 1) * cell_w
		local sw = (i == n) and (self.inner_w - (n - 1) * cell_w) or cell_w
		local selected = (tab.id == self.active_tab)
		local text = type(tab.text_func) == "function" and tab.text_func(self) or (tab.text or "")
		labels[i] = {
			tw = self:textw(text, self.f_small, sw - S(8), selected and white or black),
			selected = selected,
		}
		local tab_id = tab.id
		self:addHitBox(sx, y, sw, h, function()
			self:setActiveTab(tab_id)
		end)
	end

	local seg_y = y
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + x0, oy + seg_y, self.inner_w, h, white, r)
		for i, item in ipairs(labels) do
			local sx = ox + x0 + (i - 1) * cell_w
			local sw = (i == n) and (self.inner_w - (n - 1) * cell_w) or cell_w
			if item.selected then
				if i == 1 or i == n then
					paintRounded(bb, sx, oy + seg_y, sw, h, black, r)
					local half = math.floor(sw / 2)
					if i == 1 and n > 1 then
						paintFilledRect(bb, Blitbuffer.isColor8(black), sx + half, oy + seg_y, sw - half, h, black)
					elseif i == n and n > 1 then
						paintFilledRect(bb, Blitbuffer.isColor8(black), sx, oy + seg_y, half, h, black)
					end
				else
					paintFilledRect(bb, Blitbuffer.isColor8(black), sx, oy + seg_y, sw, h, black)
				end
			end
			if i > 1 then
				paintFilledRect(bb, Blitbuffer.isColor8(dark_gray), sx, oy + seg_y, thin, h, dark_gray)
			end
			local tsz = item.tw:getSize()
			item.tw:paintTo(bb, sx + math.floor((sw - tsz.w) / 2), oy + seg_y + math.floor((h - tsz.h) / 2))
		end
		paintFrame(bb, ox + x0, oy + seg_y, self.inner_w, h, thin, black, r)
	end

	return y + h + self.tab_gap
end

function ReorderListPopup:build()
	self:freeWidgets()
	self._hit_boxes = {}
	self._draw_items = {}

	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_fg = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local active_tab = self:getActiveTab()

	local y = self.pad

	-- Header
	local close_w = S(44)
	local header_y = y
	local title_tw = self:textw(self.title, self.f_title, self.inner_w - close_w - S(6), black)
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

	-- Optional segmented tab bar
	if self.has_tabs then
		y = self:buildTabs(y)
	end

	-- Optional 1-line hint
	local hint_func = (active_tab and active_tab.hint_func) or self.hint_func
	local hint_val = (active_tab and active_tab.hint ~= nil) and active_tab.hint or self.hint
	local hint_text = type(hint_func) == "function" and hint_func(self) or hint_val
	if self.hint_h > 0 then
		if hint_text then
			local hint_y = y
			local hint_tw = self:textw(hint_text, self.f_small, self.inner_w, dark_gray)
			self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
				local hsz = hint_tw:getSize()
				hint_tw:paintTo(bb, ox + self.pad, oy + hint_y + math.floor((self.hint_h - hsz.h) / 2))
			end
		end
		y = y + self.hint_h + self.hint_gap
	end

	-- Paginated rows
	local rows = self:getRowsList()
	local total_pages = math.max(1, math.ceil(#rows / self.per_page))
	self.page = math.max(1, math.min(total_pages, self.page))
	local list_top = y
	local empty_text = (active_tab and active_tab.empty_text) or self.empty_text

	if #rows == 0 and empty_text then
		local empty_tw = self:textw(empty_text, self.f_small, self.inner_w - S(16), dark_gray)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local esz = empty_tw:getSize()
			empty_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - esz.w) / 2), oy + list_top + math.floor((self.list_h - esz.h) / 2))
		end
	else
		local start_idx = (self.page - 1) * self.per_page + 1
		local end_idx = math.min(#rows, start_idx + self.per_page - 1)
		for idx = start_idx, end_idx do
			local row_y = list_top + (idx - start_idx) * self.row_h
			self:buildRow(rows[idx], row_y)
		end
	end

	y = list_top + self.list_h
	y = self:buildPager(y, self.page, total_pages)

	-- Footer
	local fy = y + S(6)
	local fh = self.footer_h
	local done_w = math.max(S(110), math.floor(self.inner_w * 0.36))
	local done_x = self.pad + self.inner_w - done_w
	local done_tw = self:textw(_("Done"), self.f_body, done_w - S(12), white)
	self:addHitBox(done_x, fy, done_w, fh, function()
		self:onClose()
	end)

	local footer_left = (active_tab and active_tab.footer_left ~= nil) and active_tab.footer_left or self.footer_left
	local left_tw, left_enabled, left_w
	if footer_left then
		left_enabled = true
		if type(footer_left.enabled_func) == "function" then
			left_enabled = footer_left.enabled_func(self) and true or false
		end
		left_w = math.max(S(110), done_x - self.pad - S(10))
		local left_label = type(footer_left.text_func) == "function"
			and footer_left.text_func(self)
			or (footer_left.text or "")
		left_tw = self:textw(left_label, self.f_small, left_w - S(12), left_enabled and black or disabled_fg)
		if left_enabled and footer_left.on_tap then
			self:addHitBox(self.pad, fy, left_w, fh, function()
				footer_left.on_tap(self)
			end)
		end
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		if left_tw then
			paintRounded(bb, ox + self.pad, oy + fy, left_w, fh, white, S(8))
			paintFrame(bb, ox + self.pad, oy + fy, left_w, fh, thin, left_enabled and black or disabled_fg, S(8))
			local lsz = left_tw:getSize()
			left_tw:paintTo(bb, ox + self.pad + math.floor((left_w - lsz.w) / 2), oy + fy + math.floor((fh - lsz.h) / 2))
		end
		paintRounded(bb, ox + done_x, oy + fy, done_w, fh, black, S(8))
		local dsz = done_tw:getSize()
		done_tw:paintTo(bb, ox + done_x + math.floor((done_w - dsz.w) / 2), oy + fy + math.floor((fh - dsz.h) / 2))
	end
end

function ReorderListPopup:rebuild()
	self:build()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen, true
	end)
end

function ReorderListPopup:paintTo(bb, x, y)
	local ox = (x or 0) + self.ox
	local oy = (y or 0) + self.oy
	paintRounded(bb, ox, oy, self.W, self.H, Blitbuffer.COLOR_WHITE, C.CARD_RADIUS)
	for _idx, draw_fn in ipairs(self._draw_items) do
		draw_fn(bb, ox, oy)
	end
	paintFrame(bb, ox, oy, self.W, self.H, self.border_thickness, self.border_color, C.CARD_RADIUS)
end

function ReorderListPopup:hitTest(ges)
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

function ReorderListPopup:onTap(_arg, ges)
	local box, inside = self:hitTest(ges)
	if not inside then
		return self:onClose()
	end
	if box and box.on_tap then
		box.on_tap()
	end
	return true
end

function ReorderListPopup:onSwipe(_arg, ges)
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

function ReorderListPopup:onShow()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end

function ReorderListPopup:onClose()
	self:close()
	return true
end

function ReorderListPopup:close()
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

function ReorderListPopup:onCloseWidget()
	self._closed = true
	self:freeWidgets()
	UIManager:setDirty(self, function()
		return "partial", self.card.dimen
	end)
end

return ReorderListPopup
