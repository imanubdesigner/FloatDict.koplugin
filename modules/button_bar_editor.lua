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
local paintRadio = PickerUI.paintRadio
local flushSettings = PickerUI.flushSettings

local function loadIconWidget()
	local ok, mod = pcall(require, "ui/widget/iconwidget")
	if ok and mod then
		return mod
	end
	return nil
end

local function loadResolveIconFile()
	local ok, bw = pcall(requireLocal, "modules/button_widgets")
	if ok and bw and type(bw.resolveIconFile) == "function" then
		return bw.resolveIconFile
	end
	return nil
end

-- Unified visual editor for popup card buttons and icon settings:
--   - Inline segmented controls for Button display (Icons | Text | Mixed) and
--     Icon set (Line | Duotone | Custom).
--   - Live horizontal preview strip of currently visible buttons using real
--     SVG IconWidgets (falling back to text badges when unavailable or in Text mode).
--   - Paginated compact list with direct vector Shown checkbox, real icon,
--     tap-to-open mini-inspector, and inline ↑/↓ reorder arrows.
--   - Optional Font tab when opened from the dictionary card's gear button.
-- Uses in-place rebuild() + region-scoped UIManager:setDirty to minimize e-ink flashes.
local ButtonBarEditor = InputContainer:extend({
	name = "floatingdictionary_button_bar_editor",
	title = nil,
	show_font_tab = false,
	font_only = false,
	enable_context_tabs = false,
	bar_context = nil,
	inherit_label = nil,
	kindle_active_tab_label = nil,
	is_context_inherit = nil,
	set_context_inherit = nil,
	get_button_display = nil,
	set_button_display = nil,
	get_icon_set = nil,
	set_icon_set = nil,
	has_custom_folder = nil,
	on_pick_custom_folder = nil,
	get_ordered_actions = nil,
	get_visible_actions = nil,
	get_action_by_id = nil,
	is_action_visible = nil,
	is_action_shown_in_bar = nil,
	set_action_visible = nil,
	get_action_icon_spec = nil,
	get_action_default_icon_spec = nil,
	get_action_label = nil,
	format_action_name = nil,
	is_external_enabled = nil,
	set_external_enabled = nil,
	is_pin_close_right = nil,
	set_pin_close_right = nil,
	is_kindle_style = nil,
	is_kindle_tab_icons_enabled = nil,
	set_kindle_tab_icons_enabled = nil,
	get_kindle_dict_icon_label = nil,
	on_pick_kindle_dict_icon = nil,
	get_action_tab_label = nil,
	move_visible_action = nil,
	move_visible_action_to = nil,
	on_open_inspector = nil,
	get_font_items = nil,
	on_font_selected = nil,
	border_thickness = nil,
	border_color = nil,
	on_close = nil,
})

function ButtonBarEditor:init()
	local sw, sh = Screen:getWidth(), Screen:getHeight()
	self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

	if Device.isTouchDevice and Device:isTouchDevice() then
		self.ges_events = {
			Tap = { GestureRange:new({ ges = "tap", range = self.dimen }) },
			Swipe = { GestureRange:new({ ges = "swipe", range = self.dimen }) },
			Hold = { GestureRange:new({ ges = "hold", range = self.dimen }) },
		}
	end
	if Device.hasKeys and Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
		self.key_events = {
			Close = { { Device.input.group.Back } },
		}
	end

	self.border_thickness = self.border_thickness or C.POPUP_BORDER_THICKNESS_DEFAULT
	self.border_color = self.border_color or Blitbuffer.COLOR_BLACK
	self.title = self.title or (self.font_only and _("Preview font") or (self.show_font_tab and _("Floating Dictionary settings") or _("Dictionary bar buttons")))

	self.f_title = safeGetFace("tfont", 19, "cfont")
	self.f_body = safeGetFace("cfont", 16, "smallinfofont")
	self.f_small = safeGetFace("smallinfofont", 13, "cfont")
	self.f_badge = safeGetFace("smallinfofont", 14, "cfont")
	self.f_heading = safeGetFace("smalltfont", 14, "cfont")

	self._icon_widget_mod = loadIconWidget()
	self._resolve_icon_file = loadResolveIconFile()
	self._widgets = {}
	self._hit_boxes = {}
	self._draw_items = {}

	self.current_tab = self.font_only and "font" or "buttons"
	self.bar_context = self.bar_context or "dictionary"
	self.buttons_page = 1
	self.font_page = 1
	self.preview_offset = 0

	self.W = math.min(math.floor(sw * 0.92), S(620))
	self.pad = S(12)
	self.inner_w = self.W - 2 * self.pad

	self.header_h = S(40)
	local has_tab_bar = self.show_font_tab and not self.font_only
	self.tab_h = has_tab_bar and S(38) or 0
	self.tab_gap = has_tab_bar and S(8) or 0
	self.seg_h = S(36)
	self.ctx_bar_h = self.enable_context_tabs and self.seg_h or 0
	self.ctx_bar_gap = self.enable_context_tabs and S(6) or 0
	self.inherit_row_h = (self.enable_context_tabs or type(self.set_context_inherit) == "function") and S(32) or 0
	self._is_kindle_style = (type(self.is_kindle_style) == "function" and self.is_kindle_style() == true) or false
	self.kindle_bar_h = self._is_kindle_style and S(30) or 0
	self.kindle_bar_gap = self._is_kindle_style and S(6) or 0
	self.preview_h = S(48)
	self.row_h = math.max(S(44), S(48))
	self.heading_h = S(28)
	self.pager_h = S(44)
	self.footer_h = S(46)

	local max_h = math.floor(sh * 0.90)
	local buttons_top_chrome = self:getButtonsTopChromeHeight()
	local fixed_chrome = 2 * self.pad + self.header_h + S(6) + self.tab_h + self.tab_gap + self.pager_h + S(6) + self.footer_h
	local avail_rows_h = max_h - fixed_chrome - buttons_top_chrome
	self.per_page = math.max(4, math.min(8, math.floor(avail_rows_h / self.row_h)))
	self.list_h = self.per_page * self.row_h
	self.H = fixed_chrome + buttons_top_chrome + self.list_h
	self.ox = math.floor((sw - self.W) / 2)
	self.oy = math.floor((sh - self.H) / 2)
	self.card = {
		dimen = Geom:new({ x = self.ox, y = self.oy, w = self.W, h = self.H }),
	}

	self:build()
end

function ButtonBarEditor:keep(widget)
	self._widgets[#self._widgets + 1] = widget
	return widget
end

function ButtonBarEditor:freeWidgets()
	for _idx, w in ipairs(self._widgets) do
		if w and w.free then
			pcall(w.free, w)
		end
	end
	self._widgets = {}
end

function ButtonBarEditor:textw(text, face, max_width, color)
	return self:keep(TextWidget:new({
		text = text,
		face = face,
		max_width = max_width,
		fgcolor = color or Blitbuffer.COLOR_BLACK,
		padding = 0,
	}))
end

function ButtonBarEditor:makeIconWidget(spec, size, dim)
	if not (self._icon_widget_mod and spec) then
		return nil
	end
	local opts = {
		width = size,
		height = size,
		alpha = true,
		dim = dim and true or false,
	}
	if spec.icon_file then
		local resolved = spec.icon_file
		if self._resolve_icon_file then
			local ok_r, path = pcall(self._resolve_icon_file, spec.icon_file)
			if ok_r and path then
				resolved = path
			end
		end
		opts.file = resolved
		opts.is_icon = true
	elseif spec.icon then
		opts.icon = spec.icon
	else
		return nil
	end
	local ok, w = pcall(self._icon_widget_mod.new, self._icon_widget_mod, opts)
	if ok and w then
		return self:keep(w)
	end
	return nil
end

function ButtonBarEditor:addHitBox(x, y, w, h, on_tap, on_hold)
	if on_tap then
		self._hit_boxes[#self._hit_boxes + 1] = {
			x = x,
			y = y,
			w = w,
			h = h,
			on_tap = on_tap,
			on_hold = on_hold,
		}
	end
end

function ButtonBarEditor:getOrdered()
	return (self.get_ordered_actions and self.get_ordered_actions()) or {}
end

function ButtonBarEditor:getVisible()
	return (self.get_visible_actions and self.get_visible_actions()) or {}
end

function ButtonBarEditor:isInBar(action)
	if not action then
		return false
	end
	if self.is_action_shown_in_bar then
		return self.is_action_shown_in_bar(action) and true or false
	end
	return (self.is_action_visible and self.is_action_visible(action.id)) and true or false
end

function ButtonBarEditor:getFontList()
	if not ((self.show_font_tab or self.font_only) and self.get_font_items) then
		return {}
	end
	return self.get_font_items() or {}
end

local function isPinnedClose(self, action)
	if not action or action.id ~= C.ACTION_CLOSE_POPUP then
		return false
	end
	if self.is_pin_close_right then
		return self.is_pin_close_right() and true or false
	end
	return false
end

-- Partitions ordered actions into active reorderable (in-bar, 1..N) rows first,
-- followed by a pinned Close row (when anchored right), then hidden rows,
-- while preserving relative order inside each group.
local function getPartitionedActions(self)
	local active = {}
	local pinned = {}
	local hidden = {}
	for _i, action in ipairs(self:getOrdered()) do
		if self:isInBar(action) then
			if isPinnedClose(self, action) then
				pinned[#pinned + 1] = action
			else
				active[#active + 1] = action
			end
		else
			hidden[#hidden + 1] = action
		end
	end
	local list = {}
	for i = 1, #active do
		list[#list + 1] = active[i]
	end
	for i = 1, #pinned do
		list[#list + 1] = pinned[i]
	end
	for i = 1, #hidden do
		list[#list + 1] = hidden[i]
	end
	return list, #active, #hidden, #pinned
end

-- Builds the single authoritative vertical layout list for ButtonBarEditor:
--   1. Active reorderable rows (1..N) in exact bar order
--   2. Optional pinned Close row (above the dark_gray boundary)
--   3. Hidden rows grouped by FloatDict core first, then each external plugin
--      sorted alphabetically (unknown plugins last under "Other plugins"), each
--      preceded by a compact non-interactive heading row.
local function buildButtonItems(self)
	local ordered, active_count, hidden_count, pinned_count = getPartitionedActions(self)
	local ext_enabled = self.is_external_enabled and self.is_external_enabled() or false
	local items = {}
	local vis_pos = 0

	for idx = 1, active_count + pinned_count do
		local action = ordered[idx]
		local is_pinned = idx > active_count
		if not is_pinned then
			vis_pos = vis_pos + 1
		end
		local is_boundary = (idx == active_count and (pinned_count > 0 or hidden_count > 0))
			or (pinned_count > 0 and idx == active_count + pinned_count and hidden_count > 0)
		items[#items + 1] = {
			kind = "action",
			action = action,
			h = self.row_h,
			in_bar = true,
			is_pinned = is_pinned,
			vis_pos = not is_pinned and vis_pos or nil,
			separator_dark = is_boundary,
		}
	end

	if hidden_count > 0 then
		local core_hidden = {}
		local ext_groups = {}
		local ext_names = {}
		local other_label = _("Other plugins")
		for idx = active_count + pinned_count + 1, #ordered do
			local action = ordered[idx]
			if action.kind == "external_button" then
				local group_name = (type(action.source_plugin) == "string" and action.source_plugin ~= "")
					and action.source_plugin or other_label
				if not ext_groups[group_name] then
					ext_groups[group_name] = {}
					ext_names[#ext_names + 1] = group_name
				end
				ext_groups[group_name][#ext_groups[group_name] + 1] = action
			else
				core_hidden[#core_hidden + 1] = action
			end
		end

		local heading_h = self.heading_h or S(28)
		if #core_hidden > 0 then
			items[#items + 1] = {
				kind = "heading",
				text = T("%1 · %2", _("Hidden"), "FloatDict"),
				h = heading_h,
			}
			for _i, action in ipairs(core_hidden) do
				items[#items + 1] = {
					kind = "action",
					action = action,
					h = self.row_h,
					in_bar = false,
				}
			end
		end

		table.sort(ext_names, function(a, b)
			if a == other_label and b ~= other_label then return false end
			if b == other_label and a ~= other_label then return true end
			return a:lower() < b:lower()
		end)
		for _i, group_name in ipairs(ext_names) do
			local group = ext_groups[group_name]
			table.sort(group, function(a, b)
				local la, lb = tostring(a.label or a.id):lower(), tostring(b.label or b.id):lower()
				if la ~= lb then
					return la < lb
				end
				return tostring(a.id) < tostring(b.id)
			end)
			items[#items + 1] = {
				kind = "heading",
				text = ext_enabled and group_name or (group_name .. " " .. _("(plugins off)")),
				h = heading_h,
			}
			for _j, action in ipairs(group) do
				items[#items + 1] = {
					kind = "action",
					action = action,
					h = self.row_h,
					in_bar = false,
					hide_source = true,
				}
			end
		end
	end

	return items, vis_pos
end

-- Packs items into pages strictly bounded by page_h, ensuring a heading never
-- sits orphaned at the bottom of a page without its first action row.
local function paginateButtonItems(self, items, override_page_h)
	local page_h = override_page_h or (self.per_page * self.row_h)
	local pages = { {} }
	local cur_y = 0
	for _i, item in ipairs(items) do
		local need_break = false
		if #pages[#pages] > 0 then
			if cur_y + item.h > page_h then
				need_break = true
			elseif item.kind == "heading" and (cur_y + item.h + self.row_h > page_h) then
				need_break = true
			end
		end
		if need_break then
			pages[#pages + 1] = {}
			cur_y = 0
		end
		local page = pages[#pages]
		page[#page + 1] = { item = item, y_offset = cur_y }
		cur_y = cur_y + item.h
	end
	return pages
end

function ButtonBarEditor:hasInheritRow()
	if type(self.set_context_inherit) ~= "function" then
		return false
	end
	if self.enable_context_tabs then
		return self.bar_context ~= "dictionary"
	end
	return true
end

function ButtonBarEditor:getActiveListPageHeight()
	local full_h = self.per_page * self.row_h
	if self:hasInheritRow() then
		return math.max(self.row_h, full_h - self.inherit_row_h)
	end
	return full_h
end

function ButtonBarEditor:followAction(action_id)
	local pages = paginateButtonItems(self, buildButtonItems(self), self:getActiveListPageHeight())
	for page_idx, page in ipairs(pages) do
		for _i, entry in ipairs(page) do
			if entry.item.kind == "action" and entry.item.action.id == action_id then
				self.buttons_page = page_idx
				return
			end
		end
	end
end

function ButtonBarEditor:isKindleStyle()
	return self._is_kindle_style == true
end

function ButtonBarEditor:isKindleTabIconsEnabled()
	return type(self.is_kindle_tab_icons_enabled) == "function"
		and self.is_kindle_tab_icons_enabled() == true
end

function ButtonBarEditor:isKindleTextTabsMode()
	return self:isKindleStyle() and not self:isKindleTabIconsEnabled()
end

function ButtonBarEditor:getKindleBarChromeHeight()
	return self:isKindleStyle() and (self.kindle_bar_h + self.kindle_bar_gap) or 0
end

function ButtonBarEditor:getButtonsTopChromeHeight()
	return (self.ctx_bar_h or 0) + (self.ctx_bar_gap or 0)
		+ self.seg_h + S(6) + self.seg_h + S(8) + self:getKindleBarChromeHeight() + self.preview_h + S(8)
end

function ButtonBarEditor:getFontPageSize()
	local total_h = self:getButtonsTopChromeHeight() + self.list_h
	local banner_h = self.preview_h + S(8)
	return math.max(4, math.floor((total_h - banner_h) / self.row_h))
end

function ButtonBarEditor:setPage(page)
	if self.current_tab == "font" then
		local rows_cap = self:getFontPageSize()
		local total = math.max(1, math.ceil(#self:getFontList() / rows_cap))
		local target = math.max(1, math.min(total, page))
		if target ~= self.font_page then
			self.font_page = target
			self:rebuild()
		end
	else
		local total = math.max(1, #paginateButtonItems(self, buildButtonItems(self), self:getActiveListPageHeight()))
		local target = math.max(1, math.min(total, page))
		if target ~= self.buttons_page then
			self.buttons_page = target
			self:rebuild()
		end
	end
end

function ButtonBarEditor:buildSegmented(y, h, options, disabled)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local r = S(8)
	local n = #options
	if n == 0 then
		return y
	end
	local cell_w = math.floor(self.inner_w / n)
	local x0 = self.pad
	local labels = {}

	for i, opt in ipairs(options) do
		local sx = x0 + (i - 1) * cell_w
		local sw = (i == n) and (self.inner_w - (n - 1) * cell_w) or cell_w
		local fg
		if disabled then
			fg = light_gray
		elseif opt.selected then
			fg = white
		else
			fg = black
		end
		labels[i] = self:textw(opt.text, self.f_small, sw - S(8), fg)
		if not disabled and opt.on_tap then
			self:addHitBox(sx, y, sw, h, opt.on_tap)
		end
	end

	local seg_y = y
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + x0, oy + seg_y, self.inner_w, h, white, r)
		for i, opt in ipairs(options) do
			local sx = ox + x0 + (i - 1) * cell_w
			local sw = (i == n) and (self.inner_w - (n - 1) * cell_w) or cell_w
			if opt.selected and not disabled then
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
				paintFilledRect(bb, Blitbuffer.isColor8(disabled and light_gray or dark_gray), sx, oy + seg_y, thin, h, disabled and light_gray or dark_gray)
			end
			local tw = labels[i]
			local tsz = tw:getSize()
			tw:paintTo(bb, sx + math.floor((sw - tsz.w) / 2), oy + seg_y + math.floor((h - tsz.h) / 2))
		end
		paintFrame(bb, ox + x0, oy + seg_y, self.inner_w, h, thin, disabled and light_gray or black, r)
	end

	return y + h
end

local function isKindleTabAction(action)
	return action ~= nil and (not action.kind or action.kind == "external_button" or action.kind == "bilingual" or action.kind == "context_button")
end

function ButtonBarEditor:getActionTabLabel(action)
	if not action then
		return "?"
	end
	if type(self.get_action_tab_label) == "function" then
		return self.get_action_tab_label(action)
	end
	return action.label
		or (type(self.get_action_label) == "function" and self.get_action_label(action))
		or action.id
end

function ButtonBarEditor:buildKindleBar(y)
	if not self:isKindleStyle() then
		return y
	end
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_fg = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local h = self.kindle_bar_h
	local tab_icons_on = self:isKindleTabIconsEnabled()
	local has_dict_icon_picker = type(self.on_pick_kindle_dict_icon) == "function"
	local gap = S(8)
	local toggle_w = has_dict_icon_picker and math.floor(self.inner_w * 0.54) or self.inner_w
	local btn_w = has_dict_icon_picker and (self.inner_w - toggle_w - gap) or 0
	local toggle_x = self.pad
	local btn_x = toggle_x + toggle_w + gap
	local check_sz = S(18)

	local toggle_tw = self:textw(_("Use icons for Kindle tabs"), self.f_small, toggle_w - check_sz - S(8), black)
	if type(self.set_kindle_tab_icons_enabled) == "function" then
		self:addHitBox(toggle_x, y, toggle_w, h, function()
			self.set_kindle_tab_icons_enabled(not tab_icons_on)
			self:rebuild()
		end)
	end

	local btn_tw
	local btn_border
	if has_dict_icon_picker then
		local dict_status = (type(self.get_kindle_dict_icon_label) == "function" and self.get_kindle_dict_icon_label()) or _("none")
		local btn_fg = tab_icons_on and black or disabled_fg
		btn_border = tab_icons_on and black or disabled_fg
		btn_tw = self:textw(T(_("Dictionary tab icon: %1"), dict_status), self.f_small, btn_w - S(12), btn_fg)
		if tab_icons_on then
			self:addHitBox(btn_x, y, btn_w, h, function()
				self.on_pick_kindle_dict_icon(self)
			end)
		end
	end

	local row_y = y
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		local ry = oy + row_y
		paintCheckbox(bb, ox + toggle_x, ry + math.floor((h - check_sz) / 2), check_sz, tab_icons_on, black, white, dark_gray)
		local tsz = toggle_tw:getSize()
		toggle_tw:paintTo(bb, ox + toggle_x + check_sz + S(8), ry + math.floor((h - tsz.h) / 2))

		if btn_tw then
			paintRounded(bb, ox + btn_x, ry, btn_w, h, white, S(6))
			paintFrame(bb, ox + btn_x, ry, btn_w, h, thin, btn_border, S(6))
			local bsz = btn_tw:getSize()
			btn_tw:paintTo(bb, ox + btn_x + math.floor((btn_w - bsz.w) / 2), ry + math.floor((h - bsz.h) / 2))
		end
	end

	return y + h + self.kindle_bar_gap
end

function ButtonBarEditor:buildPinnedCloseSlot(pinned_close, icon_sz, pinned_w)
	local pspec = self.get_action_icon_spec and self.get_action_icon_spec(pinned_close.id) or nil
	local icon_spec = (pspec and (pspec.icon_file or pspec.icon)) and pspec or nil
	if not icon_spec and type(self.get_action_default_icon_spec) == "function" then
		icon_spec = self.get_action_default_icon_spec(pinned_close.id)
	end
	if not icon_spec then
		icon_spec = { icon = C.ICON_CLOSE }
	end
	local pinned_icon_w = self:makeIconWidget(icon_spec, icon_sz, false)
	local pinned_text_w = nil
	if not pinned_icon_w then
		pinned_text_w = self:textw("×", self.f_body, pinned_w - S(6), Blitbuffer.COLOR_BLACK)
	end
	return pinned_icon_w, pinned_text_w
end

function ButtonBarEditor:buildKindleTextPreviewStrip(y, inline_visible, pinned_close)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local strip_y = y
	local strip_h = self.preview_h
	local strip_x = self.pad
	local strip_w = self.inner_w
	local r = S(8)
	local pad_x = S(12)
	local tab_gap = S(14)
	local arrow_w = S(34)
	local icon_sz = S(26)

	local pinned_w = pinned_close and S(48) or 0
	local main_strip_w = strip_w - pinned_w
	local pinned_icon_w, pinned_text_w, pinned_x
	if pinned_close then
		pinned_x = strip_x + main_strip_w
		pinned_icon_w, pinned_text_w = self:buildPinnedCloseSlot(pinned_close, icon_sz, pinned_w)
		if self.on_open_inspector then
			local pid = pinned_close.id
			self:addHitBox(pinned_x, strip_y, pinned_w, strip_h, function()
				self.on_open_inspector(pid, self)
			end)
		end
	end

	local max_tab_w = math.max(S(40), main_strip_w - 2 * pad_x)
	local all_tabs = {}
	local dict_tw = self:textw(self.kindle_active_tab_label or _("Dictionary"), self.f_heading, max_tab_w, black)
	all_tabs[1] = {
		tw = dict_tw,
		w = (dict_tw:getSize() and dict_tw:getSize().w) or 0,
		active = true,
	}
	for _i, action in ipairs(inline_visible) do
		if isKindleTabAction(action) then
			local tw = self:textw(self:getActionTabLabel(action), self.f_small, max_tab_w, black)
			all_tabs[#all_tabs + 1] = {
				action_id = action.id,
				tw = tw,
				w = (tw:getSize() and tw:getSize().w) or 0,
				active = false,
			}
		end
	end

	local total_w = 0
	for i, tab in ipairs(all_tabs) do
		total_w = total_w + tab.w + (i > 1 and tab_gap or 0)
	end
	local avail_no_scroll = math.max(1, main_strip_w - 2 * pad_x)
	local needs_scroll = total_w > avail_no_scroll
	local inner_strip_x = needs_scroll and (strip_x + arrow_w + S(6)) or (strip_x + pad_x)
	local inner_strip_w = needs_scroll and math.max(1, main_strip_w - 2 * arrow_w - S(12)) or avail_no_scroll

	local max_offset = 0
	if needs_scroll then
		local used = 0
		local tail_start = #all_tabs
		for i = #all_tabs, 1, -1 do
			local step_w = all_tabs[i].w + (i < #all_tabs and tab_gap or 0)
			if i < #all_tabs and used + step_w > inner_strip_w then
				break
			end
			used = used + step_w
			tail_start = i
		end
		max_offset = math.max(0, tail_start - 1)
		self.preview_offset = math.max(0, math.min(max_offset, self.preview_offset or 0))
	else
		self.preview_offset = 0
	end

	local drawn_tabs = {}
	local cx = inner_strip_x
	local used_w = 0
	for i = self.preview_offset + 1, #all_tabs do
		local tab = all_tabs[i]
		local need_w = (#drawn_tabs > 0 and tab_gap or 0) + tab.w
		if #drawn_tabs > 0 and used_w + need_w > inner_strip_w then
			break
		end
		if #drawn_tabs > 0 then
			cx = cx + tab_gap
			used_w = used_w + tab_gap
		end
		local slot_w = math.min(tab.w, math.max(1, inner_strip_w - used_w))
		drawn_tabs[#drawn_tabs + 1] = { tab = tab, x = cx, w = slot_w }
		if tab.action_id and self.on_open_inspector then
			local aid = tab.action_id
			self:addHitBox(cx, strip_y, slot_w, strip_h, function()
				self.on_open_inspector(aid, self)
			end)
		end
		cx = cx + tab.w
		used_w = used_w + tab.w
	end

	local prev_tw, next_tw
	if needs_scroll then
		local can_prev = self.preview_offset > 0
		local can_next = self.preview_offset < max_offset
		prev_tw = self:textw("‹", self.f_title, arrow_w, can_prev and black or light_gray)
		next_tw = self:textw("›", self.f_title, arrow_w, can_next and black or light_gray)
		if can_prev then
			self:addHitBox(strip_x, strip_y, arrow_w, strip_h, function()
				self.preview_offset = math.max(0, self.preview_offset - 1)
				self:rebuild()
			end)
		end
		if can_next then
			self:addHitBox(strip_x + main_strip_w - arrow_w, strip_y, arrow_w, strip_h, function()
				self.preview_offset = math.min(max_offset, self.preview_offset + 1)
				self:rebuild()
			end)
		end
	end

	local ul_h = math.max(2, S(2))
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, white, r)
		if needs_scroll then
			local psz = prev_tw:getSize()
			prev_tw:paintTo(bb, ox + strip_x + math.floor((arrow_w - psz.w) / 2), oy + strip_y + math.floor((strip_h - psz.h) / 2))
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + strip_x + arrow_w, oy + strip_y + S(4), thin, strip_h - S(8), light_gray)
			local rx = ox + strip_x + main_strip_w - arrow_w
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), rx, oy + strip_y + S(4), thin, strip_h - S(8), light_gray)
			local nsz = next_tw:getSize()
			next_tw:paintTo(bb, rx + math.floor((arrow_w - nsz.w) / 2), oy + strip_y + math.floor((strip_h - nsz.h) / 2))
		end
		for _i, entry in ipairs(drawn_tabs) do
			local tsz = entry.tab.tw:getSize()
			local ty = oy + strip_y + math.floor((strip_h - tsz.h) / 2)
			entry.tab.tw:paintTo(bb, ox + entry.x, ty)
			if entry.tab.active then
				paintFilledRect(bb, Blitbuffer.isColor8(black), ox + entry.x, ty + tsz.h + S(2), tsz.w, ul_h, black)
			end
		end
		if pinned_close then
			paintFilledRect(bb, Blitbuffer.isColor8(dark_gray), ox + pinned_x, oy + strip_y + S(6), thin, strip_h - S(12), dark_gray)
			if pinned_icon_w then
				pinned_icon_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - icon_sz) / 2), oy + strip_y + math.floor((strip_h - icon_sz) / 2))
			elseif pinned_text_w then
				local ptsz = pinned_text_w:getSize()
				pinned_text_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - ptsz.w) / 2), oy + strip_y + math.floor((strip_h - ptsz.h) / 2))
			end
		end
		paintFrame(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, thin, dark_gray, r)
	end

	return y + strip_h
end

function ButtonBarEditor:buildPreviewStrip(y)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local strip_y = y
	local strip_h = self.preview_h
	local strip_x = self.pad
	local strip_w = self.inner_w
	local visible = self:getVisible()
	local inline_visible = {}
	local pinned_close = nil
	for _i, action in ipairs(visible) do
		if isPinnedClose(self, action) then
			pinned_close = action
		else
			inline_visible[#inline_visible + 1] = action
		end
	end
	if self:isKindleTextTabsMode() then
		return self:buildKindleTextPreviewStrip(y, inline_visible, pinned_close)
	end
	if self:isKindleStyle() and self:isKindleTabIconsEnabled() then
		local tab_visible = {}
		for _i, action in ipairs(inline_visible) do
			if isKindleTabAction(action) then
				tab_visible[#tab_visible + 1] = action
			end
		end
		inline_visible = tab_visible
	end
	local r = S(8)
	local icon_sz = S(26)

	local pinned_w = pinned_close and S(48) or 0
	local main_strip_w = strip_w - pinned_w
	local pinned_icon_w, pinned_text_w, pinned_x
	if pinned_close then
		pinned_x = strip_x + main_strip_w
		pinned_icon_w, pinned_text_w = self:buildPinnedCloseSlot(pinned_close, icon_sz, pinned_w)
		if self.on_open_inspector then
			local pid = pinned_close.id
			self:addHitBox(pinned_x, strip_y, pinned_w, strip_h, function()
				self.on_open_inspector(pid, self)
			end)
		end
	end

	if #inline_visible == 0 then
		local empty_tw = self:textw(_("No buttons shown"), self.f_small, main_strip_w - S(16), dark_gray)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			paintRounded(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, white, r)
			local esz = empty_tw:getSize()
			empty_tw:paintTo(bb, ox + strip_x + math.floor((main_strip_w - esz.w) / 2), oy + strip_y + math.floor((strip_h - esz.h) / 2))
			if pinned_close then
				paintFilledRect(bb, Blitbuffer.isColor8(dark_gray), ox + pinned_x, oy + strip_y + S(6), thin, strip_h - S(12), dark_gray)
				if pinned_icon_w then
					pinned_icon_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - icon_sz) / 2), oy + strip_y + math.floor((strip_h - icon_sz) / 2))
				elseif pinned_text_w then
					local ptsz = pinned_text_w:getSize()
					pinned_text_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - ptsz.w) / 2), oy + strip_y + math.floor((strip_h - ptsz.h) / 2))
				end
			end
			paintFrame(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, thin, dark_gray, r)
		end
		return y + strip_h
	end

	local arrow_w = S(34)
	local slot_min_w = S(50)
	local max_slots_no_scroll = math.max(1, math.floor(main_strip_w / slot_min_w))
	local needs_scroll = #inline_visible > max_slots_no_scroll
	local inner_strip_x = needs_scroll and (strip_x + arrow_w) or strip_x
	local inner_strip_w = needs_scroll and (main_strip_w - 2 * arrow_w) or main_strip_w
	local max_slots = math.max(1, math.floor(inner_strip_w / slot_min_w))
	local shown_count = math.min(#inline_visible, max_slots)
	local max_offset = math.max(0, #inline_visible - shown_count)
	self.preview_offset = math.max(0, math.min(max_offset, self.preview_offset or 0))
	local slot_w = math.floor(inner_strip_w / shown_count)

	local slots = {}
	for i = 1, shown_count do
		local action = inline_visible[self.preview_offset + i]
		local action_id = action.id
		local sx = inner_strip_x + (i - 1) * slot_w
		local sw = (i == shown_count) and (inner_strip_w - (shown_count - 1) * slot_w) or slot_w
		local spec = self.get_action_icon_spec and self.get_action_icon_spec(action_id) or nil
		local icon_w = (spec and (spec.icon_file or spec.icon)) and self:makeIconWidget(spec, icon_sz, false) or nil
		local text_w = nil
		if not icon_w then
			local lbl = (spec and spec.text) or (self.get_action_label and self.get_action_label(action)) or "?"
			text_w = self:textw(lbl, self.f_badge, sw - S(6), black)
		end
		slots[i] = { x = sx, w = sw, icon_w = icon_w, text_w = text_w }
		if self.on_open_inspector then
			self:addHitBox(sx, strip_y, sw, strip_h, function()
				self.on_open_inspector(action_id, self)
			end)
		end
	end

	local prev_tw, next_tw
	if needs_scroll then
		local can_prev = self.preview_offset > 0
		local can_next = self.preview_offset < max_offset
		prev_tw = self:textw("‹", self.f_title, arrow_w, can_prev and black or light_gray)
		next_tw = self:textw("›", self.f_title, arrow_w, can_next and black or light_gray)
		if can_prev then
			self:addHitBox(strip_x, strip_y, arrow_w, strip_h, function()
				self.preview_offset = math.max(0, self.preview_offset - 1)
				self:rebuild()
			end)
		end
		if can_next then
			self:addHitBox(strip_x + main_strip_w - arrow_w, strip_y, arrow_w, strip_h, function()
				self.preview_offset = math.min(max_offset, self.preview_offset + 1)
				self:rebuild()
			end)
		end
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, white, r)
		if needs_scroll then
			local psz = prev_tw:getSize()
			prev_tw:paintTo(bb, ox + strip_x + math.floor((arrow_w - psz.w) / 2), oy + strip_y + math.floor((strip_h - psz.h) / 2))
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + inner_strip_x, oy + strip_y + S(4), thin, strip_h - S(8), light_gray)
			local rx = ox + strip_x + main_strip_w - arrow_w
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), rx, oy + strip_y + S(4), thin, strip_h - S(8), light_gray)
			local nsz = next_tw:getSize()
			next_tw:paintTo(bb, rx + math.floor((arrow_w - nsz.w) / 2), oy + strip_y + math.floor((strip_h - nsz.h) / 2))
		end
		for i, slot in ipairs(slots) do
			if i > 1 then
				paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + slot.x, oy + strip_y + S(8), thin, strip_h - S(16), light_gray)
			end
			if slot.icon_w then
				slot.icon_w:paintTo(bb, ox + slot.x + math.floor((slot.w - icon_sz) / 2), oy + strip_y + math.floor((strip_h - icon_sz) / 2))
			elseif slot.text_w then
				local tsz = slot.text_w:getSize()
				slot.text_w:paintTo(bb, ox + slot.x + math.floor((slot.w - tsz.w) / 2), oy + strip_y + math.floor((strip_h - tsz.h) / 2))
			end
		end
		if pinned_close then
			paintFilledRect(bb, Blitbuffer.isColor8(dark_gray), ox + pinned_x, oy + strip_y + S(6), thin, strip_h - S(12), dark_gray)
			if pinned_icon_w then
				pinned_icon_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - icon_sz) / 2), oy + strip_y + math.floor((strip_h - icon_sz) / 2))
			elseif pinned_text_w then
				local ptsz = pinned_text_w:getSize()
				pinned_text_w:paintTo(bb, ox + pinned_x + math.floor((pinned_w - ptsz.w) / 2), oy + strip_y + math.floor((strip_h - ptsz.h) / 2))
			end
		end
		paintFrame(bb, ox + strip_x, oy + strip_y, strip_w, strip_h, thin, dark_gray, r)
	end

	return y + strip_h
end

function ButtonBarEditor:buildButtonsBody(y)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local disabled_arrow = Blitbuffer.COLOR_GRAY or Blitbuffer.COLOR_GRAY_9 or dark_gray
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)

	-- Optional segmented 0: Context selector (Dictionary | Translate | Wikipedia)
	local has_inherit_row = self:hasInheritRow()
	local inherit_on = has_inherit_row
		and type(self.is_context_inherit) == "function"
		and self.is_context_inherit(self.bar_context) == true
	if self.enable_context_tabs then
		local function selectContext(ctx_id)
			return function()
				if self.bar_context ~= ctx_id then
					self.bar_context = ctx_id
					self.buttons_page = 1
					self.preview_offset = 0
					self:rebuild()
				end
			end
		end
		y = self:buildSegmented(y, self.ctx_bar_h, {
			{ text = _("Dictionary"), selected = self.bar_context == "dictionary", on_tap = selectContext("dictionary") },
			{ text = _("Translate"), selected = self.bar_context == "translate", on_tap = selectContext("translate") },
			{ text = _("Wikipedia"), selected = self.bar_context == "wikipedia", on_tap = selectContext("wikipedia") },
		}, false) + self.ctx_bar_gap
	end

	-- Segmented 1: Button display (Icons | Text | Mixed)
	local cur_display = self.get_button_display and self.get_button_display() or C.BUTTON_DISPLAY_ICONS
	y = self:buildSegmented(y, self.seg_h, {
		{
			text = _("Icons"),
			selected = cur_display == C.BUTTON_DISPLAY_ICONS,
			on_tap = function()
				if cur_display ~= C.BUTTON_DISPLAY_ICONS and self.set_button_display then
					self.set_button_display(C.BUTTON_DISPLAY_ICONS)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Text"),
			selected = cur_display == C.BUTTON_DISPLAY_TEXT,
			on_tap = function()
				if cur_display ~= C.BUTTON_DISPLAY_TEXT and self.set_button_display then
					self.set_button_display(C.BUTTON_DISPLAY_TEXT)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Mixed"),
			selected = cur_display == C.BUTTON_DISPLAY_MIXED,
			on_tap = function()
				if cur_display ~= C.BUTTON_DISPLAY_MIXED and self.set_button_display then
					self.set_button_display(C.BUTTON_DISPLAY_MIXED)
					self:rebuild()
				end
			end,
		},
	}, false) + S(6)

	-- Segmented 2: Icon set (Line | Duotone | Custom)
	local cur_set = self.get_icon_set and self.get_icon_set() or C.ICON_SET_LINE
	local set_disabled = (cur_display == C.BUTTON_DISPLAY_TEXT)
	y = self:buildSegmented(y, self.seg_h, {
		{
			text = _("Line"),
			selected = cur_set == C.ICON_SET_LINE,
			on_tap = function()
				if cur_set ~= C.ICON_SET_LINE and self.set_icon_set then
					self.set_icon_set(C.ICON_SET_LINE)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Duotone"),
			selected = cur_set == C.ICON_SET_DUOTONE,
			on_tap = function()
				if cur_set ~= C.ICON_SET_DUOTONE and self.set_icon_set then
					self.set_icon_set(C.ICON_SET_DUOTONE)
					self:rebuild()
				end
			end,
		},
		{
			text = _("Custom"),
			selected = cur_set == C.ICON_SET_CUSTOM,
			on_tap = function()
				local has_folder = self.has_custom_folder and self.has_custom_folder()
				if not has_folder and self.on_pick_custom_folder then
					self.on_pick_custom_folder(self)
				elseif cur_set ~= C.ICON_SET_CUSTOM and self.set_icon_set then
					self.set_icon_set(C.ICON_SET_CUSTOM)
					self:rebuild()
				end
			end,
		},
	}, set_disabled) + S(8)

	-- Conditional Kindle tab icons row (visible only when Popup style is Kindle)
	y = self:buildKindleBar(y)

	-- Live horizontal bar preview
	y = self:buildPreviewStrip(y) + S(8)

	-- Optional Inherit toggle row (Translate / Wikipedia / Full-screen editor)
	local list_area_h = self:getActiveListPageHeight()
	if has_inherit_row then
		local inh_y = y
		local inh_h = self.inherit_row_h
		local inh_sz = S(18)
		local inh_tw = self:textw(self.inherit_label or _("Inherit from Dictionary"), self.f_small, self.inner_w - inh_sz - S(10), black)
		self:addHitBox(self.pad, inh_y, self.inner_w, inh_h, function()
			self.set_context_inherit(self.bar_context, not inherit_on)
			self.buttons_page = 1
			self:rebuild()
		end)
		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ry = oy + inh_y
			paintCheckbox(bb, ox + self.pad + S(4), ry + math.floor((inh_h - inh_sz) / 2), inh_sz, inherit_on, black, white, dark_gray)
			local isz = inh_tw:getSize()
			inh_tw:paintTo(bb, ox + self.pad + S(4) + inh_sz + S(8), ry + math.floor((inh_h - isz.h) / 2))
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + inh_h - 1, self.inner_w, 1, light_gray)
		end
		y = y + inh_h
	end

	-- Paginated compact list (active reorderable 1..N first, optional pinned Close,
	-- then hidden rows grouped under compact non-interactive headings).
	local items, visible_total = buildButtonItems(self)
	local pages = paginateButtonItems(self, items, list_area_h)
	local total_pages = math.max(1, #pages)
	self.buttons_page = math.max(1, math.min(total_pages, self.buttons_page))

	local list_top = y
	local page_entries = pages[self.buttons_page] or {}

	local check_col_w = S(44)
	local check_sz = S(20)
	local gutter = S(4)
	local icon_col_w = S(36)
	local icon_sz = math.min(C.KOREADER_ICON_SIZE or S(22), S(22))
	local arrow_w = S(44)
	local chevron_w = S(18)

	for _idx, entry in ipairs(page_entries) do
		local item = entry.item
		local row_y = list_top + entry.y_offset
		local rh = item.h

		if item.kind == "heading" then
			local h_tw = self:textw(item.text or "", self.f_heading, self.inner_w - S(16), dark_gray)
			self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
				local ry = oy + row_y
				paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + S(2), self.inner_w, rh - S(4), light_gray)
				local hsz = h_tw:getSize()
				h_tw:paintTo(bb, ox + self.pad + S(8), ry + math.floor((rh - hsz.h) / 2))
			end
		else
			local action = item.action
			local action_id = action.id
			local is_checked = self.is_action_visible and self.is_action_visible(action_id) or false
			local in_bar = item.in_bar
			local is_pinned = item.is_pinned
			local row_locked = inherit_on and action.kind ~= "context_button"
			local show_reorder = in_bar and not is_pinned and not inherit_on
			local vis_pos = item.vis_pos
			local spec = self.get_action_icon_spec and self.get_action_icon_spec(action_id) or nil
			local force_text_tab = self:isKindleTextTabsMode() and isKindleTabAction(action)
			local icon_w = (not force_text_tab and spec and (spec.icon_file or spec.icon))
				and self:makeIconWidget(spec, icon_sz, not in_bar) or nil
			local badge_tw = nil
			if not icon_w then
				local lbl = (spec and spec.text) or (self.get_action_label and self.get_action_label(action)) or "?"
				badge_tw = self:textw(lbl, self.f_small, icon_col_w - S(8), in_bar and black or dark_gray)
			end

			local name_str
			if item.hide_source then
				name_str = action.label or action_id
			else
				name_str = self.format_action_name and self.format_action_name(action) or (action.label or action_id)
			end
			if show_reorder and vis_pos then
				name_str = T("%1. %2", vis_pos, name_str)
			end

			local tap_x = self.pad + check_col_w + gutter
			local right_controls_w = show_reorder and (2 * arrow_w + gutter) or 0
			local name_x = tap_x + icon_col_w
			local name_w = math.max(S(40), self.inner_w - check_col_w - gutter - icon_col_w - chevron_w - right_controls_w - S(2))
			local name_tw = self:textw(name_str, self.f_body, name_w, in_bar and black or dark_gray)
			local chev_tw = self.on_open_inspector and self:textw("›", self.f_title, chevron_w, in_bar and dark_gray or disabled_arrow) or nil

			-- Direct 1-tap checkbox hit-box (disabled for inherited rows while Inherit is ON).
			if not row_locked then
				self:addHitBox(self.pad, row_y, check_col_w, rh, function()
					if self.set_action_visible then
						self.set_action_visible(action_id, not is_checked)
					end
					self:rebuild()
				end)
			end

			-- Entire center zone (icon + name + chevron) opens mini-inspector
			if self.on_open_inspector then
				local tap_w = icon_col_w + name_w + chevron_w + S(2)
				self:addHitBox(tap_x, row_y, tap_w, rh, function()
					self.on_open_inspector(action_id, self)
				end)
			end

			local up_tw, down_tw
			local can_up = show_reorder and vis_pos and vis_pos > 1
			local can_down = show_reorder and vis_pos and vis_pos < visible_total
			local up_x = self.pad + self.inner_w - 2 * arrow_w
			local down_x = self.pad + self.inner_w - arrow_w
			if show_reorder then
				up_tw = self:textw("↑", self.f_body, arrow_w, can_up and black or disabled_arrow)
				down_tw = self:textw("↓", self.f_body, arrow_w, can_down and black or disabled_arrow)
				-- Tap moves by one slot; hold jumps to the first / last active slot.
				local function moveTo(target_pos)
					return function()
						if self.move_visible_action_to then
							self.move_visible_action_to(action_id, target_pos)
						end
						self:followAction(action_id)
						self:rebuild()
					end
				end
				if can_up then
					self:addHitBox(up_x, row_y, arrow_w, rh, function()
						if self.move_visible_action then
							self.move_visible_action(action_id, -1)
						end
						self:followAction(action_id)
						self:rebuild()
					end, moveTo(1))
				end
				if can_down then
					self:addHitBox(down_x, row_y, arrow_w, rh, function()
						if self.move_visible_action then
							self.move_visible_action(action_id, 1)
						end
						self:followAction(action_id)
						self:rebuild()
					end, moveTo(visible_total))
				end
			end

			local is_group_boundary = item.separator_dark
			self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
				local ry = oy + row_y
				paintCheckbox(
					bb,
					ox + self.pad + math.floor((check_col_w - check_sz) / 2),
					ry + math.floor((rh - check_sz) / 2),
					check_sz,
					is_checked,
					row_locked and disabled_arrow or black,
					white,
					row_locked and light_gray or dark_gray
				)

				local ix = ox + tap_x
				if icon_w then
					local draw_ix = ix + math.floor((icon_col_w - icon_sz) / 2)
					local draw_iy = ry + math.floor((rh - icon_sz) / 2)
					icon_w:paintTo(bb, draw_ix, draw_iy)
					if not in_bar and bb.lightenRect then
						bb:lightenRect(draw_ix, draw_iy, icon_sz, icon_sz)
					end
				elseif badge_tw then
					local bsz = badge_tw:getSize()
					local bw = math.min(icon_col_w - S(4), bsz.w + S(8))
					local bh = S(24)
					local bx = ix + math.floor((icon_col_w - bw) / 2)
					local by = ry + math.floor((rh - bh) / 2)
					paintFrame(bb, bx, by, bw, bh, thin, in_bar and dark_gray or light_gray, S(4))
					badge_tw:paintTo(bb, bx + math.floor((bw - bsz.w) / 2), by + math.floor((bh - bsz.h) / 2))
				end

				local nsz = name_tw:getSize()
				name_tw:paintTo(bb, ox + name_x, ry + math.floor((rh - nsz.h) / 2))

				if chev_tw then
					local csz = chev_tw:getSize()
					chev_tw:paintTo(bb, ox + name_x + name_w + S(2), ry + math.floor((rh - csz.h) / 2))
				end

				if show_reorder then
					local usz = up_tw:getSize()
					local dsz = down_tw:getSize()
					up_tw:paintTo(bb, ox + up_x + math.floor((arrow_w - usz.w) / 2), ry + math.floor((rh - usz.h) / 2))
					down_tw:paintTo(bb, ox + down_x + math.floor((arrow_w - dsz.w) / 2), ry + math.floor((rh - dsz.h) / 2))
				end

				local sep_color = is_group_boundary and dark_gray or light_gray
				local sep_h = is_group_boundary and math.max(1, thin) or 1
				paintFilledRect(bb, Blitbuffer.isColor8(sep_color), ox + self.pad, ry + rh - sep_h, self.inner_w, sep_h, sep_color)
			end
		end
	end

	y = list_top + list_area_h
	y = self:buildPager(y, self.buttons_page, total_pages)
	return y
end

function ButtonBarEditor:buildFontBody(y)
	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	local font_items = self:getFontList()
	local rows_cap = self:getFontPageSize()
	local pages_for_font = math.max(1, math.ceil(#font_items / rows_cap))
	self.font_page = math.max(1, math.min(pages_for_font, self.font_page))

	-- Live sample banner rendered in the currently selected font face (safe fallback to cfont).
	local active_item = font_items[1]
	for _i, item in ipairs(font_items) do
		if item.checked_func and item.checked_func() then
			active_item = item
			break
		end
	end
	local active_label = active_item and (active_item.text_func and active_item.text_func() or active_item.text) or ""
	local preview_face = safeGetFace(
		active_item and active_item._font_filename or "cfont",
		20,
		"cfont",
		active_item and active_item._font_faceindex or nil
	)
	local banner_y = y
	local banner_h = self.preview_h
	local sample_tw = self:textw(_("lexicon"), preview_face, math.floor(self.inner_w * 0.45), black)
	local caption_tw = self:textw(active_label, self.f_small, math.floor(self.inner_w * 0.50), dark_gray)
	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		paintRounded(bb, ox + self.pad, oy + banner_y, self.inner_w, banner_h, white, S(8))
		paintFrame(bb, ox + self.pad, oy + banner_y, self.inner_w, banner_h, thin, dark_gray, S(8))
		local ssz = sample_tw:getSize()
		sample_tw:paintTo(bb, ox + self.pad + S(12), oy + banner_y + math.floor((banner_h - ssz.h) / 2))
		local csz = caption_tw:getSize()
		caption_tw:paintTo(bb, ox + self.pad + self.inner_w - S(12) - csz.w, oy + banner_y + math.floor((banner_h - csz.h) / 2))
	end

	local total_h = self:getButtonsTopChromeHeight() + self.list_h
	local list_top = y + banner_h + S(8)
	local row_h = self.row_h
	local start_idx = (self.font_page - 1) * rows_cap + 1
	local end_idx = math.min(#font_items, start_idx + rows_cap - 1)
	local radio_sz = S(18)
	local radio_col_w = S(36)

	for idx = start_idx, end_idx do
		local item = font_items[idx]
		local row_y = list_top + (idx - start_idx) * row_h
		local label = item.text_func and item.text_func() or item.text or ""
		local checked = item.checked_func and item.checked_func() and true or false
		local label_tw = self:textw(label, self.f_body, self.inner_w - radio_col_w - S(6), black)

		self:addHitBox(self.pad, row_y, self.inner_w, row_h, function()
			if item.callback then
				item.callback()
			end
			if self.on_font_selected then
				self.on_font_selected(item, self)
			end
			self:rebuild()
		end)

		self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
			local ry = oy + row_y
			paintRadio(
				bb,
				ox + self.pad + math.floor((radio_col_w - radio_sz) / 2),
				ry + math.floor((row_h - radio_sz) / 2),
				radio_sz,
				checked,
				black,
				dark_gray
			)
			local lsz = label_tw:getSize()
			label_tw:paintTo(bb, ox + self.pad + radio_col_w, ry + math.floor((row_h - lsz.h) / 2))
			paintFilledRect(bb, Blitbuffer.isColor8(light_gray), ox + self.pad, ry + row_h - 1, self.inner_w, 1, light_gray)
		end
	end

	y = y + total_h
	y = self:buildPager(y, self.font_page, pages_for_font)
	return y
end

function ButtonBarEditor:buildPager(y, page, total_pages)
	local black = Blitbuffer.COLOR_BLACK
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)
	if total_pages <= 1 then
		return y + self.pager_h
	end
	local py = y + S(2)
	local btn_w = S(56)
	local btn_h = self.pager_h - S(4)
	local can_prev = page > 1
	local can_next = page < total_pages
	local prev_tw = self:textw("‹", self.f_title, btn_w, can_prev and black or light_gray)
	local next_tw = self:textw("›", self.f_title, btn_w, can_next and black or light_gray)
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
		paintFrame(bb, ox + prev_x, oy + py, btn_w, btn_h, thin, can_prev and black or light_gray, S(6))
		prev_tw:paintTo(bb, ox + prev_x + math.floor((btn_w - psz.w) / 2), oy + py + math.floor((btn_h - psz.h) / 2))
		page_tw:paintTo(bb, ox + self.pad + math.floor((self.inner_w - csz.w) / 2), oy + py + math.floor((btn_h - csz.h) / 2))
		paintFrame(bb, ox + next_x, oy + py, btn_w, btn_h, thin, can_next and black or light_gray, S(6))
		next_tw:paintTo(bb, ox + next_x + math.floor((btn_w - nsz.w) / 2), oy + py + math.floor((btn_h - nsz.h) / 2))
	end

	return y + self.pager_h
end

function ButtonBarEditor:build()
	self:freeWidgets()
	self._hit_boxes = {}
	self._draw_items = {}

	local black = Blitbuffer.COLOR_BLACK
	local white = Blitbuffer.COLOR_WHITE
	local dark_gray = Blitbuffer.COLOR_DARK_GRAY or black
	local light_gray = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY or dark_gray
	local thin = math.max(1, Size.border and Size.border.thin or 1)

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

	-- Optional Buttons | Font tab bar (card gear button entry point)
	if self.show_font_tab and not self.font_only then
		y = self:buildSegmented(y, self.tab_h, {
			{
				text = _("Buttons"),
				selected = self.current_tab == "buttons",
				on_tap = function()
					if self.current_tab ~= "buttons" then
						self.current_tab = "buttons"
						self:rebuild()
					end
				end,
			},
			{
				text = _("Font"),
				selected = self.current_tab == "font",
				on_tap = function()
					if self.current_tab ~= "font" then
						self.current_tab = "font"
						self.font_page = 1
						self:rebuild()
					end
				end,
			},
		}, false) + self.tab_gap
	end

	-- Active tab body
	if self.current_tab == "font" and (self.show_font_tab or self.font_only) then
		y = self:buildFontBody(y)
	else
		y = self:buildButtonsBody(y)
	end

	-- Footer: [Other plugins checkbox] on left, [Done] primary button on right
	local fy = y + S(6)
	local fh = self.footer_h
	local done_w = math.max(S(110), math.floor(self.inner_w * 0.34))
	local done_x = self.pad + self.inner_w - done_w
	local done_tw = self:textw(_("Done"), self.f_body, done_w - S(12), white)
	self:addHitBox(done_x, fy, done_w, fh, function()
		self:onClose()
	end)

	local ext_toggle_tw, ext_enabled, ext_sz, ext_x
	local pin_toggle_tw, pin_enabled, pin_sz, pin_x
	local show_ext = (self.current_tab == "buttons" and self.set_external_enabled)
	local show_pin = (self.current_tab == "buttons" and self.set_pin_close_right)
	local left_area_w = done_x - self.pad - S(10)
	if show_ext and show_pin then
		local ext_w = math.floor(left_area_w * 0.46)
		local pin_w = left_area_w - ext_w - S(6)
		ext_enabled = self.is_external_enabled and self.is_external_enabled() or false
		ext_sz = S(18)
		ext_x = self.pad
		ext_toggle_tw = self:textw(_("Other plugins"), self.f_small, ext_w - ext_sz - S(8), black)
		self:addHitBox(ext_x, fy, ext_w, fh, function()
			self.set_external_enabled(not ext_enabled)
			self:rebuild()
		end)
		pin_enabled = self.is_pin_close_right and self.is_pin_close_right() or false
		pin_sz = S(18)
		pin_x = ext_x + ext_w + S(6)
		pin_toggle_tw = self:textw(_("Pin Close right"), self.f_small, pin_w - pin_sz - S(8), black)
		self:addHitBox(pin_x, fy, pin_w, fh, function()
			self.set_pin_close_right(not pin_enabled)
			self:rebuild()
		end)
	elseif show_ext then
		ext_enabled = self.is_external_enabled and self.is_external_enabled() or false
		ext_sz = S(18)
		ext_x = self.pad
		ext_toggle_tw = self:textw(_("Other plugins"), self.f_small, left_area_w - ext_sz - S(10), black)
		self:addHitBox(ext_x, fy, left_area_w, fh, function()
			self.set_external_enabled(not ext_enabled)
			self:rebuild()
		end)
	elseif show_pin then
		pin_enabled = self.is_pin_close_right and self.is_pin_close_right() or false
		pin_sz = S(18)
		pin_x = self.pad
		pin_toggle_tw = self:textw(_("Pin Close right"), self.f_small, left_area_w - pin_sz - S(10), black)
		self:addHitBox(pin_x, fy, left_area_w, fh, function()
			self.set_pin_close_right(not pin_enabled)
			self:rebuild()
		end)
	end

	self._draw_items[#self._draw_items + 1] = function(bb, ox, oy)
		if ext_toggle_tw then
			paintCheckbox(bb, ox + ext_x, oy + fy + math.floor((fh - ext_sz) / 2), ext_sz, ext_enabled, black, white, dark_gray)
			local esz = ext_toggle_tw:getSize()
			ext_toggle_tw:paintTo(bb, ox + ext_x + ext_sz + S(8), oy + fy + math.floor((fh - esz.h) / 2))
		end
		if pin_toggle_tw then
			paintCheckbox(bb, ox + pin_x, oy + fy + math.floor((fh - pin_sz) / 2), pin_sz, pin_enabled, black, white, dark_gray)
			local psz = pin_toggle_tw:getSize()
			pin_toggle_tw:paintTo(bb, ox + pin_x + pin_sz + S(8), oy + fy + math.floor((fh - psz.h) / 2))
		end
		paintRounded(bb, ox + done_x, oy + fy, done_w, fh, black, S(8))
		local dsz = done_tw:getSize()
		done_tw:paintTo(bb, ox + done_x + math.floor((done_w - dsz.w) / 2), oy + fy + math.floor((fh - dsz.h) / 2))
		-- Unused border token keeps frame symmetry if theme requires it
		paintFrame(bb, ox + done_x, oy + fy, done_w, fh, thin, black, S(8))
	end
end

function ButtonBarEditor:rebuild()
	self:build()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen, true
	end)
end

function ButtonBarEditor:paintTo(bb, x, y)
	local ox = (x or 0) + self.ox
	local oy = (y or 0) + self.oy
	paintRounded(bb, ox, oy, self.W, self.H, Blitbuffer.COLOR_WHITE, C.CARD_RADIUS)
	for _idx, draw_fn in ipairs(self._draw_items) do
		draw_fn(bb, ox, oy)
	end
	paintFrame(bb, ox, oy, self.W, self.H, self.border_thickness, self.border_color, C.CARD_RADIUS)
end

function ButtonBarEditor:hitTest(ges)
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

function ButtonBarEditor:onTap(_arg, ges)
	local box, inside = self:hitTest(ges)
	if not inside then
		return self:onClose()
	end
	if box and box.on_tap then
		box.on_tap()
	end
	return true
end

-- Consumes every hold so it never leaks to the reader below; only boxes
-- with an on_hold handler (the ↑/↓ arrows) react to it.
function ButtonBarEditor:onHold(_arg, ges)
	local box = self:hitTest(ges)
	if box and box.on_hold then
		box.on_hold()
	end
	return true
end

function ButtonBarEditor:onSwipe(_arg, ges)
	local inside = select(2, self:hitTest(ges))
	if not inside then
		return true
	end
	local dir = ges and ges.direction
	if dir == "west" then
		self:setPage((self.current_tab == "font" and self.font_page or self.buttons_page) + 1)
	elseif dir == "east" then
		self:setPage((self.current_tab == "font" and self.font_page or self.buttons_page) - 1)
	end
	return true
end

function ButtonBarEditor:onShow()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end

function ButtonBarEditor:onClose()
	self:close()
	return true
end

function ButtonBarEditor:close()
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

function ButtonBarEditor:onCloseWidget()
	self._closed = true
	self:freeWidgets()
	UIManager:setDirty(self, function()
		return "partial", self.card.dimen
	end)
end

return ButtonBarEditor
