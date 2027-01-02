local Device = require("device")
local T = require("ffi/util").template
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

local L10n = requireLocal("l10n")
local _ = L10n.gettext
local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")
local Styles = requireLocal("modules/styles")
local FloatingDictionaryPopup = requireLocal("modules/popup_widget")
local Screen = Device.screen

local CardRenderer = {}

function CardRenderer.getButtonMetrics(plugin, popup_font_size)
	local button_scale = popup_font_size / C.UI_FONT_SIZE
	-- Damp icon and row-height scaling relative to text size so icons stay
	-- optically balanced and homogeneous across all four popup styles.
	local icon_scale = math.max(0.92, math.min(1.15, 1 + (button_scale - 1) * 0.4))
	local row_scale = math.max(0.9, math.min(1.2, 1 + (button_scale - 1) * 0.5))
	local button_face = Styles.getDocFontFace(
		plugin,
		math.max(16, math.min(24, math.floor(popup_font_size * 0.9 + 0.5)))
	)
	local button_icon_size = math.floor(Screen:scaleBySize(26 * icon_scale) + 0.5)
	local button_row_height = math.floor(Screen:scaleBySize(46 * row_scale) + 0.5)
	return button_face, button_icon_size, button_row_height
end

function CardRenderer.getPinnedCloseIconInfo(plugin)
	if type(plugin.getActionPinnedIconSpec) == "function" then
		local spec, is_custom = plugin:getActionPinnedIconSpec(C.ACTION_CLOSE_POPUP)
		return spec, is_custom and true or false
	end
	local custom_icon = type(plugin.getActionCustomIcon) == "function"
		and plugin:getActionCustomIcon(C.ACTION_CLOSE_POPUP)
		or nil
	if custom_icon then
		return { icon_file = custom_icon }, true
	end
	local icon_spec = type(plugin.getActionIconSpec) == "function"
		and plugin:getActionIconSpec(C.ACTION_CLOSE_POPUP)
		or nil
	if icon_spec and (icon_spec.icon_file or icon_spec.icon) then
		return icon_spec, false
	end
	return nil, false
end

local function isExternalId(action_id)
	return type(action_id) == "string" and action_id:sub(1, 4) == "ext:"
end

-- Resolves an action icon spec from FloatDict's configured icon/text mode so
-- Translate and Wikipedia cards stay visually coherent with Dictionary.
function CardRenderer.getActionSpec(plugin, action_id, fallback_text)
	if type(plugin.getActionIconSpec) == "function"
		and (C.ACTION_BY_ID[action_id] or isExternalId(action_id)) then
		return plugin:getActionIconSpec(action_id)
	end
	return { text = fallback_text or "?" }
end

-- Returns visible action IDs for a floating card (Translate/Wikipedia) in the
-- effective order configured in Dictionary bar buttons (respecting Inherit from
-- Dictionary or per-context overrides when button_settings is attached).
function CardRenderer.getCardVisibleActionIds(plugin, allowed_ids, fallback_ids, context_id)
	if context_id and type(plugin.getContextVisibleActions) == "function" then
		local out = {}
		for _idx, action in ipairs(plugin:getContextVisibleActions(context_id)) do
			if action and (allowed_ids[action.id] or isExternalId(action.id)) then
				table.insert(out, action.id)
			end
		end
		return out
	end
	if type(plugin.getVisibleActions) == "function" then
		local out = {}
		for _idx, action in ipairs(plugin:getVisibleActions()) do
			if action and (allowed_ids[action.id] or isExternalId(action.id)) then
				table.insert(out, action.id)
			end
		end
		return out
	end
	return fallback_ids
end

function CardRenderer.findExternalCandidate(plugin, specs, action_id)
	if not isExternalId(action_id) or type(specs) ~= "table" then
		return nil
	end
	if type(plugin.getExternalButtonKey) ~= "function" then
		return nil
	end
	local target_key = action_id:sub(5)
	for _idx, candidate in ipairs(specs) do
		if plugin:getExternalButtonKey(candidate) == target_key then
			return candidate
		end
	end
	return nil
end

function CardRenderer.buildExternalButtonEntry(plugin, action_id, candidate, run_fn, kindle_opts)
	local ext_action = type(plugin.getActionById) == "function" and plugin:getActionById(action_id) or nil
	if kindle_opts then
		local custom_lbl = type(plugin.getActionCustomLabel) == "function"
			and plugin:getActionCustomLabel(action_id) or nil
		local tab_label = custom_lbl
			or (ext_action and (ext_action.label or ext_action.short_label))
			or candidate.menu_text or candidate.text or action_id:sub(5)
		return {
			id = action_id,
			label = tab_label,
			icon_file = kindle_opts.icon_file,
			icon = kindle_opts.icon,
			disabled = candidate.disabled or nil,
			callback = function()
				return run_fn(candidate, false)
			end,
		}
	end
	local fallback_lbl = (ext_action and (ext_action.short_label or ext_action.label))
		or candidate.menu_text or candidate.text or action_id:sub(5)
	local spec = CardRenderer.getActionSpec(plugin, action_id, fallback_lbl)
	if candidate.disabled then
		spec.disabled = true
	end
	return {
		id = action_id,
		spec = spec,
		keep_open = true,
		callback = function()
			return run_fn(candidate, false)
		end,
		hold_callback = candidate.hold_callback and function()
			return run_fn(candidate, true)
		end or nil,
	}
end

-- Returns true when a valid text selection (pos0/pos1) is available for
-- Highlight / Add Note actions launched from Translate or Wikipedia cards.
function CardRenderer.hasSelectionPositions(plugin, ui_highlight)
	local hl = (type(ui_highlight) == "table" and ui_highlight) or (plugin.ui and plugin.ui.highlight)
	local sel = (hl and hl.selected_text)
		or (hl and hl.selected_text_backup)
		or (plugin.selection_snapshot and plugin.selection_snapshot.selected_text)
	return type(sel) == "table" and sel.pos0 ~= nil and sel.pos1 ~= nil
end

-- Wraps a Blitbuffer thumbnail in a dedicated ImageWidget using pure "contain"
-- scaling (proportional fit up or down without distortion) inside the target
-- box. When image_size is provided ("small" | "medium" | "large"), max_w is
-- treated as the card's inner content width and max_h as the card height, and
-- the box budget is derived from C.WIKIPEDIA_IMAGE_SIZE_WIDTH_RATIOS and
-- C.WIKIPEDIA_IMAGE_SIZE_RATIOS. Caller retains bb ownership
-- (image_disposable = false) and must free it deterministically on close.
function CardRenderer.buildThumbnailWidget(bb, max_w, max_h, image_size)
	if not bb or type(bb.getWidth) ~= "function" or type(bb.getHeight) ~= "function" then
		return nil
	end
	local bw = tonumber(bb:getWidth()) or 0
	local bh = tonumber(bb:getHeight()) or 0
	if bw <= 0 or bh <= 0 or (max_w or 0) <= 0 or (max_h or 0) <= 0 then
		return nil
	end
	local target_max_w = max_w
	local target_max_h = max_h
	if image_size ~= nil then
		local h_ratio = C.WIKIPEDIA_IMAGE_SIZE_RATIOS[image_size]
			or C.WIKIPEDIA_IMAGE_SIZE_RATIOS[C.WIKIPEDIA_IMAGE_SIZE_DEFAULT]
		local w_ratio = C.WIKIPEDIA_IMAGE_SIZE_WIDTH_RATIOS[image_size]
			or C.WIKIPEDIA_IMAGE_SIZE_WIDTH_RATIOS[C.WIKIPEDIA_IMAGE_SIZE_DEFAULT]
		target_max_w = math.max(1, math.min(max_w, math.floor(max_w * w_ratio)))
		target_max_h = math.max(1, math.floor(max_h * h_ratio))
	end
	local ok_iw, ImageWidget = pcall(require, "ui/widget/imagewidget")
	if not ok_iw or not ImageWidget then
		return nil
	end
	local scale = math.min(target_max_w / bw, target_max_h / bh)
	local target_w = math.max(1, math.min(max_w, math.floor(bw * scale + 0.5)))
	local target_h = math.max(1, math.min(target_max_h, math.floor(bh * scale + 0.5)))
	local ok_w, widget = pcall(ImageWidget.new, ImageWidget, {
		image = bb,
		image_disposable = false,
		alpha = true,
		width = target_w,
		height = target_h,
		scale_factor = 0,
	})
	if ok_w and widget then
		return widget
	end
	return nil
end

-- Lightweight Wikipedia cascade helpers ---------------------------------------
-- Stores only minimal text/query metadata so word -> summary -> article ->
-- article trails stay tiny in RAM (no widgets, no decoded images, no full
-- article HTML/text). Only the last WIKI_CACHE_TEXT_LIMIT summary extracts
-- retain their short text for instant back-navigation; older steps re-fetch.

-- True when a text selection inside a Wikipedia card/article must open the
-- Dictionary (else Wikipedia):
--   1 word:    short hold -> Dictionary, long hold (>= 3s) -> Wikipedia
--   2+ words:  short hold -> Wikipedia,  long hold (>= 3s) -> Dictionary
function CardRenderer.selectionGoesToDictionary(text, long_hold)
	local multi = type(text) == "string" and U.trim(text):find("%s") ~= nil
	return (long_hold and true or false) == multi
end

function CardRenderer.isLongWikiHold(hold_duration)
	if hold_duration == nil then
		return false
	end
	local ok_t, time = pcall(require, "ui/time")
	if ok_t and time and type(time.s) == "function" then
		return hold_duration >= time.s(3)
	end
	return type(hold_duration) == "number" and hold_duration >= 3
end

local function copyShallowBoxes(boxes)
	if type(boxes) ~= "table" or #boxes == 0 then
		return nil
	end
	local out = {}
	for i, b in ipairs(boxes) do
		if type(b) == "table" then
			out[i] = { x = b.x, y = b.y, w = b.w, h = b.h }
		end
	end
	return #out > 0 and out or nil
end

local function normalizeStepWord(s)
	return U.trim(tostring(s or "")):lower()
end

function CardRenderer.copyWikiTrail(trail)
	local out = {}
	if type(trail) ~= "table" then
		return out
	end
	for i, step in ipairs(trail) do
		if type(step) == "table" then
			out[i] = step
		end
	end
	return out
end

function CardRenderer.clearWikiCascadeState(plugin)
	if type(plugin) ~= "table" then
		return
	end
	plugin._wiki_cascade = nil
	plugin._wiki_root_cascade_ctx = nil
	plugin._wiki_root_close_callback = nil
end

function CardRenderer.truncateWikiTextCache(trail, max_cached)
	if type(trail) ~= "table" then
		return
	end
	local limit = max_cached or C.WIKI_CACHE_TEXT_LIMIT or 3
	local kept = 0
	for i = #trail, 1, -1 do
		local step = trail[i]
		if type(step) == "table" and step.kind == "wiki_summary" and step.cached_summary ~= nil then
			kept = kept + 1
			if kept > limit then
				step.cached_summary = nil
			end
		end
	end
end

function CardRenderer.appendWikiStep(trail, step, max_depth, max_cached)
	local out = CardRenderer.copyWikiTrail(trail)
	if type(step) == "table" then
		table.insert(out, step)
	end
	local cap = max_depth or C.WIKI_CASCADE_MAX_DEPTH or 12
	while #out > cap do
		table.remove(out, 1)
	end
	CardRenderer.truncateWikiTextCache(out, max_cached)
	return out
end

function CardRenderer.buildWikiTrailFromContext(cascade_ctx, fallback_boxes)
	local out = {}
	local history = type(cascade_ctx) == "table" and cascade_ctx.cascade_history or nil
	if type(history) ~= "table" then
		return out
	end
	for _, frame in ipairs(history) do
		if type(frame) == "table" then
			local w = U.trim(tostring(frame.word or ""))
			if w ~= "" then
				table.insert(out, {
					kind = "dict",
					word = w,
					query = w,
					boxes = copyShallowBoxes(frame.boxes or fallback_boxes),
				})
			end
		end
	end
	return out
end

function CardRenderer.makeWikiSummaryStep(word, result, boxes, is_sane)
	result = type(result) == "table" and result or {}
	local title = U.trim(tostring(result.word or word or _("Wikipedia")))
	local query = U.trim(tostring(word or title))
	if query == "" then
		query = title
	end
	local lang = type(result.lang) == "string" and result.lang ~= "" and result.lang:lower() or nil
	local def = type(result.definition) == "string" and result.definition or ""
	-- Keep ONLY lightweight scalar fields (never images or lang_links).
	local cached = {
		word = result.word or title,
		dict = result.dict or _("Wikipedia"),
		definition = def,
		lang = lang,
		rtl_lang = result.rtl_lang and true or false,
	}
	return {
		kind = "wiki_summary",
		word = title,
		query = query,
		lang = lang,
		is_sane = is_sane and true or false,
		boxes = copyShallowBoxes(boxes),
		cached_summary = cached,
	}
end

function CardRenderer.makeWikiArticleStep(word, result, boxes, is_sane)
	result = type(result) == "table" and result or {}
	local title = U.trim(tostring(result.word or word or _("Wikipedia")))
	local query = U.trim(tostring(word or title))
	if query == "" then
		query = title
	end
	local lang = type(result.lang) == "string" and result.lang ~= "" and result.lang:lower() or nil
	-- Full article text and images are never retained in history.
	return {
		kind = "wiki_article",
		word = title,
		query = query,
		lang = lang,
		is_sane = (is_sane == nil) and true or (is_sane and true or false),
		boxes = copyShallowBoxes(boxes),
	}
end

-- Formats lightweight cascade steps into concise, self-identifying labels so
-- even after left-truncation ("... -> X -> Y") same-word transitions such as
-- dict -> summary -> article -> article remain unambiguous.
function CardRenderer.formatWikiBreadcrumbLabels(trail)
	local labels = {}
	if type(trail) ~= "table" or #trail == 0 then
		return labels
	end
	local article_langs = {}
	local article_lang_count = 0
	for _, step in ipairs(trail) do
		if type(step) == "table" and step.kind == "wiki_article" and type(step.lang) == "string" and step.lang ~= "" then
			local l = step.lang:lower()
			if not article_langs[l] then
				article_langs[l] = true
				article_lang_count = article_lang_count + 1
			end
		end
	end
	local multi_article_langs = article_lang_count > 1

	local word_kinds = {}
	for _, step in ipairs(trail) do
		if type(step) == "table" then
			local key = normalizeStepWord(step.word)
			if key ~= "" then
				local kinds = word_kinds[key]
				if not kinds then
					kinds = {}
					word_kinds[key] = kinds
				end
				kinds[step.kind or "dict"] = true
			end
		end
	end

	for i, step in ipairs(trail) do
		if type(step) == "table" then
			local word = U.trim(tostring(step.word or ""))
			if word == "" then
				word = _("Wikipedia")
			end
			local key = normalizeStepWord(word)
			local kinds = word_kinds[key] or {}
			local has_other_kind = false
			for k in pairs(kinds) do
				if k ~= (step.kind or "dict") then
					has_other_kind = true
					break
				end
			end
			local label = word
			if step.kind == "wiki_summary" and has_other_kind then
				label = word .. " (" .. _("Wiki") .. ")"
			elseif step.kind == "wiki_article" and type(step.lang) == "string" and step.lang ~= ""
				and (multi_article_langs or has_other_kind) then
				label = word .. " (" .. step.lang:upper() .. ")"
			end
			labels[i] = label
		else
			labels[i] = ""
		end
	end
	return labels
end

-- Mirrors FloatingDictionary:popCard() session/highlight cleanup so closing
-- Translate or Wikipedia by user dismissal (X, tap outside, Back, swipe)
-- clears cascade state, selection_snapshot, and the reader highlight.
function CardRenderer.clearSession(plugin, dict_self, ui_highlight)
	-- When a full-screen Wikipedia article is still open underneath a nested
	-- summary or translate card, keep the book session intact until the last
	-- full-screen article closes.
	if type(plugin._wiki_fullpages) == "table" and #plugin._wiki_fullpages > 0 then
		return
	end
	CardRenderer.clearWikiCascadeState(plugin)
	local target_dict_self = plugin.cascade_dict_self or dict_self
	plugin.cascade_history = {}
	plugin.cascade_dict_self = nil
	plugin.selection_snapshot = nil
	if type(plugin.scheduleClearOriginalHighlight) == "function" then
		plugin:scheduleClearOriginalHighlight(target_dict_self, ui_highlight)
		return
	end
	local highlight = (target_dict_self and target_dict_self.highlight)
		or (type(ui_highlight) == "table" and ui_highlight or nil)
		or (plugin.ui and plugin.ui.highlight)
	if target_dict_self then
		target_dict_self.highlight = nil
	end
	local cleared = false
	if highlight and type(highlight.clear) == "function" then
		local ok_c, res = pcall(highlight.clear, highlight)
		cleared = ok_c and res == true
	end
	if not cleared and type(UIManager.setDirty) == "function" then
		local dirty_target = (highlight and highlight.dialog)
			or (target_dict_self and target_dict_self.dialog)
			or (plugin.ui and plugin.ui.dialog)
			or plugin.ui
		if dirty_target then
			pcall(UIManager.setDirty, UIManager, dirty_target, "ui")
		end
	end
	if type(plugin.clearSelection) == "function" then
		plugin:clearSelection()
	end
end

function CardRenderer.makeCloseAction(plugin, callback)
	local close_spec, is_custom = CardRenderer.getPinnedCloseIconInfo(plugin)
	return {
		id = C.ACTION_CLOSE_POPUP,
		spec = close_spec or { icon = C.ICON_CLOSE },
		pinned_icon_file = close_spec and close_spec.icon_file or nil,
		pinned_icon_custom = is_custom or nil,
		keep_open = true,
		callback = callback,
	}
end

function CardRenderer.makeKindlePinnedClose(plugin, label, callback)
	local close_spec, is_custom = CardRenderer.getPinnedCloseIconInfo(plugin)
	return {
		id = C.ACTION_CLOSE_POPUP,
		label = label,
		icon_file = close_spec and close_spec.icon_file or nil,
		icon = close_spec and close_spec.icon or nil,
		is_custom_icon = is_custom,
		callback = callback,
	}
end

-- Builds the style-ordered HTML payload + native Kobo Compact header metadata
-- shared by Dictionary, Word Review, Translate, and Wikipedia floating cards.
function CardRenderer.buildStyledPayload(plugin, opts)
	opts = opts or {}
	local doc_font_family = opts.doc_font_family
		or plugin:getFontFamilyOverride()
		or Styles.getDocFontFamily(plugin)
	local popup_font_size = opts.popup_font_size or plugin:getPopupFontSize()
	local button_face, button_icon_size, button_row_height = CardRenderer.getButtonMetrics(plugin, popup_font_size)

	local style_id = opts.style_id or plugin:getPopupStyle()
	local minimal = opts.minimal
	if minimal == nil then
		minimal = plugin:isMinimalModeEnabled()
	end
	local is_kobo_family = (style_id == C.POPUP_STYLE_KOBO or style_id == C.POPUP_STYLE_KOBO_COMPACT)
	local is_kobo_compact = (style_id == C.POPUP_STYLE_KOBO_COMPACT)

	local shown_word = opts.header_text
	local meta_text = opts.meta_text or ""
	if opts.bilingual_badge and meta_text ~= "" then
		meta_text = T(_("Bilingual: %1"), meta_text)
	end
	if opts.pinned and meta_text ~= "" then
		meta_text = "\xE2\x98\x85 " .. meta_text
	end
	local body_content = opts.body_html or ""
	local css = opts.css or Styles.getBaseCss(doc_font_family, style_id, opts.is_rtl)
	if type(opts.extra_css) == "string" and opts.extra_css ~= "" then
		css = css .. "\n" .. opts.extra_css
	end
	local has_header = (shown_word ~= nil and shown_word ~= "")
	local interactive_meta = opts.interactive_meta and true or false
	local show_counter = (not minimal) and opts.counter_text and opts.counter_text ~= ""

	local word_counter_suffix = ""
	if show_counter then
		if is_kobo_family or style_id == C.POPUP_STYLE_KINDLE then
			word_counter_suffix = opts.counter_text
		elseif opts.append_counter_to_meta ~= false then
			meta_text = meta_text .. opts.counter_text
		end
	end

	local word_pron_html = ""
	if opts.pron_text and opts.pron_text ~= "" then
		word_pron_html = '<span class="floatingdictionary-word-pron">' .. U.htmlEscape(opts.pron_text) .. "</span>"
	end

	local word_html = ""
	if has_header then
		local word_dir_attr = opts.is_header_rtl
			and ' dir="rtl" style="direction: rtl; text-align: right;"'
			or ""
		if (is_kobo_family or style_id == C.POPUP_STYLE_KINDLE) and word_counter_suffix ~= "" then
			local counter_html = U.htmlEscape(word_counter_suffix)
			if interactive_meta then
				counter_html = '<a class="floatingdictionary-dict-picker" href="floatdict://dicts">' .. counter_html .. "</a>"
			end
			word_html = '<div class="floatingdictionary-word"' .. word_dir_attr .. ">"
				.. U.htmlEscape(shown_word) .. word_pron_html
				.. '<span class="floatingdictionary-word-counter">' .. counter_html .. "</span></div>"
		else
			word_html = '<div class="floatingdictionary-word"' .. word_dir_attr .. ">"
				.. U.htmlEscape(shown_word) .. word_pron_html .. "</div>"
		end
	end

	local hide_meta = opts.hide_meta
	if hide_meta == nil then
		hide_meta = minimal
	end
	local has_bilingual_link = (not minimal)
		and type(opts.bilingual_link_href) == "string" and opts.bilingual_link_href ~= ""
		and type(opts.bilingual_link_text) == "string" and opts.bilingual_link_text ~= ""
	local meta_html = ""
	if not hide_meta and (meta_text ~= "" or has_bilingual_link) then
		local meta_inner = ""
		if meta_text ~= "" then
			meta_inner = U.htmlEscape(meta_text)
			if interactive_meta then
				meta_inner = '<a class="floatingdictionary-dict-picker" href="floatdict://dicts">' .. meta_inner .. "</a>"
			end
		end
		if has_bilingual_link then
			local b_link = '<a class="floatingdictionary-bilingual-toggle" href="'
				.. U.htmlEscape(opts.bilingual_link_href) .. '">'
				.. U.htmlEscape(opts.bilingual_link_text) .. "</a>"
			if meta_inner ~= "" then
				meta_inner = meta_inner .. ' <span class="floatingdictionary-meta-sep">\xC2\xB7</span> ' .. b_link
			else
				meta_inner = b_link
			end
		end
		meta_html = '<div class="floatingdictionary-meta">' .. meta_inner .. "</div>"
	end

	local separator_html = has_header and '<div class="floatingdictionary-separator"></div>' or ""

	local body_html = body_content
	if opts.is_rtl then
		body_html = '<div class="floatingdictionary-body" dir="rtl" align="right" style="text-align: right; direction: rtl;">'
			.. body_content .. "</div>"
	elseif style_id == C.POPUP_STYLE_KINDLE and opts.wrap_body_in_kindle ~= false then
		body_html = '<div class="floatingdictionary-body">' .. body_content .. "</div>"
	end

	local html_body
	local header_word
	local header_counter
	local header_pron
	local header_font_face
	local header_font_is_bold
	local header_meta_face
	if is_kobo_compact and has_header then
		-- Headword and hairline separator are rendered as a native widget row
		-- alongside the compact action buttons in FloatingDictionaryPopup.
		html_body = table.concat({
			body_html,
			meta_html,
		}, "\n")
		header_word = shown_word
		header_counter = word_counter_suffix ~= "" and word_counter_suffix or nil
		header_pron = opts.pron_text
		local header_word_size = math.floor(popup_font_size * 1.35 + 0.5)
		local header_meta_size = math.max(10, math.floor(popup_font_size * 0.8 + 0.5))
		header_font_face, header_font_is_bold = Styles.getDocFontFace(plugin, header_word_size, true, true)
		header_meta_face = Styles.getDocFontFace(plugin, header_meta_size)
	elseif is_kobo_compact then
		html_body = table.concat({
			body_html,
			meta_html,
		}, "\n")
	elseif style_id == C.POPUP_STYLE_KOBO then
		html_body = table.concat({
			word_html,
			separator_html,
			body_html,
			meta_html,
		}, "\n")
	elseif style_id == C.POPUP_STYLE_KINDLE then
		html_body = table.concat({
			word_html,
			separator_html,
			body_html,
			meta_html,
		}, "\n")
	else
		html_body = table.concat({
			word_html,
			meta_html,
			separator_html,
			body_html,
		}, "\n")
	end

	return {
		html_body = html_body,
		css = css,
		html_resource_directory = opts.html_resource_directory,
		button_face = button_face,
		button_icon_size = button_icon_size,
		button_row_height = button_row_height,
		style_id = style_id,
		minimal = minimal,
		header_word = header_word,
		header_counter = header_counter,
		header_pron = header_pron,
		header_font_face = header_font_face,
		header_font_is_bold = header_font_is_bold,
		header_meta_face = header_meta_face,
	}
end

function CardRenderer.createPopup(plugin, payload, opts)
	opts = opts or {}
	local kindle_style = (payload.style_id == C.POPUP_STYLE_KINDLE)
	local pin_close_right = opts.pin_close_right
	if pin_close_right == nil then
		pin_close_right = type(plugin.isPinCloseRightEnabled) ~= "function" or plugin:isPinCloseRightEnabled()
	end
	local fixed_height = opts.fixed_height
	if fixed_height == nil then
		fixed_height = plugin:isCardHeightFixed()
	end
	local card_height_ratio = opts.card_height_ratio or plugin:getCardHeightRatio()
	local popup_position_mode = opts.popup_position_mode
	if popup_position_mode == nil and not opts.center_on_screen then
		popup_position_mode = plugin:getPopupPositionMode()
		-- Re-check position availability when a card supplies its own height
		-- ratio (e.g. a taller Wikipedia card while Dictionary stays compact)
		-- so the 50%/85% positioning rules stay consistent per card.
		if opts.card_height_ratio then
			local ok_as, AppearanceSettings = pcall(requireLocal, "modules/appearance_settings")
			if ok_as and AppearanceSettings and type(AppearanceSettings.getPositionAvailability) == "function" then
				local avail = AppearanceSettings.getPositionAvailability(
					card_height_ratio, fixed_height, payload.style_id
				)
				if not avail[popup_position_mode] then
					popup_position_mode = C.POPUP_POSITION_SCREEN_EDGE
				end
			end
		end
	end
	return FloatingDictionaryPopup:new({
		html_body = payload.html_body,
		css = payload.css,
		html_resource_directory = payload.html_resource_directory,
		button_face = payload.button_face,
		button_icon_size = payload.button_icon_size,
		button_row_height = payload.button_row_height,
		style_id = payload.style_id,
		minimal = payload.minimal,
		header_word = payload.header_word,
		header_counter = payload.header_counter,
		header_pron = payload.header_pron,
		header_font_face = payload.header_font_face,
		header_font_is_bold = payload.header_font_is_bold,
		header_meta_face = payload.header_meta_face,
		card_height_ratio = card_height_ratio,
		fixed_height = fixed_height,
		close_icon_file = opts.close_icon_file or plugin:getActionCustomIcon(C.ACTION_CLOSE),
		pin_close_right = pin_close_right,
		border_thickness = plugin:getPopupBorderThickness(),
		border_color = plugin:getPopupBorderColor(),
		corner_mode = type(plugin.getPopupCorners) == "function" and plugin:getPopupCorners() or nil,
		doc_font_size = plugin:getInterfaceFontSize(),
		dialog = opts.dialog,
		thumbnail_widget = opts.thumbnail_widget,
		thumbnail_bb = opts.thumbnail_bb,
		result_count = opts.result_count or 1,
		initial_scroll_to_bottom = opts.initial_scroll_to_bottom and true or false,
		anchor_top = opts.anchor_top and true or false,
		boxes = opts.boxes,
		popup_position_mode = popup_position_mode,
		center_on_screen = opts.center_on_screen and true or false,
		custom_title = opts.custom_title,
		breadcrumb_labels = opts.breadcrumb_labels,
		breadcrumb_callback = opts.breadcrumb_callback,
		breadcrumb_above_header = opts.breadcrumb_above_header and true or false,
		kindle_tabs = opts.kindle_tabs,
		kindle_pinned_close = opts.kindle_pinned_close,
		kindle_top_bar_height = kindle_style and (opts.kindle_top_bar_height or plugin:getKindleTopBarHeight()) or nil,
		kindle_bottom_bar_height = kindle_style and (opts.kindle_bottom_bar_height or plugin:getKindleBottomBarHeight()) or nil,
		lookup_word_callback = opts.lookup_word_callback,
		open_results_menu_callback = opts.open_results_menu_callback,
		toggle_bilingual_callback = opts.toggle_bilingual_callback,
		actions = opts.actions,
		open_callback = opts.open_callback,
		prev_callback = opts.prev_callback,
		next_callback = opts.next_callback,
		open_button_settings_callback = opts.open_button_settings_callback,
		close_preview_callback = opts.close_preview_callback,
	})
end

return CardRenderer
