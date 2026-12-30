local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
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
local Styles = requireLocal("modules/styles")
local ButtonWidgets = requireLocal("modules/button_widgets")
local PreviewButton = ButtonWidgets.PreviewButton
local Screen = Device.screen

-- Button-settings popup ------------------------------------------------------
-- A small centered card, built the same way as FloatingDictionaryPopup (white
-- FrameContainer, whole-screen tap-outside-to-close, Back key to close), but
-- listing one row per footer button. Each row is itself a HorizontalGroup of
-- independently tappable chips (reusing PreviewButton): a wide label chip
-- that toggles visibility, plus a ↑ and/or ↓ chip that reorders the button.
-- Only the arrow(s) that would actually do something are shown, so the first
-- button in the list only gets ↓, the last one only ↑, and everything
-- in between gets both.

local FloatingDictionaryButtonSettingsPopup = InputContainer:extend({
	body = nil, -- prebuilt VerticalGroup of rows (title, dividers, action rows, external toggle)
	close_callback = nil,
	on_swipe = nil, -- optional callback(ges), only fired for swipes landing on the card
	border_thickness = nil, -- popup border thickness in pixels, as chosen by
	                         -- the user in the settings menu; falls back to
	                         -- POPUP_BORDER_THICKNESS_DEFAULT.
	border_color = nil, -- popup border color (Blitbuffer color), derived from
	                     -- the user's configured border darkness; falls back
	                     -- to POPUP_BORDER_DARKNESS_DEFAULT's color.
})

function FloatingDictionaryButtonSettingsPopup:init()
	local screen_width = Screen:getWidth()
	local screen_height = Screen:getHeight()

	if Device:isTouchDevice() then
		local range = Geom:new({ x = 0, y = 0, w = screen_width, h = screen_height })
		self.ges_events = {
			TapClose = { GestureRange:new({ ges = "tap", range = range }) },
			-- Same west/east paging gesture FloatingDictionaryPopup uses to
			-- flip between dictionary results, reused here so a long Font
			-- tab list can be paged with a swipe instead of only the arrows.
			SwipePage = { GestureRange:new({ ges = "swipe", range = range }) },
		}
	end

	if Device:hasKeys() then
		self.key_events = {
			Close = { { Device.input.group.Back } },
		}
	end

	local border_thickness = self.border_thickness or C.POPUP_BORDER_THICKNESS_DEFAULT
	local border_color = self.border_color or Blitbuffer.Color8(math.floor((1 - C.POPUP_BORDER_DARKNESS_DEFAULT) * 255 + 0.5))

	self.card = FrameContainer:new({
		background = Blitbuffer.COLOR_WHITE,
		bordersize = border_thickness,
		color = border_color,
		radius = C.CARD_RADIUS,
		padding = Screen:scaleBySize(10),
		self.body,
	})

	self[1] = CenterContainer:new({
		dimen = Geom:new({ w = screen_width, h = screen_height }),
		self.card,
	})
end

function FloatingDictionaryButtonSettingsPopup:onShow()
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end

function FloatingDictionaryButtonSettingsPopup:onCloseWidget()
	local dimen = self.card and self.card.dimen
	if type(InputContainer.free) == "function" then
		InputContainer.free(self)
	end
	UIManager:setDirty(self, function()
		return "partial", dimen
	end)
end

function FloatingDictionaryButtonSettingsPopup:onClose()
	UIManager:close(self)
	if self.close_callback then
		return self.close_callback()
	end
	return true
end

function FloatingDictionaryButtonSettingsPopup:onTapClose(_arg, ges)
	if ges and ges.pos and self.card and self.card.dimen and ges.pos:notIntersectWith(self.card.dimen) then
		return self:onClose()
	end
	return false
end

function FloatingDictionaryButtonSettingsPopup:onSwipePage(_arg, ges)
	-- Ignore swipes that started outside the card (e.g. dismissing via
	-- swipe elsewhere on screen shouldn't also page the Font list).
	if not self.on_swipe or not ges or not ges.direction or not ges.pos then
		return false
	end
	if not (self.card and self.card.dimen and ges.pos:intersectWith(self.card.dimen)) then
		return false
	end
	return self.on_swipe(ges.direction)
end

-- FloatingActionMenu -----------------------------------------------------
-- Kobo-style "Highlight / Add Note" card shown alongside the dictionary
-- definition popup for a selection. Positioned right against the selection
-- itself -- just above it or just below it (see anchor_top, decided as the
-- edge *opposite* wherever the dictionary card ends up, via shouldAnchorTop)
-- -- horizontally centered on the selection's own bounding box (clamped to
-- stay fully on screen), rather than floating at the screen edge like the
-- full-width dictionary card does. This matches the look of KOReader's own
-- native "Highlight / Add Note / Search" prompt (ReaderHighlight
-- :showHighlightPrompt): a compact box that hugs the selected text, italic
-- centered labels, a thin separator line between rows.
--
-- Still reuses this file's shared style tokens rather than hardcoding new
-- ones -- the same getPopupStyleLayout() constants (border thickness/color,
-- radius, separator color, outer screen margin), the same FrameContainer
-- card shape, the same FloatingDictAnim.animateShow/animateClose wipe
-- transition, and the same PreviewButton widget every other button row in
-- this file already uses -- so it still reads as part of the same coherent
-- UI, just positioned the way the native prompt is instead of as an
-- edge-to-edge bar.
local FloatingActionMenu = InputContainer:extend({
	actions = nil, -- ordered list of { text = "...", callback = function() ... end }
	anchor_top = false, -- true floats above the selection; false (default) floats below it
	boxes = nil, -- selection boxes (screen-space, same shape showDict/onLookupWord receive), used to hug the card to the actual selection instead of a screen edge
	popup_position_mode = nil, -- "near_word" (default) or "screen_edge" -- see the matching field on FloatingDictionaryPopup above; accepted for compatibility but NOT used by this menu: it always hugs the selection, even in "screen_edge" mode (only the dictionary card goes to the edge)
	close_callback = nil,
	plugin = nil, -- the owning FloatingDictionary instance; used to (a) read the dictionary's own font, and (b) find the dictionary card's current dimen so taps over it aren't swallowed and this menu never overlaps it unnecessarily
	style_id = nil, -- popup presentation style id; see getPopupStyleLayout
	corner_mode = nil, -- "default" | "rounded" | "square"; nil follows active style
	border_thickness = nil, -- falls back to POPUP_BORDER_THICKNESS_DEFAULT
	border_color = nil, -- falls back to POPUP_BORDER_DARKNESS_DEFAULT's color
	font_size = nil, -- falls back to UI_FONT_SIZE; normally the dictionary's own getPopupFontSize()
})

function FloatingActionMenu:init()
	local layout = Styles.getPopupStyleLayout(self.style_id)
	local screen_width = Screen:getWidth()
	local screen_height = Screen:getHeight()

	if Device:isTouchDevice() then
		local range = Geom:new({ x = 0, y = 0, w = screen_width, h = screen_height })
		self.ges_events = {
			TapClose = { GestureRange:new({ ges = "tap", range = range }) },
			-- This menu never itself responds to swipe/hold -- it's a
			-- static list of buttons, not a paginated or text-selectable
			-- widget. These are registered ANYWAY (rather than left
			-- unregistered) and always immediately return false (see
			-- onSwipeFollow/onHoldPassthrough below): leaving them
			-- unregistered was not enough to keep them from being
			-- swallowed by this menu's own full-screen tap range, which is
			-- exactly what broke swipe-to-change-dictionary and
			-- hold-to-select-text inside the dictionary card underneath.
			-- Explicitly registering + explicitly returning false is the
			-- reliable way to guarantee the event keeps propagating down
			-- to that dictionary popup instead.
			SwipeFollow = { GestureRange:new({ ges = "swipe", range = range }) },
			HoldStartText = { GestureRange:new({ ges = "hold", range = range }) },
			HoldPanText = { GestureRange:new({ ges = "hold_pan", range = range }) },
			HoldReleaseText = { GestureRange:new({ ges = "hold_release", range = range }) },
		}
	end

	if Device:hasKeys() then
		self.key_events = {
			Close = { { Device.input.group.Back } },
		}
	end

	local edge_margin = layout.card_outer_bottom_margin
	local border_thickness = self.border_thickness or C.POPUP_BORDER_THICKNESS_DEFAULT
	local border_color = self.border_color or Blitbuffer.Color8(math.floor((1 - C.POPUP_BORDER_DARKNESS_DEFAULT) * 255 + 0.5))
	local font_size = self.font_size or C.UI_FONT_SIZE
	-- Small horizontal margin only, on top of the padding PreviewButton
	-- already bakes into label_width below -- this menu should hug the
	-- longest label (e.g. "Highlight") rather than pad it out with extra
	-- empty space on either side.
	local row_padding_h = Screen:scaleBySize(4) -- inside the card, left/right of each label
	-- Only a small safety floor (not a target width): this menu is meant to
	-- hug the longest button label, not pad every row out to some fixed
	-- minimum width -- a big min_row_width was exactly what left noticeable
	-- empty space on either side of short labels like "Note" or "Save".
	local min_row_width = Screen:scaleBySize(56)
	-- Only a screen-fit ceiling now (was 62% of the screen, which could clip a
	-- long custom Button Text with "..."): a label is always shown in full.
	local max_card_width = screen_width - 2 * layout.card_outer_side_margin

	-- Same font (family + size) the dictionary card itself uses -- see
	-- getDocFontFace, used identically by buildPreviewPayload for the
	-- dictionary's own text -- so the two cards always stay visually in
	-- sync with no separate font setting of their own.
	local face = Styles.getDocFontFace(self.plugin, font_size)

	-- Size the card to its own content (longest label) rather than
	-- stretching edge to edge: measure each label once, up front, so every
	-- row shares one common width and the separator lines line up exactly
	-- with the card's inner edges.
	--
	-- PreviewButton subtracts its OWN internal padding (Size.padding.button
	-- on each side) from whatever width it's given to compute the label's
	-- max_width -- so sizing the row to exactly label_width left no room
	-- for that padding, and the longest label's own button ended up
	-- clipping its own text with an ellipsis. Add that padding back (plus a
	-- little extra breathing room) here so the measured width and the
	-- button's actual available text width always agree.
	local label_width = 0
	local label_height = 0
	for _, action in ipairs(self.actions or {}) do
		local probe = TextWidget:new({ text = action.text or "", face = face })
		local sz = probe:getSize()
		probe:free()
		local w = (sz and sz.w) or 0
		local h = (sz and sz.h) or 0
		if w > label_width then
			label_width = w
		end
		if h > label_height then
			label_height = h
		end
	end
	label_width = label_width + 2 * Size.padding.button + Screen:scaleBySize(2)

	-- Match preview.lua's damped row scaling, keep an integer touch floor
	-- on small fonts and Kobo's compact scale, and never shrink below the
	-- measured label height (this menu uses the full popup font size).
	local button_scale = font_size / C.UI_FONT_SIZE
	local row_scale = math.max(0.9, math.min(1.2, 1 + (button_scale - 1) * 0.5))
	local scaled_row_height = math.floor(Screen:scaleBySize(46 * row_scale) * (layout.button_height_scale or 1) + 0.5)
	local min_touch_height = math.floor(Screen:scaleBySize(44) + 0.5)
	local min_label_height = label_height > 0 and math.ceil(label_height + 2 * Size.padding.button) or 0
	local row_height = math.max(scaled_row_height, min_touch_height, min_label_height)

	local row_width = math.max(min_row_width, label_width)
	row_width = math.min(row_width, max_card_width - 2 * row_padding_h - 2 * border_thickness)

	-- Full inner width of the card (everything inside the border, including
	-- the horizontal margin around each button) -- separators span exactly
	-- this width, so they touch the left/right border on both ends instead
	-- of stopping short of it the way they would if they only spanned the
	-- narrower button width.
	local full_row_width = row_width + 2 * row_padding_h

	local rows = {}
	for index, action in ipairs(self.actions or {}) do
		if index > 1 then
			-- Same thickness as the card's own outer border (not the
			-- thinner shared button_row_separator_width the full-width
			-- dictionary popup uses) and spanning the full card width
			-- edge-to-edge, so the menu reads as one integrated piece
			-- rather than a border with shorter internal rules.
			table.insert(rows, LineWidget:new({
				background = border_color,
				dimen = Geom:new({ w = full_row_width, h = border_thickness }),
			}))
		end
		local button = PreviewButton:new({
			text = action.text,
			face = face,
			align = "center", -- centered label, like the native prompt's rows
			bold = false,
			fgcolor = Blitbuffer.COLOR_BLACK,
			width = row_width,
			no_truncate = true,
			height = row_height,
			show_parent = self,
			callback = action.callback,
		})
		-- The horizontal margin around the button now lives here, on the
		-- row itself, instead of as padding on the outer FrameContainer --
		-- that's what lets the separator LineWidget above span the full
		-- card width while the button underneath it still keeps its own
		-- small inset.
		table.insert(rows, HorizontalGroup:new({
			HorizontalSpan:new({ width = row_padding_h }),
			button,
			HorizontalSpan:new({ width = row_padding_h }),
		}))
	end

	self.card = FrameContainer:new({
		background = Blitbuffer.COLOR_WHITE,
		bordersize = border_thickness,
		color = border_color,
		radius = Styles.resolveCardRadius(self.style_id, self.corner_mode),
		padding_left = 0,
		padding_right = 0,
		padding_top = 0,
		padding_bottom = 0,
		VerticalGroup:new(rows),
	})

	local card_size = self.card:getSize()
	local card_w = card_size.w or 0
	local card_h = card_size.h or 0
	local screen_margin = layout.card_outer_side_margin

	-- Bounding box of the actual selection, in screen coordinates (same
	-- boxes showDict/onLookupWord receive): lets the card hug the selection
	-- itself -- just above or just below it -- instead of floating all the
	-- way at the screen edge like the full-width dictionary card does.
	-- Always computed, regardless of popup_position_mode: the "screen_edge"
	-- mode only applies to the big dictionary card. This small menu keeps
	-- hugging the selection even then -- otherwise, with the dictionary
	-- card flush against one edge, the menu was pushed to the *opposite*
	-- screen edge, far away from the selected word (bug report).
	local sel_left, sel_right, sel_top, sel_bottom
	for _, box in ipairs(self.boxes or {}) do
		if type(box) == "table" and box.x and box.y and box.w and box.h then
			local x0, x1 = box.x, box.x + box.w
			local y0, y1 = box.y, box.y + box.h
			sel_left = sel_left and math.min(sel_left, x0) or x0
			sel_right = sel_right and math.max(sel_right, x1) or x1
			sel_top = sel_top and math.min(sel_top, y0) or y0
			sel_bottom = sel_bottom and math.max(sel_bottom, y1) or y1
		end
	end

	-- The dictionary card's own current on-screen rectangle, when available,
	-- so tier 1/2 below can avoid actually overlapping it ("sin
	-- reemplazarlo"). Falls back to dict_popup.card_y/height when the
	-- dictionary card has not run paintTo yet (container.dimen.y is still 0).
	local dict_popup = self.plugin and self.plugin.current_popup
	local dict_dimen = dict_popup and dict_popup.container and dict_popup.container.dimen
	local dict_top, dict_bottom
	if dict_dimen and dict_dimen.h and dict_dimen.h > 0
		and (dict_dimen.y ~= 0 or (dict_popup and dict_popup.card_y == 0)) then
		dict_top = dict_dimen.y
		dict_bottom = dict_dimen.y + dict_dimen.h
	elseif dict_popup and dict_popup.card_y and dict_popup.height then
		dict_top = dict_popup.card_y
		dict_bottom = dict_popup.card_y + dict_popup.height
	elseif dict_dimen and dict_dimen.h and dict_dimen.h > 0 then
		dict_top = dict_dimen.y
		dict_bottom = dict_dimen.y + dict_dimen.h
	end

	local function overlapsDict(y)
		if not dict_top or not dict_bottom then
			return false
		end
		local card_top, card_bottom = y, y + card_h
		return card_top < dict_bottom and card_bottom > dict_top
	end

	local function suppressMenu()
		self.suppressed = true
		if self.card and type(self.card.free) == "function" then
			pcall(self.card.free, self.card)
		end
		self.card = nil
		self[1] = nil
	end

	local has_dict = dict_top ~= nil and dict_bottom ~= nil
	local dict_height = has_dict and (dict_bottom - dict_top) or 0
	if has_dict and dict_height >= math.floor(screen_height * C.SMALL_MENU_OVERLAP_SUPPRESS_RATIO) then
		suppressMenu()
		return
	end

	local target_x, target_y
	if sel_left and sel_right and sel_top and sel_bottom then
		local function overlapsSelection(y)
			local card_top, card_bottom = y, y + card_h
			return card_top < sel_bottom and card_bottom > sel_top
		end

		-- Hugging gap between the card and the selection -- small on
		-- purpose, so the card reads as pointing at the selection rather
		-- than floating independently of it.
		local gap = Screen:scaleBySize(8)

		target_x = sel_left + (sel_right - sel_left) / 2 - card_w / 2
		target_x = math.max(screen_margin, math.min(target_x, screen_width - card_w - screen_margin))

		-- Positioning priority (see feature request #4):
		--   1. Opposite side from the dictionary (the normal case).
		--   2. Same side as the dictionary, flush against the dictionary card,
		--      or screen top/bottom edge without overlapping EITHER the
		--      dictionary card OR the selected word, closest to selection.
		--   3. If a dictionary card is open and no non-overlapping slot exists
		--      outside both card and word, suppress the menu so it never blocks
		--      definition text.
		--   4. Only when no dictionary card is open, fall back to overlapping
		--      the selection clamped on screen.
		local top_candidate = sel_top - gap - card_h
		local bottom_candidate = sel_bottom + gap
		local fits_top = top_candidate >= screen_margin
		local fits_bottom = (bottom_candidate + card_h) <= (screen_height - screen_margin)

		if self.anchor_top and fits_top and not overlapsDict(top_candidate) then
			-- Tier 1, anchored top.
			target_y = top_candidate
		elseif not self.anchor_top and fits_bottom and not overlapsDict(bottom_candidate) then
			-- Tier 1, anchored bottom.
			target_y = bottom_candidate
		else
			-- Tier 2: try the opposite candidate, both edges flush against the
			-- dictionary card, and screen margins, keeping the valid position
			-- closest to the selected text that overlaps neither card nor word.
			local candidates = {
				self.anchor_top and bottom_candidate or top_candidate,
				screen_margin,
				screen_height - screen_margin - card_h,
			}
			if has_dict then
				table.insert(candidates, dict_top - gap - card_h)
				table.insert(candidates, dict_bottom + gap)
			end

			local sel_mid = (sel_top + sel_bottom) / 2
			local best_y, best_dist
			for _, cand in ipairs(candidates) do
				if cand >= screen_margin
					and (cand + card_h) <= (screen_height - screen_margin)
					and not overlapsDict(cand)
					and not overlapsSelection(cand) then
					local dist = math.abs((cand + card_h / 2) - sel_mid)
					if not best_dist or dist < best_dist then
						best_y = cand
						best_dist = dist
					end
				end
			end

			if best_y then
				target_y = best_y
			elseif has_dict then
				suppressMenu()
				return
			else
				target_y = self.anchor_top and top_candidate or bottom_candidate
				target_y = math.max(screen_margin, math.min(target_y, screen_height - card_h - screen_margin))

				if card_h > (screen_height - 2 * screen_margin) then
					target_y = sel_top + (sel_bottom - sel_top) / 2 - card_h / 2
					target_y = math.max(screen_margin, math.min(target_y, screen_height - card_h - screen_margin))
				end
			end
		end
	else
		-- No usable selection boxes (shouldn't normally happen, but keep a
		-- safe fallback): anchor near the screen edge, switching sides or
		-- suppressing if a dictionary card would be overlapped.
		target_x = math.max(screen_margin, (screen_width - card_w) / 2)
		target_y = self.anchor_top and edge_margin or (screen_height - card_h - edge_margin)
		if has_dict and overlapsDict(target_y) then
			local alt_y = self.anchor_top and (screen_height - card_h - edge_margin) or edge_margin
			if alt_y >= screen_margin and (alt_y + card_h) <= (screen_height - screen_margin) and not overlapsDict(alt_y) then
				target_y = alt_y
			else
				suppressMenu()
				return
			end
		end
	end

	self[1] = VerticalGroup:new({
		VerticalSpan:new({ width = math.floor(target_y) }),
		HorizontalGroup:new({
			HorizontalSpan:new({ width = math.floor(target_x) }),
			self.card,
		}),
	})
end

function FloatingActionMenu:onShow()
	if self.suppressed or not self.card then
		return
	end
	UIManager:setDirty(self, function()
		return "ui", self.card.dimen
	end)
end


function FloatingActionMenu:onCloseWidget()
	local dimen = self.card and self.card.dimen
	if type(InputContainer.free) == "function" then
		InputContainer.free(self)
	end
	if self.suppressed or not dimen then
		return
	end
	UIManager:setDirty(self, function()
		return "partial", dimen
	end)
end

function FloatingActionMenu:onClose()
	UIManager:close(self)
	if self.close_callback then
		return self.close_callback()
	end
	return true
end

-- Always let swipe/hold gestures fall straight through to whatever's
-- underneath -- normally the dictionary card's own swipe-to-change-
-- dictionary gesture, or its hold-to-select-text-for-lookup gesture. This
-- menu never has a use for any of these itself.
function FloatingActionMenu:onSwipeFollow(_arg, _ges)
	return false
end

function FloatingActionMenu:onHoldStartText(_arg, _ges)
	return false
end

function FloatingActionMenu:onHoldPanText(_arg, _ges)
	return false
end

function FloatingActionMenu:onHoldReleaseText(_arg, _ges)
	return false
end

-- Tap-outside-to-close, but careful never to swallow a tap meant for the
-- dictionary card shown alongside this menu (see feature request #2): a tap
-- lands in exactly one of three places, and only the third one is ours to
-- consume.
function FloatingActionMenu:onTapClose(_arg, ges)
	if not (ges and ges.pos) then
		return false
	end

	-- 1. Tap landed on our own card (one of its buttons): let it fall
	-- through to the button's own tap handling.
	if self.card and self.card.dimen and not ges.pos:notIntersectWith(self.card.dimen) then
		return false
	end

	-- 2. Tap landed on the dictionary card shown alongside this menu (its
	-- own buttons, swipe-to-change-dictionary zone, etc.): never swallow
	-- that here. Returning false lets it propagate down to the dictionary
	-- popup underneath, which handles it itself -- this is what keeps the
	-- dictionary fully interactive while this menu is still open, instead
	-- of this menu's full-screen catch-all eating every tap not meant for
	-- it.
	local dict_popup = self.plugin and self.plugin.current_popup
	local dict_dimen = dict_popup and dict_popup.container and dict_popup.container.dimen
	if dict_dimen and not ges.pos:notIntersectWith(dict_dimen) then
		return false
	end

	-- 3. Truly outside both boxes: close this menu (and only this menu --
	-- consuming the event here means a *separate*, later tap is needed to
	-- also close the dictionary, exactly the requested close order).
	return self:onClose()
end

return {
	FloatingDictionaryButtonSettingsPopup = FloatingDictionaryButtonSettingsPopup,
	FloatingActionMenu = FloatingActionMenu,
}
