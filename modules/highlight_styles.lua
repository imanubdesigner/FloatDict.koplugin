local Blitbuffer = require("ffi/blitbuffer")
local Event = require("ui/event")
local InputDialog = require("ui/widget/inputdialog")
local Notification = require("ui/widget/notification")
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

local function saveFancyHighlightThickness()
	if G_reader_settings then
		G_reader_settings:saveSetting(SETTING_FANCY_HIGHLIGHT_THICKNESS, LINE_THICKNESS)
	end
end

-- Styles this plugin lets the user darken/lighten independently of
-- thickness (see lineColor in the drawer below, and the
-- getLineDarkness/setLineDarkness/showLineDarknessDialog methods further
-- down). This covers every style built out of strokes/dots -- the 7
-- underline variants plus the fill/hatch styles that are also drawn as
-- lines or dots (crosshatch, the diagonal hatch, dotted fill, the grid,
-- the thick outline, and the wavy fill band). Kept as its own explicit set
-- (rather than inferring "is this a line style" from the style_id name) so
-- it's obvious at a glance exactly which styles get the combined
-- Thickness+Darkness submenu in genMergedHighlightStylesMenu.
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

-- Reverse lookup (display name -> style id) for the LINE_STYLE_IDS styles,
-- used by genMergedHighlightStylesMenu to recognize which rows in
-- KOReader's own native style picker (captured as native_highlight_sub_items
-- -- see patchHighlightMenu) are one of ours, so it can fold that row's
-- "select this style" action together with its Thickness/Darkness controls
-- into a single per-style submenu instead of listing the same style twice.
local LINE_STYLE_NAME_TO_ID = {}
for _, style in ipairs(FANCY_HIGHLIGHT_STYLE_LIST) do
	if LINE_STYLE_IDS[style[2]] then
		LINE_STYLE_NAME_TO_ID[style[1]] = style[2]
	end
end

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

local function saveLineDarkness()
	if G_reader_settings then
		G_reader_settings:saveSetting(SETTING_LINE_DARKNESS, LINE_DARKNESS)
	end
end

if not UIManager._floatingdictionary_highlight_styles_patched then
	UIManager._floatingdictionary_highlight_styles_patched = true

	local ok_styles, err_styles = pcall(function()
		local ReaderView = require("apps/reader/modules/readerview")
		local ReaderHighlight = require("apps/reader/modules/readerhighlight")

		-- ─────────────────────────────────────────────────────────────────
		-- ⚙️  SETTINGS -- line thickness is now configurable from the
		-- Floating Dictionary menu (see LINE_THICKNESS above). The other
		-- shape parameters below are still fixed constants, unchanged from
		-- the original standalone patch.
		-- ─────────────────────────────────────────────────────────────────

		-- Stripe gap (pixels) used by the three solid-fill styles: smaller
		-- gap = denser strokes = visually darker fill.
		local SOLID_MEDIUM_GAP = 2
		local SOLID_LIGHT_GAP  = 4

		-- Spacing (pixels between dot centers) for "Dotted" fill.
		local DOTTED_FILL_SPACING = 6

		-- Spacing (pixels between line centers, measured perpendicular to
		-- the line) for the diagonal-hatch style and the crosshatch.
		local DIAGONAL_SPACING  = 7
		local CROSSHATCH_SPACING = 7

		-- Spacing (pixels between grid lines) for the grid style.
		local GRID_SPACING = 7

		-- Length of each dash / gap for "Dash underline", in pixels
		local DASH_UNDERLINE_SIZE = { dash = 8, gap = 4 }

		-- Length of each dot / gap for "Dotted underline", in pixels
		local DOTTED_UNDERLINE_SIZE = { dot = 3, gap = 3 }

		-- Vertical gap (pixels) between the two lines of "Double underline"
		local DOUBLE_UNDERLINE_GAP = 3

		-- Size of one wave cycle for "Wavy underline"/"Wavy fill", in
		-- pixels (width, height)
		local WAVY_SIZE = { w = 7, h = 4 }
		-- Vertical gap between wave cycles when filling a band (Wavy fill)
		local WAVY_FILL_ROW_GAP = 4
		-- ─────────────────────────────────────────────────────────────────

		-- ── Register the new style names so they show up in the style picker ──
		-- Uses the same FANCY_HIGHLIGHT_STYLE_LIST table defined at module
		-- level above (also used by the Floating Dictionary settings menu),
		-- so the two stay in sync automatically instead of listing the 7
		-- styles twice.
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

		local custom_drawers = {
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

		ReaderView.drawHighlightRect = function(self, bb, orig_x, orig_y, rect, drawer, color, draw_note_mark)
			if not custom_drawers[drawer] then
				-- Not one of ours: fall back to KOReader's normal drawing
				-- (this covers Shade, Invert, Underline, and anything else,
				-- including any drawer this plugin doesn't know about).
				return orig_drawHighlightRect(self, bb, orig_x, orig_y, rect, drawer, color, draw_note_mark)
			end

			local x, y, w, h = rect.x, rect.y, rect.w, rect.h
			color = color or Blitbuffer.COLOR_BLACK
			local is_color8 = Blitbuffer.isColor8(color)

			-- Paints with an explicit color instead of the closured "color"
			-- above; paint() below is just this with "color" as the
			-- default, kept so every solid-fill style's call sites don't
			-- need to change. Used directly by the LINE_STYLE_IDS styles so
			-- each one can be painted in its own user-configured darkness
			-- (see lineColor below) without touching the highlight's own
			-- assigned color for anything else (the solid fills, the note
			-- mark indicator, ...).
			local function paintColor(px, py, pw, ph, use_color)
				if is_color8 then
					bb:paintRect(px, py, pw, ph, use_color)
				else
					bb:paintRectRGB32(px, py, pw, ph, use_color)
				end
			end

			local function paint(px, py, pw, ph)
				paintColor(px, py, pw, ph, color)
			end

			-- Maps a style's user-configured 0.0-1.0 darkness (see
			-- LINE_DARKNESS / getLineDarkness/setLineDarkness further down)
			-- to an actual paint color for that line/dot style: 1.0 ->
			-- solid black, 0.0 -> white/invisible, same formula as
			-- getPopupBorderColor uses for the popup border darkness
			-- setting. Grayscale (Color8) screens only -- the vast majority
			-- of e-ink devices -- since blending would need a different,
			-- color-specific formula on RGB32 screens; there, the
			-- highlight's own assigned color is used unmodified so color
			-- highlighting keeps working exactly as before.
			local function lineColor(style_id)
				if not is_color8 then
					return color
				end
				local darkness = LINE_DARKNESS[style_id]
				if type(darkness) ~= "number" then
					darkness = 1.0
				end
				local level = math.floor((1 - darkness) * 255 + 0.5)
				level = math.max(0, math.min(255, level))
				return Blitbuffer.Color8(level)
			end

			-- Outline-drawing helper for Rectangle: draws a border "thick"
			-- pixels wide using the same paintColor() used everywhere else,
			-- so it works on both color8 and RGB32 buffers. use_color
			-- defaults to the highlight's own color, but callers pass a
			-- lineColor() result to make the border darkness-adjustable.
			local function paintBorder(bx, by, bw, bh, thick, use_color)
				use_color = use_color or color
				if bb.paintBorder then
					bb:paintBorder(bx, by, bw, bh, thick, use_color)
				else
					paintColor(bx, by, bw, thick, use_color)                     -- top
					paintColor(bx, by + bh - thick, bw, thick, use_color)         -- bottom
					paintColor(bx, by, thick, bh, use_color)                      -- left
					paintColor(bx + bw - thick, by, thick, bh, use_color)         -- right
				end
			end

			-- Fills (px,py,pw,ph) with "color" so the covered text stays
			-- legible, used by the three solid-fill styles. KOReader's
			-- Blitbuffer has no blendRect/opacity-aware paintRect (calling
			-- those crashes the native reader instead of raising a Lua
			-- error), so instead of faking translucency we vary how dense
			-- the paint is: darker styles use closer-packed horizontal
			-- strokes, lighter styles use sparser ones. Same paint()/color
			-- path as every other style here, just a different density.
			local function paintBlend(px, py, pw, ph, stripe_gap)
				for row = 0, ph - 1, stripe_gap do
					paint(px, py + row, pw, 1)
				end
			end

			-- Draws a full diagonal hatch (single direction, bottom-left to
			-- top-right) across the whole highlight rect. "spacing" is the
			-- perpendicular distance between line centers; "thick" is line
			-- thickness. Lines are drawn as 1px-wide diagonal steps, offset
			-- across the box width, so it works identically on color8 and
			-- RGB32 buffers without needing a native line primitive.
			-- use_color defaults to the highlight's own color; callers pass
			-- a lineColor() result to make the hatch darkness-adjustable.
			local function paintDiagonalHatch(spacing, thick, use_color)
				use_color = use_color or color
				local half = math.floor(thick / 2)
				for offset = -h, w, spacing do
					for i = 0, h - 1 do
						local px = x + offset + i
						local py = y + h - 1 - i
						if px >= x and px < x + w then
							paintColor(px - half, py, thick, 1, use_color)
						end
					end
				end
			end

			-- Draws an evenly-spaced grid (horizontal + vertical lines)
			-- across the whole highlight rect. use_color as above.
			local function paintGrid(spacing, thick, use_color)
				use_color = use_color or color
				for gy = 0, h, spacing do
					paintColor(x, y + math.min(gy, h - thick), w, thick, use_color)
				end
				for gx = 0, w, spacing do
					paintColor(x + math.min(gx, w - thick), y, thick, h, use_color)
				end
			end

			-- Draws an evenly-spaced field of small square dots across the
			-- whole highlight rect. use_color as above.
			local function paintDots(spacing, dot_size, use_color)
				use_color = use_color or color
				for gy = math.floor(spacing / 2), h, spacing do
					for gx = math.floor(spacing / 2), w, spacing do
						paintColor(x + gx, y + gy, dot_size, dot_size, use_color)
					end
				end
			end

			if drawer == "solid_medium" then
				paintBlend(x, y, w, h, SOLID_MEDIUM_GAP)

			elseif drawer == "solid_light" then
				paintBlend(x, y, w, h, SOLID_LIGHT_GAP)

			elseif drawer == "dotted_fill" then
				local thick = LINE_THICKNESS.dotted_fill
				paintDots(DOTTED_FILL_SPACING, thick, lineColor("dotted_fill"))

			elseif drawer == "diagonal" then
				local thick = LINE_THICKNESS.diagonal
				paintDiagonalHatch(DIAGONAL_SPACING, thick, lineColor("diagonal"))

			elseif drawer == "grid" then
				local thick = LINE_THICKNESS.grid
				paintGrid(GRID_SPACING, thick, lineColor("grid"))

			elseif drawer == "outline_thick" then
				local thick = LINE_THICKNESS.outline_thick
				paintBorder(x, y, w, h, thick, lineColor("outline_thick"))

			elseif drawer == "crosshatch" then
				local thick = LINE_THICKNESS.crosshatch
				local c_color = lineColor("crosshatch")
				paintDiagonalHatch(CROSSHATCH_SPACING, thick, c_color)
				-- Second pass, mirrored, to cross the first set of lines.
				for offset = -h, w, CROSSHATCH_SPACING do
					for i = 0, h - 1 do
						local px = x + offset + i
						local py = y + i
						if px >= x and px < x + w then
							local half = math.floor(thick / 2)
							paintColor(px - half, py, thick, 1, c_color)
						end
					end
				end

			elseif drawer == "plain_underline" then
				local thick = LINE_THICKNESS.plain_underline
				local u_color = lineColor("plain_underline")
				paintColor(x, y + h - thick, w, thick, u_color)

			elseif drawer == "dash_underline" then
				local thick = LINE_THICKNESS.dash_underline
				local u_color = lineColor("dash_underline")
				local dash_len, gap_len = DASH_UNDERLINE_SIZE.dash, DASH_UNDERLINE_SIZE.gap
				for i = 0, w, dash_len + gap_len do
					local dw = math.min(dash_len, w - i)
					if dw > 0 then
						paintColor(x + i, y + h - thick, dw, thick, u_color)
					end
				end

			elseif drawer == "thick_underline" then
				local thick = LINE_THICKNESS.thick_underline
				local u_color = lineColor("thick_underline")
				paintColor(x, y + h - thick, w, thick, u_color)

			elseif drawer == "dotted_underline" then
				local thick = LINE_THICKNESS.dotted_underline
				local u_color = lineColor("dotted_underline")
				local dot_len, gap_len = DOTTED_UNDERLINE_SIZE.dot, DOTTED_UNDERLINE_SIZE.gap
				for i = 0, w, dot_len + gap_len do
					local dw = math.min(dot_len, w - i)
					if dw > 0 then
						paintColor(x + i, y + h - thick, dw, thick, u_color)
					end
				end

			elseif drawer == "double_underline" then
				local thick = LINE_THICKNESS.double_underline
				local u_color = lineColor("double_underline")
				-- Bottom line flush with the text baseline, same as the
				-- other underline styles; the second line sits directly
				-- above it, separated by a small fixed gap.
				paintColor(x, y + h - thick, w, thick, u_color)
				paintColor(x, y + h - thick - DOUBLE_UNDERLINE_GAP - thick, w, thick, u_color)

			elseif drawer == "fine_underline" then
				local thick = LINE_THICKNESS.fine_underline
				local u_color = lineColor("fine_underline")
				paintColor(x, y + h - thick, w, thick, u_color)

			elseif drawer == "wavy_underline" then
				local thick = LINE_THICKNESS.wavy_underline
				local u_color = lineColor("wavy_underline")
				local wave_w, wave_h = WAVY_SIZE.w, WAVY_SIZE.h
				local cy = y + h - 2
				for i = 0, w - 1 do
					local dy = math.floor(math.sin(i / wave_w * math.pi) * wave_h + 0.5)
					paintColor(x + i, cy + dy, 1, thick, u_color)
				end

			elseif drawer == "wavy_fill" then
				local thick = LINE_THICKNESS.wavy_fill
				local wf_color = lineColor("wavy_fill")
				local wave_w, wave_h = WAVY_SIZE.w, WAVY_SIZE.h
				local row = 0
				while row < h do
					local cy = y + row + wave_h
					for i = 0, w - 1 do
						local dy = math.floor(math.sin(i / wave_w * math.pi) * wave_h + 0.5)
						local py = cy + dy
						if py < y + h then
							paintColor(x + i, py, 1, thick, wf_color)
						end
					end
					row = row + wave_h * 2 + WAVY_FILL_ROW_GAP
				end
			end

			-- Preserve the little note-mark indicator KOReader draws when a
			-- highlight has an attached note, so that still works normally.
			if self.highlight.note_mark ~= nil and draw_note_mark ~= nil then
				if self.highlight.note_mark == "underline" then
					paint(x, y + h - 1, w, Size.line.medium)
				end
			end
		end
	end)

	if not ok_styles then
		logger.warn("FloatingDictionary: fancy highlight styles failed to load:", err_styles)
	end
end

local M = {}

function M.attach(FloatingDictionary)

-- Fancy highlight styles menu ----------------------------------------------
-- Lists any fill/hatch style this plugin registers that ISN'T in
-- LINE_STYLE_IDS, letting the user adjust its line thickness. In practice
-- that's only solid_medium and solid_light now: every other fancy style
-- (all 7 underlines plus crosshatch, both diagonal hatches, dotted fill,
-- both grids, the thick outline, and the wavy fill) is a line/dot pattern
-- and gets its Thickness+Darkness controls folded directly into its row in
-- the native style picker instead (see genMergedHighlightStylesMenu), so a
-- style never has to be found in two different places in the menu. The two
-- solid fills stay here with nothing to show, since their look is
-- controlled by stripe density (SOLID_MEDIUM_GAP/SOLID_LIGHT_GAP in the
-- drawer above), not a line thickness or darkness.
-- This is purely a settings UI on top of the LINE_THICKNESS table defined
-- earlier in this file (used by the embedded fancy-highlight drawer); it
-- does not add, remove, or rename any style, and does not touch how styles
-- are picked when creating a highlight -- that picker is still KOReader's
-- own, listing these styles alongside the stock Shade/Invert/Underline ones
-- exactly as before.
local THICKNESS_MENU_EXCLUDED = {
	solid_medium = true,
	solid_light = true,
}

function FloatingDictionary:genFancyHighlightStylesMenu()
	local items = {}
	for _idx, style in ipairs(FANCY_HIGHLIGHT_STYLE_LIST) do
		local style_name, style_id = style[1], style[2]
		if not LINE_STYLE_IDS[style_id] and not THICKNESS_MENU_EXCLUDED[style_id] then
			table.insert(items, {
				text_func = function()
					return T(_("%1 (thickness: %2)"), style_name, LINE_THICKNESS[style_id])
				end,
				keep_menu_open = true,
				callback = function(touchmenu_instance)
					self:showFancyHighlightThicknessDialog(style_id, style_name, touchmenu_instance)
				end,
			})
		end
	end
	return items
end

-- Merged "Highlight styles" menu ---------------------------------------------
-- What actually appears under Floating Dictionary -> Highlight styles: every
-- item from KOReader's own native "Highlights" menu (captured by
-- patchHighlightMenu -- style radio buttons, "Apply to all", PDF write-in
-- toggle), in the same order, with the same checked/radio state and the
-- same callbacks -- except that any row for one of this plugin's line/dot
-- styles (LINE_STYLE_IDS -- the 7 underlines plus crosshatch, both
-- diagonal hatches, dotted fill, both grids, the thick outline, and the
-- wavy fill) is folded into a submenu right there, so picking that style
-- AND adjusting it live in exactly one place instead of two: tapping "Fine
-- underline" or "Grid" (say) opens
--   - Use this style   (the exact same select/radio action the flat row
--                        used to be -- picking a different style here
--                        behaves exactly like the old flat radio group)
--   - Darkness: X %
--   - Thickness: N px
-- and nothing else. Every other native row (native KOReader styles like
-- Lighten/Invert/Underline/Strikeout, "Apply to all", PDF write-in) is
-- left completely untouched. The two solid-fill styles (which have no line
-- or dot to adjust) still get their own flat row afterwards, via
-- genFancyHighlightStylesMenu, same as before.
-- If the native items haven't been captured yet (e.g. this submenu is
-- opened before any menu has triggered ReaderHighlight:addToMainMenu at
-- least once), only the fancy-style thickness controls are shown; opening
-- the settings menu again after that will include the native items too.
-- Shared helper to filter and patch KOReader's native highlight submenu items
-- so they can be folded into Floating Dictionary -> Highlight styles.
local function processNativeHighlightSubItems(highlight_self, sub_items)
	if type(sub_items) ~= "table" then
		return {}
	end

	-- Fix a stock KOReader bug in "Apply current style and color
	-- to all highlights": unlike the per-item style/color editor
	-- (ReaderHighlight:editHighlightStyle / editHighlightColor,
	-- which both fire an "AnnotationsModified" event after
	-- changing an item), the "apply to all" callback only calls
	-- UIManager:setDirty(self.dialog, "ui") after updating every
	-- annotation's drawer/color. setDirty alone does not
	-- invalidate crengine's own highlight render cache, so nothing
	-- visibly changes -- not even after turning pages -- even
	-- though the underlying annotation data was updated
	-- correctly. Wrapping this one item's callback (found by its
	-- known text, since it isn't its own named function) to also
	-- fire "AnnotationsModified" for every touched annotation,
	-- exactly like the individual editors do, is the minimal fix:
	-- it does not touch how the confirmation dialog or the
	-- counting/notification logic work, only adds the missing
	-- refresh step after they run.
	for _idx, item in ipairs(sub_items) do
		if item.text == _("Apply current style and color to all highlights")
			and type(item.callback) == "function" and not item._floatingdictionary_refresh_patched then
			local original_callback = item.callback
			item._floatingdictionary_refresh_patched = true
			item.callback = function(...)
				-- The original callback shows a ConfirmBox and
				-- only updates annotations inside *its*
				-- ok_callback, once the user actually confirms.
				-- To fire the refresh at the right time (after
				-- confirmation, not right after the dialog is
				-- merely shown), this temporarily wraps
				-- UIManager:show for the duration of the
				-- original callback: if the widget it's asked to
				-- show is a ConfirmBox with an ok_callback (which
				-- is exactly what the original callback creates),
				-- that ok_callback is wrapped to run the refresh
				-- afterwards. Any other widget shown during this
				-- window (there shouldn't be any) passes through
				-- untouched.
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
	-- radio buttons' text_func (e.g. "Lighten ★" -> "Lighten"),
	-- leaving the plain style name with no extra decoration.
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

	-- Remove the items this plugin's simplified menu no longer
	-- needs: Highlight colour, Gray highlight opacity, Highlight
	-- line height, and Note marker. Matched by their known
	-- text/text_func output so this keeps working even if
	-- ReaderHighlight reorders its own sub_item_table, and
	-- doesn't touch anything else (style radios, "Apply to all",
	-- PDF write-in) since those are left in place untouched.
	local HIDDEN_NATIVE_PREFIXES = {
		_("Highlight color: "), -- KOReader menu text (US spelling)
		_("Gray highlight opacity: "),
		_("Highlight line height: "),
		_("Note marker: "),
	}
	local filtered_items = {}
	for _idx, item in ipairs(sub_items) do
		local item_text = item.text
		if not item_text and type(item.text_func) == "function" then
			local ok_text, text_result = pcall(item.text_func)
			if ok_text then
				item_text = text_result
			end
		end
		local hidden = false
		if item_text then
			for _, prefix in ipairs(HIDDEN_NATIVE_PREFIXES) do
				if item_text:sub(1, #prefix) == prefix then
					hidden = true
					break
				end
			end
		end
		if not hidden then
			table.insert(filtered_items, item)
		end
	end

	-- Move "Apply current style and color to all highlights" to
	-- the very front of the menu, ahead of the style radios and
	-- everything else, per the requested menu ordering. Every
	-- other item keeps its existing relative order.
	local apply_index = nil
	for idx, item in ipairs(filtered_items) do
		if item.text == _("Apply current style and color to all highlights") then
			apply_index = idx
			break
		end
	end
	if apply_index then
		local apply_item = table.remove(filtered_items, apply_index)
		apply_item.separator = true
		table.insert(filtered_items, 1, apply_item)
	end

	-- Clear any leftover separator on what is now the last item
	-- (it may have been "Apply to all"'s old neighbour) so the
	-- menu doesn't end with a stray divider line, then restore
	-- the separator that used to follow the style radio group.
	for idx, item in ipairs(filtered_items) do
		if item.radio and (not filtered_items[idx + 1] or not filtered_items[idx + 1].radio) then
			item.separator = true
		end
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

function FloatingDictionary:genMergedHighlightStylesMenu()
	local items = {}
	local native_items = getNativeHighlightSubItems(self)

	if native_items then
		for _idx, item in ipairs(native_items) do
			local style_id = nil
			local item_text = nil
			if item.radio then
				item_text = item.text
				if not item_text and type(item.text_func) == "function" then
					local ok_text, text_result = pcall(item.text_func)
					if ok_text then
						item_text = text_result
					end
				end
				if item_text then
					style_id = LINE_STYLE_NAME_TO_ID[item_text]
				end
			end

			if style_id then
				local style_name = item_text
				local select_item = item
				table.insert(items, {
					text_func = function()
						local is_selected = false
						if type(select_item.checked_func) == "function" then
							local ok_checked, result = pcall(select_item.checked_func)
							is_selected = ok_checked and result or false
						end
						if is_selected then
							return style_name .. " ★"
						end
						return style_name
					end,
					sub_item_table_func = function()
						return {
							{
								text = _("Use this style"),
								radio = true,
								checked_func = select_item.checked_func,
								callback = select_item.callback,
							},
							{
								text_func = function()
									local percent = math.floor(self:getLineDarkness(style_id) * 100 + 0.5)
									return T(_("Darkness: %1 %"), percent)
								end,
								keep_menu_open = true,
								callback = function(touchmenu_instance)
									self:showLineDarknessDialog(style_id, style_name, touchmenu_instance)
								end,
							},
							{
								text_func = function()
									return T(_("Thickness: %1 px"), LINE_THICKNESS[style_id])
								end,
								keep_menu_open = true,
								callback = function(touchmenu_instance)
									self:showFancyHighlightThicknessDialog(style_id, style_name, touchmenu_instance)
								end,
							},
						}
					end,
				})
			else
				table.insert(items, item)
			end
		end
	end

	local fancy_items = self:genFancyHighlightStylesMenu()
	if #items > 0 and #fancy_items > 0 then
		items[#items].separator = true
	end
	for _idx, item in ipairs(fancy_items) do
		table.insert(items, item)
	end

	if #items == 0 then
		table.insert(items, {
			text = _("No highlight styles available"),
			enabled = false,
		})
	end

	return items
end
-- picking the line thickness, in pixels, of a single fancy highlight style.
function FloatingDictionary:showFancyHighlightThicknessDialog(style_id, style_name, touchmenu_instance)
	local min_thickness, max_thickness = 1, 20
	local current_thickness = LINE_THICKNESS[style_id]

	local dialog
	dialog = InputDialog:new{
		title = T(_("%1 thickness"), style_name),
		description = T(
			_("Line thickness in pixels (%1-%2)."),
			min_thickness, max_thickness
		),
		input = tostring(current_thickness),
		input_type = "number",
		input_hint = T(_("%1 - %2"), min_thickness, max_thickness),
		buttons = {
			{
				{
					text = _("Cancel"),
					id = "close",
					callback = function()
						UIManager:close(dialog)
					end,
				},
				{
					text = _("Save"),
					is_enter_default = true,
					callback = function()
						local input_text = dialog:getInputText()
						local value = input_text and tonumber(input_text)
						if not value then
							UIManager:show(Notification:new{
								text = _("Please enter a valid number."),
							})
							return
						end
						local clamped = math.floor(math.max(min_thickness, math.min(max_thickness, value)) + 0.5)
						LINE_THICKNESS[style_id] = clamped
						saveFancyHighlightThickness()
						UIManager:close(dialog)
						if touchmenu_instance then
							touchmenu_instance:updateItems()
						end
					end,
				},
			},
		},
	}
	UIManager:show(dialog)
	dialog:onShowKeyboard()
end

-- Per-style line darkness (0.0-1.0), independent of thickness -- covers
-- every LINE_STYLE_IDS style (the 7 underlines plus crosshatch, both
-- diagonal hatches, dotted fill, both grids, the thick outline, and the
-- wavy fill). See lineColor in the embedded fancy-highlight drawer above
-- for how this turns into an actual paint color. Same persistence pattern
-- as LINE_THICKNESS/getPopupBorderDarkness elsewhere in this file: a
-- shared, module-level table (LINE_DARKNESS) kept in sync with
-- G_reader_settings on every change.
function FloatingDictionary:getLineDarkness(style_id)
	local value = LINE_DARKNESS[style_id]
	if type(value) ~= "number" then
		return LINE_DARKNESS_DEFAULT
	end
	return value
end

function FloatingDictionary:setLineDarkness(style_id, darkness)
	darkness = math.max(LINE_DARKNESS_MIN, math.min(LINE_DARKNESS_MAX, darkness or LINE_DARKNESS_DEFAULT))
	LINE_DARKNESS[style_id] = darkness
	saveLineDarkness()
	return darkness
end

-- Picker for one line style's darkness, same SpinWidget pattern as
-- showPopupBorderDarknessDialog below (0.0-1.0, one decimal place).
function FloatingDictionary:showLineDarknessDialog(style_id, style_name, touchmenu_instance)
	UIManager:show(SpinWidget:new{
		title_text = T(_("%1 darkness"), style_name),
		info_text = _("How dark or light this style's lines/dots are, from 0 (very light) to 1 (solid dark)."),
		value = self:getLineDarkness(style_id),
		value_min = LINE_DARKNESS_MIN,
		value_max = LINE_DARKNESS_MAX,
		value_step = LINE_DARKNESS_STEP,
		value_hold_step = LINE_DARKNESS_STEP * 2,
		precision = "%.1f",
		ok_text = _("Set"),
		callback = function(spin)
			self:setLineDarkness(style_id, spin.value)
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
