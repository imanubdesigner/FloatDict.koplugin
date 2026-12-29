--[[--
about.lua -- "About" screen for FloatDict.

Layout, top to bottom:
  1. Logo. Until the final artwork is ready this is a framed "FD" monogram.
     To switch to the real logo, drop a file named
         floatingdictionary-images/logo.svg   (or logo.png)
     into the plugin folder: it is picked up automatically, no code change.
  2. Name and version.
  3. A text block crediting DisastrousPatience83, the
     author of the original Floating Dictionary.
  4. Copyright line.
  5. Project URL and Site & Wiki link.

The screen is plain black and white on purpose, so it reads well on e-ink.
Tap anywhere, press Back, or use the Close button to dismiss it.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local lfs = require("libs/libkoreader-lfs")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local T = require("ffi/util").template
local _ = (package.loaded["floatingdictionary.l10n"] or require("l10n")).gettext

local Screen = Device.screen

local COPYRIGHT = "Copyright © 2026 Manuel B."
local REPO_URL = "https://github.com/imanubdesigner/FloatDict.koplugin"
local SITE_URL = "https://imanubdesigner.github.io/FloatDict.koplugin"
local ORIGINAL_AUTHOR = "DisastrousPatience83"

local PLUGIN_DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*)/[^/]+$") or "."

local About = {}

local function readVersion()
	local ok, meta = pcall(dofile, PLUGIN_DIR .. "/_meta.lua")
	if ok and type(meta) == "table" and meta.version then
		return tostring(meta.version)
	end
	return nil
end

local function fileExists(path)
	return lfs.attributes(path, "mode") == "file"
end

local function findLogoFile()
	for _i, name in ipairs({ "logo.svg", "logo.png" }) do
		local path = PLUGIN_DIR .. "/floatingdictionary-images/" .. name
		if fileExists(path) then
			return path
		end
	end
	return nil
end

-- Real logo if present, otherwise the framed "FD" monogram.
-- Returns (widget, is_full_lockup) so the caller skips the duplicate title
-- text when the stacked brand logo SVG already includes the wordmark.
local function buildLogo(box_w, box_h)
	local logo_file = findLogoFile()
	if logo_file then
		local ok, widget = pcall(ImageWidget.new, ImageWidget, {
			file = logo_file,
			width = box_w,
			height = box_h,
			scale_factor = 0, -- fit inside the box, keep aspect ratio
			alpha = true,
		})
		if ok and widget then
			return widget, true
		end
	end

	local size = math.min(box_w, box_h)
	local border = Screen:scaleBySize(4)
	local inner = size - 2 * border
	-- Font:getFace applies Screen:scaleBySize internally, so convert the
	-- already-scaled box size back to logical units first to avoid double scaling.
	local unit_scale = Screen:scaleBySize(100) / 100
	if unit_scale <= 0 then
		unit_scale = 1
	end
	local monogram_font_size = math.max(12, math.floor(size * 0.42 / unit_scale + 0.5))
	return FrameContainer:new({
		bordersize = border,
		color = Blitbuffer.COLOR_BLACK,
		background = Blitbuffer.COLOR_WHITE,
		padding = 0,
		margin = 0,
		radius = 0,
		CenterContainer:new({
			dimen = Geom:new({ w = inner, h = inner }),
			TextWidget:new({
				text = "FD",
				face = Font:getFace("tfont", monogram_font_size),
				bold = true,
				fgcolor = Blitbuffer.COLOR_BLACK,
			}),
		}),
	}), false
end

local AboutScreen = InputContainer:extend({
	modal = true,
})

function AboutScreen:init()
	local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
	local card_w = math.min(math.floor(screen_w * 0.88), Screen:scaleBySize(560))
	local pad = Screen:scaleBySize(22)
	local content_w = card_w - 2 * pad - 2 * Size.border.window

	self.dimen = Geom:new({ x = 0, y = 0, w = screen_w, h = screen_h })
	self.ges_events = {
		TapClose = {
			GestureRange:new({ ges = "tap", range = self.dimen }),
		},
	}
	if Device:hasKeys() then
		self.key_events = { Close = { { Device.input.group.Back } } }
	end

	local logo_h = math.min(Screen:scaleBySize(124), math.floor(screen_h * 0.18))
	local logo_w = math.min(math.floor(content_w * 0.62), Screen:scaleBySize(224))
	local version = readVersion()

	local body = VerticalGroup:new({ align = "center" })
	local function add(widget)
		table.insert(body, widget)
	end
	local function gap(px)
		add(VerticalSpan:new({ width = Screen:scaleBySize(px) }))
	end

	-- 1. logo (stacked lockup includes the wordmark, so only add title on fallback)
	local logo_widget, has_lockup = buildLogo(logo_w, logo_h)
	add(logo_widget)
	if not has_lockup then
		gap(12)
		-- 2. name fallback
		add(TextWidget:new({
			text = "FloatDict",
			face = Font:getFace("tfont", 30),
			bold = true,
			max_width = content_w,
		}))
	end
	if version then
		gap(has_lockup and 8 or 2)
		add(TextWidget:new({
			text = T(_("Version %1"), version),
			face = Font:getFace("cfont", 17),
			fgcolor = Blitbuffer.COLOR_DARK_GRAY,
			max_width = content_w,
		}))
	end
	gap(16)

	-- 3. tribute: plain text, the author's name in bold so it stands out
	add(TextBoxWidget:new({
		text = _("Carrying forward the work of"),
		face = Font:getFace("cfont", 17),
		width = content_w,
		alignment = "center",
	}))
	gap(4)
	add(TextBoxWidget:new({
		text = ORIGINAL_AUTHOR,
		face = Font:getFace("tfont", 26),
		bold = true,
		width = content_w,
		alignment = "center",
	}))
	gap(10)
	add(TextBoxWidget:new({
		text = _("FloatDict is a floating dictionary for KOReader, born from the beautiful work of its previous developer. I created it to keep his memory alive."),
		face = Font:getFace("cfont", 16),
		width = content_w,
		alignment = "center",
	}))
	gap(18)

	-- 4. copyright
	add(TextBoxWidget:new({
		text = COPYRIGHT,
		face = Font:getFace("cfont", 17),
		width = content_w,
		alignment = "center",
	}))
	gap(4)

	-- 5. project URL
	add(TextBoxWidget:new({
		text = REPO_URL,
		face = Font:getFace("smallinfofont", 15),
		width = content_w,
		alignment = "center",
		fgcolor = Blitbuffer.COLOR_DARK_GRAY,
	}))
	gap(10)

	-- 6. site and wiki URL
	add(TextBoxWidget:new({
		text = _("Site and Wiki"),
		face = Font:getFace("cfont", 15),
		width = content_w,
		alignment = "center",
	}))
	gap(2)
	add(TextBoxWidget:new({
		text = SITE_URL,
		face = Font:getFace("smallinfofont", 15),
		width = content_w,
		alignment = "center",
		fgcolor = Blitbuffer.COLOR_DARK_GRAY,
	}))
	gap(14)

	add(Button:new({
		text = _("Close"),
		width = math.floor(content_w * 0.5),
		bordersize = Size.border.button,
		radius = 0,
		callback = function()
			self:onClose()
		end,
		show_parent = self,
	}))

	self[1] = CenterContainer:new({
		dimen = self.dimen,
		FrameContainer:new({
			background = Blitbuffer.COLOR_WHITE,
			bordersize = Size.border.window,
			color = Blitbuffer.COLOR_BLACK,
			radius = 0,
			padding = pad,
			margin = 0,
			body,
		}),
	})
end

function AboutScreen:onShow()
	UIManager:setDirty(self, function()
		return "ui", self[1][1].dimen
	end)
end

function AboutScreen:onCloseWidget()
	UIManager:setDirty(nil, "ui")
end

function AboutScreen:onTapClose()
	return self:onClose()
end

function AboutScreen:onClose()
	UIManager:close(self)
	return true
end

function About.show()
	UIManager:show(AboutScreen:new({}))
end

return About
