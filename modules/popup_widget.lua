local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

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
local U = requireLocal("modules/utils")
local Styles = requireLocal("modules/styles")
local ButtonWidgets = requireLocal("modules/button_widgets")
local PreviewButton = ButtonWidgets.PreviewButton
local BreadcrumbWord = ButtonWidgets.BreadcrumbWord
local BreadcrumbIcon = ButtonWidgets.BreadcrumbIcon
local Screen = Device.screen

local function centerVertically(widget, widget_h, target_h)
	local extra = target_h - widget_h
	if extra <= 0 then
		return widget
	end
	local pad_top = math.floor(extra / 2)
	local pad_bottom = extra - pad_top
	return VerticalGroup:new({
		align = "left",
		VerticalSpan:new({ width = pad_top }),
		widget,
		VerticalSpan:new({ width = pad_bottom }),
	})
end

local BUNDLED_ICONS_DIR = ((debug.getinfo(1, "S").source or ""):match("^@(.*/)modules/[^/]+$") or "")
	.. C.CUSTOM_ICONS_DIR_NAME

local function getDefaultCloseIconFile()
	local icon_set = G_reader_settings and G_reader_settings:readSetting(C.SETTING_ICON_SET) or nil
	local candidates = icon_set == C.ICON_SET_DUOTONE
		and { "Close (Duotone).svg", "Close.svg" }
		or { "Close.svg" }
	for _, filename in ipairs(candidates) do
		local path = BUNDLED_ICONS_DIR .. "/" .. filename
		if U.fileExists(path) then
			return path
		end
	end
	return nil
end

local function findPinnedCloseAction(actions, allow_lookup)
	if not allow_lookup or type(actions) ~= "table" then
		return nil, nil
	end
	for index, action in ipairs(actions) do
		if action and action.id == C.ACTION_CLOSE_POPUP then
			return action, index
		end
	end
	return nil, nil
end

local function resolvePinnedCloseIcon(self, action)
	local spec = action and action.spec or nil
	local icon_file = (action and action.pinned_icon_file)
		or (spec and spec.icon_file)
		or self.close_popup_icon_file
		or getDefaultCloseIconFile()
	local icon = (not icon_file) and ((spec and spec.icon) or C.ICON_CLOSE) or nil
	return icon_file, icon
end

local function makeInsetVerticalDivider(width, color, row_h, icon_size)
	local sep_h = math.min(row_h, math.max(icon_size + Screen:scaleBySize(4), math.floor(row_h * 0.6)))
	local line = LineWidget:new({
		background = color,
		dimen = Geom:new({ w = width, h = sep_h }),
	})
	return centerVertically(line, sep_h, row_h)
end

-- Preview popup --------------------------------------------------------------

local FloatingDictionaryPopup = InputContainer:extend({
	-- KOReader's UIManager:sendEvent only ever delivers a gesture event to
	-- the single topmost window in the stack, PLUS any widget flagged
	-- is_always_active (checked next, top to bottom) -- everything else
	-- never sees the event at all, no matter what the topmost widget's own
	-- handler returns. Since FloatingActionMenu (the small "Highlight / Add
	-- Note" style menu) is shown as its own separate top-level window
	-- *above* this one whenever it's visible, this dictionary card would
	-- otherwise never receive swipe-to-change-dictionary or
	-- hold-to-select-text gestures while that menu is open. Flagging this
	-- is_always_active is the mechanism KOReader itself provides for
	-- exactly this ("listen for events even when not on top"; see e.g.
	-- VirtualKeyboard) and has no effect at all in the common case where
	-- this popup already IS the topmost window (it's handled on the first,
	-- normal pass then, before this flag would ever come into play).
	is_always_active = true,
	html_body = nil,
	css = nil,
	html_resource_directory = nil,
	dialog = nil,
	doc_font_size = Screen:scaleBySize(18),
	button_face = nil, -- resolved Font face matching the book's typeface, used for text-fallback buttons
	button_icon_size = nil, -- scaled with A+/A-; falls back to KOREADER_ICON_SIZE
	button_row_height = nil, -- scaled with A+/A-; falls back to BUTTON_HEIGHT
	open_button_settings_callback = nil, -- called after closing, from the gear button
	open_callback = nil,
	actions = nil, -- ordered list of { spec = {icon|icon_file|text}, callback = function() ... end }
	prev_callback = nil,
	next_callback = nil,
	close_preview_callback = nil,
	result_count = 1,
	initial_scroll_to_bottom = false,
	anchor_top = false, -- true when the selection sits low on screen and the
	                    -- panel would otherwise cover it; anchors to the top instead.
	boxes = nil, -- selection boxes (screen-space, same shape showDict/onLookupWord
	                    -- receive) -- lets the card hug the selection itself, the
	                    -- same way FloatingActionMenu (the small menu) already does,
	                    -- instead of anchoring flush to the screen edge.
	popup_position_mode = nil, -- "near_word" (default, hug the selection -- see
	                    -- boxes above), "screen_edge" (auto top/bottom edge),
	                    -- "top" (always pinned to top), "center" (always
	                    -- fixed vertically centered), or "bottom" (always
	                    -- pinned to bottom); user-configurable, see
	                    -- FloatingDictionary:getPopupPositionMode. Only meaningful
	                    -- when center_on_screen is false.
	center_on_screen = false, -- true to center the card both horizontally and
	                    -- vertically instead of anchoring to top/bottom (used
	                    -- by the word-review popup); takes priority over
	                    -- anchor_top, since the two are mutually exclusive
	                    -- positioning modes.
	card_height_ratio = nil, -- fraction of screen height for the card's max
	fixed_height = false, -- when true, always use max_popup_height instead of
	                      -- shrinking dynamically to fit short definitions.
	close_icon_file = nil, -- optional custom SVG/PNG for the top-right Close button
	close_popup_icon_file = nil, -- optional custom SVG/PNG for pinned ACTION_CLOSE_POPUP
	pin_close_right = true, -- when true, ACTION_CLOSE_POPUP is promoted flush-right as an "×" icon; when false, it renders inline in user order
	                         -- height, as chosen by the user in the KOReader
	                         -- settings menu; falls back to PANEL_MAX_HEIGHT_RATIO.
	border_thickness = nil, -- popup border thickness in pixels, as chosen by
	                         -- the user in the settings menu; falls back to
	                         -- POPUP_BORDER_THICKNESS_DEFAULT.
	border_color = nil, -- popup border color (Blitbuffer color), derived from
	                     -- the user's configured border darkness; falls back
	                     -- to POPUP_BORDER_DARKNESS_DEFAULT's color.
	corner_mode = nil, -- "default" | "rounded" | "square"; nil follows active style
	breadcrumb_labels = nil, -- ordered list of strings for the cascade trail; nil/short = hidden
	breadcrumb_callback = nil, -- function(index) called when a non-last breadcrumb word is tapped
	breadcrumb_above_header = false, -- when true, always render breadcrumbs on a dedicated row above the header (even in Kobo Compact)
	lookup_word_callback = nil, -- function(text) called when the user holds/selects a word in the definition body
	open_results_menu_callback = nil, -- function() called when user taps dictionary counter/name/tab to pick a result directly
	toggle_bilingual_callback = nil, -- function(show_bilingual) called when user taps floatdict://bilingual or floatdict://primary
	custom_title = nil, -- string; when set, replaces the breadcrumb strip with a
	                    -- plain left-aligned title (used by the word-review
	                    -- popup instead of the cascade breadcrumb/navigation).
	kindle_tabs = nil, -- Kindle style only: ordered list of
	                   -- { label = string, icon_file = string|nil, icon = string|nil, active = boolean, callback = function|nil }
	                   -- rendered as a left-packed row of tabs (words or icons)
	                   -- in place of the cascade breadcrumb strip.
	kindle_pinned_close = nil, -- Kindle style only: { id, label, icon_file, icon, callback }
	                           -- extracted from kindle_tabs when pin_close_right ~= false
	kindle_top_bar_height = nil, -- Kindle style only: logical px height for the top tab bar
	kindle_bottom_bar_height = nil, -- Kindle style only: logical px height for the bottom bar
	style_id = nil, -- popup presentation style id (POPUP_STYLE_CLASSIC/
	                -- POPUP_STYLE_KOBO/POPUP_STYLE_KOBO_COMPACT/...), as chosen
	                -- by the user in the settings menu; falls back to
	                -- POPUP_STYLE_DEFAULT. Only ever affects layout constants
	                -- and header CSS (see getPopupStyleLayout/
	                -- getPopupStyleHeaderCss) -- never plugin logic or data.
	minimal = false, -- true to show only the word and its definition: drops
	                -- every button, tab, title and breadcrumb, whatever the
	                -- style (see FloatingDictionary:isMinimalModeEnabled).
	header_word = nil, -- Kobo Compact: native headword text rendered beside buttons
	header_counter = nil, -- Kobo Compact: optional " · n/m" counter beside headword
	header_pron = nil, -- Kobo Compact: optional pronunciation text beside headword
	header_font_face = nil, -- Kobo Compact: resolved bold-italic font face for headword
	header_font_is_bold = false, -- true when header_font_face is already a bold font file
	header_meta_face = nil, -- Kobo Compact: resolved muted font face for pron/counter
	thumbnail_widget = nil, -- optional dedicated ImageWidget (e.g. Wikipedia thumbnail)
	thumbnail_bb = nil, -- Blitbuffer owned by this popup; freed once on close/destroy
})

function FloatingDictionaryPopup:init()
	-- ScrollHtmlWidget/HtmlBoxWidget (built below via makeHtmlWidget) keeps
	-- its own reference to `dialog` and uses it internally on every
	-- swipe-to-change-dictionary and scroll/pan-a-long-definition gesture
	-- (to trigger its own redraw/dirty handling). The real, normal-lookup
	-- popup always supplies a live widget here (dialog = dict_self.dialog);
	-- the word-review popup, which has no real dict_self/lookup context
	-- behind it, was being built with dialog = nil, and those exact two
	-- gestures crashing the whole reader traced back to that nil reference.
	-- Falling back to the popup itself -- it's the actual top-level widget
	-- that ends up shown via UIManager:show(), so it's just as live and
	-- valid a reference as dict_self.dialog is for the normal popup -- fixes
	-- this at the source, for every construction site, current and future.
	self.dialog = self.dialog or self

	if self.minimal then
		self.actions = nil
		self.kindle_tabs = nil
		self.kindle_pinned_close = nil
		self.breadcrumb_labels = nil
		self.custom_title = nil
	end

	-- Explicit "top"/"center"/"bottom" pin modes override dynamic anchor_top
	-- before Kindle border placement and vertical swipe-to-dismiss read it.
	if not self.center_on_screen then
		if self.popup_position_mode == C.POPUP_POSITION_TOP then
			self.anchor_top = true
		elseif self.popup_position_mode == C.POPUP_POSITION_BOTTOM then
			self.anchor_top = false
		elseif self.popup_position_mode == C.POPUP_POSITION_CENTER then
			self.center_on_screen = true
		end
	end

	-- Resolve this popup's presentation style once, up front: every layout
	-- constant below reads from this table instead of a fixed module-level
	-- constant, so switching styles never requires touching any of the
	-- logic that follows (dynamic height math, cascade breadcrumb, button
	-- row construction, ...). See the "Popup style" block near the top of
	-- this file for what each style actually configures.
	local layout = Styles.getPopupStyleLayout(self.style_id)
	self._layout = layout

	local screen_width = Screen:getWidth()
	local screen_height = Screen:getHeight()

	-- All cascade cards now share the exact same position and size (no
	-- per-depth inset/peek-behind effect); a new card fully replaces the
	-- previous one visually instead of nesting inside it.
	local side_margin = layout.card_outer_side_margin
	local edge_margin = layout.card_outer_bottom_margin

	-- Inset the card from the screen edges so the rounded corners read as a
	-- floating card rather than a full-bleed bar.
	self.width = screen_width - 2 * side_margin

	local height_ratio = self.card_height_ratio or C.PANEL_MAX_HEIGHT_RATIO
	local prelim_max_h = math.min(
		math.max(1, math.floor(screen_height * height_ratio) - edge_margin),
		math.max(1, screen_height - 2 * edge_margin)
	)
	local show_close_button = height_ratio >= C.CARD_FULLSCREEN_CLOSE_RATIO
		or (screen_height - prelim_max_h) < Screen:scaleBySize(96)
	-- Reserve top clearance when tall/full-screen so the card docks cleanly
	-- below any top status/header bar (clock, book title, battery) instead of
	-- slicing across its text; bottom keeps the style's own outer edge margin
	-- (0 on Kindle for flush bottom docking, 6-10dp on Classic/Kobo).
	local top_margin = show_close_button
		and math.max(edge_margin, C.CARD_FULLSCREEN_TOP_CLEARANCE)
		or edge_margin
	local bottom_margin = edge_margin
	-- Minimal mode keeps the tall card's top clearance above, but not its
	-- Close button: tapping outside, swiping or Back still dismiss it.
	-- Titled review cards (Word to review) always offer a header Close button.
	local has_close_button = (show_close_button or self.custom_title ~= nil) and not self.minimal
	-- A "Close popup" button the user added to the bar always wins: it stays
	-- where they put it at any card height, with no second automatic X on top.
	-- Titled review cards keep their header Close button.
	if has_close_button and not self.custom_title then
		local user_has_close = type(self.kindle_pinned_close) == "table"
		for _, list in ipairs({ self.actions or {}, self.kindle_tabs or {} }) do
			for _, entry in ipairs(list) do
				if entry.id == C.ACTION_CLOSE_POPUP then
					user_has_close = true
				end
			end
		end
		if user_has_close then
			has_close_button = false
		end
	end
	self._has_auto_close = has_close_button
	local max_available_height = math.max(1, screen_height - top_margin - bottom_margin)
	local max_popup_height = math.min(
		math.max(1, math.floor(screen_height * height_ratio) - bottom_margin),
		max_available_height
	)

	if Device:isTouchDevice() then
		local range = Geom:new({ x = 0, y = 0, w = screen_width, h = screen_height })
		self.ges_events = {
			TapClose = { GestureRange:new({ ges = "tap", range = range }) },
			SwipeFollow = { GestureRange:new({ ges = "swipe", range = range }) },
			HoldStartText = { GestureRange:new({ ges = "hold", range = range }) },
			HoldPanText = { GestureRange:new({ ges = "hold_pan", range = range }) },
			HoldReleaseText = { GestureRange:new({ ges = "hold_release", range = range }) },
		}
	end

	self:registerKeyEvents()

	local border_thickness = self.border_thickness or C.POPUP_BORDER_THICKNESS_DEFAULT
	local border_color = self.border_color or Blitbuffer.Color8(math.floor((1 - C.POPUP_BORDER_DARKNESS_DEFAULT) * 255 + 0.5))
	-- top_border_only (Kindle style): a single rule along the very top
	-- edge instead of a border on all four sides. FrameContainer gets
	-- bordersize 0, so horizontal width is the full self.width; Classic/Kobo
	-- draw a border on left and right, so inner rows must leave room for
	-- 2 * frame_bordersize or FrameContainer overflows into the right margin.
	local frame_bordersize = layout.top_border_only and 0 or border_thickness
	local inner_card_width = math.max(1, self.width - 2 * frame_bordersize)

	local content_width = math.max(C.MIN_CONTENT_WIDTH, inner_card_width - layout.content_padding_left - layout.content_padding_right)
	local buttons_in_header = layout.buttons_in_header and true or false
	local buttons_full_width = inner_card_width
	local panel_padding_top = layout.panel_padding_top
	local panel_padding_bottom = layout.panel_padding_bottom
	local breadcrumb_gap = layout.breadcrumb_gap

	-- Preserve original icon size for Kindle top tabs before any bottom-bar
	-- height override adjusts the footer button row independently.
	self._kindle_tab_icon_size = self.button_icon_size or C.KOREADER_ICON_SIZE

	if self.style_id == C.POPUP_STYLE_KINDLE and type(self.kindle_bottom_bar_height) == "number" then
		local bottom_h = Screen:scaleBySize(self.kindle_bottom_bar_height)
		self.button_row_height = bottom_h
		local max_icon = math.max(Screen:scaleBySize(16), bottom_h - Screen:scaleBySize(12))
		self.button_icon_size = math.min(self.button_icon_size or C.KOREADER_ICON_SIZE, max_icon)
		panel_padding_bottom = math.min(layout.panel_padding_bottom, math.max(0, math.floor(bottom_h * 0.12)))
	end

	local buttons
	local buttons_height = 0
	local header_rows = {}
	local header_extra_height = 0

	-- Breadcrumb strip: only built (and only takes up space) when there's an
	-- actual cascade trail (2+ steps) to show. Sits glued to the top of the
	-- card, above the word/definition area, with its own thin separator line.
	--
	-- custom_title (used by the word-review popup) reuses this exact same
	-- slot -- same height accounting, same separator line below it -- but
	-- renders a plain left-aligned label instead of the tappable cascade
	-- trail, and is never combined with an actual breadcrumb (a review card
	-- never has cascade history of its own).
	--
	-- Kindle's own tab row (self.kindle_tabs, see the field comment above)
	-- reuses this exact same slot too, and only when there's no real
	-- cascade trail to show instead -- a genuine 2+-deep breadcrumb (the
	-- user tapped a cross-reference link) still takes priority, so
	-- back-navigation through the chain is never lost under Kindle style.
	local has_breadcrumb = not self.custom_title
		and type(self.breadcrumb_labels) == "table"
		and #self.breadcrumb_labels > 1
	local has_kindle_tabs = not self.custom_title
		and type(self.kindle_tabs) == "table"
		and #self.kindle_tabs > 0
	self._inline_breadcrumb = false
	local prebuilt_header_widget = nil
	local has_top_bar = (self.custom_title ~= nil) or has_breadcrumb or has_kindle_tabs

	local close_gap = Screen:scaleBySize(8)
	local top_close_btn = nil
	local top_close_w = 0
	local top_close_h = 0
	local allow_close_icon = has_close_button or (self.pin_close_right ~= false)
	local pinned_close_entry = findPinnedCloseAction(self.actions, allow_close_icon)
	local pinned_close_custom_icon = nil
	if self.style_id == C.POPUP_STYLE_KINDLE and allow_close_icon then
		if type(self.kindle_pinned_close) == "table"
			and self.kindle_pinned_close.is_custom_icon and self.kindle_pinned_close.icon_file then
			pinned_close_custom_icon = self.kindle_pinned_close.icon_file
		elseif has_kindle_tabs then
			for _, tab in ipairs(self.kindle_tabs) do
				if tab and tab.id == C.ACTION_CLOSE_POPUP and tab.is_custom_icon and tab.icon_file then
					pinned_close_custom_icon = tab.icon_file
					break
				end
			end
		end
	end
	if not pinned_close_custom_icon and pinned_close_entry
		and pinned_close_entry.pinned_icon_custom and pinned_close_entry.pinned_icon_file then
		pinned_close_custom_icon = pinned_close_entry.pinned_icon_file
	end
	self._pinned_close_custom_icon = pinned_close_custom_icon

	-- Kobo Compact (buttons_in_header): try fitting the full cascade
	-- breadcrumb inline in the center slot of the header row so short trails
	-- save a full vertical row. When the trail or buttons leave too little
	-- space (or when breadcrumb_above_header is set), fall back cleanly to
	-- the separate top bar row below without running an inline probe.
	if buttons_in_header and has_breadcrumb and not self.custom_title and not has_kindle_tabs
		and not self.breadcrumb_above_header then
		local candidate_header, used_inline = self:makeHeaderWithButtons(content_width, has_close_button, true)
		if used_inline then
			self._inline_breadcrumb = true
			prebuilt_header_widget = candidate_header
			has_breadcrumb = false
			has_top_bar = false
		elseif has_close_button then
			-- Auto-close belongs on the top breadcrumb row once the trail
			-- overflows out of the header, so discard this probe and rebuild
			-- the header without an inline auto-close below.
			if candidate_header and type(candidate_header.free) == "function" then
				pcall(candidate_header.free, candidate_header)
			end
			self._close_button = nil
		else
			prebuilt_header_widget = candidate_header
		end
	end
	local has_pinned_kindle_close = not has_close_button
		and not self.minimal
		and self.style_id == C.POPUP_STYLE_KINDLE
		and has_kindle_tabs
		and self.pin_close_right ~= false
		and type(self.kindle_pinned_close) == "table"
	local show_top_close = has_close_button or has_pinned_kindle_close
	local defer_kindle_close = show_top_close
		and has_kindle_tabs and not has_breadcrumb
		and self.style_id == C.POPUP_STYLE_KINDLE
	local top_close_opts = nil
	if has_pinned_kindle_close then
		top_close_opts = self.kindle_pinned_close
	elseif pinned_close_custom_icon then
		top_close_opts = { icon_file = pinned_close_custom_icon }
	end
	if show_top_close and (has_top_bar or not buttons_in_header) then
		if defer_kindle_close then
			local base_close_icon = self._kindle_tab_icon_size or self.button_icon_size or C.KOREADER_ICON_SIZE
			top_close_w = math.max(Screen:scaleBySize(44), base_close_icon + Size.padding.button)
		else
			local title_icon_size = self.custom_title
				and math.max(Screen:scaleBySize(16), math.min(Screen:scaleBySize(22), Screen:scaleBySize(layout.breadcrumb_font_size + 8)))
				or nil
			local title_btn_h = self.custom_title
				and math.max(Screen:scaleBySize(28), title_icon_size + Screen:scaleBySize(8))
				or nil
			top_close_btn = self:makeCloseButton(
				title_btn_h,
				title_icon_size,
				0,
				top_close_opts
			)
			local csz = top_close_btn:getSize()
			top_close_w = (csz and csz.w) or Screen:scaleBySize(44)
			top_close_h = (csz and csz.h) or Screen:scaleBySize(44)
			self._close_button = top_close_btn
			self._top_close_button = top_close_btn
		end
	end

	local first_top_max_w = (top_close_btn or defer_kindle_close)
		and math.max(1, content_width - top_close_w - close_gap)
		or content_width

	local breadcrumb = has_breadcrumb and self:makeBreadcrumb(first_top_max_w) or nil
	local title_widget = self.custom_title and TextWidget:new({
		text = self.custom_title,
		face = Font:getFace("cfont", layout.breadcrumb_font_size),
		bold = true,
		max_width = first_top_max_w,
	}) or nil
	local kindle_tabs_widget
	if has_kindle_tabs then
		local tabs_max_w = (not breadcrumb and (top_close_btn or defer_kindle_close)) and first_top_max_w or content_width
		kindle_tabs_widget = self:makeKindleTabsRow(tabs_max_w)
		if self.style_id == C.POPUP_STYLE_KINDLE and type(self.kindle_top_bar_height) == "number" then
			local target_h = Screen:scaleBySize(self.kindle_top_bar_height)
			panel_padding_top = math.min(Screen:scaleBySize(4), math.max(0, math.floor(target_h * 0.1)))
			breadcrumb_gap = math.min(layout.breadcrumb_gap, math.max(1, math.floor(target_h * 0.1)))
		end
	end
	if defer_kindle_close then
		local m = self._kindle_tab_metrics
		top_close_btn = self:makeCloseButton(
			m and m.slot_h or nil,
			m and m.icon_size or nil,
			m and m.icon_offset_y or 0,
			top_close_opts
		)
		local csz = top_close_btn:getSize()
		top_close_w = (csz and csz.w) or top_close_w
		top_close_h = (csz and csz.h) or Screen:scaleBySize(44)
		self._close_button = top_close_btn
		self._top_close_button = top_close_btn
	end

	if buttons_in_header then
		local header_widget = prebuilt_header_widget
			or self:makeHeaderWithButtons(content_width, has_close_button and not has_top_bar, false)
		local header_h = self:getWidgetHeight(header_widget, self.button_row_height or C.BUTTON_HEIGHT)
		local sep_top = layout.header_separator_gap_top or Screen:scaleBySize(4)
		local sep_h = layout.button_row_separator_width
		local sep_bottom = layout.header_separator_gap_bottom or Screen:scaleBySize(6)

		table.insert(header_rows, HorizontalGroup:new({
			HorizontalSpan:new({ width = layout.content_padding_left }),
			header_widget,
			HorizontalSpan:new({ width = layout.content_padding_right }),
		}))
		table.insert(header_rows, VerticalSpan:new({ width = sep_top }))
		table.insert(header_rows, HorizontalGroup:new({
			HorizontalSpan:new({ width = layout.content_padding_left }),
			LineWidget:new({
				background = layout.body_separator_color,
				dimen = Geom:new({ w = content_width, h = sep_h }),
			}),
			HorizontalSpan:new({ width = layout.content_padding_right }),
		}))
		table.insert(header_rows, VerticalSpan:new({ width = sep_bottom }))
		header_extra_height = header_h + sep_top + sep_h + sep_bottom
	else
		buttons = self:makeButtons(buttons_full_width)
		buttons_height = self:getWidgetHeight(buttons, self.button_row_height or C.BUTTON_HEIGHT)
	end

	local breadcrumb_rows = {}
	local breadcrumb_extra_height = 0
	local top_widgets = {}
	-- The cascade breadcrumb (or custom title) sits on top; Kindle's button
	-- row (Dictionary | buttons...) always stays, right under the breadcrumb
	-- when there is one, so navigating through links never drops the buttons.
	if breadcrumb or title_widget then
		table.insert(top_widgets, breadcrumb or title_widget)
	end
	if kindle_tabs_widget then
		table.insert(top_widgets, kindle_tabs_widget)
	end
	if #top_widgets > 0 then
		local top_height = 0
		local row_gap = Screen:scaleBySize(6)
		for top_index, top_widget in ipairs(top_widgets) do
			local widget_height = self:getWidgetHeight(top_widget, Screen:scaleBySize(layout.breadcrumb_font_size + 6))
			-- Pad each row out to the exact same total width as the other rows
			-- in the card (html body, separator, buttons) with a trailing
			-- filler span, so it stays flush left instead of being re-centered.
			local top_widget_width = (top_widget:getSize() and top_widget:getSize().w) or 0
			if top_index > 1 then
				table.insert(breadcrumb_rows, VerticalSpan:new({ width = row_gap }))
				top_height = top_height + row_gap
			end
			if top_index == 1 and top_close_btn then
				local close_slot = top_close_btn
				local close_slot_h = top_close_h
				if defer_kindle_close and self._kindle_tab_metrics then
					local reserve = self._kindle_tab_metrics.bar_reserve or 0
					if reserve > 0 then
						close_slot = VerticalGroup:new({
							align = "right",
							top_close_btn,
							VerticalSpan:new({ width = reserve }),
						})
						close_slot_h = top_close_h + reserve
					end
				end
				local row_h = math.max(widget_height, close_slot_h)
				local top_filler = math.max(0, content_width - top_widget_width - top_close_w)
				table.insert(breadcrumb_rows, HorizontalGroup:new({
					HorizontalSpan:new({ width = layout.content_padding_left }),
					centerVertically(top_widget, widget_height, row_h),
					HorizontalSpan:new({ width = top_filler }),
					centerVertically(close_slot, close_slot_h, row_h),
					HorizontalSpan:new({ width = layout.content_padding_right }),
				}))
				top_height = top_height + row_h
			else
				local top_filler = math.max(0, content_width - top_widget_width)
				table.insert(breadcrumb_rows, HorizontalGroup:new({
					HorizontalSpan:new({ width = layout.content_padding_left }),
					top_widget,
					HorizontalSpan:new({ width = top_filler }),
					HorizontalSpan:new({ width = layout.content_padding_right }),
				}))
				top_height = top_height + widget_height
			end
		end
		table.insert(breadcrumb_rows, VerticalSpan:new({ width = breadcrumb_gap }))
		table.insert(breadcrumb_rows, LineWidget:new({
			background = layout.breadcrumb_separator_color,
			dimen = Geom:new({ w = inner_card_width, h = layout.button_row_separator_width }),
		}))
		table.insert(breadcrumb_rows, VerticalSpan:new({ width = layout.breadcrumb_bottom_margin }))
		breadcrumb_extra_height = top_height + breadcrumb_gap + layout.button_row_separator_width + layout.breadcrumb_bottom_margin
	elseif top_close_btn then
		-- Near-fullscreen Classic/Kobo card without a breadcrumb/title: place
		-- the Close button in the top-right corner without adding a redundant
		-- empty divider line above the headword.
		panel_padding_top = math.min(panel_padding_top, Screen:scaleBySize(4))
		local close_filler = math.max(0, content_width - top_close_w)
		table.insert(breadcrumb_rows, HorizontalGroup:new({
			HorizontalSpan:new({ width = layout.content_padding_left }),
			HorizontalSpan:new({ width = close_filler }),
			top_close_btn,
			HorizontalSpan:new({ width = layout.content_padding_right }),
		}))
		breadcrumb_extra_height = top_close_h
	end

	-- top_border_only (Kindle): only the top edge gets a border-thickness
	-- worth of extra height (a single rule); Classic/Kobo reserve
	-- border_thickness on both the top and bottom edge, since their
	-- FrameContainer draws a real border on all four sides.
	local border_height_allowance = layout.top_border_only and math.max(1, border_thickness) or (2 * border_thickness)
	-- Kindle with the card docked at the TOP of the screen: its top rule
	-- would sit at the screen edge and is useless, so that same black rule
	-- (same color/thickness/renderer as the one shown when the card is at
	-- the bottom) is used as the separator under the dictionary name instead
	-- of the gray hairline. When tall/full-screen (show_close_button), always
	-- draw the crisp top rule below the top status bar instead.
	local kindle_top_docked = (layout.top_border_only and self.anchor_top and not show_close_button and not self.center_on_screen) and true or false
	local body_sep_h = layout.button_row_separator_width
	local body_sep_color = layout.body_separator_color
	local kindle_end_line_h = 0
	if layout.top_border_only or buttons_in_header or self.minimal then
		-- Minimal mode: no footer buttons, so nothing to separate.
		-- Kindle: the gray hairline above the footer is not drawn at all.
		-- Kobo Compact: buttons live in the header, so there is no footer bar.
		body_sep_h = 0
	end
	if kindle_top_docked then
		-- Card at the top: one clean black line as the very last row of the
		-- card, so nothing white sits below it -- just the book page.
		border_height_allowance = 0
		kindle_end_line_h = math.max(1, border_thickness)
	elseif layout.top_border_only and self.center_on_screen then
		-- Centered Kindle panel floats over book text: draw both top and
		-- bottom rules so both edges read clearly.
		kindle_end_line_h = math.max(1, border_thickness)
	end

	local thumb_h = 0
	local thumb_gap = 0
	if self.thumbnail_widget then
		local tsz = self.thumbnail_widget.getSize and self.thumbnail_widget:getSize() or nil
		thumb_h = (tsz and tonumber(tsz.h)) or 0
		if thumb_h > 0 then
			thumb_gap = Screen:scaleBySize(6)
		end
	end

	local footer_gap_top = buttons_in_header and 0 or layout.text_button_gap
	local footer_gap_sep = buttons_in_header and 0 or layout.button_row_separator_gap
	local fixed_height = panel_padding_top + breadcrumb_extra_height + header_extra_height
		+ thumb_h + thumb_gap
		+ footer_gap_top + body_sep_h + footer_gap_sep + buttons_height
		+ panel_padding_bottom + border_height_allowance + kindle_end_line_h
	local min_html_height = Screen:scaleBySize(40)
	local max_html_height = math.max(max_popup_height - fixed_height, min_html_height)

	-- Dynamic height: `max_html_height` (derived from the user's configured
	-- max-height setting, card_height_ratio) is now a ceiling, not a fixed
	-- size. We first build the html widget at that ceiling -- this is also
	-- the final widget used whenever we can't safely tell how tall the
	-- content actually is -- and then, when possible, measure the content's
	-- own natural height and shrink down to it so short
	-- definitions/translations/synonyms/error messages ("No hay
	-- coincidencias", etc.) don't leave a big empty gap under the text.
	-- Content taller than the ceiling is left exactly as before: clamped to
	-- max_html_height with the html widget's own scrolling (swipe/tap or the
	-- scroll bar), unchanged.
	self.htmlwidget = self:makeHtmlWidget(content_width, max_html_height, self.html_body)
	local html_height = max_html_height

	if not self.fixed_height then
		local natural_height = self:getHtmlContentHeight(self.htmlwidget)
			or self:estimateHtmlContentHeight(content_width, self.html_body)
		if natural_height and natural_height < max_html_height then
			html_height = math.max(min_html_height, math.ceil(natural_height) + Screen:scaleBySize(12))
			html_height = math.min(html_height, max_html_height)
			if html_height < max_html_height then
				-- Resize the existing MuPDF document in place (re-layout only,
				-- no second HTML/CSS parse or widget allocation). Fall back to
				-- rebuilding only for minimal stubs/widgets without layoutDocument.
				local resized = self:resizeHtmlWidget(self.htmlwidget, html_height)
				if resized == false then
					html_height = max_html_height
				elseif resized == nil then
					local shrunk_widget = self:makeHtmlWidget(content_width, html_height, self.html_body)
					if self:isHtmlWidgetOverflowing(shrunk_widget) then
						-- Shrinking triggered unnecessary scrolling; keep the full
						-- ceiling height so short entries stay visible without swiping.
						self:freeHtmlWidget(shrunk_widget)
						html_height = max_html_height
					else
						local old_widget = self.htmlwidget
						self.htmlwidget = shrunk_widget
						-- The replaced widget is not part of the final widget tree,
						-- so CloseWidget propagation will never reach it; release its
						-- MuPDF document / blitbuffer explicitly.
						self:freeHtmlWidget(old_widget)
					end
				end
			end
		end
	end

	self.height = fixed_height + html_height
	local target_y
	if not self.center_on_screen then
		-- Hug the card as close as possible to the actual selection, the
		-- same way the small "Highlight / Add Note" menu (FloatingActionMenu)
		-- already does: just above or just below the selection's own
		-- bounding box, rather than flush against the top/bottom screen
		-- edge. When the full card height plus the 8dp gap fits on either side
		-- of the word, place it on the roomier fitting side with that gap
		-- preserved. When neither side fits (typical with tall 70-100% cards
		-- or cards near the screen midpoint), keep the user's requested
		-- height and anchor to the top or bottom screen edge instead of
		-- shrinking the card. Skip selection boxes when none exist or when
		-- the user chose an edge-anchored mode ("screen_edge", "top",
		-- "bottom").
		local gap = Screen:scaleBySize(8)
		local sel_top, sel_bottom
		local is_edge_mode = self.popup_position_mode == C.POPUP_POSITION_SCREEN_EDGE
			or self.popup_position_mode == C.POPUP_POSITION_TOP
			or self.popup_position_mode == C.POPUP_POSITION_BOTTOM
		if not is_edge_mode then
			for _, box in ipairs(self.boxes or {}) do
				if type(box) == "table" and type(box.y) == "number" and type(box.h) == "number" and box.h > 0 then
					local y0, y1 = box.y, box.y + box.h
					sel_top = sel_top and math.min(sel_top, y0) or y0
					sel_bottom = sel_bottom and math.max(sel_bottom, y1) or y1
				end
			end
		end

		local min_y = top_margin
		local max_bottom = screen_height - bottom_margin
		local max_y = max_bottom - self.height
		if sel_top and sel_bottom then
			local sel_y0 = math.floor(sel_top)
			local sel_y1 = math.ceil(sel_bottom)
			local top_candidate = sel_y0 - gap - self.height
			local bottom_candidate = sel_y1 + gap
			local fits_top = top_candidate >= min_y
			local fits_bottom = (bottom_candidate + self.height) <= max_bottom
			local avail_above = sel_y0 - gap - min_y
			local avail_below = max_bottom - (sel_y1 + gap)
			local prefer_top = (avail_above > avail_below)
				or (avail_above == avail_below and self.anchor_top)

			if fits_top and fits_bottom then
				target_y = prefer_top and top_candidate or bottom_candidate
				self.anchor_top = prefer_top
			elseif fits_top then
				target_y = top_candidate
				self.anchor_top = true
			elseif fits_bottom then
				target_y = bottom_candidate
				self.anchor_top = false
			elseif max_y < min_y then
				target_y = math.max(top_margin, math.floor((screen_height - self.height) / 2))
			else
				target_y = prefer_top and min_y or max_y
				self.anchor_top = prefer_top
			end
		elseif max_y < min_y then
			target_y = math.max(top_margin, math.floor((screen_height - self.height) / 2))
		else
			-- No usable selection boxes (or edge mode): anchor cleanly inside
			-- the top safe-area and bottom outer margins.
			target_y = self.anchor_top and min_y or max_y
		end
	end

	if self.initial_scroll_to_bottom and self.htmlwidget and self.htmlwidget.htmlbox_widget then
		local box = self.htmlwidget.htmlbox_widget
		if box.page_count and box.page_count > 1 and box.setPageNumber then
			box:setPageNumber(box.page_count)
			if self.htmlwidget._updateScrollBar then
				self.htmlwidget:_updateScrollBar()
			end
		end
	end

	self._fills_screen = (max_available_height - self.height) < Screen:scaleBySize(48)

	local body_rows = {}
	if layout.top_border_only and not kindle_top_docked then
		table.insert(body_rows, LineWidget:new({
			background = border_color,
			dimen = Geom:new({ w = self.width, h = math.max(1, border_thickness) }),
		}))
	end
	table.insert(body_rows, VerticalSpan:new({ width = panel_padding_top }))
	for _, row in ipairs(breadcrumb_rows) do
		table.insert(body_rows, row)
	end
	for _, row in ipairs(header_rows) do
		table.insert(body_rows, row)
	end
	if self.thumbnail_widget and thumb_h > 0 then
		table.insert(body_rows, HorizontalGroup:new({
			HorizontalSpan:new({ width = layout.content_padding_left }),
			CenterContainer:new({
				dimen = Geom:new({ w = content_width, h = thumb_h }),
				self.thumbnail_widget,
			}),
			HorizontalSpan:new({ width = layout.content_padding_right }),
		}))
		table.insert(body_rows, VerticalSpan:new({ width = thumb_gap }))
	end
	table.insert(body_rows, HorizontalGroup:new({
		HorizontalSpan:new({ width = layout.content_padding_left }),
		self.htmlwidget,
		HorizontalSpan:new({ width = layout.content_padding_right }),
	}))
	if not buttons_in_header then
		table.insert(body_rows, VerticalSpan:new({ width = layout.text_button_gap }))
		if body_sep_h > 0 then
			table.insert(body_rows, LineWidget:new({
				background = body_sep_color,
				dimen = Geom:new({ w = inner_card_width, h = body_sep_h }),
			}))
		end
		table.insert(body_rows, VerticalSpan:new({ width = layout.button_row_separator_gap }))
		table.insert(body_rows, buttons)
	end
	table.insert(body_rows, VerticalSpan:new({ width = panel_padding_bottom }))
	if kindle_end_line_h > 0 then
		table.insert(body_rows, LineWidget:new({
			background = border_color,
			dimen = Geom:new({ w = self.width, h = kindle_end_line_h }),
		}))
	end

	self.container = FrameContainer:new({
		background = Blitbuffer.COLOR_WHITE,
		bordersize = frame_bordersize,
		color = border_color,
		radius = Styles.resolveCardRadius(self.style_id, self.corner_mode),
		margin = 0,
		padding = 0,
		VerticalGroup:new(body_rows),
	})

	local card_row = HorizontalGroup:new({
		HorizontalSpan:new({ width = side_margin }),
		self.container,
		HorizontalSpan:new({ width = side_margin }),
	})

	if self.center_on_screen then
		-- Word-review popup: centered inside the safe vertical band so tall
		-- cards still clear any top status bar cleanly.
		if top_margin > bottom_margin then
			self.card_y = top_margin + math.max(0, math.floor((max_available_height - self.height) / 2))
			self[1] = VerticalGroup:new({
				VerticalSpan:new({ width = self.card_y }),
				card_row,
			})
		else
			self.card_y = math.max(0, math.floor((screen_height - self.height) / 2))
			self[1] = CenterContainer:new({
				dimen = Screen:getSize(),
				card_row,
			})
		end
	else
		self.card_y = math.max(0, math.floor(target_y))
		self[1] = VerticalGroup:new({
			VerticalSpan:new({ width = self.card_y }),
			card_row,
		})
	end
end

-- Builds the cascade breadcrumb strip (e.g. "... -> Patas -> Pelo -> ADN ->
-- Vivo -> Hidrocarburo"), or returns nil when there's nothing to show (fewer
-- than 2 steps in the trail). Words are built from the *end* backwards so the
-- most recent lookup (always kept, always bold) is guaranteed to fit; older
-- words are added while there's still room, and a leading "..." replaces
-- whatever didn't fit. The whole thing never exceeds `width`.
function FloatingDictionaryPopup:measureFullBreadcrumbWidth()
	local labels = self.breadcrumb_labels
	if type(labels) ~= "table" or #labels <= 1 then
		return nil
	end
	local layout = self._layout or Styles.getPopupStyleLayout(self.style_id)
	local face = Font:getFace("cfont", layout.breadcrumb_font_size)
	local count = #labels

	local function measure(text, bold)
		local probe = TextWidget:new({ text = text, face = face, bold = bold })
		local w = probe:getSize().w
		probe:free()
		return w
	end

	local arrow_w = measure(C.BREADCRUMB_ARROW_TEXT, false)
	local total_w = arrow_w * (count - 1)
	for i = 1, count do
		total_w = total_w + measure(labels[i], i == count)
	end
	return total_w
end

function FloatingDictionaryPopup:makeBreadcrumb(width, no_truncate, item_height)
	local labels = self.breadcrumb_labels
	if type(labels) ~= "table" or #labels <= 1 then
		return nil
	end

	local layout = self._layout or Styles.getPopupStyleLayout(self.style_id)
	local face = Font:getFace("cfont", layout.breadcrumb_font_size)
	local count = #labels

	local included_from = 1
	if not no_truncate then
		local function measure(text, bold)
			local probe = TextWidget:new({ text = text, face = face, bold = bold })
			local w = probe:getSize().w
			probe:free()
			return w
		end

		local arrow_w = measure(C.BREADCRUMB_ARROW_TEXT, false)
		local ellipsis_w = measure(C.BREADCRUMB_ELLIPSIS_TEXT, false)

		-- Walk backwards from the last (current, bold) word, greedily including
		-- older steps while they still fit alongside their arrow.
		included_from = count + 1 -- lowest index included so far (exclusive bound)
		local used_width = 0

		for i = count, 1, -1 do
			local is_last = (i == count)
			local word_w = measure(labels[i], is_last)
			local arrow_cost = is_last and 0 or arrow_w
			local candidate_width = used_width + word_w + arrow_cost

			-- Reserve room for a leading "... -> " unless this is already word 1
			-- (in which case there's nothing left to truncate, so no ellipsis
			-- needed and the full trail is used as-is).
			local reserve = (i > 1) and (ellipsis_w + arrow_w) or 0

			if i < count and candidate_width + reserve > width then
				break
			end

			used_width = candidate_width
			included_from = i
		end

		-- Degenerate case: even the single last word doesn't fit the width on its
		-- own. Show just the word, bounded by `width` so it never overflows the
		-- card frame (or pushes a top-right Close button off-edge).
		if included_from > count then
			included_from = count
		end
	end

	local widgets = {}
	local truncated = included_from > 1
	local arrow_color = (type(item_height) == "number" and item_height > 0)
		and (Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK)
		or nil

	local function alignItem(w)
		if type(item_height) == "number" and item_height > 0 then
			local sz = w:getSize()
			local h = (sz and sz.h) or 0
			if h > 0 and h < item_height then
				return centerVertically(w, h, item_height)
			end
		end
		return w
	end

	if truncated then
		table.insert(widgets, alignItem(TextWidget:new({ text = C.BREADCRUMB_ELLIPSIS_TEXT, face = face })))
		table.insert(widgets, alignItem(TextWidget:new({ text = C.BREADCRUMB_ARROW_TEXT, face = face, fgcolor = arrow_color })))
	end

	for i = included_from, count do
		local is_last = (i == count)
		if is_last then
			table.insert(widgets, alignItem(TextWidget:new({
				text = labels[i],
				face = face,
				bold = true,
				max_width = (not truncated and included_from == count) and width or nil,
			})))
		else
			table.insert(widgets, BreadcrumbWord:new({
				text = labels[i],
				face = face,
				bold = false,
				height = (type(item_height) == "number" and item_height > 0) and item_height or nil,
				callback = self.breadcrumb_callback and function()
					self.breadcrumb_callback(i)
				end,
			}))
			table.insert(widgets, alignItem(TextWidget:new({
				text = C.BREADCRUMB_ARROW_TEXT,
				face = face,
				fgcolor = arrow_color,
			})))
		end
	end

	return HorizontalGroup:new(widgets)
end

-- Kindle style only: renders self.kindle_tabs (see the field comment above)
-- as a left-packed row of plain text tabs, one after another (never
-- stretched to fill the row like the footer's "justify" buttons), matching
-- the reference screenshot's "Dictionary  Wikipedia  Translate  Search"
-- line. "Dictionary" is always first; every other entry is a button the
-- user configured (text buttons AND buttons from other plugins), in exactly
-- the order the user set. Reuses BreadcrumbWord (a bare tappable label, no
-- border/background/padding of its own) instead of PreviewButton
-- specifically so the first tab's text lines up exactly flush with the
-- definition body's own left margin. The active tab (always "Dictionary")
-- is bold/black, carries a relatively thick bar underneath it, and is not
-- tappable; the others are plain-weight, gray, sit flush with the active
-- tab's baseline, and each tap directly runs that action.
--
-- Labels are NEVER truncated: every tab is exactly as wide as its own full
-- text (there is no max_width / ellipsis anywhere in this row). If the whole
-- row would be wider than the popup, the gap between tabs shrinks first and,
-- only if that still isn't enough, the font size is reduced a step at a time
-- until every full label fits on the one row.
function FloatingDictionaryPopup:makeKindleTabsRow(width)
	local tabs = self.kindle_tabs
	if type(tabs) ~= "table" or #tabs == 0 then
		return HorizontalGroup:new({})
	end
	if self._has_auto_close then
		local filtered = {}
		for _, tab in ipairs(tabs) do
			if not (tab and tab.id == C.ACTION_CLOSE_POPUP) then
				table.insert(filtered, tab)
			end
		end
		tabs = filtered
		if #tabs == 0 then
			return HorizontalGroup:new({})
		end
	end

	local layout = self._layout or Styles.getPopupStyleLayout(self.style_id)
	local base_font_size = layout.breadcrumb_font_size + 2
	local min_font_size = math.max(8, base_font_size - 8)
	local base_gap = Screen:scaleBySize(20)
	local min_gap = Screen:scaleBySize(8)
	local bar_thickness = Screen:scaleBySize(3)
	-- Constant tight gap between the active label/icon and its underline bar,
	-- independent of Top bar height so taller bars never detach the indicator.
	local bar_gap = Screen:scaleBySize(2)
	local gap_count = #tabs - 1

	local target_bar_h = type(self.kindle_top_bar_height) == "number"
		and Screen:scaleBySize(self.kindle_top_bar_height) or nil
	local max_content_h = target_bar_h
		and math.max(Screen:scaleBySize(16), target_bar_h - bar_thickness - bar_gap) or nil
	local base_icon_size = self._kindle_tab_icon_size or self.button_icon_size or C.KOREADER_ICON_SIZE
	if max_content_h then
		base_icon_size = math.min(base_icon_size, math.max(Screen:scaleBySize(16), max_content_h - Screen:scaleBySize(4)))
	end
	local min_icon_size = Screen:scaleBySize(16)

	local function tabHasIcon(tab)
		return tab.icon_file ~= nil or tab.icon ~= nil
	end

	-- Total width of all tabs (icons + full, untruncated text labels) at given sizes.
	-- Also tracks the reference text tab's metrics (height/baseline) so icon tabs
	-- can be aligned vertically to the text's optical center without shrinking any
	-- tab's touch area, plus per-tab internal horizontal padding so mixed rows
	-- (text + icon tabs) keep identical visual edge-to-edge gaps.
	local function measureTabs(font_size, icon_size, icon_slot_w)
		local face = Font:getFace("cfont", font_size)
		local total = 0
		local content_total = 0
		local max_h = 0
		local text_h = nil
		local text_baseline = nil
		local has_icon = false
		local has_text = false
		local pads = {}
		for idx, tab in ipairs(tabs) do
			if tabHasIcon(tab) then
				has_icon = true
				local slot_w = math.max(icon_size, icon_slot_w)
				local pad_l = math.floor((slot_w - icon_size) / 2)
				local pad_r = slot_w - icon_size - pad_l
				total = total + slot_w
				content_total = content_total + icon_size
				max_h = math.max(max_h, icon_size)
				pads[idx] = { l = pad_l, r = pad_r }
			else
				has_text = true
				local probe = TextWidget:new({
					text = tab.label or "",
					face = face,
					bold = tab.active and true or false,
				})
				local size = probe:getSize()
				local pw = size and size.w or 0
				local ph = size and size.h or 0
				total = total + pw
				content_total = content_total + pw
				max_h = math.max(max_h, ph)
				if not text_h or tab.active then
					text_h = ph
					local ok_bl, bl = pcall(function()
						return probe.getBaseline and probe:getBaseline() or nil
					end)
					text_baseline = (ok_bl and type(bl) == "number" and bl > 0) and bl or nil
				end
				probe:free()
				pads[idx] = { l = 0, r = 0 }
			end
		end
		local max_adj_pad = 0
		for i = 1, #tabs - 1 do
			local adj = pads[i].r + pads[i + 1].l
			if adj > max_adj_pad then
				max_adj_pad = adj
			end
		end
		local outer_pad = #tabs > 0 and (pads[1].l + pads[#tabs].r) or 0
		return {
			face = face,
			total = total,
			content_total = content_total,
			outer_pad = outer_pad,
			max_adj_pad = max_adj_pad,
			pads = pads,
			is_mixed = has_icon and has_text,
			max_h = max_h,
			text_h = text_h,
			text_baseline = text_baseline,
		}
	end

	local function computeGap(m)
		if gap_count <= 0 then
			return 0
		end
		if m.is_mixed then
			local min_vgap = math.max(min_gap, m.max_adj_pad)
			local max_vgap = math.max(base_gap, m.max_adj_pad)
			local free = math.floor((width - m.content_total - m.outer_pad) / gap_count)
			return math.max(min_vgap, math.min(max_vgap, free))
		end
		local free = math.floor((width - m.total) / gap_count)
		return math.max(min_gap, math.min(base_gap, free))
	end

	local function rowWidth(m, g)
		if m.is_mixed then
			return m.content_total + m.outer_pad + g * gap_count
		end
		return m.total + g * gap_count
	end

	local font_size = base_font_size
	local icon_size = base_icon_size
	local icon_slot_w = math.max(icon_size, Screen:scaleBySize(32))
	local m = measureTabs(font_size, icon_size, icon_slot_w)
	local gap = computeGap(m)
	while (font_size > min_font_size or icon_size > min_icon_size or icon_slot_w > icon_size)
		and rowWidth(m, gap) > width do
		if icon_slot_w > icon_size then
			icon_slot_w = math.max(icon_size, icon_slot_w - Screen:scaleBySize(2))
		else
			if font_size > min_font_size then
				font_size = font_size - 1
			end
			if icon_size > min_icon_size then
				icon_size = math.max(min_icon_size, icon_size - Screen:scaleBySize(2))
				icon_slot_w = icon_size
			end
		end
		m = measureTabs(font_size, icon_size, icon_slot_w)
		gap = computeGap(m)
	end

	local face = m.face
	local content_max_h = m.max_h
	local ref_text_h = m.text_h
	local ref_text_baseline = m.text_baseline

	local slot_h = target_bar_h
		and math.max(content_max_h + bar_thickness, target_bar_h)
		or (content_max_h + bar_gap + bar_thickness)

	-- Align icon tabs to the optical center of the text tabs on the same row.
	-- FreeType TextWidget boxes include extra leading above the cap/x-height and
	-- descender room below the baseline, so geometrically centered icons sit
	-- slightly higher than text labels like "Dictionary", "WordReference", "X-Ray".
	local icon_offset_y = 0
	if ref_text_h and ref_text_h > 0 and slot_h and slot_h > icon_size then
		local text_top = math.floor((slot_h - ref_text_h) / 2)
		local baseline = ref_text_baseline or (ref_text_h * 0.785)
		local optical_h = ref_text_h * 0.40 -- ~x-height ratio for sans-serif labels (e.g. Noto Sans)
		local text_optical_center = text_top + baseline - optical_h / 2
		local geo_center = slot_h / 2
		icon_offset_y = math.floor(text_optical_center - geo_center + 0.5)
	end
	self._kindle_tab_metrics = {
		slot_h = slot_h,
		icon_size = icon_size,
		bar_reserve = 0,
		icon_offset_y = icon_offset_y,
		bar_gap = bar_gap,
		bar_thickness = bar_thickness,
	}

	local active_color = layout.tab_active_color or Blitbuffer.COLOR_BLACK
	local inactive_color = layout.tab_inactive_color or Blitbuffer.COLOR_BLACK
	local disabled_color = layout.tab_disabled_color or Blitbuffer.COLOR_GRAY
	local inactive_icon_dim = layout.tab_inactive_icon_dim == true

	local widgets = {}
	for index, tab in ipairs(tabs) do
		if index > 1 then
			local span_w = m.is_mixed
				and math.max(0, gap - m.pads[index - 1].r - m.pads[index].l)
				or gap
			if span_w > 0 then
				table.insert(widgets, HorizontalSpan:new({ width = span_w }))
			end
		end

		local is_disabled = tab.disabled == true
		local tab_widget
		if tabHasIcon(tab) then
			tab_widget = BreadcrumbIcon:new({
				icon_file = tab.icon_file,
				icon = tab.icon,
				icon_width = icon_size,
				icon_height = icon_size,
				width = icon_slot_w,
				height = slot_h,
				offset_y = icon_offset_y,
				underline_thickness = tab.active and bar_thickness or 0,
				underline_gap = bar_gap,
				underline_color = tab.active and active_color or nil,
				dim = is_disabled or ((not tab.active) and inactive_icon_dim),
				callback = (not is_disabled) and tab.callback or nil,
			})
		else
			tab_widget = BreadcrumbWord:new({
				text = tab.label,
				face = face,
				bold = tab.active and true or false,
				-- Explicit pure black for the active tab, dark gray for
				-- inactive interactive tabs (sharp e-ink legibility), and
				-- medium gray only for explicitly disabled tabs.
				fgcolor = tab.active and active_color or (is_disabled and disabled_color or inactive_color),
				height = slot_h,
				underline_thickness = tab.active and bar_thickness or 0,
				underline_gap = bar_gap,
				underline_color = tab.active and active_color or nil,
				callback = (not is_disabled) and tab.callback or nil,
			})
		end

		table.insert(widgets, tab_widget)
	end

	return HorizontalGroup:new(widgets)
end

-- Builds the top-right Close button shown when the card is tall enough to
-- leave little or no outside-tap area on e-ink. Flush-right aligned with
-- padding_right = 0 so the "×" lines up optically with the content's right
-- margin (text and divider lines), while the >=44dp touch area extends inward.
function FloatingDictionaryPopup:makeCloseButton(btn_height, explicit_icon_size, icon_offset_y, opts)
	local base_icon = explicit_icon_size
		or self._kindle_tab_icon_size
		or self.button_icon_size
		or C.KOREADER_ICON_SIZE
	local icon_size = explicit_icon_size or base_icon
	local min_touch = Screen:scaleBySize(44)
	local target_h = btn_height and math.max(icon_size + Screen:scaleBySize(4), btn_height) or min_touch
	local target_w = math.max(min_touch, icon_size + Size.padding.button)
	local icon_file = (opts and opts.icon_file) or self.close_icon_file or getDefaultCloseIconFile()
	local icon = (not icon_file) and ((opts and opts.icon) or C.ICON_CLOSE) or nil
	local cb = (opts and opts.callback) or function()
		return self:onClosePreview()
	end
	return PreviewButton:new({
		icon_file = icon_file,
		icon = icon,
		width = target_w,
		height = target_h,
		icon_width = icon_size,
		icon_height = icon_size,
		icon_offset_y = icon_offset_y or 0,
		align = "right",
		padding_right = 0,
		show_parent = self,
		callback = cb,
	})
end

-- Kobo Compact only: renders the headword (plus optional pronunciation and
-- result counter) on the left and the compact action buttons packed on the
-- right, all inside a single HorizontalGroup of width `content_width`. If
-- the user configured too many/wide buttons to leave room for the headword,
-- falls back cleanly to placing the compact buttons on a second row directly
-- beneath the headword so nothing overflows the card frame. When
-- `include_close_button` is true, the Close ("×") button stays pinned to the
-- right edge of the headword row (row 1) even when action buttons wrap to
-- row 2, aligned flush with the content's right margin.
function FloatingDictionaryPopup:makeHeaderWithButtons(content_width, include_close_button, try_inline_breadcrumb)
	local layout = self._layout or Styles.getPopupStyleLayout(self.style_id)
	local button_height = self.button_row_height or C.BUTTON_HEIGHT
	local icon_size = self.button_icon_size or C.KOREADER_ICON_SIZE
	local compact_icon_size = math.floor(icon_size * (layout.button_icon_scale or 1))
	local compact_height = math.max(
		math.floor(button_height * (layout.button_height_scale or 1)),
		compact_icon_size + Screen:scaleBySize(4)
	)
	local button_gap = layout.button_compact_gap or 0
	local header_gap = Screen:scaleBySize(8)

	local min_touch = Screen:scaleBySize(44)
	local close_icon_size = compact_icon_size
	local close_min_height = math.max(compact_height, min_touch)
	local close_btn = nil
	local close_w = 0
	local close_h = 0
	if include_close_button then
		local opts = self._pinned_close_custom_icon and { icon_file = self._pinned_close_custom_icon } or nil
		close_btn = self:makeCloseButton(close_min_height, close_icon_size, 0, opts)
		local csz = close_btn:getSize()
		close_w = (csz and csz.w) or min_touch
		close_h = (csz and csz.h) or close_min_height
		self._close_button = close_btn
	end

	local ordinary_actions = {}
	for index, action in ipairs(self.actions or {}) do
		local spec = action.spec or { icon = C.ICON_SEARCH }
		-- Keep the user-configured Close popup action button pinned as an "×"
		-- icon flush-right on row 1 (matching the automatic tall-card Close
		-- button). When an auto Close button already exists (>=85% or top bar),
		-- suppress the duplicate regardless of pin_close_right.
		if action.id == C.ACTION_CLOSE_POPUP and (self._has_auto_close or self.pin_close_right ~= false) then
			if not self._has_auto_close and not close_btn and not self._top_close_button then
				local close_icon_file, close_icon = resolvePinnedCloseIcon(self, action)
				close_btn = PreviewButton:new({
					icon = close_icon,
					icon_file = close_icon_file,
					disabled = spec.disabled,
					width = math.max(min_touch, close_icon_size + Size.padding.button),
					height = close_min_height,
					icon_width = close_icon_size,
					icon_height = close_icon_size,
					align = "right",
					padding_right = 0,
					show_parent = self,
					callback = function()
						return self:onActionButton(index)
					end,
					hold_callback = action.hold_callback and function()
						return self:onHoldActionButton(index)
					end or nil,
				})
				local csz = close_btn:getSize()
				close_w = (csz and csz.w) or min_touch
				close_h = (csz and csz.h) or close_min_height
				self._close_button = close_btn
			end
		else
			table.insert(ordinary_actions, { index = index, action = action, spec = spec })
		end
	end

	local function makeHeaderButton(item, pad_left, pad_right)
		local index = item.index
		local action = item.action
		local spec = item.spec
		return PreviewButton:new({
			text = spec.text,
			icon = spec.icon,
			icon_file = spec.icon_file,
			face = self.button_face,
			disabled = spec.disabled,
			width = nil,
			auto_width = true,
			no_truncate = true,
			height = compact_height,
			icon_width = compact_icon_size,
			icon_height = compact_icon_size,
			padding_left = pad_left,
			padding_right = pad_right,
			show_parent = self,
			callback = function()
				return self:onActionButton(index)
			end,
			hold_callback = action.hold_callback and function()
				return self:onHoldActionButton(index)
			end or nil,
		})
	end

	local button_count = #ordinary_actions
	local button_widgets = {}
	local sum_buttons_w = 0
	for pos, item in ipairs(ordinary_actions) do
		local pad_r = (not close_btn and pos == button_count) and 0 or nil
		local btn = makeHeaderButton(item, nil, pad_r)
		local sz = btn:getSize()
		sum_buttons_w = sum_buttons_w + (sz and sz.w or 0)
		table.insert(button_widgets, btn)
	end

	local gap_count = math.max(0, button_count - 1)
	local needs_gap = button_count > 0 and header_gap or 0
	-- Icon-based Close buttons reserve a 44dp touch box aligned flush right
	-- (padding_right = 0), so their inward empty left padding already
	-- separates them from the last action button. Only add residual gap so
	-- the space beside Close matches normal button spacing without overlap.
	local close_is_icon = close_btn and (close_btn.icon_file or close_btn.icon)
	local close_left_pad = close_is_icon and math.max(0, close_w - close_icon_size) or 0
	local close_slot_gap = close_btn
		and (close_is_icon and math.max(0, button_gap + Size.padding.button - close_left_pad) or header_gap)
		or 0
	local close_slot_w = close_btn and (close_w + close_slot_gap) or 0
	local row1_avail_w = math.max(1, content_width - close_slot_w)

	local word_face = self.header_font_face or self.button_face or Font:getFace("cfont", C.UI_FONT_SIZE)
	local word_bold = not self.header_font_is_bold
	local meta_face = self.header_meta_face or Font:getFace("cfont", layout.breadcrumb_font_size)

	local suffix_widgets = {}
	local suffix_w = 0
	if self.header_pron and self.header_pron ~= "" then
		local pron_gap = Screen:scaleBySize(6)
		local pron_w_widget = TextWidget:new({
			text = self.header_pron,
			face = meta_face,
			bold = false,
			fgcolor = Blitbuffer.COLOR_GRAY,
		})
		local sz = pron_w_widget:getSize()
		table.insert(suffix_widgets, HorizontalSpan:new({ width = pron_gap }))
		table.insert(suffix_widgets, pron_w_widget)
		suffix_w = suffix_w + pron_gap + (sz and sz.w or 0)
	end
	if self.header_counter and self.header_counter ~= "" then
		local counter_widget
		if self.open_results_menu_callback then
			counter_widget = BreadcrumbWord:new({
				text = self.header_counter,
				face = meta_face,
				bold = false,
				fgcolor = Blitbuffer.COLOR_GRAY,
				callback = self.open_results_menu_callback,
			})
		else
			counter_widget = TextWidget:new({
				text = self.header_counter,
				face = meta_face,
				bold = false,
				fgcolor = Blitbuffer.COLOR_GRAY,
			})
		end
		local sz = counter_widget:getSize()
		table.insert(suffix_widgets, counter_widget)
		suffix_w = suffix_w + (sz and sz.w or 0)
	end

	-- Measure the headword's natural width so we wrap buttons cleanly onto a
	-- second row rather than crushing normal words like "semplicemente" down
	-- to "sempli..." when many action buttons are enabled.
	local word_probe = TextWidget:new({
		text = self.header_word or "",
		face = word_face,
		bold = word_bold,
	})
	local word_probe_sz = word_probe:getSize()
	local word_natural_w = (word_probe_sz and word_probe_sz.w) or 0
	word_probe:free()

	local desired_word_area = math.min(word_natural_w + suffix_w, math.floor(row1_avail_w * 0.60))
	local min_single_row_gap = button_gap > 0 and math.max(Screen:scaleBySize(2), math.floor(button_gap / 2)) or 0

	local single_row_gap = button_gap
	if button_count > 0 and gap_count > 0
		and (sum_buttons_w + single_row_gap * gap_count + needs_gap + desired_word_area > row1_avail_w) then
		local avail_gap = math.floor((row1_avail_w - sum_buttons_w - needs_gap - desired_word_area) / gap_count)
		single_row_gap = math.max(min_single_row_gap, math.min(button_gap, avail_gap))
	end

	local single_row_buttons_w = sum_buttons_w + single_row_gap * gap_count
	local fits_single_row = (button_count == 0)
		or (single_row_buttons_w + needs_gap + desired_word_area <= row1_avail_w)

	local used_gap = single_row_gap
	if not fits_single_row and button_count > 0 then
		if not self.custom_title then
			-- Row 2 starts flush with content_padding_left and has no Close button
			-- on its right, so strip outer edge padding on the first and last
			-- buttons while keeping every internal gap unchanged.
			local old_first = button_widgets[1]
			local old_first_sz = old_first:getSize()
			local new_first = makeHeaderButton(ordinary_actions[1], 0, (button_count == 1) and 0 or nil)
			local new_first_sz = new_first:getSize()
			sum_buttons_w = sum_buttons_w - (old_first_sz and old_first_sz.w or 0) + (new_first_sz and new_first_sz.w or 0)
			button_widgets[1] = new_first
			if old_first and type(old_first.free) == "function" then
				pcall(old_first.free, old_first)
			end
			if button_count > 1 and close_btn then
				local old_last = button_widgets[button_count]
				local old_last_sz = old_last:getSize()
				local new_last = makeHeaderButton(ordinary_actions[button_count], nil, 0)
				local new_last_sz = new_last:getSize()
				sum_buttons_w = sum_buttons_w - (old_last_sz and old_last_sz.w or 0) + (new_last_sz and new_last_sz.w or 0)
				button_widgets[button_count] = new_last
				if old_last and type(old_last.free) == "function" then
					pcall(old_last.free, old_last)
				end
			end
		end
		used_gap = button_gap
		if gap_count > 0 and (sum_buttons_w + used_gap * gap_count > content_width) then
			used_gap = math.max(0, math.floor((content_width - sum_buttons_w) / gap_count))
		end
	end

	local buttons_group = nil
	local buttons_w = 0
	local buttons_h = 0
	if button_count > 0 then
		local packed = {}
		for index, btn in ipairs(button_widgets) do
			if index > 1 and used_gap > 0 then
				table.insert(packed, HorizontalSpan:new({ width = used_gap }))
			end
			table.insert(packed, btn)
		end
		buttons_group = HorizontalGroup:new(packed)
		local sz = buttons_group:getSize()
		buttons_w = (sz and sz.w) or (sum_buttons_w + used_gap * gap_count)
		buttons_h = (sz and sz.h) or compact_height
	end

	if fits_single_row then
		local available_left = math.max(1, row1_avail_w - buttons_w - needs_gap)
		local word_max_w = math.max(Screen:scaleBySize(40), available_left - suffix_w)
		if word_max_w + suffix_w > available_left then
			word_max_w = math.max(1, available_left - suffix_w)
		end

		local word_widget = TextWidget:new({
			text = self.header_word or "",
			face = word_face,
			bold = word_bold,
			max_width = word_max_w,
		})
		local left_items = { word_widget }
		for _, w in ipairs(suffix_widgets) do
			table.insert(left_items, w)
		end
		local left_group = HorizontalGroup:new(left_items)
		local left_sz = left_group:getSize()
		local left_w = (left_sz and left_sz.w or 0)
		local left_h = (left_sz and left_sz.h or 0)
		local right_gap = (buttons_group and close_btn)
			and (close_is_icon and math.max(0, single_row_gap + Size.padding.button - close_left_pad) or header_gap)
			or 0
		local right_w = buttons_w + right_gap + close_w
		local spacer_w = math.max(0, content_width - left_w - right_w)

		-- When requested (Kobo Compact with cascade breadcrumbs), place the
		-- full trail in the center slot of the header row only when the
		-- headword is untruncated and the trail keeps >=24dp (3x 8dp rhythm)
		-- of clear breathing room on both sides so dense icon bars stay on
		-- the top row instead of feeling cramped or causing tap conflicts.
		-- Expanding BreadcrumbWord height to the header row height gives each
		-- clickable trail word a full-height touch target with zero extra rows.
		local base_row_h = math.max(left_h, buttons_h, close_h)
		local inline_bc = nil
		local inline_bc_w = 0
		local inline_bc_h = 0
		local inline_bc_gap = Screen:scaleBySize(24)
		if try_inline_breadcrumb
			and not self.custom_title
			and word_natural_w <= word_max_w then
			local full_bc_w = self:measureFullBreadcrumbWidth()
			if full_bc_w and full_bc_w > 0 and (full_bc_w + 2 * inline_bc_gap <= spacer_w) then
				inline_bc = self:makeBreadcrumb(full_bc_w, true, base_row_h)
				if inline_bc then
					local bsz = inline_bc:getSize()
					inline_bc_w = (bsz and bsz.w) or full_bc_w
					inline_bc_h = (bsz and bsz.h) or base_row_h
					if inline_bc_w + 2 * inline_bc_gap > spacer_w then
						if type(inline_bc.free) == "function" then
							pcall(inline_bc.free, inline_bc)
						end
						inline_bc = nil
						inline_bc_w = 0
						inline_bc_h = 0
					end
				end
			end
		end

		local row_h = math.max(base_row_h, inline_bc_h)
		local row_items
		if inline_bc then
			-- Optically center the breadcrumb across the full header width,
			-- clamped inside [inline_bc_gap, spacer_w - inline_bc_w - inline_bc_gap]
			-- so it never collides with either the headword or the action icons.
			local ideal_left_span = math.floor((content_width - inline_bc_w) / 2) - left_w
			local left_span = math.max(inline_bc_gap, math.min(spacer_w - inline_bc_w - inline_bc_gap, ideal_left_span))
			local right_span = math.max(0, spacer_w - inline_bc_w - left_span)
			row_items = {
				centerVertically(left_group, left_h, row_h),
				HorizontalSpan:new({ width = left_span }),
				centerVertically(inline_bc, inline_bc_h, row_h),
				HorizontalSpan:new({ width = right_span }),
			}
		else
			row_items = {
				centerVertically(left_group, left_h, row_h),
				HorizontalSpan:new({ width = spacer_w }),
			}
		end
		if buttons_group then
			table.insert(row_items, centerVertically(buttons_group, buttons_h, row_h))
		end
		if close_btn then
			if right_gap > 0 then
				table.insert(row_items, HorizontalSpan:new({ width = right_gap }))
			end
			table.insert(row_items, centerVertically(close_btn, close_h, row_h))
		end
		return HorizontalGroup:new(row_items), inline_bc ~= nil
	end

	-- Overflow fallback: headword row on top (with Close pinned flush right
	-- when enabled), compact action buttons row underneath, both padded to
	-- content_width so alignment stays crisp left and right.
	local word_max_w = math.max(Screen:scaleBySize(40), row1_avail_w - suffix_w)
	if word_max_w + suffix_w > row1_avail_w then
		word_max_w = math.max(1, row1_avail_w - suffix_w)
	end
	local word_widget = TextWidget:new({
		text = self.header_word or "",
		face = word_face,
		bold = word_bold,
		max_width = word_max_w,
	})
	local left_items = { word_widget }
	for _, w in ipairs(suffix_widgets) do
		table.insert(left_items, w)
	end
	local left_group = HorizontalGroup:new(left_items)
	local left_sz = left_group:getSize()
	local left_w = (left_sz and left_sz.w or 0)
	local left_h = (left_sz and left_sz.h or 0)
	local row1_widget
	if close_btn then
		local row1_h = math.max(left_h, close_h)
		local left_filler = math.max(0, content_width - left_w - close_w)
		row1_widget = HorizontalGroup:new({
			centerVertically(left_group, left_h, row1_h),
			HorizontalSpan:new({ width = left_filler }),
			centerVertically(close_btn, close_h, row1_h),
		})
	else
		local left_filler = math.max(0, content_width - left_w)
		row1_widget = HorizontalGroup:new({
			left_group,
			HorizontalSpan:new({ width = left_filler }),
		})
	end
	local buttons_filler = math.max(0, content_width - buttons_w)
	local row2_items = self.custom_title
		and { HorizontalSpan:new({ width = buttons_filler }), buttons_group }
		or { buttons_group, HorizontalSpan:new({ width = buttons_filler }) }

	return VerticalGroup:new({
		row1_widget,
		VerticalSpan:new({ width = Screen:scaleBySize(6) }),
		HorizontalGroup:new(row2_items),
	}), false
end

-- Builds the footer row of buttons.
--
-- IMPORTANT (issue: custom Button Text getting truncated like "Traduc..."):
-- in the "justify" layout mode (Classic/Kindle) each button now measures
-- the natural width its own label needs -- using the exact same face/bold
-- settings the button will render with -- and only then distributes any
-- leftover horizontal space evenly between the buttons. When the sum of
-- the natural widths already exceeds the available row width, the buttons
-- are shrunk proportionally but never below their own measured minimum, so
-- a fully visible (non-truncated) label is the preferred outcome in every
-- case. TextWidget's own max_width/ellipsis path is only ever hit as a last
-- resort when the sum genuinely cannot fit even at minimum size.
function FloatingDictionaryPopup:makeButtons(width)
	local layout = self._layout or Styles.getPopupStyleLayout(self.style_id)
	local button_height = self.button_row_height or C.BUTTON_HEIGHT
	local icon_size = self.button_icon_size or C.KOREADER_ICON_SIZE
	local separator_width = layout.button_row_separator_width
	local separator_color = layout.body_separator_color
	local button_specs = {}

	-- Dictionary-navigation (prev/next) and external-plugin buttons now
	-- arrive as ordinary entries inside self.actions, in whatever order and
	-- visibility the user picked from the KOReader settings menu, so they
	-- aren't hardcoded here anymore. The settings gear button has been
	-- removed from this popup; all configuration is managed exclusively
	-- from the KOReader menu.
	local pinned_close_item = nil
	for index, action in ipairs(self.actions or {}) do
		local item = {
			spec = action.spec or { icon = C.ICON_SEARCH },
			callback = function()
				return self:onActionButton(index)
			end,
			hold_callback = action.hold_callback and function()
				return self:onHoldActionButton(index)
			end or nil,
		}
		if action.id == C.ACTION_CLOSE_POPUP and (self._has_auto_close or self.pin_close_right ~= false) then
			-- Suppress duplicate whenever an automatic Close button (>=85%
			-- or titled card) is shown, regardless of pin_close_right;
			-- otherwise pin it flush-right when pin_close_right ~= false.
			if not self._has_auto_close and not self._top_close_button and not pinned_close_item then
				item.action = action
				pinned_close_item = item
			end
		else
			table.insert(button_specs, item)
		end
	end

	local button_count = #button_specs
	if button_count == 0 and not pinned_close_item then
		-- No footer actions to show at all: render an empty, zero-height
		-- row instead of dividing by zero below.
		return HorizontalGroup:new({})
	end

	local min_touch = Screen:scaleBySize(44)
	local function makePinnedFooterClose(base_h, base_icon_size, align, pad_left, pad_right)
		local close_icon_size = base_icon_size
		local close_h = math.max(base_h, min_touch)
		local pad_sum = pad_left + pad_right
		local close_w = math.max(min_touch, close_icon_size + (pad_sum > 0 and pad_sum or Size.padding.button))
		local close_icon_file, close_icon = resolvePinnedCloseIcon(self, pinned_close_item.action)
		local spec = pinned_close_item.spec or {}
		local btn = PreviewButton:new({
			icon = close_icon,
			icon_file = close_icon_file,
			disabled = spec.disabled,
			width = close_w,
			height = close_h,
			icon_width = close_icon_size,
			icon_height = close_icon_size,
			align = align,
			padding_left = pad_left,
			padding_right = pad_right,
			show_parent = self,
			callback = pinned_close_item.callback,
			hold_callback = pinned_close_item.hold_callback,
		})
		local csz = btn:getSize()
		return btn, (csz and csz.w) or close_w, (csz and csz.h) or close_h, close_icon_size
	end

	-- Kobo's reference footer: small, natural-width icon buttons packed
	-- together and pinned to the left, with the rest of the row left empty
	-- -- never stretched/justified to fill the full width like Classic.
	if layout.button_layout_mode == "compact_left" then
		local compact_icon_size = math.floor(icon_size * (layout.button_icon_scale or 1))
		local compact_height = math.max(
			math.floor(button_height * (layout.button_height_scale or 1)),
			compact_icon_size + Screen:scaleBySize(4)
		)
		local left_margin = layout.content_padding_left or 0
		local right_margin = layout.content_padding_right or 0
		local pinned_btn, pinned_w, pinned_h, pinned_icon_sz
		if pinned_close_item then
			pinned_btn, pinned_w, pinned_h, pinned_icon_sz = makePinnedFooterClose(
				compact_height, compact_icon_size, "right", Size.padding.button, 0
			)
			self._close_button = pinned_btn
		end
		local row_h = pinned_btn and math.max(compact_height, pinned_h) or compact_height
		if button_count == 0 then
			local filler = math.max(0, width - left_margin - pinned_w - right_margin)
			return HorizontalGroup:new({
				HorizontalSpan:new({ width = left_margin }),
				HorizontalSpan:new({ width = filler }),
				centerVertically(pinned_btn, pinned_h, row_h),
				HorizontalSpan:new({ width = right_margin }),
			})
		end

		local gap = layout.button_compact_gap or 0
		local min_close_safety_gap = pinned_btn and Screen:scaleBySize(12) or 0

		local function makeCompactButton(spec, callback, hold_callback, pad_left, pad_right)
			spec = spec or {}
			return PreviewButton:new({
				text = spec.text,
				icon = spec.icon,
				icon_file = spec.icon_file,
				face = self.button_face,
				disabled = spec.disabled,
				width = nil,
				auto_width = true, -- natural width, not stretched to fill a slot
				no_truncate = true,
				height = compact_height,
				icon_width = compact_icon_size,
				icon_height = compact_icon_size,
				padding_left = pad_left,
				padding_right = pad_right,
				show_parent = self,
				callback = callback,
				hold_callback = hold_callback,
			})
		end

		local built_buttons = {}
		local sum_w = 0
		for index, item in ipairs(button_specs) do
			-- Align the first button's icon flush with content_padding_left.
			local pad_left = (index == 1) and 0 or nil
			local btn = makeCompactButton(item.spec, item.callback, item.hold_callback, pad_left, nil)
			local sz = btn:getSize()
			sum_w = sum_w + (sz and sz.w or 0)
			table.insert(built_buttons, btn)
		end

		local gap_count = math.max(0, #built_buttons - 1)
		local reserved_right = pinned_btn and (pinned_w + min_close_safety_gap) or 0
		local max_row_w = math.max(1, width - left_margin - right_margin - reserved_right)
		if gap_count > 0 and sum_w + gap * gap_count > max_row_w then
			gap = math.max(0, math.floor((max_row_w - sum_w) / gap_count))
		end

		local widgets = {}
		for index, btn in ipairs(built_buttons) do
			if index > 1 and gap > 0 then
				table.insert(widgets, HorizontalSpan:new({ width = gap }))
			end
			table.insert(widgets, btn)
		end

		-- Left-align the packed group within the full row width, starting at
		-- content_padding_left. When Close is pinned flush-right, keep at
		-- least 12dp between the last button and Close, and add a subtle inset
		-- hairline divider only when the row is crowded near full width.
		local group = HorizontalGroup:new(widgets)
		local group_sz = group:getSize()
		local group_width = (group_sz and group_sz.w) or 0
		local group_height = (group_sz and group_sz.h) or compact_height
		if pinned_btn then
			local leftover = math.max(0, width - left_margin - group_width - pinned_w - right_margin)
			local crowded_threshold = min_close_safety_gap + Screen:scaleBySize(4)
			local items = {
				HorizontalSpan:new({ width = left_margin }),
				centerVertically(group, group_height, row_h),
			}
			if leftover <= crowded_threshold and leftover >= separator_width + Screen:scaleBySize(4) then
				-- Center the divider visually between the last icon/label and
				-- the pinned "×" icon (accounting for both internal paddings).
				local last_right_pad = Size.padding.button
				local pin_left_pad = math.max(0, pinned_w - pinned_icon_sz)
				local visual_gap = last_right_pad + leftover + pin_left_pad
				local target_left = math.floor((visual_gap - separator_width) / 2)
				local max_sep_left = leftover - separator_width
				local sep_left = math.max(0, math.min(max_sep_left, target_left - last_right_pad))
				local sep_right = leftover - separator_width - sep_left
				if sep_left > 0 then
					table.insert(items, HorizontalSpan:new({ width = sep_left }))
				end
				table.insert(items, makeInsetVerticalDivider(separator_width, separator_color, row_h, pinned_icon_sz))
				if sep_right > 0 then
					table.insert(items, HorizontalSpan:new({ width = sep_right }))
				end
			else
				table.insert(items, HorizontalSpan:new({ width = leftover }))
			end
			table.insert(items, centerVertically(pinned_btn, pinned_h, row_h))
			table.insert(items, HorizontalSpan:new({ width = right_margin }))
			return HorizontalGroup:new(items)
		end

		local leftover = math.max(0, width - left_margin - group_width)
		return HorizontalGroup:new({
			HorizontalSpan:new({ width = left_margin }),
			group,
			HorizontalSpan:new({ width = leftover }),
		})
	end

	-- "justify" layout mode (Classic/Kindle): the row fills the full width.
	-- Each button's *minimum* width is measured from its own label / icon
	-- first so a long custom Button Text ("Traducir palabra", ...) still
	-- gets a slot wide enough to render it whole whenever the row can
	-- afford it, and never gets ellipsised while there's still slack to
	-- distribute. Only when the row genuinely can't fit everything at
	-- minimum size do we compress; in that (rare) case TextWidget still
	-- truncates as a last resort.
	local pinned_btn, pinned_w, pinned_h, pinned_icon_sz
	if pinned_close_item then
		pinned_btn, pinned_w, pinned_h, pinned_icon_sz = makePinnedFooterClose(
			button_height, icon_size, "center", Size.padding.button, Size.padding.button
		)
		self._close_button = pinned_btn
	end
	local row_h = pinned_btn and math.max(button_height, pinned_h) or button_height
	if button_count == 0 then
		local filler = math.max(0, width - pinned_w)
		return HorizontalGroup:new({
			HorizontalSpan:new({ width = filler }),
			centerVertically(pinned_btn, pinned_h, row_h),
		})
	end

	local separator_count = math.max(0, button_count - 1)
	local pinned_reserve = pinned_btn and (pinned_w + separator_width) or 0
	local available_button_width = math.max(1, width - separator_width * separator_count - pinned_reserve)

	local text_probe_face = self.button_face or Font:getFace("cfont", C.UI_FONT_SIZE)
	local min_widths = {}
	local content_widths = {}
	local total_min = 0
	for index, item in ipairs(button_specs) do
		local spec = item.spec or {}
		local content_w
		if spec.icon_file or spec.icon then
			content_w = icon_size
		else
			local probe = TextWidget:new({
				text = spec.text or "",
				face = text_probe_face,
				bold = true,
			})
			local sz = probe:getSize()
			probe:free()
			content_w = sz and sz.w or 0
		end
		local min_w = content_w + 2 * Size.padding.button
		content_widths[index] = content_w
		min_widths[index] = min_w
		total_min = total_min + min_w
	end

	local use_min_widths = total_min <= available_button_width
	local button_widths = {}
	if use_min_widths then
		local extra = available_button_width - total_min
		local per_button_extra = math.floor(extra / button_count)
		local extra_remainder = extra - per_button_extra * button_count
		for index = 1, button_count do
			button_widths[index] = min_widths[index] + per_button_extra + (index <= extra_remainder and 1 or 0)
		end
	else
		-- Not enough room for every natural label: lock short items (such as
		-- single-letter labels like "W" or icons) that fit within an equal
		-- share at their natural min_w, then scale only the wider items
		-- proportionally inside remaining_w so short buttons stay legible and
		-- the row never overflows available_button_width.
		local fixed = {}
		local remaining_w = available_button_width
		local flex_min = total_min
		local changed = true
		while changed do
			changed = false
			local flex_count = 0
			for index = 1, button_count do
				if not fixed[index] then
					flex_count = flex_count + 1
				end
			end
			if flex_count == 0 or flex_min <= 0 then
				break
			end
			local share = math.floor(remaining_w / flex_count)
			for index = 1, button_count do
				if not fixed[index] and min_widths[index] <= share then
					fixed[index] = true
					button_widths[index] = min_widths[index]
					remaining_w = remaining_w - min_widths[index]
					flex_min = flex_min - min_widths[index]
					changed = true
				end
			end
		end
		local allocated = available_button_width - remaining_w
		local flex_indices = {}
		for index = 1, button_count do
			if not fixed[index] then
				table.insert(flex_indices, index)
				local w = flex_min > 0
					and math.max(1, math.floor(remaining_w * min_widths[index] / flex_min))
					or 1
				button_widths[index] = w
				allocated = allocated + w
			end
		end
		local targets = #flex_indices > 0 and flex_indices or nil
		local target_count = targets and #targets or button_count
		local remainder = available_button_width - allocated
		local pos = 1
		while remainder > 0 do
			local idx = targets and targets[pos] or pos
			button_widths[idx] = button_widths[idx] + 1
			remainder = remainder - 1
			pos = (pos % target_count) + 1
		end
		pos = target_count
		while remainder < 0 and target_count < available_button_width do
			local idx = targets and targets[pos] or pos
			if button_widths[idx] > 1 then
				button_widths[idx] = button_widths[idx] - 1
				remainder = remainder + 1
			end
			pos = pos > 1 and (pos - 1) or target_count
		end
	end

	local function getButtonWidth(index)
		return button_widths[index]
	end

	local function makeButton(spec, callback, hold_callback, index, width_override, pad_left_override)
		spec = spec or {}
		return PreviewButton:new({
			text = spec.text,
			icon = spec.icon,
			icon_file = spec.icon_file,
			face = self.button_face,
			disabled = spec.disabled,
			width = width_override or getButtonWidth(index),
			padding_left = pad_left_override,
			no_truncate = use_min_widths,
			height = button_height,
			icon_width = icon_size,
			icon_height = icon_size,
			show_parent = self,
			callback = callback,
			hold_callback = hold_callback,
		})
	end

	local function makeSeparator()
		return LineWidget:new({
			background = separator_color,
			dimen = Geom:new({
				w = separator_width,
				h = button_height,
			}),
		})
	end

	-- When Close is pinned flush-right at its fixed 44dp width, shift the
	-- inset divider left to the visual midpoint between the last action's
	-- ink edge and the "×" glyph by trading right slot slack for an explicit
	-- span after the divider while keeping the last action's center invariant.
	local last_btn_w, last_btn_pad_l, pinned_div_gap_right = nil, nil, 0
	if pinned_btn then
		local last_w = button_widths[button_count]
		local last_content_w = content_widths[button_count] or 0
		local last_inner_w = math.max(1, last_w - 2 * Size.padding.button)
		local last_left_in = Size.padding.button + math.floor(math.max(0, last_inner_w - last_content_w) / 2)
		local last_right_pad = math.max(0, last_w - last_left_in - last_content_w)
		local pin_left_pad = math.floor(math.max(0, pinned_w - pinned_icon_sz) / 2)
		local target_left = math.floor((last_right_pad + pin_left_pad) / 2)
		local max_shift = math.max(0, math.floor((last_w - last_content_w - 2 * Size.padding.button) / 2))
		local shift = math.max(0, math.min(max_shift, last_right_pad - target_left))
		if shift > 0 then
			last_btn_w = last_w - shift
			last_btn_pad_l = Size.padding.button + shift
			pinned_div_gap_right = shift
		end
	end

	local widgets = {}
	for index, item in ipairs(button_specs) do
		if index > 1 then
			table.insert(widgets, centerVertically(makeSeparator(), button_height, row_h))
		end
		local is_last = (index == button_count)
		local btn = makeButton(
			item.spec,
			item.callback,
			item.hold_callback,
			index,
			is_last and last_btn_w or nil,
			is_last and last_btn_pad_l or nil
		)
		table.insert(widgets, centerVertically(btn, button_height, row_h))
	end
	if pinned_btn then
		table.insert(widgets, makeInsetVerticalDivider(separator_width, separator_color, row_h, pinned_icon_sz))
		if pinned_div_gap_right > 0 then
			table.insert(widgets, HorizontalSpan:new({ width = pinned_div_gap_right }))
		end
		table.insert(widgets, centerVertically(pinned_btn, pinned_h, row_h))
	end

	return HorizontalGroup:new(widgets)
end

function FloatingDictionaryPopup:getWidgetHeight(widget, fallback)
	local ok, size = pcall(function()
		return widget:getSize()
	end)

	if ok and size and size.h then
		return size.h
	end

	return fallback
end

-- Attempts to read the natural (unclamped) rendered height of an already
-- constructed ScrollHtmlWidget -- i.e. how tall its html content actually is,
-- regardless of the `height` it was given to fit inside. This is what lets
-- the popup shrink to short content (a brief definition, "No hay
-- coincidencias", a one-line error, ...) instead of always reserving the
-- user-configured maximum height.
--
-- KOReader's ScrollHtmlWidget/HtmlBoxWidget (frontend/ui/widget/htmlboxwidget.lua)
-- exposes exactly one public API for this: `getSinglePageHeight()`. It lays
-- out the html at the widget's current width/height, and returns the actual
-- used (ink) height of the content *only* when everything fits on a single
-- MuPDF "page" inside the box we gave it (i.e. page_count == 1); it returns
-- nil when the content needs more than one page, meaning it's taller than
-- the box we built it with and would need to scroll. That nil case is
-- exactly the signal we want too: "don't shrink, this content needs the
-- full ceiling (or more, via scrolling)".
--
-- Every access is still pcall-guarded and falls back to returning nil
-- (meaning "unknown, use the estimator or the ceiling instead") on any
-- error, so a KOReader version where this internal differs simply keeps the
-- previous fixed-max-height behaviour instead of breaking.
function FloatingDictionaryPopup:getHtmlContentHeight(widget)
	if not widget or not widget.getSinglePageHeight then
		return nil
	end

	local ok, h = pcall(function()
		return widget:getSinglePageHeight()
	end)

	if ok and type(h) == "number" and h > 0 then
		return h
	end

	return nil
end

function FloatingDictionaryPopup:isHtmlWidgetOverflowing(widget)
	if not widget then
		return false
	end
	local htmlbox = widget.htmlbox_widget
	if htmlbox and type(htmlbox.getPageCount) == "function" then
		local ok, count = pcall(htmlbox.getPageCount, htmlbox)
		if ok and type(count) == "number" and count > 1 then
			return true
		end
	end
	if htmlbox and type(htmlbox.page_count) == "number" and htmlbox.page_count > 1 then
		return true
	end
	return false
end

-- Rough but entirely self-contained estimate of how tall `html_body` will
-- render at `content_width` with this plugin's own font size, expressed in
-- the same scaled-pixel units as `self.height`.
--
-- Unlike `getHtmlContentHeight` above, this never depends on any
-- KOReader-internal widget field (those vary across versions/devices, and
-- when absent silently leave the popup always at the full max height). It
-- only strips the html down to plain text and does simple line-wrapping
-- arithmetic using metrics that mirror the CSS this plugin itself renders
-- with (body { line-height: 1.3 }, no extra body/paragraph padding or
-- margin -- see getBaseCss()). It deliberately errs toward a slightly
-- *taller* estimate rather than a shorter one: an estimate that's a bit too
-- tall just leaves a little unused space, while one that's too short would
-- clip the last line of text.
function FloatingDictionaryPopup:estimateHtmlContentHeight(content_width, html_body)
	if not html_body or html_body == "" or not content_width or content_width <= 0 then
		return nil
	end

	local text = html_body

	-- Block-level tags force a line break; turn each into "\n" *before*
	-- stripping tags, so paragraph/list-item/heading boundaries aren't lost.
	text = text:gsub("<%s*br%s*/?%s*>", "\n")
	text = text:gsub("<%s*/?%s*p[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*div[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*li[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*dd[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*dt[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*tr[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*blockquote[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*h[1-6][^>]*>", "\n")
	-- Strip every remaining tag (inline formatting, spans, links, etc.).
	text = text:gsub("<[^>]+>", "")
	-- Decode the handful of entities that actually show up in this plugin's
	-- own generated markup.
	text = text:gsub("&nbsp;", " ")
	text = text:gsub("&amp;", "&")
	text = text:gsub("&lt;", "<")
	text = text:gsub("&gt;", ">")
	text = text:gsub("&quot;", '"')
	text = text:gsub("&#39;", "'")
	-- Trim leading/trailing blank lines so a single paragraph/list item at
	-- the very start or end of the markup doesn't add a spurious extra
	-- blank line to the count.
	text = text:gsub("^%s*\n+", "")
	text = text:gsub("\n+%s*$", "")

	local font_size = self.doc_font_size or Screen:scaleBySize(18)
	-- Average glyph advance width for a proportional latin font, as a
	-- fraction of the font size. Deliberately generous (assumes slightly
	-- *wider* characters than typical) so the estimated line count -- and
	-- therefore height -- errs tall rather than short.
	local avg_char_width = font_size * 0.62
	local chars_per_line = math.max(1, math.floor(content_width / avg_char_width))
	local line_height = font_size * 1.3 -- matches this plugin's own body { line-height: 1.3 }

	local total_lines = 0
	local saw_content = false
	local prev_blank = false
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
		if trimmed == "" then
			-- Collapse runs of consecutive blank lines down to a single
			-- blank line's worth of height (normal whitespace-collapsing
			-- behaviour), and ignore leading blank lines entirely.
			if saw_content and not prev_blank then
				total_lines = total_lines + 1
				prev_blank = true
			end
		else
			local wrapped = math.max(1, math.ceil(#trimmed / chars_per_line))
			total_lines = total_lines + wrapped
			saw_content = true
			prev_blank = false
		end
	end

	if not saw_content or total_lines <= 0 then
		return nil
	end

	-- Small safety buffer for rounding/descenders/inline images.
	return math.ceil(total_lines * line_height) + Screen:scaleBySize(6)
end

-- Release a temporary ScrollHtmlWidget that will not make it into the popup's
-- final widget tree. Its HtmlBoxWidget owns a MuPDF document and blitbuffer,
-- and UIManager only walks the live tree on CloseWidget, so caller must free
-- discarded candidates explicitly.
function FloatingDictionaryPopup:freeHtmlWidget(widget)
	if type(widget) ~= "table" then
		return
	end
	if type(widget.free) == "function" then
		pcall(widget.free, widget)
	end
	local box = widget.htmlbox_widget
	if type(box) == "table" and (box.document ~= nil or box.bb ~= nil) and type(box.free) == "function" then
		pcall(box.free, box)
	end
end

-- Resize an existing ScrollHtmlWidget in place by re-laying out its already
-- parsed MuPDF document, avoiding a second openDocumentFromText() call and
-- duplicate widget allocation on short/medium definitions.
-- Returns true if resized, false if shrinking caused overflow (reverted,
-- unless allow_overflow is true), or nil when the widget lacks
-- document:layoutDocument (caller should fall back).
function FloatingDictionaryPopup:resizeHtmlWidget(widget, new_height, allow_overflow)
	local box = widget and widget.htmlbox_widget
	local doc = box and box.document
	if not (box and doc and type(doc.layoutDocument) == "function" and type(doc.getPages) == "function") then
		return nil
	end
	local box_dimen = box.dimen
	local old_h = box_dimen and box_dimen.h or widget.height
	local box_w = box_dimen and box_dimen.w or widget.width
	if box_dimen then
		box_dimen.h = new_height
	end
	local ok = pcall(doc.layoutDocument, doc, box_w, new_height, self.doc_font_size)
	if not ok then
		if box_dimen then
			box_dimen.h = old_h
		end
		return nil
	end
	local ok_p, pages = pcall(doc.getPages, doc)
	if not ok_p or type(pages) ~= "number" then
		if box_dimen then
			box_dimen.h = old_h
		end
		pcall(doc.layoutDocument, doc, box_w, old_h, self.doc_font_size)
		return nil
	end
	if not allow_overflow and pages > 1 then
		if box_dimen then
			box_dimen.h = old_h
		end
		pcall(doc.layoutDocument, doc, box_w, old_h, self.doc_font_size)
		local ok_r, orig_pages = pcall(doc.getPages, doc)
		if ok_r and type(orig_pages) == "number" then
			box.page_count = orig_pages
		end
		return false
	end
	box.page_count = pages
	box.page_boxes = nil
	if type(box.freeBb) == "function" then
		pcall(box.freeBb, box)
	end
	widget.height = new_height
	local sb = widget.v_scroll_bar
	if sb then
		sb.height = new_height
		sb.enable = pages > 1
		if sb.dimen then
			sb.dimen.h = new_height
		end
	end
	if type(widget._updateScrollBar) == "function" then
		pcall(widget._updateScrollBar, widget)
	end
	local hg = widget[1]
	if hg and type(hg.resetLayout) == "function" then
		hg:resetLayout()
	end
	if widget.dimen then
		widget.dimen.h = new_height
	end
	return true
end

function FloatingDictionaryPopup:makeHtmlWidget(content_width, height, html_body)
	local open_results = self.open_results_menu_callback
	local toggle_bilingual = self.toggle_bilingual_callback
	return ScrollHtmlWidget:new({
		html_body = html_body or self.html_body,
		is_xhtml = false,
		css = self.css or Styles.FALLBACK_CSS,
		html_resource_directory = self.html_resource_directory,
		default_font_size = self.doc_font_size,
		width = content_width,
		height = height,
		scroll_bar_width = Screen:scaleBySize(6),
		text_scroll_span = Screen:scaleBySize(8),
		dialog = self.dialog,
		highlight_text_selection = true,
		html_link_tapped_callback = (open_results or toggle_bilingual) and function(link)
			local uri = type(link) == "table" and link.uri or link
			if uri == "floatdict://dicts" and open_results then
				open_results()
			elseif (uri == "floatdict://bilingual" or uri == "floatdict://primary") and toggle_bilingual then
				toggle_bilingual(uri == "floatdict://bilingual")
			end
		end or nil,
	})
end

function FloatingDictionaryPopup:searchInDefinition(text)
	if type(text) ~= "string" or text == "" then
		return false
	end
	local htmlwidget = self.htmlwidget
	local box = htmlwidget and htmlwidget.htmlbox_widget
	if not box or type(box.findText) ~= "function" then
		return false
	end
	local ok, found = pcall(box.findText, box, text)
	if not ok or not found then
		return false
	end
	if type(htmlwidget._updateScrollBar) == "function" then
		pcall(htmlwidget._updateScrollBar, htmlwidget)
	end
	UIManager:setDirty(self, function()
		return "partial", htmlwidget.dimen
	end)
	return true
end

function FloatingDictionaryPopup:onShow()
	UIManager:setDirty(self.dialog, function()
		return "ui", self.container.dimen
	end)
end

-- Idempotent thumbnail cleanup: releases the ImageWidget first, then the
-- owned Blitbuffer (bb:free()) exactly once so LuaJIT FFI never double-frees.
function FloatingDictionaryPopup:freeThumbnail()
	local widget = self.thumbnail_widget
	local bb = self.thumbnail_bb
	self.thumbnail_widget = nil
	self.thumbnail_bb = nil
	if widget and type(widget.free) == "function" then
		pcall(widget.free, widget)
	end
	if bb and type(bb.free) == "function" then
		pcall(bb.free, bb)
	end
end

function FloatingDictionaryPopup:free(full)
	self:freeThumbnail()
	if self.htmlwidget then
		local hw = self.htmlwidget
		self.htmlwidget = nil
		self:freeHtmlWidget(hw)
	end
	if type(InputContainer.free) == "function" then
		InputContainer.free(self, full)
	end
end

function FloatingDictionaryPopup:onCloseWidget()
	local dimen = self.container and self.container.dimen
	self:free(true)
	UIManager:setDirty(self.dialog, function()
		return "partial", dimen
	end)
end

function FloatingDictionaryPopup:onClose()
	if self.close_preview_callback then
		return self.close_preview_callback()
	end
	UIManager:close(self)
	return true
end

function FloatingDictionaryPopup:onClosePreview()
	return self:onClose()
end

function FloatingDictionaryPopup:onActionButton(action_index)
	local entry = self.actions and self.actions[action_index]
	if not entry then
		return true
	end

	if entry.needs_network then
		-- Wikipedia/Translate: don't close this card yet -- wait for
		-- NetworkMgr:runWhenOnline to confirm we're actually online (it
		-- shows the "connect to wifi?" prompt itself when needed). If the
		-- user declines, this callback is simply never invoked and the card
		-- is left open exactly as it was, instead of closing while leaving
		-- the selected word with no dictionary popup to show for it.
		local NetworkMgr = require("ui/network/manager")
		NetworkMgr:runWhenOnline(function()
			self._closed_by_action = true
			UIManager:close(self)
			if entry.callback then
				entry.callback()
			end
		end)
		return true
	end

	if entry.keep_open then
		if entry.callback then
			return entry.callback()
		end
		return true
	end

	self._closed_by_action = true
	UIManager:close(self)
	if entry.callback then
		return entry.callback()
	end
	return true
end

function FloatingDictionaryPopup:onHoldActionButton(action_index)
	local entry = self.actions and self.actions[action_index]
	if not entry or not entry.hold_callback then
		return true
	end
	if entry.keep_open then
		return entry.hold_callback()
	end
	self._closed_by_action = true
	UIManager:close(self)
	return entry.hold_callback()
end


function FloatingDictionaryPopup:registerKeyEvents()
	if Device:hasKeys() then
		local group = Device.input and Device.input.group
		self.key_events = self.key_events or {}
		if group and group.Back then
			self.key_events.Close = { { group.Back } }
		end
		self.key_events.Follow = { { "Press" } }
		if group and group.PgBack then
			self.key_events.ReadPrevResult = { { group.PgBack } }
		end
		if group and group.PgFwd then
			self.key_events.ReadNextResult = { { group.PgFwd } }
		end
	end
end
FloatingDictionaryPopup.onPhysicalKeyboardConnected = FloatingDictionaryPopup.registerKeyEvents

function FloatingDictionaryPopup:onPrevDictionary()
	if not self.result_count or self.result_count <= 1 then
		return true
	end

	UIManager:close(self)
	if self.prev_callback then
		return self.prev_callback()
	end
	return true
end

function FloatingDictionaryPopup:onNextDictionary()
	if not self.result_count or self.result_count <= 1 then
		return true
	end

	UIManager:close(self)
	if self.next_callback then
		return self.next_callback()
	end
	return true
end

-- Page-turn keys bubble up here from ScrollHtmlWidget once the current
-- definition reaches its top or bottom edge, matching KOReader's native
-- DictQuickLookup continuous reading behavior.
function FloatingDictionaryPopup:onReadPrevResult()
	if not self.result_count or self.result_count <= 1 then
		return true
	end

	UIManager:close(self)
	if self.prev_callback then
		return self.prev_callback(true)
	end
	return true
end

function FloatingDictionaryPopup:onReadNextResult()
	return self:onNextDictionary()
end

function FloatingDictionaryPopup:onShowButtonSettings()
	UIManager:close(self)
	if self.open_button_settings_callback then
		return self.open_button_settings_callback()
	end
	return true
end

function FloatingDictionaryPopup:onTapClose(_arg, ges)
	if
		ges
		and ges.pos
		and self.container
		and self.container.dimen
		and ges.pos:notIntersectWith(self.container.dimen)
	then
		return self:onClosePreview()
	end

	return false
end

function FloatingDictionaryPopup:onHoldStartText(arg, ges)
	if self.container and self.container.dimen and ges and ges.pos
		and ges.pos:notIntersectWith(self.container.dimen) then
		-- Hold started outside the card itself (e.g. on the book text behind
		-- it): let it fall through to the reader instead of being swallowed
		-- here, so the user can select a brand new word in the book while
		-- this popup is open. showPreview/renderCascadeFrame already treat
		-- any such fresh (non-cascade) lookup as the start of a new trail,
		-- closing this whole cascade and starting the breadcrumb over.
		return false
	end

	local box = self.htmlwidget and self.htmlwidget.htmlbox_widget
	if not box or not box.onHoldStartText then
		return false
	end
	return box:onHoldStartText(arg, ges)
end

function FloatingDictionaryPopup:onHoldPanText(arg, ges)
	if self.container and self.container.dimen and ges and ges.pos
		and ges.pos:notIntersectWith(self.container.dimen) then
		return false
	end

	local box = self.htmlwidget and self.htmlwidget.htmlbox_widget
	if not box or not box.onHoldPanText then
		return false
	end
	return box:onHoldPanText(arg, ges)
end

function FloatingDictionaryPopup:onHoldReleaseText(_arg, ges)
	if self.container and self.container.dimen and ges and ges.pos
		and ges.pos:notIntersectWith(self.container.dimen) then
		return false
	end

	local box = self.htmlwidget and self.htmlwidget.htmlbox_widget
	if not box or not box.onHoldReleaseText then
		return false
	end

	local selected_text, hold_duration
	local ok = box:onHoldReleaseText(function(text, duration)
		selected_text = text
		hold_duration = duration
	end, ges)

	if selected_text and selected_text ~= "" and self.lookup_word_callback then
		self.lookup_word_callback(selected_text, hold_duration)
	end

	return ok
end

function FloatingDictionaryPopup:onSwipeFollow(_arg, ges)
	if not ges or not ges.direction then
		return false
	end

	if ges.direction == "west" then
		return self:onNextDictionary()
	elseif ges.direction == "east" then
		return self:onPrevDictionary()
	elseif (self.center_on_screen or self._fills_screen)
		and (ges.direction == "north" or ges.direction == "south") then
		-- Centered or full-screen card: either vertical swipe direction
		-- dismisses it, since there's no obvious top/bottom edge it's
		-- anchored to.
		return self:onClosePreview()
	elseif ges.direction == (self.anchor_top and "north" or "south") then
		-- Swipe away from wherever the card is currently anchored: down to
		-- dismiss a bottom card, up to dismiss a top card.
		return self:onClosePreview()
	end

	return false
end

return FloatingDictionaryPopup
