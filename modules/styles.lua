local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")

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
local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")
local Screen = Device.screen

local Styles = {}

-- =============================================================================
-- Popup style (presentation layer) -------------------------------------------
--
-- Everything above/below this block (cascade logic, button actions,
-- dictionary ordering, FastDict, word review, ...) is pure plugin *logic*
-- and stays completely style-agnostic: it never changes based on which popup
-- style is active. Only two things vary per style, both consulted at render
-- time by FloatingDictionaryPopup/getBaseCss/getDictionaryPanelCss:
--
--   1. LAYOUT  -- native-widget geometry constants (paddings, separator
--      thickness, card radius, breadcrumb treatment, ...), read via
--      getPopupStyleLayout() instead of the old fixed module-level
--      constants.
--   2. CSS     -- the .floatingdictionary-word/-meta/-separator rules
--      injected into the (already-existing) HTML header block, read via
--      getPopupStyleHeaderCss().
--
-- Every current and future popup feature (custom icons/SVGs, letter
-- fallback, button rename/reorder/show-hide, font size, card height, border
-- thickness/darkness, breadcrumb cascade, font family override, ...) is
-- implemented exactly once, upstream of this block, and automatically works
-- under any style: styles only ever change how the same data is drawn, never
-- what data is shown or how it behaves.
-- =============================================================================

-- Order here is also the order styles are listed in the settings menu.
local POPUP_STYLES = {
	{ id = C.POPUP_STYLE_CLASSIC, text = _("Classic") },
	{ id = C.POPUP_STYLE_KOBO, text = _("Kobo") },
	{ id = C.POPUP_STYLE_KOBO_COMPACT, text = _("Kobo Compact") },
	{ id = C.POPUP_STYLE_KINDLE, text = _("Kindle") },
}

-- Per-style native-widget layout constants. "classic" reproduces the
-- previous fixed module-level constants exactly (same numbers, just moved
-- into this table), so existing users see zero visual change unless they
-- explicitly switch to Kobo.
local POPUP_STYLE_LAYOUT = {
	[C.POPUP_STYLE_CLASSIC] = {
		panel_padding_top = Screen:scaleBySize(10),
		panel_padding_bottom = Screen:scaleBySize(6),
		text_button_gap = Screen:scaleBySize(6),
		button_row_separator_width = math.max(1, Screen:scaleBySize(1.5)),
		button_row_separator_gap = 0,
		content_padding_left = Screen:scaleBySize(18),
		content_padding_right = Screen:scaleBySize(18),
		card_outer_side_margin = Screen:scaleBySize(10),
		card_outer_bottom_margin = Screen:scaleBySize(10),
		card_radius = Screen:scaleBySize(14),
		breadcrumb_font_size = 15,
		breadcrumb_gap = Screen:scaleBySize(4),
		breadcrumb_bottom_margin = Screen:scaleBySize(4),
		breadcrumb_separator_color = Blitbuffer.COLOR_GRAY,
		body_separator_color = Blitbuffer.COLOR_GRAY,
		-- Classic footer: buttons stretch to justify/fill the whole row
		-- width, exactly as before.
		button_layout_mode = "justify",
	},
	[C.POPUP_STYLE_KOBO] = {
		-- Kobo's reference layout: tight/flush margins, a hairline rule
		-- directly under the headword block, a fully square (radius 0) card,
		-- and a rule sitting flush against the icon toolbar so the vertical
		-- button separators visually continue it (same "flush divider"
		-- technique the classic style already uses, just with Kobo's own
		-- metrics).
		panel_padding_top = Screen:scaleBySize(8),
		panel_padding_bottom = Screen:scaleBySize(2),
		text_button_gap = Screen:scaleBySize(8),
		button_row_separator_width = math.max(1, Screen:scaleBySize(1)),
		button_row_separator_gap = 0,
		content_padding_left = Screen:scaleBySize(20),
		content_padding_right = Screen:scaleBySize(20),
		card_outer_side_margin = Screen:scaleBySize(6),
		card_outer_bottom_margin = Screen:scaleBySize(6),
		-- Fully rectangular card: no rounded corners at all.
		card_radius = 0,
		breadcrumb_font_size = 14,
		breadcrumb_gap = Screen:scaleBySize(6),
		breadcrumb_bottom_margin = Screen:scaleBySize(2),
		breadcrumb_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		body_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		-- Kobo's reference footer: natural-sized icon buttons packed
		-- together and left-aligned, with empty space left over on the
		-- right, instead of stretching to fill the row (see
		-- button_layout_mode == "compact_left" in makeButtons).
		button_layout_mode = "compact_left",
		-- Keep icons homogeneous (1.0x) across all four styles while keeping
		-- Kobo's footer row height tighter than Classic's.
		button_height_scale = 0.78,
		-- Horizontal gap between compact buttons (Classic instead uses a
		-- full-height hairline separator between every button; Kobo has no
		-- separators at all in the reference image, just even spacing).
		button_compact_gap = Screen:scaleBySize(12),
	},
	[C.POPUP_STYLE_KOBO_COMPACT] = {
		-- Kobo Compact: reuses Kobo's rectangular card and margins, moves the
		-- action buttons into a single native header row beside the headword
		-- (keeping the same homogeneous 1.0x icon size as every other style
		-- with balanced breathing room), and omits the bottom footer bar.
		panel_padding_top = Screen:scaleBySize(8),
		panel_padding_bottom = Screen:scaleBySize(8),
		text_button_gap = 0,
		button_row_separator_width = math.max(1, Screen:scaleBySize(1)),
		button_row_separator_gap = 0,
		content_padding_left = Screen:scaleBySize(20),
		content_padding_right = Screen:scaleBySize(20),
		card_outer_side_margin = Screen:scaleBySize(6),
		card_outer_bottom_margin = Screen:scaleBySize(6),
		card_radius = 0,
		breadcrumb_font_size = 14,
		breadcrumb_gap = Screen:scaleBySize(6),
		breadcrumb_bottom_margin = Screen:scaleBySize(2),
		breadcrumb_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		body_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		button_layout_mode = "compact_left",
		buttons_in_header = true,
		button_height_scale = 0.78,
		button_compact_gap = Screen:scaleBySize(6),
		header_separator_gap_top = Screen:scaleBySize(6),
		header_separator_gap_bottom = Screen:scaleBySize(6),
	},
	[C.POPUP_STYLE_KINDLE] = {
		-- Roomier top padding than Classic/Kobo: the reference screenshot
		-- gives the headword its own clear band before the definition
		-- starts, with no visible rule directly under it (the separator
		-- between word and body is effectively invisible -- see
		-- getPopupStyleHeaderCss below -- only the one above the source
		-- citation at the very bottom is actually drawn).
		panel_padding_top = Screen:scaleBySize(12),
		panel_padding_bottom = Screen:scaleBySize(6),
		text_button_gap = Screen:scaleBySize(8),
		button_row_separator_width = math.max(1, Screen:scaleBySize(1.5)),
		button_row_separator_gap = 0,
		content_padding_left = Screen:scaleBySize(20),
		content_padding_right = Screen:scaleBySize(20),
		-- Full-bleed, screen-edge-docked panel (see the reference
		-- screenshot): no side/bottom inset at all, unlike Classic/Kobo's
		-- floating card. Combined with getPopupPositionMode() forcing
		-- "screen_edge" for this style, and top_border_only below (a single
		-- rule along the top edge instead of a border on all four sides),
		-- this reads as a bottom-docked sheet spanning the full screen
		-- width rather than a card floating near the selection.
		card_outer_side_margin = 0,
		card_outer_bottom_margin = 0,
		-- Square corners, like the reference screenshot's card.
		card_radius = 0,
		-- Draw only a single rule along the very top edge instead of a
		-- border on all four sides (see the FrameContainer construction in
		-- FloatingDictionaryPopup:init, which reads this flag).
		top_border_only = true,
		breadcrumb_font_size = 14,
		breadcrumb_gap = Screen:scaleBySize(4),
		breadcrumb_bottom_margin = Screen:scaleBySize(2),
		breadcrumb_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		body_separator_color = Blitbuffer.COLOR_LIGHT_GRAY,
		-- Tab row contrast tokens: active tab is bold pure black + thick
		-- underline; inactive tabs use regular-weight pure black text and
		-- crisp non-dimmed icons so both labels and thin SVGs stay razor-sharp
		-- on Kindle e-ink; only disabled tabs are dimmed to gray.
		tab_active_color = Blitbuffer.COLOR_BLACK,
		tab_inactive_color = Blitbuffer.COLOR_BLACK,
		tab_disabled_color = Blitbuffer.COLOR_GRAY,
		tab_inactive_icon_dim = false,
		-- Footer buttons kept exactly as configured by the user (icons,
		-- order, external-plugin buttons, ...); the reference image's own
		-- footer is a fixed tab bar with no equivalent in this plugin's
		-- button system, so this style only changes typography/ordering,
		-- never the footer's behavior. Classic's stretch-to-fill layout
		-- reads closest to the reference's flush-left/flush-right feel.
		button_layout_mode = "justify",
	},
}

local function getPopupStyleLayout(style_id)
	return POPUP_STYLE_LAYOUT[style_id] or POPUP_STYLE_LAYOUT[C.POPUP_STYLE_DEFAULT]
end

local function resolveCardRadius(style_id, corner_mode)
	local layout = getPopupStyleLayout(style_id)
	if layout.top_border_only then
		return 0
	end
	if corner_mode == C.POPUP_CORNERS_ROUNDED then
		return C.CARD_RADIUS
	elseif corner_mode == C.POPUP_CORNERS_SQUARE then
		return 0
	end
	return layout.card_radius
end

-- Per-style CSS for the header block (.floatingdictionary-word/-meta/
-- -separator) that buildPreviewPayload already generates as HTML -- this is
-- the *only* place the popup's word/dictionary-name/definition typography
-- differs between styles; the surrounding HTML/data pipeline is identical.
local function getPopupStyleHeaderCss(style_id)
	if style_id == C.POPUP_STYLE_KOBO or style_id == C.POPUP_STYLE_KOBO_COMPACT then
		return [[
.floatingdictionary-word {
    font-size: 1.55em;
    font-weight: bold;
    line-height: 1.2;
    font-style: italic;
}
.floatingdictionary-word-counter {
    font-size: 0.6em;
    font-weight: normal;
    font-style: normal;
    color: #666;
    margin-left: 0.2em;
}
.floatingdictionary-separator {
    border-top: 1px solid #bbb;
    margin: 0.15em 0 0.5em 0;
}
.floatingdictionary-meta {
    margin-top: 0.9em;
    font-size: 0.68em;
    color: black;
    font-style: italic;
    letter-spacing: 0.01em;
}
]]
	end

	if style_id == C.POPUP_STYLE_KINDLE then
		return [[
.floatingdictionary-word {
    /* Same size as the definition body -- not enlarged -- matching the
       reference screenshot, where the bold headword reads at the same
       "porte" (size) as the rest of the entry. */
    font-size: 1em;
    font-weight: bold;
    line-height: 1.3;
}
.floatingdictionary-word-pron {
    /* The phonetic pronunciation (e.g. "/ˌəndərˈgō/"), pulled out of the
       dictionary's own entry (see extractLeadingPronunciation) and placed
       right after the headword, on the same line, exactly like the
       reference screenshot -- normal weight, not italic, slightly muted. */
    font-weight: normal;
    font-style: normal;
    font-size: 0.85em;
    color: #444;
    margin-left: 0.5em;
}
.floatingdictionary-word-counter {
    font-size: 0.6em;
    font-weight: normal;
    font-style: normal;
    color: #666;
    margin-left: 0.2em;
}
/* No visible rule between the headword and the definition body, matching
   the reference screenshot (the only rule Kindle draws sits above the
   source citation at the very bottom -- see .floatingdictionary-meta). */
.floatingdictionary-separator {
    border-top: none;
    margin: 0.2em 0 0.3em 0;
}
/* Dictionary-source citation, pushed to the very end of the card (same
   word/definition/meta ordering as Kobo -- see buildPreviewPayload), styled
   as a small plain byline with a hairline rule above it, flush left, the
   way the reference screenshot cites "Oxford Dictionary of English" under
   the definition -- no italics, no underline. */
.floatingdictionary-meta {
    margin-top: 0.8em;
    padding-top: 0.5em;
    border-top: 1px solid #ccc;
    font-size: 0.72em;
    font-style: normal;
    text-decoration: none;
    color: #333;
}
/* Definition body: part-of-speech labels (adj./n./v., already marked up by
   most dictionaries as <b> or <i>) read as bold italic; ordinary body text
   is italic throughout, and nested sub-senses get a small indent -- the
   overall serif/italic "print dictionary" feel of the reference image. */
.floatingdictionary-body, .floatingdictionary-body p, .floatingdictionary-body li {
    font-style: italic;
}
.floatingdictionary-body b, .floatingdictionary-body strong {
    font-style: italic;
}
.floatingdictionary-body ol, .floatingdictionary-body ul {
    margin: 0.2em 0 0.2em 1.1em;
    padding: 0;
}
.floatingdictionary-body li {
    margin-bottom: 0.35em;
}
.floatingdictionary-body li li {
    margin-left: 0.6em;
    font-size: 0.95em;
}
]]
	end

	-- Classic (default): identical to the CSS previously hardcoded directly
	-- inside getBaseCss/getDictionaryPanelCss.
	return [[
.floatingdictionary-word {
    font-size: 1.18em;
    font-weight: bold;
    line-height: 1.15;
}
.floatingdictionary-meta {
    margin-top: 0.08em;
    font-size: 0.78em;
    color: black;
    font-style: italic;
    letter-spacing: 0.02em;
    text-transform: uppercase;
}
.floatingdictionary-separator {
    border-top: 1px solid #ddd;
    margin: 0.35em 0 0.4em 0;
}
]]
end

-- CSS ------------------------------------------------------------------------

-- Mirrors the approach used by xray_ui.lua: prefer the font family of the
-- book currently open (as tracked by ReaderFont), then fall back to the
-- user's global CRE font setting, and finally to our own UI default.
local function getDocFontFamily(plugin)
	if G_reader_settings then
		local override = G_reader_settings:readSetting(C.SETTING_FONT_FAMILY)
		if override and override ~= "" then
			return override
		end
	end
	if plugin and plugin.ui and plugin.ui.font then
		local family = plugin.ui.font.font_face
		if family and family ~= "" then
			return family
		end
	end
	if G_reader_settings then
		local family = G_reader_settings:readSetting("cre_font_family")
		if family and family ~= "" then
			return family
		end
	end
	return nil
end

local DOC_FONT_FACE_CACHE_MAX = 64
local FONT_FACE_CSS_CACHE_MAX = 32
local doc_font_face_cache = {}
local doc_font_face_count = 0
local font_face_css_cache = {}
local font_face_css_count = 0
local cached_cre_engine

local function getCreEngine()
	local loaded_credoc = package.loaded["document/credocument"]
	if cached_cre_engine and (loaded_credoc == nil or cached_cre_engine._credoc == loaded_credoc) then
		return cached_cre_engine.cre
	end
	local ok, credoc = pcall(require, "document/credocument")
	if not ok or not credoc or not credoc.engineInit then
		return nil
	end
	local ok2, cre = pcall(credoc.engineInit, credoc)
	if not ok2 or not cre or not cre.getFontFaceFilenameAndFaceIndex then
		return nil
	end
	cached_cre_engine = { _credoc = credoc, cre = cre }
	return cre
end

-- Resolves the book's font family to an actual Font face object, for widgets
-- that need a real bitmap face (e.g. TextWidget-based buttons) rather than a
-- CSS font-family string. Mirrors the getFontSafe() approach in xray_ui.lua.
local function getDocFontFace(plugin, size, bold, italic)
	local font_family = getDocFontFamily(plugin)

	if font_family and font_family ~= "" then
		local cache_key = font_family .. "|" .. tostring(size)
			.. "|" .. (bold and "1" or "0") .. "|" .. (italic and "1" or "0")
		local cached = doc_font_face_cache[cache_key]
		if cached then
			return cached.face, cached.exact
		end

		local cre = getCreEngine()
		if cre then
			local filename, faceindex
			local exact_variant = false
			if bold or italic then
				filename, faceindex = cre.getFontFaceFilenameAndFaceIndex(font_family, bold and true or false, italic and true or false)
				if filename then
					exact_variant = true
				end
			end
			if not filename then
				filename, faceindex = cre.getFontFaceFilenameAndFaceIndex(font_family)
			end
			if not filename then
				filename, faceindex = cre.getFontFaceFilenameAndFaceIndex(font_family, nil, true)
			end
			if filename then
				local face_ok, face = pcall(Font.getFace, Font, filename, size, faceindex)
				if face_ok and face then
					if doc_font_face_count >= DOC_FONT_FACE_CACHE_MAX then
						doc_font_face_cache = {}
						doc_font_face_count = 0
					end
					doc_font_face_cache[cache_key] = { face = face, exact = exact_variant }
					doc_font_face_count = doc_font_face_count + 1
					return face, exact_variant
				end
			end
		end
	end

	return Font:getFace("cfont", size), false
end

-- MuPDF (which renders our HTML popup body) silently ignores a plain
-- `font-family: 'Some Font'` CSS rule unless that exact name happens to be
-- one MuPDF already knows internally — this is a documented MuPDF
-- limitation (naming a system font by name in CSS doesn't work), confirmed
-- against KOReader's own HtmlBoxWidget behaviour. The only reliable way to
-- get an arbitrary CRE-known font to actually render is to declare it via
-- @font-face with `src: url(...)` pointing straight at its file on disk,
-- then reference that alias instead of the real font name. Same technique
-- the community's 2-custom-ui-fonts.lua patch uses for dictionary popups.
local FONT_FACE_ALIAS = "FloatingDictionaryFace"

local function buildFontFaceCss(font_family)
	if not font_family or font_family == "" then
		return nil
	end

	local cached = font_face_css_cache[font_family]
	if cached then
		return cached
	end

	local cre = getCreEngine()
	if not cre then
		return nil
	end

	local ok3, base_filename = pcall(cre.getFontFaceFilenameAndFaceIndex, font_family)
	if not ok3 or not base_filename then
		ok3, base_filename = pcall(cre.getFontFaceFilenameAndFaceIndex, font_family, nil, true)
	end
	if not ok3 or not base_filename then
		return nil
	end

	local seen = { [base_filename] = true }
	local css = "@font-face { font-family: '" .. FONT_FACE_ALIAS .. "'; src: url('" .. base_filename .. "') }\n"

	-- Also register the bold/italic/bold-italic variants under the same
	-- alias when CRE actually has separate files for them, so the popup's
	-- bold word title and any <em>/<strong> in the definition still look
	-- right instead of only ever using the regular weight.
	local variants = {
		{ bold = false, italic = true, style = "; font-style: italic" },
		{ bold = true, italic = false, style = "; font-weight: bold" },
		{ bold = true, italic = true, style = "; font-weight: bold; font-style: italic" },
	}
	for _, v in ipairs(variants) do
		local ok4, path = pcall(cre.getFontFaceFilenameAndFaceIndex, font_family, v.bold, v.italic)
		if ok4 and path and not seen[path] then
			seen[path] = true
			css = css .. "@font-face { font-family: '" .. FONT_FACE_ALIAS .. "'; src: url('" .. path .. "')" .. v.style .. " }\n"
		end
	end

	if font_face_css_count >= FONT_FACE_CSS_CACHE_MAX then
		font_face_css_cache = {}
		font_face_css_count = 0
	end
	font_face_css_cache[font_family] = css
	font_face_css_count = font_face_css_count + 1

	return css
end

-- Resolves a font family name to what should actually be written into CSS
-- `font-family` rules: the @font-face block (or "" if none could be built)
-- plus the name to reference (the alias if the block was built, otherwise
-- the original name/fallback, which at least keeps prior behaviour for
-- whatever cases buildFontFaceCss can't resolve).
local function resolveCssFont(font_family)
	local face_css = buildFontFaceCss(font_family)
	if face_css then
		return face_css, FONT_FACE_ALIAS
	end
	return "", font_family or C.UI_FONT_FACE
end

local function getBaseCss(font_family, style_id, is_rtl)
	local face_css, face = resolveCssFont(font_family)
	local rtl_css = is_rtl and [[
.floatingdictionary-body, .floatingdictionary-body p {
    direction: rtl;
    text-align: right;
}
]] or ""
	return face_css .. [[
@page {
    margin: 0;
    font-family: ']] .. face .. [[';
}
body {
    margin: 0;
    padding: 0;
    line-height: 1.3;
    font-family: ']] .. face .. [[';
}
p, h1, h2, h3, h4, h5, h6, ol, ul, dl, dd {
    margin: 0;
}
ul, ol {
    padding-left: 1.1em;
}
a {
    color: black;
}
a.floatingdictionary-dict-picker {
    color: inherit;
    text-decoration: none;
}
a.floatingdictionary-bilingual-toggle {
    color: #000000;
    text-decoration: underline;
    font-weight: bold;
}
.floatingdictionary-meta-sep {
    opacity: 0.65;
}
]] .. getPopupStyleHeaderCss(style_id) .. rtl_css
end

local FALLBACK_CSS = getBaseCss(nil, C.POPUP_STYLE_DEFAULT)

-- Conversion factors from absolute CSS length units to CSS px (96 dpi basis).
local CSS_UNIT_TO_PX = {
	px = 1,
	pt = 4 / 3,
	pc = 16,
	["in"] = 96,
	cm = 96 / 2.54,
	mm = 96 / 25.4,
	q = 96 / 101.6,
	rem = 16,
}

-- Screen pixels corresponding to 1 CSS px at the given popup font size
-- (16px is the standard browser default root font size).
local function getCssPxScale(font_size)
	if type(font_size) ~= "number" or font_size <= 0 then
		return 1
	end
	if Screen and type(Screen.scaleBySize) == "function" then
		local scaled = Screen:scaleBySize(font_size)
		if type(scaled) == "number" and scaled > 0 then
			return scaled / 16
		end
	end
	return font_size / 16
end

local function formatScaledPx(value)
	return (string.format("%.2f", value):gsub("%.?0+$", "")) .. "px"
end

-- Scales absolute CSS lengths (px, pt, pc, in, cm, mm, q, rem) inside a CSS
-- stylesheet or declaration list. MuPDF does not scale CSS pixels or pt to
-- the screen DPI and treats rem as a fixed 16px, so relative units (em, %)
-- are left untouched. Comments (/* ... */) and quoted strings ("...", '...')
-- are copied verbatim.
local function scaleCssCodeSegment(segment, px_scale)
	return (segment:gsub("([%s:,(/])(%-?%d*%.?%d+)(%a+)()", function(prefix, num, unit, after_pos)
		local factor = CSS_UNIT_TO_PX[unit:lower()]
		if not factor then
			return nil
		end
		-- Ignore units that are part of a longer identifier (e.g. "10ptx").
		if segment:sub(after_pos, after_pos):find("^[%w_.-]") then
			return nil
		end
		local numeric = tonumber(num)
		if not numeric then
			return nil
		end
		return prefix .. formatScaledPx(numeric * factor * px_scale)
	end))
end

local function scaleCssLengths(css, px_scale)
	if type(css) ~= "string" or css == "" then
		return css
	end
	if type(px_scale) ~= "number" or px_scale <= 0 or px_scale == 1 then
		return css
	end
	local out = {}
	local n = #css
	local pos = 1
	local seg_start = 1
	while pos <= n do
		local c = css:byte(pos)
		if c == 47 and css:byte(pos + 1) == 42 then -- /* comment */
			if pos > seg_start then
				table.insert(out, scaleCssCodeSegment(css:sub(seg_start, pos - 1), px_scale))
			end
			local close = css:find("*/", pos + 2, true)
			local end_pos = close and (close + 1) or n
			table.insert(out, css:sub(pos, end_pos))
			pos = end_pos + 1
			seg_start = pos
		elseif c == 34 or c == 39 then -- "..." or '...'
			if pos > seg_start then
				table.insert(out, scaleCssCodeSegment(css:sub(seg_start, pos - 1), px_scale))
			end
			local quote = c
			local i = pos + 1
			while i <= n do
				local b = css:byte(i)
				if b == 92 then -- backslash escape
					i = i + 2
				elseif b == quote then
					break
				else
					i = i + 1
				end
			end
			local end_pos = i <= n and i or n
			table.insert(out, css:sub(pos, end_pos))
			pos = end_pos + 1
			seg_start = pos
		else
			pos = pos + 1
		end
	end
	if seg_start <= n then
		table.insert(out, scaleCssCodeSegment(css:sub(seg_start), px_scale))
	end
	return table.concat(out)
end

-- Finds the closing '>' of an HTML tag starting at `start_pos`, ignoring '>'
-- inside single- or double-quoted attribute values.
local function findTagEnd(html, start_pos)
	local n = #html
	local i = start_pos
	local quote = nil
	while i <= n do
		local c = html:byte(i)
		if quote then
			if c == quote then
				quote = nil
			end
		elseif c == 34 or c == 39 then
			quote = c
		elseif c == 62 then -- '>'
			return i
		end
		i = i + 1
	end
	return nil
end

-- Scales absolute CSS lengths inside real HTML inline style="..." / style='...'
-- attributes on opening tags only. Leaves text content, HTML comments, and
-- non-style attributes (e.g. data-style="...") untouched.
local function scaleInlineStyleLengths(html, px_scale)
	if type(html) ~= "string" or html == "" then
		return html
	end
	if type(px_scale) ~= "number" or px_scale <= 0 or px_scale == 1 then
		return html
	end
	if not html:find("[Ss][Tt][Yy][Ll][Ee]%s*=") then
		return html
	end
	local out = {}
	local n = #html
	local last = 1
	local pos = 1
	while pos <= n do
		local lt = html:find("<", pos, true)
		if not lt then
			break
		end
		if html:sub(lt, lt + 3) == "<!--" then
			local comment_end = html:find("-->", lt + 4, true)
			if not comment_end then
				break
			end
			pos = comment_end + 3
		elseif html:sub(lt + 1, lt + 1):find("^%a") then
			local gt = findTagEnd(html, lt + 2)
			if not gt then
				break
			end
			local tag = html:sub(lt, gt)
			if tag:find("%s[Ss][Tt][Yy][Ll][Ee]%s*=") then
				local updated = tag:gsub('(%s[Ss][Tt][Yy][Ll][Ee]%s*=%s*)"([^"]*)"', function(prefix, value)
					return prefix .. '"' .. scaleCssLengths(value, px_scale) .. '"'
				end)
				updated = updated:gsub("(%s[Ss][Tt][Yy][Ll][Ee]%s*=%s*)'([^']*)'", function(prefix, value)
					return prefix .. "'" .. scaleCssLengths(value, px_scale) .. "'"
				end)
				if updated ~= tag then
					table.insert(out, html:sub(last, lt - 1))
					table.insert(out, updated)
					last = gt + 1
				end
			end
			pos = gt + 1
		else
			pos = lt + 1
		end
	end
	if #out == 0 then
		return html
	end
	table.insert(out, html:sub(last))
	return table.concat(out)
end

-- Finds the next genuine </style> closing tag (next char after "</style"
-- must be whitespace or '>'), skipping look-alikes such as </stylex>.
local function findStyleCloseTag(lower, from_pos)
	local pos = from_pos
	while true do
		local s = lower:find("</style", pos, true)
		if not s then
			return nil, nil
		end
		local next_char = lower:sub(s + 7, s + 7)
		if next_char:find("^[%s>]") then
			local close_end = lower:find(">", s + 7, true)
			if not close_end then
				return nil, nil
			end
			return s, close_end
		end
		pos = s + 7
	end
end

-- Extracts <style>...</style> blocks from entry HTML because MuPDF only reads
-- stylesheets declared in <head>, whereas KOReader injects entry HTML into
-- <body>. Returns cleaned HTML and an array of stylesheet strings (or nil).
local function extractInlineStyles(html)
	if type(html) ~= "string" or html == "" then
		return html, nil
	end
	local lower = html:lower()
	local pos = 1
	local first = lower:find("<style", pos, true)
	if not first then
		return html, nil
	end
	local out = {}
	local styles = {}
	local last = 1
	while first do
		local next_char = lower:sub(first + 6, first + 6)
		local tag_end = html:find(">", first + 6, true)
		if not tag_end then
			break
		end
		if next_char == "" or next_char:find("^[%s/>]") then
			local self_closing = html:sub(tag_end - 1, tag_end - 1) == "/"
			if self_closing then
				pos = tag_end + 1
			else
				local close_start, close_end = findStyleCloseTag(lower, tag_end + 1)
				if not close_start then
					break
				end
				local css_text = html:sub(tag_end + 1, close_start - 1)
				if css_text:find("%S") then
					table.insert(styles, css_text)
				end
				table.insert(out, html:sub(last, first - 1))
				last = close_end + 1
				pos = close_end + 1
			end
		else
			pos = first + 6
		end
		first = lower:find("<style", pos, true)
	end
	if #out == 0 then
		return html, nil
	end
	table.insert(out, html:sub(last))
	return table.concat(out), (#styles > 0 and styles or nil)
end

local function hasDictionaryCss(result)
	return result and result.css and result.css ~= "" and U.looksLikeHtml(result.definition)
end

-- Isolates a dictionary stylesheet in its own <style> element by closing the
-- one KOReader's HtmlBoxWidget opens and escaping "</" so a stray closing tag
-- cannot break out of the stylesheet block.
local function appendIsolatedStyleBlock(base_css, block_css)
	return base_css .. "\n</style><style>\n" .. block_css:gsub("</", "<\\/")
end

local function getDictionaryPanelCss(result, font_family, style_id, font_size, extra_styles)
	local css_justify = G_reader_settings:nilOrTrue("dict_justify") and "text-align: justify;" or ""
	local face_css, face = resolveCssFont(font_family)

	local css = face_css .. [[
@page {
    margin: 0;
    font-family: ']] .. face .. [[';
}
body {
    margin: 0;
    padding: 0;
    line-height: 1.3;
    font-family: ']] .. face .. [[';
]] .. css_justify .. [[
}
blockquote, dd {
    margin: 0 1em;
}
ol, ul, menu {
    margin: 0;
    padding: 0 1.7em;
}
a {
    color: black;
}
a.floatingdictionary-dict-picker {
    color: inherit;
    text-decoration: none;
}
a.floatingdictionary-bilingual-toggle {
    color: #000000;
    text-decoration: underline;
    font-weight: bold;
}
.floatingdictionary-meta-sep {
    opacity: 0.65;
}
]] .. getPopupStyleHeaderCss(style_id)

	local px_scale = font_size and getCssPxScale(font_size) or 1
	if result and result.css and result.css ~= "" then
		css = appendIsolatedStyleBlock(css, scaleCssLengths(result.css, px_scale))
	end
	if type(extra_styles) == "table" then
		for _, block in ipairs(extra_styles) do
			if type(block) == "string" and block:find("%S") then
				css = appendIsolatedStyleBlock(css, scaleCssLengths(block, px_scale))
			end
		end
	end

	return css
end

Styles.POPUP_STYLES = POPUP_STYLES
Styles.POPUP_STYLE_LAYOUT = POPUP_STYLE_LAYOUT
Styles.getPopupStyleLayout = getPopupStyleLayout
Styles.resolveCardRadius = resolveCardRadius
Styles.getPopupStyleHeaderCss = getPopupStyleHeaderCss
Styles.getDocFontFamily = getDocFontFamily
Styles.getDocFontFace = getDocFontFace
Styles.FONT_FACE_ALIAS = FONT_FACE_ALIAS
Styles.buildFontFaceCss = buildFontFaceCss
Styles.resolveCssFont = resolveCssFont
Styles.getBaseCss = getBaseCss
Styles.FALLBACK_CSS = FALLBACK_CSS
Styles.extractInlineStyles = extractInlineStyles
Styles.hasDictionaryCss = hasDictionaryCss
Styles.getCssPxScale = getCssPxScale
Styles.scaleCssLengths = scaleCssLengths
Styles.scaleInlineStyleLengths = scaleInlineStyleLengths
Styles.getDictionaryPanelCss = getDictionaryPanelCss

return Styles
