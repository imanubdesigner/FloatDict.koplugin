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

-- KOReader's NanoSVG renderer does not resolve CSS `currentColor` (used by
-- Tabler, Lucide, Heroicons, Feather, Bootstrap Icons, etc.) and renders it as
-- gray (#808080). For any .svg file containing `currentColor`, write a cached
-- copy with `currentColor` replaced by `#000000` so icons render crisp black
-- without modifying the user's original file.
-- Bounded LRU cache (avoids unbounded growth across large icon packs while
-- skipping repeated FAT32 reads/rewrites for active toolbar icons).
local SVG_CACHE_MAX_ENTRIES = 128
local svg_resolve_cache = {}
local svg_cache_count = 0
local svg_cache_seq = 0
local cached_lfs
local cached_svg_cache_dir
local svg_cache_dir_ready = false

local function getLfs()
	local loaded = package.loaded["libs/libkoreader-lfs"]
	if loaded ~= nil then
		return loaded
	end
	if cached_lfs == nil then
		local ok, mod = pcall(require, "libs/libkoreader-lfs")
		cached_lfs = (ok and type(mod) == "table" and mod) or false
	end
	return cached_lfs
end

local function svgCacheGet(key)
	local entry = svg_resolve_cache[key]
	if entry then
		svg_cache_seq = svg_cache_seq + 1
		entry.seq = svg_cache_seq
		return entry.path
	end
	return nil
end

local function svgCacheSet(key, path)
	svg_cache_seq = svg_cache_seq + 1
	local existing = svg_resolve_cache[key]
	if existing then
		existing.path = path
		existing.seq = svg_cache_seq
		return
	end
	if svg_cache_count >= SVG_CACHE_MAX_ENTRIES then
		local oldest_key, oldest_seq
		for k, entry in pairs(svg_resolve_cache) do
			if not oldest_seq or entry.seq < oldest_seq then
				oldest_key = k
				oldest_seq = entry.seq
			end
		end
		if oldest_key ~= nil then
			svg_resolve_cache[oldest_key] = nil
			svg_cache_count = svg_cache_count - 1
		end
	end
	svg_resolve_cache[key] = { path = path, seq = svg_cache_seq }
	svg_cache_count = svg_cache_count + 1
end

local function hashString(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + s:byte(i)) % 4294967296
	end
	return string.format("%08x", h)
end

local function getSvgCacheDir()
	local ok_ds, DataStorage = pcall(require, "datastorage")
	local base = (ok_ds and DataStorage and type(DataStorage.getDataDir) == "function")
		and (DataStorage:getDataDir() .. "/cache")
		or "/tmp"
	local dir = base .. "/floatdict-svg"
	if cached_svg_cache_dir ~= dir or not svg_cache_dir_ready then
		local ok_u, util = pcall(require, "util")
		if ok_u and util and type(util.makePath) == "function" then
			pcall(util.makePath, dir)
		else
			local lfs = getLfs()
			if lfs and type(lfs.mkdir) == "function" then
				pcall(lfs.mkdir, dir)
			end
		end
		cached_svg_cache_dir = dir
		svg_cache_dir_ready = true
	end
	return dir
end

local function resolveIconFile(path)
	if type(path) ~= "string" or not path:lower():match("%.svg$") then
		return path
	end

	local lfs = getLfs()
	local attr = (lfs and type(lfs.attributes) == "function") and lfs.attributes(path) or nil
	local stamp = attr and (tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)) or ""
	local cache_key = path .. "|" .. stamp
	local cached = svgCacheGet(cache_key)
	if cached then
		return cached
	end

	local fh = io.open(path, "rb")
	if not fh then
		return path
	end
	local raw = fh:read("*a")
	fh:close()

	if not raw or not raw:lower():find("currentcolor", 1, true) then
		svgCacheSet(cache_key, path)
		return path
	end

	local fixed = raw:gsub("[cC][uU][rR][rR][eE][nN][tT][cC][oO][lL][oO][rR]", "#000000")
	local out_path = getSvgCacheDir() .. "/" .. hashString(cache_key) .. ".svg"
	local out_attr = (lfs and type(lfs.attributes) == "function") and lfs.attributes(out_path) or nil
	if not (out_attr and out_attr.mode == "file" and (out_attr.size == nil or out_attr.size > 0)) then
		local out = io.open(out_path, "wb")
		if not out then
			-- Cache directory may have been cleared externally; retry mkdir once.
			svg_cache_dir_ready = false
			out_path = getSvgCacheDir() .. "/" .. hashString(cache_key) .. ".svg"
			out = io.open(out_path, "wb")
			if not out then
				return path
			end
		end
		local ok_w = out:write(fixed)
		local ok_c = out:close()
		if not ok_w or not ok_c then
			pcall(os.remove, out_path)
			return path
		end
	end

	svgCacheSet(cache_key, out_path)
	return out_path
end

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
	align = "center", -- "center" (default, used for footer icons), "left" (text rows), or "right" (top-right Close)
	padding_left = nil, -- optional horizontal padding overrides (defaults to Size.padding.button)
	padding_right = nil,
	bold = true, -- text-label buttons are bold by default; pass false for a plain-weight label
	fgcolor = nil, -- optional explicit text color for a text-fallback label (e.g. the Kindle
	              -- style's inactive tabs); falls back to the disabled/normal default below
	callback = nil,
	hold_callback = nil,
	show_parent = nil,
})

function PreviewButton:init()
	-- Borderless buttons: keep the touch area, but remove the visible
	-- button frame so the footer looks like a native icon toolbar.
	local bordersize = 0
	local padding_l = self.padding_left ~= nil and self.padding_left or Size.padding.button
	local padding_r = self.padding_right ~= nil and self.padding_right or Size.padding.button
	local auto_width = self.width == nil and self.auto_width
	local outer_w
	if not auto_width then
		outer_w = self.width or Screen:scaleBySize(80)
	end
	local outer_h = self.height or Screen:scaleBySize(48)
	local is_text_label = not self.icon_file and not self.icon
	local padding_v = Size.padding.button
	if not is_text_label and self.icon_height then
		padding_v = math.min(padding_v, math.max(0, math.floor((outer_h - self.icon_height) / 2)))
	else
		padding_v = math.min(padding_v, math.max(0, math.floor(outer_h / 6)))
	end
	local padding_top = padding_v
	local padding_bottom = padding_v
	local icon_offset_y = (not is_text_label and type(self.icon_offset_y) == "number") and self.icon_offset_y or 0
	if icon_offset_y ~= 0 and self.icon_height then
		local avail_v = math.max(0, outer_h - 2 * bordersize - self.icon_height)
		padding_top = math.max(0, math.min(avail_v, math.floor(avail_v / 2) + icon_offset_y))
		padding_bottom = avail_v - padding_top
	end
	local inner_w = outer_w and math.max(1, outer_w - 2 * bordersize - padding_l - padding_r) or nil
	local inner_h = math.max(1, outer_h - 2 * bordersize - padding_top - padding_bottom)
	local label

	if self.icon_file then
		label = IconWidget:new({
			file = resolveIconFile(self.icon_file),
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
		end
	end

	if auto_width then
		-- Natural size: whatever the icon/text label actually measures at,
		-- no stretching to a fixed slot width.
		local label_size = label:getSize()
		inner_w = math.max(1, (label_size and label_size.w or 0))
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
	elseif self.align == "right" then
		-- Flush the icon/label against the right edge of the touch box so a
		-- top-right Close button aligns optically with the content's right
		-- margin while keeping its extra touch width extending inward.
		local label_size = label:getSize()
		local spacer_width = math.max(0, inner_w - (label_size and label_size.w or 0))
		content = CenterContainer:new({
			dimen = Geom:new({ w = inner_w, h = inner_h }),
			HorizontalGroup:new({
				HorizontalSpan:new({ width = spacer_width }),
				label,
			}),
		})
	else
		content = CenterContainer:new({
			dimen = Geom:new({ w = inner_w, h = inner_h }),
			label,
		})
	end

	-- Keep background transparent: every parent card already paints its own
	-- white rounded background, and an opaque square fill here clips notches
	-- out of rounded outer card borders (e.g. FloatingActionMenu top/bottom rows).
	self.frame = FrameContainer:new({
		show_parent = self.show_parent,
		bordersize = bordersize,
		padding_left = padding_l,
		padding_right = padding_r,
		padding_top = padding_top,
		padding_bottom = padding_bottom,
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
	if self.hold_callback then
		self.ges_events.HoldSelectButton = {
			GestureRange:new({
				ges = "hold",
				range = self.dimen,
			}),
		}
	end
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

function PreviewButton:onHoldSelectButton()
	if self.disabled then
		return true
	end
	if self.hold_callback then
		self.hold_callback()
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
	height = nil,  -- optional full touch-target height (Kindle tab bar)
	underline_thickness = 0,
	underline_gap = 0,
	underline_color = nil,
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
	local label_sz = label:getSize() or { w = 0, h = 0 }
	local u_thick = (self.underline_color and type(self.underline_thickness) == "number" and self.underline_thickness > 0)
		and self.underline_thickness or 0
	if type(self.height) == "number" and self.height > label_sz.h then
		local VerticalGroup = require("ui/widget/verticalgroup")
		local VerticalSpan = require("ui/widget/verticalspan")
		local extra_v = self.height - label_sz.h
		local pad_top = math.floor(extra_v / 2)
		local pad_bottom = extra_v - pad_top
		if u_thick > 0 and pad_bottom < u_thick then
			pad_top = math.max(0, extra_v - u_thick)
			pad_bottom = extra_v - pad_top
		end
		local items = {
			align = "left",
			VerticalSpan:new({ width = pad_top }),
			label,
		}
		if u_thick > 0 and pad_bottom >= u_thick then
			local LineWidget = require("ui/widget/linewidget")
			local u_gap = math.min(self.underline_gap or 0, math.max(0, pad_bottom - u_thick))
			local rem_bottom = math.max(0, pad_bottom - u_gap - u_thick)
			self.underline_gap_actual = u_gap
			table.insert(items, VerticalSpan:new({ width = u_gap }))
			table.insert(items, LineWidget:new({
				background = self.underline_color,
				dimen = Geom:new({ w = label_sz.w, h = u_thick }),
			}))
			if rem_bottom > 0 then
				table.insert(items, VerticalSpan:new({ width = rem_bottom }))
			end
		else
			table.insert(items, VerticalSpan:new({ width = pad_bottom }))
		end
		self.dimen = Geom:new({ w = label_sz.w, h = self.height })
		self[1] = VerticalGroup:new(items)
	else
		self.dimen = label_sz
		self[1] = label
	end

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
	offset_y = 0, -- optional optical vertical shift within the full touch slot
	underline_thickness = 0,
	underline_gap = 0,
	underline_color = nil,
	dim = false,
	callback = nil,
})

function BreadcrumbIcon:init()
	local icon_widget
	if self.icon_file then
		icon_widget = IconWidget:new({
			file = resolveIconFile(self.icon_file),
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

	local icon_h = self.icon_height or 1
	local slot_w = math.max(self.icon_width or 1, self.width or 0)
	local slot_h = math.max(icon_h, self.height or 0)
	local offset_y = type(self.offset_y) == "number" and self.offset_y or 0
	local extra_v = slot_h - icon_h
	local u_thick = (self.underline_color and type(self.underline_thickness) == "number" and self.underline_thickness > 0)
		and self.underline_thickness or 0
	local box
	if (offset_y ~= 0 or u_thick > 0) and extra_v > 0 then
		local VerticalGroup = require("ui/widget/verticalgroup")
		local VerticalSpan = require("ui/widget/verticalspan")
		local pad_top = math.max(0, math.min(extra_v, math.floor(extra_v / 2 + offset_y)))
		local pad_bottom = extra_v - pad_top
		if u_thick > 0 and pad_bottom < u_thick then
			pad_top = math.max(0, extra_v - u_thick)
			pad_bottom = extra_v - pad_top
		end
		self.icon_pad_top = pad_top
		self.icon_pad_bottom = pad_bottom
		local items = {
			align = "center",
			VerticalSpan:new({ width = pad_top }),
			CenterContainer:new({
				dimen = Geom:new({ w = slot_w, h = icon_h }),
				icon_widget,
			}),
		}
		if u_thick > 0 and pad_bottom >= u_thick then
			local LineWidget = require("ui/widget/linewidget")
			local u_gap = math.min(self.underline_gap or 0, math.max(0, pad_bottom - u_thick))
			local rem_bottom = math.max(0, pad_bottom - u_gap - u_thick)
			self.underline_gap_actual = u_gap
			table.insert(items, VerticalSpan:new({ width = u_gap }))
			table.insert(items, LineWidget:new({
				background = self.underline_color,
				dimen = Geom:new({ w = slot_w, h = u_thick }),
			}))
			if rem_bottom > 0 then
				table.insert(items, VerticalSpan:new({ width = rem_bottom }))
			end
		else
			table.insert(items, VerticalSpan:new({ width = pad_bottom }))
		end
		box = VerticalGroup:new(items)
		self.dimen = Geom:new({ w = slot_w, h = slot_h })
	else
		box = CenterContainer:new({
			dimen = Geom:new({ w = slot_w, h = slot_h }),
			icon_widget,
		})
		self.dimen = box:getSize()
	end
	self.icon_widget = icon_widget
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
	resolveIconFile = resolveIconFile,
}
