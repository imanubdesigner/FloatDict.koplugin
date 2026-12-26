local DataStorage = require("datastorage")
local T = require("ffi/util").template
local lfs = require("libs/libkoreader-lfs")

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

-- Small per-language detection rules. Each entry provides:
--   code       ISO-ish short code used internally (also often what shows up
--              in dictionary names, e.g. "es-en", "EN-ES", "spa-eng").
--   chars      a UTF-8 byte-class matching characters distinctive of this
--              language (accented letters, special punctuation, etc.).
--   words      common short function words/particles for this language.
--   endings    common word endings for this language.
--   names      extra name fragments/aliases used to recognize this language
--              in dictionary booknames (ISO 639-1/639-2 codes, English and
--              native language names, etc.).
local LANGUAGE_RULES = {
	{
		code = "es",
		chars = "[\xC3\xA1\xC3\xA9\xC3\xAD\xC3\xB3\xC3\xBA\xC3\xB1\xC2\xBF\xC2\xA1]", -- á é í ó ú ñ ¿ ¡
		words = { "^el ", "^la ", "^los ", "^las ", "^un ", "^una ", "^de ", "^que " },
		endings = { "ci\xC3\xB3n$", "mente$", "^ll" },
		names = { "es", "spa", "spanish", "espa\xC3\xB1ol", "castellano" },
	},
	{
		code = "en",
		chars = nil,
		words = { "^the ", "^an? ", "^of " },
		endings = { "ing$", "tion$", "ly$" },
		names = { "en", "eng", "english", "ingl\xC3\xA9s" },
	},
}

local DEFAULT_LANGUAGE = "en"

-- Tries to recognize a language code/name fragment inside an installed
-- dictionary's display name (e.g. "English-Spanish", "es-en Diccionario",
-- "Spanish Translation Dictionary"). Returns the LANGUAGE_RULES code, or
-- nil if nothing recognizable was found.
local function findLanguageInDictName(lower_name, rule)
	for _, alias in ipairs(rule.names or {}) do
		-- Match as a whole "word" (surrounded by non-letters or string
		-- edges) so e.g. "es" doesn't match inside "best" or "testing".
		if lower_name:find("%f[%a]" .. alias .. "%f[%A]") then
			return true
		end
	end
	return false
end

-- Heuristically decides whether an installed dictionary looks like a
-- bilingual "translation dictionary" (as opposed to a monolingual
-- definitions dictionary), and if so, which language(s) it connects.
-- A dictionary counts as a translation dictionary when its name mentions
-- two different known languages (e.g. "English-Spanish"), or the word
-- "translation"/"traducci\xC3\xB3n" together with at least one known language.
local function classifyDictionaryName(dict_name)
	local lower_name = tostring(dict_name or ""):lower()
	local matched_codes = {}

	for _, rule in ipairs(LANGUAGE_RULES) do
		if findLanguageInDictName(lower_name, rule) then
			table.insert(matched_codes, rule.code)
		end
	end

	local mentions_translation = lower_name:find("translat")
		or lower_name:find("traducc")
		or lower_name:find("traduc")

	local is_translation_dict = (#matched_codes >= 2) or (mentions_translation and #matched_codes >= 1)

	return is_translation_dict, matched_codes
end


local M = {
	classifyDictionaryName = classifyDictionaryName,
}

function M.attach(FloatingDictionary)

-- Active KOReader dictionaries ---------------------------------------------
-- Returns the list of currently enabled dictionary booknames as configured by
-- KOReader (including any active dictionary preset / profile, global
-- dicts_order, and per-book preferred_dictionaries), minus any dictionary
-- disabled specifically for the current book (doc_disabled_dicts).
-- Falls back to getDictionaryOrderSetting() only when ReaderDictionary is not
-- available (e.g. docless file-browser context or minimal test stubs).
function FloatingDictionary:getActiveDictionaryNames(rd)
	rd = rd or (self.ui and self.ui.dictionary)
	if rd and type(rd.enabled_dict_names) == "table" then
		local doc_disabled = type(rd.doc_disabled_dicts) == "table" and rd.doc_disabled_dicts or nil
		local active = {}
		local seen = {}
		for _, name in ipairs(rd.enabled_dict_names) do
			if not seen[name] and not (doc_disabled and doc_disabled[name]) then
				seen[name] = true
				table.insert(active, name)
			end
		end
		return active
	end
	return self:getDictionaryOrderSetting()
end

function FloatingDictionary:hasCustomDictionaryOrder()
	local saved = G_reader_settings:readSetting(C.SETTING_DICTIONARY_ORDER)
	return type(saved) == "table" and #saved > 0
end

function FloatingDictionary:resetDictionaryOrderSetting()
	if G_reader_settings.delSetting then
		G_reader_settings:delSetting(C.SETTING_DICTIONARY_ORDER)
	else
		G_reader_settings:saveSetting(C.SETTING_DICTIONARY_ORDER, nil)
	end
end

-- Dictionary display order -------------------------------------------------
-- User-ranked list of installed dictionaries (see SETTING_DICTIONARY_ORDER
-- above for the full rationale). When no custom FloatDict order has been
-- saved yet, starts from KOReader's active dictionary order (preserving
-- presets/profiles and per-book priority) followed by any remaining installed
-- dictionaries on disk. Any name in a saved order that no longer corresponds
-- to an installed dictionary is silently dropped.
function FloatingDictionary:getDictionaryOrderSetting()
	local installed = self:getInstalledDictionaryNames()
	local installed_set = {}
	for _, name in ipairs(installed) do
		installed_set[name] = true
	end

	local saved = G_reader_settings:readSetting(C.SETTING_DICTIONARY_ORDER)
	if type(saved) ~= "table" then
		saved = {}
	end

	local seen = {}
	local order = {}
	for _, name in ipairs(saved) do
		if installed_set[name] and not seen[name] then
			seen[name] = true
			table.insert(order, name)
		end
	end

	local rd = self.ui and self.ui.dictionary
	if rd and type(rd.enabled_dict_names) == "table" then
		for _, name in ipairs(rd.enabled_dict_names) do
			if installed_set[name] and not seen[name] then
				seen[name] = true
				table.insert(order, name)
			end
		end
	end

	for _, name in ipairs(installed) do
		if not seen[name] then
			seen[name] = true
			table.insert(order, name)
		end
	end

	return order
end

function FloatingDictionary:setDictionaryOrderSetting(order)
	G_reader_settings:saveSetting(C.SETTING_DICTIONARY_ORDER, order)
end

-- Swaps dict_name with its neighbor in the given direction (-1 = up/earlier,
-- 1 = down/later) and persists the new order. No-op at either end, or if
-- dict_name isn't currently in the (synced) order for any reason.
function FloatingDictionary:moveDictionaryInOrder(dict_name, direction)
	local order = self:getDictionaryOrderSetting()

	local current_pos
	for pos, name in ipairs(order) do
		if name == dict_name then
			current_pos = pos
			break
		end
	end
	if not current_pos then
		return
	end

	local target_pos = current_pos + direction
	if target_pos < 1 or target_pos > #order then
		return
	end

	order[current_pos], order[target_pos] = order[target_pos], order[current_pos]
	self:setDictionaryOrderSetting(order)
end

-- Returns { [dict_name] = rank_number, ... } for O(1) lookups when sorting
-- lookup results, rank 1 = shown first -- ONLY when the user explicitly saved
-- a custom FloatDict "Dictionary order". Returns nil otherwise so KOReader's
-- own dictionary order (presets, profiles, dicts_order, per-book preferred
-- dictionaries) is preserved untouched.
function FloatingDictionary:getDictionaryRankMap()
	local saved = G_reader_settings:readSetting(C.SETTING_DICTIONARY_ORDER)
	if type(saved) ~= "table" or #saved == 0 then
		return nil
	end
	local ranks = {}
	for pos, name in ipairs(saved) do
		if not ranks[name] then
			ranks[name] = pos
		end
	end
	return ranks
end

-- Submenu (plain native KOReader Menu items, same family of widgets as
-- genVisibleActionsMenu above -- no custom widget code)
-- opened from the "Dictionary order" entry: one row per installed
-- dictionary, showing its current rank ("1.", "2.", ...) and its name, plus
-- a "Move up" / "Move down" pair of rows right underneath acting on
-- whichever dictionary the user tapped last.
function FloatingDictionary:genDictionaryOrderMenu()
	local order = self:getDictionaryOrderSetting()

	if #order == 0 then
		return {
			{
				text = _("No dictionaries found. Install or enable a dictionary first."),
				enabled = false,
			},
		}
	end

	self._dict_order_selected = self._dict_order_selected or order[1]

	local selected_still_installed = false
	for _, name in ipairs(order) do
		if name == self._dict_order_selected then
			selected_still_installed = true
			break
		end
	end
	if not selected_still_installed then
		self._dict_order_selected = order[1]
	end

	local function refresh(touchmenu_instance)
		if not touchmenu_instance then
			return
		end
		touchmenu_instance.item_table = self:genDictionaryOrderMenu()
		touchmenu_instance:updateItems()
	end

	local items = {}

	table.insert(items, {
		text = _("Tap a dictionary to select it, then use \"Move up\" / \"Move down\" below to set its priority. Dictionaries higher on this list appear first when you look up a word."),
		enabled = false,
		separator = true,
	})

	table.insert(items, {
		text_func = function()
			return T(_("Move up: %1"), self._dict_order_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveDictionaryInOrder(self._dict_order_selected, -1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			return T(_("Move down: %1"), self._dict_order_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveDictionaryInOrder(self._dict_order_selected, 1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text = _("Reset to default"),
		enabled_func = function()
			return self:hasCustomDictionaryOrder()
		end,
		keep_menu_open = true,
		separator = true,
		callback = function(touchmenu_instance)
			self:resetDictionaryOrderSetting()
			self._dict_order_selected = nil
			refresh(touchmenu_instance)
		end,
	})

	for pos, dict_name in ipairs(order) do
		table.insert(items, {
			text_func = function()
				return T("%1. %2", pos, dict_name)
			end,
			radio = true,
			checked_func = function()
				return self._dict_order_selected == dict_name
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self._dict_order_selected = dict_name
				refresh(touchmenu_instance)
			end,
		})
	end

	return items
end

-- Visual paginated modal with inline ↑/↓ reorder buttons on every dictionary
-- row and Reset to default in the footer (reuses ReorderListPopup).
function FloatingDictionary:showDictionaryOrderPopup(touchmenu_instance)
	local ReorderListPopup = requireLocal("modules/reorder_list_popup")
	local UIManager = require("ui/uimanager")

	local popup = ReorderListPopup:new({
		title = _("Dictionary order"),
		hint = _("Higher dictionaries appear first."),
		empty_text = _("No dictionaries found. Install or enable a dictionary first."),
		border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil,
		border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil,
		get_rows = function()
			local order = self:getDictionaryOrderSetting()
			local rows = {}
			for pos, dict_name in ipairs(order) do
				table.insert(rows, {
					kind = "selected",
					id = dict_name,
					label = T("%1. %2", pos, dict_name),
					can_up = pos > 1,
					can_down = pos < #order,
					show_remove = false,
					on_up = function(pop)
						self:moveDictionaryInOrder(dict_name, -1)
						pop:followId(dict_name, "selected")
						pop:rebuild()
					end,
					on_down = function(pop)
						self:moveDictionaryInOrder(dict_name, 1)
						pop:followId(dict_name, "selected")
						pop:rebuild()
					end,
				})
			end
			return rows
		end,
		footer_left = {
			text = _("Reset to default"),
			enabled_func = function()
				return self:hasCustomDictionaryOrder()
			end,
			on_tap = function(pop)
				self:resetDictionaryOrderSetting()
				self._dict_order_selected = nil
				pop.page = 1
				pop:rebuild()
			end,
		},
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end,
	})
	UIManager:show(popup)
	return popup
end

-- Extracts a short "quick translation" string out of a translation
-- dictionary's (usually HTML) definition, for display as
-- "word &#8594; translation" next to the headword. Tries a few structural
-- patterns common in bilingual sdcv dictionaries before falling back to
-- just taking the first line of plain text.
function FloatingDictionary:extractPrimaryTranslation(definition)
	if not definition or definition == "" then
		return ""
	end

	-- 1. Strip <font class="grammar">...</font>-style tags and similar.
	local clean_html = definition:gsub("<font[^>]*>.-</font>", "")

	-- 2. First try inside <li><div>...</div></li> list items.
	for match in clean_html:gmatch("<li>%s*<div[^>]*>%s*([^<]+)%s*</div>%s*</li>") do
		local trimmed = match:match("^%s*(.-)%s*$")
		if trimmed and #trimmed > 0 then
			return trimmed
		end
	end

	-- 3. Then try plain <div>...</div> blocks.
	for match in clean_html:gmatch("<div[^>]*>%s*([^<]+)%s*</div>") do
		local trimmed = match:match("^%s*(.-)%s*$")
		if trimmed and #trimmed > 0 then
			return trimmed
		end
	end

	-- 4. Fallback: first line of the plain-text definition.
	local plain_text = definition:gsub("<[^>]+>", ""):match("^%s*(.-)%s*$")
	if plain_text and #plain_text > 0 then
		local first_line = plain_text:match("([^\r\n]+)")
		if first_line then
			return first_line:match("^%s*(.-)%s*$")
		end
		return plain_text
	end

	return ""
end

-- Translation-dictionary auto-detection -----------------------------------
-- Independent from the definition dictionaries already used for the card
-- body: this automatically decides which installed sdcv dictionary(ies)
-- are queried for the short "word -> translation" quick preview next to
-- the headword, based purely on the detected language of the looked-up
-- word -- no user configuration involved (see below).

-- Language auto-detection ------------------------------------------------
-- The plugin no longer asks the user to pick translation dictionaries by
-- hand. Instead it guesses the looked-up word's language from its own
-- spelling, then automatically figures out which installed dictionaries are
-- "translation dictionaries" (bilingual, e.g. an English->Spanish sdcv
-- dictionary) and prioritizes the ones matching the detected language pair.
-- This is designed to scale to more languages later without any settings
-- UI: adding a new language just means adding its detection rule and
-- dictionary-name hints below.

-- Rough heuristic to guess a looked-up word/phrase's language, purely from
-- its own spelling -- no book metadata involved. Falls back to
-- DEFAULT_LANGUAGE when nothing distinctive is found, since sdcv will
-- simply return no_result if that guess is wrong and nothing gets shown.
function FloatingDictionary:guessWordLanguage(word)
	word = tostring(word or ""):lower()
	if word == "" then
		return DEFAULT_LANGUAGE
	end

	for _, rule in ipairs(LANGUAGE_RULES) do
		if rule.chars and word:find(rule.chars) then
			return rule.code
		end
	end

	for _, rule in ipairs(LANGUAGE_RULES) do
		for _, pattern in ipairs(rule.words or {}) do
			if word:find(pattern) then
				return rule.code
			end
		end
		for _, pattern in ipairs(rule.endings or {}) do
			if word:find(pattern) then
				return rule.code
			end
		end
	end

	return DEFAULT_LANGUAGE
end

-- Scans installed dictionaries and automatically builds the list to query
-- for the quick "word -> translation" preview: every installed dictionary
-- that looks like a translation dictionary (see classifyDictionaryName)
-- and is relevant to the detected source language, ordered so the best
-- language match comes first. No user configuration involved.
function FloatingDictionary:getTranslationDictionaries(word)
	local source_lang = self:guessWordLanguage(word)
	local installed = self:getInstalledDictionaryNames()

	local matching = {}
	local other_translation = {}

	for _, dict_name in ipairs(installed) do
		local is_translation_dict, matched_codes = classifyDictionaryName(dict_name)
		if is_translation_dict then
			local matches_source = false
			for _, code in ipairs(matched_codes) do
				if code == source_lang then
					matches_source = true
					break
				end
			end
			if matches_source then
				table.insert(matching, dict_name)
			else
				table.insert(other_translation, dict_name)
			end
		end
	end

	-- Dictionaries matching the detected source language first, then any
	-- other translation dictionaries as a fallback (e.g. only one
	-- translation dictionary is installed and the language guess was off).
	local ordered = {}
	for _, name in ipairs(matching) do
		table.insert(ordered, name)
	end
	for _, name in ipairs(other_translation) do
		table.insert(ordered, name)
	end

	return ordered
end

-- In-memory cache for disk-scanned .ifo booknames, invalidated when data_dir
-- changes, root directory mtime changes, or invalidateInstalledDictionariesCache()
-- is called (e.g. when the user explicitly opens the Dictionary order menu).
-- Kept separate from enabled_dict_names so profile/preset switches always show
-- live enabled dictionaries without rescanning FAT32.
local installed_dicts_cache = {
	data_dir = nil,
	mtime = nil,
	ext_mtime = nil,
	names = nil,
}

function FloatingDictionary:invalidateInstalledDictionariesCache()
	installed_dicts_cache.data_dir = nil
	installed_dicts_cache.mtime = nil
	installed_dicts_cache.ext_mtime = nil
	installed_dicts_cache.names = nil
end

-- Scans the StarDict data directories (same layout ReaderDictionary uses)
-- for installed dictionaries' display names, so the settings menu can list
-- them as checkable options without the user typing anything by hand.
function FloatingDictionary:getInstalledDictionaryNames()
	local names = {}
	local seen = {}

	if self.ui and self.ui.dictionary and self.ui.dictionary.enabled_dict_names then
		for _, name in ipairs(self.ui.dictionary.enabled_dict_names) do
			if not seen[name] then
				table.insert(names, name)
				seen[name] = true
			end
		end
	end

	local data_dir = (self.ui and self.ui.dictionary and self.ui.dictionary.data_dir)
		or (G_defaults and G_defaults:readSetting("STARDICT_DATA_DIR"))
		or (os.getenv("STARDICT_DATA_DIR"))
		or (DataStorage:getDataDir() .. "/data/dict")

	local mtime = lfs.attributes(data_dir, "modification")
	local ext_mtime = lfs.attributes(data_dir .. "_ext", "modification")
	local cached_names
	if installed_dicts_cache.names
		and installed_dicts_cache.data_dir == data_dir
		and installed_dicts_cache.mtime == mtime
		and installed_dicts_cache.ext_mtime == ext_mtime then
		cached_names = installed_dicts_cache.names
	else
		cached_names = {}
		local scanned_seen = {}
		local function scanDir(path)
			local ok, iter, dir_obj = pcall(lfs.dir, path)
			if ok then
				for name in iter, dir_obj do
					if name ~= "." and name ~= ".." and name ~= "res" then
						local fullpath = path .. "/" .. name
						local attr = lfs.attributes(fullpath)
						if attr and attr.mode == "directory" then
							scanDir(fullpath)
						elseif attr and attr.mode == "file" and fullpath:match("%.ifo$") then
							local f = io.open(fullpath, "r")
							if f then
								local content = f:read("*all")
								f:close()
								local dictname = content:match("\nbookname=(.-)\r?\n") or content:match("^bookname=(.-)\r?\n")
								if dictname and not scanned_seen[dictname] then
									table.insert(cached_names, dictname)
									scanned_seen[dictname] = true
								end
							end
						end
					end
				end
			end
		end

		scanDir(data_dir)
		scanDir(data_dir .. "_ext")
		installed_dicts_cache.data_dir = data_dir
		installed_dicts_cache.mtime = mtime
		installed_dicts_cache.ext_mtime = ext_mtime
		installed_dicts_cache.names = cached_names
	end

	for _, dictname in ipairs(cached_names) do
		if not seen[dictname] then
			table.insert(names, dictname)
			seen[dictname] = true
		end
	end

	table.sort(names)
	return names
end

-- Runs an sdcv lookup restricted to `dictionary_list`, returning the first
-- non-empty result. Compares dictionary names trimmed (not exact-string)
-- since sdcv's own res.dict can differ slightly from the .ifo bookname
-- shown in the settings menu; if nothing matches by name, falls back to the
-- first real result anyway, since sdcv was already restricted to this list.
function FloatingDictionary:lookupInDictionaryList(word, dictionary_list)
	if not word or word == "" or type(dictionary_list) ~= "table" or #dictionary_list == 0 then
		return nil
	end

	local dict_inst = self.ui and self.ui.dictionary
	if not dict_inst or not dict_inst.startSdcv then
		return nil
	end

	local saved_msg = dict_inst.lookup_progress_msg
	dict_inst.lookup_progress_msg = nil

	local ok, results = pcall(function()
		return dict_inst:startSdcv(word, dictionary_list, false)
	end)

	dict_inst.lookup_progress_msg = saved_msg

	if not ok or not results or type(results) ~= "table" or #results == 0 then
		return nil
	end

	for _, wanted_dict in ipairs(dictionary_list) do
		local wanted_trimmed = U.trim(wanted_dict)
		for _, res in ipairs(results) do
			local definition = tostring(res.definition or ""):match("^%s*(.-)%s*$")
			if U.trim(res.dict or "") == wanted_trimmed and not res.no_result and definition ~= "" then
				return res
			end
		end
	end

	for _, res in ipairs(results) do
		local definition = tostring(res.definition or ""):match("^%s*(.-)%s*$")
		if not res.no_result and definition ~= "" then
			return res
		end
	end

	return nil
end

end

return M
