local Event = require("ui/event")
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

-- Buttons registered by other plugins (e.g. X-Ray) via the modern
-- ReaderDictionary:addToDictButtons API, keyed by spec.id. Shared at
-- module level (not per FloatingDictionary instance) because the patch in
-- patchDictionary() below is only ever installed once per app run, same
-- reasoning as fastdict_shared further down this file. Read by
-- discoverExternalButtons(), written by the addToDictButtons patch.
local modern_plugin_buttons_shared = {}

local M = {}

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
	if self._ext_actions then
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
				local action = {
					id = "ext:" .. key,
					label = label,
					short_label = label,
					kind = "external_button",
					ext_key = key,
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
	end
	return list
end

-- "Other plugins" submenu -----------------------------------------------------
-- Buttons registered by other installed dictionary plugins (e.g. Wikipedia,
-- Assistant), listed by name with a master on/off switch above them. Styled
-- like "Small menu buttons" above: each entry shows its position and current
-- shown/hidden state, and tapping it opens a small sub-menu with Move up /
-- Move down / Show-Hide. Reuses the same moveAction / isActionVisible /
-- setActionVisible plumbing as the main "Buttons shown in preview" menu, just
-- filtered down to only the "ext:" (other-plugin) action ids.
function FloatingDictionary:genOtherPluginsMenu()
	local items = {}

	table.insert(items, {
		text = _("Show buttons from other plugins"),
		checked_func = function()
			return self:isShowExternalButtonsEnabled()
		end,
		callback = function()
			self:setShowExternalButtonsEnabled(not self:isShowExternalButtonsEnabled())
		end,
		separator = true,
	})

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

	self._other_plugin_selected = self._other_plugin_selected or orderable[1].id
	local selected_still_present = false
	for _, action in ipairs(orderable) do
		if action.id == self._other_plugin_selected then
			selected_still_present = true
			break
		end
	end
	if not selected_still_present then
		self._other_plugin_selected = orderable[1].id
	end

	local function refresh(touchmenu_instance)
		if not touchmenu_instance then
			return
		end
		touchmenu_instance.item_table = self:genOtherPluginsMenu()
		touchmenu_instance:updateItems()
	end

	table.insert(items, {
		text = _("Tap a plugin to select it, then use \"Move up\" / \"Move down\" to set its position. Use the checkbox row to show/hide it."),
		enabled = false,
		separator = true,
	})

	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._other_plugin_selected)
			return T(_("Move up: %1"), action and action.label or self._other_plugin_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveAction(self._other_plugin_selected, -1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._other_plugin_selected)
			return T(_("Move down: %1"), action and action.label or self._other_plugin_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveAction(self._other_plugin_selected, 1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._other_plugin_selected)
			local visible = self:isActionVisible(self._other_plugin_selected)
			return T(visible and _("Hide: %1") or _("Show: %1"), action and action.label or self._other_plugin_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:setActionVisible(self._other_plugin_selected, not self:isActionVisible(self._other_plugin_selected))
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._other_plugin_selected)
			local custom = self:getActionCustomLabel(self._other_plugin_selected)
			local current = custom or (action and U.getButtonInitial(action.short_label or action.label)) or "?"
			return T(_("Button text: %1 (currently \"%2\")"),
				action and action.label or self._other_plugin_selected, current)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:showActionCustomLabelDialog(self._other_plugin_selected, touchmenu_instance, self.genOtherPluginsMenu)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._other_plugin_selected)
			local icon_path = self:getActionCustomIcon(self._other_plugin_selected)
			local current = icon_path and icon_path:match("([^/]+)$") or _("none, using text")
			return T(_("Button icon: %1 (currently: %2)"),
				action and action.label or self._other_plugin_selected, current)
		end,
		separator = true,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:showActionCustomIconPicker(self._other_plugin_selected, touchmenu_instance, self.genOtherPluginsMenu)
		end,
	})

	for pos, action in ipairs(orderable) do
		local action_id = action.id
		table.insert(items, {
			text_func = function()
				local visibility = self:isActionVisible(action_id) and _("shown") or _("hidden")
				return T("%1. %2 (%3)", pos, action.label, visibility)
			end,
			radio = true,
			checked_func = function()
				return self._other_plugin_selected == action_id
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self._other_plugin_selected = action_id
				refresh(touchmenu_instance)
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

-- Per-button visibility for buttons harvested from other plugins. Setting
-- key is inline (not a top-level local) because main.lua is at LuaJIT's
-- 200-locals limit. Explicit user choice always wins; with no choice saved,
-- every button is shown except the extra Assistant buttons (Wikipedia (AI),
-- Term X-Ray (AI), custom prompts): only Dictionary (AI) is on by default.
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
		return true
	end
	local saved = G_reader_settings:readSetting("floatingdictionary_external_buttons_visibility")
	if type(saved) == "table" and type(saved[key]) == "boolean" then
		return saved[key]
	end
	return not (self:isAssistantButtonId(key) and key ~= "assistant_dictionary")
end

function FloatingDictionary:setExternalButtonVisible(key, visible)
	local saved = G_reader_settings:readSetting("floatingdictionary_external_buttons_visibility")
	if type(saved) ~= "table" then
		saved = {}
	end
	saved[key] = visible and true or false
	G_reader_settings:saveSetting("floatingdictionary_external_buttons_visibility", saved)
end

-- Assistant needs the selected text to build the book context, so the
-- selection/highlight can't be cleared when its button is tapped. Instead,
-- clear it when Assistant's answer window (assistant_viewer) is closed.
-- The class is wrapped once; the owner and dict_self are refreshed on every
-- arm so a reloaded plugin instance always takes over.
function FloatingDictionary:armAssistantHighlightCleanup(dict_self)
	local ok, Viewer = pcall(require, "assistant_viewer")
	if not ok or type(Viewer) ~= "table" or type(Viewer.onCloseWidget) ~= "function" then
		return
	end

	self.assistant_cleanup_pending = true
	self.assistant_cleanup_dict_self = dict_self
	Viewer._floatingdictionary_owner = self

	if Viewer._floatingdictionary_close_patched then
		return
	end
	Viewer._floatingdictionary_close_patched = true

	local original_onCloseWidget = Viewer.onCloseWidget
	Viewer.onCloseWidget = function(viewer, ...)
		local result = original_onCloseWidget(viewer, ...)
		local owner = Viewer._floatingdictionary_owner
		if owner and owner.assistant_cleanup_pending then
			owner.assistant_cleanup_pending = false
			local pending_dict_self = owner.assistant_cleanup_dict_self
			owner.assistant_cleanup_dict_self = nil
			owner.selection_snapshot = nil
			pcall(function()
				owner:clearOriginalHighlight(pending_dict_self)
				owner:clearSelection()
			end)
		end
		return result
	end
end

-- Runs a button from another plugin, tapped (or held) in the dictionary card.
-- Executes the plugin's callback while the dictionary popup and highlight are
-- still live (so plugins like Anki can inspect the definition/selection), then
-- closes FloatDict's own cards and clears the original highlight once any
-- window opened by the plugin closes.
function FloatingDictionary:runExternalButtonCallback(dict_self, candidate, is_hold)
	local cb = (is_hold and candidate and candidate.hold_callback) or (candidate and candidate.callback)
	if type(cb) ~= "function" then
		return true
	end

	-- Widgets already on screen: whatever appears after the callback and is
	-- not in this set belongs to the external plugin.
	local before = {}
	for _, entry in ipairs(UIManager._window_stack or {}) do
		if entry.widget then
			before[entry.widget] = true
		end
	end

	local is_assistant = self:isAssistantButtonId(candidate.id)
	if is_assistant then
		self:armAssistantHighlightCleanup(dict_self)
	end

	local ok, err = pcall(cb)
	if not ok then
		logger.warn("FloatingDictionary: external dict button failed:", err)
	end

	-- Small menu and dictionary cards vanish after the callback has read any
	-- live popup/selection state, without touching newly opened plugin windows.
	self:closeAllCards(false)

	if not is_assistant then
		self:armExternalHighlightCleanup(dict_self, before)
	end
	return true
end

-- Clears the selection/highlight of the original word once the window the
-- external plugin opened is closed. If no new window shows up (the plugin
-- did something without one), clears it after a short wait instead.
function FloatingDictionary:armExternalHighlightCleanup(dict_self, before)
	local owner = self
	local function finish()
		owner.selection_snapshot = nil
		pcall(function()
			if type(owner.scheduleClearOriginalHighlight) == "function" then
				owner:scheduleClearOriginalHighlight(dict_self)
			else
				owner:clearOriginalHighlight(dict_self)
				owner:clearSelection()
			end
		end)
	end

	local attempts = 0
	local function poll()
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
						-- (e.g. WordReference's Trapper message) was just
						-- replaced by the plugin's actual result window.
						UIManager:scheduleIn(0.2, function()
							local replacement_found = false
							for _, entry in ipairs(UIManager._window_stack or {}) do
								local next_w = entry.widget
								if next_w and not before[next_w] and not next_w._floatingdictionary_watch then
									replacement_found = true
									break
								end
							end
							if replacement_found then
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

		if attempts < 8 then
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
function FloatingDictionary:discoverExternalButtons(dict_self, word, result, result_index, results, boxes, link, include_hidden)
	if not include_hidden and not self:isShowExternalButtonsEnabled() then
		return {}
	end

	if not (self.ui and self.ui.handleEvent) then
		return {}
	end

	result = result or {}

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

	local plugin_owner = self
	local fake_popup = setmetatable({
		ui = self.ui,
		dialog = dict_self and dict_self.dialog,
		highlight = (dict_self and dict_self.highlight) or (self.ui and self.ui.highlight),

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
		is_wiki = false,
		is_wiki_fullpage = false,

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
			if key == "shw_widget" then
				return plugin_owner.current_popup and plugin_owner.current_popup.htmlwidget or nil
			elseif key == "definition_widget" then
				local hw = plugin_owner.current_popup and plugin_owner.current_popup.htmlwidget
				if hw then
					return { hw }
				end
				return nil
			end
		end,
	})

	local discovered = {}
	local seen_ids = {}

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
			if not include_hidden and type(spec.enable_func) == "function" then
				local ok_en, res = pcall(spec.enable_func, fake_popup)
				if ok_en then
					enabled = res and true or false
				end
			end

			table.insert(discovered, {
				id = spec.id,
				menu_text = spec.menu_text,
				text = btn_text,
				icon = spec.icon,
				disabled = not enabled,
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
		end
	end

	-- 2. Harvest legacy buttons via the "DictButtonsReady" event (e.g.
	-- WordReference, older-style plugins).
	local button_rows = {}

	local ok, err = pcall(function()
		self.ui:handleEvent(Event:new("DictButtonsReady", fake_popup, button_rows))
	end)

	if not ok then
		logger.warn("FloatingDictionary: DictButtonsReady discovery failed:", err)
		return discovered
	end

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
					table.insert(discovered, spec)
					if spec.id then
						seen_ids[spec.id] = true
					end
				end
			end
		end
	end

	return discovered
end

end

return M
