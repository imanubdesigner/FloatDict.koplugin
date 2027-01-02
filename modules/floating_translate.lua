local Device = require("device")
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
local CardRenderer = requireLocal("modules/card_renderer")
local Screen = Device.screen

local PLUGIN_DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*/)modules/[^/]+$") or ""

local RTL_LANGS = {
	he = true,
	iw = true,
	ar = true,
	fa = true,
	ur = true,
	yi = true,
	ps = true,
	sd = true,
	ckb = true,
	ug = true,
	dv = true,
}

local ENGINE_LABELS = {
	[C.TRANSLATE_ENGINE_GOOGLE] = "Google Translate",
	[C.TRANSLATE_ENGINE_DEEPL] = "DeepL",
	[C.TRANSLATE_ENGINE_GEMINI] = "Gemini",
}

local M = {}

local function baseLang(lang)
	if type(lang) ~= "string" then
		return ""
	end
	return lang:lower():match("^([^_-]+)") or ""
end

function M.isRtlText(text)
	if type(text) ~= "string" then
		return false
	end
	return text:find("[\214-\219][\128-\191]") ~= nil
end

function M.isRtlLang(lang)
	return RTL_LANGS[baseLang(lang)] == true
end

function M.loadApiKeysFromFile(plugin_dir)
	local dir = plugin_dir or PLUGIN_DIR
	if type(dir) ~= "string" or dir == "" then
		return {}
	end
	local sep = (dir:sub(-1) == "/" or dir:sub(-1) == "\\") and "" or "/"
	local ok, tbl = pcall(dofile, dir .. sep .. "apikeys.lua")
	if not ok or type(tbl) ~= "table" then
		return {}
	end
	local out = {}
	for _, key in ipairs({ "deepl", "gemini", "gemini_model" }) do
		if type(tbl[key]) == "string" then
			local trimmed = U.trim(tbl[key])
			if trimmed ~= "" then
				out[key] = trimmed
			end
		end
	end
	return out
end

local function httpPostJson(url, headers_in, payload_tbl)
	local ok_https, https = pcall(require, "ssl.https")
	local ok_ltn, ltn12 = pcall(require, "ltn12")
	local ok_json, json = pcall(require, "json")
	local ok_su, socketutil = pcall(require, "socketutil")
	if not (ok_https and ok_ltn and ok_json) then
		return nil, "HTTP/JSON modules unavailable"
	end

	local body = json.encode(payload_tbl)
	local headers = {
		["Content-Type"] = "application/json",
		["Content-Length"] = tostring(#body),
	}
	for k, v in pairs(headers_in or {}) do
		headers[k] = v
	end

	if ok_su and socketutil and socketutil.set_timeout then
		socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
	end

	local chunks = {}
	local res, code = https.request({
		url = url,
		method = "POST",
		headers = headers,
		source = ltn12.source.string(body),
		sink = ltn12.sink.table(chunks),
	})

	if ok_su and socketutil and socketutil.reset_timeout then
		socketutil:reset_timeout()
	end

	local raw = table.concat(chunks)
	local num_code = tonumber(code)
	if not res or num_code ~= 200 then
		local detail = ""
		if raw ~= "" then
			local ok_err, err_data = pcall(json.decode, raw)
			if ok_err and type(err_data) == "table" then
				local msg = (type(err_data.error) == "table" and err_data.error.message)
					or err_data.message
				if type(msg) == "string" and msg ~= "" then
					detail = ": " .. U.truncateUtf8(U.trim(msg), 120)
				end
			end
		end
		return nil, "HTTP " .. tostring(code) .. detail
	end

	local ok_dec, data = pcall(json.decode, raw)
	if not ok_dec or type(data) ~= "table" then
		return nil, "Invalid JSON response"
	end
	return data
end

local function stripHebrewNiqqud(text)
	return (text:gsub("\214[\145-\189]", ""):gsub("\214\191", ""):gsub("\215[\129\130\132\133\135]", ""))
end

function M.translateDeepL(text, target_lang, api_key, http_post)
	api_key = U.trim(api_key or "")
	if api_key == "" then
		return nil, "DeepL API key not set."
	end
	local is_free = api_key:sub(-3) == ":fx"
	local url = is_free and "https://api-free.deepl.com/v2/translate" or "https://api.deepl.com/v2/translate"
	local lang = U.trim(target_lang or "en"):upper()
	if lang == "IW" then
		lang = "HE"
	end

	local post = http_post or httpPostJson
	local data, err = post(url, {
		["Authorization"] = "DeepL-Auth-Key " .. api_key,
	}, {
		text = { text },
		target_lang = lang,
	})
	if not data then
		return nil, err
	end
	local translated = data.translations and data.translations[1] and data.translations[1].text
	if type(translated) ~= "string" or U.trim(translated) == "" then
		return nil, "Empty DeepL response"
	end
	return translated
end

function M.translateGemini(text, target_lang, api_key, model, http_post, lang_name)
	api_key = U.trim(api_key or "")
	if api_key == "" then
		return nil, "Gemini API key not set."
	end
	local active_model = U.trim(model or "")
	if active_model == "" then
		active_model = C.TRANSLATE_GEMINI_MODEL_DEFAULT
	end
	local target_code = baseLang(target_lang)
	if target_code == "" then
		target_code = "en"
	end
	local is_hebrew = (target_code == "he" or target_code == "iw")
	local target_label = U.trim(lang_name or "")
	if target_label == "" then
		target_label = is_hebrew and "Hebrew" or target_code
	end

	local url = "https://generativelanguage.googleapis.com/v1beta/models/" .. active_model .. ":generateContent"
	local sys_prompt = "You are a literary book translator into natural, fluent " .. target_label .. ". "
		.. "Output ONLY the translation. Never add notes, explanations, alternatives, or parentheses. "
	if is_hebrew then
		sys_prompt = sys_prompt .. "Never use Hebrew niqqud (vowel marks). "
	end
	sys_prompt = sys_prompt
		.. "If the excerpt is an incomplete fragment or cut off mid-sentence, translate ONLY the exact words given as a fragment — never guess or complete missing words and never ask for more text."

	local gen_config = { maxOutputTokens = 1024 }
	if active_model:match("^gemini%-3") then
		gen_config.thinkingConfig = { thinkingLevel = "minimal" }
	end

	local post = http_post or httpPostJson
	local data, err = post(url, {
		["x-goog-api-key"] = api_key,
	}, {
		systemInstruction = { parts = { { text = sys_prompt } } },
		contents = { { parts = { { text = text } } } },
		generationConfig = gen_config,
	})
	if not data then
		return nil, err
	end
	local cand = data.candidates and data.candidates[1]
	local parts = cand and cand.content and cand.content.parts
	local out = {}
	if type(parts) == "table" then
		for _, p in ipairs(parts) do
			if type(p) == "table" and type(p.text) == "string" and not p.thought then
				table.insert(out, p.text)
			end
		end
	end
	local translated = U.trim(table.concat(out, ""))
	if is_hebrew then
		translated = stripHebrewNiqqud(translated)
	end
	if translated == "" then
		return nil, "Empty Gemini response"
	end
	return translated
end

-- Runs the selected engine with automatic fallback:
--   gemini -> deepl (if key set) -> google
--   deepl  -> google
--   google -> google
-- Returns a plain serializable table safe across Trapper subprocess forks.
function M.translateWithFallback(opts)
	local text = U.trim(opts.text or "")
	if text == "" then
		return { err = "Empty text" }
	end
	local engine = opts.engine or C.TRANSLATE_ENGINE_GOOGLE
	local target_lang = opts.target_lang or "en"
	local keys = opts.keys or {}
	local post = opts.http_post
	local google_fn = opts.google_fn

	local function tryGoogle()
		if type(google_fn) ~= "function" then
			return nil, "Google Translate unavailable"
		end
		local ok, res, gerr = pcall(google_fn, text, target_lang, opts.source_lang)
		if ok and type(res) == "string" and U.trim(res) ~= "" then
			return res, nil
		end
		if not ok then
			return nil, tostring(res)
		end
		return nil, gerr and tostring(gerr) or "Empty Google Translate response"
	end

	local translated, err, label
	if engine == C.TRANSLATE_ENGINE_GEMINI then
		translated, err = M.translateGemini(text, target_lang, keys.gemini, opts.gemini_model, post, opts.target_lang_name)
		if translated and U.trim(translated) ~= "" then
			label = ENGINE_LABELS[C.TRANSLATE_ENGINE_GEMINI]
		else
			logger.warn("FloatingDictionary: Gemini translate failed, trying fallback:", err)
			local deepl_key = U.trim(keys.deepl or "")
			if deepl_key ~= "" then
				translated, err = M.translateDeepL(text, target_lang, deepl_key, post)
				if translated and U.trim(translated) ~= "" then
					label = "DeepL (Fallback)"
				else
					logger.warn("FloatingDictionary: DeepL fallback failed, trying Google:", err)
				end
			end
			if not translated or U.trim(translated) == "" then
				translated, err = tryGoogle()
				if translated and U.trim(translated) ~= "" then
					label = "Google Translate (Fallback)"
				end
			end
		end
	elseif engine == C.TRANSLATE_ENGINE_DEEPL then
		translated, err = M.translateDeepL(text, target_lang, keys.deepl, post)
		if translated and U.trim(translated) ~= "" then
			label = ENGINE_LABELS[C.TRANSLATE_ENGINE_DEEPL]
		else
			logger.warn("FloatingDictionary: DeepL translate failed, trying Google:", err)
			translated, err = tryGoogle()
			if translated and U.trim(translated) ~= "" then
				label = "Google Translate (Fallback)"
			end
		end
	else
		translated, err = tryGoogle()
		if translated and U.trim(translated) ~= "" then
			label = ENGINE_LABELS[C.TRANSLATE_ENGINE_GOOGLE]
		end
	end

	if translated and U.trim(translated) ~= "" then
		return {
			text = U.trim(translated),
			engine_label = label,
			target_lang = target_lang,
			source_lang = opts.source_lang,
		}
	end
	return { err = tostring(err or "Translation failed") }
end

local function closeHighlightDialog(plugin, ui_highlight)
	local hl = (type(ui_highlight) == "table" and ui_highlight) or (plugin.ui and plugin.ui.highlight)
	if hl and hl.highlight_dialog then
		local hl_dialog = hl.highlight_dialog
		hl.highlight_dialog = nil
		pcall(UIManager.close, UIManager, hl_dialog)
	end
end

local function snapshotWindowStack()
	local before = {}
	for _, entry in ipairs(UIManager._window_stack or {}) do
		if entry and entry.widget then
			before[entry.widget] = true
		end
	end
	return before
end

local function extractBoxesFromHighlight(plugin, ui_highlight)
	local hl = (type(ui_highlight) == "table" and ui_highlight) or (plugin.ui and plugin.ui.highlight)
	local sel = (hl and hl.selected_text)
		or (hl and hl.selected_text_backup)
		or (plugin.selection_snapshot and plugin.selection_snapshot.selected_text)
	if type(sel) == "table" then
		if type(sel.sboxes) == "table" then
			if sel.sboxes.y and sel.sboxes.h then
				return { sel.sboxes }
			end
			if #sel.sboxes > 0 then
				return sel.sboxes
			end
		end
		local doc = plugin.ui and plugin.ui.document
		if sel.pos0 and sel.pos1 and doc and type(doc.getScreenBoxesFromPositions) == "function" then
			local ok, sboxes = pcall(doc.getScreenBoxesFromPositions, doc, sel.pos0, sel.pos1)
			if ok and type(sboxes) == "table" and #sboxes > 0 then
				return sboxes
			end
		end
	end
	local hp = (hl and hl.hold_pos) or (plugin.selection_snapshot and plugin.selection_snapshot.hold_pos)
	if type(hp) == "table" and hp.y then
		local line_h = Screen:scaleBySize(28)
		return { { x = hp.x or 0, y = math.max(0, hp.y - line_h), w = 1, h = line_h * 2 } }
	end
	return nil
end

local function formatTranslateMeta(engine_label, source_lang, target_lang)
	local dst = baseLang(target_lang)
	local src = baseLang(source_lang)
	local lang_part = ""
	if dst ~= "" then
		if src ~= "" and src ~= "auto" then
			lang_part = src:upper() .. " \xE2\x86\x92 " .. dst:upper()
		else
			lang_part = dst:upper()
		end
	end
	if lang_part ~= "" then
		return (engine_label or "Translate") .. " \xC2\xB7 " .. lang_part
	end
	return engine_label or "Translate"
end

function M.attach(FloatingDictionary)

function FloatingDictionary:isFloatingTranslateEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_FLOATING_TRANSLATE_ENABLED)
end

function FloatingDictionary:setFloatingTranslateEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_FLOATING_TRANSLATE_ENABLED, enabled and true or false)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getTranslateEngine()
	local e = G_reader_settings:readSetting(C.SETTING_TRANSLATE_ENGINE)
	if e == C.TRANSLATE_ENGINE_DEEPL or e == C.TRANSLATE_ENGINE_GEMINI then
		return e
	end
	return C.TRANSLATE_ENGINE_DEFAULT
end

function FloatingDictionary:setTranslateEngine(engine)
	if engine ~= C.TRANSLATE_ENGINE_DEEPL and engine ~= C.TRANSLATE_ENGINE_GEMINI then
		engine = C.TRANSLATE_ENGINE_GOOGLE
	end
	G_reader_settings:saveSetting(C.SETTING_TRANSLATE_ENGINE, engine)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:isTranslateShowHeaderEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_TRANSLATE_SHOW_HEADER)
end

function FloatingDictionary:setTranslateShowHeaderEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_TRANSLATE_SHOW_HEADER, enabled and true or false)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getTranslateApiKey(engine_name)
	local setting_key = (engine_name == C.TRANSLATE_ENGINE_DEEPL)
		and C.SETTING_TRANSLATE_DEEPL_KEY
		or C.SETTING_TRANSLATE_GEMINI_KEY
	local saved = G_reader_settings:readSetting(setting_key)
	if type(saved) == "string" and U.trim(saved) ~= "" then
		return U.trim(saved), "settings"
	end
	local file_keys = M.loadApiKeysFromFile(PLUGIN_DIR)
	if file_keys[engine_name] then
		return file_keys[engine_name], "apikeys.lua"
	end
	return nil, nil
end

function FloatingDictionary:setTranslateApiKey(engine_name, value)
	local setting_key = (engine_name == C.TRANSLATE_ENGINE_DEEPL)
		and C.SETTING_TRANSLATE_DEEPL_KEY
		or C.SETTING_TRANSLATE_GEMINI_KEY
	local trimmed = U.trim(value or "")
	if trimmed ~= "" then
		G_reader_settings:saveSetting(setting_key, trimmed)
	else
		G_reader_settings:delSetting(setting_key)
	end
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:getTranslateGeminiModel()
	local saved = G_reader_settings:readSetting(C.SETTING_TRANSLATE_GEMINI_MODEL)
	if type(saved) == "string" and U.trim(saved) ~= "" then
		return U.trim(saved), "settings"
	end
	local file_keys = M.loadApiKeysFromFile(PLUGIN_DIR)
	if file_keys.gemini_model then
		return file_keys.gemini_model, "apikeys.lua"
	end
	return C.TRANSLATE_GEMINI_MODEL_DEFAULT, "default"
end

function FloatingDictionary:setTranslateGeminiModel(value)
	local trimmed = U.trim(value or "")
	if trimmed ~= "" then
		G_reader_settings:saveSetting(C.SETTING_TRANSLATE_GEMINI_MODEL, trimmed)
	else
		G_reader_settings:delSetting(C.SETTING_TRANSLATE_GEMINI_MODEL)
	end
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:closeTranslatePopup()
	if self.translate_popup then
		local popup = self.translate_popup
		self.translate_popup = nil
		pcall(function()
			UIManager:close(popup)
		end)
		if type(popup.free) == "function" then
			pcall(popup.free, popup)
		end
	end
end

function FloatingDictionary:showFloatingTranslationCard(opts)
	self:closeTranslatePopup()
	if type(self.closeWikipediaPopup) == "function" then
		self:closeWikipediaPopup()
	end

	local source_text = U.trim(opts.source_text or "")
	local translated_text = U.trim(opts.translated_text or "")
	local boxes = opts.boxes
	local cascade_ctx = opts.cascade_ctx
	local bridge_close_callback = opts.bridge_close_callback
	local orig_ui_highlight = opts.ui_highlight
	local ui_highlight = (type(orig_ui_highlight) == "table" and orig_ui_highlight) or nil
	closeHighlightDialog(self, ui_highlight)
	local note_index = opts.note_index
	local orig_args = opts.orig_args
	local translator_self = opts.translator_self

	local closed_cb_called = false
	local function invokeBridgeClose()
		if not closed_cb_called then
			closed_cb_called = true
			if bridge_close_callback then
				pcall(bridge_close_callback)
			end
		end
	end

	local is_body_rtl = M.isRtlText(translated_text) or M.isRtlLang(opts.target_lang)
	local is_header_rtl = M.isRtlText(source_text)
	local show_header = self:isTranslateShowHeaderEnabled()
	local header_text = show_header and U.truncateHeaderText(source_text) or nil
	local meta_text = formatTranslateMeta(opts.engine_label, opts.source_lang, opts.target_lang)

	local payload = CardRenderer.buildStyledPayload(self, {
		header_text = header_text,
		meta_text = meta_text,
		body_html = U.plainTextToHtml(translated_text),
		is_rtl = is_body_rtl,
		is_header_rtl = is_header_rtl,
	})

	local plugin = self
	local can_highlight = CardRenderer.hasSelectionPositions(self, ui_highlight)
	local dict_self = plugin.ui and plugin.ui.dictionary

	local function seedSelection()
		local hl = ui_highlight or (plugin.ui and plugin.ui.highlight)
		if type(plugin.seedSelectionSnapshot) == "function" then
			plugin:seedSelectionSnapshot(hl)
		elseif not plugin.selection_snapshot and hl and hl.selected_text_backup then
			plugin.selection_snapshot = {
				highlight = hl,
				selected_text = U.copyTable(hl.selected_text_backup),
				hold_pos = U.copyTable(hl.hold_pos),
				is_word_selection = false,
			}
		end
	end

	local function openDictPivot()
		plugin:closeTranslatePopup()
		if cascade_ctx and type(plugin.restoreCascadeContext) == "function" then
			if plugin:restoreCascadeContext(cascade_ctx, false) then
				closed_cb_called = true
				return true
			end
		end
		invokeBridgeClose()
		return plugin:lookupSelectedWord(dict_self, source_text)
	end

	local function openWikiPivot()
		plugin._pending_bridge_ctx = {
			boxes = boxes,
			cascade_ctx = cascade_ctx,
			close_callback = bridge_close_callback,
		}
		closed_cb_called = true
		plugin:closeTranslatePopup()
		return plugin:lookupWikipedia(nil, source_text, nil)
	end

	local function runSave()
		return plugin:addSelectionToWordReview(source_text, translated_text)
	end

	local function runCopy()
		if type(plugin.copyTextToClipboard) == "function" then
			return plugin:copyTextToClipboard(translated_text, _("Translation copied to clipboard."))
		end
		if Device.input and Device.input.setClipboardText then
			Device.input.setClipboardText(translated_text)
		end
		return plugin:notify(_("Translation copied to clipboard."))
	end

	local function runHighlight()
		plugin:closeTranslatePopup()
		seedSelection()
		return plugin:highlightSelection(nil, nil)
	end

	local function runAddNote()
		plugin:closeTranslatePopup()
		seedSelection()
		return plugin:addNoteForSelection(nil, nil)
	end

	local function runSearchBook()
		plugin:closeTranslatePopup()
		invokeBridgeClose()
		CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		return plugin:showSearchDialog(source_text)
	end

	local function runEditWord()
		return plugin:showEditWordDialog(dict_self, source_text)
	end

	local function runHistory()
		plugin:closeTranslatePopup()
		if not cascade_ctx then
			invokeBridgeClose()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		end
		return plugin:showLookupHistory(dict_self, cascade_ctx)
	end

	local function runOpenVocab()
		plugin:closeTranslatePopup()
		invokeBridgeClose()
		CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		return plugin:openVocabBuilder()
	end

	local function runSettings()
		plugin:closeTranslatePopup()
		invokeBridgeClose()
		CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		return plugin:onFloatDictOpenMenu()
	end

	local function openNativeDetails()
		local Translator = require("ui/translator")
		plugin:closeTranslatePopup()
		local orig_fn = Translator._floatingdictionary_orig_showTranslation
		if not orig_fn then
			invokeBridgeClose()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
			return true
		end
		local before = snapshotWindowStack()
		plugin._opening_native_translator = true
		local detailed_view = true
		if orig_args and orig_args.detailed_view ~= nil then
			detailed_view = orig_args.detailed_view
		end
		local ok, err = pcall(function()
			orig_fn(
				translator_self or Translator,
				orig_args and orig_args.text or source_text,
				detailed_view,
				orig_args and orig_args.source_lang,
				orig_args and orig_args.target_lang,
				orig_ui_highlight,
				note_index
			)
		end)
		plugin._opening_native_translator = false
		if not ok then
			logger.warn("FloatingDictionary: native translator fallback failed:", err)
			invokeBridgeClose()
			CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		elseif type(plugin.armExternalHighlightCleanup) == "function" then
			plugin:armExternalHighlightCleanup(dict_self, before, {
				keep_highlight_on_open = true,
				ui_highlight = ui_highlight,
				on_finish = invokeBridgeClose,
			})
		end
		return true
	end

	local function closeSelf()
		if closed_cb_called then
			plugin:closeTranslatePopup()
			return true
		end
		plugin:closeTranslatePopup()
		invokeBridgeClose()
		CardRenderer.clearSession(plugin, dict_self, ui_highlight)
		return true
	end

	local kindle_style = (payload.style_id == C.POPUP_STYLE_KINDLE)
	local kindle_tabs = nil
	local kindle_pinned_close = nil
	local pin_close_right = type(self.isPinCloseRightEnabled) ~= "function" or self:isPinCloseRightEnabled()
	local actions = {}

	local visible_ids = CardRenderer.getCardVisibleActionIds(self, C.TRANSLATE_ALLOWED_ACTIONS, C.TRANSLATE_DEFAULT_BUTTONS, "translate")

	local ext_specs
	local function getExternalCandidate(action_id)
		if type(action_id) ~= "string" or action_id:sub(1, 4) ~= "ext:" then
			return nil
		end
		if not ext_specs then
			if type(plugin.discoverContextExternalButtons) == "function" then
				ext_specs = plugin:discoverContextExternalButtons("translate", {
					word = source_text,
					definition = translated_text,
					dictionary = opts.engine_label or _("Translate"),
					lang = opts.target_lang or opts.source_lang,
					source_lang = opts.source_lang,
					target_lang = opts.target_lang,
					dict_self = dict_self,
					boxes = boxes,
					ui_highlight = ui_highlight,
					popup = plugin.translate_popup,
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
					plugin:closeTranslatePopup()
				end,
				notify_on_error = true,
				keep_card_on_error = true,
			})
		end
		return true
	end

	local has_clipboard = type(plugin.hasClipboard) ~= "function" or plugin:hasClipboard()
	local spec_by_id = {
		[C.ACTION_SEARCH_DICT] = { label = _("Dict"), callback = openDictPivot },
		[C.ACTION_WIKIPEDIA] = { label = _("Wiki"), needs_network = true, callback = openWikiPivot },
		[C.ACTION_VOCABULARY] = { label = _("Save"), keep_open = true, callback = runSave },
		[C.ACTION_HIGHLIGHT] = can_highlight and { label = _("Highlight"), callback = runHighlight } or nil,
		[C.SMALL_MENU_ACTION_ADD_NOTE] = can_highlight and { label = _("Note"), callback = runAddNote } or nil,
		[C.ACTION_SEARCH_BOOK] = { label = _("Search"), callback = runSearchBook },
		[C.ACTION_EDIT_WORD] = { label = _("Edit"), keep_open = true, callback = runEditWord },
		[C.ACTION_LOOKUP_HISTORY] = { label = _("History"), callback = runHistory },
		[C.ACTION_OPEN_VOCAB] = { label = _("Vocab"), callback = runOpenVocab },
		[C.ACTION_SETTINGS] = { label = _("Settings"), callback = runSettings },
		[C.ACTION_TRANSLATE_COPY] = { label = _("Copy"), keep_open = true, disabled = (not has_clipboard) or nil, callback = runCopy },
		[C.ACTION_TRANSLATE_DETAILS] = { label = _("Details"), callback = openNativeDetails },
	}

	if kindle_style and not payload.minimal then
		local kindle_tab_icons = self:isKindleTabIconsEnabled()
		local function tabIcon(action_id)
			if not kindle_tab_icons then
				return nil, nil
			end
			local spec = CardRenderer.getActionSpec(self, action_id, nil)
			return spec and spec.icon_file or nil, spec and spec.icon or nil
		end

		kindle_tabs = {
			{ label = _("Translate"), active = true },
		}
		local has_close_tab = false
		for _idx, action_id in ipairs(visible_ids) do
			if action_id == C.ACTION_CLOSE_POPUP then
				has_close_tab = true
				if not pin_close_right then
					table.insert(kindle_tabs, { id = C.ACTION_CLOSE_POPUP, label = _("Close"), callback = closeSelf })
				end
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
			kindle_pinned_close = CardRenderer.makeKindlePinnedClose(self, _("Close"), closeSelf)
		end
	elseif not payload.minimal then
		for _idx, action_id in ipairs(visible_ids) do
			if action_id == C.ACTION_CLOSE_POPUP then
				table.insert(actions, CardRenderer.makeCloseAction(self, closeSelf))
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
					local spec = CardRenderer.getActionSpec(self, action_id, def.label)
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

	local popup = CardRenderer.createPopup(self, payload, {
		dialog = (self.ui and self.ui.dialog) or (dict_self and dict_self.dialog) or self.ui,
		result_count = 1,
		anchor_top = U.shouldAnchorTop(boxes),
		boxes = boxes,
		kindle_tabs = kindle_tabs,
		kindle_pinned_close = kindle_pinned_close,
		actions = actions,
		lookup_word_callback = function(text)
			if not text or text == "" then
				return true
			end
			plugin:closeTranslatePopup()
			return plugin:lookupSelectedWord(plugin.ui and plugin.ui.dictionary, text)
		end,
		close_preview_callback = closeSelf,
	})

	self.translate_popup = popup
	UIManager:show(popup)
	return true
end

function FloatingDictionary:patchTranslator()
	local Translator = require("ui/translator")
	local NetworkMgr = require("ui/network/manager")
	local Trapper = require("ui/trapper")
	Translator._floatingdictionary_owner = self
	if Translator._floatingdictionary_orig_showTranslation then
		return
	end
	Translator._floatingdictionary_orig_showTranslation = Translator.showTranslation

	Translator.showTranslation = function(translator_self, text, detailed_view, source_lang, target_lang, ui_highlight, index)
		local plugin = Translator._floatingdictionary_owner
		if not plugin
			or not plugin:isFloatingTranslateEnabled()
			or detailed_view == false
			or plugin._opening_native_translator then
			return Translator._floatingdictionary_orig_showTranslation(
				translator_self, text, detailed_view, source_lang, target_lang, ui_highlight, index
			)
		end

		local clean_text = U.trim(text)
		if clean_text == "" then
			return
		end

		local bridge = plugin._pending_bridge_ctx
		plugin._pending_bridge_ctx = nil
		local boxes = (bridge and bridge.boxes) or extractBoxesFromHighlight(plugin, ui_highlight)
		local cascade_ctx = bridge and bridge.cascade_ctx or nil
		local bridge_close_callback = bridge and bridge.close_callback or nil
		local abort_cleaned = false

		local function cleanupOnAbort()
			if abort_cleaned then
				return
			end
			abort_cleaned = true
			closeHighlightDialog(plugin, ui_highlight)
			if bridge_close_callback then
				pcall(bridge_close_callback)
			end
			CardRenderer.clearSession(plugin, plugin.ui and plugin.ui.dictionary, ui_highlight)
		end

		local function runOnline()
			local before_wifi = snapshotWindowStack()
			local rerun_started = false
			if NetworkMgr:willRerunWhenOnline(function()
				rerun_started = true
				if bridge then
					plugin._pending_bridge_ctx = bridge
				end
				Translator.showTranslation(translator_self, text, detailed_view, source_lang, target_lang, ui_highlight, index)
			end) then
				if type(plugin.armExternalHighlightCleanup) == "function" then
					plugin:armExternalHighlightCleanup(plugin.ui and plugin.ui.dictionary, before_wifi, {
						keep_highlight_on_open = true,
						ui_highlight = ui_highlight,
						skip_if = function()
							return rerun_started
						end,
						on_finish = function()
							closeHighlightDialog(plugin, ui_highlight)
							if bridge_close_callback then
								pcall(bridge_close_callback)
							end
						end,
					})
				end
				return
			end

			local resolved_target = target_lang
			if (not resolved_target or resolved_target == "") and type(translator_self.getTargetLanguage) == "function" then
				resolved_target = translator_self:getTargetLanguage()
			end
			if not resolved_target or resolved_target == "" then
				resolved_target = "en"
			end
			local resolved_source = source_lang
			if (not resolved_source or resolved_source == "") and type(translator_self.getSourceLanguage) == "function" then
				resolved_source = translator_self:getSourceLanguage()
			end
			local target_lang_name = nil
			if type(translator_self.getLanguageName) == "function" then
				local name, supported = translator_self:getLanguageName(resolved_target)
				if supported and type(name) == "string" then
					target_lang_name = name
				end
			end

			local engine = plugin:getTranslateEngine()
			local deepl_key = plugin:getTranslateApiKey(C.TRANSLATE_ENGINE_DEEPL)
			local gemini_key = plugin:getTranslateApiKey(C.TRANSLATE_ENGINE_GEMINI)
			local gemini_model = plugin:getTranslateGeminiModel()

			Trapper:wrap(function()
				local completed, result = Trapper:dismissableRunInSubprocess(function()
					return M.translateWithFallback({
						text = clean_text,
						target_lang = resolved_target,
						target_lang_name = target_lang_name,
						source_lang = resolved_source,
						engine = engine,
						gemini_model = gemini_model,
						keys = {
							deepl = deepl_key,
							gemini = gemini_key,
						},
						google_fn = function(q, dst, src)
							return translator_self:translate(q, dst, src)
						end,
					})
				end, _("Querying translation service…"))

				if Translator._floatingdictionary_owner ~= plugin or plugin._suspended then
					return
				end
				if not completed then
					cleanupOnAbort()
					plugin:notify(_("Translation interrupted."))
					return
				end
				if type(result) == "table" and type(result.text) == "string" and U.trim(result.text) ~= "" then
					plugin:showFloatingTranslationCard({
						source_text = clean_text,
						translated_text = result.text,
						engine_label = result.engine_label,
						source_lang = result.source_lang,
						target_lang = result.target_lang,
						boxes = boxes,
						cascade_ctx = cascade_ctx,
						bridge_close_callback = bridge_close_callback,
						ui_highlight = ui_highlight,
						note_index = index,
						translator_self = translator_self,
						orig_args = {
							text = text,
							detailed_view = detailed_view,
							source_lang = source_lang,
							target_lang = target_lang,
						},
					})
				else
					local err = type(result) == "table" and result.err or ""
					logger.warn("FloatingDictionary: translation failed:", err)
					cleanupOnAbort()
					plugin:notify(T(_("Translation failed: %1"), tostring(err)))
				end
			end)
		end

		runOnline()
	end
end

function FloatingDictionary:unpatchTranslator()
	local Translator = package.loaded["ui/translator"]
	if Translator and Translator._floatingdictionary_owner == self then
		Translator._floatingdictionary_owner = nil
	end
end

local function showKeyDialog(plugin, touchmenu_instance, engine_name, title, hint)
	local InputDialog = require("ui/widget/inputdialog")
	local current_key = plugin:getTranslateApiKey(engine_name)
	local dlg
	dlg = InputDialog:new({
		title = title,
		description = _("Enter API key here, or place it in apikeys.lua inside the plugin folder."),
		input = current_key or "",
		input_hint = hint or "",
		buttons = { {
			{
				text = _("Cancel"),
				id = "close",
				callback = function()
					UIManager:close(dlg)
				end,
			},
			{
				text = _("Save"),
				is_enter_default = true,
				callback = function()
					plugin:setTranslateApiKey(engine_name, dlg:getInputText())
					UIManager:close(dlg)
					if touchmenu_instance and touchmenu_instance.updateItems then
						touchmenu_instance:updateItems()
					end
				end,
			},
		} },
	})
	UIManager:show(dlg)
	if dlg.onShowKeyboard then
		dlg:onShowKeyboard()
	end
end

local function showGeminiModelDialog(plugin, touchmenu_instance)
	local InputDialog = require("ui/widget/inputdialog")
	local saved = G_reader_settings:readSetting(C.SETTING_TRANSLATE_GEMINI_MODEL)
	local dlg
	dlg = InputDialog:new({
		title = _("Gemini model"),
		description = T(_("Leave empty to use apikeys.lua or the default (%1)."), C.TRANSLATE_GEMINI_MODEL_DEFAULT),
		input = type(saved) == "string" and saved or "",
		input_hint = C.TRANSLATE_GEMINI_MODEL_DEFAULT,
		buttons = { {
			{
				text = _("Cancel"),
				id = "close",
				callback = function()
					UIManager:close(dlg)
				end,
			},
			{
				text = _("Save"),
				is_enter_default = true,
				callback = function()
					plugin:setTranslateGeminiModel(dlg:getInputText())
					UIManager:close(dlg)
					if touchmenu_instance and touchmenu_instance.updateItems then
						touchmenu_instance:updateItems()
					end
				end,
			},
		} },
	})
	UIManager:show(dlg)
	if dlg.onShowKeyboard then
		dlg:onShowKeyboard()
	end
end

local function keyStatusLabel(source)
	if source == "settings" then
		return _("saved")
	elseif source == "apikeys.lua" then
		return "apikeys.lua"
	end
	return _("not set")
end

local function getTargetLanguageLabel()
	local ok_tr, Translator = pcall(require, "ui/translator")
	if ok_tr and Translator and type(Translator.getTargetLanguage) == "function" then
		local code = Translator:getTargetLanguage()
		if type(Translator.getLanguageName) == "function" then
			local name = Translator:getLanguageName(code, code)
			if type(name) == "string" and name ~= "" then
				return name
			end
		end
		return tostring(code or "en"):upper()
	end
	return "EN"
end

-- Reuses KOReader's Translator:genSettingsMenu() target-language submenu
-- (249 languages, radio checkmarks, saves translator_to_language) with zero
-- duplication of SUPPORTED_LANGUAGES.
local function buildTargetLanguageSubMenu()
	local ok_tr, Translator = pcall(require, "ui/translator")
	if not (ok_tr and Translator and type(Translator.genSettingsMenu) == "function") then
		return {}
	end
	local settings_menu = Translator:genSettingsMenu()
	local items = type(settings_menu) == "table" and settings_menu.sub_item_table or nil
	if type(items) ~= "table" then
		return {}
	end
	local target_entry = nil
	for i = #items, 1, -1 do
		if type(items[i]) == "table" and type(items[i].sub_item_table) == "table" then
			target_entry = items[i]
			break
		end
	end
	if not target_entry then
		return {}
	end
	local out = {}
	for _idx, lang_item in ipairs(target_entry.sub_item_table) do
		local orig_cb = lang_item.callback
		out[#out + 1] = {
			text_func = lang_item.text_func,
			checked_func = lang_item.checked_func,
			radio = lang_item.radio,
			callback = function(...)
				local res = orig_cb and orig_cb(...)
				if G_reader_settings and G_reader_settings.flush then
					G_reader_settings:flush()
				end
				return res
			end,
		}
	end
	return out
end

function FloatingDictionary:genTranslateMenu()
	return {
		{
			text_func = function() return _("Floating Translate") end,
			help_text = _("Show translations in the floating card. Turn off to use KOReader's default Translate window."),
			separator = true,
			checked_func = function()
				return self:isFloatingTranslateEnabled()
			end,
			callback = function()
				self:setFloatingTranslateEnabled(not self:isFloatingTranslateEnabled())
			end,
		},
		{
			text_func = function()
				return T(_("Engine: %1"), ENGINE_LABELS[self:getTranslateEngine()] or "Google Translate")
			end,
			help_text = _("Fallback chain: Gemini tries DeepL (if configured), then Google Translate. DeepL falls back to Google Translate."),
			sub_item_table_func = function()
				return {
					{
						text_func = function() return _("Google Translate (default)") end,
						radio = true,
						checked_func = function()
							return self:getTranslateEngine() == C.TRANSLATE_ENGINE_GOOGLE
						end,
						callback = function()
							self:setTranslateEngine(C.TRANSLATE_ENGINE_GOOGLE)
						end,
					},
					{
						text_func = function() return _("DeepL (API key)") end,
						radio = true,
						checked_func = function()
							return self:getTranslateEngine() == C.TRANSLATE_ENGINE_DEEPL
						end,
						callback = function()
							self:setTranslateEngine(C.TRANSLATE_ENGINE_DEEPL)
						end,
					},
					{
						text_func = function() return _("Gemini (API key)") end,
						radio = true,
						checked_func = function()
							return self:getTranslateEngine() == C.TRANSLATE_ENGINE_GEMINI
						end,
						callback = function()
							self:setTranslateEngine(C.TRANSLATE_ENGINE_GEMINI)
						end,
					},
				}
			end,
		},
		{
			text_func = function()
				return T(_("Target language: %1"), getTargetLanguageLabel())
			end,
			sub_item_table_func = buildTargetLanguageSubMenu,
		},
		{
			text_func = function()
				local src = select(2, self:getTranslateApiKey(C.TRANSLATE_ENGINE_DEEPL))
				return T(_("DeepL API key: %1"), keyStatusLabel(src))
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				showKeyDialog(self, touchmenu_instance, C.TRANSLATE_ENGINE_DEEPL, _("DeepL API key"), "xxxx:fx")
			end,
		},
		{
			text_func = function()
				local src = select(2, self:getTranslateApiKey(C.TRANSLATE_ENGINE_GEMINI))
				return T(_("Gemini API key: %1"), keyStatusLabel(src))
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				showKeyDialog(self, touchmenu_instance, C.TRANSLATE_ENGINE_GEMINI, _("Gemini API key"), "AIza...")
			end,
		},
		{
			text_func = function()
				local model = self:getTranslateGeminiModel()
				return T(_("Gemini model: %1"), model)
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				showGeminiModelDialog(self, touchmenu_instance)
			end,
		},
		{
			text_func = function() return _("Show original text header") end,
			checked_func = function()
				return self:isTranslateShowHeaderEnabled()
			end,
			callback = function()
				self:setTranslateShowHeaderEnabled(not self:isTranslateShowHeaderEnabled())
			end,
		},
	}
end

end

return M
