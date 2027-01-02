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

-- Buttons registered by other plugins (e.g. X-Ray) via the modern
-- ReaderDictionary:addToDictButtons API, keyed by spec.id. Shared at
-- module level (not per FloatingDictionary instance) because the patch in
-- patchDictionary() below is only ever installed once per app run, same
-- reasoning as fastdict_shared further down this file. Read by
-- discoverExternalButtons(), written by the addToDictButtons patch.
local modern_plugin_buttons_shared = {}

-- Declarative adapter registry for buttons harvested from other plugins.
-- Priority order matters: "xray" precedes AI/assistant adapters so buttons
-- like assistant_term_xray receive the X-Ray icon while still resolving their
-- source plugin from the originating .koplugin directory when available.
local EXTERNAL_ADAPTERS = {
	{
		id = "xray",
		plugin_name = "X-Ray",
		icon_basename = "X-Ray",
		short_label = "X-Ray",
		footer_label = "X-Ray",
		tokens = { "xray", "x_ray", "x-ray" },
	},
	{
		id = "koassistant",
		plugin_name = "KOAssistant",
		icon_basename = "AI",
		short_label = "AI",
		footer_label = "AI",
		keep_highlight_on_open = true,
		highlight_dialog_prefixes = { "koassistant_" },
		tokens = { "koassistant" },
	},
	{
		id = "aiassistant",
		plugin_name = "AI Assistant",
		icon_basename = "AI",
		short_label = "AI",
		footer_label = "AI",
		keep_highlight_on_open = true,
		tokens = { "aiassistant", "ai_assistant", "ai-assistant" },
	},
	{
		id = "dictionaryai",
		plugin_name = "AI Dictionary",
		icon_basename = "AI",
		short_label = "AI Dict",
		footer_label = "AI-D",
		keep_highlight_on_open = true,
		highlight_dialog_prefixes = { "aidictionary_" },
		tokens = { "aidictionary", "dictionaryai", "dictionary_ai", "dictionary-ai", "ai_dict", "ai_dictionary" },
	},
	{
		id = "assistant",
		plugin_name = "AI Assistant",
		icon_basename = "AI",
		short_label = "AI",
		footer_label = "AI",
		keep_highlight_on_open = true,
		tokens = { "assistant" },
	},
	{
		id = "ai_generic",
		icon_basename = "AI",
		short_label = "AI",
		footer_label = "AI",
		keep_highlight_on_open = true,
		match_patterns = {
			"^ai$",
			"^ai[%s_%-%p]",
			"[%s_%-%p]ai$",
			"[%s_%-%p]ai[%s_%-%p]",
			"openai",
			"chatgpt",
			"claude",
			"gemini",
			"ollama",
			"deepseek",
			"%(ai%)",
			"^llm$",
			"^llm[%s_%-%p]",
			"[%s_%-%p]llm$",
			"[%s_%-%p]llm[%s_%-%p]",
		},
	},
	{
		id = "anki",
		plugin_name = "Anki",
		icon_basename = "Anki",
		short_label = "Anki",
		footer_label = "Anki",
		tokens = { "anki", "ankiconnect" },
	},
	{
		id = "wordreference",
		plugin_name = "WordReference",
		icon_basename = "Translator",
		short_label = "WR",
		footer_label = "WR",
		tokens = { "wordreference" },
	},
	{
		id = "translator",
		icon_basename = "Translator",
		tokens = { "translator" },
	},
	{
		id = "vocab_save",
		plugin_name = "Vocabulary Builder",
		icon_basename = "Bookmark",
		tokens = { "save_with_meaning", "save with meaning" },
	},
	{
		id = "vocab_forgot",
		plugin_name = "Vocabulary Builder",
		icon_basename = "Forgot",
		tokens = { "forgot" },
	},
	{
		id = "vocab_got_it",
		plugin_name = "Vocabulary Builder",
		icon_basename = "Got It",
		tokens = { "got_it", "got it" },
	},
	{
		id = "vocab",
		plugin_name = "Vocabulary Builder",
		tokens = { "vocab" },
	},
}

local function adapterMatchesValue(adapter, value)
	if type(value) ~= "string" or value == "" then
		return false
	end
	if adapter.tokens then
		for _, tok in ipairs(adapter.tokens) do
			if value:find(tok, 1, true) then
				return true
			end
		end
	end
	if adapter.match_patterns then
		for _, pat in ipairs(adapter.match_patterns) do
			if value:find(pat) then
				return true
			end
		end
	end
	return false
end

local function matchAdapter(value)
	if type(value) ~= "string" or value == "" then
		return nil
	end
	local lower = value:lower()
	for _, adapter in ipairs(EXTERNAL_ADAPTERS) do
		if adapterMatchesValue(adapter, lower) then
			return adapter
		end
	end
	return nil
end

local function resolvePluginDir(spec)
	if type(spec) ~= "table" then
		return nil
	end
	if type(spec._plugin_dir) == "string" and spec._plugin_dir ~= "" then
		return spec._plugin_dir
	end
	if type(spec.callback) == "function" then
		local ok, info = pcall(debug.getinfo, spec.callback, "S")
		local src = ok and info and info.source or nil
		if type(src) == "string" then
			local dir_name = src:match("([^/\\]+)%.koplugin[/\\]")
			if dir_name and dir_name:lower() ~= "floatdict" then
				return dir_name
			end
		end
	end
	return nil
end

local function prettifyPluginId(raw)
	if type(raw) ~= "string" then
		return nil
	end
	local key = raw:lower():gsub("%.koplugin$", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if key == "" then
		return nil
	end
	local adapter = matchAdapter(key)
	if adapter and adapter.plugin_name then
		return adapter.plugin_name
	end
	local cleaned = key:gsub("[_%-%./]+", " "):gsub("%s+", " ")
	local titled = cleaned:gsub("(%a)([%w']*)", function(first, rest)
		return first:upper() .. rest
	end)
	return titled ~= "" and titled or nil
end

local function resolveIconAdapter(key, label, plugin_dir)
	local combined = (tostring(key or "") .. " " .. tostring(label or "")):lower()
	local adapter = matchAdapter(combined)
	if adapter and adapter.icon_basename then
		return adapter
	end
	local dir_adapter = matchAdapter(plugin_dir)
	if dir_adapter and dir_adapter.icon_basename then
		return dir_adapter
	end
	return adapter or dir_adapter
end

local function resolveExternalPluginName(spec, key, plugin_dir)
	if type(spec) == "table" and type(spec.source_plugin) == "string" and spec.source_plugin ~= "" then
		return spec.source_plugin
	end
	plugin_dir = plugin_dir or resolvePluginDir(spec)
	if plugin_dir then
		return prettifyPluginId(plugin_dir)
	end
	local adapter = matchAdapter(key)
	if adapter and adapter.plugin_name then
		return adapter.plugin_name
	end
	return nil
end

local function resolveExternalLabels(adapter, key, label)
	if not adapter then
		return label, nil
	end
	if adapter.icon_basename == "AI" then
		local combined = (tostring(key or "") .. " " .. tostring(label or "")):lower()
		local is_assistant = (adapter.id == "assistant" or adapter.id == "aiassistant")
		local is_dict_ai = (adapter.id == "dictionaryai")
		local is_koassistant = (adapter.id == "koassistant")
		local is_wiki = combined:find("wikipedia", 1, true) or combined:find("wiki", 1, true)
		local is_dict = combined:find("dictionary", 1, true) or combined:find("dict", 1, true)
			or combined:find("diccion", 1, true) or combined:find("dizion", 1, true)
		local is_trans = combined:find("translate", 1, true) or combined:find("traduc", 1, true)
			or combined:find("traduç", 1, true)
		local is_explain = combined:find("explain", 1, true) or combined:find("explic", 1, true)
			or combined:find("spieg", 1, true)
		local is_simplify = combined:find("simplify", 1, true) or combined:find("simplif", 1, true)
			or combined:find("semplif", 1, true)
		local is_def = combined:find("defin", 1, true)
		local is_chat = combined:find("chat", 1, true)
		local is_note = is_koassistant and (combined:find("note", 1, true) or combined:find("nota", 1, true))
		if is_assistant then
			if is_wiki then
				return "Wiki (AI)", "Ast-W"
			elseif is_dict then
				return "Dict (AI)", "Ast-D"
			elseif is_trans then
				return "Trans (AI)", "Ast-T"
			elseif is_explain then
				return "Explain (AI)", "Ast-E"
			elseif is_simplify then
				return "Simplify (AI)", "Ast-S"
			end
			return "AI", "Ast"
		elseif is_dict_ai then
			if is_explain then
				return "AI Explain", "AID-E"
			elseif is_simplify then
				return "AI Simplify", "AID-S"
			elseif is_dict then
				return "AI Dict", "AID-D"
			elseif is_wiki then
				return "AI Wiki", "AID-W"
			elseif is_trans then
				return "AI Trans", "AID-T"
			end
			return "AI Dict", "AID"
		end
		if is_wiki then
			return "AI Wiki", "AI-W"
		elseif is_note then
			return "AI Note", "AI-N"
		elseif is_explain then
			return "AI Explain", "AI-E"
		elseif is_simplify then
			return "AI Simplify", "AI-S"
		elseif is_dict then
			return "AI Dict", "AI-D"
		elseif is_def then
			return "AI Def", "AI-Def"
		elseif is_trans then
			return "AI Trans", "AI-T"
		elseif is_chat then
			return "AI Chat", "AI-C"
		end
	end
	return adapter.short_label or label, adapter.footer_label
end

local function resolveSemanticKoassistantIcon(combined)
	if combined:find("wikipedia", 1, true) or combined:find("wiki", 1, true) then
		return "Wikipedia"
	elseif combined:find("translate", 1, true) or combined:find("traduc", 1, true)
		or combined:find("traduç", 1, true) then
		return "Translator"
	elseif combined:find("note", 1, true) or combined:find("nota", 1, true) then
		return "Note"
	elseif combined:find("dictionary", 1, true) or combined:find("dict", 1, true)
		or combined:find("diccion", 1, true) or combined:find("dizion", 1, true) then
		return "Dictionary"
	elseif combined:find("defin", 1, true) then
		return "Details"
	elseif combined:find("search", 1, true) or combined:find("busca", 1, true)
		or combined:find("cerca", 1, true) then
		return "Search"
	end
	return "AI"
end

local function isHighlightDialogCandidate(idx, fn_button, seen_plugin_dirs)
	if type(idx) ~= "string" or type(fn_button) ~= "function" then
		return false, nil
	end
	local lower_idx = idx:lower()
	local stripped_idx = lower_idx:gsub("^%d+_", "")
	for _, adapter in ipairs(EXTERNAL_ADAPTERS) do
		if adapter.highlight_dialog_prefixes then
			for _, prefix in ipairs(adapter.highlight_dialog_prefixes) do
				if lower_idx:sub(1, #prefix) == prefix or stripped_idx:sub(1, #prefix) == prefix then
					return true, resolvePluginDir({ callback = fn_button })
				end
			end
		end
	end
	local plugin_dir = resolvePluginDir({ callback = fn_button })
	if plugin_dir and not (seen_plugin_dirs and seen_plugin_dirs[plugin_dir:lower()]) then
		local dir_adapter = matchAdapter(plugin_dir)
		if dir_adapter and dir_adapter.highlight_dialog_prefixes then
			return true, plugin_dir
		end
	end
	return false, nil
end

local function computeDictButtonsFingerprint(self)
	local native_specs = self.ui and self.ui.dictionary and self.ui.dictionary._dict_buttons
	local hl_buttons = self.ui and self.ui.highlight and self.ui.highlight._highlight_buttons
	local parts = {}
	if type(native_specs) == "table" then
		for id in pairs(native_specs) do
			parts[#parts + 1] = "n:" .. tostring(id)
		end
	end
	for id in pairs(modern_plugin_buttons_shared) do
		parts[#parts + 1] = "s:" .. tostring(id)
	end
	if type(hl_buttons) == "table" then
		for idx, fn_button in pairs(hl_buttons) do
			if isHighlightDialogCandidate(idx, fn_button) then
				parts[#parts + 1] = "h:" .. tostring(idx)
			end
		end
	end
	if #parts == 0 then
		return ""
	end
	table.sort(parts)
	return table.concat(parts, "\0")
end

local M = {}

M.EXTERNAL_ADAPTERS = EXTERNAL_ADAPTERS

function M.resolveAdapter(key, label, plugin_dir)
	return resolveIconAdapter(key, label, plugin_dir)
end

function M.getIconBasename(action_id, label, action)
	if type(action_id) ~= "string" or action_id:sub(1, 4) ~= "ext:" then
		return nil
	end
	local key = action_id:sub(5)
	local plugin_dir = action and action._plugin_dir or nil
	local adapter = resolveIconAdapter(key, label, plugin_dir)
	if not adapter then
		return nil
	end
	if adapter.id == "koassistant" then
		local combined = (tostring(key) .. " " .. tostring(label or "")):lower()
		return resolveSemanticKoassistantIcon(combined)
	end
	return adapter.icon_basename
end

function M.shouldKeepHighlightOnOpen(spec)
	if type(spec) ~= "table" then
		return false
	end
	if spec.keep_highlight_on_open then
		return true
	end
	local key = spec.id or (spec.text and ("text:" .. tostring(spec.text))) or ""
	local adapter = resolveIconAdapter(key, spec.menu_text or spec.text, resolvePluginDir(spec))
	local dir_adapter = matchAdapter(resolvePluginDir(spec))
	return (adapter and adapter.keep_highlight_on_open == true)
		or (dir_adapter and dir_adapter.keep_highlight_on_open == true)
		or false
end

function M.recordModernButton(spec)
	if spec and spec.id then
		modern_plugin_buttons_shared[spec.id] = spec
	end
end

function M.attach(FloatingDictionary)

-- Buttons registered by other plugins, exposed as dynamic footer actions so
-- they get the same order / show-hide / custom text / custom icon controls
-- as the built-in buttons. Discovered without a lookup context (no word), so
-- labels come from the spec's own text/text_func. Cached per instance; the
-- settings menus clear the cache when they open so newly installed plugins
-- are picked up.
function FloatingDictionary:getExternalActions()
	local fp = computeDictButtonsFingerprint(self)
	if self._ext_actions and self._ext_actions_fp == fp then
		return self._ext_actions
	end

	local list, by_id = {}, {}
	local ok, specs = pcall(function()
		return self:discoverExternalButtons(nil, nil, nil, 1, nil, nil, nil, true)
	end)
	if ok and type(specs) == "table" then
		for _, spec in ipairs(specs) do
			local key = self:getExternalButtonKey(spec)
			if key and not by_id["ext:" .. key] then
				local label = tostring(spec.menu_text or spec.text or key)
				local plugin_dir = resolvePluginDir(spec)
				local adapter = resolveIconAdapter(key, label, plugin_dir)
				local short_label, footer_label = resolveExternalLabels(adapter, key, label)
				local action = {
					id = "ext:" .. key,
					label = label,
					short_label = short_label,
					footer_label = footer_label,
					kind = "external_button",
					ext_key = key,
					_plugin_dir = plugin_dir,
					source_plugin = resolveExternalPluginName(spec, key, plugin_dir),
					keep_highlight_on_open = spec.keep_highlight_on_open == true
						or (adapter and adapter.keep_highlight_on_open == true)
						or false,
				}
				by_id[action.id] = action
				table.insert(list, action)
			end
		end
	end

	self._ext_actions_by_id = by_id
	-- Don't cache an empty result: plugins may still be registering.
	if #list > 0 then
		self._ext_actions = list
		self._ext_actions_fp = fp
	else
		self._ext_actions = nil
		self._ext_actions_fp = nil
	end
	return list
end

-- "Other plugins" submenu -----------------------------------------------------
-- Kept for backwards compatibility: external buttons now live directly inside
-- Buttons & Icons > Popup buttons in real bar order, using the same 2-level
-- per-button submenu (Shown / Icon / Text label / Move up / Move down).
function FloatingDictionary:genOtherPluginsMenu()
	local items = {
		{
			text = _("Show buttons from other plugins"),
			checked_func = function()
				return self:isShowExternalButtonsEnabled()
			end,
			callback = function()
				self:setShowExternalButtonsEnabled(not self:isShowExternalButtonsEnabled())
			end,
			separator = true,
		},
	}

	self:getExternalActions()
	local orderable = {}
	for _, action in ipairs(self:getOrderedActions()) do
		if type(action.id) == "string" and action.id:sub(1, 4) == "ext:" then
			table.insert(orderable, action)
		end
	end

	if #orderable == 0 then
		table.insert(items, {
			text = _("No other dictionary plugins detected."),
			enabled = false,
		})
		return items
	end

	local function rebuildSelf()
		return self:genOtherPluginsMenu()
	end

	for pos, action in ipairs(orderable) do
		local action_id = action.id
		table.insert(items, {
			text_func = function()
				local visibility = self:isActionVisible(action_id) and _("shown") or _("hidden")
				return T("%1. %2 (%3)", pos, action.label, visibility)
			end,
			sub_item_table_func = function()
				return self:genSingleButtonSubmenu(action_id, rebuildSelf, _("Other plugins"))
			end,
		})
	end

	return items
end

function FloatingDictionary:isShowExternalButtonsEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_SHOW_EXTERNAL_BUTTONS)
end

function FloatingDictionary:setShowExternalButtonsEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_SHOW_EXTERNAL_BUTTONS, enabled and true or false)
end

-- Per-button visibility for buttons harvested from other plugins. Explicit
-- user choice always wins (reading floatingdictionary_external_buttons_visibility,
-- with fallback to SETTING_VISIBLE_ACTIONS["ext:<key>"] for compatibility).
-- Newly discovered external buttons default to hidden (false) so enabling
-- "Show buttons from other plugins" lists them under Hidden without cluttering
-- the card bar automatically.
function FloatingDictionary:isAssistantButtonId(id)
	return type(id) == "string" and id:sub(1, 10) == "assistant_"
end

function FloatingDictionary:getExternalButtonKey(spec)
	if type(spec) ~= "table" then
		return nil
	end
	return spec.id or (spec.text and ("text:" .. tostring(spec.text))) or nil
end

function FloatingDictionary:isExternalButtonVisible(key)
	if not key then
		return false
	end
	local saved = G_reader_settings:readSetting("floatingdictionary_external_buttons_visibility")
	if type(saved) == "table" and type(saved[key]) == "boolean" then
		return saved[key]
	end
	local visible_saved = G_reader_settings:readSetting(C.SETTING_VISIBLE_ACTIONS)
	if type(visible_saved) == "table" and type(visible_saved["ext:" .. key]) == "boolean" then
		return visible_saved["ext:" .. key]
	end
	return false
end

function FloatingDictionary:setExternalButtonVisible(key, visible)
	local saved = G_reader_settings:readSetting("floatingdictionary_external_buttons_visibility")
	if type(saved) ~= "table" then
		saved = {}
	end
	saved[key] = visible and true or false
	G_reader_settings:saveSetting("floatingdictionary_external_buttons_visibility", saved)
end

-- Runs a button from another plugin, tapped (or held) in the dictionary card
-- or small menu. Executes the plugin's callback while the dictionary popup
-- and highlight are still live (so plugins like AI Assistant or Anki can
-- inspect the definition/sentence selection), then closes FloatDict's own
-- cards and clears the original highlight once any window opened by the
-- plugin closes (tracked generically on UIManager._window_stack).
function FloatingDictionary:runExternalButtonCallback(dict_self, candidate, is_hold, skip_anim, opts)
	opts = opts or {}
	if not candidate or candidate.disabled then
		if type(self.closeActionMenu) == "function" then
			self:closeActionMenu(true)
		end
		return true
	end
	local cb = (is_hold and candidate.hold_callback) or candidate.callback
	if type(cb) ~= "function" then
		if opts.notify_on_error and type(self.notify) == "function" then
			self:notify(_("Action not supported in this view."))
		end
		return true
	end

	if type(opts.before_callback) == "function" then
		pcall(opts.before_callback)
	end
	local active_hl = (dict_self and dict_self.highlight) or (self.ui and self.ui.highlight)
	if active_hl and not active_hl.selected_text
		and self.selection_snapshot
		and type(self.restoreSelection) == "function" then
		pcall(self.restoreSelection, self, dict_self)
	end

	-- Widgets already on screen: whatever appears after the callback and is
	-- not in this set belongs to the external plugin.
	local before = {}
	for _, entry in ipairs(UIManager._window_stack or {}) do
		if entry.widget then
			before[entry.widget] = true
		end
	end

	local ok, err = pcall(cb)
	if not ok then
		logger.warn("FloatingDictionary: external dict button failed:", err)
		if opts.notify_on_error and type(self.notify) == "function" then
			self:notify(_("Action not supported in this view."))
		end
		if opts.keep_card_on_error then
			return true
		end
	end

	-- Small menu and dictionary cards vanish after the callback has read any
	-- live popup/selection state, without touching newly opened plugin windows.
	if type(opts.close_card) == "function" then
		pcall(opts.close_card)
	end
	if type(self.closeAllCards) == "function" then
		self:closeAllCards(false, skip_anim)
	end

	self:armExternalHighlightCleanup(dict_self, before, {
		keep_highlight_on_open = M.shouldKeepHighlightOnOpen(candidate),
	})
	return true
end

-- Safe adapter for discovering external plugin buttons from non-dictionary
-- floating cards (Translate, Wikipedia). Shallow-copies any supplied result
-- table so callers' original data is never mutated, and traps discovery errors.
function FloatingDictionary:discoverContextExternalButtons(context_id, opts)
	if type(self.discoverExternalButtons) ~= "function" then
		return {}
	end
	opts = opts or {}
	local word = tostring(opts.word or "")
	local definition = tostring(opts.definition or "")
	local is_wiki = (context_id == "wikipedia" or context_id == "wikipedia_fullpage")
	local result
	if type(opts.result) == "table" then
		result = {}
		for k, v in pairs(opts.result) do
			result[k] = v
		end
		if opts.word ~= nil and opts.word ~= "" then
			result.word = word
		end
		if opts.definition ~= nil then
			result.definition = definition
		end
		if result.dict == nil then
			result.dict = opts.dictionary or (is_wiki and _("Wikipedia") or _("Translate"))
		end
		if result.lang == nil and opts.lang ~= nil then
			result.lang = opts.lang
		end
	else
		result = {
			word = word,
			definition = definition,
			dict = opts.dictionary or (is_wiki and _("Wikipedia") or _("Translate")),
			lang = opts.lang,
			is_html = opts.is_html == true,
			images = opts.images,
			ifo_lang = (opts.source_lang or opts.target_lang) and {
				lang_in = opts.source_lang,
				lang_out = opts.target_lang,
			} or nil,
		}
	end
	local results = opts.results or { result }
	local dict_self = opts.dict_self or (self.ui and self.ui.dictionary)
	local ok, specs = pcall(function()
		return self:discoverExternalButtons(
			dict_self,
			word,
			result,
			opts.result_index or 1,
			results,
			opts.boxes,
			opts.link,
			opts.include_hidden,
			{
				context = context_id,
				is_wiki = is_wiki,
				is_wiki_fullpage = false,
				popup = opts.popup,
				ui_highlight = opts.ui_highlight,
			}
		)
	end)
	if not ok or type(specs) ~= "table" then
		logger.warn("FloatingDictionary: context external button discovery failed:", context_id, specs)
		return {}
	end
	return specs
end

-- Clears the selection/highlight of the original word once the window the
-- external plugin opened is closed. If no new window shows up (the plugin
-- did something without one), clears it after a short wait instead.
function FloatingDictionary:armExternalHighlightCleanup(dict_self, before, opts)
	opts = opts or {}
	local max_attempts = opts.keep_highlight_on_open and 20 or 8
	local owner = self
	local function shouldSkip()
		return type(opts.skip_if) == "function" and opts.skip_if() == true
	end
	local function finish()
		if shouldSkip() then
			return
		end
		owner.selection_snapshot = nil
		if type(opts.on_finish) == "function" then
			pcall(opts.on_finish)
		end
		pcall(function()
			if type(owner.scheduleClearOriginalHighlight) == "function" then
				owner:scheduleClearOriginalHighlight(dict_self, opts.ui_highlight)
			else
				owner:clearOriginalHighlight(dict_self)
				owner:clearSelection()
			end
		end)
	end

	local attempts = 0
	local function poll()
		if shouldSkip() then
			return
		end
		attempts = attempts + 1
		local new_widgets = {}
		for _, entry in ipairs(UIManager._window_stack or {}) do
			local widget = entry.widget
			if widget and not before[widget] and not widget._floatingdictionary_watch then
				table.insert(new_widgets, widget)
			end
		end

		if #new_widgets > 0 then
			local pending = #new_widgets
			for _, widget in ipairs(new_widgets) do
				widget._floatingdictionary_watch = true
				local original_close = widget.onCloseWidget
				widget.onCloseWidget = function(w, ...)
					local result
					if original_close then
						result = original_close(w, ...)
					end
					pending = pending - 1
					if pending == 0 then
						-- Re-check shortly in case a temporary loading popup
						-- (e.g. WordReference or Assistant's Trapper message)
						-- was just replaced by the plugin's actual window.
						UIManager:scheduleIn(0.2, function()
							if shouldSkip() then
								return
							end
							local replacement_found = false
							for _, entry in ipairs(UIManager._window_stack or {}) do
								local next_w = entry.widget
								if next_w and not before[next_w] and not next_w._floatingdictionary_watch then
									replacement_found = true
									break
								end
							end
							if replacement_found then
								attempts = 0
								poll()
							else
								finish()
							end
						end)
					end
					return result
				end
			end
			return
		end

		if attempts < max_attempts then
			UIManager:scheduleIn(0.25, poll)
		else
			finish()
		end
	end
	UIManager:scheduleIn(0.2, poll)
end

-- Best-effort discovery of buttons that other installed plugins would add to
-- the *original* dictionary popup via KOReader's "DictButtonsReady" event
-- (the same core event plugins/vocabbuilder.koplugin and xray.koplugin use;
-- see frontend/ui/widget/dictquicklookup.lua, where the real DictQuickLookup
-- fires: self.ui:handleEvent(Event:new("DictButtonsReady", self, buttons))
-- with `self` being the fully-built popup widget itself).
--
-- Since we never construct the real popup, we fire this event ourselves with
-- a stand-in object that mirrors the *real* field set DictQuickLookup has at
-- that point in its lifecycle:
--   - word          : original lookup word (set by ReaderDictionary:showDict)
--   - lookupword    : headword of the *currently shown* result
--                      (real code: self.lookupword = self.results[index].word)
--   - dictionary    : name of the currently shown dictionary
--                      (real code: self.dictionary = self.results[index].dict)
--   - lang          : language of the currently shown result
--   - dict_index    : index of the currently shown result
--   - ui/highlight/dialog/results/word_boxes/selected_link/is_wiki
--                    : same fields ReaderDictionary:showDict passes into
--                      DictQuickLookup:new{...}
-- Any handler reaching for a field we still don't provide fails silently
-- (caught below) instead of crashing the reader.
-- include_hidden = true is used by the settings menu: returns every button
-- regardless of the show/hide choices (and ignores show_func), so each can be
-- toggled individually.
function FloatingDictionary:discoverExternalButtons(dict_self, word, result, result_index, results, boxes, link, include_hidden, context_opts)
	if not include_hidden and not self:isShowExternalButtonsEnabled() then
		return {}
	end

	if not (self.ui and self.ui.handleEvent) then
		return {}
	end

	result = result or {}
	local ctx_name = context_opts and context_opts.context or "dictionary"

	-- Harmless stand-in for the real ButtonTable widget. Covers third-party
	-- callbacks that poke at self.button_table (e.g. to refresh a button's
	-- label) without crashing them.
	local dummy_button = {
		setText = function() end,
		refresh = function() end,
		enable = function() end,
		disable = function() end,
	}
	local fake_button_table = {
		button_by_id = {},
		getButtonById = function() return dummy_button end,
	}

	local active_hl = (context_opts and type(context_opts.ui_highlight) == "table" and context_opts.ui_highlight)
		or (dict_self and dict_self.highlight)
		or (self.ui and self.ui.highlight)
	local sel = (active_hl and active_hl.selected_text)
		or (active_hl and active_hl.selected_text_backup)
		or (self.selection_snapshot and self.selection_snapshot.selected_text)
	local pos0 = sel and sel.pos0 or nil
	local pos1 = sel and sel.pos1 or nil

	local plugin_owner = self
	local fake_popup
	fake_popup = setmetatable({
		ui = self.ui,
		dialog = dict_self and dict_self.dialog,
		highlight = active_hl,

		word = word,
		lookupword = result.word or word,
		displayword = result.word or word,
		definition = result.definition,
		is_html = result.is_html,
		dictionary_resource_directory = result.dictionary_resource_directory,
		images = result.images,
		results = results,
		word_boxes = boxes,
		selected_link = link,
		pos0 = pos0,
		pos1 = pos1,
		is_wiki = (context_opts and context_opts.is_wiki == true) or false,
		is_wiki_fullpage = (context_opts and context_opts.is_wiki_fullpage == true) or false,

		dict_index = result_index or 1,
		dictionary = result.dict,
		lang = result.lang,
		lang_in = result.ifo_lang and result.ifo_lang.lang_in or nil,
		lang_out = result.ifo_lang and result.ifo_lang.lang_out or nil,

		button_table = fake_button_table,

		-- Dummy close/highlight/event methods, mirroring the no-op button_table
		-- stand-in above: plugins commonly call UIManager:close(dict_popup)
		-- (which invokes widget:handleEvent("FlushSettings") and "CloseWidget")
		-- or poke at close/onClose/closeWidget/clearDictionaryHighlight.
		handleEvent = function() return false end,
		close = function() end,
		onClose = function() end,
		closeWidget = function() end,
		onCloseWidget = function() end,
		clearDictionaryHighlight = function() end,
	}, {
		-- Resolve live htmlwidget lazily so plugins inspecting shw_widget or
		-- definition_widget during their callback see the active card's widget.
		__index = function(_, key)
			if key == "shw_widget" or key == "definition_widget" then
				local active_popup
				if ctx_name == "translate" then
					active_popup = plugin_owner.translate_popup or (context_opts and context_opts.popup)
				elseif ctx_name == "wikipedia" then
					active_popup = plugin_owner.wiki_popup or (context_opts and context_opts.popup)
				else
					active_popup = plugin_owner.current_popup or (context_opts and context_opts.popup)
				end
				local hw = active_popup and active_popup.htmlwidget or nil
				if key == "shw_widget" then
					return hw
				end
				return hw and { hw } or nil
			end
		end,
	})
	-- Mirror DictQuickLookup.window_list (in instantiation order, ending with
	-- this popup). Plugins like anki.koplugin read #popup_dict.window_list in
	-- AnkiNote:set_word_trim() and error silently if it is nil.
	if ctx_name == "dictionary" and type(self.cascade_history) == "table" and #self.cascade_history > 1 then
		local window_list = {}
		for i = 1, #self.cascade_history - 1 do
			local frame = self.cascade_history[i]
			window_list[i] = { word = (frame and frame.word) or "" }
		end
		window_list[#window_list + 1] = fake_popup
		fake_popup.window_list = window_list
	else
		fake_popup.window_list = { fake_popup }
	end

	local discovered = {}
	local seen_ids = {}
	local seen_plugin_dirs = {}
	local seen_plugin_labels = {}
	local function markPluginLabel(plugin_dir, source_plugin, lbl)
		local owner = (type(plugin_dir) == "string" and plugin_dir ~= "" and plugin_dir)
			or (type(source_plugin) == "string" and source_plugin ~= "" and source_plugin)
			or nil
		if owner and type(lbl) == "string" and lbl ~= "" then
			seen_plugin_labels[owner:lower() .. "\0" .. lbl:lower()] = true
		end
	end

	-- 1. Harvest buttons registered via the modern addToDictButtons API
	-- (e.g. X-Ray on newer KOReader versions). Iterated in a stable
	-- (sorted) order since pairs() over a plain table has no guaranteed
	-- order, so button placement doesn't shuffle between lookups.
	--
	-- KOReader instantiates plugins in alphabetical path order, so plugins
	-- sorted before this one (e.g. assistant.koplugin) call
	-- addToDictButtons *before* our wrapper is installed and are never seen
	-- by it. ReaderDictionary keeps every registered spec in _dict_buttons
	-- (this is what the native popup reads), so read that table directly
	-- and use the wrapper's table only as a fallback.
	local modern_specs = {}
	for id, spec in pairs(modern_plugin_buttons_shared) do
		modern_specs[id] = spec
	end
	local native_specs = self.ui and self.ui.dictionary and self.ui.dictionary._dict_buttons
	if type(native_specs) == "table" then
		for id, spec in pairs(native_specs) do
			if type(spec) == "table" then
				modern_specs[id] = spec
			end
		end
	end

	local modern_ids = {}
	for id in pairs(modern_specs) do
		table.insert(modern_ids, id)
	end
	table.sort(modern_ids)

	for _, id in ipairs(modern_ids) do
		local spec = modern_specs[id]

		local should_show = true
		if not include_hidden and type(spec.show_func) == "function" then
			local ok_show, res = pcall(spec.show_func, fake_popup)
			should_show = ok_show and res
		end

		if should_show
			and spec.id ~= C.ACTION_VOCABULARY
			and type(spec.callback) == "function" then
			local btn_text = spec.text or "?"
			if type(spec.text_func) == "function" then
				local ok_text, res = pcall(spec.text_func, fake_popup)
				if ok_text and res then
					btn_text = res
				end
			end

			local enabled = spec.enabled ~= false
			if (not include_hidden or word ~= nil) and type(spec.enable_func) == "function" then
				local ok_en, res = pcall(spec.enable_func, fake_popup)
				if ok_en then
					enabled = res and true or false
				end
			end

			local plugin_dir = resolvePluginDir(spec)
			local adapter = resolveIconAdapter(spec.id, spec.menu_text or btn_text, plugin_dir)
			local dir_adapter = matchAdapter(plugin_dir)
			local source_plugin = resolveExternalPluginName(spec, spec.id, plugin_dir)
			table.insert(discovered, {
				id = spec.id,
				menu_text = spec.menu_text,
				text = btn_text,
				icon = spec.icon,
				disabled = not enabled,
				_plugin_dir = plugin_dir,
				source_plugin = source_plugin,
				keep_highlight_on_open = (adapter and adapter.keep_highlight_on_open == true)
					or (dir_adapter and dir_adapter.keep_highlight_on_open == true)
					or false,
				callback = function()
					return spec.callback(fake_popup)
				end,
				hold_callback = type(spec.hold_callback) == "function" and function()
					return spec.hold_callback(fake_popup)
				end or nil,
			})
			if spec.id then
				seen_ids[spec.id] = true
			end
			if plugin_dir then
				seen_plugin_dirs[plugin_dir:lower()] = true
			end
			markPluginLabel(plugin_dir, source_plugin, spec.menu_text or btn_text)
		end
	end

	-- 2. Harvest legacy buttons via the "DictButtonsReady" event (e.g.
	-- WordReference, older-style plugins).
	local button_rows = {}

	local ok, err = pcall(function()
		local Event = require("ui/event")
		self.ui:handleEvent(Event:new("DictButtonsReady", fake_popup, button_rows))
	end)

	if not ok then
		logger.warn("FloatingDictionary: DictButtonsReady discovery failed:", err)
	else
		for _, row in ipairs(button_rows) do
			if type(row) == "table" then
				for _, spec in ipairs(row) do
					-- Skip the vocabulary button: we already surface it as a
					-- first-class, icon-capable action above. Also skip any id
					-- already harvested via addToDictButtons above, in case a
					-- plugin registers through both APIs at once.
					if type(spec) == "table"
						and spec.id ~= C.ACTION_VOCABULARY
						and type(spec.callback) == "function"
						and not (spec.id and seen_ids[spec.id]) then
						local copy = {}
						for k, v in pairs(spec) do
							copy[k] = v
						end
						local ext_key = self:getExternalButtonKey(spec)
						local plugin_dir = resolvePluginDir(spec)
						local adapter = resolveIconAdapter(ext_key, spec.menu_text or spec.text, plugin_dir)
						local dir_adapter = matchAdapter(plugin_dir)
						copy._plugin_dir = plugin_dir
						copy.source_plugin = resolveExternalPluginName(spec, ext_key, plugin_dir)
						copy.keep_highlight_on_open = (adapter and adapter.keep_highlight_on_open == true)
							or (dir_adapter and dir_adapter.keep_highlight_on_open == true)
							or false
						table.insert(discovered, copy)
						if spec.id then
							seen_ids[spec.id] = true
						end
						if plugin_dir then
							seen_plugin_dirs[plugin_dir:lower()] = true
						end
						markPluginLabel(plugin_dir, copy.source_plugin, spec.menu_text or spec.text)
					end
				end
			end
		end
	end

	-- 3. Harvest highlight-dialog-only AI dictionary plugins (e.g.
	-- AI_Dictionary.koplugin / "benedict", which registers aidictionary_1..3
	-- solely via ReaderHighlight:addToHighlightDialog and never touches
	-- addToDictButtons or DictButtonsReady). Restricted by EXTERNAL_ADAPTERS
	-- highlight_dialog_prefixes so KOReader built-ins and plugins already
	-- harvested above are never duplicated.
	local hl_buttons = active_hl and active_hl._highlight_buttons
	if type(hl_buttons) == "table" then
		local hl_ids = {}
		for idx, fn_button in pairs(hl_buttons) do
			local matched = isHighlightDialogCandidate(idx, fn_button, seen_plugin_dirs)
			if matched and not seen_ids[idx] then
				hl_ids[#hl_ids + 1] = idx
			end
		end
		table.sort(hl_ids)

		local hl_arg = active_hl
		if not (hl_arg and hl_arg.selected_text) then
			local fallback_sel = (active_hl and active_hl.selected_text_backup)
				or (self.selection_snapshot and self.selection_snapshot.selected_text)
				or { text = word or "" }
			hl_arg = { ui = self.ui, selected_text = fallback_sel }
		end

		for _, idx in ipairs(hl_ids) do
			local fn_button = hl_buttons[idx]
			local ok_spec, spec = pcall(fn_button, hl_arg)
			if ok_spec and type(spec) == "table" and type(spec.callback) == "function" then
				local should_show = true
				if not include_hidden and type(spec.show_in_highlight_dialog_func) == "function" then
					local ok_show, res = pcall(spec.show_in_highlight_dialog_func)
					should_show = ok_show and res
				end
				if should_show then
					local btn_text = spec.text or idx
					local enabled = spec.enabled ~= false
					local plugin_dir = resolvePluginDir(spec) or resolvePluginDir({ callback = fn_button })
					local adapter = resolveIconAdapter(idx, btn_text, plugin_dir)
					local dir_adapter = matchAdapter(plugin_dir)
					local source_plugin = resolveExternalPluginName(spec, idx, plugin_dir)
					local owner = (type(plugin_dir) == "string" and plugin_dir ~= "" and plugin_dir)
						or (type(source_plugin) == "string" and source_plugin ~= "" and source_plugin)
						or nil
					local is_dup_label = owner and type(btn_text) == "string" and btn_text ~= ""
						and seen_plugin_labels[owner:lower() .. "\0" .. btn_text:lower()] == true
					if not is_dup_label then
						local orig_cb = spec.callback
						local orig_hold = spec.hold_callback
						table.insert(discovered, {
							id = idx,
							menu_text = btn_text,
							text = btn_text,
							icon = spec.icon,
							disabled = not enabled,
							_plugin_dir = plugin_dir,
							source_plugin = source_plugin,
							keep_highlight_on_open = (adapter and adapter.keep_highlight_on_open == true)
								or (dir_adapter and dir_adapter.keep_highlight_on_open == true)
								or false,
							callback = function()
								if active_hl and not active_hl.selected_text
									and type(plugin_owner.restoreSelection) == "function" then
									plugin_owner:restoreSelection(dict_self)
								end
								return orig_cb()
							end,
							hold_callback = type(orig_hold) == "function" and function()
								if active_hl and not active_hl.selected_text
									and type(plugin_owner.restoreSelection) == "function" then
									plugin_owner:restoreSelection(dict_self)
								end
								return orig_hold()
							end or nil,
						})
						seen_ids[idx] = true
						markPluginLabel(plugin_dir, source_plugin, btn_text)
					end
				end
			end
		end
	end

	return discovered
end

end

return M
