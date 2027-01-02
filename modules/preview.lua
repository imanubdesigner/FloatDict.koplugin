local Device = require("device")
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
local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")
local FloatingDictAnim = requireLocal("modules/animation")
local Styles = requireLocal("modules/styles")
local CardRenderer = requireLocal("modules/card_renderer")
local Dictionaries = requireLocal("modules/dictionaries")
local XRayBridge = requireLocal("modules/xray_bridge")
local Screen = Device.screen

-- Builds the ordered list of preview entries to display from KOReader's raw
-- `results` array.
--
-- By default (rank_map == nil and translation_first == false), KOReader's own
-- order is preserved verbatim -- respecting active dictionary presets,
-- profiles, global dicts_order, and per-book preferred dictionaries (including
-- bilingual dictionaries placed first by a preset).
--
-- When `rank_map` is explicitly supplied (the user configured a custom
-- FloatDict "Dictionary order"), entries are stable-sorted by ascending rank
-- with KOReader's original order as tie-breaker and for unranked dictionaries.
-- Per-book `preferred_dicts` (KOReader's native `preferred_dictionaries`)
-- always take priority ahead of `rank_map`, preserving the exact order in
-- which pinned dictionaries appear in `preferred_dicts`. When `pinned_only` is
-- true and `preferred_dicts` is non-empty, non-pinned dictionaries are
-- excluded (while synthetic `_is_xray` entries remain controlled by X-Ray
-- integration).
-- `translation_first` is kept only for backward compatibility.
local function buildPreviewResults(results, translation_first, rank_map, xray_position, preferred_dicts, pinned_only)
	local preview_results = {}
	local filtered_by_pinned_only = false

	if type(results) ~= "table" then
		return preview_results
	end

	-- Ignore no-result placeholders when at least one dictionary has a real
	-- definition. This keeps navigation focused only on usable dictionary hits.
	if translation_first then
		local definition_results = {}
		local translation_results = {}
		for index, result in ipairs(results) do
			if result and not result.no_result then
				local entry = { result = result, source_index = index }
				if Dictionaries.classifyDictionaryName(result.dict) then
					table.insert(translation_results, entry)
				else
					table.insert(definition_results, entry)
				end
			end
		end
		for _, entry in ipairs(translation_results) do
			table.insert(preview_results, entry)
		end
		for _, entry in ipairs(definition_results) do
			table.insert(preview_results, entry)
		end
	else
		for index, result in ipairs(results) do
			if result and not result.no_result then
				table.insert(preview_results, { result = result, source_index = index })
			end
		end
	end

	-- Explicit custom "Dictionary order" takes priority only when configured:
	-- stable-sort by ascending rank, keeping KOReader's order as tie-breaker.
	if type(rank_map) == "table" and next(rank_map) ~= nil then
		for fallback_pos, entry in ipairs(preview_results) do
			entry.fallback_pos = fallback_pos
			entry.rank = rank_map[entry.result.dict]
		end
		table.sort(preview_results, function(a, b)
			local rank_a = a.rank or math.huge
			local rank_b = b.rank or math.huge
			if rank_a ~= rank_b then
				return rank_a < rank_b
			end
			return a.fallback_pos < b.fallback_pos
		end)
	end

	-- Per-book preferred_dictionaries always take absolute precedence over
	-- custom Dictionary order (rank_map), preserving the pinned order. When
	-- pinned_only is true, non-pinned dictionaries are dropped (keeping
	-- synthetic _is_xray entries so X-Ray stays independently configurable).
	if type(preferred_dicts) == "table" and #preferred_dicts > 0 then
		local preferred_rank = {}
		for pos, name in ipairs(preferred_dicts) do
			if type(name) == "string" and name ~= "" and not preferred_rank[name] then
				preferred_rank[name] = pos
			end
		end
		if next(preferred_rank) ~= nil then
			local pinned_entries = {}
			local other_entries = {}
			local dropped_unpinned = false
			for pos, entry in ipairs(preview_results) do
				local res = entry.result
				local p_rank = res and not res._is_xray and preferred_rank[res.dict] or nil
				if p_rank then
					entry._preferred_rank = p_rank
					entry._preferred_pos = pos
					table.insert(pinned_entries, entry)
				elseif pinned_only and not (res and res._is_xray) then
					dropped_unpinned = true
				else
					table.insert(other_entries, entry)
				end
			end
			if pinned_only then
				filtered_by_pinned_only = dropped_unpinned
				table.sort(pinned_entries, function(a, b)
					if a._preferred_rank ~= b._preferred_rank then
						return a._preferred_rank < b._preferred_rank
					end
					return a._preferred_pos < b._preferred_pos
				end)
				preview_results = {}
				for _, entry in ipairs(pinned_entries) do
					entry._preferred_rank = nil
					entry._preferred_pos = nil
					table.insert(preview_results, entry)
				end
				for _, entry in ipairs(other_entries) do
					table.insert(preview_results, entry)
				end
			elseif #pinned_entries > 0 then
				table.sort(pinned_entries, function(a, b)
					if a._preferred_rank ~= b._preferred_rank then
						return a._preferred_rank < b._preferred_rank
					end
					return a._preferred_pos < b._preferred_pos
				end)
				preview_results = {}
				for _, entry in ipairs(pinned_entries) do
					entry._preferred_rank = nil
					entry._preferred_pos = nil
					table.insert(preview_results, entry)
				end
				for _, entry in ipairs(other_entries) do
					table.insert(preview_results, entry)
				end
			end
		end
	end

	-- Keep synthetic X-Ray entries pinned according to X-Ray position setting
	-- even when a custom Dictionary order rank_map is active.
	if xray_position == C.XRAY_POSITION_FIRST or xray_position == C.XRAY_POSITION_LAST then
		local xray_entries = {}
		local dict_entries = {}
		for _, entry in ipairs(preview_results) do
			if entry.result and entry.result._is_xray then
				table.insert(xray_entries, entry)
			else
				table.insert(dict_entries, entry)
			end
		end
		if #xray_entries > 0 then
			preview_results = {}
			if xray_position == C.XRAY_POSITION_FIRST then
				for _, entry in ipairs(xray_entries) do table.insert(preview_results, entry) end
				for _, entry in ipairs(dict_entries) do table.insert(preview_results, entry) end
			else
				for _, entry in ipairs(dict_entries) do table.insert(preview_results, entry) end
				for _, entry in ipairs(xray_entries) do table.insert(preview_results, entry) end
			end
		end
	end

	-- When no dictionary matched, keep a single placeholder preview so the user
	-- can still use the left action or open the original dictionary popup.
	-- Never re-inject a non-pinned dictionary that was explicitly excluded by
	-- pinned_only mode.
	if #preview_results == 0 and results[1] then
		if not filtered_by_pinned_only or results[1].no_result then
			table.insert(preview_results, {
				result = results[1],
				source_index = 1,
			})
		end
	end

	return preview_results
end

-- Splits an already-ordered preview_results list into primary (monolingual +
-- synthetic X-Ray / no_result) and bilingual entries while preserving relative
-- order inside each bucket. Fast-paths untouched when bilingual_map is empty.
local function partitionBilingualResults(ordered_entries, bilingual_map)
	if type(ordered_entries) ~= "table" or type(bilingual_map) ~= "table" or next(bilingual_map) == nil then
		return ordered_entries or {}, {}
	end
	local primary = {}
	local bilingual = {}
	for _, entry in ipairs(ordered_entries) do
		local res = entry and entry.result
		if res and not res._is_xray and not res.no_result and type(res.dict) == "string" and bilingual_map[res.dict] then
			table.insert(bilingual, entry)
		else
			table.insert(primary, entry)
		end
	end
	return primary, bilingual
end

local function getBilingualMapSafe(plugin)
	if plugin and type(plugin.getBilingualDictionariesMap) == "function" then
		local map = plugin:getBilingualDictionariesMap()
		if type(map) == "table" and next(map) ~= nil then
			return map
		end
	end
	return nil
end

local function isBilingualFallbackSafe(plugin)
	if plugin and type(plugin.isBilingualFallbackEnabled) == "function" then
		return plugin:isBilingualFallbackEnabled()
	end
	return true
end

local function isBilingualInlineLinkSafe(plugin)
	if plugin and type(plugin.isBilingualInlineLinkEnabled) == "function" then
		return plugin:isBilingualInlineLinkEnabled()
	end
	return true
end

local function hasQueriedPrimaryDictionaries(plugin, dict_self, bilingual_map, opts)
	if type(bilingual_map) ~= "table" or next(bilingual_map) == nil then
		return true
	end
	local pool
	if type(opts) == "table" and opts.word_review and type(plugin.getWordReviewDictionaryNames) == "function" then
		pool = plugin:getWordReviewDictionaryNames(dict_self, opts.pinned_only and true or false)
	elseif plugin and type(plugin.getActiveDictionaryNames) == "function" then
		pool = plugin:getActiveDictionaryNames(dict_self, opts)
	end
	if type(pool) ~= "table" or #pool == 0 then
		return true
	end
	for _, name in ipairs(pool) do
		if type(name) == "string" and name ~= "" and not bilingual_map[name] then
			return true
		end
	end
	return false
end

local function makeEmptyMonolingualEntry(word, bilingual_results)
	local count = type(bilingual_results) == "table" and #bilingual_results or 0
	local body = "<p>" .. U.htmlEscape(_("No monolingual definition found.")) .. "</p>"
	if count > 0 then
		body = body
			.. '<p><a class="floatingdictionary-bilingual-toggle" href="floatdict://bilingual">'
			.. U.htmlEscape(T(_("Show bilingual (%1)"), count))
			.. "</a></p>"
	end
	return {
		result = {
			word = word,
			dict = _("Monolingual"),
			definition = body,
			_bilingual_empty_primary = true,
		},
		source_index = (bilingual_results and bilingual_results[1] and bilingual_results[1].source_index) or 1,
	}
end

local function getPinnedCloseIconInfo(self)
	return CardRenderer.getPinnedCloseIconInfo(self)
end

local M = {
	buildPreviewResults = buildPreviewResults,
	partitionBilingualResults = partitionBilingualResults,
}

function M.attach(FloatingDictionary)

-- Cascade stack helpers -------------------------------------------------
-- These operate on self.popup_stack / self.cascade_history, which are kept
-- in lockstep: popup_stack[i] is always the card currently showing
-- cascade_history[i]. self.current_popup is kept pointing at the top of the
-- stack purely for backwards compatibility with older code paths.

-- Closes and removes the single topmost card, without touching anything
-- below it (which is already alive and simply becomes visible again).
-- Returns the cascade_history frame that was removed, if any.
-- @param invoke_callback (default true) whether to fire that frame's own
--        dict_close_callback; pass false when ownership of it is being
--        handed off elsewhere (e.g. to the native dictionary popup).
function FloatingDictionary:closeStackTop(invoke_callback)
	local stack = self.popup_stack
	if not stack or #stack == 0 then
		-- Nothing left in popup_stack to animate/close (e.g. this card was
		-- already hidden earlier by hideOlderStackCards when a newer cascade
		-- step was shown on top of it). Still pop the matching cascade_history
		-- frame so the two stay in lockstep, but skip the animation/close of
		-- an already-gone widget: animating a widget that isn't actually the
		-- current top of UIManager's window stack corrupts its repaint state
		-- and is what was causing the freeze/crash when returning via the
		-- breadcrumb.
		local frame = table.remove(self.cascade_history)
		if invoke_callback ~= false and frame and frame.dict_close_callback then
			pcall(frame.dict_close_callback)
		end
		return frame
	end

	local popup = table.remove(stack)
	if not (popup and popup._closed_by_action) then
		pcall(function()
			FloatingDictAnim.animateClose(popup, true)
		end)
	end
	if popup and type(popup.free) == "function" then
		pcall(popup.free, popup)
	end
	self.current_popup = stack[#stack]

	local frame = table.remove(self.cascade_history)
	if invoke_callback ~= false and frame and frame.dict_close_callback then
		pcall(frame.dict_close_callback)
	end
	return frame
end

-- Closes the FloatingActionMenu (Highlight/Add Note card for a phrase
-- selection), if one is currently shown. Idempotent/safe to call when none
-- is open. Kept separate from the dictionary popup_stack machinery (it's
-- never pushed onto/popped off that stack, and never counted as a cascade
-- frame) since it's a sibling card, not part of the dictionary cascade.
function FloatingDictionary:closeActionMenu(skip_anim)
	if skip_anim then
		self._action_menu_token = (self._action_menu_token or 0) + 1
	end
	if self.action_menu_popup then
		local popup = self.action_menu_popup
		self.action_menu_popup = nil
		if skip_anim then
			local ok_close, err_close = pcall(function()
				UIManager:close(popup)
			end)
			if not ok_close then
				logger.warn("FloatingDictionary: closeActionMenu close failed:", err_close)
			end
		else
			local ok, err = pcall(function()
				FloatingDictAnim.animateClose(popup, true)
			end)
			if not ok then
				logger.warn("FloatingDictionary: closeActionMenu animation failed:", err)
				pcall(function()
					UIManager:close(popup)
				end)
			end
		end
		if type(popup.free) == "function" then
			pcall(popup.free, popup)
		end
	end
end

-- Moves the small action menu back to the very top of the window stack, if
-- it's currently showing. UIManager:show always inserts a widget above every
-- other non-modal widget already shown -- so re-showing the SAME (already
-- open) action menu widget just re-inserts it at the top again, with no
-- visible change (same widget, same position, same content), while
-- guaranteeing it keeps receiving taps meant for it instead of silently
-- ending up buried under a dictionary card shown/rebuilt afterwards.
function FloatingDictionary:keepActionMenuOnTop()
	local menu = self.action_menu_popup
	if not menu then
		return
	end
	local menu_dimen = menu.card and menu.card.dimen
	local dict_popup = self.current_popup
	if menu_dimen and menu_dimen.h and menu_dimen.h > 0 and dict_popup then
		local dict_dimen = dict_popup.container and dict_popup.container.dimen
		local dict_top, dict_bottom
		if dict_dimen and dict_dimen.h and dict_dimen.h > 0
			and (dict_dimen.y ~= 0 or dict_popup.card_y == 0) then
			dict_top = dict_dimen.y
			dict_bottom = dict_dimen.y + dict_dimen.h
		elseif dict_popup.card_y and dict_popup.height then
			dict_top = dict_popup.card_y
			dict_bottom = dict_popup.card_y + dict_popup.height
		elseif dict_dimen and dict_dimen.h and dict_dimen.h > 0 then
			dict_top = dict_dimen.y
			dict_bottom = dict_dimen.y + dict_dimen.h
		end
		if dict_top and dict_bottom then
			local menu_top = menu_dimen.y or 0
			local menu_bottom = menu_top + menu_dimen.h
			local screen_h = Screen:getHeight()
			local too_tall = screen_h and screen_h > 0
				and (dict_bottom - dict_top) >= math.floor(screen_h * C.SMALL_MENU_OVERLAP_SUPPRESS_RATIO)
			if too_tall or (menu_top < dict_bottom and menu_bottom > dict_top) then
				self:closeActionMenu(true)
				return
			end
		end
	end
	pcall(function()
		local stack = UIManager._window_stack
		if type(stack) == "table" then
			for i = #stack, 1, -1 do
				if stack[i] and stack[i].widget == menu then
					table.remove(stack, i)
				end
			end
		end
		UIManager:show(menu)
	end)
end

-- Closes every card in the stack, bottom to top. Used when a brand new
-- (non-cascaded) lookup starts and should replace the whole trail.
function FloatingDictionary:closeAllCards(invoke_callbacks, skip_anim)
	self:closeActionMenu(skip_anim)
	while (self.popup_stack and #self.popup_stack > 0)
		or (self.cascade_history and #self.cascade_history > 0) do
		self:closeStackTop(invoke_callbacks)
	end
end

-- Snapshots the active cascade state so a transient screen (e.g. Lookup
-- history) can reopen the previous card if dismissed without a selection.
function FloatingDictionary:captureCascadeContext()
	if not self.cascade_history or #self.cascade_history == 0 then
		return nil
	end
	local history = {}
	for i, frame in ipairs(self.cascade_history) do
		history[i] = frame
	end
	return {
		cascade_history = history,
		cascade_dict_self = self.cascade_dict_self,
		cascade_anchor_top = self.cascade_anchor_top,
		selection_snapshot = self.selection_snapshot,
	}
end

function FloatingDictionary:restoreCascadeContext(ctx, animate)
	if not ctx or type(ctx.cascade_history) ~= "table" or #ctx.cascade_history == 0 then
		return false
	end
	if (self.popup_stack and #self.popup_stack > 0)
		or (self.cascade_history and #self.cascade_history > 0) then
		return false
	end
	local history = {}
	for i, frame in ipairs(ctx.cascade_history) do
		history[i] = frame
	end
	self.cascade_history = history
	self.cascade_dict_self = ctx.cascade_dict_self
	self.cascade_anchor_top = ctx.cascade_anchor_top
	self.selection_snapshot = ctx.selection_snapshot
	return self:renderCascadeFrame(false, animate)
end

-- Dismisses the whole cascade (tap-outside/swipe/Back on the topmost card):
-- closes every card in the stack and ends the lookup session, clearing the
-- book highlight/selection tied to the root lookup.
function FloatingDictionary:popCard()
	local dict_self = self.cascade_dict_self
	self:closeAllCards()
	self.cascade_history = {}
	self.cascade_dict_self = nil
	if not (type(self._wiki_fullpages) == "table" and #self._wiki_fullpages > 0)
		and not self.wiki_popup then
		self.selection_snapshot = nil
		self:scheduleClearOriginalHighlight(dict_self)
	end

	return true
end

-- Preview construction -------------------------------------------------------

function FloatingDictionary:buildPreviewPayload(word, result, result_index, result_count, bilingual_opts)
	result = result or {}
	bilingual_opts = bilingual_opts or {}

	-- Match the popup's typeface to whatever font the currently open book
	-- is using, instead of a fixed UI font (same approach as xray_ui.lua) --
	-- unless the user picked an explicit override in the Font tab, which
	-- always wins.
	local doc_font_family = self:getFontFamilyOverride() or Styles.getDocFontFamily(self)
	local popup_font_size = self:getPopupFontSize()
	local style_id = self:getPopupStyle()
	local minimal = self:isMinimalModeEnabled()

	local shown_word = U.truncateHeaderText(result.word or word or _("Dictionary"))
	local dict_name = result.dict or _("Dictionary")
	local definition_html
	local css

	if result.no_result then
		dict_name = _("Dictionary")
		definition_html = "<p>" .. U.htmlEscape(_("No definition found.")) .. "</p>"
		css = Styles.getBaseCss(doc_font_family, style_id)
	else
		local px_scale = Styles.getCssPxScale(popup_font_size)
		local raw_html = U.normalizeDictionaryHtml(result.definition)
		local body_html_clean, inline_styles = Styles.extractInlineStyles(raw_html)
		if Styles.hasDictionaryCss(result) then
			definition_html = Styles.scaleInlineStyleLengths(body_html_clean, px_scale)
			css = Styles.getDictionaryPanelCss(result, doc_font_family, style_id, popup_font_size, inline_styles)
		else
			definition_html = U.normalizeFloatingDictionaryHtml(body_html_clean)
			definition_html = Styles.scaleInlineStyleLengths(definition_html, px_scale)
			if inline_styles then
				css = Styles.getDictionaryPanelCss(result, doc_font_family, style_id, popup_font_size, inline_styles)
			else
				css = Styles.getBaseCss(doc_font_family, style_id)
			end
		end
	end

	local is_placeholder = (result._bilingual_empty_primary or result._review_empty_pinned) and true or false
	local has_multi_results = (not result.no_result and not is_placeholder and result_count and result_count > 1) and true or false
	local is_real_dict = (not result.no_result and not result._is_xray and not is_placeholder
		and type(result.dict) == "string" and result.dict ~= "") and true or false
	local is_pinned = (is_real_dict and type(self.isDictionaryPinned) == "function"
		and self:isDictionaryPinned(result.dict)) and true or false
	local can_open_dict_menu = (not result.no_result
		and (has_multi_results
			or bilingual_opts.has_bilingual_menu
			or (not result._is_xray and not is_placeholder and (result_count or 1) >= 1))) and true or false
	local counter_text = (not minimal and has_multi_results)
		and string.format(" \xC2\xB7 %d/%d", result_index or 1, result_count)
		or nil

	-- Kindle only: pull the entry's own leading pronunciation (if any) out
	-- of the body so it can be shown next to the headword instead of
	-- repeated inside the definition.
	local pron_text
	if style_id == C.POPUP_STYLE_KINDLE then
		local function stripTags(fragment)
			local text = tostring(fragment or ""):gsub("<[^>]+>", "")
			text = text:gsub("&nbsp;", " "):gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
			return U.trim(text)
		end

		local function classListHasPron(classes)
			return tostring(classes or ""):find("%f[%a]pron%f[%A]") ~= nil
		end

		local function extractLeadingPronunciation(html)
			html = tostring(html or "")
			local head = U.truncateUtf8(html, 400)
			local pos = 1
			while true do
				local tag_s, tag_e, classes = head:find('<span[^>]-class%s*=%s*"([^"]*)"[^>]*>', pos)
				if not tag_s then
					return nil, html
				end
				if classListHasPron(classes) then
					local close_s = head:find("</span>", tag_e + 1, true)
					if not close_s then
						return nil, html
					end
					local close_e = close_s + 6
					local text = stripTags(head:sub(tag_e + 1, close_s - 1))
					if text == "" then
						return nil, html
					end
					local rest = html:sub(1, tag_s - 1) .. html:sub(close_e + 1)
					return text, rest
				end
				pos = tag_e + 1
			end
		end

		pron_text, definition_html = extractLeadingPronunciation(definition_html)
	end

	return CardRenderer.buildStyledPayload(self, {
		doc_font_family = doc_font_family,
		popup_font_size = popup_font_size,
		style_id = style_id,
		minimal = minimal,
		header_text = shown_word,
		counter_text = counter_text,
		pron_text = pron_text,
		meta_text = dict_name,
		pinned = is_pinned,
		bilingual_badge = bilingual_opts.bilingual_badge,
		bilingual_link_href = bilingual_opts.bilingual_link_href,
		bilingual_link_text = bilingual_opts.bilingual_link_text,
		body_html = definition_html,
		css = css,
		html_resource_directory = result.dictionary_resource_directory,
		interactive_meta = can_open_dict_menu,
	})
end

-- Resolves the word that Word Review should actually remember for this
-- lookup: not the original text the user selected/tapped in the book (which
-- may be an inflected form -- plural, conjugation, gendered form, etc. --
-- e.g. "sensata"), but the real dictionary entry/headword the popup ends up
-- showing first (e.g. "sensatez"), exactly as buildPreviewResults would
-- order it for the actual popup. This keeps Word Review's later re-lookup
-- pointed at an entry that is guaranteed to exist in the dictionary, instead
-- of the original inflected form the dictionary had to resolve away from.
-- Falls back to the originally looked-up word (getSearchText's own
-- word-or-result.word logic) if, for any reason, no usable preview entry
-- can be determined -- so a lookup is never silently dropped from history.
function FloatingDictionary:getResolvedLookupWord(word, results, opts)
	local pinned_only
	if type(opts) == "table" and opts.pinned_only ~= nil then
		pinned_only = opts.pinned_only and true or false
	else
		pinned_only = type(self.isPinnedDictionariesOnlyEnabled) == "function"
			and self:isPinnedDictionariesOnlyEnabled()
			or false
	end
	local ok, preview_results = pcall(
		buildPreviewResults,
		results,
		false,
		self:getDictionaryRankMap(),
		nil,
		type(self.getPinnedDictionaries) == "function" and self:getPinnedDictionaries() or nil,
		pinned_only
	)

	if ok and preview_results then
		local bilingual_map = (not (type(opts) == "table" and opts.ignore_bilingual))
			and getBilingualMapSafe(self)
			or nil
		local ordered_candidates = preview_results
		if bilingual_map then
			local primary_entries, bilingual_entries = partitionBilingualResults(preview_results, bilingual_map)
			ordered_candidates = {}
			for _, entry in ipairs(primary_entries) do
				table.insert(ordered_candidates, entry)
			end
			for _, entry in ipairs(bilingual_entries) do
				table.insert(ordered_candidates, entry)
			end
		end
		for _, entry in ipairs(ordered_candidates) do
			local res = entry and entry.result
			if res and not res._is_xray and res.word and tostring(res.word) ~= "" then
				return self:getSearchText(res.word, res)
			end
		end
	end

	local fallback = results and results[1]
	if fallback and fallback._is_xray then
		fallback = nil
	end
	return self:getSearchText(word, fallback)
end

-- Entry point called by the patched ReaderDictionary:showDict, for *every*
-- lookup: the original one triggered by selecting/holding text in the book,
-- and any follow-up triggered by tapping a cross-reference link inside a
-- definition we're already showing (KOReader routes both through the same
-- showDict call; the follow-up case is recognizable because `link` is set
-- and a cascade is already in progress). We only decide here whether this
-- is a new root lookup or a continuation of the current cascade; the actual
-- popup construction lives in renderCascadeFrame() so a breadcrumb tap can
-- reuse it without re-running this decision.
function FloatingDictionary:showPreview(dict_self, word, results, boxes, link, dict_close_callback)
	if #buildPreviewResults(results) <= 0 then
		return true
	end

	-- Cascading is always on: any follow-up lookup stacks on top of the
	-- previous one instead of just replacing it.
	local is_cascade_step = (link ~= nil or self.pending_cascade_step)
		and #self.cascade_history > 0
	self.pending_cascade_step = false

	-- A word picked inside an open definition arrives with no selection
	-- boxes of its own; without them the card falls back to the plain
	-- screen-edge position. Reuse the previous card's boxes so it keeps
	-- exactly the position the user's settings gave it.
	if is_cascade_step and (type(boxes) ~= "table" or #boxes == 0) then
		local previous = self.cascade_history[#self.cascade_history]
		if previous and previous.boxes then
			boxes = previous.boxes
		end
	end

	local frame = {
		word = word,
		results = results,
		boxes = boxes,
		link = link,
		dict_close_callback = dict_close_callback,
	}

	if is_cascade_step then
		-- The Small Menu belongs to the root book selection; dismiss it when
		-- cascading into a word inside the card so it never floats over the
		-- cascaded card.
		self:closeActionMenu(true)

		-- Continuing an existing cascade: this new card stacks *on top of*
		-- the one currently shown, which stays open underneath it (renderCascadeFrame
		-- pushes rather than replaces). Don't touch popup_stack here.
		table.insert(self.cascade_history, frame)

		-- Depth cap: rather than growing forever, slide the window forward
		-- by dropping the oldest (bottom-most, most hidden) card.
		if #self.cascade_history > C.CASCADE_MAX_DEPTH then
			table.remove(self.cascade_history, 1)
			local dropped = table.remove(self.popup_stack, 1)
			if dropped then
				pcall(function()
					UIManager:close(dropped)
				end)
				if type(dropped.free) == "function" then
					pcall(dropped.free, dropped)
				end
			end
		end
	else
		-- Brand new (non-cascaded) lookup: close the whole stack and start
		-- (or restart) the trail fresh. Its own selection boxes decide
		-- top/bottom anchoring for the whole session.
		self:closeAllCards()
		self.cascade_history = { frame }
		self.cascade_anchor_top = U.shouldAnchorTop(boxes)
	end

	self.cascade_dict_self = dict_self

	return self:renderCascadeFrame()
end

-- Fired by a popup's onHoldReleaseText when the user selects a word inside an
-- already-open definition. Routes through the same ui:handleEvent("LookupWord")
-- path KOReader's own text selection uses, so it reuses stock sdcv/wiki lookup
-- logic; the patched showDict then picks up the result. pending_cascade_step
-- tells showPreview to push this as a new cascade frame instead of treating it
-- as a fresh root lookup that would wipe the stack.
function FloatingDictionary:lookupSelectedWord(dict_self, text)
	if not text or text == "" then
		return true
	end
	dict_self = dict_self or (self.ui and self.ui.dictionary)
	if not dict_self or type(dict_self.onLookupWord) ~= "function" then
		return true
	end

	local highlight = self.ui and self.ui.highlight

	-- onLookupWord's signature has changed across KOReader versions:
	--   older: (word, box, highlight, link)
	--   newer: (word, is_sane, box, highlight, link, dict_close_callback)
	-- debug.getinfo tells us how many declared params this build has (the
	-- colon-defined method includes an implicit leading `self`), so we call
	-- with the matching shape instead of guessing and risking a double fire.
	local nparams
	local isvararg = false
	local info_ok, info = pcall(debug.getinfo, dict_self.onLookupWord, "u")
	if info_ok and info then
		nparams = info.nparams
		isvararg = info.isvararg == true
	end
	logger.dbg("FloatingDictionary: lookupSelectedWord text=", text, "nparams=", nparams, "isvararg=", isvararg)

	self.pending_cascade_step = true
	local ok, err
	if isvararg or (nparams and nparams >= 6) then
		ok, err = pcall(function()
			dict_self:onLookupWord(text, false, nil, highlight, nil)
		end)
	else
		ok, err = pcall(function()
			dict_self:onLookupWord(text, nil, highlight, nil)
		end)
	end
	if not ok then
		logger.warn("FloatingDictionary: onLookupWord call failed:", err)
		self.pending_cascade_step = false
	end

	return true
end

-- Tapping a non-current breadcrumb word: close every card cascaded after it,
-- then re-render that card. The target may or may not still be alive
-- underneath (it survives unless it was dropped by the CASCADE_MAX_DEPTH
-- limit), so this always explicitly re-renders it instead of assuming it's
-- already showing. Tapping the current (bold, last) word is a no-op.
function FloatingDictionary:onBreadcrumbSelect(index)
	if type(index) ~= "number" or index < 1 or index >= #self.cascade_history then
		return true
	end

	while #self.cascade_history > index do
		self:closeStackTop()
	end

	return self:renderCascadeFrame(true)
end

-- Builds and shows a new card for whatever was just pushed onto (or is now
-- the tail of) self.cascade_history, stacking it on top of any earlier
-- cascade cards -- which stay open underneath, untouched. Pure rendering
-- for that one new card: does not itself touch earlier stack entries.
function FloatingDictionary:renderCascadeFrame(open_forward, animate)
	if open_forward == nil then
		open_forward = false
	end
	local depth = #self.cascade_history
	local top = self.cascade_history[depth]
	if not top then
		return true
	end

	local dict_self = self.cascade_dict_self
	local word, results, boxes, link, dict_close_callback =
		top.word, top.results, top.boxes, top.link, top.dict_close_callback

	local primary_results = {}
	local bilingual_results = {}
	local is_bilingual_view = false
	local is_bilingual_fallback = false
	local can_toggle_bilingual = false

	local function rebuildPreviewResults()
		local preset_active = dict_self and dict_self._floatingdictionary_preset_lookup_active
		local pinned_only = (not preset_active)
			and type(self.isPinnedDictionariesOnlyEnabled) == "function"
			and self:isPinnedDictionariesOnlyEnabled()
			or false
		local all_ordered = buildPreviewResults(
			results,
			false,
			self:getDictionaryRankMap(),
			type(self.getXRayResultPosition) == "function" and self:getXRayResultPosition() or nil,
			(not preset_active) and type(self.getPinnedDictionaries) == "function" and self:getPinnedDictionaries() or nil,
			pinned_only
		)
		local bilingual_map = (not preset_active) and getBilingualMapSafe(self) or nil
		if not bilingual_map then
			primary_results = all_ordered
			bilingual_results = {}
			is_bilingual_view = false
			is_bilingual_fallback = false
			can_toggle_bilingual = false
			return all_ordered
		end

		primary_results, bilingual_results = partitionBilingualResults(all_ordered, bilingual_map)
		if #bilingual_results == 0 then
			top.showing_bilingual = false
			is_bilingual_view = false
			is_bilingual_fallback = false
			can_toggle_bilingual = false
			return primary_results
		end

		-- Minimal mode hides buttons and metadata, so keep bilingual entries
		-- reachable via swipe right after all monolingual entries.
		if type(self.isMinimalModeEnabled) == "function" and self:isMinimalModeEnabled() then
			local combined = {}
			for _, entry in ipairs(primary_results) do
				table.insert(combined, entry)
			end
			for _, entry in ipairs(bilingual_results) do
				table.insert(combined, entry)
			end
			is_bilingual_view = (#primary_results == 0)
			is_bilingual_fallback = false
			can_toggle_bilingual = false
			return combined
		end

		if #primary_results > 0 then
			is_bilingual_view = (top.showing_bilingual == true)
			is_bilingual_fallback = false
			can_toggle_bilingual = true
			return is_bilingual_view and bilingual_results or primary_results
		end

		-- No monolingual hits: either auto-fallback (or no primary dicts were
		-- queried at all), or show a compact placeholder card with 1-tap reveal.
		local had_primary = hasQueriedPrimaryDictionaries(self, dict_self, bilingual_map)
		local auto_fallback = isBilingualFallbackSafe(self)
		if top.showing_bilingual == true or auto_fallback or not had_primary then
			is_bilingual_view = true
			is_bilingual_fallback = (had_primary and not top.showing_bilingual)
			can_toggle_bilingual = false
			return bilingual_results
		end

		is_bilingual_view = false
		is_bilingual_fallback = false
		can_toggle_bilingual = true
		return { makeEmptyMonolingualEntry(word, bilingual_results) }
	end

	local preview_results = rebuildPreviewResults()
	local anchor_top = self.cascade_anchor_top
	local preview_count = #preview_results

	if preview_count <= 0 then
		return true
	end

	-- Only from the 2nd step onward (and only while breadcrumbs are enabled).
	local show_breadcrumbs = type(self.isBreadcrumbsEnabled) ~= "function" or self:isBreadcrumbsEnabled()
	local breadcrumb_labels = nil
	if show_breadcrumbs and depth > 1 then
		breadcrumb_labels = {}
		for _, cascade_frame in ipairs(self.cascade_history) do
			table.insert(breadcrumb_labels, cascade_frame.word or "")
		end
	end

	local popup
	local opened_full_popup = false
	local current_index = 1
	local stack_had_this_frame = false

	-- Replaces *this* card in place (same cascade level: paging between
	-- dictionary results, changing font size, etc.) -- not a stack push.
	-- On the very first call for this frame, `popup` is still nil, so this
	-- is a no-op and the card below ends up freshly pushed further down.
	local function closeCurrentPopup()
		if popup then
			pcall(function()
				UIManager:close(popup)
			end)
			if type(popup.free) == "function" then
				pcall(popup.free, popup)
			end
			local stack = self.popup_stack
			if stack[#stack] == popup then
				table.remove(stack)
			end
			popup = nil
		end
	end

	-- Visually hides every other card currently in popup_stack (older cascade
	-- steps) *without* touching cascade_history: that list is the sole source
	-- of truth for the breadcrumb trail and for what gets rebuilt when the
	-- user taps a breadcrumb word or navigates back, so it's left completely
	-- untouched here. This only closes the on-screen widgets so that, now
	-- that cards can be shorter than the configured max height (dynamic
	-- popup height), a short new card never leaves an older, differently
	-- sized card peeking out from behind it.
	--
	-- Since onBreadcrumbSelect / renderCascadeFrame always rebuild the target
	-- card from cascade_history rather than assuming it's still alive
	-- underneath, hiding these older widgets here is safe: going back via the
	-- breadcrumb re-renders that step fresh instead of depending on it having
	-- stayed open.
	local function hideOlderStackCards()
		local stack = self.popup_stack
		if not stack then
			return
		end
		for i = #stack, 1, -1 do
			local old_popup = stack[i]
			pcall(function()
				UIManager:close(old_popup)
			end)
			if old_popup and type(old_popup.free) == "function" then
				pcall(old_popup.free, old_popup)
			end
			table.remove(stack, i)
		end
	end

	local function openFullPopup(index)
		opened_full_popup = true
		-- Escalating to the full native dictionary window ends the whole
		-- cascade: close every stacked card (this one and any older ones
		-- still underneath it). Their dict_close_callbacks are skipped;
		-- this frame's own dict_close_callback is handed off below instead.
		self:closeAllCards(false)
		popup = nil

		local preview_index = U.normalizeResultIndex(index or current_index, preview_count)
		local active_entry = preview_results[preview_index] and preview_results[preview_index].result
		self.cascade_history = {}
		if active_entry and active_entry._is_xray and XRayBridge.openNativeResult(self, active_entry) then
			return true
		end

		local source_index = preview_results[preview_index] and preview_results[preview_index].source_index or 1
		local selected_results = U.reorderResultsFromIndex(results, source_index)
		local filtered_results = {}
		for _, entry in ipairs(selected_results or {}) do
			if entry and not entry._is_xray then
				table.insert(filtered_results, entry)
			end
		end
		if #filtered_results == 0 then
			return true
		end
		return self:showOriginalDictionaryPopup(dict_self, word, filtered_results, boxes, link, dict_close_callback)
	end

	-- Fired by the card's own tap-outside/swipe/Back dismissal. Pops just
	-- this one card; if there's a cascade card underneath, it's simply left
	-- showing (already alive, nothing to rebuild). Only ends the whole
	-- session (clearing highlight/selection) if this was the last card.
	local function closePreview()
		if not opened_full_popup then
			self:popCard()
		end
		return true
	end

	local showResult

	local function stepNearbyWord(target_dict, target_word, template_result, prefetched_results)
		local new_results = prefetched_results
		if not new_results or #new_results == 0 then
			new_results = self:lookupWordInFastDict(dict_self, target_dict, target_word, template_result)
		end
		if not new_results or #new_results == 0 then
			return showResult(current_index)
		end
		local merged_results = U.mergeNearbyResults(results, target_dict, new_results)
		word = target_word
		results = merged_results
		top.word = target_word
		top.results = merged_results
		local bilingual_map = getBilingualMapSafe(self)
		if bilingual_map then
			top.showing_bilingual = (bilingual_map[target_dict] == true) and true or false
		end
		preview_results = rebuildPreviewResults()
		preview_count = #preview_results
		if breadcrumb_labels then
			breadcrumb_labels[depth] = target_word
		end
		local target_index = 1
		for idx, entry in ipairs(preview_results) do
			if entry.result and entry.result.dict == target_dict then
				target_index = idx
				break
			end
		end
		return showResult(target_index)
	end

	local function toggleBilingualView(want_bilingual)
		if want_bilingual then
			if #bilingual_results == 0 then
				return true
			end
			top.showing_bilingual = true
		else
			if #primary_results == 0 then
				return true
			end
			top.showing_bilingual = false
		end
		preview_results = rebuildPreviewResults()
		preview_count = #preview_results
		return showResult(1)
	end

	showResult = function(index, scroll_to_bottom)
		current_index = U.normalizeResultIndex(index, preview_count)
		local preview_entry = preview_results[current_index] or preview_results[1] or {}
		local result = preview_entry.result or {}
		local search_text = self:getSearchText(word, result)
		local copy_text = (type(word) == "string" and word ~= "") and word or result.word or search_text
		local bilingual_link_href, bilingual_link_text
		if can_toggle_bilingual and isBilingualInlineLinkSafe(self) then
			if is_bilingual_view then
				bilingual_link_href = "floatdict://primary"
				bilingual_link_text = T(_("Monolingual (%1)"), #primary_results)
			else
				bilingual_link_href = "floatdict://bilingual"
				bilingual_link_text = T(_("Bilingual (%1)"), #bilingual_results)
			end
		end
		local bilingual_badge = is_bilingual_view
			and (is_bilingual_fallback or #primary_results > 0 or top.showing_bilingual == true)
			and true or false
		local preview_payload = self:buildPreviewPayload(word, result, current_index, preview_count, {
			bilingual_badge = bilingual_badge,
			bilingual_link_href = bilingual_link_href,
			bilingual_link_text = bilingual_link_text,
			has_bilingual_menu = can_toggle_bilingual,
		})

		-- Kindle style only: the fixed "Dictionary | <buttons>" tab row from the
		-- reference screenshot -- see FloatingDictionaryPopup.kindle_tabs and
		-- :makeKindleTabsRow above.
		--
		-- "Dictionary" is always the first tab. Right after it, on the very same
		-- row, come the buttons the user marked as shown (text buttons and
		-- buttons from other plugins alike), in exactly the order the user
		-- configured. Hidden buttons never appear, and each button appears
		-- once: none of them is repeated in the footer below.
		--
		-- Resolves an external-plugin action (kind "external_button") to a
		-- function that runs it, or nil when the plugin's button isn't
		-- available for this lookup. Shared by the Kindle tab row and the
		-- regular footer so an external button is wired up exactly the same
		-- way in both places.
		local ordered_results = {}
		for i, entry in ipairs(preview_results) do
			ordered_results[i] = entry.result
		end

		local can_open_results_menu = (preview_count > 1)
			or can_toggle_bilingual
			or (preview_count == 1 and not result.no_result and not result._is_xray and not result._bilingual_empty_primary)

		local function showDictionaryResultsMenu()
			if preview_count < 1 then
				return true
			end
			local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
			if not ok_bd or not ButtonDialog then
				return false
			end
			local menu_width = math.floor(Screen:getWidth() * 0.78)
			local right_width = math.floor(menu_width * 0.5)
			local button_dialog
			local rows = {}
			local is_pinned_fn = type(self.isDictionaryPinned) == "function"
			for idx, entry in ipairs(preview_results) do
				local entry_res = entry.result or {}
				if not entry_res._bilingual_empty_primary then
					local bold = (idx == current_index)
					local entry_dict = entry_res.dict or _("Dictionary")
					local entry_pinned = is_pinned_fn and not entry_res._is_xray and not entry_res.no_result
						and type(entry_res.dict) == "string" and entry_res.dict ~= ""
						and self:isDictionaryPinned(entry_res.dict)
					local entry_dict_label = entry_pinned and ("\xE2\x98\x85 " .. entry_dict) or entry_dict
					local function jumpToEntry()
						if button_dialog then
							UIManager:close(button_dialog)
						end
						showResult(idx)
					end
					table.insert(rows, {
						{
							text = entry_res.word or word or "",
							font_size = 18,
							font_bold = bold,
							align = "left",
							padding_v = Screen:scaleBySize(10),
							callback = jumpToEntry,
						},
						{
							text = entry_dict_label,
							font_size = 18,
							font_bold = bold,
							width = right_width,
							padding_v = Screen:scaleBySize(10),
							callback = jumpToEntry,
						},
					})
				end
			end

			if can_toggle_bilingual then
				local switch_label = is_bilingual_view
					and T(_("Show monolingual (%1)"), #primary_results)
					or T(_("Show bilingual (%1)"), #bilingual_results)
				table.insert(rows, {
					{
						text = switch_label,
						font_size = 18,
						font_bold = true,
						padding_v = Screen:scaleBySize(10),
						callback = function()
							if button_dialog then
								UIManager:close(button_dialog)
							end
							toggleBilingualView(not is_bilingual_view)
						end,
					},
				})
			end

			local can_pin_current = (self.ui and self.ui.doc_settings) ~= nil
				and not result.no_result
				and not result._is_xray
				and not result._bilingual_empty_primary
				and type(result.dict) == "string" and result.dict ~= ""
				and type(self.togglePinnedDictionary) == "function"
			if can_pin_current then
				local active_dict = result.dict
				local active_source_index = preview_entry.source_index
				local is_current_pinned = is_pinned_fn and self:isDictionaryPinned(active_dict)
				table.insert(rows, {
					{
						text = is_current_pinned
							and ("\xE2\x98\x85 " .. _("Unpin"))
							or ("\xE2\x98\x86 " .. _("Pin for this book")),
						font_size = 18,
						font_bold = true,
						padding_v = Screen:scaleBySize(10),
						callback = function()
							if button_dialog then
								UIManager:close(button_dialog)
							end
							local toggled_ok, now_pinned = self:togglePinnedDictionary(active_dict)
							if not toggled_ok then
								return
							end
							preview_results = rebuildPreviewResults()
							preview_count = #preview_results
							if preview_count == 0 then
								self:popCard()
							else
								local new_index = 1
								for new_idx, new_entry in ipairs(preview_results) do
									if (active_source_index and new_entry.source_index == active_source_index)
										or (new_entry.result and new_entry.result.dict == active_dict) then
										new_index = new_idx
										break
									end
								end
								showResult(new_index)
							end
							if type(self.notify) == "function" then
								local msg = now_pinned
									and T(_("Pinned \"%1\" for this book."), active_dict)
									or T(_("Unpinned \"%1\"."), active_dict)
								self:notify(msg)
							end
						end,
					},
				})
			end

			button_dialog = ButtonDialog:new({
				width = menu_width,
				buttons = rows,
			})
			UIManager:show(button_dialog)
			return true
		end

		local external_specs
		local function getExternalCandidate(action)
			external_specs = external_specs
				or self:discoverExternalButtons(dict_self, word, result, current_index, ordered_results, boxes, link)
			for _, candidate in ipairs(external_specs) do
				if self:getExternalButtonKey(candidate) == action.ext_key then
					return candidate
				end
			end
			return nil
		end

		local kindle_style = (preview_payload.style_id == C.POPUP_STYLE_KINDLE)
		local kindle_tab_icons = kindle_style and self:isKindleTabIconsEnabled()
		-- Under Kindle the button row is ALWAYS the tab row next to
		-- "Dictionary" -- also while the cascade breadcrumb is showing
		-- (the popup draws the breadcrumb above it), so the buttons never
		-- fall back to the bottom section.
		local kindle_tabs_shown = kindle_style and not preview_payload.minimal
		local kindle_tabs = nil
		local kindle_pinned_close = nil
		local pin_close_right = type(self.isPinCloseRightEnabled) ~= "function" or self:isPinCloseRightEnabled()
		if kindle_tabs_shown then
			local dict_tab = {
				label = _("Dictionary"),
				active = true,
				callback = can_open_results_menu and showDictionaryResultsMenu or nil,
			}
			if kindle_tab_icons then
				local dict_icon = self:getActionCustomIcon(C.ACTION_KINDLE_DICTIONARY)
				if dict_icon then
					dict_tab.icon_file = dict_icon
				end
			end
			kindle_tabs = { dict_tab }
			-- getVisibleActions() already returns every shown button in the
			-- exact order the user configured (text buttons and external
			-- plugin buttons interleaved as they set them). Nothing is
			-- reordered here: Dictionary first, then that order as-is.
			-- When Pin Close right is ON, ACTION_CLOSE_POPUP is extracted into
			-- kindle_pinned_close so it stays flush right as an "×" icon.
			for _idx, action in ipairs(self:getVisibleActions()) do
				-- The user's own Button Text wins over the default name.
				local tab_label = self:getActionCustomLabel(action.id) or action.label
				local icon_spec = kindle_tab_icons and self:getActionIconSpec(action.id) or nil
				if not action.kind then
					local tab_action_id = action.id
					local tab_disabled = (tab_action_id == C.ACTION_VOCABULARY and result._is_xray)
						or (tab_action_id == C.ACTION_COPY and not self:hasClipboard())
						or nil
					local tab_callback = function()
						local definition_text = (tab_action_id == C.ACTION_VOCABULARY and not result._bilingual_empty_primary)
							and U.htmlToPlainText(result.definition, 500) or nil
						local action_text = (tab_action_id == C.ACTION_COPY) and copy_text or search_text
						return self:runAction(
							tab_action_id, dict_self, action_text, dict_close_callback, definition_text)
					end
					if tab_action_id == C.ACTION_CLOSE_POPUP and pin_close_right then
						local close_spec, is_custom = getPinnedCloseIconInfo(self)
						kindle_pinned_close = {
							id = tab_action_id,
							label = tab_label,
							icon_file = close_spec and close_spec.icon_file or nil,
							icon = close_spec and close_spec.icon or nil,
							is_custom_icon = is_custom,
							callback = tab_callback,
						}
					else
						table.insert(kindle_tabs, {
							id = tab_action_id,
							label = tab_label,
							icon_file = icon_spec and icon_spec.icon_file or nil,
							icon = icon_spec and icon_spec.icon or nil,
							disabled = tab_disabled,
							callback = tab_callback,
						})
					end
				elseif action.kind == "bilingual" then
					local bi_label = self:getActionCustomLabel(action.id)
						or (is_bilingual_view and _("Monolingual") or _("Bilingual"))
					table.insert(kindle_tabs, {
						id = action.id,
						label = bi_label,
						icon_file = icon_spec and icon_spec.icon_file or nil,
						icon = icon_spec and icon_spec.icon or nil,
						disabled = not can_toggle_bilingual,
						callback = can_toggle_bilingual and function()
							return toggleBilingualView(not is_bilingual_view)
						end or nil,
					})
				elseif action.kind == "external_button" then
					local candidate = getExternalCandidate(action)
					if candidate then
						table.insert(kindle_tabs, {
							label = tab_label,
							icon_file = icon_spec and icon_spec.icon_file or nil,
							icon = icon_spec and icon_spec.icon or nil,
							callback = function()
								return self:runExternalButtonCallback(dict_self, candidate, false, nil, { notify_on_error = true })
							end,
						})
					end
					-- Nav arrows (prev/next) are the only kind that stays
					-- on the footer.
				end
			end
		end

		local visible_actions = preview_payload.minimal and {} or self:getVisibleActions()
		local needs_nearby = false
		if not result._is_xray then
			for _, action in ipairs(visible_actions) do
				if action.kind == "word_prev" or action.kind == "word_next" then
					needs_nearby = true
					break
				end
			end
		end
		local nearby = needs_nearby and self:getNearbyDictionaryWords(dict_self, result, word) or nil
		local current_word = (result and not result.no_result and type(result.word) == "string" and result.word ~= "")
			and result.word
			or word
		-- Keep only entries whose headword differs from the currently shown
		-- lemma so .syn bounce-backs (e.g. an inflected neighbor redirecting
		-- back to the same headword) never trap stepping on the same card.
		local function filterDistinctEntries(entries)
			if type(entries) ~= "table" or #entries == 0 then
				return nil
			end
			if type(current_word) ~= "string" or current_word == "" then
				return entries
			end
			local distinct = {}
			for _, entry in ipairs(entries) do
				if entry and entry.word ~= current_word then
					table.insert(distinct, entry)
				end
			end
			if #distinct == 0 then
				return nil
			end
			return distinct
		end
		local function resolveNearby(candidates)
			if not nearby or type(nearby.dict) ~= "string" or nearby.dict == "" then
				return nil, nil
			end
			if type(candidates) ~= "table" then
				return nil, nil
			end
			for _, candidate in ipairs(candidates) do
				if type(candidate) == "string" and candidate ~= "" and candidate ~= current_word then
					local found = self:lookupWordInFastDict(dict_self, nearby.dict, candidate, result)
					local distinct = filterDistinctEntries(found)
					if distinct then
						return candidate, distinct
					end
				end
			end
			return nil, nil
		end

		local action_specs = {}
		for _, action in ipairs(visible_actions) do
			-- Kindle: text buttons, bilingual toggle, AND external-plugin
			-- buttons already show on the tab row next to "Dictionary"; they
			-- are never duplicated down here. Only the prev/next arrows stay
			-- on the footer.
			if kindle_tabs_shown and (not action.kind or action.kind == "external_button" or action.kind == "bilingual") then
				-- skip
			elseif action.kind == "context_button" then
				-- Translate/Wikipedia-only actions (Full, Copy, Details) are
				-- configured in Dictionary bar buttons but never drawn on
				-- Dictionary cards.
			elseif action.kind == "bilingual" then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = not can_toggle_bilingual
				table.insert(action_specs, {
					id = action.id,
					spec = spec,
					keep_open = true,
					callback = function()
						if can_toggle_bilingual then
							return toggleBilingualView(not is_bilingual_view)
						end
					end,
				})
			elseif action.kind == "nav_prev" then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = preview_count <= 1
				table.insert(action_specs, {
					spec = spec,
					callback = function()
						if preview_count > 1 then
							return showResult(current_index - 1)
						end
					end,
					hold_callback = function()
						if preview_count > 1 then
							return showResult(1)
						end
					end,
				})
			elseif action.kind == "nav_next" then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = preview_count <= 1
				table.insert(action_specs, {
					spec = spec,
					callback = function()
						if preview_count > 1 then
							return showResult(current_index + 1)
						end
					end,
					hold_callback = function()
						if preview_count > 1 then
							return showResult(preview_count)
						end
					end,
				})
			elseif action.kind == "word_prev" then
				local spec = self:getActionIconSpec(action.id)
				local prev_candidates = nearby and (nearby.prev_words or (nearby.prev_word and { nearby.prev_word })) or nil
				local prev_word, prev_results = resolveNearby(prev_candidates)
				local target_dict = nearby and nearby.dict or nil
				spec.disabled = not (prev_results and target_dict)
				table.insert(action_specs, {
					spec = spec,
					callback = function()
						if prev_results and target_dict then
							return stepNearbyWord(target_dict, prev_word, result, prev_results)
						end
					end,
				})
			elseif action.kind == "word_next" then
				local spec = self:getActionIconSpec(action.id)
				local next_candidates = nearby and (nearby.next_words or (nearby.next_word and { nearby.next_word })) or nil
				local next_word, next_results = resolveNearby(next_candidates)
				local target_dict = nearby and nearby.dict or nil
				spec.disabled = not (next_results and target_dict)
				table.insert(action_specs, {
					spec = spec,
					callback = function()
						if next_results and target_dict then
							return stepNearbyWord(target_dict, next_word, result, next_results)
						end
					end,
				})
			elseif action.kind == "external_button" then
				local candidate = getExternalCandidate(action)
				if candidate then
					local spec = self:getActionIconSpec(action.id)
					if candidate.disabled then
						spec.disabled = true
					end
					table.insert(action_specs, {
						spec = spec,
						-- Let runExternalButtonCallback close cards AFTER the
						-- plugin callback reads popup/definition/highlight state.
						keep_open = true,
						callback = function()
							return self:runExternalButtonCallback(dict_self, candidate, false, nil, { notify_on_error = true })
						end,
						hold_callback = candidate.hold_callback and function()
							return self:runExternalButtonCallback(dict_self, candidate, true, nil, { notify_on_error = true })
						end or nil,
					})
				end
			else
				local spec = self:getActionIconSpec(action.id)
				if (action.id == C.ACTION_VOCABULARY and result._is_xray)
					or (action.id == C.ACTION_COPY and not self:hasClipboard()) then
					spec.disabled = true
				end
				local pinned_icon_file, pinned_icon_custom
				if action.id == C.ACTION_CLOSE_POPUP then
					local close_spec, is_custom = getPinnedCloseIconInfo(self)
					pinned_icon_file = close_spec and close_spec.icon_file or nil
					pinned_icon_custom = is_custom or nil
				end
				table.insert(action_specs, {
					id = action.id,
					spec = spec,
					pinned_icon_file = pinned_icon_file,
					pinned_icon_custom = pinned_icon_custom,
					-- Told to onActionButton below so it can hold off closing
					-- this card until NetworkMgr:runWhenOnline confirms the
					-- lookup can actually happen (see runAction).
					needs_network = (action.id == C.ACTION_WIKIPEDIA or action.id == C.ACTION_TRANSLATE) or nil,
					-- Edit word / Search dictionary open an InputDialog on top of the
					-- card; Save keeps the card open so closing it later clears the
					-- highlight cleanly; Close popup delegates cleanup to popCard().
					keep_open = (action.id == C.ACTION_EDIT_WORD
						or action.id == C.ACTION_SEARCH_DICT
						or action.id == C.ACTION_VOCABULARY
						or action.id == C.ACTION_COPY
						or action.id == C.ACTION_CLOSE_POPUP) or nil,
					callback = function()
						-- Only "Save for review" actually uses this; computed
						-- lazily here (not for every action) since it's the
						-- current dictionary result's own definition, already
						-- HTML-stripped, used to seed Vocabulary Builder's
						-- entry when that plugin is installed.
						local definition_text = (action.id == C.ACTION_VOCABULARY and not result._bilingual_empty_primary)
							and U.htmlToPlainText(result.definition, 500) or nil
						local action_text = (action.id == C.ACTION_COPY) and copy_text or search_text
						return self:runAction(action.id, dict_self, action_text, dict_close_callback, definition_text)
					end,
				})
			end
		end

		closeCurrentPopup()

		popup = CardRenderer.createPopup(self, preview_payload, {
			pin_close_right = pin_close_right,
			dialog = dict_self and dict_self.dialog,
			result_count = preview_count,
			initial_scroll_to_bottom = scroll_to_bottom and true or false,
			anchor_top = anchor_top,
			boxes = boxes,
			breadcrumb_labels = breadcrumb_labels,
			breadcrumb_callback = function(crumb_index)
				return self:onBreadcrumbSelect(crumb_index)
			end,
			kindle_tabs = kindle_tabs,
			kindle_pinned_close = kindle_pinned_close,
			lookup_word_callback = function(text)
				return self:lookupSelectedWord(dict_self, text)
			end,
			open_results_menu_callback = can_open_results_menu and showDictionaryResultsMenu or nil,
			toggle_bilingual_callback = can_toggle_bilingual and toggleBilingualView or nil,
			actions = action_specs,
			open_callback = function()
				return openFullPopup(current_index)
			end,
			prev_callback = function(scroll_to_bottom_arg)
				return showResult(current_index - 1, scroll_to_bottom_arg)
			end,
			next_callback = function()
				return showResult(current_index + 1)
			end,
			open_button_settings_callback = function()
				return self:showButtonSettingsMenu(function()
					return showResult(current_index)
				end)
			end,
			close_preview_callback = closePreview,
		})

		local is_new_card = not stack_had_this_frame
		stack_had_this_frame = true

		if is_new_card then
			-- This is a brand new cascade step (a fresh lookup pushed on top,
			-- or the target card after a breadcrumb tap): hide every other
			-- card still sitting in popup_stack first, so this new card is
			-- always the only one visible on screen. Their data stays intact
			-- in cascade_history, so the breadcrumb trail and "go back" both
			-- keep working exactly as before -- only the stale on-screen
			-- widgets (which, with dynamic popup height, could otherwise peek
			-- out from behind a shorter new card) are removed.
			hideOlderStackCards()
		end

		table.insert(self.popup_stack, popup)
		self.current_popup = popup
		if is_new_card and animate ~= false then
			-- Brand new card for this cascade frame: left-to-right when it's
			-- a fresh cascade step (root lookup or selecting a word), or
			-- right-to-left when it's re-rendered after going back via the
			-- breadcrumb.
			FloatingDictAnim.animateShow(popup, open_forward)
		else
			-- Same cascade level being redrawn in place (paging results,
			-- font size change, etc.), or restoring after a full-screen
			-- modal: no transition, just show.
			UIManager:show(popup)
		end

		-- UIManager:show always inserts a new (non-modal) widget on top of
		-- every other non-modal widget already in the window stack -- so
		-- the dictionary card just (re)shown above would otherwise end up
		-- ABOVE the small action menu (FloatingActionMenu) whenever the
		-- card is rebuilt after the menu was already showing (e.g. paging
		-- to another dictionary's result via swipe). That silently buried
		-- the action menu underneath the new card: its buttons stopped
		-- receiving taps at all, and a tap landing where they used to be
		-- instead hit the dictionary card's own "tap outside my card"
		-- handling, closing the whole session (both boxes at once) instead
		-- of running the button's action. Re-showing the action menu right
		-- after moves it back to the top of the stack, restoring the
		-- intended order (dictionary card, action menu on top of it) with
		-- no visual change since it doesn't move or repaint differently.
		self:keepActionMenuOnTop()

		return true
	end

	return showResult(1)
end

-- Backwards-compatible alias for older local edits/references.
FloatingDictionary.showFootnotePreview = FloatingDictionary.showPreview

-- =============================================================================
-- Word review ("Palabra recordada")
-- =============================================================================
--
-- Shows one word from the current book's own lookup history (see
-- wordreview.lua) using the exact same floating popup as a normal lookup --
-- same dictionaries, same order, same max-height/scroll behavior -- but:
--   * no breadcrumb/cascade navigation (this isn't part of any lookup trail)
--   * a left-aligned title identifying it as a review
--   * this lookup itself is never recorded into the history (it would
--     otherwise inflate the reviewed word's own count every time it's shown)
--
-- Entirely independent of cascade_history/popup_stack/cascade_dict_self:
-- a review card is deliberately its own, self-contained little session, so
-- it can never interfere with (or be interfered with by) an in-progress
-- cascade of real lookups, and closing it never needs to touch that state.
function FloatingDictionary:orderReviewResults(results, pinned_only)
	return buildPreviewResults(
		results,
		false,
		type(self.getDictionaryRankMap) == "function" and self:getDictionaryRankMap() or nil,
		nil,
		type(self.getPinnedDictionaries) == "function" and self:getPinnedDictionaries() or nil,
		pinned_only and true or false
	)
end

function FloatingDictionary:showReviewPopup(word, results, opts)
	opts = opts or {}
	local raw_results = results
	local function getPinnedList()
		if type(self.getPinnedDictionaries) == "function" then
			return self:getPinnedDictionaries()
		end
		return {}
	end
	local function hasBookPins()
		return (self.ui and self.ui.doc_settings) ~= nil and #getPinnedList() > 0
	end
	local review_pinned_only
	if opts.pinned_only ~= nil then
		review_pinned_only = (opts.pinned_only and hasBookPins()) and true or false
	elseif hasBookPins() and G_reader_settings and type(G_reader_settings.isTrue) == "function" then
		review_pinned_only = G_reader_settings:isTrue(C.SETTING_WORDREVIEW_PINNED_ONLY)
	else
		review_pinned_only = false
	end

	local function makeEmptyPinnedEntry()
		return {
			result = {
				word = word,
				dict = _("Pinned dictionaries"),
				definition = "<p>" .. U.htmlEscape(_("No definition in pinned dictionaries.")) .. "</p>",
				_review_empty_pinned = true,
			},
			source_index = 1,
		}
	end

	local review_showing_bilingual = false
	local review_primary_results = {}
	local review_bilingual_results = {}
	local review_is_bilingual_view = false
	local review_is_bilingual_fallback = false
	local review_can_toggle_bilingual = false

	local function rebuildReviewPreview(source_results, pinned_only_flag)
		local list = buildPreviewResults(
			source_results,
			false,
			type(self.getDictionaryRankMap) == "function" and self:getDictionaryRankMap() or nil,
			type(self.getXRayResultPosition) == "function" and self:getXRayResultPosition() or nil,
			getPinnedList(),
			pinned_only_flag and true or false
		)
		if #list == 0 and pinned_only_flag and hasBookPins() then
			review_primary_results = { makeEmptyPinnedEntry() }
			review_bilingual_results = {}
			review_is_bilingual_view = false
			review_is_bilingual_fallback = false
			review_can_toggle_bilingual = false
			return review_primary_results
		end
		local bilingual_map = getBilingualMapSafe(self)
		if not bilingual_map then
			review_primary_results = list
			review_bilingual_results = {}
			review_is_bilingual_view = false
			review_is_bilingual_fallback = false
			review_can_toggle_bilingual = false
			return list
		end
		review_primary_results, review_bilingual_results = partitionBilingualResults(list, bilingual_map)
		if #review_bilingual_results == 0 then
			review_showing_bilingual = false
			review_is_bilingual_view = false
			review_is_bilingual_fallback = false
			review_can_toggle_bilingual = false
			return review_primary_results
		end
		if type(self.isMinimalModeEnabled) == "function" and self:isMinimalModeEnabled() then
			local combined = {}
			for _, entry in ipairs(review_primary_results) do
				table.insert(combined, entry)
			end
			for _, entry in ipairs(review_bilingual_results) do
				table.insert(combined, entry)
			end
			review_is_bilingual_view = (#review_primary_results == 0)
			review_is_bilingual_fallback = false
			review_can_toggle_bilingual = false
			return combined
		end
		if #review_primary_results > 0 then
			review_is_bilingual_view = review_showing_bilingual
			review_is_bilingual_fallback = false
			review_can_toggle_bilingual = true
			return review_is_bilingual_view and review_bilingual_results or review_primary_results
		end
		local had_primary = hasQueriedPrimaryDictionaries(self, self.ui and self.ui.dictionary, bilingual_map, {
			word_review = true,
			pinned_only = pinned_only_flag,
		})
		local auto_fallback = isBilingualFallbackSafe(self)
		if review_showing_bilingual or auto_fallback or not had_primary then
			review_is_bilingual_view = true
			review_is_bilingual_fallback = (had_primary and not review_showing_bilingual)
			review_can_toggle_bilingual = false
			return review_bilingual_results
		end
		review_is_bilingual_view = false
		review_is_bilingual_fallback = false
		review_can_toggle_bilingual = true
		return { makeEmptyMonolingualEntry(word, review_bilingual_results) }
	end

	local preview_results = rebuildReviewPreview(raw_results, review_pinned_only)
	local preview_count = #preview_results
	if preview_count <= 0 then
		return true
	end

	-- Every review card ever shown (e.g. one left over from opening the
	-- book, plus a new one from waking up right after) is tracked in this
	-- single shared stack on self, exactly like the normal lookup's
	-- popup_stack -- so a brand new review popup can hide the previous one
	-- instead of stacking visibly on top of it, and a tap-outside on
	-- whichever one is topmost can tear down the *entire* stack in one go,
	-- leaving nothing behind. Created lazily so existing instances (from
	-- before this stack existed) still work.
	self.review_popup_stack = self.review_popup_stack or {}

	local review_popup
	local current_index = 1

	-- A brand new review card (e.g. one triggered by waking from sleep)
	-- must not stack visibly on top of a previous, still-open one (e.g.
	-- from opening the book) -- it should simply replace it, the same way
	-- a fresh non-cascaded lookup replaces the whole normal popup_stack.
	-- Closing them here, upfront, means only ever one review widget is
	-- actually on screen at a time.
	local function closePreviousReviewCards()
		while #self.review_popup_stack > 0 do
			local old_popup = table.remove(self.review_popup_stack)
			pcall(function()
				UIManager:close(old_popup)
			end)
			if old_popup and type(old_popup.free) == "function" then
				pcall(old_popup.free, old_popup)
			end
		end
	end
	closePreviousReviewCards()

	-- Closes and removes just this card's own widget from the shared stack,
	-- without touching any other review card that might also be in it.
	local function closeReviewPopup()
		if review_popup then
			pcall(function()
				UIManager:close(review_popup)
			end)
			if type(review_popup.free) == "function" then
				pcall(review_popup.free, review_popup)
			end
			for i, p in ipairs(self.review_popup_stack) do
				if p == review_popup then
					table.remove(self.review_popup_stack, i)
					break
				end
			end
			review_popup = nil
		end
	end

	-- Closes and removes every review card currently in the shared stack,
	-- bottom to top -- used on tap-outside so the whole trail of review
	-- popups disappears at once, exactly like the normal dictionary
	-- popup's tap-outside closes its entire popup_stack. Also exposed on
	-- self so onSuspend/destroy (which have no other reference to any of
	-- these cards, since they're deliberately kept outside
	-- popup_stack/cascade_history) can still find and close them all when
	-- the device goes to sleep or the plugin is torn down.
	local function closeAllReviewPopups()
		while #self.review_popup_stack > 0 do
			local popup = table.remove(self.review_popup_stack)
			pcall(function()
				UIManager:close(popup)
			end)
			if popup and type(popup.free) == "function" then
				pcall(popup.free, popup)
			end
		end
		review_popup = nil
	end
	self.close_review_popup = closeAllReviewPopups

	local showReviewResult

	local function toggleReviewBilingual(want_bilingual)
		if want_bilingual then
			if #review_bilingual_results == 0 then
				return true
			end
			review_showing_bilingual = true
		else
			if #review_primary_results == 0 then
				return true
			end
			review_showing_bilingual = false
		end
		preview_results = rebuildReviewPreview(raw_results, review_pinned_only)
		preview_count = #preview_results
		return showReviewResult(1)
	end

	showReviewResult = function(index, scroll_to_bottom)
		current_index = U.normalizeResultIndex(index, preview_count)
		local preview_entry = preview_results[current_index] or preview_results[1] or {}
		local result = preview_entry.result or {}
		local review_bilingual_href, review_bilingual_text
		if review_can_toggle_bilingual and isBilingualInlineLinkSafe(self) then
			if review_is_bilingual_view then
				review_bilingual_href = "floatdict://primary"
				review_bilingual_text = T(_("Monolingual (%1)"), #review_primary_results)
			else
				review_bilingual_href = "floatdict://bilingual"
				review_bilingual_text = T(_("Bilingual (%1)"), #review_bilingual_results)
			end
		end
		local review_bilingual_badge = review_is_bilingual_view
			and (review_is_bilingual_fallback or #review_primary_results > 0 or review_showing_bilingual)
			and true or false
		local preview_payload = self:buildPreviewPayload(word, result, current_index, preview_count, {
			bilingual_badge = review_bilingual_badge,
			bilingual_link_href = review_bilingual_href,
			bilingual_link_text = review_bilingual_text,
			has_bilingual_menu = review_can_toggle_bilingual,
		})

		-- Only paging and font-size actions are offered here: every other
		-- action (highlight, add to vocabulary, translate, search-in-book,
		-- external dictionary buttons) is built around a real text
		-- selection/dict_self context from an actual lookup, which a review
		-- card -- deliberately triggered on book open, with no selection
		-- involved -- never has. Rather than risk a broken or misleading
		-- action, the review card's footer simply doesn't offer them.
		-- Always emit paging buttons in canonical { prev, next } order so
		-- Word to review stays immune to reversed or incomplete saved orders.
		local prev_action_spec, next_action_spec, bilingual_action_spec
		for _, action in ipairs(self:getVisibleActions()) do
			if action.kind == "nav_prev" and not prev_action_spec then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = preview_count <= 1
				prev_action_spec = {
					id = action.id,
					spec = spec,
					callback = function()
						if preview_count > 1 then
							return showReviewResult(current_index - 1)
						end
					end,
					hold_callback = function()
						if preview_count > 1 then
							return showReviewResult(1)
						end
					end,
				}
			elseif action.kind == "nav_next" and not next_action_spec then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = preview_count <= 1
				next_action_spec = {
					id = action.id,
					spec = spec,
					callback = function()
						if preview_count > 1 then
							return showReviewResult(current_index + 1)
						end
					end,
					hold_callback = function()
						if preview_count > 1 then
							return showReviewResult(preview_count)
						end
					end,
				}
			elseif action.kind == "bilingual" and not bilingual_action_spec then
				local spec = self:getActionIconSpec(action.id)
				spec.disabled = not review_can_toggle_bilingual
				bilingual_action_spec = {
					id = action.id,
					spec = spec,
					keep_open = true,
					callback = function()
						if review_can_toggle_bilingual then
							return toggleReviewBilingual(not review_is_bilingual_view)
						end
					end,
				}
			end
		end
		local action_specs = {}
		if prev_action_spec then
			table.insert(action_specs, prev_action_spec)
		end
		if next_action_spec then
			table.insert(action_specs, next_action_spec)
		end
		if bilingual_action_spec then
			table.insert(action_specs, bilingual_action_spec)
		end

		local has_pins = hasBookPins()
		local can_open_results_menu = (preview_count > 1) or has_pins or review_can_toggle_bilingual

		local function lookupReviewForScope(next_pinned_only)
			if type(opts.on_toggle_scope) == "function" then
				return opts.on_toggle_scope(next_pinned_only)
			end
			if G_reader_settings and type(G_reader_settings.saveSetting) == "function" then
				G_reader_settings:saveSetting(C.SETTING_WORDREVIEW_PINNED_ONLY, next_pinned_only and true or false)
				if type(G_reader_settings.flush) == "function" then
					pcall(G_reader_settings.flush, G_reader_settings)
				end
			end
			local rd = self.ui and self.ui.dictionary
			if rd and type(rd.startSdcv) == "function" then
				local dicts = type(self.getWordReviewDictionaryNames) == "function"
					and self:getWordReviewDictionaryNames(rd, next_pinned_only)
					or (type(self.getActiveDictionaryNames) == "function"
						and self:getActiveDictionaryNames(rd, { ignore_pinned_exclusive = not next_pinned_only })
						or nil)
				if type(dicts) == "table" and #dicts > 0 then
					local saved_msg = rd.lookup_progress_msg
					local prev_explicit = rd._floatingdictionary_explicit_dict_lookup
					rd.lookup_progress_msg = nil
					rd._floatingdictionary_explicit_dict_lookup = true
					local ok_sdcv, fresh = pcall(rd.startSdcv, rd, word, dicts, false)
					rd._floatingdictionary_explicit_dict_lookup = prev_explicit
					rd.lookup_progress_msg = saved_msg
					if ok_sdcv and type(fresh) == "table" then
						return fresh
					end
				end
			end
			return raw_results
		end

		local function showReviewResultsMenu()
			if not can_open_results_menu then
				return true
			end
			local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
			if not ok_bd or not ButtonDialog then
				return false
			end
			local menu_width = math.floor(Screen:getWidth() * 0.78)
			local right_width = math.floor(menu_width * 0.5)
			local button_dialog
			local rows = {}
			local is_pinned_fn = type(self.isDictionaryPinned) == "function"
			for idx, entry in ipairs(preview_results) do
				local entry_res = entry.result or {}
				if not entry_res._review_empty_pinned and not entry_res._bilingual_empty_primary then
					local bold = (idx == current_index)
					local entry_dict = entry_res.dict or _("Dictionary")
					local entry_pinned = is_pinned_fn and not entry_res._is_xray and not entry_res.no_result
						and type(entry_res.dict) == "string" and entry_res.dict ~= ""
						and self:isDictionaryPinned(entry_res.dict)
					local entry_dict_label = entry_pinned and ("\xE2\x98\x85 " .. entry_dict) or entry_dict
					local function jumpToEntry()
						if button_dialog then
							UIManager:close(button_dialog)
						end
						showReviewResult(idx)
					end
					table.insert(rows, {
						{
							text = entry_res.word or word or "",
							font_size = 18,
							font_bold = bold,
							align = "left",
							padding_v = Screen:scaleBySize(10),
							callback = jumpToEntry,
						},
						{
							text = entry_dict_label,
							font_size = 18,
							font_bold = bold,
							width = right_width,
							padding_v = Screen:scaleBySize(10),
							callback = jumpToEntry,
						},
					})
				end
			end

			if review_can_toggle_bilingual then
				local switch_label = review_is_bilingual_view
					and T(_("Show monolingual (%1)"), #review_primary_results)
					or T(_("Show bilingual (%1)"), #review_bilingual_results)
				table.insert(rows, {
					{
						text = switch_label,
						font_size = 18,
						font_bold = true,
						padding_v = Screen:scaleBySize(10),
						callback = function()
							if button_dialog then
								UIManager:close(button_dialog)
							end
							toggleReviewBilingual(not review_is_bilingual_view)
						end,
					},
				})
			end

			if has_pins then
				table.insert(rows, {
					{
						text = review_pinned_only
							and _("Use all dictionaries")
							or ("\xE2\x98\x85 " .. _("Use pinned dictionaries only")),
						font_size = 18,
						font_bold = true,
						padding_v = Screen:scaleBySize(10),
						callback = function()
							if button_dialog then
								UIManager:close(button_dialog)
							end
							local next_pinned_only = not review_pinned_only
							local active_dict = result and not result._review_empty_pinned and result.dict or nil
							local fresh_results = lookupReviewForScope(next_pinned_only)
							local candidate_results = type(fresh_results) == "table" and fresh_results or raw_results
							local next_preview = rebuildReviewPreview(candidate_results, next_pinned_only)
							if #next_preview == 0 then
								if type(self.notify) == "function" then
									self:notify(T(_("No definition found for \"%1\"."), word))
								end
								return
							end
							review_pinned_only = next_pinned_only
							raw_results = candidate_results
							preview_results = next_preview
							preview_count = #preview_results
							local target_idx = 1
							if active_dict then
								for new_idx, new_entry in ipairs(preview_results) do
									if new_entry.result and new_entry.result.dict == active_dict then
										target_idx = new_idx
										break
									end
								end
							end
							showReviewResult(target_idx)
						end,
					},
				})
			end

			if #rows == 0 then
				return true
			end
			button_dialog = ButtonDialog:new({
				width = menu_width,
				buttons = rows,
			})
			UIManager:show(button_dialog)
			return true
		end

		closeReviewPopup()

		local is_kindle_review = (preview_payload.style_id == C.POPUP_STYLE_KINDLE)
		local review_pos_mode = is_kindle_review and self:getPopupPositionMode() or nil
		local close_spec, is_custom_close = getPinnedCloseIconInfo(self)
		local review_close_icon_file = (is_custom_close and close_spec and close_spec.icon_file)
			or self:getActionCustomIcon(C.ACTION_CLOSE)
		review_popup = CardRenderer.createPopup(self, preview_payload, {
			close_icon_file = review_close_icon_file,
			dialog = nil,
			result_count = preview_count,
			initial_scroll_to_bottom = scroll_to_bottom and true or false,
			anchor_top = false,
			popup_position_mode = review_pos_mode,
			center_on_screen = not is_kindle_review,
			custom_title = _("Word to review"),
			actions = action_specs,
			open_results_menu_callback = can_open_results_menu and showReviewResultsMenu or nil,
			toggle_bilingual_callback = review_can_toggle_bilingual and toggleReviewBilingual or nil,
			lookup_word_callback = function(text)
				if not text or text == "" then
					return true
				end
				local dict_self = self.ui and self.ui.dictionary
				if not dict_self or type(dict_self.onLookupWord) ~= "function" then
					return true
				end
				closeAllReviewPopups()
				self:closeAllCards()
				self.cascade_history = {}
				return self:lookupSelectedWord(dict_self, text)
			end,
			open_callback = nil,
			prev_callback = function(scroll_to_bottom_arg)
				return showReviewResult(current_index - 1, scroll_to_bottom_arg)
			end,
			next_callback = function()
				return showReviewResult(current_index + 1)
			end,
			open_button_settings_callback = function()
				return self:showButtonSettingsMenu(function()
					return showReviewResult(current_index)
				end)
			end,
			close_preview_callback = function()
				-- Tap-outside must behave exactly like the normal dictionary
				-- popup: it closes the *entire* stack of currently open
				-- review cards (self.review_popup_stack), leaving nothing
				-- visible, rather than only the topmost one. Going through
				-- self.close_review_popup here -- instead of closing just
				-- this card's own widget -- guarantees every review popup
				-- the plugin currently knows about is torn down together, so
				-- none can survive a tap-outside and stay stuck on screen
				-- swallowing taps for the rest of the session.
				if self.close_review_popup then
					pcall(self.close_review_popup)
				else
					closeReviewPopup()
				end
				return true
			end,
		})

		-- Track this card in the shared stack so a later review popup (e.g.
		-- from the next resume) can close it before showing itself, and so
		-- a tap-outside on any review card closes this one too.
		table.insert(self.review_popup_stack, review_popup)

		-- The real, normal-lookup popup always gets a live dialog widget
		-- here (dialog = dict_self.dialog), because ScrollHtmlWidget/
		-- HtmlBoxWidget uses that reference internally whenever a swipe
		-- (change dictionary) or a scroll/pan (long definitions) triggers
		-- one of its own redraw/dirty calls. The review popup has no
		-- dict_self at all (it isn't triggered by a real lookup), so it was
		-- built with dialog = nil; ScrollHtmlWidget reaching into that nil
		-- reference during exactly those two gestures -- swipe between
		-- dictionaries, or pan/scroll a long definition -- is what crashed
		-- the whole reader. See FloatingDictionaryPopup:init() below, which
		-- now falls back to using the popup itself as the dialog whenever
		-- none was supplied, so the html widget is built with a valid,
		-- always-live reference from the start instead of nil.

		UIManager:show(review_popup)
		return true
	end

	return showReviewResult(1)
end

end

return M
