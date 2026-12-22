local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")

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
local Screen = Device.screen

-- Button helpers -------------------------------------------------------------
-- ButtonTable only supports icons from KOReader's global icon search path.
-- This small button keeps the same visual structure but can also render an
-- SVG/PNG from this plugin's own icons/ folder via IconWidget's file field.

local PreviewButton = InputContainer:extend({
	text = nil,
	icon = nil,
	icon_file = nil,
	face = nil, -- optional Font face for the text fallback label; defaults to cfont
	disabled = false, -- greys the icon out and makes the tap a no-op
	width = nil,
	-- When true (and width is nil), the button sizes itself to its actual
	-- icon/label size plus padding instead of falling back to the fixed
	-- 80px slot width below. Used by the Kobo footer's compact, naturally-
	-- sized, left-packed buttons.
	auto_width = false,
	-- When true, a text label is NEVER truncated with "...": if the label is
	-- wider than the slot it was given (width), the button simply grows to
	-- fit the whole text instead of clipping it.
	no_truncate = false,
	height = Screen:scaleBySize(48),
	icon_width = C.KOREADER_ICON_SIZE,
	icon_height = C.KOREADER_ICON_SIZE,
	align = "center", -- "center" (default, used for footer icons) or "left" (text rows)
	bold = true, -- text-label buttons are bold by default; pass false for a plain-weight label
	fgcolor = nil, -- optional explicit text color for a text-fallback label (e.g. the Kindle
	              -- style's inactive tabs); falls back to the disabled/normal default below
	callback = nil,
	show_parent = nil,
})

function PreviewButton:init()
	-- Borderless buttons: keep the touch area, but remove the visible
	-- button frame so the footer looks like a native icon toolbar.
	local bordersize = 0
	local padding_h = Size.padding.button
	local padding_v = Size.padding.button
	local auto_width = self.width == nil and self.auto_width
	-- With auto_width there is deliberately NO outer width yet: the label's
	-- own natural size decides it below. (The previous expression
	-- `self.width or (auto_width and nil) or 80px` always evaluated to the
	-- fixed 80px fallback when auto_width was true, because `x and nil` is
	-- always nil -- which capped the label's max_width at ~80px and is the
	-- real cause of custom Button Text showing up as "Tradu...".)
	local outer_w
	if not auto_width then
		outer_w = self.width or Screen:scaleBySize(80)
	end
	local outer_h = self.height or Screen:scaleBySize(48)
	-- With an explicit/fallback width, size the label to fit inside it as
	-- before. With auto_width, there's no outer_w yet -- the label's own
	-- natural size *is* inner_w, computed just below once the label exists.
	local inner_w = outer_w and math.max(1, outer_w - 2 * bordersize - 2 * padding_h) or nil
	local inner_h = math.max(1, outer_h - 2 * bordersize - 2 * padding_v)
	local label
	local is_text_label = not self.icon_file and not self.icon

	if self.icon_file then
		label = IconWidget:new({
			file = self.icon_file,
			width = self.icon_width,
			height = self.icon_height,
			alpha = true,
			is_icon = true,
			-- Very light gray when there's nothing to do, full black/solid
			-- once the action becomes available again.
			dim = self.disabled,
		})
	elseif self.icon then
		label = IconWidget:new({
			icon = self.icon,
			width = self.icon_width,
			height = self.icon_height,
			alpha = true,
			dim = self.disabled,
		})
	else
		label = TextWidget:new({
			text = self.text or "",
			face = self.face or Font:getFace("cfont", C.UI_FONT_SIZE),
			bold = self.bold,
			max_width = (not self.no_truncate) and inner_w or nil,
			fgcolor = self.fgcolor or (self.disabled and Blitbuffer.COLOR_LIGHT_GRAY or nil),
		})
	end

	-- no_truncate: the label was built without any max_width, so if it turns
	-- out wider than the slot, grow the slot to the label instead of ever
	-- clipping the end of the text.
	if self.no_truncate and is_text_label and not auto_width and inner_w then
		local natural = label:getSize()
		if natural and natural.w and natural.w > inner_w then
			inner_w = natural.w
			outer_w = inner_w + 2 * bordersize + 2 * padding_h
		end
	end

	if auto_width then
		-- Natural size: whatever the icon/text label actually measures at,
		-- no stretching to a fixed slot width.
		local label_size = label:getSize()
		inner_w = math.max(1, (label_size and label_size.w or 0))
		outer_w = inner_w + 2 * bordersize + 2 * padding_h
	end

	self.label_widget = label

	local content
	if self.align == "left" and is_text_label then
		-- Pad the label out to the full row width with an invisible span
		-- instead of centering it, so text (like a row's name/checkbox)
		-- hugs the left edge while the row itself still reserves the same
		-- fixed width as any other chip next to it.
		local label_size = label:getSize()
		local spacer_width = math.max(0, inner_w - (label_size and label_size.w or 0))
		content = CenterContainer:new({
			dimen = Geom:new({ w = inner_w, h = inner_h }),
			HorizontalGroup:new({
				label,
				HorizontalSpan:new({ width = spacer_width }),
			}),
		})
	else
		content = CenterContainer:new({
			dimen = Geom:new({ w = inner_w, h = inner_h }),
			label,
		})
	end

	self.frame = FrameContainer:new({
		show_parent = self.show_parent,
		bordersize = bordersize,
		background = Blitbuffer.COLOR_WHITE,
		padding_left = padding_h,
		padding_right = padding_h,
		padding_top = padding_v,
		padding_bottom = padding_v,
		content,
	})

	self.dimen = self.frame:getSize()
	self[1] = self.frame
	self.ges_events = {
		TapSelectButton = {
			GestureRange:new({
				ges = "tap",
				range = self.dimen,
			}),
		},
	}
end

function PreviewButton:onTapSelectButton()
	if self.disabled then
		return true
	end
	if self.callback then
		self.callback()
	end
	return true
end

-- Breadcrumb word: a bare tappable label (no border/background/padding),
-- used for each clickable step of the cascade breadcrumb trail. The last
-- word in the trail is rendered bold and passed no callback (it's the
-- current lookup, not a place to go "back" to).
local BreadcrumbWord = InputContainer:extend({
	text = nil,
	face = nil,
	bold = false,
	fgcolor = nil, -- optional explicit text color; used by the Kindle style's tab
	              -- row (see makeKindleTabsRow) to gray out the inactive tabs
	callback = nil,
})

function BreadcrumbWord:init()
	local label = TextWidget:new({
		text = self.text or "",
		face = self.face,
		bold = self.bold,
		fgcolor = self.fgcolor,
	})
	self.label_widget = label
	self.dimen = label:getSize()
	self[1] = label

	if self.callback then
		self.ges_events = {
			TapBreadcrumbWord = {
				GestureRange:new({ ges = "tap", range = self.dimen }),
			},
		}
	end
end

function BreadcrumbWord:onTapBreadcrumbWord()
	if self.callback then
		self.callback()
	end
	return true
end

-- Borderless tappable icon used for Kindle top tabs when icon mode is enabled.
-- Supports visual dimming (inactive tabs) without disabling taps, and wraps
-- the icon in a comfortable touch slot centered horizontally and vertically.
local BreadcrumbIcon = InputContainer:extend({
	icon = nil,
	icon_file = nil,
	icon_width = C.KOREADER_ICON_SIZE,
	icon_height = C.KOREADER_ICON_SIZE,
	width = nil,
	height = nil,
	dim = false,
	callback = nil,
})

function BreadcrumbIcon:init()
	local icon_widget
	if self.icon_file then
		icon_widget = IconWidget:new({
			file = self.icon_file,
			width = self.icon_width,
			height = self.icon_height,
			alpha = true,
			is_icon = true,
			dim = self.dim,
		})
	else
		icon_widget = IconWidget:new({
			icon = self.icon or C.ICON_SEARCH,
			width = self.icon_width,
			height = self.icon_height,
			alpha = true,
			dim = self.dim,
		})
	end

	local slot_w = math.max(self.icon_width or 1, self.width or 0)
	local slot_h = math.max(self.icon_height or 1, self.height or 0)
	local box = CenterContainer:new({
		dimen = Geom:new({ w = slot_w, h = slot_h }),
		icon_widget,
	})
	self.icon_widget = icon_widget
	self.dimen = box:getSize()
	self[1] = box

	if self.callback then
		self.ges_events = {
			TapBreadcrumbIcon = {
				GestureRange:new({ ges = "tap", range = self.dimen }),
			},
		}
	end
end

function BreadcrumbIcon:onTapBreadcrumbIcon()
	if self.callback then
		self.callback()
	end
	return true
end

return {
	PreviewButton = PreviewButton,
	BreadcrumbWord = BreadcrumbWord,
	BreadcrumbIcon = BreadcrumbIcon,
}
