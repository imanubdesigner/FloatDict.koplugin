local Blitbuffer = require("ffi/blitbuffer")
local Event = require("ui/event")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local logger = require("logger")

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

local L10n = requireLocal("l10n")
local _ = L10n.gettext

-- =============================================================================
-- Embedded fancy highlight styles (adapted from the standalone
-- `2-fancy-highlight-styles.lua` patch), merged directly into this plugin so
-- it is fully self-contained: no separate file needs to live in
-- koreader/patches for the extra styles (Solid medium, Solid light, Dotted,
-- Diagonal, Grid, Outline thick, Crosshatch) to be available.
--
-- This section only teaches KOReader how to *draw* highlights in the new
-- styles and registers their names in the style picker (ReaderHighlight
-- .getHighlightStyles()). It does not touch text selection, hold/hold_pan
-- gesture handling, or ReaderHighlight's own highlight-creation logic in any
-- way, so it cannot interfere with word-selection (dictionary lookup) or
-- phrase-selection (highlight) behaviour elsewhere in this plugin. Applied
-- once per app run via an idempotent guard, same pattern as the embedded
-- page-turn animation above, so re-loading this plugin (e.g. switching
-- documents) is safe.
--
-- The line-thickness values below are the only user-facing "settings" this
-- patch has. They live in a module-level table (LINE_THICKNESS, defined
-- here so the addToMainMenu() code further down in this file can read/edit
-- them and persist changes via G_reader_settings), instead of being locals
-- trapped inside the pcall below. This is purely a relocation of where the
-- numbers live so they can be exposed as a Floating Dictionary submenu
-- entry; the drawing logic and default values are unchanged.
-- =============================================================================
local SETTING_FANCY_HIGHLIGHT_THICKNESS = "floatingdictionary_fancy_highlight_thickness"

local FANCY_HIGHLIGHT_STYLE_LIST = {
	{ _("Crosshatch"),        "crosshatch" },
	{ _("Dash underline"),    "dash_underline" },
	{ _("Diagonal"),          "diagonal" },
	{ _("Dotted"),            "dotted_fill" },
	{ _("Dotted underline"),  "dotted_underline" },
	{ _("Double underline"),  "double_underline" },
	{ _("Fine underline"),    "fine_underline" },
	{ _("Grid"),              "grid" },
	{ _("Outline thick"),     "outline_thick" },
	{ _("Plain underline"),   "plain_underline" },
	{ _("Solid light"),       "solid_light" },
	{ _("Solid medium"),      "solid_medium" },
	{ _("Thick underline"),   "thick_underline" },
	{ _("Wavy fill"),         "wavy_fill" },
	{ _("Wavy underline"),    "wavy_underline" },
}

-- Default thickness (in pixels) for each fancy highlight style's
-- line/border/pattern stroke.
local FANCY_HIGHLIGHT_THICKNESS_DEFAULTS = {
	solid_medium    = 2,  -- unused (solid fill has no stroke), kept for menu symmetry
	solid_light     = 2,  -- unused (solid fill has no stroke), kept for menu symmetry
	dotted_fill     = 2,  -- diameter of each dot in the fill pattern
	diagonal        = 2,  -- thickness of each diagonal line (user-adjustable: thin<->thick)
	grid            = 2,  -- thickness of each grid line (user-adjustable: thin<->thick)
	outline_thick   = 3,  -- thickness of the outline border
	crosshatch      = 1,  -- thickness of each crosshatch line
	plain_underline  = 2,  -- thickness of the plain underline
	dash_underline   = 2,  -- thickness of each dash
	thick_underline  = 4,  -- thickness of the thick underline
	dotted_underline = 2,  -- diameter of each dot
	double_underline = 2,  -- thickness of each of the two underlines
	fine_underline   = 1,  -- thickness of the fine underline
	wavy_underline   = 2,  -- thickness of the wave line (bottom only)
	wavy_fill        = 1,  -- thickness of the wave lines (filled band)
}

-- Loads any previously saved thickness overrides, falling back to defaults
-- for anything not yet saved. Shared table, read by the drawer function
-- below and read/written by the Floating Dictionary menu.
local function loadFancyHighlightThickness()
	local saved = (G_reader_settings and G_reader_settings:readSetting(SETTING_FANCY_HIGHLIGHT_THICKNESS)) or {}
	local thickness = {}
	for style_id, default_value in pairs(FANCY_HIGHLIGHT_THICKNESS_DEFAULTS) do
		thickness[style_id] = saved[style_id] or default_value
	end
	return thickness
end

if not UIManager._floatingdictionary_fancy_highlight_thickness then
	UIManager._floatingdictionary_fancy_highlight_thickness = loadFancyHighlightThickness()
end
local LINE_THICKNESS = UIManager._floatingdictionary_fancy_highlight_thickness

local function saveFancyHighlightThickness(should_flush)
	if G_reader_settings then
		G_reader_settings:saveSetting(SETTING_FANCY_HIGHLIGHT_THICKNESS, LINE_THICKNESS)
		if should_flush and G_reader_settings.flush then
			G_reader_settings:flush()
		end
	end
end

-- Styles this plugin lets the user darken/lighten independently of
-- thickness (see lineColor in the drawer below, and the
-- getLineDarkness/setLineDarkness/showLineDarknessDialog methods further
-- down). This covers every style built out of strokes/dots -- the 7
-- underline variants plus the fill/hatch styles that are also drawn as
-- lines or dots (crosshatch, the diagonal hatch, dotted fill, the grid,
-- the thick outline, and the wavy fill band).
-- Deliberately excludes solid_medium/solid_light: those are drawn as a
-- dense/sparse horizontal-stripe fill (see paintBlend below), not a line or
-- dot pattern, so there's nothing here for "darkness" to mean beyond what
-- the stripe density already controls.
local LINE_STYLE_IDS = {
	plain_underline = true,
	dash_underline = true,
	thick_underline = true,
	dotted_underline = true,
	double_underline = true,
	fine_underline = true,
	wavy_underline = true,
	crosshatch = true,
	diagonal = true,
	dotted_fill = true,
	grid = true,
	outline_thick = true,
	wavy_fill = true,
}

local SOLID_FILL_STYLE_IDS = {
	solid_medium = true,
	solid_light = true,
}

local LINE_THICKNESS_MIN = 1
local LINE_THICKNESS_MAX = 20

-- Setting key kept unchanged from its original "underline_darkness" name so
-- values already saved by earlier versions of this plugin (when only the 7
-- underline styles had this control) keep loading correctly -- it's just a
-- table keyed by style_id, so adding new style_ids to LINE_STYLE_IDS above
-- extends it without touching what's already stored.
local SETTING_LINE_DARKNESS = "floatingdictionary_underline_darkness"

-- 1.0 (solid black) for every line style by default, matching how these
-- looked before this setting existed.
local LINE_DARKNESS_DEFAULT = 1.0
local LINE_DARKNESS_MIN = 0.0
local LINE_DARKNESS_MAX = 1.0
local LINE_DARKNESS_STEP = 0.1

-- Loads any previously saved darkness overrides, falling back to
-- LINE_DARKNESS_DEFAULT for anything not yet saved. Shared table, read by
-- the drawer function above (lineColor) and read/written by the Floating
-- Dictionary menu.
local function loadLineDarkness()
	local saved = (G_reader_settings and G_reader_settings:readSetting(SETTING_LINE_DARKNESS)) or {}
	local darkness = {}
	for style_id, _enabled in pairs(LINE_STYLE_IDS) do
		local value = saved[style_id]
		if type(value) ~= "number" then
			value = LINE_DARKNESS_DEFAULT
		end
		darkness[style_id] = math.max(LINE_DARKNESS_MIN, math.min(LINE_DARKNESS_MAX, value))
	end
	return darkness
end

if not UIManager._floatingdictionary_line_darkness then
	UIManager._floatingdictionary_line_darkness = loadLineDarkness()
end
local LINE_DARKNESS = UIManager._floatingdictionary_line_darkness

local function saveLineDarkness(should_flush)
	if G_reader_settings then
		G_reader_settings:saveSetting(SETTING_LINE_DARKNESS, LINE_DARKNESS)
		if should_flush and G_reader_settings.flush then
			G_reader_settings:flush()
		end
	end
end

-- ─────────────────────────────────────────────────────────────────
-- Shared shape renderer used both by ReaderView.drawHighlightRect
-- (book pages) and HighlightStylePicker (live tile/inspector preview)
-- so preview and rendered highlight always match 1:1.
-- ─────────────────────────────────────────────────────────────────
local SOLID_MEDIUM_GAP = 2
local SOLID_LIGHT_GAP = 4
local DOTTED_FILL_SPACING = 6
local DIAGONAL_SPACING = 7
local CROSSHATCH_SPACING = 7
local GRID_SPACING = 7
local DASH_UNDERLINE_SIZE = { dash = 8, gap = 4 }
local DOTTED_UNDERLINE_SIZE = { dot = 3, gap = 3 }
local DOUBLE_UNDERLINE_GAP = 3
local WAVY_SIZE = { w = 7, h = 4 }
local WAVY_PERIOD = WAVY_SIZE.w * 2
local WAVY_DY_LUT = {}
for i = 0, WAVY_PERIOD - 1 do
	WAVY_DY_LUT[i] = math.floor(math.sin(i / WAVY_SIZE.w * math.pi) * WAVY_SIZE.h + 0.5)
end
local WAVY_FILL_ROW_GAP = 4

local CUSTOM_DRAWERS = {
	solid_medium = true,
	solid_light = true,
	dotted_fill = true,
	diagonal = true,
	grid = true,
	outline_thick = true,
	crosshatch = true,
	plain_underline = true,
	dash_underline = true,
	thick_underline = true,
	dotted_underline = true,
	double_underline = true,
	fine_underline = true,
	wavy_underline = true,
	wavy_fill = true,
}

local LINE_COLOR_CACHE = {}
local PREVIEW_COLOR_CACHE = {}

local function paintColor(bb, is_color8, px, py, pw, ph, use_color)
	if is_color8 then
		bb:paintRect(px, py, pw, ph, use_color)
	else
		bb:paintRectRGB32(px, py, pw, ph, use_color)
	end
end

local function lineColor(is_color8, color, style_id, override_darkness)
	if not is_color8 then
		return color
	end
	if type(override_darkness) == "number" then
		local level = math.floor((1 - override_darkness) * 255 + 0.5)
		level = math.max(0, math.min(255, level))
		local cached = PREVIEW_COLOR_CACHE[level]
		if not cached then
			cached = Blitbuffer.Color8(level)
			PREVIEW_COLOR_CACHE[level] = cached
		end
		return cached
	end
	local darkness = LINE_DARKNESS[style_id]
	if type(darkness) ~= "number" then
		darkness = 1.0
	end
	local cached = LINE_COLOR_CACHE[style_id]
	if cached and cached.darkness == darkness then
		return cached.color
	end
	local level = math.floor((1 - darkness) * 255 + 0.5)
	level = math.max(0, math.min(255, level))
	local c = Blitbuffer.Color8(level)
	LINE_COLOR_CACHE[style_id] = { darkness = darkness, color = c }
	return c
end

local function paintBorder(bb, is_color8, bx, by, bw, bh, thick, use_color)
	if bb.paintBorder then
		bb:paintBorder(bx, by, bw, bh, thick, use_color)
	else
		paintColor(bb, is_color8, bx, by, bw, thick, use_color)                     -- top
		paintColor(bb, is_color8, bx, by + bh - thick, bw, thick, use_color)         -- bottom
		paintColor(bb, is_color8, bx, by, thick, bh, use_color)                      -- left
		paintColor(bb, is_color8, bx + bw - thick, by, thick, bh, use_color)         -- right
	end
end

local function paintBlend(bb, is_color8, color, px, py, pw, ph, stripe_gap)
	for row = 0, ph - 1, stripe_gap do
		paintColor(bb, is_color8, px, py + row, pw, 1, color)
	end
end

local function paintDiagonalHatch(bb, is_color8, x, y, w, h, spacing, thick, use_color)
	local half = math.floor(thick / 2)
	for offset = -h, w, spacing do
		for i = 0, h - 1 do
			local px = x + offset + i
			local py = y + h - 1 - i
			if px >= x and px < x + w then
				paintColor(bb, is_color8, px - half, py, thick, 1, use_color)
			end
		end
	end
end

local function paintGrid(bb, is_color8, x, y, w, h, spacing, thick, use_color)
	for gy = 0, h, spacing do
		paintColor(bb, is_color8, x, y + math.min(gy, h - thick), w, thick, use_color)
	end
	for gx = 0, w, spacing do
		paintColor(bb, is_color8, x + math.min(gx, w - thick), y, thick, h, use_color)
	end
end

local function paintDots(bb, is_color8, x, y, w, h, spacing, dot_size, use_color)
	local half_spacing = math.floor(spacing / 2)
	for gy = half_spacing, h, spacing do
		for gx = half_spacing, w, spacing do
			paintColor(bb, is_color8, x + gx, y + gy, dot_size, dot_size, use_color)
		end
	end
end

local function drawCustomShape(bb, is_color8, x, y, w, h, drawer, color, override_thickness, override_darkness)
	if not CUSTOM_DRAWERS[drawer] then
		return false
	end
	local thick = override_thickness
	if type(thick) ~= "number" then
		thick = LINE_THICKNESS[drawer]
	end

	if drawer == "solid_medium" then
		paintBlend(bb, is_color8, color, x, y, w, h, SOLID_MEDIUM_GAP)

	elseif drawer == "solid_light" then
		paintBlend(bb, is_color8, color, x, y, w, h, SOLID_LIGHT_GAP)

	elseif drawer == "dotted_fill" then
		paintDots(bb, is_color8, x, y, w, h, DOTTED_FILL_SPACING, thick, lineColor(is_color8, color, "dotted_fill", override_darkness))

	elseif drawer == "diagonal" then
		paintDiagonalHatch(bb, is_color8, x, y, w, h, DIAGONAL_SPACING, thick, lineColor(is_color8, color, "diagonal", override_darkness))

	elseif drawer == "grid" then
		paintGrid(bb, is_color8, x, y, w, h, GRID_SPACING, thick, lineColor(is_color8, color, "grid", override_darkness))

	elseif drawer == "outline_thick" then
		paintBorder(bb, is_color8, x, y, w, h, thick, lineColor(is_color8, color, "outline_thick", override_darkness))

	elseif drawer == "crosshatch" then
		local half = math.floor(thick / 2)
		local c_color = lineColor(is_color8, color, "crosshatch", override_darkness)
		paintDiagonalHatch(bb, is_color8, x, y, w, h, CROSSHATCH_SPACING, thick, c_color)
		-- Second pass, mirrored, to cross the first set of lines.
		for offset = -h, w, CROSSHATCH_SPACING do
			for i = 0, h - 1 do
				local px = x + offset + i
				local py = y + i
				if px >= x and px < x + w then
					paintColor(bb, is_color8, px - half, py, thick, 1, c_color)
				end
			end
		end

	elseif drawer == "plain_underline" then
		local u_color = lineColor(is_color8, color, "plain_underline", override_darkness)
		paintColor(bb, is_color8, x, y + h - thick, w, thick, u_color)

	elseif drawer == "dash_underline" then
		local u_color = lineColor(is_color8, color, "dash_underline", override_darkness)
		local dash_len, gap_len = DASH_UNDERLINE_SIZE.dash, DASH_UNDERLINE_SIZE.gap
		for i = 0, w, dash_len + gap_len do
			local dw = math.min(dash_len, w - i)
			if dw > 0 then
				paintColor(bb, is_color8, x + i, y + h - thick, dw, thick, u_color)
			end
		end

	elseif drawer == "thick_underline" then
		local u_color = lineColor(is_color8, color, "thick_underline", override_darkness)
		paintColor(bb, is_color8, x, y + h - thick, w, thick, u_color)

	elseif drawer == "dotted_underline" then
		local u_color = lineColor(is_color8, color, "dotted_underline", override_darkness)
		local dot_len, gap_len = DOTTED_UNDERLINE_SIZE.dot, DOTTED_UNDERLINE_SIZE.gap
		for i = 0, w, dot_len + gap_len do
			local dw = math.min(dot_len, w - i)
			if dw > 0 then
				paintColor(bb, is_color8, x + i, y + h - thick, dw, thick, u_color)
			end
		end

	elseif drawer == "double_underline" then
		local u_color = lineColor(is_color8, color, "double_underline", override_darkness)
		paintColor(bb, is_color8, x, y + h - thick, w, thick, u_color)
		paintColor(bb, is_color8, x, y + h - thick - DOUBLE_UNDERLINE_GAP - thick, w, thick, u_color)

	elseif drawer == "fine_underline" then
		local u_color = lineColor(is_color8, color, "fine_underline", override_darkness)
		paintColor(bb, is_color8, x, y + h - thick, w, thick, u_color)

	elseif drawer == "wavy_underline" then
		local u_color = lineColor(is_color8, color, "wavy_underline", override_darkness)
		local cy = y + h - 2
		for i = 0, w - 1 do
			local dy = WAVY_DY_LUT[i % WAVY_PERIOD]
			paintColor(bb, is_color8, x + i, cy + dy, 1, thick, u_color)
		end

	elseif drawer == "wavy_fill" then
		local wf_color = lineColor(is_color8, color, "wavy_fill", override_darkness)
		local wave_h = WAVY_SIZE.h
		local row = 0
		while row < h do
			local cy = y + row + wave_h
			for i = 0, w - 1 do
				local dy = WAVY_DY_LUT[i % WAVY_PERIOD]
				local py = cy + dy
				if py < y + h then
					paintColor(bb, is_color8, x + i, py, 1, thick, wf_color)
				end
			end
			row = row + wave_h * 2 + WAVY_FILL_ROW_GAP
		end
	end

	return true
end

if not UIManager._floatingdictionary_highlight_styles_patched then
	UIManager._floatingdictionary_highlight_styles_patched = true

	local ok_styles, err_styles = pcall(function()
		local ReaderView = require("apps/reader/modules/readerview")
		local ReaderHighlight = require("apps/reader/modules/readerhighlight")

		-- ── Register the new style names so they show up in the style picker ──
		local highlight_styles = ReaderHighlight.getHighlightStyles()

		for _, new_style in ipairs(FANCY_HIGHLIGHT_STYLE_LIST) do
			local already_added = false
			for _, style in ipairs(highlight_styles) do
				if style[2] == new_style[2] then
					already_added = true
					break
				end
			end
			if not already_added then
				table.insert(highlight_styles, new_style)
			end
		end

		-- ── Teach KOReader how to actually draw the new styles ─────────────
		local orig_drawHighlightRect = ReaderView.drawHighlightRect

		ReaderView.drawHighlightRect = function(self, bb, orig_x, orig_y, rect, drawer, color, draw_note_mark)
			if not CUSTOM_DRAWERS[drawer] then
				return orig_drawHighlightRect(self, bb, orig_x, orig_y, rect, drawer, color, draw_note_mark)
			end

			local x, y, w, h = rect.x, rect.y, rect.w, rect.h
			color = color or Blitbuffer.COLOR_BLACK
			local is_color8 = Blitbuffer.isColor8(color)
			drawCustomShape(bb, is_color8, x, y, w, h, drawer, color)

			-- Preserve the little note-mark indicator KOReader draws when a
			-- highlight has an attached note, so that still works normally.
			if self.highlight.note_mark ~= nil and draw_note_mark ~= nil then
				if self.highlight.note_mark == "underline" then
					paintColor(bb, is_color8, x, y + h - 1, w, Size.line.medium, color)
				end
			end
		end
	end)

	if not ok_styles then
		logger.warn("FloatingDictionary: fancy highlight styles failed to load:", err_styles)
	end
end

local M = {
	drawCustomShape = drawCustomShape,
	LINE_STYLE_IDS = LINE_STYLE_IDS,
	SOLID_FILL_STYLE_IDS = SOLID_FILL_STYLE_IDS,
	FANCY_HIGHLIGHT_STYLE_LIST = FANCY_HIGHLIGHT_STYLE_LIST,
	FANCY_HIGHLIGHT_THICKNESS_DEFAULTS = FANCY_HIGHLIGHT_THICKNESS_DEFAULTS,
	LINE_THICKNESS_MIN = LINE_THICKNESS_MIN,
	LINE_THICKNESS_MAX = LINE_THICKNESS_MAX,
	LINE_DARKNESS_MIN = LINE_DARKNESS_MIN,
	LINE_DARKNESS_MAX = LINE_DARKNESS_MAX,
	LINE_DARKNESS_STEP = LINE_DARKNESS_STEP,
}

function M.attach(FloatingDictionary)

local function getKoGettext()
	local ok_gt, gt = pcall(require, "gettext")
	if ok_gt and type(gt) == "function" then
		return gt
	end
	if ok_gt and type(gt) == "table" and type(gt.gettext) == "function" then
		return gt.gettext
	end
	return nil
end

local function matchesTextOrKo(text, msgid, ko_gt)
	if text == _(msgid) then
		return true
	end
	return ko_gt ~= nil and text == ko_gt(msgid)
end

local function startsWithPrefixOrKo(text, prefix, ko_gt)
	local p_local = _(prefix)
	if text:sub(1, #p_local) == p_local then
		return true
	end
	if ko_gt then
		local p_ko = ko_gt(prefix)
		if text:sub(1, #p_ko) == p_ko then
			return true
		end
	end
	return false
end

local function flushSettings()
	if G_reader_settings and G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

local function getItemText(item)
	if item.text then
		return item.text
	end
	if type(item.text_func) == "function" then
		local ok_text, text_result = pcall(item.text_func)
		if ok_text then
			return text_result
		end
	end
	return nil
end

-- Shared helper to filter and patch KOReader's native highlight submenu items
-- so they can be folded into Floating Dictionary -> Highlight styles.
local function processNativeHighlightSubItems(highlight_self, sub_items)
	if type(sub_items) ~= "table" then
		return {}
	end
	local ko_gt = getKoGettext()

	-- Fix a stock KOReader bug in "Apply current style and color
	-- to all highlights": setDirty alone does not invalidate crengine's
	-- highlight render cache, so fire "AnnotationsModified" after the
	-- user confirms the ConfirmBox, matching editHighlightStyle/Color.
	for _idx, item in ipairs(sub_items) do
		if item.text and matchesTextOrKo(item.text, "Apply current style and color to all highlights", ko_gt)
			and type(item.callback) == "function" and not item._floatingdictionary_refresh_patched then
			local original_callback = item.callback
			item._floatingdictionary_refresh_patched = true
			item.callback = function(...)
				local original_show = UIManager.show
				UIManager.show = function(ui_self, widget, ...)
					local ok_wrap, err_wrap = pcall(function()
						if widget and widget.ok_callback and type(widget.ok_callback) == "function"
							and not widget._floatingdictionary_refresh_patched then
							local original_ok_callback = widget.ok_callback
							widget._floatingdictionary_refresh_patched = true
							widget.ok_callback = function(...)
								original_ok_callback(...)
								local ok_refresh, err_refresh = pcall(function()
									if highlight_self.ui and highlight_self.ui.annotation and highlight_self.ui.annotation.annotations then
										for _, annotation in ipairs(highlight_self.ui.annotation.annotations) do
											if annotation.drawer then
												highlight_self.ui:handleEvent(Event:new("AnnotationsModified", { annotation }))
											end
										end
									end
								end)
								if not ok_refresh then
									logger.warn("FloatingDictionary: failed to refresh highlights after 'apply to all':", err_refresh)
								end
							end
						end
					end)
					if not ok_wrap then
						logger.warn("FloatingDictionary: failed to wrap 'apply to all' confirmation:", err_wrap)
					end
					return original_show(ui_self, widget, ...)
				end

				local ok_call, err_call = pcall(original_callback, ...)
				UIManager.show = original_show

				if not ok_call then
					logger.warn("FloatingDictionary: 'apply to all' callback failed:", err_call)
				end
			end
		end
	end

	-- Drop the trailing " ★" default-style marker from the style
	-- radio buttons' text_func so style names stay clean.
	for _idx, item in ipairs(sub_items) do
		if item.radio and type(item.text_func) == "function" and not item._floatingdictionary_star_stripped then
			local original_text_func = item.text_func
			item._floatingdictionary_star_stripped = true
			item.text_func = function()
				local text = original_text_func()
				text = text:gsub("%s*\xE2\x98\x85%s*$", "")
				return text
			end
		end
	end

	local HIDDEN_NATIVE_PREFIXES = {
		"Highlight color: ",
		"Gray highlight opacity: ",
		"Highlight line height: ",
		"Note marker: ",
	}
	local filtered_items = {}
	for _idx, item in ipairs(sub_items) do
		local item_text = getItemText(item)
		local hidden = false
		if item_text then
			for _, prefix in ipairs(HIDDEN_NATIVE_PREFIXES) do
				if startsWithPrefixOrKo(item_text, prefix, ko_gt) then
					hidden = true
					break
				end
			end
		end
		if not hidden then
			table.insert(filtered_items, item)
		end
	end

	-- Move "Apply current style and color to all highlights" to the front of
	-- the global items list, keeping every other item's relative order.
	local apply_index = nil
	for idx, item in ipairs(filtered_items) do
		if item.text and matchesTextOrKo(item.text, "Apply current style and color to all highlights", ko_gt) then
			apply_index = idx
			break
		end
	end
	if apply_index then
		local apply_item = table.remove(filtered_items, apply_index)
		apply_item.separator = true
		table.insert(filtered_items, 1, apply_item)
	end

	return filtered_items
end

local function getNativeHighlightSubItems(self)
	local highlight = self.ui and self.ui.highlight
	if not highlight then
		return nil
	end
	if not highlight._floatingdictionary_menu_patched then
		self:patchHighlightMenu()
	end
	if not highlight._floatingdictionary_native_sub_items
		and type(highlight._floatingdictionary_native_sub_items_func) ~= "function"
		and type(highlight.addToMainMenu) == "function" then
		local ok_capture, err_capture = pcall(highlight.addToMainMenu, highlight, {})
		if not ok_capture then
			logger.warn("FloatingDictionary: lazy highlight menu capture failed:", err_capture)
		end
	end
	if type(highlight._floatingdictionary_native_sub_items_func) == "function" then
		local ok_sub, raw_items = pcall(highlight._floatingdictionary_native_sub_items_func)
		if not ok_sub then
			logger.warn("FloatingDictionary: highlight sub_item_table_func failed:", raw_items)
		elseif type(raw_items) == "table" then
			local filtered = processNativeHighlightSubItems(highlight, raw_items)
			if #filtered > 0 then
				return filtered
			end
		end
	end
	if type(highlight._floatingdictionary_native_sub_items) == "table"
		and #highlight._floatingdictionary_native_sub_items > 0 then
		return highlight._floatingdictionary_native_sub_items
	end
	return nil
end

local function getRegisteredHighlightStyles()
	local ok_rh, ReaderHighlight = pcall(require, "apps/reader/modules/readerhighlight")
	if ok_rh and ReaderHighlight and type(ReaderHighlight.getHighlightStyles) == "function" then
		local ok_list, list = pcall(ReaderHighlight.getHighlightStyles)
		if ok_list and type(list) == "table" and #list > 0 then
			return list
		end
	end
	return FANCY_HIGHLIGHT_STYLE_LIST
end

local function splitNativeHighlightItems(native_items)
	local radios, globals = {}, {}
	if not native_items then
		return radios, globals
	end
	for _idx, item in ipairs(native_items) do
		if item.radio then
			table.insert(radios, item)
		else
			table.insert(globals, item)
		end
	end
	return radios, globals
end

local function buildStyleEntry(style_id, style_name, radio_item)
	return {
		id = style_id,
		name = style_name,
		adjustable = LINE_STYLE_IDS[style_id] == true,
		fixed_kind = SOLID_FILL_STYLE_IDS[style_id] and "solid" or "native",
		callback = radio_item and radio_item.callback or nil,
		hold_callback = radio_item and radio_item.hold_callback or nil,
		checked_func = radio_item and radio_item.checked_func or nil,
	}
end

-- Maps native radio items to style_ids positionally against
-- ReaderHighlight.getHighlightStyles() so switching plugin language live never
-- breaks style matching. Falls back to live name matching only if counts differ.
function FloatingDictionary:collectHighlightStyleEntries(native_items)
	if native_items == nil then
		native_items = getNativeHighlightSubItems(self)
	end
	local radios = splitNativeHighlightItems(native_items)
	local styles_list = getRegisteredHighlightStyles()
	local entries = {}

	if #radios > 0 then
		local by_position = (#radios == #styles_list)
		local name_to_id = nil
		if not by_position then
			name_to_id = {}
			for _idx, st in ipairs(styles_list) do
				name_to_id[st[1]] = st[2]
			end
			for _idx, st in ipairs(FANCY_HIGHLIGHT_STYLE_LIST) do
				name_to_id[st[1]] = st[2]
			end
		end
		for idx, item in ipairs(radios) do
			local item_text = getItemText(item)
			local style_id = by_position and styles_list[idx][2] or (item_text and name_to_id[item_text]) or nil
			local style_name = item_text or (by_position and styles_list[idx][1]) or tostring(style_id or "")
			if style_id then
				table.insert(entries, buildStyleEntry(style_id, style_name, item))
			end
		end
	else
		for _idx, st in ipairs(styles_list) do
			table.insert(entries, buildStyleEntry(st[2], st[1], nil))
		end
	end

	return entries
end

function FloatingDictionary:getCurrentHighlightStyleId()
	local highlight = self.ui and self.ui.highlight
	if highlight and highlight.view and highlight.view.highlight and highlight.view.highlight.saved_drawer then
		return highlight.view.highlight.saved_drawer
	end
	return self:getDefaultHighlightStyle()
end

function FloatingDictionary:getDefaultHighlightStyle()
	local saved = G_reader_settings and G_reader_settings:readSetting("highlight_drawing_style")
	if type(saved) == "string" and saved ~= "" then
		return saved
	end
	local highlight = self.ui and self.ui.highlight
	if highlight and highlight._fallback_drawer then
		return highlight._fallback_drawer
	end
	if highlight and highlight.view and highlight.view.highlight and highlight.view.highlight.saved_drawer then
		return highlight.view.highlight.saved_drawer
	end
	return "lighten"
end

function FloatingDictionary:setDefaultHighlightStyle(entry)
	if not entry or not entry.id then
		return
	end
	if type(entry.hold_callback) == "function" then
		entry.hold_callback({ updateItems = function() end })
	elseif G_reader_settings then
		G_reader_settings:saveSetting("highlight_drawing_style", entry.id)
	end
	flushSettings()
end

function FloatingDictionary:getCurrentHighlightStyleName()
	local current_id = self:getCurrentHighlightStyleId()
	local entries = self:collectHighlightStyleEntries()
	for _idx, entry in ipairs(entries) do
		if entry.id == current_id then
			return entry.name
		end
	end
	return entries[1] and entries[1].name or tostring(current_id or "")
end

-- Merged "Highlight styles" menu:
--   1. Highlight style: <active>  -> opens visual HighlightStylePicker modal
--   2. Global native items (Apply to all, PDF write-in, selection options...)
function FloatingDictionary:genMergedHighlightStylesMenu()
	local native_items = getNativeHighlightSubItems(self)
	local global_items = select(2, splitNativeHighlightItems(native_items))
	local items = {
		{
			text_func = function()
				return T(_("Highlight style: %1"), self:getCurrentHighlightStyleName())
			end,
			keep_menu_open = true,
			separator = #global_items > 0 or nil,
			callback = function(touchmenu_instance)
				self:showHighlightStylePicker(touchmenu_instance)
			end,
		},
	}

	if #global_items > 0 then
		global_items[#global_items].separator = nil
		for _idx, item in ipairs(global_items) do
			table.insert(items, item)
		end
	end

	return items
end

function FloatingDictionary:showHighlightStylePicker(touchmenu_instance)
	local HighlightStylePicker = requireLocal("modules/highlight_style_picker")
	local native_items = getNativeHighlightSubItems(self)
	local entries = self:collectHighlightStyleEntries(native_items)
	local highlight = self.ui and self.ui.highlight
	local current_id = self:getCurrentHighlightStyleId()
	local default_style = self:getDefaultHighlightStyle()

	local sample_color = nil
	if highlight and highlight.view and highlight.view.highlight and type(highlight.getHighlightColor) == "function" then
		local saved_color = highlight.view.highlight.saved_color
		if saved_color and saved_color ~= "gray" then
			local ok_c, resolved = pcall(highlight.getHighlightColor, highlight, saved_color, nil, true)
			if ok_c and resolved then
				sample_color = resolved
			end
		end
	end

	local border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil
	local border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil

	local picker = HighlightStylePicker:new({
		styles = entries,
		selected_id = current_id,
		default_style = default_style,
		thickness_map = LINE_THICKNESS,
		darkness_map = LINE_DARKNESS,
		thickness_min = LINE_THICKNESS_MIN,
		thickness_max = LINE_THICKNESS_MAX,
		darkness_min = LINE_DARKNESS_MIN,
		darkness_max = LINE_DARKNESS_MAX,
		draw_custom_shape = drawCustomShape,
		sample_color = sample_color,
		border_thickness = border_thickness,
		border_color = border_color,
		on_set_default = function(entry)
			self:setDefaultHighlightStyle(entry)
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end,
		on_open_thickness = function(entry, current_val, on_pick)
			self:showFancyHighlightThicknessDialog(entry.id, entry.name, nil, on_pick, current_val)
		end,
		on_open_darkness = function(entry, current_val, on_pick)
			self:showLineDarknessDialog(entry.id, entry.name, nil, on_pick, current_val)
		end,
		on_apply = function(entry, dirty_thickness, dirty_darkness)
			local thick_changed = false
			if type(dirty_thickness) == "table" then
				for style_id, val in pairs(dirty_thickness) do
					if LINE_STYLE_IDS[style_id] then
						LINE_THICKNESS[style_id] = math.floor(math.max(LINE_THICKNESS_MIN, math.min(LINE_THICKNESS_MAX, val)) + 0.5)
						thick_changed = true
					end
				end
				if thick_changed then
					saveFancyHighlightThickness(false)
				end
			end

			local dark_changed = false
			if type(dirty_darkness) == "table" then
				for style_id, val in pairs(dirty_darkness) do
					if LINE_STYLE_IDS[style_id] then
						LINE_DARKNESS[style_id] = math.max(LINE_DARKNESS_MIN, math.min(LINE_DARKNESS_MAX, val))
						dark_changed = true
					end
				end
				if dark_changed then
					saveLineDarkness(false)
				end
			end

			if thick_changed or dark_changed then
				flushSettings()
			end

			local style_changed = false
			if entry then
				style_changed = (entry.id ~= current_id)
				if type(entry.callback) == "function" then
					entry.callback()
				elseif highlight and highlight.view and highlight.view.highlight then
					highlight.view.highlight.saved_drawer = entry.id
					if type(highlight.setSelectionColor) == "function" then
						highlight:setSelectionColor()
					end
				end
			end

			if (thick_changed or dark_changed or style_changed) and highlight and highlight.dialog then
				UIManager:setDirty(highlight.dialog, "ui")
			end
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end,
	})
	UIManager:show(picker)
	return picker
end

function FloatingDictionary:getLineThickness(style_id)
	local value = LINE_THICKNESS[style_id]
	if type(value) ~= "number" then
		return FANCY_HIGHLIGHT_THICKNESS_DEFAULTS[style_id] or 2
	end
	return value
end

function FloatingDictionary:setLineThickness(style_id, thickness, should_flush)
	local clamped = math.floor(math.max(LINE_THICKNESS_MIN, math.min(LINE_THICKNESS_MAX, thickness or 2)) + 0.5)
	LINE_THICKNESS[style_id] = clamped
	saveFancyHighlightThickness(should_flush ~= false)
	return clamped
end

-- SpinWidget picker for one fancy style's line thickness (1-20 px),
-- matching appearance_settings.lua's border thickness picker (no keyboard).
function FloatingDictionary:showFancyHighlightThicknessDialog(style_id, style_name, touchmenu_instance, on_change, initial_value)
	local start_val = type(initial_value) == "number" and initial_value or self:getLineThickness(style_id)
	UIManager:show(SpinWidget:new{
		title_text = T(_("%1 thickness"), style_name),
		info_text = T(
			_("Line thickness in pixels (%1-%2)."),
			LINE_THICKNESS_MIN, LINE_THICKNESS_MAX
		),
		value = start_val,
		value_min = LINE_THICKNESS_MIN,
		value_max = LINE_THICKNESS_MAX,
		value_step = 1,
		value_hold_step = 2,
		ok_text = _("Set"),
		callback = function(spin)
			if type(on_change) == "function" then
				on_change(spin.value)
				return
			end
			self:setLineThickness(style_id, spin.value, true)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

-- Per-style line darkness (0.0-1.0), independent of thickness -- covers
-- every LINE_STYLE_IDS style.
function FloatingDictionary:getLineDarkness(style_id)
	local value = LINE_DARKNESS[style_id]
	if type(value) ~= "number" then
		return LINE_DARKNESS_DEFAULT
	end
	return value
end

function FloatingDictionary:setLineDarkness(style_id, darkness, should_flush)
	darkness = math.max(LINE_DARKNESS_MIN, math.min(LINE_DARKNESS_MAX, darkness or LINE_DARKNESS_DEFAULT))
	LINE_DARKNESS[style_id] = darkness
	saveLineDarkness(should_flush ~= false)
	return darkness
end

-- Picker for one line style's darkness (0.0-1.0, one decimal place).
function FloatingDictionary:showLineDarknessDialog(style_id, style_name, touchmenu_instance, on_change, initial_value)
	local start_val = type(initial_value) == "number" and initial_value or self:getLineDarkness(style_id)
	UIManager:show(SpinWidget:new{
		title_text = T(_("%1 darkness"), style_name),
		info_text = _("How dark or light this style's lines/dots are, from 0 (very light) to 1 (solid dark)."),
		value = start_val,
		value_min = LINE_DARKNESS_MIN,
		value_max = LINE_DARKNESS_MAX,
		value_step = LINE_DARKNESS_STEP,
		value_hold_step = LINE_DARKNESS_STEP * 2,
		precision = "%.1f",
		ok_text = _("Set"),
		callback = function(spin)
			if type(on_change) == "function" then
				on_change(spin.value)
				return
			end
			self:setLineDarkness(style_id, spin.value, true)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

-- Highlight menu absorption --------------------------------------------------
-- KOReader's own ReaderHighlight module normally adds a top-level
-- "Highlights" entry to the settings menu (style picker, color, gray
-- opacity, line height, note marker, "apply to all", PDF write-in toggle).
-- This wraps ReaderHighlight:addToMainMenu so that, right after it builds
-- that entry as usual (nothing about how it's built changes), this plugin:
--   1. Captures its sub_item_table so Floating Dictionary's own
--      "Highlight styles" entry (see genMergedHighlightStylesMenu) can show
--      the exact same items, with the exact same callbacks -- no
--      duplication, no reimplementation, no behavior change.
--   2. Removes the top-level menu_items.highlight_options entry so
--      "Highlights" no longer appears as its own independent menu.
-- Wrapping (rather than editing readerhighlight.lua directly) means this
-- keeps working across KOReader updates to that file, and wrapping happens
-- once per ReaderHighlight instance via an idempotency guard, so re-opening
-- the menu repeatedly or switching documents is safe.
function FloatingDictionary:patchHighlightMenu()
	local highlight = self.ui and self.ui.highlight

	if not highlight then
		logger.warn("FloatingDictionary: ReaderHighlight not available.")
		return
	end

	if highlight._floatingdictionary_menu_patched then
		return
	end
	highlight._floatingdictionary_menu_patched = true

	local original_addToMainMenu = highlight.addToMainMenu

	highlight.addToMainMenu = function(highlight_self, menu_items)
		-- Let ReaderHighlight build menu_items.highlight_options exactly as
		-- it always has -- same items, same callbacks, same behavior.
		original_addToMainMenu(highlight_self, menu_items)

		local ok, err = pcall(function()
			local opts = menu_items.highlight_options
			if not opts then
				return
			end

			local captured = false
			if type(opts.sub_item_table) == "table" then
				-- Re-captured every time this runs, so it always reflects
				-- current native items (e.g. the PDF write-in toggle,
				-- which only appears for is_pdf documents).
				local filtered = processNativeHighlightSubItems(highlight_self, opts.sub_item_table)
				if #filtered > 0 then
					highlight_self._floatingdictionary_native_sub_items = filtered
					highlight_self._floatingdictionary_native_sub_items_func = nil
					captured = true
				end
			elseif type(opts.sub_item_table_func) == "function" then
				highlight_self._floatingdictionary_native_sub_items = nil
				highlight_self._floatingdictionary_native_sub_items_func = opts.sub_item_table_func
				captured = true
			end

			-- Hide the independent top-level entry only when items were
			-- actually captured so it lives inside Floating Dictionary ->
			-- Highlight styles without risking a dead/missing menu.
			if captured then
				menu_items.highlight_options = nil
			end
		end)
		if not ok then
			logger.warn("FloatingDictionary: failed to fold Highlights menu into Floating Dictionary:", err)
		end
	end
end

end

return M
