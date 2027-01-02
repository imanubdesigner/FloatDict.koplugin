local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local logger = require("logger")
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
local FloatingTranslate = requireLocal("modules/floating_translate")
local Screen = Device.screen

local M = {}

local function wikipediaImageSizeLabel(size)
	if size == C.WIKIPEDIA_IMAGE_SIZE_MEDIUM then
		return _("Medium")
	elseif size == C.WIKIPEDIA_IMAGE_SIZE_LARGE then
		return _("Large")
	end
	return _("Small")
end

-- Strips ReaderWikipedia's trailing "(full article : N kB, = M x this intro length)"
-- line before passing an intro extract into the Translator.
function M.stripFullArticleHint(text)
	if type(text) ~= "string" then
		return ""
	end
	local cleaned = text:gsub("\n+%([^()\n]-%d+%s*kB[^()\n]-%)%s*$", "")
	cleaned = cleaned:gsub("^%s*%([^()\n]-%d+%s*kB[^()\n]-%)%s*$", "")
	return U.trim(cleaned)
end

function M.attach(FloatingDictionary)

function FloatingDictionary:isFloatingWikipediaEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_FLOATING_WIKIPEDIA_ENABLED)
end

function FloatingDictionary:setFloatingWikipediaEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_FLOATING_WIKIPEDIA_ENABLED, enabled and true or false)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:isWikipediaFullpageEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED)
end

function FloatingDictionary:setWikipediaFullpageEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_FULLPAGE_ENABLED, enabled and true or false)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getWikipediaFullpageStyle()
	local saved = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_FULLPAGE_STYLE)
	for _idx, style in ipairs(Styles.POPUP_STYLES) do
		if style.id == saved then
			return saved
		end
	end
	return C.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT
end

function FloatingDictionary:setWikipediaFullpageStyle(style_id)
	local valid = false
	for _idx, style in ipairs(Styles.POPUP_STYLES) do
		if style.id == style_id then
			valid = true
			break
		end
	end
	if not valid then
		style_id = C.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_FULLPAGE_STYLE, style_id)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
	return style_id
end

function FloatingDictionary:getWikipediaFullpageCorners()
	local saved = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_FULLPAGE_CORNERS)
	if type(saved) == "string" and C.VALID_WIKIPEDIA_FULLPAGE_CORNERS[saved] then
		return saved
	end
	return C.WIKIPEDIA_FULLPAGE_CORNERS_DEFAULT
end

function FloatingDictionary:setWikipediaFullpageCorners(mode)
	if not C.VALID_WIKIPEDIA_FULLPAGE_CORNERS[mode] then
		mode = C.WIKIPEDIA_FULLPAGE_CORNERS_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_FULLPAGE_CORNERS, mode)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
	return mode
end

function FloatingDictionary:isWikipediaFullpageBreadcrumbsEnabled()
	local saved = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS)
	if saved ~= nil then
		return saved == true
	end
	return type(self.isBreadcrumbsEnabled) ~= "function" or self:isBreadcrumbsEnabled()
end

function FloatingDictionary:setWikipediaFullpageBreadcrumbsEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS, enabled and true or false)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:isWikipediaShowFullButtonEnabled()
	local wiki_vis = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS)
	if G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_INHERIT_BUTTONS) == false
		and type(wiki_vis) == "table" and wiki_vis[C.ACTION_WIKI_FULL] ~= nil then
		return wiki_vis[C.ACTION_WIKI_FULL] and true or false
	end
	if type(self.isActionVisible) == "function" then
		return self:isActionVisible(C.ACTION_WIKI_FULL)
	end
	local saved = G_reader_settings:readSetting(C.SETTING_VISIBLE_ACTIONS)
	if type(saved) == "table" and saved[C.ACTION_WIKI_FULL] ~= nil then
		return saved[C.ACTION_WIKI_FULL] and true or false
	end
	return G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON) ~= false
end

function FloatingDictionary:setWikipediaShowFullButtonEnabled(enabled)
	local flag = enabled and true or false
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON, flag)
	if type(self.setActionVisible) == "function" then
		self:setActionVisible(C.ACTION_WIKI_FULL, flag)
	else
		local saved = G_reader_settings:readSetting(C.SETTING_VISIBLE_ACTIONS)
		if type(saved) ~= "table" then
			saved = {}
		end
		saved[C.ACTION_WIKI_FULL] = flag
		G_reader_settings:saveSetting(C.SETTING_VISIBLE_ACTIONS, saved)
	end
	local wiki_vis = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS)
	if type(wiki_vis) == "table" then
		wiki_vis[C.ACTION_WIKI_FULL] = flag
		G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS, wiki_vis)
	end
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:isWikipediaShowImagesEnabled()
	return G_reader_settings:isTrue(C.SETTING_WIKIPEDIA_SHOW_IMAGES)
end

function FloatingDictionary:setWikipediaShowImagesEnabled(enabled)
	local flag = enabled and true or false
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_SHOW_IMAGES, flag)
	if flag and not G_reader_settings:nilOrTrue("wikipedia_show_image") then
		G_reader_settings:makeTrue("wikipedia_show_image")
	end
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getWikipediaImageSize()
	local size = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_IMAGE_SIZE)
	if C.WIKIPEDIA_IMAGE_SIZE_RATIOS[size] then
		return size
	end
	return C.WIKIPEDIA_IMAGE_SIZE_DEFAULT
end

function FloatingDictionary:setWikipediaImageSize(size)
	if not C.WIKIPEDIA_IMAGE_SIZE_RATIOS[size] then
		size = C.WIKIPEDIA_IMAGE_SIZE_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_IMAGE_SIZE, size)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getWikipediaCardHeightOverride()
	local saved = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_CARD_HEIGHT_RATIO)
	if type(saved) ~= "number" then
		return nil
	end
	return math.max(C.CARD_HEIGHT_RATIO_MIN, math.min(C.CARD_HEIGHT_RATIO_MAX, saved))
end

function FloatingDictionary:getWikipediaCardHeightRatio()
	local override = self:getWikipediaCardHeightOverride()
	if override then
		return override
	end
	if type(self.getCardHeightRatio) == "function" then
		return self:getCardHeightRatio()
	end
	return C.PANEL_MAX_HEIGHT_RATIO
end

function FloatingDictionary:setWikipediaCardHeightRatio(ratio)
	if ratio == nil then
		if G_reader_settings.delSetting then
			G_reader_settings:delSetting(C.SETTING_WIKIPEDIA_CARD_HEIGHT_RATIO)
		else
			G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_CARD_HEIGHT_RATIO, nil)
		end
		if G_reader_settings.flush then
			G_reader_settings:flush()
		end
		return nil
	end
	ratio = math.max(C.CARD_HEIGHT_RATIO_MIN, math.min(C.CARD_HEIGHT_RATIO_MAX, ratio))
	G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_CARD_HEIGHT_RATIO, ratio)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
	return ratio
end

function FloatingDictionary:showWikipediaCardHeightDialog(touchmenu_instance)
	local SpinWidget = require("ui/widget/spinwidget")
	local min_percent = math.floor(C.CARD_HEIGHT_RATIO_MIN * 100 + 0.5)
	local max_percent = math.floor(C.CARD_HEIGHT_RATIO_MAX * 100 + 0.5)
	local default_percent = math.floor(C.WIKIPEDIA_CARD_HEIGHT_DEFAULT_CUSTOM * 100 + 0.5)
	local override = self:getWikipediaCardHeightOverride()
	local current_percent = override and math.floor(override * 100 + 0.5) or default_percent
	local is_fixed = type(self.isCardHeightFixed) == "function" and self:isCardHeightFixed()

	UIManager:show(SpinWidget:new{
		title_text = is_fixed and _("Wikipedia card height") or _("Wikipedia max card height"),
		info_text = T(
			is_fixed
				and _("Percentage of the screen height used by Wikipedia cards (%1-%2).")
				or _("Maximum percentage of the screen height for Wikipedia cards (%1-%2). Short summaries shrink to fit below this limit."),
			min_percent, max_percent
		),
		value = current_percent,
		value_min = min_percent,
		value_max = max_percent,
		value_step = 5,
		value_hold_step = 10,
		default_value = default_percent,
		unit = "%",
		ok_text = _("Set"),
		ok_always_enabled = true,
		callback = function(spin)
			self:setWikipediaCardHeightRatio(spin.value / 100)
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

function FloatingDictionary:cancelWikiImageTask()
	self._wiki_image_gen = (self._wiki_image_gen or 0) + 1
	local task = self._wiki_image_task
	self._wiki_image_task = nil
	if task and type(UIManager.unschedule) == "function" then
		pcall(UIManager.unschedule, UIManager, task)
	end
end

function FloatingDictionary:closeWikipediaPopup()
	self:cancelWikiImageTask()
	if self.wiki_popup then
		local popup = self.wiki_popup
		self.wiki_popup = nil
		pcall(function()
			UIManager:close(popup)
		end)
		if type(popup.free) == "function" then
			pcall(popup.free, popup)
		elseif type(popup.freeThumbnail) == "function" then
			popup:freeThumbnail()
		end
	end
end

function FloatingDictionary:showFloatingWikipedia(wiki_self, word, results, boxes, dict_close_callback)
	if type(results) ~= "table" or #results == 0 then
		return true
	end
	self:closeWikipediaPopup()
	if type(self.closeTranslatePopup) == "function" then
		self:closeTranslatePopup()
	end
	local active_hl = (self.ui and self.ui.highlight) or (type(wiki_self) == "table" and wiki_self.highlight or nil)
	if active_hl and active_hl.highlight_dialog then
		local hl_dialog = active_hl.highlight_dialog
		active_hl.highlight_dialog = nil
		pcall(UIManager.close, UIManager, hl_dialog)
	end

	local bridge = self._pending_bridge_ctx
	self._pending_bridge_ctx = nil
	if (type(boxes) ~= "table" or #boxes == 0) and bridge and bridge.boxes then
		boxes = bridge.boxes
	end
	local cascade_ctx = (bridge and bridge.cascade_ctx) or self._wiki_root_cascade_ctx or nil
	if not dict_close_callback and bridge and bridge.close_callback then
		dict_close_callback = bridge.close_callback
	end

	local is_child_of_fullpage = (bridge and bridge.from_wiki_fullpage == true)
		or (type(self._wiki_fullpages) == "table" and #self._wiki_fullpages > 0)
	if not is_child_of_fullpage then
		if cascade_ctx and not self._wiki_root_cascade_ctx then
			self._wiki_root_cascade_ctx = cascade_ctx
		end
		if dict_close_callback and not self._wiki_root_close_callback then
			self._wiki_root_close_callback = dict_close_callback
		end
	end

	local base_trail
	local is_restore_trail = bridge and bridge.wiki_restore_trail == true
	local inherited_from_parent_summary = (bridge and bridge.from_wiki_summary == true) or false
	if is_restore_trail and type(bridge.wiki_trail) == "table" then
		base_trail = CardRenderer.copyWikiTrail(bridge.wiki_trail)
	elseif bridge and type(bridge.wiki_trail) == "table" then
		base_trail = CardRenderer.copyWikiTrail(bridge.wiki_trail)
		if bridge.replace_wiki_tail and #base_trail > 0 and base_trail[#base_trail].kind == "wiki_summary" then
			local replaced = table.remove(base_trail)
			if replaced.from_parent_summary then
				inherited_from_parent_summary = true
			end
		end
	elseif type(self._wiki_cascade) == "table" and #self._wiki_cascade > 0 then
		base_trail = CardRenderer.copyWikiTrail(self._wiki_cascade)
	else
		base_trail = CardRenderer.buildWikiTrailFromContext(cascade_ctx, boxes)
	end

	local summary_step = is_restore_trail and base_trail[#base_trail] or nil
	if is_restore_trail and summary_step then
		self._wiki_cascade = base_trail
	else
		summary_step = CardRenderer.makeWikiSummaryStep(word, results[1], boxes, false)
		if inherited_from_parent_summary then
			summary_step.from_parent_summary = true
		end
		if is_child_of_fullpage and dict_close_callback and not inherited_from_parent_summary then
			summary_step.child_close_cb = dict_close_callback
		end
		self._wiki_cascade = CardRenderer.appendWikiStep(base_trail, summary_step)
	end
	local summary_trail = self._wiki_cascade

	local plugin = self
	local total = #results
	local current_index = 1
	local closed_cb_called = false

	local function trimCascadeToTopFullpage()
		local fullpages = plugin._wiki_fullpages
		if type(fullpages) == "table" and #fullpages > 0 then
			local top_step = fullpages[#fullpages]._wiki_step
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
			return true
		end
		return false
	end

	local function invokeCloseCallback()
		if not closed_cb_called then
			closed_cb_called = true
			if dict_close_callback then
				pcall(dict_close_callback)
			end
		end
	end

	local function closeSelf()
		if not closed_cb_called
			and summary_step and summary_step.from_parent_summary
			and type(plugin.onWikiBreadcrumbSelect) == "function"
			and type(summary_trail) == "table" and #summary_trail > 1
			and summary_trail[#summary_trail - 1]
			and summary_trail[#summary_trail - 1].kind == "wiki_summary"
			and plugin._wiki_cascade == summary_trail then
			closed_cb_called = true
			return plugin:onWikiBreadcrumbSelect(#summary_trail - 1)
		end
		if closed_cb_called then
			plugin:closeWikipediaPopup()
			trimCascadeToTopFullpage()
			return true
		end
		plugin:closeWikipediaPopup()
		invokeCloseCallback()
		if not trimCascadeToTopFullpage() then
			CardRenderer.clearSession(plugin, plugin.ui and plugin.ui.dictionary, plugin.ui and plugin.ui.highlight)
		end
		return true
	end

	local showResult

	local WIKI_HYPHEN_SUBDOMAINS = {
		["bat-smg"] = true,
		["be-tarask"] = true,
		["be-x-old"] = true,
		["cbk-zam"] = true,
		["fiu-vro"] = true,
		["map-bms"] = true,
		["nds-nl"] = true,
		["roa-rup"] = true,
		["roa-tara"] = true,
		["zh-classical"] = true,
		["zh-min-nan"] = true,
		["zh-yue"] = true,
	}
	local ISO3_TO_WIKI = {
		ara = "ar",
		chi = "zh",
		deu = "de",
		dut = "nl",
		eng = "en",
		fra = "fr",
		fre = "fr",
		ger = "de",
		ita = "it",
		jpn = "ja",
		kor = "ko",
		nld = "nl",
		pol = "pl",
		por = "pt",
		rus = "ru",
		spa = "es",
		tur = "tr",
		zho = "zh",
	}
	local function normalizeWikiLang(code)
		if type(code) ~= "string" then
			return nil
		end
		local norm = U.trim(code):lower():gsub("_", "-")
		if norm == "" or norm == "c" or norm == "posix" then
			return nil
		end
		if not WIKI_HYPHEN_SUBDOMAINS[norm] then
			local primary = norm:match("^([a-z]+)%-")
			if primary then
				norm = primary
			end
		end
		if ISO3_TO_WIKI[norm] then
			norm = ISO3_TO_WIKI[norm]
		end
		if not norm:match("^[a-z][a-z%-]+$") then
			return nil
		end
		return norm
	end

	local function resolveResultLang(entry)
		if type(entry) ~= "table" then
			return nil
		end
		local norm = normalizeWikiLang(entry.lang)
		if norm then
			return norm
		end
		if type(entry.dict) == "string" then
			local suffix = entry.dict:match("^Wikipedia%s+([A-Za-z][A-Za-z_%-]+)$")
			if suffix then
				return normalizeWikiLang(suffix)
			end
		end
		return nil
	end

	local function getWikiModule()
		if type(wiki_self) == "table" then
			return wiki_self
		end
		return plugin.ui and plugin.ui.wikipedia or nil
	end

	local function getWikipediaLanguages(active_lang)
		local langs = {}
		local seen = {}
		local function addLang(code)
			local norm = normalizeWikiLang(code)
			if norm and not seen[norm] then
				seen[norm] = true
				table.insert(langs, norm)
			end
		end
		local function collectLangs(src)
			if type(src) == "string" then
				for token in src:gmatch("[^,%s;]+") do
					addLang(token)
				end
			elseif type(src) == "table" then
				if #src > 0 then
					for _, item in ipairs(src) do
						if type(item) == "string" then
							addLang(item)
						elseif type(item) == "table" and type(item.lang) == "string" then
							addLang(item.lang)
						end
					end
				else
					local keys = {}
					for k, v in pairs(src) do
						if type(k) == "string" and v == true then
							table.insert(keys, k)
						end
					end
					table.sort(keys)
					for _, k in ipairs(keys) do
						addLang(k)
					end
				end
			end
		end

		local configured = G_reader_settings and G_reader_settings:readSetting("wikipedia_languages")
		if configured ~= nil then
			collectLangs(configured)
		end
		local wiki_obj = getWikiModule()
		if #langs == 0 and wiki_obj and type(wiki_obj.getWikiLanguages) == "function" then
			local ok_wl, wiki_langs_api = pcall(wiki_obj.getWikiLanguages, wiki_obj)
			if ok_wl and wiki_langs_api ~= nil then
				collectLangs(wiki_langs_api)
			end
		end
		if #langs == 0 and wiki_obj and wiki_obj.wiki_languages ~= nil then
			collectLangs(wiki_obj.wiki_languages)
		end
		local norm_active = normalizeWikiLang(active_lang)
		if norm_active and not seen[norm_active] then
			table.insert(langs, 1, norm_active)
		end
		logger.dbg("FloatingDictionary: Wikipedia languages resolved:", #langs, table.concat(langs, ","))
		return langs
	end

	local function showConfigureWikiLanguagesDialog(reopen_cb)
		local ok_id, InputDialog = pcall(require, "ui/widget/inputdialog")
		if not ok_id or not InputDialog then
			return false
		end
		local cur = results[current_index] or results[1]
		local existing = getWikipediaLanguages(resolveResultLang(cur))
		local input_dlg
		input_dlg = InputDialog:new({
			title = _("Wikipedia languages"),
			description = _("Comma-separated language codes (e.g. en, it, de). Leave empty for KOReader default."),
			input = table.concat(existing, ", "),
			buttons = {
				{
					{
						text = _("Cancel"),
						id = "close",
						callback = function()
							UIManager:close(input_dlg)
						end,
					},
					{
						text = _("Save"),
						is_enter_default = true,
						callback = function()
							local raw = U.trim(input_dlg:getInputText() or "")
							local wiki_obj = getWikiModule()
							if raw == "" then
								if G_reader_settings then
									if G_reader_settings.delSetting then
										G_reader_settings:delSetting("wikipedia_languages")
									else
										G_reader_settings:saveSetting("wikipedia_languages", nil)
									end
									if G_reader_settings.flush then
										G_reader_settings:flush()
									end
								end
								if wiki_obj and type(wiki_obj.wiki_languages) == "table" then
									wiki_obj.wiki_languages = {}
								end
								UIManager:close(input_dlg)
								if type(reopen_cb) == "function" then
									reopen_cb()
								end
								return
							end
							local parsed = {}
							local seen_parsed = {}
							for token in raw:gmatch("[^,%s;]+") do
								local norm = normalizeWikiLang(token)
								if norm and not seen_parsed[norm] then
									seen_parsed[norm] = true
									table.insert(parsed, norm)
								end
							end
							if #parsed == 0 then
								if type(plugin.notify) == "function" then
									plugin:notify(_("Enter valid language codes (e.g. en, it, de)."))
								end
								return
							end
							if G_reader_settings then
								G_reader_settings:saveSetting("wikipedia_languages", parsed)
								if G_reader_settings.flush then
									G_reader_settings:flush()
								end
							end
							if wiki_obj and type(wiki_obj.wiki_languages) == "table" then
								wiki_obj.wiki_languages = parsed
							end
							UIManager:close(input_dlg)
							if type(reopen_cb) == "function" then
								reopen_cb()
							end
						end,
					},
				},
			},
		})
		UIManager:show(input_dlg)
		if type(input_dlg.onShowKeyboard) == "function" then
			input_dlg:onShowKeyboard()
		end
		return true
	end

	local function showWikiLanguagesMenu()
		local cur = results[current_index] or results[1]
		local cur_lang = resolveResultLang(cur)
		local wiki_langs = getWikipediaLanguages(cur_lang)
		local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
		if not ok_bd or not ButtonDialog then
			return false
		end
		local menu_width = math.floor(Screen:getWidth() * 0.68)
		local pad_v = Screen:scaleBySize(10)
		local dlg
		local rows = {}
		local lang_row = {}
		for _, lang_code in ipairs(wiki_langs) do
			local is_active = (cur_lang ~= nil and lang_code == cur_lang)
			local target_lang = lang_code
			table.insert(lang_row, {
				text = is_active and ("\xE2\x9C\x93 " .. target_lang:upper()) or target_lang:upper(),
				font_size = 18,
				font_bold = is_active,
				padding_v = pad_v,
				callback = function()
					if dlg then
						UIManager:close(dlg)
					end
					if is_active then
						return
					end
					-- Search the original queried word (not the previous
					-- language's resolved article title) with is_sane=false,
					-- matching KOReader's DictQuickLookup summary lookup.
					local query = (type(word) == "string" and U.trim(word) ~= "" and word)
						or (cur and cur.word) or ""
					local function runLangLookup()
						local wiki_obj = getWikiModule()
						if wiki_obj and type(wiki_obj.setLastSelectedLanguage) == "function" then
							pcall(wiki_obj.setLastSelectedLanguage, wiki_obj, target_lang)
						end
						plugin:closeWikipediaPopup()
						plugin._pending_bridge_ctx = {
							boxes = boxes,
							cascade_ctx = cascade_ctx,
							close_callback = dict_close_callback,
							wiki_trail = CardRenderer.copyWikiTrail(summary_trail),
							replace_wiki_tail = true,
							from_wiki_fullpage = is_child_of_fullpage,
							from_wiki_summary = summary_step and summary_step.from_parent_summary or nil,
						}
						if plugin.ui and plugin.ui.handleEvent then
							closed_cb_called = true
							logger.dbg("FloatingDictionary: Wikipedia language switch query=", query, "lang=", target_lang)
							plugin.ui:handleEvent(Event:new("LookupWikipedia", query, false, boxes, false, target_lang, dict_close_callback))
						end
					end
					local ok_nm, NetworkMgr = pcall(require, "ui/network/manager")
					if ok_nm and NetworkMgr and type(NetworkMgr.runWhenOnline) == "function" then
						NetworkMgr:runWhenOnline(runLangLookup)
					else
						runLangLookup()
					end
				end,
			})
			if #lang_row >= 3 then
				table.insert(rows, lang_row)
				lang_row = {}
			end
		end
		if #lang_row > 0 then
			table.insert(rows, lang_row)
		end
		table.insert(rows, {
			{
				text = _("Configure languages…"),
				font_size = 18,
				padding_v = pad_v,
				callback = function()
					if dlg then
						UIManager:close(dlg)
					end
					showConfigureWikiLanguagesDialog(showWikiLanguagesMenu)
				end,
			},
		})
		dlg = ButtonDialog:new({
			title = _("Wikipedia languages"),
			width = menu_width,
			buttons = rows,
		})
		UIManager:show(dlg)
		return true
	end

	local function showWikiResultsMenu()
		if total <= 1 then
			return true
		end
		local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
		if not ok_bd or not ButtonDialog then
			return false
		end
		local menu_width = math.floor(Screen:getWidth() * 0.78)
		local right_width = math.floor(menu_width * 0.4)
		local dlg
		local rows = {}
		for idx, entry in ipairs(results) do
			local bold = (idx == current_index)
			local function jumpTo()
				if dlg then
					UIManager:close(dlg)
				end
				showResult(idx)
			end
			table.insert(rows, {
				{
					text = entry.word or word or "",
					font_size = 18,
					font_bold = bold,
					align = "left",
					callback = jumpTo,
				},
				{
					text = entry.dict or _("Wikipedia"),
					font_size = 18,
					font_bold = bold,
					width = right_width,
					callback = jumpTo,
				},
			})
		end
		dlg = ButtonDialog:new({
			width = menu_width,
			buttons = rows,
		})
		UIManager:show(dlg)
		return true
	end

	showResult = function(index)
		current_index = U.normalizeResultIndex(index, total)
		local result = results[current_index] or results[1]
		local title = U.trim(result.word or word or _("Wikipedia"))
		if summary_step then
			local updated = CardRenderer.makeWikiSummaryStep(word, result, boxes, false)
			summary_step.word = updated.word
			summary_step.query = updated.query
			summary_step.lang = updated.lang
			summary_step.cached_summary = updated.cached_summary
		end
		local can_open_wiki_menu = (total > 1)
		local meta_text = result.dict or _("Wikipedia")
		local definition = tostring(result.definition or "")
		local clean_definition = M.stripFullArticleHint(definition)
		local has_summary = (clean_definition ~= "")
		local display_definition = has_summary
			and clean_definition
			or _("No summary available. Open the full article to read it.")
		local is_body_rtl = (has_summary and result.rtl_lang == true) or FloatingTranslate.isRtlText(display_definition)
		local is_header_rtl = (result.rtl_lang == true) or FloatingTranslate.isRtlText(title)
		local counter_text = (total > 1) and string.format(" \xC2\xB7 %d/%d", current_index, total) or nil

		local wiki_justify = has_summary and (not is_body_rtl)
			and (not G_reader_settings or G_reader_settings:nilOrTrue("dict_justify"))
		local wiki_extra_css = (wiki_justify and ".floatingdictionary-wiki-body {\n    text-align: justify;\n}\n" or "")
			.. (has_summary
				and ".floatingdictionary-wiki-body p {\n    margin: 0 0 0.5em 0;\n    text-indent: 1.2em;\n}\n"
				or ".floatingdictionary-wiki-body p {\n    margin: 0;\n    font-style: italic;\n}\n")
			.. ".floatingdictionary-wiki-body p:last-child {\n    margin-bottom: 0;\n}\n"
		local payload = CardRenderer.buildStyledPayload(plugin, {
			header_text = title,
			counter_text = counter_text,
			meta_text = meta_text,
			body_html = '<div class="floatingdictionary-wiki-body">'
				.. U.plainTextToHtml(display_definition) .. "</div>",
			extra_css = wiki_extra_css,
			interactive_meta = can_open_wiki_menu,
			is_rtl = is_body_rtl,
			is_header_rtl = is_header_rtl,
		})

		local function openFullArticle()
			plugin._pending_bridge_ctx = {
				boxes = boxes,
				cascade_ctx = cascade_ctx,
				close_callback = dict_close_callback,
				wiki_trail = CardRenderer.copyWikiTrail(summary_trail),
				from_wiki_fullpage = is_child_of_fullpage,
			}
			plugin:closeWikipediaPopup()
			if plugin.ui and plugin.ui.handleEvent then
				closed_cb_called = true
				plugin.ui:handleEvent(Event:new("LookupWikipedia", result.word or word, true, boxes, true, result.lang, dict_close_callback))
			end
			return true
		end

		local function openDictPivot()
			plugin:closeWikipediaPopup()
			if not is_child_of_fullpage then
				CardRenderer.clearWikiCascadeState(plugin)
			end
			if cascade_ctx and type(plugin.restoreCascadeContext) == "function" then
				if plugin:restoreCascadeContext(cascade_ctx, false) then
					closed_cb_called = true
					return true
				end
			end
			invokeCloseCallback()
			return plugin:lookupSelectedWord(plugin.ui and plugin.ui.dictionary, result.word or word)
		end

		local function openTranslatePivot()
			local extract = M.stripFullArticleHint(definition)
			if extract == "" then
				extract = title
			end
			if type(plugin.isFloatingTranslateEnabled) == "function" and plugin:isFloatingTranslateEnabled() then
				plugin._pending_bridge_ctx = {
					boxes = boxes,
					cascade_ctx = cascade_ctx,
					close_callback = dict_close_callback,
				}
				closed_cb_called = true
				plugin:closeWikipediaPopup()
				return plugin:translateText(extract)
			end
			plugin:closeWikipediaPopup()
			invokeCloseCallback()
			return plugin:translateText(extract)
		end

		local function runSave()
			return plugin:addSelectionToWordReview(title, M.stripFullArticleHint(definition))
		end

		local dict_self = plugin.ui and plugin.ui.dictionary
		local ui_highlight = plugin.ui and plugin.ui.highlight
		local can_highlight = CardRenderer.hasSelectionPositions(plugin, ui_highlight)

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

		local function runHighlight()
			plugin:closeWikipediaPopup()
			seedSelection()
			return plugin:highlightSelection(nil, nil)
		end

		local function runAddNote()
			plugin:closeWikipediaPopup()
			seedSelection()
			return plugin:addNoteForSelection(nil, nil)
		end

		local function runSearchBook()
			plugin:closeWikipediaPopup()
			invokeCloseCallback()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
			return plugin:showSearchDialog(title)
		end

		local function runEditWord()
			return plugin:showEditWordDialog(dict_self, title)
		end

		local function runHistory()
			plugin:closeWikipediaPopup()
			if not cascade_ctx then
				invokeCloseCallback()
				CardRenderer.clearSession(plugin, dict_self, ui_highlight)
			end
			return plugin:showLookupHistory(dict_self, cascade_ctx)
		end

		local function runOpenVocab()
			plugin:closeWikipediaPopup()
			invokeCloseCallback()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
			return plugin:openVocabBuilder()
		end

		local function runSettings()
			plugin:closeWikipediaPopup()
			invokeCloseCallback()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
			return plugin:onFloatDictOpenMenu()
		end

		local kindle_style = (payload.style_id == C.POPUP_STYLE_KINDLE)
		local kindle_tabs = nil
		local kindle_pinned_close = nil
		local pin_close_right = type(plugin.isPinCloseRightEnabled) ~= "function" or plugin:isPinCloseRightEnabled()
		local actions = {}

		local show_full = plugin:isWikipediaShowFullButtonEnabled()
		local visible_ids = CardRenderer.getCardVisibleActionIds(plugin, C.WIKIPEDIA_ALLOWED_ACTIONS, C.WIKIPEDIA_DEFAULT_BUTTONS, "wikipedia")

		local ext_specs
		local function getExternalCandidate(action_id)
			if type(action_id) ~= "string" or action_id:sub(1, 4) ~= "ext:" then
				return nil
			end
			if not ext_specs then
				if type(plugin.discoverContextExternalButtons) == "function" then
					ext_specs = plugin:discoverContextExternalButtons("wikipedia", {
						word = title,
						definition = clean_definition,
						result = result,
						results = results,
						result_index = current_index,
						dictionary = meta_text,
						lang = result.lang,
						dict_self = dict_self,
						boxes = boxes,
						ui_highlight = ui_highlight,
						popup = plugin.wiki_popup,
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
						plugin:closeWikipediaPopup()
					end,
					notify_on_error = true,
					keep_card_on_error = true,
				})
			end
			return true
		end

		local has_clipboard = type(plugin.hasClipboard) ~= "function" or plugin:hasClipboard()
		local spec_by_id = {
			[C.ACTION_WIKI_FULL] = show_full and { label = _("Full"), needs_network = true, callback = openFullArticle } or nil,
			[C.ACTION_WIKI_LANG] = { label = _("Language"), keep_open = true, callback = showWikiLanguagesMenu },
			[C.ACTION_SEARCH_DICT] = { label = _("Dict"), callback = openDictPivot },
			[C.ACTION_TRANSLATE] = { label = _("Translate"), needs_network = true, callback = openTranslatePivot },
			[C.ACTION_VOCABULARY] = { label = _("Save"), keep_open = true, callback = runSave },
			[C.ACTION_COPY] = {
				label = _("Copy"),
				keep_open = true,
				disabled = (not has_clipboard) or nil,
				callback = function()
					return plugin:copyTextToClipboard(title)
				end,
			},
			[C.ACTION_HIGHLIGHT] = can_highlight and { label = _("Highlight"), callback = runHighlight } or nil,
			[C.SMALL_MENU_ACTION_ADD_NOTE] = can_highlight and { label = _("Note"), callback = runAddNote } or nil,
			[C.ACTION_SEARCH_BOOK] = { label = _("Search"), callback = runSearchBook },
			[C.ACTION_EDIT_WORD] = { label = _("Edit"), keep_open = true, callback = runEditWord },
			[C.ACTION_LOOKUP_HISTORY] = { label = _("History"), callback = runHistory },
			[C.ACTION_OPEN_VOCAB] = { label = _("Vocab"), callback = runOpenVocab },
			[C.ACTION_SETTINGS] = { label = _("Settings"), callback = runSettings },
		}

		if kindle_style and not payload.minimal then
			local kindle_tab_icons = plugin:isKindleTabIconsEnabled()
			local function tabIcon(action_id)
				if not kindle_tab_icons then
					return nil, nil
				end
				local spec = CardRenderer.getActionSpec(plugin, action_id, nil)
				return spec and spec.icon_file or nil, spec and spec.icon or nil
			end

			kindle_tabs = {
				{
					label = _("Wikipedia"),
					active = true,
					callback = can_open_wiki_menu and showWikiResultsMenu or nil,
				},
			}
			local has_close_tab = false
			for _idx, action_id in ipairs(visible_ids) do
				if action_id == C.ACTION_CLOSE_POPUP then
					has_close_tab = true
					if not pin_close_right then
						table.insert(kindle_tabs, { id = C.ACTION_CLOSE_POPUP, label = _("Close"), callback = closeSelf })
					end
				elseif action_id == C.ACTION_NAV_PREV and total > 1 then
					table.insert(actions, {
						id = C.ACTION_NAV_PREV,
						spec = CardRenderer.getActionSpec(plugin, C.ACTION_NAV_PREV, "<"),
						callback = function() return showResult(current_index - 1) end,
						hold_callback = function() return showResult(1) end,
					})
				elseif action_id == C.ACTION_NAV_NEXT and total > 1 then
					table.insert(actions, {
						id = C.ACTION_NAV_NEXT,
						spec = CardRenderer.getActionSpec(plugin, C.ACTION_NAV_NEXT, ">"),
						callback = function() return showResult(current_index + 1) end,
						hold_callback = function() return showResult(total) end,
					})
				elseif type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
					local candidate = getExternalCandidate(action_id)
					if candidate then
						local ic_file, ic_name = tabIcon(action_id)
						table.insert(kindle_tabs, CardRenderer.buildExternalButtonEntry(
							plugin, action_id, candidate, runExternal,
							{ icon_file = ic_file, icon = ic_name }
						))
					end
				else
					local def = spec_by_id[action_id]
					if def then
						local ic_file, ic_name = tabIcon(action_id)
						local cb = def.callback
						if def.needs_network then
							cb = function()
								local NetworkMgr = require("ui/network/manager")
								NetworkMgr:runWhenOnline(def.callback)
							end
						end
						table.insert(kindle_tabs, {
							id = action_id,
							label = def.label,
							icon_file = ic_file,
							icon = ic_name,
							disabled = def.disabled or nil,
							callback = cb,
						})
					end
				end
			end
			if pin_close_right and has_close_tab then
				kindle_pinned_close = CardRenderer.makeKindlePinnedClose(plugin, _("Close"), closeSelf)
			end
		elseif not payload.minimal then
			for _idx, action_id in ipairs(visible_ids) do
				if action_id == C.ACTION_NAV_PREV and total > 1 then
					table.insert(actions, {
						id = C.ACTION_NAV_PREV,
						spec = CardRenderer.getActionSpec(plugin, C.ACTION_NAV_PREV, "<"),
						callback = function() return showResult(current_index - 1) end,
						hold_callback = function() return showResult(1) end,
					})
				elseif action_id == C.ACTION_NAV_NEXT and total > 1 then
					table.insert(actions, {
						id = C.ACTION_NAV_NEXT,
						spec = CardRenderer.getActionSpec(plugin, C.ACTION_NAV_NEXT, ">"),
						callback = function() return showResult(current_index + 1) end,
						hold_callback = function() return showResult(total) end,
					})
				elseif action_id == C.ACTION_CLOSE_POPUP then
					table.insert(actions, CardRenderer.makeCloseAction(plugin, closeSelf))
				elseif type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
					local candidate = getExternalCandidate(action_id)
					if candidate then
						table.insert(actions, CardRenderer.buildExternalButtonEntry(
							plugin, action_id, candidate, runExternal
						))
					end
				else
					local def = spec_by_id[action_id]
					if def then
						local spec = CardRenderer.getActionSpec(plugin, action_id, def.label)
						if def.disabled then
							spec.disabled = true
						end
						table.insert(actions, {
							id = action_id,
							spec = spec,
							needs_network = def.needs_network or nil,
							keep_open = def.keep_open or nil,
							callback = def.callback,
						})
					end
				end
			end
		end

		local function buildPopup(thumb_widget, thumb_bb)
			local show_bc
			if is_child_of_fullpage and type(plugin.isWikipediaFullpageBreadcrumbsEnabled) == "function" then
				show_bc = plugin:isWikipediaFullpageBreadcrumbsEnabled()
			else
				show_bc = type(plugin.isBreadcrumbsEnabled) ~= "function" or plugin:isBreadcrumbsEnabled()
			end
			local bc_labels, bc_callback
			if show_bc and type(summary_trail) == "table" and #summary_trail > 1
				and type(plugin.onWikiBreadcrumbSelect) == "function" then
				bc_labels = CardRenderer.formatWikiBreadcrumbLabels(summary_trail)
				bc_callback = function(crumb_index)
					return plugin:onWikiBreadcrumbSelect(crumb_index)
				end
			end
			return CardRenderer.createPopup(plugin, payload, {
				dialog = (wiki_self and wiki_self.dialog) or (plugin.ui and plugin.ui.dialog) or plugin.ui,
				card_height_ratio = plugin:getWikipediaCardHeightRatio(),
				thumbnail_widget = thumb_widget,
				thumbnail_bb = thumb_bb,
				result_count = total,
				anchor_top = U.shouldAnchorTop(boxes),
				boxes = boxes,
				breadcrumb_labels = bc_labels,
				breadcrumb_callback = bc_callback,
				breadcrumb_above_header = true,
				kindle_tabs = kindle_tabs,
				kindle_pinned_close = kindle_pinned_close,
				actions = actions,
				open_results_menu_callback = can_open_wiki_menu and showWikiResultsMenu or nil,
				prev_callback = function() return showResult(current_index - 1) end,
				next_callback = function() return showResult(current_index + 1) end,
				lookup_word_callback = function(text, hold_duration)
					local query = type(text) == "string" and U.trim(text) or ""
					if query == "" then
						return true
					end
					-- Match full-screen article selection routing:
					-- 1 word: short -> Dictionary, hold >= 3s -> Wikipedia.
					-- 2+ words: short -> Wikipedia, hold >= 3s -> Dictionary.
					-- Keep this summary card open until a replacement result
					-- arrives so Dictionary "No results found" or cancelled
					-- lookups never destroy the parent summary card.
					local long_hold = CardRenderer.isLongWikiHold(hold_duration)
					if CardRenderer.selectionGoesToDictionary(query, long_hold) then
						return plugin:lookupSelectedWord(plugin.ui and plugin.ui.dictionary, query)
					end
					if plugin.ui and plugin.ui.handleEvent then
						plugin._pending_bridge_ctx = {
							boxes = boxes,
							cascade_ctx = cascade_ctx,
							wiki_trail = CardRenderer.copyWikiTrail(summary_trail),
							from_wiki_fullpage = is_child_of_fullpage,
							from_wiki_summary = true,
						}
						plugin.ui:handleEvent(Event:new("LookupWikipedia", query, nil, boxes, false, result.lang, nil))
					end
					return true
				end,
				close_preview_callback = closeSelf,
			})
		end

		plugin:closeWikipediaPopup()
		local popup = buildPopup(nil, nil)
		plugin.wiki_popup = popup
		UIManager:show(popup)

		local first_image = plugin:isWikipediaShowImagesEnabled()
			and type(result.images) == "table"
			and result.images[1]
			or nil
		local has_bb = type(first_image) == "table" and (first_image.bb ~= nil or first_image.hi_bb ~= nil)
		local load_bb_func = type(first_image) == "table" and first_image.load_bb_func or nil
		if (has_bb or type(load_bb_func) == "function") and type(UIManager.scheduleIn) == "function" then
			local my_gen = plugin._wiki_image_gen
			local function freeBb(bb)
				if bb and type(bb.free) == "function" then
					pcall(bb.free, bb)
				end
			end
			local function clearAndFreeImageBuffers(img)
				local lo_bb = img.bb
				local hi_bb = img.hi_bb
				img.bb = nil
				img.hi_bb = nil
				freeBb(lo_bb)
				if hi_bb ~= lo_bb then
					freeBb(hi_bb)
				end
			end
			local function takeImageBb(img, prefer_hi)
				local bb, stale_bb
				if prefer_hi and img.hi_bb ~= nil then
					bb = img.hi_bb
					stale_bb = img.bb
				elseif img.bb ~= nil then
					bb = img.bb
					stale_bb = img.hi_bb
				elseif img.hi_bb ~= nil then
					bb = img.hi_bb
				end
				img.bb = nil
				img.hi_bb = nil
				if stale_bb and stale_bb ~= bb then
					freeBb(stale_bb)
				end
				return bb
			end
			local function loadThumb()
				plugin._wiki_image_task = nil
				if my_gen ~= plugin._wiki_image_gen or plugin.wiki_popup ~= popup then
					return
				end
				-- KOReader's Wikipedia image_load_bb_func(hi_res) populates
				-- first_image.hi_bb (hi_res=true) or first_image.bb (false)
				-- in place and returns true if interrupted or nil otherwise.
				local image_size = plugin:getWikipediaImageSize()
				local want_hi = (image_size == C.WIKIPEDIA_IMAGE_SIZE_MEDIUM
					or image_size == C.WIKIPEDIA_IMAGE_SIZE_LARGE)
				local has_hi_source = first_image.hi_source ~= nil
					and first_image.hi_source ~= false
					and first_image.hi_source ~= ""
				local bb = nil
				if want_hi and has_hi_source then
					local ok_hi, dismissed_hi = true, nil
					if first_image.hi_bb == nil and type(load_bb_func) == "function" then
						ok_hi, dismissed_hi = pcall(load_bb_func, true)
					end
					if my_gen ~= plugin._wiki_image_gen or plugin.wiki_popup ~= popup then
						clearAndFreeImageBuffers(first_image)
						return
					end
					if not ok_hi then
						logger.warn("FloatingDictionary: Wikipedia hi-res thumbnail load failed:", dismissed_hi)
						local stray_hi = first_image.hi_bb
						first_image.hi_bb = nil
						if stray_hi ~= first_image.bb then
							freeBb(stray_hi)
						end
					elseif dismissed_hi == true then
						clearAndFreeImageBuffers(first_image)
						return
					else
						bb = takeImageBb(first_image, true)
					end
				end
				if not bb then
					local ok_lo, dismissed_lo = true, nil
					if first_image.bb == nil and first_image.hi_bb == nil and type(load_bb_func) == "function" then
						ok_lo, dismissed_lo = pcall(load_bb_func, false)
					end
					if not ok_lo then
						logger.warn("FloatingDictionary: Wikipedia thumbnail load failed:", dismissed_lo)
						clearAndFreeImageBuffers(first_image)
						return
					end
					if dismissed_lo == true then
						clearAndFreeImageBuffers(first_image)
						return
					end
					bb = takeImageBb(first_image, want_hi)
				end
				if not bb then
					return
				end
				if my_gen ~= plugin._wiki_image_gen or plugin.wiki_popup ~= popup then
					freeBb(bb)
					return
				end
				local card_ratio = (type(plugin.getWikipediaCardHeightRatio) == "function" and plugin:getWikipediaCardHeightRatio())
					or (type(plugin.getCardHeightRatio) == "function" and plugin:getCardHeightRatio())
					or C.PANEL_MAX_HEIGHT_RATIO
				local max_card_h = math.max(1, math.floor(Screen:getHeight() * card_ratio))
				local layout = Styles.getPopupStyleLayout(payload.style_id)
				local border_thickness = (type(plugin.getPopupBorderThickness) == "function" and plugin:getPopupBorderThickness())
					or C.POPUP_BORDER_THICKNESS_DEFAULT
				local frame_bordersize = layout.top_border_only and 0 or border_thickness
				local card_width = Screen:getWidth() - 2 * layout.card_outer_side_margin
				local inner_card_width = math.max(1, card_width - 2 * frame_bordersize)
				local max_thumb_w = math.max(1, inner_card_width - layout.content_padding_left - layout.content_padding_right)
				local thumb_widget = CardRenderer.buildThumbnailWidget(
					bb, max_thumb_w, max_card_h, image_size
				)
				if not thumb_widget then
					freeBb(bb)
					return
				end
				local old_popup = plugin.wiki_popup
				local new_popup = buildPopup(thumb_widget, bb)
				plugin.wiki_popup = new_popup
				pcall(function()
					UIManager:close(old_popup)
				end)
				if old_popup and type(old_popup.free) == "function" then
					pcall(old_popup.free, old_popup)
				elseif old_popup and type(old_popup.freeThumbnail) == "function" then
					old_popup:freeThumbnail()
				end
				UIManager:show(new_popup)
				if type(UIManager.setDirty) == "function" then
					UIManager:setDirty(new_popup, "ui")
				end
			end
			-- Wrap in Trapper:wrap so Wikipedia's Trapper:dismissableRunInSubprocess
			-- runs in a coroutine/subprocess instead of blocking the UI thread.
			local function scheduledLoad()
				local ok_trapper, Trapper = pcall(require, "ui/trapper")
				if ok_trapper and Trapper and type(Trapper.wrap) == "function" then
					Trapper:wrap(loadThumb)
				else
					loadThumb()
				end
			end
			plugin._wiki_image_task = scheduledLoad
			UIManager:scheduleIn(0.01, scheduledLoad)
		end
		return true
	end

	return showResult(1)
end

function FloatingDictionary:patchWikipedia()
	local wiki = self.ui and self.ui.wikipedia
	if not wiki then
		logger.warn("FloatingDictionary: ReaderWikipedia not available.")
		return
	end
	if wiki._floatingdictionary_wiki_patched then
		return
	end
	if type(wiki.showDict) ~= "function" then
		return
	end

	self.original_wiki_showDict = wiki.showDict
	self.patched_wikipedia = wiki
	local plugin = self

	wiki.showDict = function(wiki_self, word, results, boxes, link, dict_close_callback)
		if not plugin:isFloatingWikipediaEnabled() then
			return plugin.original_wiki_showDict(wiki_self, word, results, boxes, link, dict_close_callback)
		end
		if type(results) ~= "table" or not results[1] then
			return plugin.original_wiki_showDict(wiki_self, word, results, boxes, link, dict_close_callback)
		end
		if results[1].is_wiki_fullpage then
			-- ReaderWikipedia sets rtl_lang (a boolean) only on real articles; the
			-- "not found"/"request failed" dummy results keep the native window.
			if type(plugin.showWikiFullpage) == "function" and plugin:isWikipediaFullpageEnabled()
				and results[1].rtl_lang ~= nil then
				if type(wiki_self.lookup_progress_msg) == "table" then
					wiki_self.lookup_progress_msg.no_refresh_on_close = true
				end
				if wiki_self.dismissLookupInfo then
					pcall(function()
						wiki_self:dismissLookupInfo()
					end)
				end
				return plugin:showWikiFullpage(wiki_self, word, results, boxes, dict_close_callback)
			end
			return plugin.original_wiki_showDict(wiki_self, word, results, boxes, link, dict_close_callback)
		end
		if wiki_self.dismissLookupInfo then
			pcall(function()
				wiki_self:dismissLookupInfo()
			end)
		end
		return plugin:showFloatingWikipedia(wiki_self, word, results, boxes, dict_close_callback)
	end

	wiki._floatingdictionary_wiki_patched = true
end

function FloatingDictionary:unpatchWikipedia()
	if self.patched_wikipedia and self.original_wiki_showDict and self.patched_wikipedia._floatingdictionary_wiki_patched then
		self.patched_wikipedia.showDict = self.original_wiki_showDict
		self.patched_wikipedia._floatingdictionary_wiki_patched = nil
	end
	self.original_wiki_showDict = nil
	self.patched_wikipedia = nil
end

function FloatingDictionary:genWikipediaMenu()
	return {
		{
			text_func = function() return _("Floating Wikipedia") end,
			help_text = _("Show Wikipedia summaries in the floating card. Turn off to use KOReader's default Wikipedia window. Full articles always open natively."),
			separator = true,
			checked_func = function()
				return self:isFloatingWikipediaEnabled()
			end,
			callback = function()
				self:setFloatingWikipediaEnabled(not self:isFloatingWikipediaEnabled())
			end,
		},
		{
			text_func = function() return _("Show Full button") end,
			help_text = _("Show the Full button on Wikipedia cards to open the full native article."),
			checked_func = function()
				return self:isWikipediaShowFullButtonEnabled()
			end,
			callback = function()
				self:setWikipediaShowFullButtonEnabled(not self:isWikipediaShowFullButtonEnabled())
			end,
		},
		{
			text_func = function() return _("Show images") end,
			help_text = _("Show the article's first thumbnail image in floating Wikipedia cards."),
			keep_menu_open = true,
			checked_func = function()
				return self:isWikipediaShowImagesEnabled()
			end,
			callback = function(touchmenu_instance)
				self:setWikipediaShowImagesEnabled(not self:isWikipediaShowImagesEnabled())
				if touchmenu_instance and touchmenu_instance.updateItems then
					touchmenu_instance:updateItems()
				end
			end,
		},
		{
			text_func = function()
				return T(_("Image size: %1"), wikipediaImageSizeLabel(self:getWikipediaImageSize()))
			end,
			enabled_func = function()
				return self:isWikipediaShowImagesEnabled()
			end,
			sub_item_table = {
				{
					text_func = function() return _("Small") end,
					radio = true,
					checked_func = function()
						return self:getWikipediaImageSize() == C.WIKIPEDIA_IMAGE_SIZE_SMALL
					end,
					callback = function()
						self:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_SMALL)
					end,
				},
				{
					text_func = function() return _("Medium") end,
					radio = true,
					checked_func = function()
						return self:getWikipediaImageSize() == C.WIKIPEDIA_IMAGE_SIZE_MEDIUM
					end,
					callback = function()
						self:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_MEDIUM)
					end,
				},
				{
					text_func = function() return _("Large") end,
					radio = true,
					checked_func = function()
						return self:getWikipediaImageSize() == C.WIKIPEDIA_IMAGE_SIZE_LARGE
					end,
					callback = function()
						self:setWikipediaImageSize(C.WIKIPEDIA_IMAGE_SIZE_LARGE)
					end,
				},
			},
			separator = true,
		},
		{
			text_func = function()
				local is_fixed = type(self.isCardHeightFixed) == "function" and self:isCardHeightFixed()
				local override = self:getWikipediaCardHeightOverride()
				if override then
					local pct = math.floor(override * 100 + 0.5)
					if is_fixed then
						return T(_("Card height: %1 % of screen"), pct)
					end
					return T(_("Max card height: %1 % (auto-fit)"), pct)
				end
				if is_fixed then
					return _("Card height: Same as Dictionary")
				end
				return _("Max card height: Same as Dictionary")
			end,
			help_text = _("Set a separate height limit for Wikipedia cards (useful for articles with images) instead of using the Dictionary card height."),
			sub_item_table_func = function()
				return {
					{
						text_func = function() return _("Same as Dictionary") end,
						radio = true,
						checked_func = function()
							return self:getWikipediaCardHeightOverride() == nil
						end,
						callback = function()
							self:setWikipediaCardHeightRatio(nil)
						end,
					},
					{
						text_func = function()
							local override = self:getWikipediaCardHeightOverride()
							if override then
								return T(_("Custom (%1 %)…"), math.floor(override * 100 + 0.5))
							end
							return _("Custom…")
						end,
						radio = true,
						keep_menu_open = true,
						checked_func = function()
							return self:getWikipediaCardHeightOverride() ~= nil
						end,
						callback = function(touchmenu_instance)
							self:showWikipediaCardHeightDialog(touchmenu_instance)
						end,
					},
				}
			end,
		},
		{
			text_func = function() return _("Full-screen articles") end,
			help_text = _("Open full Wikipedia articles in FloatDict's full-screen view. Turn off to use KOReader's native article window."),
			keep_menu_open = true,
			checked_func = function()
				return self:isWikipediaFullpageEnabled()
			end,
			callback = function(touchmenu_instance)
				self:setWikipediaFullpageEnabled(not self:isWikipediaFullpageEnabled())
				if touchmenu_instance and touchmenu_instance.updateItems then
					touchmenu_instance:updateItems()
				end
			end,
		},
		{
			text_func = function()
				local active = self:getWikipediaFullpageStyle()
				for _idx, style in ipairs(Styles.POPUP_STYLES) do
					if style.id == active then
						return T(_("Full-screen style: %1"), style.text)
					end
				end
				return _("Full-screen style")
			end,
			help_text = _("Choose the layout style for full-screen Wikipedia articles, independent from the dictionary popup style."),
			enabled_func = function()
				return self:isWikipediaFullpageEnabled()
			end,
			sub_item_table_func = function()
				local items = {}
				for _idx, style in ipairs(Styles.POPUP_STYLES) do
					local sid = style.id
					table.insert(items, {
						text = style.text,
						radio = true,
						checked_func = function()
							return self:getWikipediaFullpageStyle() == sid
						end,
						callback = function(touchmenu_instance)
							self:setWikipediaFullpageStyle(sid)
							local stack = touchmenu_instance and touchmenu_instance.item_table_stack
							if type(stack) == "table" and #stack > 0 then
								local parent = stack[#stack]
								local updated = self:genWikipediaMenu()
								updated.title = parent and parent.title or _("Wikipedia")
								stack[#stack] = updated
							end
						end,
					})
				end
				return items
			end,
		},
		{
			text_func = function()
				if self:getWikipediaFullpageStyle() == C.POPUP_STYLE_KINDLE then
					return T(_("Full-screen corners: %1 (%2)"), _("Square"), _("Kindle"))
				end
				local mode = self:getWikipediaFullpageCorners()
				local label = mode == C.POPUP_CORNERS_ROUNDED and _("Rounded") or _("Square")
				return T(_("Full-screen corners: %1"), label)
			end,
			help_text = _("Choose square (default) or rounded corners for full-screen Wikipedia articles. Rounded corners do not apply to Kindle style."),
			enabled_func = function()
				return self:isWikipediaFullpageEnabled()
					and self:getWikipediaFullpageStyle() ~= C.POPUP_STYLE_KINDLE
			end,
			sub_item_table = {
				{
					text_func = function() return _("Square") end,
					radio = true,
					checked_func = function()
						return self:getWikipediaFullpageCorners() == C.POPUP_CORNERS_SQUARE
					end,
					callback = function()
						self:setWikipediaFullpageCorners(C.POPUP_CORNERS_SQUARE)
					end,
				},
				{
					text_func = function() return _("Rounded") end,
					radio = true,
					checked_func = function()
						return self:getWikipediaFullpageCorners() == C.POPUP_CORNERS_ROUNDED
					end,
					callback = function()
						self:setWikipediaFullpageCorners(C.POPUP_CORNERS_ROUNDED)
					end,
				},
			},
		},
		{
			text_func = function() return _("Full-screen bar buttons") end,
			help_text = _("Choose which buttons appear in full-screen Wikipedia articles, their order, and their icons."),
			enabled_func = function()
				return self:isWikipediaFullpageEnabled()
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self._ext_actions = nil
				self:showWikiFullpageButtonBarEditor(touchmenu_instance)
			end,
		},
		{
			text_func = function() return _("Full-screen breadcrumbs") end,
			enabled_func = function()
				return self:isWikipediaFullpageEnabled()
			end,
			keep_menu_open = true,
			checked_func = function()
				return self:isWikipediaFullpageBreadcrumbsEnabled()
			end,
			callback = function(touchmenu_instance)
				self:setWikipediaFullpageBreadcrumbsEnabled(not self:isWikipediaFullpageBreadcrumbsEnabled())
				if touchmenu_instance and touchmenu_instance.updateItems then
					touchmenu_instance:updateItems()
				end
			end,
		},
	}
end

end

return M
