-- Full-screen Wikipedia article view.
--
-- KOReader's native full article window (DictQuickLookup with
-- is_wiki_fullpage) is intercepted in FloatingDictionary:patchWikipedia()
-- and shown with this standalone widget instead: a plain-text
-- ScrollTextWidget with the article images, a header with other languages
-- and an always-visible close icon, an article title row with a search lens,
-- FloatDict's configurable action buttons (shared across the 4 styles), and
-- an always-reachable EPUB save button.
--
-- The widgets stack like native DictQuickLookup windows: a new article (other
-- language, article found with the lens) opens on top of the current one and
-- closing it reveals the previous one. Long-press on the close icon closes
-- all of them.
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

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
local _ = L10n.gettext
local U = requireLocal("modules/utils")
local Styles = requireLocal("modules/styles")
local CardRenderer = requireLocal("modules/card_renderer")
local Screen = Device.screen

local M = {}

local BUNDLED_ICONS_DIR = ((debug.getinfo(1, "S").source or ""):match("^@(.*/)modules/[^/]+$") or "")
	.. C.CUSTOM_ICONS_DIR_NAME
local INTRO_MAX_CHARS = 1000
local INTRO_MIN_BREAK = 200

-- Pure helpers (shared by all 4 layouts and unit-tested directly) -------------

-- Truncates a UTF-8 string to at most `max_bytes` without splitting a
-- multi-byte sequence, preferring a sentence or word boundary.
local function truncateUtf8Boundary(text, max_bytes)
	if #text <= max_bytes then
		return text
	end
	local cut = max_bytes
	-- Step back over UTF-8 continuation bytes (0x80..0xBF) so `cut` lands on
	-- a clean character boundary (just before the character starting at cut+1).
	while cut > 1 do
		local next_byte = text:byte(cut + 1)
		if next_byte and next_byte >= 128 and next_byte < 192 then
			cut = cut - 1
		else
			break
		end
	end
	local slice = text:sub(1, cut)
	-- Prefer the last sentence ending after INTRO_MIN_BREAK.
	local best_end = nil
	for _, pat in ipairs({ "%.%s+", "!%s+", "%?%s+", "\xE3\x80\x82" }) do
		local pos = 1
		while true do
			local s, e = slice:find(pat, pos)
			if not s then
				break
			end
			local end_pos = (pat == "\xE3\x80\x82") and e or s
			if end_pos >= INTRO_MIN_BREAK and (not best_end or end_pos > best_end) then
				best_end = end_pos
			end
			pos = e + 1
		end
	end
	if best_end then
		return U.trim(slice:sub(1, best_end))
	end
	local last_space = slice:match("^.*()%s+")
	if last_space and last_space >= INTRO_MIN_BREAK then
		return U.trim(slice:sub(1, last_space - 1)) .. "\xE2\x80\xA6"
	end
	return U.trim(slice) .. "\xE2\x80\xA6"
end

-- Extracts only the introductory paragraph of a full Wikipedia article (never
-- the whole article) for Translate and Save. Falls back to `fallback_title`
-- when the article body has no usable lead paragraph.
function M.extractArticleIntro(definition, fallback_title)
	local title = type(fallback_title) == "string" and U.trim(fallback_title) or ""
	if type(definition) ~= "string" then
		return title
	end
	local normalized = definition:gsub("\r\n", "\n"):gsub("\r", "\n")
	local pos = 1
	local len = #normalized
	local intro = ""
	while pos <= len do
		local sep_s, sep_e = normalized:find("\n%s*\n", pos)
		local chunk
		if sep_s then
			chunk = normalized:sub(pos, sep_s - 1)
			pos = sep_e + 1
		else
			chunk = normalized:sub(pos)
			pos = len + 1
		end
		local cleaned = U.trim(chunk)
		-- Skip pure MediaWiki section headings ("== History ==").
		if cleaned ~= "" and not cleaned:match("^=+.+=+$") then
			intro = cleaned
			break
		end
	end
	if intro == "" then
		return title
	end
	return truncateUtf8Boundary(intro, INTRO_MAX_CHARS)
end

-- Computes the outer frame and inner content dimensions for Square (full-screen,
-- radius 0, no margin/border) and Rounded (equal margins on all 4 sides, using
-- FloatDict's configured border thickness).
function M.computeFrameGeometry(sw, sh, style_id, corner_mode, border_thickness)
	local layout = Styles.getPopupStyleLayout(style_id)
	local radius = Styles.resolveCardRadius(style_id, corner_mode)
	local is_rounded = (radius > 0)
	local side_margin = 0
	local vert_margin = 0
	local effective_border = 0
	if is_rounded then
		effective_border = math.max(0, tonumber(border_thickness) or C.POPUP_BORDER_THICKNESS_DEFAULT)
		local margin = math.max(
			Screen:scaleBySize(6),
			layout.card_outer_side_margin or 0,
			layout.card_outer_bottom_margin or 0
		)
		side_margin = margin
		vert_margin = margin
	end
	local card_w = math.max(1, sw - 2 * side_margin)
	local card_h = math.max(1, sh - 2 * vert_margin)
	local inner_w = math.max(1, card_w - 2 * effective_border)
	local inner_h = math.max(1, card_h - 2 * effective_border)
	return {
		is_rounded = is_rounded,
		radius = radius,
		bordersize = effective_border,
		side_margin = side_margin,
		vert_margin = vert_margin,
		card_w = card_w,
		card_h = card_h,
		inner_w = inner_w,
		inner_h = inner_h,
	}
end

-- Uppercases a UTF-8 string using KOReader's utf8proc when available, falling
-- back to Lua's string.upper (unit tests / ASCII).
function M.toUpperUtf8(text)
	local s = tostring(text or "")
	if s == "" then
		return ""
	end
	local ok, utf8proc = pcall(require, "ffi/utf8proc")
	if ok and utf8proc and type(utf8proc.uppercase_dumb) == "function" then
		local ok_u, upper = pcall(utf8proc.uppercase_dumb, s)
		if ok_u and type(upper) == "string" then
			return upper
		end
	end
	return string.upper(s)
end

-- Distributes `total_w` across a single justified footer row separated by
-- `sep_w` vertical dividers, keeping every button >= its measured minimum
-- width when the row fits and spreading leftover pixels evenly.
-- Returns (widths, fits_without_truncate).
function M.distributeJustifyWidths(min_widths, total_w, sep_w)
	local widths = {}
	local count = type(min_widths) == "table" and #min_widths or 0
	if count == 0 then
		return widths, true
	end
	sep_w = math.max(0, tonumber(sep_w) or 0)
	total_w = math.max(1, tonumber(total_w) or 1)
	local avail = math.max(count, total_w - sep_w * math.max(0, count - 1))
	local sum_min = 0
	for i = 1, count do
		sum_min = sum_min + math.max(1, tonumber(min_widths[i]) or 1)
	end
	if sum_min <= avail then
		local extra = avail - sum_min
		local per = math.floor(extra / count)
		local rem = extra - per * count
		for i = 1, count do
			local mw = math.max(1, tonumber(min_widths[i]) or 1)
			widths[i] = mw + per + (i <= rem and 1 or 0)
		end
		return widths, true
	end
	local base = math.floor(avail / count)
	local rem = avail - base * count
	for i = 1, count do
		widths[i] = math.max(1, base + (i <= rem and 1 or 0))
	end
	return widths, false
end

-- Decides whether Kobo Compact's action buttons + EPUB fit on Row 1 beside
-- the FULL untruncated headword, returning (fits, used_gap). Whenever the
-- whole title cannot fit beside the buttons, returns false so buttons + EPUB
-- wrap below instead of truncating the title.
function M.shouldPackCompactHeaderSingleRow(word_natural_w, buttons_sum_w, gap_count, row1_avail_w, header_gap, button_gap)
	buttons_sum_w = math.max(0, tonumber(buttons_sum_w) or 0)
	gap_count = math.max(0, tonumber(gap_count) or 0)
	row1_avail_w = math.max(1, tonumber(row1_avail_w) or 1)
	header_gap = math.max(0, tonumber(header_gap) or 0)
	button_gap = math.max(0, tonumber(button_gap) or 0)
	if buttons_sum_w <= 0 then
		return true, button_gap
	end
	local desired_word_w = math.max(0, tonumber(word_natural_w) or 0)
	local min_gap = button_gap > 0 and math.max(Screen:scaleBySize(2), math.floor(button_gap / 2)) or 0
	local used_gap = button_gap
	if gap_count > 0 and (buttons_sum_w + used_gap * gap_count + header_gap + desired_word_w > row1_avail_w) then
		local avail_gap = math.floor((row1_avail_w - buttons_sum_w - header_gap - desired_word_w) / gap_count)
		used_gap = math.max(min_gap, math.min(button_gap, avail_gap))
	end
	local fits = (buttons_sum_w + used_gap * gap_count + header_gap + desired_word_w) <= row1_avail_w
	return fits, used_gap
end

-- True when a text selection must open the Dictionary (else Wikipedia).
M.selectionGoesToDictionary = CardRenderer.selectionGoesToDictionary

-- Adaptive breadcrumb window selector (pure helper, matches popup_widget.lua).
-- Walks backwards from the last (current, bold) label so the active step is
-- always kept, greedily adding older steps while they fit alongside their
-- arrow and reserved leading "... -> " prefix.
-- Returns (included_from, truncated).
function M.selectBreadcrumbRange(labels, measure_fn, arrow_w, ellipsis_w, max_w)
	local count = type(labels) == "table" and #labels or 0
	if count == 0 then
		return 1, false
	end
	max_w = math.max(1, tonumber(max_w) or 1)
	arrow_w = math.max(0, tonumber(arrow_w) or 0)
	ellipsis_w = math.max(0, tonumber(ellipsis_w) or 0)

	local included_from = count + 1
	local used_width = 0
	for i = count, 1, -1 do
		local is_last = (i == count)
		local word_w = math.max(0, tonumber(measure_fn(labels[i], is_last)) or 0)
		local arrow_cost = is_last and 0 or arrow_w
		local candidate_width = used_width + word_w + arrow_cost
		local reserve = (i > 1) and (ellipsis_w + arrow_w) or 0
		if i < count and candidate_width + reserve > max_w then
			break
		end
		used_width = candidate_width
		included_from = i
	end
	if included_from > count then
		included_from = count
	end
	return included_from, included_from > 1
end

-- Packs Kindle tab widths left-to-right into rows without overflowing.
-- Row 1 sits between the top-left language button and top-right close button
-- (`row1_max_w`); any wrapped Row 2+ spans the full content width (`next_row_max_w`).
function M.packKindleTabRows(widths, row1_max_w, next_row_max_w, gap)
	local rows = {}
	if type(widths) ~= "table" or #widths == 0 then
		return rows
	end
	gap = math.max(0, tonumber(gap) or 0)
	local cur_max_w = math.max(1, tonumber(row1_max_w) or 1)
	local next_max_w = math.max(1, tonumber(next_row_max_w) or cur_max_w)
	local cur_row = nil
	local cur_w = 0
	for idx, w in ipairs(widths) do
		local item_w = math.max(0, tonumber(w) or 0)
		if not cur_row then
			cur_row = { idx }
			cur_w = item_w
		elseif cur_w + gap + item_w <= cur_max_w then
			table.insert(cur_row, idx)
			cur_w = cur_w + gap + item_w
		else
			table.insert(rows, cur_row)
			cur_max_w = next_max_w
			cur_row = { idx }
			cur_w = item_w
		end
	end
	if cur_row then
		table.insert(rows, cur_row)
	end
	return rows
end

-- Builds the ordered list of Kindle top tabs from the shared full-wiki actions.
-- Active "Wikipedia" leads the bar.
function M.buildKindleTabSpecs(actions, use_icons)
	local tabs = {
		{
			id = "wiki_active",
			label = _("Wikipedia"),
			active = true,
		},
	}
	for _idx, entry in ipairs(actions or {}) do
		local spec = entry.spec or {}
		local icon_file = use_icons and spec.icon_file or nil
		local icon = (use_icons and not icon_file) and spec.icon or nil
		table.insert(tabs, {
			id = entry.id,
			label = entry.label or spec.text or "",
			icon_file = icon_file,
			icon = icon,
			disabled = spec.disabled == true,
			entry = entry,
		})
	end
	return tabs
end

-- Packs item widths left-to-right into rows whose total width (including
-- inter-item `gap`) never exceeds `max_w`. An item wider than `max_w` gets
-- its own row so callers can clamp it without overflowing.
function M.wrapButtonWidths(widths, max_w, gap)
	local rows = {}
	if type(widths) ~= "table" or #widths == 0 then
		return rows
	end
	gap = math.max(0, tonumber(gap) or 0)
	max_w = math.max(1, tonumber(max_w) or 1)
	local cur_row = nil
	local cur_w = 0
	for idx, w in ipairs(widths) do
		local item_w = math.max(0, tonumber(w) or 0)
		if not cur_row then
			cur_row = { idx }
			cur_w = item_w
		elseif cur_w + gap + item_w <= max_w then
			table.insert(cur_row, idx)
			cur_w = cur_w + gap + item_w
		else
			table.insert(rows, cur_row)
			cur_row = { idx }
			cur_w = item_w
		end
	end
	if cur_row then
		table.insert(rows, cur_row)
	end
	return rows
end

local function resolveBundledIcon(plugin, base_name)
	local dir = (plugin and type(plugin.path) == "string" and plugin.path ~= "")
		and (plugin.path .. "/" .. C.CUSTOM_ICONS_DIR_NAME)
		or BUNDLED_ICONS_DIR
	local icon_set = G_reader_settings and G_reader_settings:readSetting(C.SETTING_ICON_SET) or nil
	local candidates = icon_set == C.ICON_SET_DUOTONE
		and { base_name .. " (Duotone).svg", base_name .. ".svg" }
		or { base_name .. ".svg" }
	for _idx, filename in ipairs(candidates) do
		local path = dir .. "/" .. filename
		if U.fileExists(path) then
			return path
		end
	end
	return nil
end

local function isTranslateHeaderIcon(icon_file)
	if type(icon_file) ~= "string" then
		return false
	end
	local base = (icon_file:match("([^/\\]+)$") or icon_file):lower()
	return base == "translate.svg"
		or base == "translate (duotone).svg"
		or base == "translator.svg"
		or base == "translator (duotone).svg"
end

-- Resolves an action's icon/text spec for full-wiki. Because the top-left
-- other-languages button uses Translate.svg (overlapping A/文 tiles in
-- Duotone), if the configurable Translate button would resolve to that same
-- motif (Translate or Translator), swap only in full-wiki to the visually
-- distinct bundled Translate Text.svg icon (respecting Line/Duotone).
function M.resolveActionSpec(plugin, action_id, fallback_text)
	local spec = CardRenderer.getActionSpec(plugin, action_id, fallback_text)
	local has_custom_icon = type(plugin.getActionCustomIcon) == "function"
		and plugin:getActionCustomIcon(action_id) ~= nil
	if not has_custom_icon and action_id == C.ACTION_TRANSLATE and type(spec) == "table" and isTranslateHeaderIcon(spec.icon_file) then
		local alt = resolveBundledIcon(plugin, "Translate Text")
		if alt then
			local copy = {}
			for k, v in pairs(spec) do
				copy[k] = v
			end
			copy.icon_file = alt
			return copy
		end
	end
	return spec
end

-- Shared action builder used by all 4 full-wiki layouts.
-- Returns actions where every entry has:
--   { id, label, spec, needs_network, callback, hold_callback }
function M.buildActions(plugin, ctx)
	ctx = ctx or {}
	local result = ctx.result or {}
	local title = U.trim(result.word or "")
	local intro = M.extractArticleIntro(result.definition, title)
	local meta_text = result.dict or _("Wikipedia")
	local dict_self = plugin.ui and plugin.ui.dictionary
	local ui_highlight = plugin.ui and plugin.ui.highlight
	local can_highlight = CardRenderer.hasSelectionPositions(plugin, ui_highlight)
	local boxes = ctx.boxes
	local close_all = ctx.close_all or function() end

	local function seedSelection()
		if type(plugin.seedSelectionSnapshot) == "function" then
			plugin:seedSelectionSnapshot(ui_highlight)
		elseif not plugin.selection_snapshot and ui_highlight and ui_highlight.selected_text_backup then
			plugin.selection_snapshot = {
				highlight = ui_highlight,
				selected_text = U.copyTable(ui_highlight.selected_text_backup),
				hold_pos = U.copyTable(ui_highlight.hold_pos),
				is_word_selection = false,
			}
		end
	end

	local has_clipboard = type(plugin.hasClipboard) ~= "function" or plugin:hasClipboard()
	local spec_by_id = {
		[C.ACTION_TRANSLATE] = {
			label = _("Translate"),
			needs_network = true,
			callback = function()
				return plugin:translateText(intro)
			end,
		},
		[C.ACTION_VOCABULARY] = {
			label = _("Save"),
			callback = function()
				return plugin:addSelectionToWordReview(title, intro)
			end,
		},
		[C.ACTION_COPY] = {
			label = _("Copy"),
			disabled = (not has_clipboard) or nil,
			callback = function()
				return plugin:copyTextToClipboard(title)
			end,
		},
		[C.ACTION_HIGHLIGHT] = can_highlight and {
			label = _("Highlight"),
			callback = function()
				close_all(true)
				seedSelection()
				return plugin:highlightSelection(nil, nil)
			end,
		} or nil,
		[C.SMALL_MENU_ACTION_ADD_NOTE] = can_highlight and {
			label = _("Note"),
			callback = function()
				close_all(true)
				seedSelection()
				return plugin:addNoteForSelection(nil, nil)
			end,
		} or nil,
		[C.ACTION_EDIT_WORD] = {
			label = _("Edit"),
			callback = function()
				return plugin:showEditWordDialog(dict_self, title)
			end,
		},
		[C.ACTION_LOOKUP_HISTORY] = {
			label = _("History"),
			callback = function()
				return plugin:showLookupHistory(dict_self, nil)
			end,
		},
		[C.ACTION_OPEN_VOCAB] = {
			label = _("Vocab"),
			callback = function()
				close_all(false)
				return plugin:openVocabBuilder()
			end,
		},
		[C.ACTION_SETTINGS] = {
			label = _("Settings"),
			callback = function()
				close_all(false)
				return plugin:onFloatDictOpenMenu()
			end,
		},
		[C.ACTION_WIKI_EPUB] = {
			label = _("EPUB"),
			callback = ctx.save_epub,
		},
	}

	local ext_specs
	local function getExternalCandidate(action_id)
		if type(action_id) ~= "string" or action_id:sub(1, 4) ~= "ext:" then
			return nil
		end
		if not ext_specs then
			if type(plugin.discoverContextExternalButtons) == "function" then
				ext_specs = plugin:discoverContextExternalButtons("wikipedia", {
					word = title,
					definition = intro,
					result = result,
					results = { result },
					result_index = 1,
					dictionary = meta_text,
					lang = result.lang,
					dict_self = dict_self,
					boxes = boxes,
					ui_highlight = ui_highlight,
					popup = ctx.widget,
				})
			else
				ext_specs = {}
			end
		end
		return CardRenderer.findExternalCandidate(plugin, ext_specs, action_id)
	end

	local function runExternal(candidate, is_hold)
		if type(plugin.runExternalButtonCallback) == "function" then
			return plugin:runExternalButtonCallback(dict_self, candidate, is_hold, false, {
				before_callback = seedSelection,
				close_card = function()
					close_all(true)
				end,
				notify_on_error = true,
				keep_card_on_error = true,
			})
		end
		return true
	end

	local visible_ids = CardRenderer.getCardVisibleActionIds(
		plugin,
		C.WIKIPEDIA_FULLPAGE_ALLOWED_ACTIONS,
		C.WIKIPEDIA_FULLPAGE_DEFAULT_BUTTONS,
		"wikipedia_fullpage"
	)

	local actions = {}
	for _idx, action_id in ipairs(visible_ids) do
		if type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
			local candidate = getExternalCandidate(action_id)
			if candidate then
				local entry = CardRenderer.buildExternalButtonEntry(plugin, action_id, candidate, runExternal)
				entry.label = (entry.spec and entry.spec.text) or candidate.menu_text or candidate.text or action_id:sub(5)
				table.insert(actions, entry)
			end
		else
			local def = spec_by_id[action_id]
			if def then
				local spec = M.resolveActionSpec(plugin, action_id, def.label)
				if def.disabled then
					spec.disabled = true
				end
				table.insert(actions, {
					id = action_id,
					label = def.label,
					spec = spec,
					needs_network = def.needs_network or nil,
					callback = def.callback,
				})
			end
		end
	end

	return actions
end

local function invokeAction(entry, is_hold)
	if not entry then
		return true
	end
	if is_hold then
		if entry.hold_callback then
			return entry.hold_callback()
		end
		return true
	end
	if entry.needs_network then
		local NetworkMgr = require("ui/network/manager")
		NetworkMgr:runWhenOnline(function()
			if entry.callback then
				entry.callback()
			end
		end)
		return true
	end
	if entry.callback then
		return entry.callback()
	end
	return true
end

-- Widget helpers --------------------------------------------------------------

local function freeImages(images)
	if type(images) ~= "table" then
		return
	end
	for _idx, im in ipairs(images) do
		if im.bb and im.bb.free then
			im.bb:free()
		end
		if im.hi_bb and im.hi_bb.free then
			im.hi_bb:free()
		end
		im.bb = nil
		im.hi_bb = nil
	end
end

-- Other-language articles menu: languages configured by the user first (bold),
-- same rule as KOReader's DictQuickLookup:showWikiFullOtherLangsMenu().
local function showOtherLanguagesMenu(self)
	local ButtonDialog = require("ui/widget/buttondialog")
	local result = self.result
	local lang_links = result.lang_links or {}
	local user_langs = {}
	local wiki = self.plugin.ui and self.plugin.ui.wikipedia
	if wiki and type(wiki.getWikiLanguages) == "function" then
		local ok, langs = pcall(wiki.getWikiLanguages, wiki)
		if ok and type(langs) == "table" then
			for _idx, lang in ipairs(langs) do
				user_langs[lang] = true
			end
		end
	end
	local ordered, rest = {}, {}
	for _idx, link in ipairs(lang_links) do
		table.insert(user_langs[link.lang] and ordered or rest, link)
	end
	local nb_user = #ordered
	for _idx, link in ipairs(rest) do
		table.insert(ordered, link)
	end

	local dialog
	local buttons = {}
	for idx, link in ipairs(ordered) do
		local lang, page = link.lang, link["*"]
		table.insert(buttons, {
			{
				text = T("%1: %2", lang, page),
				font_size = 18,
				font_bold = idx <= nb_user,
				align = "left",
				callback = function()
					if dialog then
						UIManager:close(dialog)
					end
					self.on_language(lang, page)
				end,
			},
		})
	end
	if #buttons == 0 then
		table.insert(buttons, {
			{ text = _("No article in any other language"), font_size = 18, align = "left" },
		})
	end
	dialog = ButtonDialog:new({
		width = math.floor(Screen:getWidth() * 0.75),
		shrink_unneeded_width = true,
		buttons = buttons,
	})
	UIManager:show(dialog)
	return true
end

-- Lens: search another Wikipedia article. The summary card that comes back can
-- itself open a new full article on top of this one.
local function showSearchDialog(self)
	local InputDialog = require("ui/widget/inputdialog")
	local dialog
	dialog = InputDialog:new({
		title = _("Search Wikipedia"),
		input = "",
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
					text = _("Search"),
					is_enter_default = true,
					callback = function()
						local query = U.trim(dialog:getInputText() or "")
						if query == "" then
							return
						end
						UIManager:close(dialog)
						self.on_search(query)
					end,
				},
			},
		},
	})
	UIManager:show(dialog)
	if type(dialog.onShowKeyboard) == "function" then
		dialog:onShowKeyboard()
	end
	return true
end

-- "Save as EPUB": same flow as KOReader's native fullpage "Save as EPUB" button.
local function saveAsEpub(self)
	local BD = require("ui/bidi")
	local ConfirmBox = require("ui/widget/confirmbox")
	local InfoMessage = require("ui/widget/infomessage")
	local lfs = require("libs/libkoreader-lfs")
	local util = require("util")
	local result = self.result
	local lang = result.lang
	if type(lang) ~= "string" or lang == "" then
		return true
	end
	local dir
	if G_reader_settings:isTrue("wikipedia_save_in_book_dir") and self.plugin.ui and self.plugin.ui.highlight then
		local last_file = G_reader_settings:readSetting("lastfile")
		dir = last_file and last_file:match("(.*)/")
	end
	if not dir then
		dir = G_reader_settings:readSetting("wikipedia_save_dir")
	end
	if not dir then
		local DictQuickLookup = require("ui/widget/dictquicklookup")
		dir = DictQuickLookup.getWikiSaveEpubDefaultDir()
	end
	if not util.pathExists(dir) then
		lfs.mkdir(dir)
	end
	local filename = (result.word .. "." .. string.upper(lang) .. ".epub")
	filename = util.getSafeFilename(filename, dir):gsub("_", " ")
	local epub_path = dir .. "/" .. filename
	UIManager:show(ConfirmBox:new({
		text = T(_("Save as %1?"), BD.filename(filename)),
		ok_callback = function()
			UIManager:scheduleIn(0.1, function()
				local Wikipedia = require("ui/wikipedia")
				Wikipedia:createEpubWithUI(epub_path, result.word, lang, function(success)
					if not success then
						UIManager:show(InfoMessage:new({
							text = _("Saving Wikipedia article failed or interrupted."),
						}))
						return
					end
					UIManager:show(ConfirmBox:new({
						text = T(_("Article saved to:\n%1\n\nWould you like to read the downloaded article now?"), BD.filepath(epub_path)),
						ok_callback = function()
							self.close_all(true)
							UIManager:scheduleIn(1.0, function()
								UIManager:broadcastEvent(Event:new("SetupShowReader"))
								local ui = self.plugin.ui
								if ui then
									if ui.highlight and ui.highlight.highlight_dialog then
										ui.highlight:onClose()
									end
									ui:onClose()
								end
								require("apps/reader/readerui"):showReader(epub_path)
							end)
						end,
					}))
				end)
			end)
		end,
	}))
	return true
end

local widget_class

local function getWidgetClass()
	if widget_class then
		return widget_class
	end
	local Blitbuffer = require("ffi/blitbuffer")
	local CenterContainer = require("ui/widget/container/centercontainer")
	local Font = require("ui/font")
	local FrameContainer = require("ui/widget/container/framecontainer")
	local Geom = require("ui/geometry")
	local GestureRange = require("ui/gesturerange")
	local HorizontalGroup = require("ui/widget/horizontalgroup")
	local HorizontalSpan = require("ui/widget/horizontalspan")
	local InputContainer = require("ui/widget/container/inputcontainer")
	local LeftContainer = require("ui/widget/container/leftcontainer")
	local LineWidget = require("ui/widget/linewidget")
	local ScrollTextWidget = require("ui/widget/scrolltextwidget")
	local Size = require("ui/size")
	local TextBoxWidget = require("ui/widget/textboxwidget")
	local TextWidget = require("ui/widget/textwidget")
	local VerticalGroup = require("ui/widget/verticalgroup")
	local VerticalSpan = require("ui/widget/verticalspan")
	local time = require("ui/time")
	local ButtonWidgets = requireLocal("modules/button_widgets")
	local PreviewButton = ButtonWidgets.PreviewButton
	local BreadcrumbWord = ButtonWidgets.BreadcrumbWord
	local BreadcrumbIcon = ButtonWidgets.BreadcrumbIcon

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

	local function makeHeaderIconButton(self, icon_file, fallback_icon, btn_w, btn_h, icon_size, align, pad_l, pad_r, callback, hold_callback)
		return PreviewButton:new({
			icon_file = icon_file,
			icon = (not icon_file) and fallback_icon or nil,
			icon_width = icon_size,
			icon_height = icon_size,
			width = btn_w,
			height = btn_h,
			align = align or "center",
			padding_left = pad_l,
			padding_right = pad_r,
			callback = callback,
			hold_callback = hold_callback,
			show_parent = self,
		})
	end

	local function makeScrollBody(self, content_w, body_h, font_size)
		local result = self.result
		local face = (Styles.getDocFontFace and Styles.getDocFontFace(self.plugin, font_size))
			or Font:getFace("cfont", font_size)
		local function buildText(height)
			return ScrollTextWidget:new({
				text = result.definition or "",
				face = face,
				image_alt_face = Font:getFace("cfont", math.max(8, font_size - 4)),
				width = content_w,
				height = height,
				dialog = self,
				justified = (not result.rtl_lang) and G_reader_settings:nilOrTrue("dict_justify"),
				lang = type(result.lang) == "string" and result.lang:lower() or nil,
				para_direction_rtl = result.rtl_lang,
				images = result.images,
				highlight_text_selection = true,
			})
		end
		local tw = buildText(body_h)
		-- ScrollTextWidget can measure a few pixels taller than requested
		-- (scrollbar and text box rounding): shrink once so the whole view fits.
		local excess = tw:getSize().h - body_h
		if excess > 0 then
			tw:free()
			tw = buildText(math.max(Screen:scaleBySize(60), body_h - excess))
		end
		return tw
	end

	-- Kobo footer: natural-width action buttons packed left in user order.
	-- When all active buttons exceed one row (e.g. 600x800 with all actions),
	-- wraps cleanly onto multiple rows so nothing ever overflows `inner_w`.
	-- Returns nil when there are 0 active buttons so callers omit footer chrome.
	local function buildKoboFooter(self, layout, inner_w, pad_l, pad_r, actions, button_face, button_icon_size, button_row_height)
		if #actions == 0 then
			self._footer_row_count = 0
			return nil
		end
		local content_w = math.max(1, inner_w - pad_l - pad_r)
		local compact_icon_size = math.floor(button_icon_size * (layout.button_icon_scale or 1))
		local min_touch = Screen:scaleBySize(44)
		local compact_h = math.max(
			min_touch,
			math.floor(button_row_height * (layout.button_height_scale or 0.78)),
			compact_icon_size + Screen:scaleBySize(4)
		)
		local compact_gap = layout.button_compact_gap or Screen:scaleBySize(12)
		local min_gap = Screen:scaleBySize(4)
		local row_v_gap = Screen:scaleBySize(4)

		local function makeActionBtn(entry, pad_left_override, width_override)
			local spec = entry.spec or {}
			local clamped = width_override ~= nil
			return PreviewButton:new({
				text = spec.text,
				icon = spec.icon,
				icon_file = spec.icon_file,
				face = button_face,
				disabled = spec.disabled,
				width = width_override,
				auto_width = not clamped,
				no_truncate = not clamped,
				height = compact_h,
				icon_width = compact_icon_size,
				icon_height = compact_icon_size,
				padding_left = pad_left_override,
				padding_right = clamped and 0 or nil,
				show_parent = self,
				callback = function()
					return invokeAction(entry, false)
				end,
				hold_callback = entry.hold_callback and function()
					return invokeAction(entry, true)
				end or nil,
			})
		end

		-- Measure every action button once at its natural width.
		local built = {}
		local widths = {}
		local sum_w = 0
		for idx, entry in ipairs(actions) do
			local btn = makeActionBtn(entry, idx == 1 and 0 or nil, nil)
			local sz = btn:getSize()
			local bw = (sz and sz.w) or 0
			if bw > content_w then
				btn:free()
				btn = makeActionBtn(entry, 0, content_w)
				sz = btn:getSize()
				bw = (sz and sz.w) or content_w
			end
			built[idx] = btn
			widths[idx] = bw
			sum_w = sum_w + bw
		end

		local gap_count = math.max(0, #built - 1)
		local fits_single = false
		local single_gap = compact_gap
		if content_w >= sum_w then
			if gap_count == 0 then
				fits_single = true
			else
				local avail_gap = math.floor((content_w - sum_w) / gap_count)
				if avail_gap >= min_gap then
					single_gap = math.min(compact_gap, avail_gap)
					fits_single = true
				end
			end
		end

		if fits_single then
			local row_items = { HorizontalSpan:new({ width = pad_l }) }
			for idx, btn in ipairs(built) do
				if idx > 1 and single_gap > 0 then
					table.insert(row_items, HorizontalSpan:new({ width = single_gap }))
				end
				table.insert(row_items, btn)
			end
			local actions_w = sum_w + single_gap * gap_count
			local leftover = math.max(0, content_w - actions_w)
			if leftover > 0 then
				table.insert(row_items, HorizontalSpan:new({ width = leftover }))
			end
			table.insert(row_items, HorizontalSpan:new({ width = pad_r }))
			self._footer_row_count = 1
			return HorizontalGroup:new(row_items)
		end

		-- Multi-row wrapping: pack left-to-right inside `content_w` with `compact_gap`.
		local wrapped = M.wrapButtonWidths(widths, content_w, compact_gap)
		local rows_vg = { align = "left" }

		for row_idx, indices in ipairs(wrapped) do
			if row_idx > 1 then
				table.insert(rows_vg, VerticalSpan:new({ width = row_v_gap }))
			end
			-- Align the first button of every wrapped row flush with pad_l.
			local first_idx = indices[1]
			if row_idx > 1 then
				built[first_idx]:free()
				local rebuilt = makeActionBtn(actions[first_idx], 0, nil)
				local rsz = rebuilt:getSize()
				if rsz and rsz.w and rsz.w > content_w then
					rebuilt:free()
					rebuilt = makeActionBtn(actions[first_idx], 0, content_w)
					rsz = rebuilt:getSize()
				end
				built[first_idx] = rebuilt
				widths[first_idx] = (rsz and rsz.w) or widths[first_idx]
			end

			local row_w = 0
			local row_items = { HorizontalSpan:new({ width = pad_l }) }
			for pos, idx in ipairs(indices) do
				if pos > 1 and compact_gap > 0 then
					table.insert(row_items, HorizontalSpan:new({ width = compact_gap }))
					row_w = row_w + compact_gap
				end
				table.insert(row_items, built[idx])
				row_w = row_w + widths[idx]
			end

			local filler = math.max(0, content_w - row_w)
			if filler > 0 then
				table.insert(row_items, HorizontalSpan:new({ width = filler }))
			end
			table.insert(row_items, HorizontalSpan:new({ width = pad_r }))
			table.insert(rows_vg, HorizontalGroup:new(row_items))
		end

		self._footer_row_count = #wrapped
		return VerticalGroup:new(rows_vg)
	end

	-- Adaptive cascade breadcrumb matching FloatingDictionaryPopup:makeBreadcrumb().
	-- Older steps are tappable BreadcrumbWord items; the last (current) step is
	-- bold and non-tappable. Truncates from the left with "... -> " when crowded.
	local function makeWikiBreadcrumb(self, layout, max_w, item_height)
		local labels = self.breadcrumb_labels
		if type(labels) ~= "table" or #labels <= 1 or (max_w or 0) <= 0 then
			return nil
		end
		local face = Font:getFace("cfont", layout.breadcrumb_font_size)
		local count = #labels
		local function measure(text, bold)
			local probe = TextWidget:new({ text = tostring(text or ""), face = face, bold = bold })
			local sz = probe:getSize()
			local w = (sz and sz.w) or 0
			probe:free()
			return w
		end
		local arrow_w = measure(C.BREADCRUMB_ARROW_TEXT, false)
		local ellipsis_w = measure(C.BREADCRUMB_ELLIPSIS_TEXT, false)
		local included_from, truncated = M.selectBreadcrumbRange(labels, measure, arrow_w, ellipsis_w, max_w)
		local arrow_color = Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK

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

		local widgets = {}
		if truncated then
			table.insert(widgets, alignItem(TextWidget:new({ text = C.BREADCRUMB_ELLIPSIS_TEXT, face = face })))
			table.insert(widgets, alignItem(TextWidget:new({
				text = C.BREADCRUMB_ARROW_TEXT,
				face = face,
				fgcolor = arrow_color,
			})))
		end
		for i = included_from, count do
			local is_last = (i == count)
			if is_last then
				local last_max_w = (not truncated and included_from == count) and max_w or nil
				if truncated then
					local prefix_w = ellipsis_w + arrow_w
					last_max_w = math.max(1, max_w - prefix_w)
				end
				table.insert(widgets, alignItem(TextWidget:new({
					text = labels[i],
					face = face,
					bold = true,
					max_width = last_max_w,
				})))
			else
				local step_idx = i
				table.insert(widgets, BreadcrumbWord:new({
					text = labels[i],
					face = face,
					bold = false,
					height = (type(item_height) == "number" and item_height > 0) and item_height or nil,
					callback = self.on_breadcrumb and function()
						return self.on_breadcrumb(step_idx)
					end or nil,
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

	-- Shared top utility bar: Translate.svg (other languages) flush left,
	-- optional adaptive cascade breadcrumb in the center slot, X flush right.
	local function buildTopBar(self, pad_l, pad_r, content_w, chrome_icon, chrome_btn_w, chrome_btn_h, layout)
		local plugin = self.plugin
		local lang_icon = resolveBundledIcon(plugin, "Translate")
		local lang_btn = PreviewButton:new({
			icon_file = lang_icon,
			icon = (not lang_icon) and "appbar.menu" or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = nil,
			auto_width = true,
			height = chrome_btn_h,
			padding_left = 0,
			padding_right = math.max(Size.padding.button, chrome_btn_w - chrome_icon),
			callback = function() return showOtherLanguagesMenu(self) end,
			show_parent = self,
		})
		local close_spec = CardRenderer.getPinnedCloseIconInfo(plugin)
		local close_icon_file = (close_spec and close_spec.icon_file) or resolveBundledIcon(plugin, "Close")
		local close_fallback = (close_spec and close_spec.icon) or C.ICON_CLOSE
		local close_btn = makeHeaderIconButton(
			self, close_icon_file, close_fallback, chrome_btn_w, chrome_btn_h, chrome_icon,
			"right", nil, 0,
			function() return self:onClose() end,
			function() return self:onHoldClose() end
		)
		local lang_w = (lang_btn:getSize() and lang_btn:getSize().w) or chrome_btn_w
		local close_w = (close_btn:getSize() and close_btn:getSize().w) or chrome_btn_w
		local gap = Screen:scaleBySize(6)
		local bc_avail_w = math.max(0, content_w - lang_w - close_w - 2 * gap)
		local bc_widget = (layout and bc_avail_w > Screen:scaleBySize(40))
			and makeWikiBreadcrumb(self, layout, bc_avail_w, chrome_btn_h)
			or nil
		self.breadcrumb_widget = bc_widget
		if bc_widget then
			local bc_w = (bc_widget:getSize() and bc_widget:getSize().w) or 0
			local trail_filler = math.max(0, bc_avail_w - bc_w)
			return HorizontalGroup:new({
				HorizontalSpan:new({ width = pad_l }),
				lang_btn,
				HorizontalSpan:new({ width = gap }),
				bc_widget,
				HorizontalSpan:new({ width = trail_filler + gap }),
				close_btn,
				HorizontalSpan:new({ width = pad_r }),
			})
		end
		local top_filler = math.max(0, content_w - lang_w - close_w)
		return HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			lang_btn,
			HorizontalSpan:new({ width = top_filler }),
			close_btn,
			HorizontalSpan:new({ width = pad_r }),
		})
	end

	local function makeLensButton(self, chrome_icon, chrome_btn_w, chrome_btn_h)
		local lens_icon = resolveBundledIcon(self.plugin, "Search")
		return makeHeaderIconButton(
			self, lens_icon, "appbar.search", chrome_btn_w, chrome_btn_h, chrome_icon,
			"right", nil, 0,
			function() return showSearchDialog(self) end
		)
	end

	-- Classic footer: full-width justified rows with vertical dividers between
	-- every button. Wraps onto multiple rows separated by a full-width
	-- horizontal divider whenever all active buttons do not fit on one row.
	-- Returns nil when there are 0 active buttons so callers omit footer chrome.
	local function buildClassicFooter(self, layout, inner_w, actions, button_face, button_icon_size, button_row_height)
		if #actions == 0 then
			self._footer_row_count = 0
			return nil
		end
		local min_touch = Screen:scaleBySize(44)
		local row_h = math.max(min_touch, button_row_height, button_icon_size + Screen:scaleBySize(4))
		local sep_w = layout.button_row_separator_width
		local sep_color = layout.body_separator_color
		local probe_face = button_face or Font:getFace("cfont", C.UI_FONT_SIZE)

		local min_widths = {}
		for idx, entry in ipairs(actions) do
			local spec = entry.spec or {}
			local content_w
			if spec.icon_file or spec.icon then
				content_w = button_icon_size
			else
				local probe = TextWidget:new({
					text = spec.text or entry.label or "",
					face = probe_face,
					bold = true,
				})
				local sz = probe:getSize()
				probe:free()
				content_w = (sz and sz.w) or 0
			end
			min_widths[idx] = math.max(min_touch, content_w + 2 * Size.padding.button)
		end

		local wrapped = M.wrapButtonWidths(min_widths, inner_w, sep_w)
		local rows_vg = { align = "left" }
		for row_idx, indices in ipairs(wrapped) do
			if row_idx > 1 then
				table.insert(rows_vg, LineWidget:new({
					background = sep_color,
					dimen = Geom:new({ w = inner_w, h = sep_w }),
				}))
			end
			local row_mins = {}
			for pos, entry_idx in ipairs(indices) do
				row_mins[pos] = min_widths[entry_idx]
			end
			local row_widths, fits_row = M.distributeJustifyWidths(row_mins, inner_w, sep_w)
			local row_items = {}
			for pos, entry_idx in ipairs(indices) do
				if pos > 1 then
					table.insert(row_items, LineWidget:new({
						background = sep_color,
						dimen = Geom:new({ w = sep_w, h = row_h }),
					}))
				end
				local entry = actions[entry_idx]
				local spec = entry.spec or {}
				table.insert(row_items, PreviewButton:new({
					text = spec.text,
					icon = spec.icon,
					icon_file = spec.icon_file,
					face = button_face,
					disabled = spec.disabled,
					width = row_widths[pos],
					no_truncate = fits_row,
					height = row_h,
					icon_width = button_icon_size,
					icon_height = button_icon_size,
					align = "center",
					show_parent = self,
					callback = function()
						return invokeAction(entry, false)
					end,
					hold_callback = entry.hold_callback and function()
						return invokeAction(entry, true)
					end or nil,
				}))
			end
			table.insert(rows_vg, HorizontalGroup:new(row_items))
		end

		self._footer_row_count = #wrapped
		if #wrapped == 1 then
			return rows_vg[1]
		end
		return VerticalGroup:new(rows_vg)
	end

	-- Layout 2: Classic (independent full-wiki style).
	local function buildClassicLayout(self, inner_w, inner_h, font_size, actions)
		local plugin, result = self.plugin, self.result
		local layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_CLASSIC)
		local pad_l = layout.content_padding_left
		local pad_r = layout.content_padding_right
		local content_w = math.max(C.MIN_CONTENT_WIDTH, inner_w - pad_l - pad_r)
		local sep_h = layout.button_row_separator_width
		local sep_color = layout.body_separator_color
		local button_face, button_icon_size, button_row_height = CardRenderer.getButtonMetrics(plugin, font_size)

		local min_touch = Screen:scaleBySize(44)
		local chrome_icon = math.min(Screen:scaleBySize(26), button_icon_size)
		local chrome_btn_w = math.max(min_touch, chrome_icon + Size.padding.button)
		local chrome_btn_h = min_touch

		local top_bar = buildTopBar(self, pad_l, pad_r, content_w, chrome_icon, chrome_btn_w, chrome_btn_h, layout)

		-- Classic title row: bold upright title + uppercase italic source underneath on left, search lens on right.
		local lens_btn = makeLensButton(self, chrome_icon, chrome_btn_w, chrome_btn_h)
		local lens_sz = lens_btn:getSize()
		local lens_w = (lens_sz and lens_sz.w) or chrome_btn_w
		local lens_h = (lens_sz and lens_sz.h) or chrome_btn_h
		local title_gap = Screen:scaleBySize(8)
		local word_max_w = math.max(Screen:scaleBySize(60), content_w - lens_w - title_gap)

		local title_size = math.max(18, math.floor(font_size * 1.18 + 0.5))
		local title_face, title_is_bold = Styles.getDocFontFace(plugin, title_size, true, false)
		local word_widget = TextWidget:new({
			text = result.word or "",
			face = title_face,
			bold = not title_is_bold,
			max_width = word_max_w,
		})

		local meta_text = M.toUpperUtf8(result.dict or _("Wikipedia"))
		self._meta_text = meta_text
		local meta_size = math.max(12, math.floor(font_size * 0.78 + 0.5))
		local meta_face, meta_exact = Styles.getDocFontFace(plugin, meta_size, false, true)
		if not meta_exact then
			local ok_i, italic_face = pcall(Font.getFace, Font, "NotoSans-Italic.ttf", meta_size)
			if ok_i and italic_face then
				meta_face = italic_face
			end
		end
		local meta_widget = TextWidget:new({
			text = meta_text,
			face = meta_face,
			bold = false,
			fgcolor = Blitbuffer.COLOR_BLACK,
			max_width = word_max_w,
		})

		local title_stack = VerticalGroup:new({
			align = "left",
			word_widget,
			VerticalSpan:new({ width = Screen:scaleBySize(2) }),
			meta_widget,
		})
		local title_stack_h = (title_stack:getSize() and title_stack:getSize().h) or lens_h
		local title_row_h = math.max(title_stack_h, lens_h)
		local title_box = LeftContainer:new({
			dimen = Geom:new({ w = word_max_w, h = title_row_h }),
			title_stack,
		})
		local title_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			title_box,
			HorizontalSpan:new({ width = title_gap }),
			centerVertically(lens_btn, lens_h, title_row_h),
			HorizontalSpan:new({ width = pad_r }),
		})

		-- Classic gray divider under the title + source block.
		local title_sep_top = VerticalSpan:new({ width = Screen:scaleBySize(6) })
		local title_sep = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LineWidget:new({
				dimen = Geom:new({ w = content_w, h = sep_h }),
				background = sep_color,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local word_to_body_span = VerticalSpan:new({ width = Size.padding.large })

		-- Classic full-width footer with vertical dividers between every button.
		local footer = buildClassicFooter(
			self, layout, inner_w,
			actions, button_face, button_icon_size, button_row_height
		)
		self.footer_widget = footer
		local body_to_footer_gap = footer and VerticalSpan:new({ width = layout.text_button_gap }) or nil
		local footer_sep = footer and LineWidget:new({
			dimen = Geom:new({ w = inner_w, h = sep_h }),
			background = sep_color,
		}) or nil

		local pad_top = VerticalSpan:new({ width = layout.panel_padding_top })
		local pad_bottom = VerticalSpan:new({ width = layout.panel_padding_bottom })

		local fixed_h = pad_top:getSize().h
			+ top_bar:getSize().h
			+ title_row:getSize().h
			+ title_sep_top:getSize().h
			+ sep_h
			+ word_to_body_span:getSize().h
			+ (footer and (body_to_footer_gap:getSize().h + sep_h + footer:getSize().h) or 0)
			+ pad_bottom:getSize().h

		local body_h = math.max(1, inner_h - fixed_h)
		self.text_widget = makeScrollBody(self, content_w, body_h, font_size)
		local actual_body_h = self.text_widget:getSize().h
		local slack = math.max(0, inner_h - fixed_h - actual_body_h)

		local rows = {
			align = "left",
			pad_top,
			top_bar,
			title_row,
			title_sep_top,
			title_sep,
			word_to_body_span,
			FrameContainer:new({
				bordersize = 0,
				padding = 0,
				padding_left = pad_l,
				padding_right = pad_r,
				self.text_widget,
			}),
		}
		if slack > 0 then
			table.insert(rows, VerticalSpan:new({ width = slack }))
		end
		if footer then
			table.insert(rows, body_to_footer_gap)
			table.insert(rows, footer_sep)
			table.insert(rows, footer)
		end
		table.insert(rows, pad_bottom)
		return VerticalGroup:new(rows)
	end

	-- Layout 3: Kobo Compact (independent full-wiki style).
	-- Single unified header row with no separate top utility bar:
	--   [languages] [bold-italic title] [action buttons] [EPUB] [lens] [X]
	-- When the action buttons + EPUB do not fit beside the title on Row 1,
	-- they wrap cleanly onto Row 2+ below while languages, title, lens and X
	-- stay anchored on Row 1. Omits the bottom footer bar.
	local function buildKoboCompactLayout(self, inner_w, inner_h, font_size, actions)
		local plugin, result = self.plugin, self.result
		local layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO_COMPACT)
		local pad_l = layout.content_padding_left
		local pad_r = layout.content_padding_right
		local content_w = math.max(C.MIN_CONTENT_WIDTH, inner_w - pad_l - pad_r)
		local sep_h = layout.button_row_separator_width
		local sep_color = layout.body_separator_color
		local button_face, button_icon_size, button_row_height = CardRenderer.getButtonMetrics(plugin, font_size)

		local min_touch = Screen:scaleBySize(44)
		local chrome_icon = math.min(Screen:scaleBySize(26), button_icon_size)
		local compact_icon_size = math.floor(button_icon_size * (layout.button_icon_scale or 1))
		local compact_h = math.max(
			min_touch,
			math.floor(button_row_height * (layout.button_height_scale or 0.78)),
			compact_icon_size + Screen:scaleBySize(4)
		)
		local button_gap = layout.button_compact_gap or Screen:scaleBySize(6)
		local lang_gap = Screen:scaleBySize(6)
		local header_gap = Screen:scaleBySize(8)
		local chrome_gap = button_gap
		local row_v_gap = Screen:scaleBySize(4)

		-- Fixed Row-1 chrome: languages flush left, lens + X flush right.
		local lang_icon = resolveBundledIcon(plugin, "Translate")
		local lang_btn = PreviewButton:new({
			icon_file = lang_icon,
			icon = (not lang_icon) and "appbar.menu" or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = nil,
			auto_width = true,
			height = compact_h,
			padding_left = 0,
			padding_right = Size.padding.button,
			callback = function() return showOtherLanguagesMenu(self) end,
			show_parent = self,
		})
		local lens_icon = resolveBundledIcon(plugin, "Search")
		local lens_btn = PreviewButton:new({
			icon_file = lens_icon,
			icon = (not lens_icon) and "appbar.search" or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = nil,
			auto_width = true,
			height = compact_h,
			padding_left = Size.padding.button,
			padding_right = Size.padding.button,
			callback = function() return showSearchDialog(self) end,
			show_parent = self,
		})
		local close_spec = CardRenderer.getPinnedCloseIconInfo(plugin)
		local close_icon_file = (close_spec and close_spec.icon_file) or resolveBundledIcon(plugin, "Close")
		local close_fallback = (close_spec and close_spec.icon) or C.ICON_CLOSE
		local close_btn = PreviewButton:new({
			icon_file = close_icon_file,
			icon = (not close_icon_file) and close_fallback or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = nil,
			auto_width = true,
			height = compact_h,
			padding_left = Size.padding.button,
			padding_right = 0,
			callback = function() return self:onClose() end,
			hold_callback = function() return self:onHoldClose() end,
			show_parent = self,
		})

		local lang_sz = lang_btn:getSize()
		local lang_w = (lang_sz and lang_sz.w) or chrome_icon
		local lang_h = (lang_sz and lang_sz.h) or compact_h
		local lens_sz = lens_btn:getSize()
		local lens_w = (lens_sz and lens_sz.w) or chrome_icon
		local lens_h = (lens_sz and lens_sz.h) or compact_h
		local close_sz = close_btn:getSize()
		local close_w = (close_sz and close_sz.w) or chrome_icon
		local close_h = (close_sz and close_sz.h) or compact_h

		local header_entries = actions

		local function makeHeaderBtn(entry, pad_left_override, width_override)
			local spec = entry.spec or {}
			local clamped = width_override ~= nil
			return PreviewButton:new({
				text = spec.text,
				icon = spec.icon,
				icon_file = spec.icon_file,
				face = button_face,
				disabled = spec.disabled,
				width = width_override,
				auto_width = not clamped,
				no_truncate = not clamped,
				height = compact_h,
				icon_width = compact_icon_size,
				icon_height = compact_icon_size,
				padding_left = pad_left_override,
				padding_right = clamped and 0 or nil,
				show_parent = self,
				callback = function()
					return invokeAction(entry, false)
				end,
				hold_callback = entry.hold_callback and function()
					return invokeAction(entry, true)
				end or nil,
			})
		end

		local built = {}
		local widths = {}
		local sum_btns_w = 0
		for idx, entry in ipairs(header_entries) do
			local btn = makeHeaderBtn(entry, nil, nil)
			local sz = btn:getSize()
			local bw = (sz and sz.w) or 0
			if bw > content_w then
				btn:free()
				btn = makeHeaderBtn(entry, 0, content_w)
				sz = btn:getSize()
				bw = (sz and sz.w) or content_w
			end
			built[idx] = btn
			widths[idx] = bw
			sum_btns_w = sum_btns_w + bw
		end

		local title_size = math.max(20, math.floor(font_size * 1.35 + 0.5))
		local title_face, title_exact = Styles.getDocFontFace(plugin, title_size, true, true)
		local title_is_bold = title_exact
		if not title_exact then
			local ok_bi, bi_face = pcall(Font.getFace, Font, "NotoSans-BoldItalic.ttf", title_size)
			if ok_bi and bi_face then
				title_face = bi_face
				title_is_bold = true
			end
		end

		local word_probe = TextWidget:new({
			text = result.word or "",
			face = title_face,
			bold = not title_is_bold,
		})
		local word_probe_sz = word_probe:getSize()
		local word_natural_w = (word_probe_sz and word_probe_sz.w) or 0
		word_probe:free()

		local left_chrome_w = lang_w + lang_gap
		local right_chrome_w = lens_w + chrome_gap + close_w
		local row1_avail_w = math.max(1, content_w - left_chrome_w - right_chrome_w)
		-- Include the gap between the last button (EPUB) and the lens button.
		local gap_count = #built

		local fits_single, single_gap = M.shouldPackCompactHeaderSingleRow(
			word_natural_w, sum_btns_w, gap_count, row1_avail_w, header_gap, button_gap
		)

		local header_block
		if fits_single then
			local btns_group = nil
			local btns_w = 0
			local btns_h = 0
			local lens_slot_gap = 0
			if #built > 0 then
				local packed = {}
				for idx, btn in ipairs(built) do
					if idx > 1 and single_gap > 0 then
						table.insert(packed, HorizontalSpan:new({ width = single_gap }))
					end
					table.insert(packed, btn)
				end
				btns_group = HorizontalGroup:new(packed)
				local btns_sz = btns_group:getSize()
				btns_w = (btns_sz and btns_sz.w) or (sum_btns_w + single_gap * math.max(0, #built - 1))
				btns_h = (btns_sz and btns_sz.h) or compact_h
				lens_slot_gap = single_gap
			end

			local word_slot_w = math.max(0, row1_avail_w - btns_w - lens_slot_gap - header_gap)
			local word_widget = TextWidget:new({
				text = result.word or "",
				face = title_face,
				bold = not title_is_bold,
				max_width = math.max(1, word_slot_w),
			})
			local word_h = (word_widget:getSize() and word_widget:getSize().h) or compact_h
			local row_h = math.max(lang_h, word_h, btns_h, lens_h, close_h)

			local row_items = {
				HorizontalSpan:new({ width = pad_l }),
				centerVertically(lang_btn, lang_h, row_h),
				HorizontalSpan:new({ width = lang_gap }),
				LeftContainer:new({
					dimen = Geom:new({ w = word_slot_w, h = row_h }),
					word_widget,
				}),
				HorizontalSpan:new({ width = header_gap }),
			}
			if btns_group then
				table.insert(row_items, centerVertically(btns_group, btns_h, row_h))
				if lens_slot_gap > 0 then
					table.insert(row_items, HorizontalSpan:new({ width = lens_slot_gap }))
				end
			end
			table.insert(row_items, centerVertically(lens_btn, lens_h, row_h))
			if chrome_gap > 0 then
				table.insert(row_items, HorizontalSpan:new({ width = chrome_gap }))
			end
			table.insert(row_items, centerVertically(close_btn, close_h, row_h))
			table.insert(row_items, HorizontalSpan:new({ width = pad_r }))
			header_block = HorizontalGroup:new(row_items)
			self._header_button_rows = (#built > 0) and 1 or 0
		else
			-- Overflow: Row 1 keeps languages + bold-italic title (bounded so it
			-- never overlaps) + lens + X; Row 2+ packs action buttons + EPUB
			-- left-aligned inside content_w.
			local word_max_w = math.max(1, row1_avail_w - header_gap)
			local word_widget = TextWidget:new({
				text = result.word or "",
				face = title_face,
				bold = not title_is_bold,
				max_width = word_max_w,
			})
			local word_h = (word_widget:getSize() and word_widget:getSize().h) or compact_h
			local row1_h = math.max(lang_h, word_h, lens_h, close_h)
			local row1_items = {
				HorizontalSpan:new({ width = pad_l }),
				centerVertically(lang_btn, lang_h, row1_h),
				HorizontalSpan:new({ width = lang_gap }),
				LeftContainer:new({
					dimen = Geom:new({ w = word_max_w, h = row1_h }),
					word_widget,
				}),
				HorizontalSpan:new({ width = header_gap }),
				centerVertically(lens_btn, lens_h, row1_h),
			}
			if chrome_gap > 0 then
				table.insert(row1_items, HorizontalSpan:new({ width = chrome_gap }))
			end
			table.insert(row1_items, centerVertically(close_btn, close_h, row1_h))
			table.insert(row1_items, HorizontalSpan:new({ width = pad_r }))
			local row1 = HorizontalGroup:new(row1_items)

			local wrapped = M.wrapButtonWidths(widths, content_w, button_gap)
			local header_vg = {
				align = "left",
				row1,
			}
			for _row_idx, indices in ipairs(wrapped) do
				table.insert(header_vg, VerticalSpan:new({ width = row_v_gap }))
				local first_idx = indices[1]
				built[first_idx]:free()
				local rebuilt = makeHeaderBtn(header_entries[first_idx], 0, nil)
				local rsz = rebuilt:getSize()
				if rsz and rsz.w and rsz.w > content_w then
					rebuilt:free()
					rebuilt = makeHeaderBtn(header_entries[first_idx], 0, content_w)
					rsz = rebuilt:getSize()
				end
				built[first_idx] = rebuilt
				widths[first_idx] = (rsz and rsz.w) or widths[first_idx]

				local row_w = 0
				local row_items = { HorizontalSpan:new({ width = pad_l }) }
				for pos, idx in ipairs(indices) do
					if pos > 1 and button_gap > 0 then
						table.insert(row_items, HorizontalSpan:new({ width = button_gap }))
						row_w = row_w + button_gap
					end
					table.insert(row_items, built[idx])
					row_w = row_w + widths[idx]
				end
				local filler = math.max(0, content_w - row_w)
				if filler > 0 then
					table.insert(row_items, HorizontalSpan:new({ width = filler }))
				end
				table.insert(row_items, HorizontalSpan:new({ width = pad_r }))
				table.insert(header_vg, HorizontalGroup:new(row_items))
			end
			header_block = VerticalGroup:new(header_vg)
			self._header_button_rows = #wrapped
		end
		self._has_top_bar = false
		self._header_single_row = fits_single
		self.header_buttons_widget = header_block
		self.footer_widget = nil
		self._footer_row_count = 0

		-- Light-gray hairline divider below the compact header block.
		local header_sep_top = VerticalSpan:new({ width = layout.header_separator_gap_top or Screen:scaleBySize(6) })
		local header_sep = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LineWidget:new({
				dimen = Geom:new({ w = content_w, h = sep_h }),
				background = sep_color,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local word_to_body_span = VerticalSpan:new({ width = Size.padding.large })

		-- Small italic source citation at the bottom of the reading area (no footer bar).
		local meta_size = math.max(12, math.floor(font_size * 0.72 + 0.5))
		local meta_face, meta_exact = Styles.getDocFontFace(plugin, meta_size, false, true)
		if not meta_exact then
			local ok_i, italic_face = pcall(Font.getFace, Font, "NotoSans-Italic.ttf", meta_size)
			if ok_i and italic_face then
				meta_face = italic_face
			end
		end
		local meta_text_w = TextWidget:new({
			text = result.dict or _("Wikipedia"),
			face = meta_face,
			bold = false,
			fgcolor = Blitbuffer.COLOR_BLACK,
			max_width = content_w,
		})
		local meta_h = (meta_text_w:getSize() and meta_text_w:getSize().h) or Screen:scaleBySize(16)
		local meta_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LeftContainer:new({
				dimen = Geom:new({ w = content_w, h = meta_h }),
				meta_text_w,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local meta_gap_top = VerticalSpan:new({ width = Screen:scaleBySize(4) })

		local pad_top = VerticalSpan:new({ width = layout.panel_padding_top })
		local pad_bottom = VerticalSpan:new({ width = layout.panel_padding_bottom })

		-- Optional adaptive breadcrumb strip above the unified header row so
		-- Row 1 keeps its full untruncated title + buttons packing untouched.
		local bc_item_h = math.max(Screen:scaleBySize(32), layout.breadcrumb_font_size + Screen:scaleBySize(10))
		local bc_widget = makeWikiBreadcrumb(self, layout, content_w, bc_item_h)
		self.breadcrumb_widget = bc_widget
		local bc_block = nil
		local bc_block_h = 0
		if bc_widget then
			local bc_w = (bc_widget:getSize() and bc_widget:getSize().w) or 0
			local bc_row = HorizontalGroup:new({
				HorizontalSpan:new({ width = pad_l }),
				bc_widget,
				HorizontalSpan:new({ width = math.max(0, content_w - bc_w) }),
				HorizontalSpan:new({ width = pad_r }),
			})
			local bc_sep_gap = VerticalSpan:new({ width = layout.breadcrumb_gap })
			local bc_sep = HorizontalGroup:new({
				HorizontalSpan:new({ width = pad_l }),
				LineWidget:new({
					dimen = Geom:new({ w = content_w, h = sep_h }),
					background = layout.breadcrumb_separator_color,
				}),
				HorizontalSpan:new({ width = pad_r }),
			})
			local bc_bottom = VerticalSpan:new({ width = layout.breadcrumb_bottom_margin })
			bc_block = VerticalGroup:new({
				align = "left",
				bc_row,
				bc_sep_gap,
				bc_sep,
				bc_bottom,
			})
			bc_block_h = bc_block:getSize().h
		end

		local fixed_h = pad_top:getSize().h
			+ bc_block_h
			+ header_block:getSize().h
			+ header_sep_top:getSize().h
			+ sep_h
			+ word_to_body_span:getSize().h
			+ meta_gap_top:getSize().h
			+ meta_row:getSize().h
			+ pad_bottom:getSize().h

		local body_h = math.max(1, inner_h - fixed_h)
		self.text_widget = makeScrollBody(self, content_w, body_h, font_size)
		local actual_body_h = self.text_widget:getSize().h
		local slack = math.max(0, inner_h - fixed_h - actual_body_h)

		local rows = {
			align = "left",
			pad_top,
		}
		if bc_block then
			table.insert(rows, bc_block)
		end
		table.insert(rows, header_block)
		table.insert(rows, header_sep_top)
		table.insert(rows, header_sep)
		table.insert(rows, word_to_body_span)
		table.insert(rows, FrameContainer:new({
			bordersize = 0,
			padding = 0,
			padding_left = pad_l,
			padding_right = pad_r,
			self.text_widget,
		}))
		if slack > 0 then
			table.insert(rows, VerticalSpan:new({ width = slack }))
		end
		table.insert(rows, meta_gap_top)
		table.insert(rows, meta_row)
		table.insert(rows, pad_bottom)
		return VerticalGroup:new(rows)
	end

	-- Layout 4: Kindle (independent full-wiki style, always square).
	-- Top tab bar ([languages] [Wikipedia__] [shared actions...] [EPUB] [X])
	-- with automatic multi-row wrap when many buttons would exceed Row 1,
	-- bold upright wrapping title with search lens (no divider below title),
	-- scrollable article body, hairline-separated source citation at bottom,
	-- and no footer bar.
	local function buildKindleLayout(self, inner_w, inner_h, font_size, actions)
		local plugin, result = self.plugin, self.result
		local layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KINDLE)
		local pad_l = layout.content_padding_left
		local pad_r = layout.content_padding_right
		local content_w = math.max(C.MIN_CONTENT_WIDTH, inner_w - pad_l - pad_r)
		local sep_h = layout.button_row_separator_width
		local sep_color = layout.breadcrumb_separator_color
		local _, button_icon_size = CardRenderer.getButtonMetrics(plugin, font_size)

		local min_touch = Screen:scaleBySize(44)
		local bar_thickness = Screen:scaleBySize(3)
		local bar_gap = Screen:scaleBySize(2)
		local target_bar_h = type(plugin.getKindleTopBarHeight) == "function"
			and Screen:scaleBySize(plugin:getKindleTopBarHeight())
			or Screen:scaleBySize(C.KINDLE_TOP_BAR_HEIGHT_DEFAULT)
		local max_content_h = math.max(Screen:scaleBySize(16), target_bar_h - bar_thickness - bar_gap)
		local base_icon_size = math.min(
			Screen:scaleBySize(26),
			button_icon_size,
			math.max(Screen:scaleBySize(16), max_content_h - Screen:scaleBySize(4))
		)
		local min_icon_size = math.min(base_icon_size, math.max(Screen:scaleBySize(16), base_icon_size - Screen:scaleBySize(4)))

		local chrome_icon = base_icon_size
		local lang_pad_r = math.max(Size.padding.button, Screen:scaleBySize(8))
		local lang_w_est = chrome_icon + lang_pad_r
		local close_btn_w = math.max(min_touch, chrome_icon + Size.padding.button)
		local lang_gap = Screen:scaleBySize(6)
		local close_gap = Screen:scaleBySize(8)
		local row1_avail_w = math.max(Screen:scaleBySize(60), content_w - lang_w_est - lang_gap - close_gap - close_btn_w)

		local kindle_tab_icons = type(plugin.isKindleTabIconsEnabled) == "function" and plugin:isKindleTabIconsEnabled()
		local tabs = M.buildKindleTabSpecs(actions, kindle_tab_icons)

		local function tabHasIcon(tab)
			return tab.icon_file ~= nil or tab.icon ~= nil
		end

		local function measureTabs(tab_font_size, icon_size, icon_slot_w)
			local face = Font:getFace("cfont", tab_font_size)
			local widths = {}
			local sum_w = 0
			local max_h = 0
			local text_h = nil
			local text_baseline = nil
			for idx, tab in ipairs(tabs) do
				if tabHasIcon(tab) then
					local slot_w = math.max(icon_size, icon_slot_w)
					widths[idx] = slot_w
					sum_w = sum_w + slot_w
					max_h = math.max(max_h, icon_size)
				else
					local probe = TextWidget:new({
						text = tab.label or "",
						face = face,
						bold = tab.active and true or false,
					})
					local sz = probe:getSize()
					local pw = (sz and sz.w) or 0
					local ph = (sz and sz.h) or 0
					widths[idx] = pw
					sum_w = sum_w + pw
					max_h = math.max(max_h, ph)
					if not text_h or tab.active then
						text_h = ph
						local ok_bl, bl = pcall(function()
							return probe.getBaseline and probe:getBaseline() or nil
						end)
						text_baseline = (ok_bl and type(bl) == "number" and bl > 0) and bl or nil
					end
					probe:free()
				end
			end
			return {
				face = face,
				widths = widths,
				sum_w = sum_w,
				max_h = max_h,
				text_h = text_h,
				text_baseline = text_baseline,
			}
		end

		local base_font_size = layout.breadcrumb_font_size + 2
		local min_single_font = math.max(12, base_font_size - 2)
		local base_gap = Screen:scaleBySize(18)
		local min_gap = Screen:scaleBySize(8)
		local wrap_gap = Screen:scaleBySize(14)
		local gap_count = math.max(0, #tabs - 1)
		local base_icon_slot_w = math.max(base_icon_size, Screen:scaleBySize(32))

		local function singleRowGap(sum_w)
			if gap_count <= 0 then
				return 0
			end
			local free = math.floor((row1_avail_w - sum_w) / gap_count)
			return math.max(min_gap, math.min(base_gap, free))
		end

		-- Try fitting all tabs cleanly on Row 1 without shrinking below legible size.
		local tab_font_size = base_font_size
		local tab_icon_size = base_icon_size
		local tab_icon_slot_w = base_icon_slot_w
		local m = measureTabs(tab_font_size, tab_icon_size, tab_icon_slot_w)
		local used_gap = singleRowGap(m.sum_w)
		while (tab_font_size > min_single_font or tab_icon_size > min_icon_size or tab_icon_slot_w > tab_icon_size)
			and (m.sum_w + used_gap * gap_count > row1_avail_w) do
			if tab_icon_slot_w > tab_icon_size then
				tab_icon_slot_w = math.max(tab_icon_size, tab_icon_slot_w - Screen:scaleBySize(2))
			else
				if tab_font_size > min_single_font then
					tab_font_size = tab_font_size - 1
				end
				if tab_icon_size > min_icon_size then
					tab_icon_size = math.max(min_icon_size, tab_icon_size - Screen:scaleBySize(2))
					tab_icon_slot_w = tab_icon_size
				end
			end
			m = measureTabs(tab_font_size, tab_icon_size, tab_icon_slot_w)
			used_gap = singleRowGap(m.sum_w)
		end

		local tab_rows
		if m.sum_w + used_gap * gap_count <= row1_avail_w then
			local all_idx = {}
			for idx = 1, #tabs do
				all_idx[idx] = idx
			end
			tab_rows = { all_idx }
		else
			-- Restore full comfortable sizing and wrap cleanly onto Row 2+.
			tab_font_size = base_font_size
			tab_icon_size = base_icon_size
			tab_icon_slot_w = base_icon_slot_w
			used_gap = wrap_gap
			m = measureTabs(tab_font_size, tab_icon_size, tab_icon_slot_w)
			tab_rows = M.packKindleTabRows(m.widths, row1_avail_w, content_w, used_gap)
		end

		local slot_h = math.max(m.max_h + bar_gap + bar_thickness, target_bar_h)
		local icon_offset_y = 0
		if m.text_h and m.text_h > 0 and slot_h > tab_icon_size then
			local text_top = math.floor((slot_h - m.text_h) / 2)
			local baseline = m.text_baseline or (m.text_h * 0.785)
			local optical_h = m.text_h * 0.40
			local text_optical_center = text_top + baseline - optical_h / 2
			icon_offset_y = math.floor(text_optical_center - (slot_h / 2) + 0.5)
		end

		local lang_icon = resolveBundledIcon(plugin, "Translate")
		local lang_btn = PreviewButton:new({
			icon_file = lang_icon,
			icon = (not lang_icon) and "appbar.menu" or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = nil,
			auto_width = true,
			height = slot_h,
			icon_offset_y = icon_offset_y,
			padding_left = 0,
			padding_right = lang_pad_r,
			callback = function() return showOtherLanguagesMenu(self) end,
			show_parent = self,
		})
		local close_spec = CardRenderer.getPinnedCloseIconInfo(plugin)
		local close_icon_file = (close_spec and close_spec.icon_file) or resolveBundledIcon(plugin, "Close")
		local close_fallback = (close_spec and close_spec.icon) or C.ICON_CLOSE
		local close_btn = PreviewButton:new({
			icon_file = close_icon_file,
			icon = (not close_icon_file) and close_fallback or nil,
			icon_width = chrome_icon,
			icon_height = chrome_icon,
			width = close_btn_w,
			height = slot_h,
			icon_offset_y = icon_offset_y,
			align = "right",
			padding_right = 0,
			callback = function() return self:onClose() end,
			hold_callback = function() return self:onHoldClose() end,
			show_parent = self,
		})
		local actual_lang_w = (lang_btn:getSize() and lang_btn:getSize().w) or lang_w_est
		local actual_close_w = (close_btn:getSize() and close_btn:getSize().w) or close_btn_w
		local actual_row1_avail_w = math.max(1, content_w - actual_lang_w - lang_gap - close_gap - actual_close_w)

		local active_color = layout.tab_active_color or Blitbuffer.COLOR_BLACK
		local inactive_color = layout.tab_inactive_color or Blitbuffer.COLOR_BLACK
		local disabled_color = layout.tab_disabled_color or Blitbuffer.COLOR_GRAY
		local inactive_icon_dim = layout.tab_inactive_icon_dim == true

		local function makeTabWidget(tab_idx, max_slot_w)
			local tab = tabs[tab_idx]
			local is_disabled = tab.disabled == true
			local cb = (not is_disabled and tab.entry) and function()
				return invokeAction(tab.entry, false)
			end or nil
			if tabHasIcon(tab) then
				local w = math.min(max_slot_w, math.max(tab_icon_size, tab_icon_slot_w))
				return BreadcrumbIcon:new({
					icon_file = tab.icon_file,
					icon = tab.icon,
					icon_width = math.min(tab_icon_size, w),
					icon_height = math.min(tab_icon_size, w),
					width = w,
					height = slot_h,
					offset_y = icon_offset_y,
					underline_thickness = tab.active and bar_thickness or 0,
					underline_gap = bar_gap,
					underline_color = tab.active and active_color or nil,
					dim = is_disabled or ((not tab.active) and inactive_icon_dim),
					callback = cb,
				})
			end
			local fg = tab.active and active_color or (is_disabled and disabled_color or inactive_color)
			if m.widths[tab_idx] > max_slot_w then
				return PreviewButton:new({
					text = tab.label,
					face = m.face,
					bold = tab.active and true or false,
					fgcolor = fg,
					width = max_slot_w,
					height = slot_h,
					no_truncate = false,
					align = "left",
					padding_left = 0,
					padding_right = 0,
					disabled = is_disabled,
					callback = cb,
					show_parent = self,
				})
			end
			return BreadcrumbWord:new({
				text = tab.label,
				face = m.face,
				bold = tab.active and true or false,
				fgcolor = fg,
				height = slot_h,
				underline_thickness = tab.active and bar_thickness or 0,
				underline_gap = bar_gap,
				underline_color = tab.active and active_color or nil,
				callback = cb,
			})
		end

		local tab_bar_rows = { align = "left" }
		local row_v_gap = Screen:scaleBySize(2)
		for row_idx, indices in ipairs(tab_rows) do
			if row_idx > 1 then
				table.insert(tab_bar_rows, VerticalSpan:new({ width = row_v_gap }))
			end
			local avail_w = (row_idx == 1) and actual_row1_avail_w or content_w
			local row_tabs_w = 0
			local built_row = {}
			for pos, tab_idx in ipairs(indices) do
				local tw = makeTabWidget(tab_idx, avail_w)
				local tw_w = (tw:getSize() and tw:getSize().w) or m.widths[tab_idx]
				if pos > 1 and used_gap > 0 then
					table.insert(built_row, HorizontalSpan:new({ width = used_gap }))
					row_tabs_w = row_tabs_w + used_gap
				end
				table.insert(built_row, tw)
				row_tabs_w = row_tabs_w + tw_w
			end
			local filler = math.max(0, avail_w - row_tabs_w)
			local row_items = { HorizontalSpan:new({ width = pad_l }) }
			if row_idx == 1 then
				table.insert(row_items, lang_btn)
				table.insert(row_items, HorizontalSpan:new({ width = lang_gap }))
			end
			for _i, w_item in ipairs(built_row) do
				table.insert(row_items, w_item)
			end
			if filler > 0 then
				table.insert(row_items, HorizontalSpan:new({ width = filler }))
			end
			if row_idx == 1 then
				table.insert(row_items, HorizontalSpan:new({ width = close_gap }))
				table.insert(row_items, close_btn)
			end
			table.insert(row_items, HorizontalSpan:new({ width = pad_r }))
			table.insert(tab_bar_rows, HorizontalGroup:new(row_items))
		end

		local tab_bar = (#tab_rows == 1) and tab_bar_rows[1] or VerticalGroup:new(tab_bar_rows)
		self._kindle_tab_rows = #tab_rows
		self._has_top_bar = true
		self.kindle_tabs_widget = tab_bar
		self.footer_widget = nil
		self._footer_row_count = 0

		local pad_top_h = math.min(Screen:scaleBySize(4), math.max(0, math.floor(target_bar_h * 0.1)))
		local sep_gap_top_h = math.min(layout.breadcrumb_gap, math.max(1, math.floor(target_bar_h * 0.1)))
		local pad_top = VerticalSpan:new({ width = pad_top_h })
		local top_sep_gap = VerticalSpan:new({ width = sep_gap_top_h })
		local top_sep = LineWidget:new({
			dimen = Geom:new({ w = inner_w, h = sep_h }),
			background = sep_color,
		})
		local top_sep_bottom = VerticalSpan:new({ width = math.max(layout.breadcrumb_bottom_margin, Screen:scaleBySize(8)) })

		-- Optional adaptive breadcrumb strip directly above Kindle's tab bar
		-- (mirrors FloatingDictionaryPopup: tabs stay intact underneath).
		local bc_item_h = math.max(Screen:scaleBySize(30), layout.breadcrumb_font_size + Screen:scaleBySize(10))
		local bc_widget = makeWikiBreadcrumb(self, layout, content_w, bc_item_h)
		self.breadcrumb_widget = bc_widget
		local bc_block = nil
		local bc_block_h = 0
		if bc_widget then
			local bc_w = (bc_widget:getSize() and bc_widget:getSize().w) or 0
			bc_block = VerticalGroup:new({
				align = "left",
				HorizontalGroup:new({
					HorizontalSpan:new({ width = pad_l }),
					bc_widget,
					HorizontalSpan:new({ width = math.max(0, content_w - bc_w) }),
					HorizontalSpan:new({ width = pad_r }),
				}),
				VerticalSpan:new({ width = layout.breadcrumb_gap }),
			})
			bc_block_h = bc_block:getSize().h
		end

		-- Kindle title row: bold upright headword wrapping cleanly on left (no
		-- truncation or overlap with long titles), search lens flush right,
		-- and no divider rule beneath the title.
		local lens_icon_size = math.min(Screen:scaleBySize(26), button_icon_size)
		local lens_btn_w = math.max(min_touch, lens_icon_size + Size.padding.button)
		local lens_btn = makeLensButton(self, lens_icon_size, lens_btn_w, min_touch)
		local lens_sz = lens_btn:getSize()
		local lens_w = (lens_sz and lens_sz.w) or lens_btn_w
		local lens_h = (lens_sz and lens_sz.h) or min_touch
		local title_gap = Screen:scaleBySize(8)
		local word_max_w = math.max(Screen:scaleBySize(60), content_w - lens_w - title_gap)

		local title_size = math.max(18, font_size)
		local title_face, title_is_bold = Styles.getDocFontFace(plugin, title_size, true, false)
		local article_lang = type(result.lang) == "string" and result.lang:lower() or nil
		local word_widget = TextBoxWidget:new({
			text = result.word or "",
			face = title_face,
			bold = not title_is_bold,
			width = word_max_w,
			lang = article_lang,
			para_direction_rtl = result.rtl_lang,
		})
		local word_h = (word_widget:getSize() and word_widget:getSize().h) or lens_h
		local max_title_h = math.max(lens_h, math.floor(inner_h * 0.25))
		if word_h > max_title_h then
			word_widget:free()
			word_widget = TextBoxWidget:new({
				text = result.word or "",
				face = title_face,
				bold = not title_is_bold,
				width = word_max_w,
				height = max_title_h,
				height_adjust = true,
				height_overflow_show_ellipsis = true,
				lang = article_lang,
				para_direction_rtl = result.rtl_lang,
			})
			word_h = (word_widget:getSize() and word_widget:getSize().h) or max_title_h
		end
		local title_row_h = math.max(word_h, lens_h)
		local title_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			centerVertically(word_widget, word_h, title_row_h),
			HorizontalSpan:new({ width = title_gap }),
			centerVertically(lens_btn, lens_h, title_row_h),
			HorizontalSpan:new({ width = pad_r }),
		})
		local title_to_body_span = VerticalSpan:new({ width = Screen:scaleBySize(6) })

		-- Kindle source citation at the bottom: hairline rule above a small
		-- plain upright byline, flush left, with no footer bar.
		local meta_size = math.max(12, math.floor(font_size * 0.72 + 0.5))
		local meta_face = Styles.getDocFontFace(plugin, meta_size, false, false)
		local meta_text_w = TextWidget:new({
			text = result.dict or _("Wikipedia"),
			face = meta_face,
			bold = false,
			fgcolor = Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
			max_width = content_w,
		})
		local meta_h = (meta_text_w:getSize() and meta_text_w:getSize().h) or Screen:scaleBySize(16)
		local meta_sep_h = math.max(1, Screen:scaleBySize(1))
		local meta_gap_top = VerticalSpan:new({ width = Screen:scaleBySize(6) })
		local meta_sep = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LineWidget:new({
				dimen = Geom:new({ w = content_w, h = meta_sep_h }),
				background = layout.body_separator_color,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local meta_sep_gap = VerticalSpan:new({ width = Screen:scaleBySize(6) })
		local meta_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LeftContainer:new({
				dimen = Geom:new({ w = content_w, h = meta_h }),
				meta_text_w,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local pad_bottom = VerticalSpan:new({ width = layout.panel_padding_bottom })

		local fixed_h = pad_top:getSize().h
			+ bc_block_h
			+ tab_bar:getSize().h
			+ top_sep_gap:getSize().h
			+ sep_h
			+ top_sep_bottom:getSize().h
			+ title_row:getSize().h
			+ title_to_body_span:getSize().h
			+ meta_gap_top:getSize().h
			+ meta_sep_h
			+ meta_sep_gap:getSize().h
			+ meta_row:getSize().h
			+ pad_bottom:getSize().h

		local body_h = math.max(1, inner_h - fixed_h)
		self.text_widget = makeScrollBody(self, content_w, body_h, font_size)
		local actual_body_h = self.text_widget:getSize().h
		local slack = math.max(0, inner_h - fixed_h - actual_body_h)

		local rows = {
			align = "left",
			pad_top,
		}
		if bc_block then
			table.insert(rows, bc_block)
		end
		table.insert(rows, tab_bar)
		table.insert(rows, top_sep_gap)
		table.insert(rows, top_sep)
		table.insert(rows, top_sep_bottom)
		table.insert(rows, title_row)
		table.insert(rows, title_to_body_span)
		table.insert(rows, FrameContainer:new({
			bordersize = 0,
			padding = 0,
			padding_left = pad_l,
			padding_right = pad_r,
			self.text_widget,
		}))
		if slack > 0 then
			table.insert(rows, VerticalSpan:new({ width = slack }))
		end
		table.insert(rows, meta_gap_top)
		table.insert(rows, meta_sep)
		table.insert(rows, meta_sep_gap)
		table.insert(rows, meta_row)
		table.insert(rows, pad_bottom)
		return VerticalGroup:new(rows)
	end

	-- Layout 1: Kobo (independent full-wiki style).
	local function buildKoboLayout(self, inner_w, inner_h, font_size, actions)
		local plugin, result = self.plugin, self.result
		local layout = Styles.getPopupStyleLayout(C.POPUP_STYLE_KOBO)
		local pad_l = layout.content_padding_left
		local pad_r = layout.content_padding_right
		local content_w = math.max(C.MIN_CONTENT_WIDTH, inner_w - pad_l - pad_r)
		local sep_h = layout.button_row_separator_width
		local sep_color = layout.body_separator_color
		local button_face, button_icon_size, button_row_height = CardRenderer.getButtonMetrics(plugin, font_size)

		local min_touch = Screen:scaleBySize(44)
		local chrome_icon = math.min(Screen:scaleBySize(26), button_icon_size)
		local chrome_btn_w = math.max(min_touch, chrome_icon + Size.padding.button)
		local chrome_btn_h = min_touch

		local top_bar = buildTopBar(self, pad_l, pad_r, content_w, chrome_icon, chrome_btn_w, chrome_btn_h, layout)

		-- Kobo title row: bold-italic headword on the left, search lens on the right.
		local lens_btn = makeLensButton(self, chrome_icon, chrome_btn_w, chrome_btn_h)
		local lens_sz = lens_btn:getSize()
		local lens_w = (lens_sz and lens_sz.w) or chrome_btn_w
		local lens_h = (lens_sz and lens_sz.h) or chrome_btn_h
		local title_gap = Screen:scaleBySize(8)
		local word_max_w = math.max(Screen:scaleBySize(60), content_w - lens_w - title_gap)
		local title_size = math.max(20, math.floor(font_size * 1.35 + 0.5))
		local title_face, title_is_bold = Styles.getDocFontFace(plugin, title_size, true, true)
		local word_widget = TextWidget:new({
			text = result.word or "",
			face = title_face,
			bold = not title_is_bold,
			max_width = word_max_w,
		})
		local word_h = (word_widget:getSize() and word_widget:getSize().h) or lens_h
		local title_row_h = math.max(word_h, lens_h)
		local word_box = LeftContainer:new({
			dimen = Geom:new({ w = word_max_w, h = title_row_h }),
			word_widget,
		})
		local title_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			word_box,
			HorizontalSpan:new({ width = title_gap }),
			centerVertically(lens_btn, lens_h, title_row_h),
			HorizontalSpan:new({ width = pad_r }),
		})

		-- Kobo hairline under title (inset to content_w like Kobo dictionary CSS).
		local title_sep_top = VerticalSpan:new({ width = Screen:scaleBySize(4) })
		local title_sep = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LineWidget:new({
				dimen = Geom:new({ w = content_w, h = sep_h }),
				background = sep_color,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local word_to_body_span = VerticalSpan:new({ width = Size.padding.large })

		-- Kobo source citation: small italic at the bottom of the reading area.
		local meta_size = math.max(12, math.floor(font_size * 0.72 + 0.5))
		local meta_face = Styles.getDocFontFace(plugin, meta_size, false, true)
		local meta_text_w = TextWidget:new({
			text = result.dict or _("Wikipedia"),
			face = meta_face,
			bold = false,
			fgcolor = Blitbuffer.COLOR_BLACK,
			max_width = content_w,
		})
		local meta_h = (meta_text_w:getSize() and meta_text_w:getSize().h) or Screen:scaleBySize(16)
		local meta_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad_l }),
			LeftContainer:new({
				dimen = Geom:new({ w = content_w, h = meta_h }),
				meta_text_w,
			}),
			HorizontalSpan:new({ width = pad_r }),
		})
		local meta_gap_top = VerticalSpan:new({ width = Screen:scaleBySize(4) })

		-- Kobo footer: flush hairline separator + compact_left wrapped buttons.
		local footer = buildKoboFooter(
			self, layout, inner_w, pad_l, pad_r,
			actions, button_face, button_icon_size, button_row_height
		)
		self.footer_widget = footer
		local meta_gap_bottom = footer and VerticalSpan:new({ width = layout.text_button_gap }) or nil
		local footer_sep = footer and LineWidget:new({
			dimen = Geom:new({ w = inner_w, h = sep_h }),
			background = sep_color,
		}) or nil

		local pad_top = VerticalSpan:new({ width = layout.panel_padding_top })
		local pad_bottom = VerticalSpan:new({ width = layout.panel_padding_bottom })

		local fixed_h = pad_top:getSize().h
			+ top_bar:getSize().h
			+ title_row:getSize().h
			+ title_sep_top:getSize().h
			+ sep_h
			+ word_to_body_span:getSize().h
			+ meta_gap_top:getSize().h
			+ meta_row:getSize().h
			+ (footer and (meta_gap_bottom:getSize().h + sep_h + footer:getSize().h) or 0)
			+ pad_bottom:getSize().h

		local body_h = math.max(1, inner_h - fixed_h)
		self.text_widget = makeScrollBody(self, content_w, body_h, font_size)
		local actual_body_h = self.text_widget:getSize().h
		local slack = math.max(0, inner_h - fixed_h - actual_body_h)

		local rows = {
			align = "left",
			pad_top,
			top_bar,
			title_row,
			title_sep_top,
			title_sep,
			word_to_body_span,
			FrameContainer:new({
				bordersize = 0,
				padding = 0,
				padding_left = pad_l,
				padding_right = pad_r,
				self.text_widget,
			}),
		}
		if slack > 0 then
			table.insert(rows, VerticalSpan:new({ width = slack }))
		end
		table.insert(rows, meta_gap_top)
		table.insert(rows, meta_row)
		if footer then
			table.insert(rows, meta_gap_bottom)
			table.insert(rows, footer_sep)
			table.insert(rows, footer)
		end
		table.insert(rows, pad_bottom)
		return VerticalGroup:new(rows)
	end

	local Fullpage = InputContainer:extend({
		name = "FloatDictWikiFullpage",
		covers_fullscreen = true,
		-- Supplied by FloatingDictionary:showWikiFullpage():
		plugin = nil,
		result = nil, -- ReaderWikipedia result: word, dict, definition, lang, rtl_lang, images, lang_links
		boxes = nil,
		style_id = nil,
		corner_mode = nil,
		breadcrumb_labels = nil,
		on_breadcrumb = nil,
		on_language = nil, -- function(lang, page)
		on_search = nil, -- function(query)
		on_select = nil, -- function(selected_text, switch_domain, clear_cb)
		on_close = nil, -- function(widget, no_clear)
		close_all = nil, -- function(no_clear)
	})

	function Fullpage:init()
		local plugin = self.plugin
		local sw, sh = Screen:getWidth(), Screen:getHeight()
		self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

		local style_id = self.style_id
			or (type(plugin.getWikipediaFullpageStyle) == "function" and plugin:getWikipediaFullpageStyle())
			or C.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT
		local corner_mode = self.corner_mode
			or (type(plugin.getWikipediaFullpageCorners) == "function" and plugin:getWikipediaFullpageCorners())
			or C.WIKIPEDIA_FULLPAGE_CORNERS_DEFAULT
		self.style_id = style_id
		self.corner_mode = corner_mode

		local raw_border_thickness = (type(plugin.getPopupBorderThickness) == "function" and plugin:getPopupBorderThickness())
			or C.POPUP_BORDER_THICKNESS_DEFAULT
		local geom = M.computeFrameGeometry(sw, sh, style_id, corner_mode, raw_border_thickness)
		local is_rounded = geom.is_rounded
		local radius = geom.radius
		local border_thickness = geom.bordersize
		self.covers_fullscreen = not is_rounded
		self.resolved_radius = radius
		self.frame_geom = geom

		local border_color = Blitbuffer.COLOR_BLACK
		if is_rounded then
			border_color = (type(plugin.getPopupBorderColor) == "function" and plugin:getPopupBorderColor())
				or Blitbuffer.Color8(math.floor((1 - C.POPUP_BORDER_DARKNESS_DEFAULT) * 255 + 0.5))
		end

		local inner_w = geom.inner_w
		local inner_h = geom.inner_h

		local font_size = (type(plugin.getPopupFontSize) == "function" and plugin:getPopupFontSize())
			or G_reader_settings:readSetting("dict_font_size")
			or 20

		local actions = M.buildActions(plugin, {
			result = self.result,
			boxes = self.boxes,
			widget = self,
			close_self = function(no_clear)
				return self:onClose(no_clear)
			end,
			close_all = function(no_clear)
				return self:onHoldClose(no_clear)
			end,
			save_epub = function()
				return saveAsEpub(self)
			end,
		})
		self.actions = actions

		local content_vg
		if style_id == C.POPUP_STYLE_CLASSIC then
			content_vg = buildClassicLayout(self, inner_w, inner_h, font_size, actions)
		elseif style_id == C.POPUP_STYLE_KOBO_COMPACT then
			content_vg = buildKoboCompactLayout(self, inner_w, inner_h, font_size, actions)
		elseif style_id == C.POPUP_STYLE_KINDLE then
			content_vg = buildKindleLayout(self, inner_w, inner_h, font_size, actions)
		else
			content_vg = buildKoboLayout(self, inner_w, inner_h, font_size, actions)
		end

		-- Leave FrameContainer width/height nil so paintTo uses getSize() (which
		-- equals card_w x card_h), keeping CenterContainer and painted bounds in
		-- exact lockstep on all 4 edges.
		self.frame = FrameContainer:new({
			background = Blitbuffer.COLOR_WHITE,
			bordersize = border_thickness,
			color = border_color,
			radius = radius,
			margin = 0,
			padding = 0,
			content_vg,
		})

		if is_rounded then
			self[1] = CenterContainer:new({
				dimen = Geom:new({ w = sw, h = sh }),
				self.frame,
			})
		else
			self[1] = self.frame
		end

		if Device:isTouchDevice() then
			local range = Geom:new({ x = 0, y = 0, w = sw, h = sh })
			local hold_pan_rate = G_reader_settings:readSetting("hold_pan_rate")
			if not hold_pan_rate then
				hold_pan_rate = Screen.low_pan_rate and 5.0 or 30.0
			end
			self.ges_events = {
				HoldStartText = {
					GestureRange:new({
						ges = "hold",
						range = range,
					}),
				},
				HoldPanText = {
					GestureRange:new({
						ges = "hold_pan",
						range = range,
						rate = hold_pan_rate,
					}),
				},
				HoldReleaseText = {
					GestureRange:new({
						ges = "hold_release",
						range = range,
					}),
					args = function(text, hold_duration, pos0, pos1)
						local ui = self.plugin and self.plugin.ui
						if ui and ui.languagesupport and ui.languagesupport:hasActiveLanguagePlugins() and pos0 and pos1 then
							local textbox = self.text_widget and self.text_widget.text_widget
							if textbox and textbox.charlist then
								local improved = ui.languagesupport:improveWordSelection({
									text = text,
									pos0 = pos0,
									pos1 = pos1,
								}, textbox, self.result and self.result.lang)
								if improved and improved.text then
									text = improved.text
								end
							end
						end
						-- One word: short hold Dictionary, long hold (>= 3s) Wikipedia.
						-- Several words: short hold Wikipedia, long hold Dictionary.
						local long_hold = hold_duration ~= nil and hold_duration >= time.s(3)
						self:lookupSelection(text, M.selectionGoesToDictionary(text, long_hold))
					end,
				},
			}
		end
		self:registerKeyEvents()
	end

	function Fullpage:clearSelectionHighlight()
		if self._closed then
			return
		end
		local textbox = self.text_widget and self.text_widget.text_widget
		if textbox and type(textbox.scheduleClearHighlightAndRedraw) == "function" then
			textbox:scheduleClearHighlightAndRedraw()
		end
	end

	function Fullpage:lookupSelection(selected_text, switch_domain)
		if type(selected_text) ~= "string" or U.trim(selected_text) == "" then
			return false
		end
		local close_cb = function()
			self:clearSelectionHighlight()
		end
		if self.on_select then
			self.on_select(selected_text, switch_domain and true or false, close_cb)
			return true
		end
		return false
	end

	function Fullpage:registerKeyEvents()
		if Device:hasKeys() then
			local group = Device.input and Device.input.group
			self.key_events = self.key_events or {}
			if group and group.Back then
				self.key_events.Close = { { group.Back } }
			end
		end
	end

	function Fullpage:onShow()
		UIManager:setDirty(self, function()
			return "ui", self.dimen
		end)
		return true
	end

	function Fullpage:onClose(no_clear)
		if self._closed then
			return true
		end
		self._closed = true
		UIManager:close(self)
		if self.on_close then
			self.on_close(self, no_clear)
		end
		return true
	end

	function Fullpage:onHoldClose(no_clear)
		if self.close_all then
			self.close_all(no_clear)
		else
			self:onClose(no_clear)
		end
		return true
	end

	-- Images are blitbuffers owned by the lookup result (not by the widget tree):
	-- free them exactly once when the window goes away.
	function Fullpage:onCloseWidget()
		local textbox = self.text_widget and self.text_widget.text_widget
		if textbox and type(textbox.unscheduleClearHighlightAndRedraw) == "function" then
			textbox:unscheduleClearHighlightAndRedraw()
		end
		if not self._images_freed then
			self._images_freed = true
			freeImages(self.result and self.result.images)
		end
		UIManager:setDirty(nil, function()
			return "ui", self.dimen
		end)
	end

	widget_class = Fullpage
	return widget_class
end

-- Overridable factory (tests replace it with a lightweight fake).
function M.newWidget(opts)
	return getWidgetClass():new(opts)
end

-- Plugin glue ---------------------------------------------------------------------

function M.attach(FloatingDictionary)

local function runOnline(fn)
	local ok_nm, NetworkMgr = pcall(require, "ui/network/manager")
	if ok_nm and NetworkMgr and type(NetworkMgr.runWhenOnline) == "function" then
		NetworkMgr:runWhenOnline(fn)
	else
		fn()
	end
end

local function closeWidgetQuietly(w, skip_cascade_pop)
	if not w then
		return
	end
	if skip_cascade_pop then
		w._skip_cascade_pop = true
	else
		w._evicted = true
	end
	if type(w.onClose) == "function" then
		w:onClose(true)
	end
end

-- Closes every open full article (top first). `no_clear` skips the delayed
-- reader-highlight clearing, same meaning as DictQuickLookup:onClose(no_clear).
function FloatingDictionary:closeWikiFullpages(no_clear)
	local stack = self._wiki_fullpages
	if stack then
		for i = #stack, 1, -1 do
			local w = stack[i]
			if w and type(w.onClose) == "function" then
				w:onClose(no_clear)
			end
		end
	end
	local root_cb = self._wiki_root_close_callback
	self._wiki_root_close_callback = nil
	if root_cb then
		pcall(root_cb)
	end
	CardRenderer.clearWikiCascadeState(self)
end

-- Jumps back to step `index` in the lightweight wiki cascade trail:
--   * dict step -> restore dictionary cascade_ctx (or re-lookup word)
--   * live wiki_article -> close newer overlays, reveal intact widget/scroll
--   * evicted wiki_article -> close live widgets, re-fetch via LookupWikipedia
--   * wiki_summary -> reopen from short cached text or re-fetch if evicted
function FloatingDictionary:onWikiBreadcrumbSelect(index)
	local trail = self._wiki_cascade
	if type(index) ~= "number" or type(trail) ~= "table" or index < 1 or index >= #trail then
		return true
	end
	local target = trail[index]
	if type(target) ~= "table" then
		return true
	end
	local plugin = self
	local stack = plugin._wiki_fullpages or {}

	local function closeSummaryIfOpen()
		if type(plugin.closeWikipediaPopup) == "function" then
			plugin:closeWikipediaPopup()
		end
		for i = #trail, index + 1, -1 do
			local step = trail[i]
			if type(step) == "table" and step.kind == "wiki_summary" and step.child_close_cb then
				local shared = false
				for j = 1, index do
					if trail[j] and trail[j].child_close_cb == step.child_close_cb then
						shared = true
						break
					end
				end
				local cb = step.child_close_cb
				step.child_close_cb = nil
				if not shared then
					pcall(cb)
				end
			end
		end
	end

	local function buildTruncatedTrail()
		local out = {}
		for i = 1, index do
			out[i] = trail[i]
		end
		return out
	end

	local function indexOfStepInTrail(step)
		if not step then
			return nil
		end
		for i, s in ipairs(trail) do
			if s == step then
				return i
			end
		end
		return nil
	end

	if target.kind == "dict" then
		local root_ctx = plugin._wiki_root_cascade_ctx
		local root_cb = plugin._wiki_root_close_callback
		closeSummaryIfOpen()
		for i = #stack, 1, -1 do
			closeWidgetQuietly(stack[i], false)
		end
		CardRenderer.clearWikiCascadeState(plugin)
		if root_ctx and type(plugin.restoreCascadeContext) == "function" then
			if plugin:restoreCascadeContext(root_ctx, false) then
				return true
			end
		end
		if root_cb then
			pcall(root_cb)
		end
		if type(plugin.lookupSelectedWord) == "function" then
			return plugin:lookupSelectedWord(plugin.ui and plugin.ui.dictionary, target.query or target.word)
		end
		return true
	end

	if target.kind == "wiki_article" then
		local live_pos = nil
		for i = #stack, 1, -1 do
			if stack[i] and stack[i]._wiki_step == target then
				live_pos = i
				break
			end
		end
		if live_pos then
			closeSummaryIfOpen()
			for i = #stack, live_pos + 1, -1 do
				closeWidgetQuietly(stack[i], true)
			end
			plugin._wiki_cascade = buildTruncatedTrail()
			return true
		end
		-- Evicted article: re-fetch cleanly while keeping truncated trail.
		runOnline(function()
			local root_ctx = plugin._wiki_root_cascade_ctx
			local root_cb = plugin._wiki_root_close_callback
			local truncated = buildTruncatedTrail()
			closeSummaryIfOpen()
			for i = #stack, 1, -1 do
				closeWidgetQuietly(stack[i], false)
			end
			plugin._pending_bridge_ctx = {
				wiki_restore_trail = true,
				wiki_trail = truncated,
				cascade_ctx = root_ctx,
				boxes = target.boxes,
			}
			if plugin.ui and plugin.ui.handleEvent then
				plugin.ui:handleEvent(Event:new(
					"LookupWikipedia",
					target.query or target.word,
					target.is_sane ~= false,
					target.boxes,
					true,
					target.lang,
					root_cb
				))
			end
		end)
		return true
	end

	if target.kind == "wiki_summary" then
		local truncated = buildTruncatedTrail()
		local function closeLiveAboveTarget()
			for i = #stack, 1, -1 do
				local w = stack[i]
				local step_idx = indexOfStepInTrail(w and w._wiki_step)
				if not step_idx or step_idx > index then
					closeWidgetQuietly(w, step_idx ~= nil and step_idx > index)
				end
			end
		end
		local function showSummary(cached_result)
			closeSummaryIfOpen()
			closeLiveAboveTarget()
			local has_live_below = #stack > 0
			local close_cb = has_live_below and target.child_close_cb or plugin._wiki_root_close_callback
			plugin._pending_bridge_ctx = {
				wiki_restore_trail = true,
				wiki_trail = truncated,
				cascade_ctx = plugin._wiki_root_cascade_ctx,
				boxes = target.boxes,
				close_callback = close_cb,
				from_wiki_fullpage = has_live_below,
			}
			if cached_result then
				local copy = {
					word = cached_result.word,
					dict = cached_result.dict,
					definition = cached_result.definition,
					lang = cached_result.lang,
					rtl_lang = cached_result.rtl_lang,
				}
				return plugin:showFloatingWikipedia(
					plugin.ui and plugin.ui.wikipedia,
					target.query or target.word,
					{ copy },
					target.boxes,
					close_cb
				)
			end
			if plugin.ui and plugin.ui.handleEvent then
				plugin.ui:handleEvent(Event:new(
					"LookupWikipedia",
					target.query or target.word,
					target.is_sane or false,
					target.boxes,
					false,
					target.lang,
					close_cb
				))
			end
			return true
		end

		if target.cached_summary then
			return showSummary(target.cached_summary)
		end
		runOnline(function()
			showSummary(nil)
		end)
		return true
	end

	return true
end

function FloatingDictionary:showWikiFullpage(wiki_self, word, results, boxes, dict_close_callback)
	local result = type(results) == "table" and results[1] or nil
	if type(result) ~= "table" then
		return true
	end
	local plugin = self
	local bridge = self._pending_bridge_ctx
	self._pending_bridge_ctx = nil
	if (type(boxes) ~= "table" or #boxes == 0) and bridge and bridge.boxes then
		boxes = bridge.boxes
	end
	local cascade_ctx = (bridge and bridge.cascade_ctx) or self._wiki_root_cascade_ctx or nil
	if not dict_close_callback and bridge and bridge.close_callback then
		dict_close_callback = bridge.close_callback
	end

	self:closeWikipediaPopup()
	local active_hl = plugin.ui and plugin.ui.highlight
	if active_hl and active_hl.highlight_dialog then
		local hl_dialog = active_hl.highlight_dialog
		active_hl.highlight_dialog = nil
		pcall(UIManager.close, UIManager, hl_dialog)
	end

	self._wiki_fullpages = self._wiki_fullpages or {}
	local stack = self._wiki_fullpages
	local is_child_of_fullpage = (#stack > 0) or (bridge and bridge.from_wiki_fullpage == true)
	if not is_child_of_fullpage then
		if cascade_ctx and not self._wiki_root_cascade_ctx then
			self._wiki_root_cascade_ctx = cascade_ctx
		end
		if dict_close_callback and not self._wiki_root_close_callback then
			self._wiki_root_close_callback = dict_close_callback
		end
	elseif dict_close_callback and not self._wiki_root_close_callback and #stack == 0 then
		self._wiki_root_close_callback = dict_close_callback
	end

	local base_trail
	local is_restore_trail = bridge and bridge.wiki_restore_trail == true
	if is_restore_trail and type(bridge.wiki_trail) == "table" then
		base_trail = CardRenderer.copyWikiTrail(bridge.wiki_trail)
	elseif bridge and type(bridge.wiki_trail) == "table" then
		base_trail = CardRenderer.copyWikiTrail(bridge.wiki_trail)
	elseif #stack > 0 and type(self._wiki_cascade) == "table" and #self._wiki_cascade > 0 then
		base_trail = CardRenderer.copyWikiTrail(self._wiki_cascade)
	else
		base_trail = CardRenderer.buildWikiTrailFromContext(cascade_ctx, boxes)
	end

	local article_step
	if is_restore_trail and #base_trail > 0 and base_trail[#base_trail].kind == "wiki_article" then
		article_step = base_trail[#base_trail]
		self._wiki_cascade = base_trail
	else
		article_step = CardRenderer.makeWikiArticleStep(word, result, boxes, true)
		self._wiki_cascade = CardRenderer.appendWikiStep(base_trail, article_step)
	end

	-- Cap live full-screen widgets (each may hold decoded image blitbuffers).
	-- Oldest widgets are evicted quietly while their lightweight trail steps
	-- remain in self._wiki_cascade for on-demand re-fetch via breadcrumb.
	local max_live = C.WIKI_FULLPAGE_MAX_LIVE or 2
	while #stack >= max_live do
		local oldest = stack[1]
		if oldest then
			closeWidgetQuietly(oldest, false)
		else
			table.remove(stack, 1)
		end
	end

	local callback_done = false

	local function lookup(query, is_sane, get_fullpage, lang)
		if plugin.ui and plugin.ui.handleEvent then
			plugin._pending_bridge_ctx = {
				boxes = boxes,
				cascade_ctx = plugin._wiki_root_cascade_ctx,
				wiki_trail = CardRenderer.copyWikiTrail(plugin._wiki_cascade),
				from_wiki_fullpage = true,
			}
			plugin.ui:handleEvent(Event:new("LookupWikipedia", query, is_sane, boxes, get_fullpage, lang, nil))
		end
	end

	local show_bc
	if type(plugin.isWikipediaFullpageBreadcrumbsEnabled) == "function" then
		show_bc = plugin:isWikipediaFullpageBreadcrumbsEnabled()
	else
		show_bc = type(plugin.isBreadcrumbsEnabled) ~= "function" or plugin:isBreadcrumbsEnabled()
	end
	local bc_labels, bc_callback
	if show_bc and type(plugin._wiki_cascade) == "table" and #plugin._wiki_cascade > 1 then
		bc_labels = CardRenderer.formatWikiBreadcrumbLabels(plugin._wiki_cascade)
		bc_callback = function(crumb_index)
			return plugin:onWikiBreadcrumbSelect(crumb_index)
		end
	end

	local widget = M.newWidget({
		plugin = plugin,
		result = result,
		boxes = boxes,
		style_id = type(plugin.getWikipediaFullpageStyle) == "function"
			and plugin:getWikipediaFullpageStyle()
			or C.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT,
		corner_mode = type(plugin.getWikipediaFullpageCorners) == "function"
			and plugin:getWikipediaFullpageCorners()
			or C.WIKIPEDIA_FULLPAGE_CORNERS_DEFAULT,
		breadcrumb_labels = bc_labels,
		on_breadcrumb = bc_callback,
		on_language = function(lang, page)
			lookup(page, true, true, lang)
		end,
		on_search = function(query)
			lookup(query, false, false, result.lang)
		end,
		on_select = function(selected_text, switch_domain, clear_cb)
			if not (plugin.ui and plugin.ui.handleEvent) then
				return
			end
			if switch_domain then
				plugin.ui:handleEvent(Event:new("LookupWord", selected_text, nil, nil, nil, nil, clear_cb))
			else
				plugin._pending_bridge_ctx = {
					boxes = boxes,
					cascade_ctx = plugin._wiki_root_cascade_ctx,
					wiki_trail = CardRenderer.copyWikiTrail(plugin._wiki_cascade),
					from_wiki_fullpage = true,
					close_callback = clear_cb,
				}
				plugin.ui:handleEvent(Event:new("LookupWikipedia", selected_text, nil, boxes, false, result.lang, clear_cb))
			end
		end,
		on_close = function(w, no_clear)
			for i = #stack, 1, -1 do
				if stack[i] == w then
					table.remove(stack, i)
					break
				end
			end
			if w._evicted then
				return
			end
			local root_cb = plugin._wiki_root_close_callback
			if w._skip_cascade_pop then
				if dict_close_callback and dict_close_callback ~= root_cb and not callback_done then
					callback_done = true
					pcall(dict_close_callback)
				end
				return
			end
			if #stack > 0 then
				if dict_close_callback and dict_close_callback ~= root_cb and not callback_done then
					callback_done = true
					pcall(dict_close_callback)
				end
				local top_step = stack[#stack]._wiki_step
				if top_step and type(plugin._wiki_cascade) == "table" then
					for i = #plugin._wiki_cascade, 1, -1 do
						if plugin._wiki_cascade[i] == top_step then
							while #plugin._wiki_cascade > i do
								table.remove(plugin._wiki_cascade)
							end
							break
						end
					end
				end
				return
			end
			plugin._wiki_root_close_callback = nil
			if dict_close_callback and not callback_done then
				callback_done = true
				pcall(dict_close_callback)
				if dict_close_callback == root_cb then
					root_cb = nil
				end
			end
			if root_cb then
				pcall(root_cb)
			end
			CardRenderer.clearWikiCascadeState(plugin)
			if not no_clear then
				CardRenderer.clearSession(plugin, plugin.ui and plugin.ui.dictionary, plugin.ui and plugin.ui.highlight)
			end
		end,
		close_all = function(no_clear)
			plugin:closeWikiFullpages(no_clear)
		end,
	})
	widget._wiki_step = article_step
	table.insert(stack, widget)
	UIManager:show(widget)
	return true
end

end

return M
