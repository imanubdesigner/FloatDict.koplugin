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

local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")
local ExternalPlugins = requireLocal("modules/external_plugins")
local XRayBridge = requireLocal("modules/xray_bridge")

-- Monotonic clock in seconds, used to time how long the final hold of a
-- text selection lasted (see patchHoldRelease / issue #16).
local ok_time_mod, time_mod = pcall(require, "ui/time")
local function getMonotonicSeconds()
	if ok_time_mod and time_mod and time_mod.now and time_mod.to_s then
		return time_mod.to_s(time_mod.now())
	end
	local ok_socket, socket = pcall(require, "socket")
	if ok_socket and socket and socket.gettime then
		return socket.gettime()
	end
	return os.time()
end

-- Same threshold KOReader itself uses for a "long final hold"
-- (Settings -> Taps and gestures -> Long-press interval / highlight_long_hold_threshold_s).
local function getLongHoldThresholdSeconds()
	local saved = G_reader_settings and G_reader_settings:readSetting("highlight_long_hold_threshold_s")
	if type(saved) == "number" then
		return saved
	end
	local ok_gd, GestureDetector = pcall(require, "device/gesturedetector")
	if ok_gd and GestureDetector and type(GestureDetector.LONG_HOLD_INTERVAL_S) == "number" then
		return GestureDetector.LONG_HOLD_INTERVAL_S
	end
	return 3
end

local function isCallable(fn)
	if type(fn) == "function" then
		return true
	end
	local mt = type(fn) == "table" and getmetatable(fn)
	return type(mt) == "table" and type(mt.__call) == "function"
end

local function hasDefinition(results)
	for _, result in ipairs(results or {}) do
		if not result.no_result then
			return true
		end
	end
	return false
end

local function mergeXRayEntry(plugin, word, results)
	if type(plugin.isXRayIntegrationEnabled) ~= "function" or not plugin:isXRayIntegrationEnabled() then
		return results, nil
	end
	local xray_entry = XRayBridge.lookupEntry(plugin, word)
	if not xray_entry then
		return results, nil
	end
	local merged = {}
	for _, entry in ipairs(results or {}) do
		if entry and not entry.no_result then
			table.insert(merged, entry)
		end
	end
	if type(plugin.getXRayResultPosition) == "function"
		and plugin:getXRayResultPosition() == C.XRAY_POSITION_LAST then
		table.insert(merged, xray_entry)
	else
		table.insert(merged, 1, xray_entry)
	end
	return merged, xray_entry
end

local function inWikiFullpage(plugin)
	return type(plugin._wiki_fullpages) == "table" and #plugin._wiki_fullpages > 0
end

local function scheduleSmallMenu(plugin, dict_self, word, boxes, dict_close_callback, results)
	local menu_token = (plugin._action_menu_token or 0) + 1
	plugin._action_menu_token = menu_token
	UIManager:scheduleIn(0.05, function()
		if plugin._action_menu_token ~= menu_token then
			return
		end
		if not plugin:isPreviewEnabled() or not plugin:isSmallMenuEnabled() then
			return
		end
		plugin:showFloatingActionMenuForSelection(dict_self, word, boxes, dict_close_callback, results)
	end)
end

local M = {}

function M.attach(FloatingDictionary)

-- Dictionary interception ----------------------------------------------------

function FloatingDictionary:patchDictionary()
	local dictionary = self.ui and self.ui.dictionary

	if not dictionary then
		logger.warn("FloatingDictionary: ReaderDictionary not available.")
		return
	end

	if dictionary._floatingdictionary_patched then
		return
	end

	-- Intercept the modern dictionary button registration API
	-- (ReaderDictionary:addToDictButtons), used by newer KOReader-version
	-- plugins (e.g. X-Ray) instead of firing the legacy "DictButtonsReady"
	-- event. Buttons registered this way are stored in a module-level
	-- shared table (not per-instance, since this patch only ever runs
	-- once per app run) so discoverExternalButtons can harvest them
	-- alongside the legacy ones. The original method is still called
	-- through so the native dictionary popup keeps working exactly as
	-- before.
	if type(dictionary.addToDictButtons) == "function" and not dictionary._floatingdictionary_addbuttons_patched then
		local original_addToDictButtons = dictionary.addToDictButtons
		self.original_addToDictButtons = original_addToDictButtons
		dictionary.addToDictButtons = function(dict_self, spec)
			ExternalPlugins.recordModernButton(spec)
			return original_addToDictButtons(dict_self, spec)
		end
		dictionary._floatingdictionary_addbuttons_patched = true
	end

	self.original_showDict = dictionary.showDict
	self.patched_dictionary = dictionary

	local plugin = self

	-- KOReader invokes ReaderDictionary:showNoResultsDialog BEFORE showDict
	-- whenever lookup returns no_result, returning early if handled. When
	-- Small Menu is enabled and the user selects a multi-word phrase, skip the
	-- "No results found / Would you like to use fuzzy search?" dialog and open
	-- the standalone Small Menu cleanly instead.
	if type(dictionary.showNoResultsDialog) == "function" and not dictionary._floatingdictionary_noresults_patched then
		local original_showNoResultsDialog = dictionary.showNoResultsDialog
		self.original_showNoResultsDialog = original_showNoResultsDialog
		dictionary.showNoResultsDialog = function(dict_self, word, dict_names, fuzzy_search, boxes, link, dict_close_callback, lookupCancelled)
			plugin.enabled = plugin:isPreviewEnabled()
			local is_root_selection = link == nil and not plugin.pending_cascade_step
			if plugin.enabled
				and not plugin.opening_original_popup
				and not plugin.native_dict_popup_active
				and not inWikiFullpage(plugin)
				and not fuzzy_search
				and is_root_selection
				and plugin:isSmallMenuEnabled()
				and U.isPhraseSelection(word) then
				plugin.pending_cascade_step = false
				if dict_self.dismissLookupInfo then
					pcall(function()
						dict_self:dismissLookupInfo()
					end)
				end
				plugin:rememberSelection(dict_self, false)
				scheduleSmallMenu(plugin, dict_self, word, boxes, dict_close_callback, nil)
				return true
			end
			return original_showNoResultsDialog(dict_self, word, dict_names, fuzzy_search, boxes, link, dict_close_callback, lookupCancelled)
		end
		dictionary._floatingdictionary_noresults_patched = true
	end

	dictionary.showDict = function(dict_self, word, results, boxes, link, dict_close_callback)
		plugin.enabled = plugin:isPreviewEnabled()

		-- Kobo-style selection interception ------------------------------
		--
		-- KOReader always routes a hold-release selection through the
		-- dictionary lookup machinery first (see ReaderHighlight:lookup /
		-- onHoldRelease upstream), regardless of whether the user selected
		-- one word or a whole sentence -- it's only here, once showDict is
		-- called, that this plugin gets a reliable look at what was
		-- actually selected. That makes showDict the correct interception
		-- point to show the Highlight/Add Note card: a single-word (or
		-- single-compound-word) selection still opens the definition
		-- exactly as before, but now *also* gets the Highlight/Add Note
		-- card alongside it, same as a multi-word phrase does.
		--
		-- This runs only when the master toggle ("Enable Floating Dictionary")
		-- is enabled, and still runs before the "no results" check below so a
		-- multi-word phrase with no matching dictionary headword still gets
		-- the small menu while the plugin is active.
		--
		-- Deferred by a tick rather than called inline: when the floating
		-- dictionary is also enabled, this falls through below into
		-- showPreview(), which synchronously calls closeAllCards() to clear
		-- out any previous cascade -- and closeAllCards() also closes
		-- action_menu_popup (see closeAllCards above). Showing this card
		-- inline here meant it got created and then immediately closed
		-- again in the very same call stack, before ever reaching the
		-- screen. Scheduling it a tick later guarantees it runs after that
		-- synchronous closeAllCards() has already happened.
		local is_root_selection = link == nil and not plugin.pending_cascade_step
		local in_wiki_fullpage = inWikiFullpage(plugin)
		local is_phrase_without_def = U.isPhraseSelection(word) and not hasDefinition(results)
		-- Minimal mode shows the definition card alone. The small menu still
		-- appears when there is no definition to show (e.g. a phrase), since
		-- it is then the only way to act on the selection.
		local card_only = plugin.enabled and plugin:isMinimalModeEnabled()
			and not plugin.opening_original_popup and hasDefinition(results)
		if plugin.enabled and is_root_selection and not plugin.native_dict_popup_active
			and not in_wiki_fullpage and plugin:isSmallMenuEnabled() and not card_only then
			scheduleSmallMenu(plugin, dict_self, word, boxes, dict_close_callback, results)
		end

		if not plugin.enabled or plugin.opening_original_popup then
			plugin.pending_cascade_step = false
			return plugin.original_showDict(dict_self, word, results, boxes, link, dict_close_callback)
		end

		-- Defense-in-depth for per-book exclusive pinned dictionaries: even if
		-- a lookup bypassed rawSdcv, drop non-pinned dictionary entries unless
		-- the user explicitly triggered a temporary "Search with preset".
		if not (dict_self and dict_self._floatingdictionary_preset_lookup_active)
			and type(plugin.filterResultsToPinned) == "function" then
			results = plugin:filterResultsToPinned(results)
		end

		-- No dictionary match for what is (now confirmed) a single-word/
		-- single-token selection: still check X-Ray before falling back to
		-- KOReader's normal "not found" handling.
		local preview_input = results
		local xray_entry = nil
		if not plugin.native_dict_popup_active then
			preview_input, xray_entry = mergeXRayEntry(plugin, word, results)
		end

		-- Multi-word phrase with no dictionary/X-Ray definition while Small Menu
		-- is enabled: stop here so neither KOReader's no-results dialog nor an
		-- empty "No definition found." card covers the Small Menu.
		if is_root_selection and not plugin.native_dict_popup_active
			and not in_wiki_fullpage and plugin:isSmallMenuEnabled()
			and is_phrase_without_def and not xray_entry then
			plugin.pending_cascade_step = false
			if dict_self.dismissLookupInfo then
				pcall(function()
					dict_self:dismissLookupInfo()
				end)
			end
			plugin:rememberSelection(dict_self, false)
			return true
		end

		if (not preview_input or not preview_input[1]) and (not results or not results[1]) then
			plugin.pending_cascade_step = false
			return plugin.original_showDict(dict_self, word, results, boxes, link, dict_close_callback)
		end

		-- Word review history is recorded manually via "Save for review", or
		-- automatically here when the user enables Word Review's opt-in
		-- "Auto-save looked-up words" setting (off by default).

		if plugin.native_dict_popup_active then
			plugin.pending_cascade_step = false
			local wrapped_close_callback = plugin:beginNativeDictionaryPopup(dict_close_callback)
			return plugin.original_showDict(dict_self, word, results, boxes, link, wrapped_close_callback)
		end

		plugin:rememberSelection(dict_self, not is_root_selection or in_wiki_fullpage)
		-- Auto-save only receives original dictionary results (never X-Ray).
		if results and results[1] then
			plugin:maybeAutoSaveLookup(word, results, is_root_selection)
		end

		if dict_self.dismissLookupInfo then
			pcall(function()
				dict_self:dismissLookupInfo()
			end)
		end

		local final_results = xray_entry and preview_input or results
		return plugin:showPreview(dict_self, word, final_results, boxes, link, dict_close_callback)
	end

	dictionary._floatingdictionary_patched = true
end

-- Intercepts a *phrase* (2+ word) hold-release selection ONLY to implement
-- Smart Highlight (silently saving a plain highlight instead of opening the
-- dictionary) -- and, therefore, ONLY when both of these are true:
--   1. The plugin itself is enabled (isPreviewEnabled).
--   2. Smart Highlight is enabled (isSmartHighlightEnabled).
--
-- Whenever either is off -- plugin disabled, or Smart Highlight off with the
-- plugin otherwise enabled -- this falls straight through to
-- original_onHoldRelease unchanged, so KOReader's own "default_highlight_action"
-- setting (Settings -> Taps and gestures -> Long-press on text) and any other
-- plugin hooking the same selection flow (e.g. readermenuredesign's "search
-- dictionary on single-word selection") decide what happens, exactly as if
-- this plugin were not installed at all.
--
-- Both flags are re-read on every call (not cached from init/enable-toggle
-- time) so that toggling either one from the menu takes effect on the very
-- next selection, with no restart required.
--
-- Every other case -- select_mode (extended highlight drag), cascade
-- lookups, or anything else this file doesn't specifically recognise as a
-- root phrase selection -- also falls straight through to
-- original_onHoldRelease unchanged, so none of that existing behavior is
-- affected by this patch.
function FloatingDictionary:patchHoldRelease()
	local highlight = self.ui and self.ui.highlight

	if not highlight then
		logger.warn("FloatingDictionary: ReaderHighlight not available.")
		return
	end

	if highlight._floatingdictionary_holdrelease_patched then
		return
	end

	local original_onHoldRelease = highlight.onHoldRelease
	if type(original_onHoldRelease) ~= "function" then
		return
	end
	self.patched_highlight = highlight
	self.original_onHoldRelease = original_onHoldRelease

	-- FIX: "plugin" must be captured here as a local closing over "self"
	-- (the FloatingDictionary instance) -- exactly like patchDictionary()
	-- does above. Without this local, the body of onHoldRelease below reads
	-- "plugin" as an undeclared global (always nil), and
	-- "plugin.enabled = plugin:isPreviewEnabled()" then crashes KOReader
	-- with "attempt to index global 'plugin' (a nil value)" on every
	-- hold-release text selection, regardless of whether Smart Highlight or
	-- the plugin itself is enabled (the crash happens before either check).
	local plugin = self

	-- Very-long-press detection (github issue #16) -------------------------
	-- KOReader decides "long final hold" (-> native Highlight menu with
	-- Select / Search / other plugins' buttons) from ReaderHighlight's own
	-- long_hold_reached flag, which it only arms when it thinks the long
	-- hold would change the outcome (e.g. never when the default long-press
	-- action is already "ask"). Smart Highlight bypasses that whole flow
	-- for 2+ word selections, so it must do its own timing: it records when
	-- the hold timer was last (re)armed -- KOReader re-arms it on the initial
	-- hold and on every selection change while dragging, so the elapsed time
	-- is how long the finger has rested on the final selection -- and
	-- compares that against the same threshold KOReader uses.
	if not highlight._floatingdictionary_holdtimer_patched then
		local original_resetHoldTimer = highlight._resetHoldTimer
		if type(original_resetHoldTimer) == "function" then
			self.original_resetHoldTimer = original_resetHoldTimer
			highlight._resetHoldTimer = function(hl_self, clear, ...)
				if clear then
					plugin.hold_timer_started_at = nil
				else
					plugin.hold_timer_started_at = getMonotonicSeconds()
				end
				return original_resetHoldTimer(hl_self, clear, ...)
			end
			highlight._floatingdictionary_holdtimer_patched = true
		end
	end

	highlight.onHoldRelease = function(hl_self, ...)
		-- Re-read both gates on every call (not cached) so toggling either
		-- one from the menu takes effect immediately, without a restart.
		plugin.enabled = plugin:isPreviewEnabled()

		-- Very long final hold: the user is asking for KOReader's native
		-- highlight menu instead of the default action, so Smart Highlight
		-- steps aside and the original onHoldRelease shows that menu (same as
		-- it already does for single words). Must be read BEFORE anything
		-- below (or the original) clears the hold timer.
		local long_final_hold = hl_self.long_hold_reached == true
		if not long_final_hold and plugin.hold_timer_started_at then
			long_final_hold = (getMonotonicSeconds() - plugin.hold_timer_started_at) >= getLongHoldThresholdSeconds()
		end
		if long_final_hold and not hl_self.long_hold_reached then
			-- Keep KOReader's own flag in sync with our timing, so the
			-- original onHoldRelease takes its "long final hold" branch too.
			hl_self.long_hold_reached = true
		end

		if plugin.enabled
			and self:isSmartHighlightEnabled()
			and not long_final_hold
			and not hl_self.clear_id
			and not hl_self.select_mode
			and hl_self.selected_text
			and hl_self.selected_text.text
			and U.isPhraseSelection(hl_self.selected_text.text) then
			-- Same hold-timer cleanup the original onHoldRelease performs
			-- right at its own entry point, before it ever branches on
			-- is_word_selection/default_highlight_action.
			hl_self:_resetHoldTimer(true)

			-- Smart Highlight: this selection is 2+ words, the plugin is
			-- enabled, and the user has opted in, so skip the dictionary
			-- flow entirely and silently create a plain highlight instead.
			return self:createSmartHighlight(hl_self)
		end

		-- Plugin disabled, Smart Highlight off, single-word selection,
		-- select_mode active, or any other case this plugin doesn't
		-- specifically recognise as a root phrase selection to smart-
		-- highlight: untouched, exactly the original behavior -- so
		-- KOReader's own "default_highlight_action" setting and any other
		-- plugin hooking this same selection flow decide what happens.
		return original_onHoldRelease(hl_self, ...)
	end

	highlight._floatingdictionary_holdrelease_patched = true
end

-- Silently turns a phrase (2+ word) selection into a plain KOReader
-- highlight when Smart Highlight is enabled -- see the check in
-- patchHoldRelease above, which is the only caller. No popup, card, or
-- dialog is shown; the reader just sees the selected text highlighted.
--
-- Deliberately calls ReaderHighlight:saveHighlight(true) directly rather
-- than showHighlightPrompt (used by the "Highlight" button elsewhere in
-- this file, see highlightSelection): saveHighlight(true) is the same
-- native, no-prompt entry point KOReader itself uses for a fully automatic
-- highlight, so the result -- style, color, opacity, PDF write-in, and
-- everything else driven by the user's current highlight settings -- is
-- identical to a manual highlight, with nothing shown on screen while it
-- happens.
--
-- hl_self.selected_text.pos0/pos1 are already populated at this point --
-- this runs directly inside ReaderHighlight's own onHoldRelease, from the
-- same selected_text KOReader just resolved for the hold-release gesture
-- itself -- so, unlike highlightSelection/addNoteForSelection elsewhere in
-- this file (which may run later, against a snapshotted/restored
-- selection), no highlightFromHoldPos() fallback is needed here.
function FloatingDictionary:createSmartHighlight(hl_self)
	if type(hl_self.saveHighlight) ~= "function" then
		logger.warn("FloatingDictionary: Smart Highlight unavailable (saveHighlight missing).")
		return true
	end

	-- Deferred by a tick, same as highlightSelection/addNoteForSelection
	-- elsewhere in this file: creating the highlight from inside the
	-- showDict/onHoldRelease callstack (itself invoked from deep inside the
	-- document engine's own event handling) can otherwise race with
	-- KOReader's own hold-release cleanup.
	UIManager:scheduleIn(0.05, function()
		local ok, err = pcall(function()
			hl_self:saveHighlight(true)

			-- Clears the transient selection overlay only -- the saved
			-- highlight annotation itself is independent of it and stays
			-- in the document, exactly as after a manual highlight.
			if type(hl_self.clear) == "function" then
				hl_self:clear()
			end
		end)

		if not ok then
			logger.warn("FloatingDictionary: Smart Highlight failed:", err)
		end
	end)

	return true
end

-- Prevents KOReader's Vocabulary Builder ("Auto add new words") from storing
-- multi-word phrase selections when Smart Highlight is off and KOReader routes
-- a hold-release selection through ReaderDictionary. Single-word lookups and
-- explicit manual saves (is_manual == true) stay untouched.
--
-- KOReader's PluginLoader wraps every plugin's on* event handlers in a
-- callable HandlerSandbox table (metatable __call), so type(vb.onWordLookedUp)
-- is "table" on real devices rather than "function". Always check callability.
function FloatingDictionary:patchVocabBuilder()
	local vb = self.ui and (self.ui.vocabbuilder or self.ui.vocabulary_builder)
	if not vb or vb._floatingdictionary_vocab_patched then
		return
	end
	local original_onWordLookedUp = vb.onWordLookedUp
	if not isCallable(original_onWordLookedUp) then
		return
	end

	self.patched_vocabbuilder = vb
	self.original_vocab_onWordLookedUp = original_onWordLookedUp
	self.original_vocab_onWordLookedUp_was_own = rawget(vb, "onWordLookedUp") ~= nil

	local plugin = self
	vb.onWordLookedUp = function(vb_self, word, book_title, is_manual, ...)
		if plugin:isPreviewEnabled()
			and not is_manual
			and type(word) == "string"
			and U.isPhraseSelection(word) then
			return
		end
		return original_onWordLookedUp(vb_self, word, book_title, is_manual, ...)
	end
	vb._floatingdictionary_vocab_patched = true
end

function FloatingDictionary:beginNativeDictionaryPopup(dict_close_callback)
	self.native_dict_popup_count = (self.native_dict_popup_count or 0) + 1
	self.native_dict_popup_active = true

	local plugin = self
	local closed = false

	return function(...)
		if not closed then
			closed = true
			plugin.native_dict_popup_count = math.max(0, (plugin.native_dict_popup_count or 1) - 1)
			plugin.native_dict_popup_active = plugin.native_dict_popup_count > 0
		end

		if dict_close_callback then
			return dict_close_callback(...)
		end
	end
end

function FloatingDictionary:resetNativeDictionaryPopupGuard()
	self.native_dict_popup_count = 0
	self.native_dict_popup_active = false
end

function FloatingDictionary:showOriginalDictionaryPopup(dict_self, word, results, boxes, link, dict_close_callback)
	if not self.original_showDict then
		return true
	end

	self.opening_original_popup = true
	local wrapped_close_callback = self:beginNativeDictionaryPopup(dict_close_callback)

	local ok, err = pcall(function()
		self.original_showDict(dict_self, word, results, boxes, link, wrapped_close_callback)
	end)

	self.opening_original_popup = false

	if not ok then
		self:resetNativeDictionaryPopupGuard()
		logger.warn("FloatingDictionary: failed to open original dictionary popup:", err)
	end

	return true
end

end

return M
