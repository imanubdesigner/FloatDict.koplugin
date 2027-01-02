local Device = require("device")
local Event = require("ui/event")
local InputDialog = require("ui/widget/inputdialog")
local Notification = require("ui/widget/notification")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")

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
local WordReview = requireLocal("wordreview")
local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")
local FloatingDictAnim = requireLocal("modules/animation")
local OverlayWidgets = requireLocal("modules/overlay_widgets")
local FloatingActionMenu = OverlayWidgets.FloatingActionMenu

local M = {}

function M.attach(FloatingDictionary)

-- Direct integration with KOReader's built-in Vocabulary Builder plugin
-- (plugins/vocabbuilder.koplugin). Although its main.lua declares
-- `name = "vocabulary_builder"`, PluginLoader overwrites `plugin_module.name`
-- with the plugin directory name ("vocabbuilder"), so ReaderUI and FileManager
-- register the instance on `self.ui.vocabbuilder` (we still check
-- `self.ui.vocabulary_builder` as a fallback). This plugin has shipped as part
-- of KOReader itself since October 2022, so on any reasonably current KOReader
-- it is NOT something the user installs separately; it is present whenever
-- switched on in Tools -> Plugin management.
--
-- BUG FIX (issue #10): this integration previously tried to reach a
-- *different*, third-party plugin instead -- require("widget/
-- vocabularyrepository"), which is the module path used by
-- nbngoc93/vocabulary.koplugin, not the one bundled with KOReader. For
-- anyone using the built-in plugin (almost everyone, since it's on by
-- default) that require silently never resolved, so "Save destination:
-- Vocabulary Builder" stayed permanently greyed out no matter what was
-- actually installed. A one-time failed require was also being cached
-- forever (vocabrepo_shared.tried), so even fixing detection later would
-- still have needed KOReader restarted at exactly the right moment to
-- pick it up.
--
-- The correct, supported integration point -- confirmed straight from that
-- plugin's own source (vocab_main.lua) -- is the same one KOReader's own
-- dictionary popup uses for its native "Add to vocabulary builder" button:
-- fire a "WordLookedUp" event and let VocabBuilder:onWordLookedUp do the
-- (correct, schema-aware) save itself. That also means this plugin no
-- longer needs to know anything about Vocabulary Builder's database schema
-- (word/book_title/prev_context/next_context/highlight) -- it just asks,
-- the same way the stock button does.
function FloatingDictionary:hasVocabBuilder()
	return (self.ui and (self.ui.vocabbuilder or self.ui.vocabulary_builder)) ~= nil
end

-- Best-effort mirror of one saved word into Vocabulary Builder, so it shows
-- up in that plugin's "Learning" screen exactly as if the user had tapped
-- its own "Add to vocabulary builder" button. Always non-fatal: any
-- failure here (plugin off, event handler error, ...) is swallowed and
-- logged, never surfaces as an error to the user, and never blocks the
-- Word Review save this is called alongside.
--
-- is_manual is passed as true (the third "WordLookedUp" argument) so the
-- word saves regardless of Vocabulary Builder's own "auto-add every
-- lookup" setting -- see that plugin's onWordLookedUp: without is_manual,
-- it silently no-ops whenever its auto-add setting is off, which would
-- make this plugin's own explicit "Save for review" button appear to do
-- nothing.
--
-- Deliberately does not pass a definition/context of its own: Vocabulary
-- Builder captures prev/next context straight from the live selection on
-- self.ui.highlight when it handles the event, the same as it would for
-- its own button -- addSelectionToWordReview (the only caller) is careful
-- not to have cleared that selection yet, so this arrives while it's still
-- live.
function FloatingDictionary:mirrorWordToVocabBuilder(word)
	if not self:hasVocabBuilder() then
		return false
	end

	local book_title = (self.ui.doc_props and self.ui.doc_props.display_title) or _("Dictionary lookup")

	local ok, err = pcall(function()
		self.ui:handleEvent(Event:new("WordLookedUp", word, book_title, true)) -- is_manual: true
	end)
	if not ok then
		logger.warn("FloatingDictionary: mirroring word to vocabulary builder failed:", err)
		return false
	end

	return true
end

-- Where a "Save for review" action stores the word: this plugin's own Word
-- Review history, the Vocabulary Builder plugin's database, or both.
-- Configurable ONLY through the settings menu (see WordReview:genMenu in
-- wordreview.lua) -- never asked interactively at save time -- so tapping
-- "Save for review" always stays a single, uninterrupted action.
--
-- Defaults to "both", matching this plugin's original (pre-setting)
-- behavior, so upgrading users see no change until they deliberately pick
-- something else.
-- Returns the currently configured destination. Falls back to Word Review
-- when the saved choice is "vocab_builder" but that plugin is no longer
-- installed (e.g. removed after the setting was picked), so a save never
-- silently goes nowhere.
function FloatingDictionary:getSaveDestination()
	local saved = G_reader_settings:readSetting(C.SETTING_SAVE_DESTINATION)
	if type(saved) == "string" and C.VALID_SAVE_DESTINATIONS[saved] then
		if saved == C.SAVE_DESTINATION_VOCAB_BUILDER and not self:hasVocabBuilder() then
			return C.SAVE_DESTINATION_WORD_REVIEW
		end
		return saved
	end
	return C.SAVE_DESTINATION_BOTH
end

function FloatingDictionary:setSaveDestination(destination)
	if not C.VALID_SAVE_DESTINATIONS[destination] then
		destination = C.SAVE_DESTINATION_BOTH
	end
	G_reader_settings:saveSetting(C.SETTING_SAVE_DESTINATION, destination)
end

-- Shows the FloatingActionMenu "Highlight / Add Note" card for a phrase
-- selection, anchored to the screen edge opposite the dictionary definition
-- card (see shouldAnchorTop), so both can be visible together. Both buttons
-- call directly into this plugin's own existing highlightSelection/
-- addNoteForSelection helpers, which in turn call KOReader's native
-- ReaderHighlight:showHighlightPrompt / ReaderHighlight:addNote -- no
-- highlight/note logic of its own is reimplemented here.
--
-- dict_self is the ReaderDictionary instance showDict was called on (used
-- only to reach dismissLookupInfo / the shared highlight instance, exactly
-- like the rest of this file); dict_close_callback is whatever KOReader's
-- own lookup machinery expects to be invoked once whichever action the user
-- picks (Highlight/Add Note) is done with.
function FloatingDictionary:showFloatingActionMenuForSelection(dict_self, word, boxes, dict_close_callback, results)
	if (type(self.isPreviewEnabled) == "function" and not self:isPreviewEnabled())
		or (type(self.isSmallMenuEnabled) == "function" and not self:isSmallMenuEnabled()) then
		return false
	end

	-- Snapshot the live selection now, same as the normal dictionary flow
	-- does a little further down showDict: by the time the user actually
	-- taps a button on this card, KOReader may already have cleared the
	-- live highlight.selected_text (e.g. once the dictionary popup below it
	-- opens/closes), so highlightSelection/addNoteForSelection restore from
	-- this snapshot via restoreSelection rather than relying on it still
	-- being live.
	self:rememberSelection(dict_self)

	-- Replace any action menu already on screen (e.g. from a previous
	-- selection) rather than stacking a second one.
	self:closeActionMenu()

	local plugin = self

	-- The word to actually save if the user taps "Save for review": the
	-- resolved dictionary headword when one was found (e.g. "sensatez"
	-- rather than the inflected "sensata" the user selected), same
	-- resolution logic the (now-removed) automatic recorder used to use --
	-- falls back to the raw selected text when there's no dictionary match
	-- (e.g. a multi-word phrase with no headword of its own).
	local review_word = word
	if results and results[1] then
		local ok_resolve, resolved = pcall(function()
			return plugin:getResolvedLookupWord(word, results)
		end)
		if ok_resolve and resolved and resolved ~= "" then
			review_word = resolved
		end
	end

	-- Plain-text definition (HTML-stripped) of the top dictionary match, if
	-- any -- passed through to "Save for review" so a mirrored Vocabulary
	-- Builder entry gets the actual definition instead of just the word
	-- repeated back. Explicitly excludes no-result placeholder entries
	-- (result.no_result -- see buildPreviewResults elsewhere in this file
	-- for the same check), whose "definition" is just a "No results."-style
	-- placeholder string, not real content: mirroring that in would have
	-- silently stored "No results." as the word's definition. nil (not an
	-- empty string) when there's no real match, so addSelectionToWordReview
	-- falls back to its own captured context instead.
	local review_definition = nil
	if results and results[1] and not results[1].no_result and not results[1]._is_xray and results[1].definition then
		review_definition = U.htmlToPlainText(results[1].definition, 500)
	end

	-- Buttons shown are entirely user-configurable (up to
	-- SMALL_MENU_MAX_BUTTONS, in the user's chosen order) -- see
	-- genSmallMenuButtonsMenu / getSmallMenuButtonIds. Every candidate is a
	-- native KOReader action; none of them are reimplemented here, this just
	-- wires each configured id to the plugin's existing handler.
	--
	-- results/boxes are threaded through to runSmallMenuAction so external
	-- plugin buttons (ext:* ids) can be dispatched correctly: without the
	-- full dict context available, an external button had no way to run its
	-- own callback here and would silently do nothing. Ids are also
	-- de-duplicated and re-capped at SMALL_MENU_MAX_BUTTONS on this side of
	-- the boundary (the settings menu already enforces it, but a saved
	-- table from an earlier version or a hand-edited setting must not be
	-- able to sneak past the real render path).
	local actions = {}
	local seen_ids = {}
	local function add_action(action_id)
		if seen_ids[action_id] then
			return
		end
		if #actions >= C.SMALL_MENU_MAX_BUTTONS then
			return
		end
		local spec = self:getActionById(action_id)
		if not spec then
			return
		end
		seen_ids[action_id] = true
		-- Buttons from other plugins show the user's own Button Text when one
		-- is set (see genSmallMenuButtonsMenu > Other plugins); only the
		-- visible text changes, never the id or the action it runs.
		local button_text = spec.short_label or spec.label
		if spec.kind == "external_button" then
			button_text = self:getSmallMenuCustomLabel(action_id) or button_text
		end
		table.insert(actions, {
			text = button_text,
			callback = function()
				plugin:runSmallMenuAction(
					action_id, dict_self, word, review_word,
					dict_close_callback, review_definition, results, boxes)
			end,
		})
	end

	for _, action_id in ipairs(self:getSmallMenuButtonIds()) do
		add_action(action_id)
	end

	if #actions == 0 then
		return false
	end

	local pos_mode = plugin:getPopupPositionMode()
	local dict_anchor_top
	if pos_mode == C.POPUP_POSITION_TOP then
		dict_anchor_top = true
	elseif pos_mode == C.POPUP_POSITION_BOTTOM then
		dict_anchor_top = false
	else
		dict_anchor_top = U.shouldAnchorTop(boxes)
	end

	local popup = FloatingActionMenu:new({
		plugin = plugin,
		anchor_top = not dict_anchor_top,
		boxes = boxes,
		popup_position_mode = pos_mode,
		actions = actions,
		-- Same visual configuration the dictionary card itself reads --
		-- border thickness/color, font family, font size -- so both stay
		-- perfectly in sync with no separate settings of their own.
		style_id = self:getPopupStyle(),
		corner_mode = type(self.getPopupCorners) == "function" and self:getPopupCorners() or nil,
		border_thickness = self:getPopupBorderThickness(),
		border_color = self:getPopupBorderColor(),
		font_size = self:getPopupFontSize(),
		close_callback = function()
			plugin.action_menu_popup = nil
		end,
	})

	if popup.suppressed then
		if type(popup.free) == "function" then
			pcall(popup.free, popup)
		end
		return false
	end

	self.action_menu_popup = popup

	pcall(function()
		FloatingDictAnim.animateShow(popup, false)
	end)

	return true
end

-- Dispatches a small-menu button tap to the plugin's existing native-action
-- handlers. Kept as one place so genSmallMenuButtonsMenu's ids and this
-- dispatch never drift apart, and so showFloatingActionMenuForSelection
-- above doesn't need one hardcoded closure per possible action.
--
-- action_id can come from any of the three sources the small menu is built
-- from (see genSmallMenuButtonsMenu): a plain text-button id from ACTIONS
-- (e.g. ACTION_WIKIPEDIA, ACTION_TRANSLATE, ACTION_VOCABULARY,
-- ACTION_SEARCH_BOOK), a small-menu-only id from SMALL_MENU_ACTIONS
-- ("sm_*"), or an external-plugin id ("ext:*"). This function must handle
-- all three -- previously it compared against SMALL_MENU_ACTION_WIKIPEDIA /
-- SMALL_MENU_ACTION_TRANSLATE / SMALL_MENU_ACTION_WORD_REVIEW /
-- SMALL_MENU_ACTION_SEARCH_BOOK constants which were never defined
-- anywhere (nil), so every one of those branches was dead code and the
-- small menu's Wikipedia/Translate/Save/Search taps silently did nothing
-- (the small menu just closed and the underlying dictionary popup was left
-- in a stale, half-active state -- the "stuck small menu" symptom).
function FloatingDictionary:runSmallMenuAction(action_id, dict_self, word, review_word, dict_close_callback, review_definition, results, boxes)
	-- Wikipedia / Translate need a working connection, same as runAction
	-- above: don't close the small action menu until NetworkMgr:runWhenOnline
	-- confirms we're actually online, so declining the "connect to wifi?"
	-- prompt leaves the menu open instead of vanishing with nothing to show.
	if action_id == C.ACTION_WIKIPEDIA then
		local NetworkMgr = require("ui/network/manager")
		NetworkMgr:runWhenOnline(function()
			if type(self.isFloatingWikipediaEnabled) == "function" and self:isFloatingWikipediaEnabled() then
				local top_frame = self.cascade_history and self.cascade_history[#self.cascade_history]
				self._pending_bridge_ctx = {
					boxes = top_frame and top_frame.boxes or nil,
					cascade_ctx = type(self.captureCascadeContext) == "function" and self:captureCascadeContext() or nil,
					close_callback = dict_close_callback,
				}
			end
			self:closeAllCards(false, true)
			self:lookupWikipedia(dict_self, word, dict_close_callback)
		end)
		return true
	elseif action_id == C.ACTION_TRANSLATE then
		local NetworkMgr = require("ui/network/manager")
		NetworkMgr:runWhenOnline(function()
			if type(self.isFloatingTranslateEnabled) == "function" and self:isFloatingTranslateEnabled() then
				local top_frame = self.cascade_history and self.cascade_history[#self.cascade_history]
				self._pending_bridge_ctx = {
					boxes = top_frame and top_frame.boxes or nil,
					cascade_ctx = type(self.captureCascadeContext) == "function" and self:captureCascadeContext() or nil,
					close_callback = dict_close_callback,
				}
			end
			self:closeAllCards(false, true)
			-- Keep the selection/highlight state around: translating
			-- doesn't consume the selection, and the translation viewer is
			-- a separate popup layered on top, same reasoning as the
			-- footer's own ACTION_TRANSLATE handling in runAction.
			self:translateText(word)
		end)
		return true
	end

	-- External buttons registered by other dictionary plugins (ids of the
	-- form "ext:<key>"). Always executable when explicitly enabled in the
	-- small menu, regardless of SETTING_SHOW_EXTERNAL_BUTTONS on the main bar.
	-- Delegates to runExternalButtonCallback so the plugin reads live
	-- popup/selection context before cards close and highlight cleanup tracks
	-- the opened plugin window via UIManager._window_stack.
	if type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
		self:getExternalActions()
		local action = self:getActionById(action_id)
		if not action or not action.ext_key then
			self:closeActionMenu(true)
			return true
		end
		local ext_specs = self:discoverExternalButtons(
			dict_self, word, results and results[1], 1, results, boxes, nil, true)
		for _, candidate in ipairs(ext_specs) do
			if self:getExternalButtonKey(candidate) == action.ext_key then
				return self:runExternalButtonCallback(dict_self, candidate, false, true, { notify_on_error = true })
			end
		end
		self:closeActionMenu(true)
		return true
	end

	if action_id == C.ACTION_VOCABULARY then
		-- Save only shows a brief toast; keep the dictionary card open when one
		-- is showing so closing it later clears the highlight cleanly. When the
		-- small menu was opened standalone (no dictionary card open), clear the
		-- highlight right after saving while keeping the selection live during save.
		self:closeActionMenu()
		local has_card = (self.current_popup ~= nil)
			or (self.popup_stack ~= nil and #self.popup_stack > 0)
		local result = self:addSelectionToWordReview(review_word or word, review_definition)
		if not has_card then
			self.selection_snapshot = nil
			self:scheduleClearOriginalHighlight(dict_self)
			if dict_close_callback then
				pcall(dict_close_callback)
			end
		end
		return result
	elseif action_id == C.ACTION_COPY then
		self:closeActionMenu()
		local has_card = (self.current_popup ~= nil)
			or (self.popup_stack ~= nil and #self.popup_stack > 0)
		local snap_text = self.selection_snapshot
			and self.selection_snapshot.selected_text
			and self.selection_snapshot.selected_text.text
		local text_to_copy = (type(snap_text) == "string" and U.trim(snap_text) ~= "")
			and snap_text or word
		local result = self:copyTextToClipboard(text_to_copy)
		if not has_card then
			self.selection_snapshot = nil
			self:scheduleClearOriginalHighlight(dict_self)
			if dict_close_callback then
				pcall(dict_close_callback)
			end
		end
		return result
	elseif action_id == C.ACTION_EDIT_WORD then
		self:closeActionMenu(true)
		return self:showEditWordDialog(dict_self, word)
	elseif action_id == C.ACTION_SEARCH_DICT then
		self:closeActionMenu(true)
		return self:showEditWordDialog(dict_self, "", true)
	elseif action_id == C.ACTION_CLOSE_POPUP then
		self:closeActionMenu(true)
		return self:popCard()
	end

	-- Remaining actions open a separate dialog/view or end the lookup
	-- session: close both the small menu and any open dictionary cards
	-- immediately (skip_anim = true) without invoking dict_close_callbacks,
	-- keeping selection_snapshot/sboxes intact for Highlight/Add Note.
	local restore_context
	if action_id == C.ACTION_LOOKUP_HISTORY and type(self.captureCascadeContext) == "function" then
		restore_context = self:captureCascadeContext()
	end
	self:closeAllCards(false, true)

	if action_id == C.ACTION_HIGHLIGHT then
		-- Do not clear the selection before highlighting -- ReaderHighlight
		-- needs the original selected_text/hold_pos to create the annotation.
		return self:highlightSelection(dict_self, dict_close_callback)
	elseif action_id == C.SMALL_MENU_ACTION_ADD_NOTE then
		return self:addNoteForSelection(dict_self, dict_close_callback)
	elseif action_id == C.ACTION_LOOKUP_HISTORY then
		if not restore_context then
			self.selection_snapshot = nil
			self:scheduleClearOriginalHighlight(dict_self)
			if dict_close_callback then
				pcall(dict_close_callback)
			end
		end
		return self:showLookupHistory(dict_self, restore_context)
	elseif action_id == C.ACTION_OPEN_VOCAB then
		self.selection_snapshot = nil
		self:scheduleClearOriginalHighlight(dict_self)
		if dict_close_callback then
			pcall(dict_close_callback)
		end
		return self:openVocabBuilder()
	elseif action_id == C.ACTION_SETTINGS then
		self.selection_snapshot = nil
		self:scheduleClearOriginalHighlight(dict_self)
		if dict_close_callback then
			pcall(dict_close_callback)
		end
		return self:onFloatDictOpenMenu()
	elseif action_id == C.ACTION_SEARCH_BOOK then
		self.selection_snapshot = nil
		self:clearOriginalHighlight(dict_self)
		self:clearSelection()
		if dict_close_callback then
			pcall(dict_close_callback)
		end
		return self:showSearchDialog(word)
	end

	return true
end

-- Best-effort "context" for a word about to be saved to Word Review: the
-- sentence-ish snippet of surrounding text it was selected from, so the
-- management screen (wordreview.lua:showManageWordsScreen) can later show
-- the user *where* they saw this word, not just the word itself.
--
-- Relies on self.selection_snapshot already being populated (it always is
-- by the time this runs -- see rememberSelection, called earlier in both
-- the normal single-word lookup flow and showFloatingActionMenuForSelection)
-- for the selection's pos0/pos1, and on the document's own
-- getSelectedWordContext (implemented by both CreDocument/epub and
-- PdfDocument, see credocument.lua/pdfdocument.lua) to fetch the words
-- immediately before/after it. Deliberately word-count-based rather than
-- true sentence-boundary detection, which KOReader only exposes for rolling
-- (epub-like) documents -- this simpler approach works the same way for
-- every document type the dictionary itself supports.
--
-- Returns a plain trimmed string, or nil if no context could be captured
-- (no live selection position, unsupported document type, or the lookup
-- failed for any reason) -- callers must treat a missing context as normal,
-- not as an error, since plenty of legitimate saves (e.g. a fallback/typed
-- lookup with no real text selection behind it) have none to give.

function FloatingDictionary:getSelectionContext(word)
	local snapshot = self.selection_snapshot
	local selected_text = snapshot and snapshot.selected_text
	if not selected_text or not selected_text.pos0 or not selected_text.pos1 then
		return nil
	end

	local document = self.ui and self.ui.document
	if not document or type(document.getSelectedWordContext) ~= "function" then
		return nil
	end

	local ok, prev_context, next_context = pcall(function()
		return document:getSelectedWordContext(
			word, C.WORD_REVIEW_CONTEXT_SEARCH_WORDS, selected_text.pos0, selected_text.pos1, true)
	end)
	if not ok then
		return nil
	end

	prev_context = U.trim(prev_context or "")
	next_context = U.trim(next_context or "")

	prev_context = U.trim(U.trimContextToSentenceStart(prev_context))
	next_context = U.trim(U.trimContextToSentenceEnd(next_context))

	local parts = {}
	if prev_context ~= "" then table.insert(parts, prev_context) end
	table.insert(parts, word)
	if next_context ~= "" then table.insert(parts, next_context) end

	-- Collapse whatever whitespace/line-break runs crengine/mupdf may have
	-- left in the extracted text (they're not meant to be word-wrapped
	-- prose at this point, just concatenated fragments).
	local context = table.concat(parts, " "):gsub("%s+", " ")
	context = U.trim(context)
	if context == "" then
		return nil
	end

	if #context > C.WORD_REVIEW_CONTEXT_MAX_CHARS then
		context = U.truncateUtf8(context, C.WORD_REVIEW_CONTEXT_MAX_CHARS) .. "…"
	end

	return context
end

-- Manually saves one word, sending it to this book's Word Review list (see
-- wordreview.lua), the Vocabulary Builder plugin's own database (see
-- mirrorWordToVocabBuilder), or both, according to the user's configured
-- save destination (see FloatingDictionary:getSaveDestination above -- set
-- only via the settings menu, e.g. WordReview:genMenu's "Save destination"
-- entry, never asked interactively here). This is the ONLY save action
-- exposed anywhere in the UI (small menu's "Save" button, footer's "Save
-- for review" button); which store(s) it actually reaches depends solely on
-- that setting.
--
-- Removes the on-page mark once saved (see releaseSavedSelection) but does not
-- invoke dict_close_callback: saving shouldn't end the current lookup session.
function FloatingDictionary:addSelectionToWordReview(word, definition_hint)
	word = U.trim(word or "")
	if word == "" then
		return self:notify(_("Nothing to save."))
	end

	-- If the card was opened without going through showDict (e.g. direct
	-- Translate/Wikipedia from a selection), snapshot the live selection
	-- before releaseSavedSelection() clears it so Highlight, Add Note,
	-- external plugins, and a second Save keep working.
	if not self.selection_snapshot then
		local live = self:getActiveHighlight()
		if live and (live.selected_text or live.hold_pos) then
			self:rememberSelection()
		else
			self:seedSelectionSnapshot()
		end
	end

	-- A previous save already removed the on-screen mark (see
	-- releaseSavedSelection below): put the selection back from the snapshot
	-- so Vocabulary Builder still gets this word's surrounding context.
	pcall(function()
		self:restoreSelection()
	end)

	local destination = self:getSaveDestination()
	local want_word_review = destination ~= C.SAVE_DESTINATION_VOCAB_BUILDER
	local want_vocab_builder = destination ~= C.SAVE_DESTINATION_WORD_REVIEW

	-- Best-effort: a failure to capture context must never block saving the
	-- word itself, so this is deliberately its own pcall, separate from the
	-- recordLookup one below.
	local ok_context, context = pcall(function()
		return self:getSelectionContext(word)
	end)
	if not ok_context then
		context = nil
	end

	local saved_to_word_review = false
	if want_word_review then
		local ok, err = pcall(function()
			WordReview:recordLookup(self, word, context)
		end)
		if ok then
			saved_to_word_review = true
		else
			logger.warn("FloatingDictionary: addSelectionToWordReview failed:", err)
		end
	end

	-- Mirror into Vocabulary Builder, silently: best-effort and purely
	-- additive, so an absent/failing vocab builder plugin never turns a
	-- successful Word Review save into an error for the user.
	local saved_to_vocab_builder = false
	if want_vocab_builder then
		saved_to_vocab_builder = self:mirrorWordToVocabBuilder(word)
	end

	-- Both destinations have read the selection by now.
	self:releaseSavedSelection()

	if not saved_to_word_review and not saved_to_vocab_builder then
		return self:notify(_("Could not save word for review."))
	end

	-- A single combined notification, worded to match exactly what landed
	-- where, since from the user's point of view this is one save action.
	if saved_to_word_review and saved_to_vocab_builder then
		return self:notify(T(_("Added \"%1\" to Word Review and Vocabulary Builder."), word))
	elseif saved_to_vocab_builder then
		return self:notify(T(_("Added \"%1\" to Vocabulary Builder."), word))
	end

	return self:notify(T(_("Added \"%1\" to Word Review."), word))
end

-- Removes the temporary mark from the page as soon as a word has been saved,
-- however the card (or Vocabulary Builder's own dialog) is dismissed later.
-- A selection left alive keeps hold_pos set, so the next tap on the page
-- re-runs the lookup instead of doing nothing. selection_snapshot is kept:
-- Highlight and Add Note restore the selection from it.
function FloatingDictionary:releaseSavedSelection()
	local snapshot = self.selection_snapshot
	local highlight = (snapshot and snapshot.highlight) or (self.ui and self.ui.highlight)
	if not highlight then
		return
	end
	local cleared = false
	if type(highlight.clear) == "function" then
		local ok, res = pcall(highlight.clear, highlight)
		cleared = ok and res == true
	end
	if not cleared then
		highlight.selected_text = nil
		local dirty_target = highlight.dialog or (self.ui and self.ui.dialog) or self.ui
		if dirty_target and type(UIManager.setDirty) == "function" then
			pcall(UIManager.setDirty, UIManager, dirty_target, "ui")
		end
	end
end

-- Silently records a real dictionary lookup into Word Review when the user has
-- enabled WordReview's opt-in "Auto-save looked-up words" setting. Deliberately
-- does NOT mirror to KOReader's Vocabulary Builder (which already has its own
-- independent "Auto add new words" toggle on ReaderDictionary's WordLookedUp
-- event) and never surfaces errors or toasts during normal reading.
function FloatingDictionary:maybeAutoSaveLookup(word, results, is_root_selection)
	if not WordReview:isAutoSaveEnabled() then
		return false
	end

	-- Skip lookups triggered from inside KOReader's Vocabulary Builder review
	-- list so reviewing existing vocabulary never pollutes the current book's
	-- Word Review history.
	if self.ui and self.ui.vocabbuilder and self.ui.vocabbuilder.widget then
		return false
	end

	-- Ignore no-result placeholder and synthetic X-Ray entries so failed or
	-- narrative entity lookups are never auto-saved.
	local has_real_result = false
	if type(results) == "table" then
		for _, entry in ipairs(results) do
			if entry and not entry.no_result and not entry._is_xray then
				has_real_result = true
				break
			end
		end
	end
	if not has_real_result then
		return false
	end

	local review_word = word
	if type(self.getResolvedLookupWord) == "function" then
		local ok_resolve, resolved = pcall(function()
			return self:getResolvedLookupWord(word, results)
		end)
		if ok_resolve and type(resolved) == "string" and resolved ~= "" then
			review_word = resolved
		end
	end
	review_word = U.trim(review_word or "")
	if review_word == "" then
		return false
	end

	-- Only capture surrounding book context for root selections (a cascaded
	-- lookup inside a definition card would otherwise inherit the root word's
	-- book sentence).
	local context = nil
	if is_root_selection then
		local ok_ctx, captured = pcall(function()
			return self:getSelectionContext(review_word)
		end)
		if ok_ctx then
			context = captured
		end
	end

	local ok, err = pcall(function()
		WordReview:recordLookup(self, review_word, context)
	end)
	if not ok then
		logger.warn("FloatingDictionary: auto-save to Word Review failed:", err)
		return false
	end
	return true
end

-- Computes the vertical offset (y) for the compact Edit note dialog inside
-- the area above the virtual keyboard (avail_h = screen_height - kb_h).
-- Avoids covering the selected word whenever space permits.
local function computeNoteDialogY(sel_boxes, avail_h, frame_h, pos_mode, min_y, gap)
	min_y = math.max(0, min_y or 0)
	gap = math.max(0, gap or 0)
	local max_y = avail_h - frame_h - gap
	if frame_h >= avail_h or max_y < min_y then
		return math.max(0, math.floor((avail_h - frame_h) / 2))
	end
	if pos_mode == C.POPUP_POSITION_TOP or pos_mode == C.POPUP_POSITION_SCREEN_EDGE then
		return min_y
	end
	if pos_mode == C.POPUP_POSITION_CENTER then
		return math.max(min_y, math.min(max_y, math.floor((avail_h - frame_h) / 2)))
	end
	if pos_mode == C.POPUP_POSITION_BOTTOM then
		return max_y
	end

	local sel_top, sel_bottom
	for _, box in ipairs(sel_boxes or {}) do
		if type(box) == "table" and type(box.y) == "number" and type(box.h) == "number" and box.h > 0 then
			local y0, y1 = box.y, box.y + box.h
			sel_top = sel_top and math.min(sel_top, y0) or y0
			sel_bottom = sel_bottom and math.max(sel_bottom, y1) or y1
		end
	end
	if not (sel_top and sel_bottom) then
		return min_y
	end

	local top_candidate = sel_top - gap - frame_h
	local bottom_candidate = sel_bottom + gap
	local fits_top = top_candidate >= min_y
	local fits_bottom = bottom_candidate + frame_h <= avail_h - gap

	if fits_top and fits_bottom then
		if (avail_h - sel_bottom) >= sel_top then
			return bottom_candidate
		end
		return top_candidate
	elseif fits_bottom then
		return bottom_candidate
	elseif fits_top then
		return top_candidate
	end

	-- Neither side fits without touching the selection: anchor to whichever
	-- side has more free space above the virtual keyboard.
	if sel_top >= (avail_h - sel_bottom) then
		return min_y
	end
	return max_y
end

-- Resolves screen-space selection boxes for positioning the Edit note dialog.
-- Prefers snapshotted sboxes; falls back to PDF anno.pboxes only when they
-- can be converted to screen coordinates via view:pageToScreenTransform.
local function resolveNoteBoxes(sel_boxes, highlight, anno)
	if type(sel_boxes) == "table" and #sel_boxes > 0 then
		return sel_boxes
	end
	local pboxes = anno and anno.pboxes
	local view = highlight and highlight.view
	if type(pboxes) == "table" and #pboxes > 0
		and anno.page ~= nil
		and view and type(view.pageToScreenTransform) == "function" then
		local out = {}
		for _, box in ipairs(pboxes) do
			local ok, sbox = pcall(function()
				return view:pageToScreenTransform(anno.page, box)
			end)
			if ok and type(sbox) == "table" then
				out[#out + 1] = sbox
			end
		end
		if #out > 0 then
			return out
		end
	end
	return nil
end

-- Compact replacement for KOReader's full-height
-- BookmarkBrowser:editBookmarkNote dialog. Keeps the dialog and its buttons
-- above the virtual keyboard while reusing KOReader's standard highlight,
-- bookmark, PDF annotation, and AnnotationsModified APIs.
function FloatingDictionary:showCompactNoteDialog(highlight, index, is_new_note, new_note, sel_boxes)
	local ui = highlight and highlight.ui
	local anno = ui and ui.annotation and ui.annotation.annotations and ui.annotation.annotations[index]
	if not anno then
		return false
	end

	local CenterContainer = require("ui/widget/container/centercontainer")
	local Geom = require("ui/geometry")
	local TopContainer = require("ui/widget/container/topcontainer")
	local VerticalGroup = require("ui/widget/verticalgroup")
	local VerticalSpan = require("ui/widget/verticalspan")
	local Screen = Device.screen

	local sw, sh = Screen:getWidth(), Screen:getHeight()
	local dialog_width = math.floor(sw * 0.88)
	local text_height = math.max(
		Screen:scaleBySize(96),
		math.min(Screen:scaleBySize(150), math.floor(sh * 0.22))
	)
	local top_margin = Screen:scaleBySize(18)
	local word_gap = Screen:scaleBySize(10)

	-- Read raw setting so Kindle style users still get smart near-word
	-- positioning for notes instead of getPopupPositionMode()'s screen_edge clamp.
	local raw_pos = G_reader_settings and G_reader_settings:readSetting(C.SETTING_POPUP_POSITION_MODE)
	local pos_mode = (type(raw_pos) == "string" and C.VALID_POPUP_POSITION_MODES[raw_pos])
		and raw_pos
		or C.POPUP_POSITION_NEAR_WORD
	local boxes = resolveNoteBoxes(sel_boxes, highlight, anno)

	local old_type = anno.drawer and (anno.note and "note" or "highlight") or "bookmark"
	local page_str = ui.bookmark and type(ui.bookmark.getBookmarkPageString) == "function"
		and ui.bookmark:getBookmarkPageString(anno.page)
		or nil
	local initial_text = anno.note
	if new_note then
		initial_text = initial_text and (initial_text .. "\n\n" .. new_note) or new_note
	end

	local DialogClass = InputDialog
	if type(InputDialog.extend) == "function" then
		DialogClass = InputDialog:extend({})
		function DialogClass.init(dlg, ...)
			InputDialog.init(dlg, ...)
			local frame = dlg.movable or dlg.dialog_frame
			if not frame then
				return
			end
			local kb_h = (dlg.keyboard_visible and dlg._input_widget and type(dlg._input_widget.getKeyboardDimen) == "function")
				and dlg._input_widget:getKeyboardDimen().h
				or 0
			local avail_h = math.max(0, dlg.screen_height - kb_h)
			local frame_h = frame:getSize().h
			if dlg._note_fitted_avail_h ~= avail_h
				and avail_h > 0
				and frame_h > avail_h
				and type(dlg.text_height) == "number" then
				local min_text_h = Screen:scaleBySize(48)
				local shrunk_h = math.max(min_text_h, dlg.text_height - (frame_h - avail_h) - Screen:scaleBySize(4))
				if shrunk_h < dlg.text_height then
					dlg._note_fitted_avail_h = avail_h
					dlg.text_height = shrunk_h
					dlg.orig_text_height = shrunk_h
					return DialogClass.init(dlg, ...)
				end
			end
			local top_pad = computeNoteDialogY(boxes, avail_h, frame_h, pos_mode, top_margin, word_gap)
			dlg[1] = TopContainer:new({
				dimen = Geom:new({ w = dlg.screen_width, h = avail_h }),
				VerticalGroup:new({
					align = "center",
					VerticalSpan:new({ width = top_pad }),
					CenterContainer:new({
						dimen = Geom:new({ w = dlg.screen_width, h = frame_h }),
						frame,
					}),
				}),
			})
		end
	end

	local dialog
	dialog = DialogClass:new({
		title = _("Edit note"),
		description = page_str and T(_("Page %1"), page_str) or nil,
		input = initial_text or "",
		width = dialog_width,
		text_height = text_height,
		allow_newline = true,
		add_scroll_buttons = true,
		use_available_height = false,
		buttons = {
			{
				{
					text = _("Cancel"),
					id = "close",
					callback = function()
						UIManager:close(dialog)
						if is_new_note then
							if type(highlight.deleteHighlight) == "function" then
								highlight:deleteHighlight(index)
							elseif ui.bookmark and type(ui.bookmark.removeItemByIndex) == "function" then
								ui.bookmark:removeItemByIndex(index)
								UIManager:setDirty(highlight.dialog or ui.dialog, "ui")
							end
						end
					end,
				},
				{
					text = _("Paste"),
					enabled = anno.text ~= nil and anno.text ~= "",
					callback = function()
						if anno.text and anno.text ~= "" and dialog.addTextToInput then
							dialog:addTextToInput(anno.text)
						end
					end,
				},
				{
					text = _("Save"),
					is_enter_default = true,
					callback = function()
						local value = dialog:getInputText()
						value = value ~= "" and value or nil
						UIManager:close(dialog)
						anno.note = value
						local new_type = anno.drawer and (anno.note and "note" or "highlight") or "bookmark"
						local type_changed = old_type ~= new_type
						local datetime_updated
						if old_type ~= "bookmark" and type(highlight.writePdfAnnotation) == "function" then
							highlight:writePdfAnnotation("content", anno, value or "")
						end
						if old_type ~= "bookmark" and type_changed and ui.handleEvent then
							if old_type == "highlight" then
								ui:handleEvent(Event:new("AnnotationsModified", { anno, nb_highlights_added = -1, nb_notes_added = 1 }))
							else
								ui:handleEvent(Event:new("AnnotationsModified", { anno, nb_highlights_added = 1, nb_notes_added = -1 }))
							end
							if highlight.view and highlight.view.highlight and highlight.view.highlight.note_mark then
								UIManager:setDirty(highlight.dialog or ui.dialog, "ui")
							end
							datetime_updated = true
						end
						if not datetime_updated and ui.handleEvent then
							ui:handleEvent(Event:new("AnnotationsModified", { anno }))
						end
					end,
				},
			},
		},
	})
	UIManager:show(dialog)
	if dialog.onShowKeyboard then
		dialog:onShowKeyboard()
	end
	return true
end

-- "Add Note" counterpart to the existing highlightSelection above: restores
-- the snapshotted selection and invokes KOReader's native
-- ReaderHighlight:addNote(), temporarily overriding highlight.editNote on the
-- instance (never on the class) so FloatDict's compact top-aligned Edit note
-- dialog opens above the virtual keyboard. Always restores the original
-- editNote on first invocation or if addNote() raises an error.
function FloatingDictionary:seedSelectionSnapshot(ui_highlight)
	local hl = (type(ui_highlight) == "table" and ui_highlight) or (self.ui and self.ui.highlight)
	if not self.selection_snapshot and hl then
		local sel = hl.selected_text or hl.selected_text_backup
		if sel then
			self.selection_snapshot = {
				highlight = hl,
				selected_text = U.copyTable(sel),
				hold_pos = U.copyTable(hl.hold_pos),
				is_word_selection = false,
			}
		end
	end
end

function FloatingDictionary:addNoteForSelection(dict_self, dict_close_callback)
	local highlight = self:restoreSelection(dict_self)

	if not highlight then
		return self:notify(_("No selection to annotate."))
	end

	if not highlight.selected_text
		and highlight.hold_pos
		and type(highlight.highlightFromHoldPos) == "function" then
		pcall(function()
			highlight:highlightFromHoldPos()
		end)
	end

	if not (highlight.selected_text and highlight.selected_text.pos0 and highlight.selected_text.pos1) then
		return self:notify(_("No selection to annotate."))
	end

	if type(highlight.addNote) ~= "function" then
		return self:notify(_("No selection to annotate."))
	end

	local can_compact = type(highlight.editNote) == "function"
		and highlight.ui
		and highlight.ui.annotation
		and highlight.ui.bookmark

	local sel_boxes = highlight.selected_text
		and highlight.selected_text.sboxes
		and U.copyTable(highlight.selected_text.sboxes)
		or nil

	-- Deferred by a tick, same as highlightSelection/lookupWikipedia
	-- elsewhere in this file: calling it synchronously from inside the
	-- showDict callstack can race with KOReader's own hold-release cleanup.
	local has_prompt = G_reader_settings and G_reader_settings:readSetting("highlight_prompt")
	UIManager:scheduleIn(0.05, function()
		local orig_edit_note = rawget(highlight, "editNote")
		local restored = false
		local restoreEditNote
		restoreEditNote = function()
			if not restored then
				restored = true
				highlight.editNote = orig_edit_note
				if type(UIManager.unschedule) == "function" then
					UIManager:unschedule(restoreEditNote)
				end
			end
		end
		if can_compact then
			highlight.editNote = function(hl_self, index, is_new_note, text)
				restoreEditNote()
				if index and self:showCompactNoteDialog(hl_self, index, is_new_note, text, sel_boxes) then
					return
				end
				if orig_edit_note then
					return orig_edit_note(hl_self, index, is_new_note, text)
				elseif type(hl_self.editNote) == "function" then
					return hl_self:editNote(index, is_new_note, text)
				end
			end
			if has_prompt then
				-- Safety timer so an abandoned async prompt never leaves editNote hijacked.
				UIManager:scheduleIn(15, restoreEditNote)
			end
		end

		local ok, err = pcall(function()
			highlight:addNote()
		end)

		self.selection_snapshot = nil
		if dict_close_callback then
			pcall(dict_close_callback)
		end

		if not ok then
			restoreEditNote()
			logger.warn("FloatingDictionary: addNoteForSelection failed:", err)
		elseif not has_prompt then
			-- Without highlight_prompt, ReaderHighlight:showHighlightPrompt invokes
			-- editNote synchronously; restoring here prevents leaking the override
			-- if addNote() returned early without creating a highlight.
			restoreEditNote()
		end
	end)

	return true
end

-- Reader interactions --------------------------------------------------------

function FloatingDictionary:clearOriginalHighlight(dict_self)
	local highlight = dict_self and dict_self.highlight
	if not highlight then
		return
	end

	local ok, clear_id = pcall(function()
		return highlight:getClearId()
	end)

	if ok and clear_id then
		pcall(function()
			highlight:clear(clear_id)
		end)
	else
		pcall(function()
			highlight:clear()
		end)
	end

	dict_self.highlight = nil
end

-- Mirrors KOReader's DictQuickLookup:onClose highlight clear: keeps the
-- looked-up word briefly highlighted (DELAY_CLEAR_HIGHLIGHT_S) so the reader
-- can find their reading position immediately after dismissing the popup.
-- Uses highlight:getClearId() so a fresh selection made before the timer fires
-- is never cleared by a stale timer.
function FloatingDictionary:scheduleClearOriginalHighlight(dict_self, ui_highlight)
	local highlight = (dict_self and dict_self.highlight)
		or (type(ui_highlight) == "table" and ui_highlight or nil)
		or (self.ui and self.ui.highlight)
	if dict_self then
		dict_self.highlight = nil
	end

	local dirty_target = (highlight and highlight.dialog)
		or (dict_self and dict_self.dialog)
		or (self.ui and self.ui.dialog)
		or self.ui

	local function runClear(clear_id)
		local cleared = false
		if highlight and type(highlight.clear) == "function" then
			local ok_c, res = pcall(highlight.clear, highlight, clear_id)
			cleared = ok_c and res == true
		end
		if not cleared and dirty_target and type(UIManager.setDirty) == "function" then
			pcall(UIManager.setDirty, UIManager, dirty_target, "ui")
		end
	end

	local delay = 0
	if G_defaults and type(G_defaults.readSetting) == "function" then
		local ok_d, val = pcall(G_defaults.readSetting, G_defaults, "DELAY_CLEAR_HIGHLIGHT_S")
		if ok_d and type(val) == "number" and val > 0 then
			delay = val
		end
	end

	if highlight and delay > 0 and type(highlight.getClearId) == "function" and type(UIManager.scheduleIn) == "function" then
		local ok_id, clear_id = pcall(highlight.getClearId, highlight)
		if ok_id and clear_id then
			local tracked_id = (highlight.clear_id == clear_id)
			UIManager:scheduleIn(delay, function()
				if tracked_id and highlight.clear_id ~= clear_id then
					return
				end
				runClear(clear_id)
			end)
			return
		end
	end

	runClear(nil)
	self:clearSelection()
end

function FloatingDictionary:clearSelection()
	if self.ui and self.ui.handleEvent then
		pcall(function()
			self.ui:handleEvent(Event:new("ClearSelection"))
		end)
	end
end

function FloatingDictionary:getSearchText(word, result)
	result = result or {}
	local text = word or result.word or ""

	if type(text) == "table" then
		text = text.text or text.word or ""
	end

	text = tostring(text or "")

	if util and util.stripPunctuation then
		local ok, stripped = pcall(function()
			return util.stripPunctuation(text)
		end)

		if ok and stripped and stripped ~= "" then
			text = stripped
		end
	end

	return U.trim(text)
end

function FloatingDictionary:showSearchDialog(search_text)
	search_text = U.trim(search_text)
	if search_text == "" then
		return true
	end

	local function openSearchInput()
		if self.ui and self.ui.search and type(self.ui.search.onShowFulltextSearchInput) == "function" then
			local ok, err = pcall(function()
				self.ui.search:onShowFulltextSearchInput(search_text)
			end)
			if ok then
				return true
			end
			logger.warn("FloatingDictionary: direct search input failed:", err)
		end

		if self.ui and self.ui.handleEvent then
			local ok, err = pcall(function()
				self.ui:handleEvent(Event:new("ShowFulltextSearchInput", search_text))
			end)
			if ok then
				return true
			end
			logger.warn("FloatingDictionary: search input event failed:", err)
		end

		if self.ui and self.ui.search and type(self.ui.search.searchText) == "function" then
			local ok, err = pcall(function()
				self.ui.search:searchText(search_text)
			end)
			if ok then
				return true
			end
			logger.warn("FloatingDictionary: direct search execution failed:", err)
		end

		if self.ui and self.ui.handleEvent then
			local ok, err = pcall(function()
				self.ui:handleEvent(Event:new("ShowSearchDialog", search_text, 0, false, true))
			end)
			if not ok then
				logger.warn("FloatingDictionary: search dialog fallback failed:", err)
			end
		end

		return true
	end

	local ok = pcall(function()
		UIManager:scheduleIn(0.05, openSearchInput)
	end)

	if not ok then
		openSearchInput()
	end

	return true
end


function FloatingDictionary:getActiveHighlight(dict_self)
	-- Depending on the KOReader path that opened the dictionary, the active
	-- ReaderHighlight instance may be stored on ReaderDictionary or only on
	-- the reader UI. Prefer an instance that still has a live selection.
	local candidates = {}
	if dict_self and dict_self.highlight then
		table.insert(candidates, dict_self.highlight)
	end
	if self.ui and self.ui.highlight then
		table.insert(candidates, self.ui.highlight)
	end
	if dict_self and dict_self.ui and dict_self.ui.highlight then
		table.insert(candidates, dict_self.ui.highlight)
	end

	local fallback
	for _, highlight in ipairs(candidates) do
		if highlight then
			if highlight.selected_text or highlight.hold_pos then
				return highlight
			end

			if not fallback
				and (type(highlight.showHighlightPrompt) == "function"
					or type(highlight.lookupWikipedia) == "function") then
				fallback = highlight
			end
		end
	end

	return fallback
end

function FloatingDictionary:rememberSelection(dict_self, is_cascade_step)
	-- A lookup made from inside a card (selected word or cross-reference link)
	-- has no page selection of its own. If Save already cleared the root one,
	-- keep its snapshot.
	local live = self:getActiveHighlight(dict_self)
	if (is_cascade_step or self.pending_cascade_step) and self.selection_snapshot
		and (not live or (not live.selected_text and not live.hold_pos)) then
		return self.selection_snapshot
	end

	local highlight = self:getActiveHighlight(dict_self)
	if not highlight then
		self.selection_snapshot = nil
		return nil
	end

	-- In the dictionary-on-single-word flow, KOReader may later clear the
	-- live selection when the dictionary lookup UI is dismissed. Store a copy
	-- now so the configurable Highlight action can restore it when pressed.
	if not highlight.selected_text
		and highlight.hold_pos
		and type(highlight.highlightFromHoldPos) == "function" then
		pcall(function()
			highlight:highlightFromHoldPos()
		end)
	end

	self.selection_snapshot = {
		highlight = highlight,
		selected_text = U.copyTable(highlight.selected_text),
		hold_pos = U.copyTable(highlight.hold_pos),
		selected_link = U.copyTable(highlight.selected_link),
		is_word_selection = highlight.is_word_selection,
	}

	return self.selection_snapshot
end

function FloatingDictionary:restoreSelection(dict_self)
	local snapshot = self.selection_snapshot
	local highlight = snapshot and snapshot.highlight or self:getActiveHighlight(dict_self)

	if not highlight then
		return nil
	end

	if snapshot then
		if snapshot.selected_text then
			highlight.selected_text = U.copyTable(snapshot.selected_text)
		end
		if snapshot.hold_pos then
			highlight.hold_pos = U.copyTable(snapshot.hold_pos)
		end
		if snapshot.selected_link then
			highlight.selected_link = U.copyTable(snapshot.selected_link)
		end

		-- The original lookup may have been a single-word dictionary lookup.
		-- For the highlight action we need to treat the restored selection as a
		-- highlightable text selection, not as another dictionary lookup trigger.
		highlight.is_word_selection = false
	end

	if not highlight.selected_text
		and highlight.hold_pos
		and type(highlight.highlightFromHoldPos) == "function" then
		pcall(function()
			highlight:highlightFromHoldPos()
		end)
	end

	return highlight
end

function FloatingDictionary:hasHighlightSelection(highlight)
	return highlight and (highlight.selected_text or highlight.hold_pos) ~= nil
end

function FloatingDictionary:notify(message)
	UIManager:show(Notification:new({ text = message }))
	return true
end

function FloatingDictionary:hasClipboard()
	return type(Device.hasClipboard) == "function"
		and Device:hasClipboard() == true
		and type(Device.input) == "table"
		and type(Device.input.setClipboardText) == "function"
end

function FloatingDictionary:copyTextToClipboard(text, success_message)
	if not self:hasClipboard() then
		return self:notify(_("Clipboard not available."))
	end
	local cleaned = type(text) == "string" and text or ""
	if util and type(util.cleanupSelectedText) == "function" then
		cleaned = util.cleanupSelectedText(cleaned)
	else
		cleaned = U.trim(cleaned)
	end
	if cleaned == "" then
		return self:notify(_("No text to copy."))
	end
	Device.input.setClipboardText(cleaned)
	return self:notify(success_message or _("Selection copied to clipboard."))
end

function FloatingDictionary:highlightSelection(dict_self, dict_close_callback)
	local highlight = self:restoreSelection(dict_self)

	if not highlight then
		return self:notify(_("No selection to highlight."))
	end

	if not highlight.selected_text
		and highlight.hold_pos
		and type(highlight.highlightFromHoldPos) == "function" then
		pcall(function()
			highlight:highlightFromHoldPos()
		end)
	end

	if not (highlight.selected_text and highlight.selected_text.pos0 and highlight.selected_text.pos1) then
		return self:notify(_("No selection to highlight."))
	end

	UIManager:scheduleIn(0.05, function()
		local ok, err = pcall(function()
			if type(highlight.showHighlightPrompt) == "function" then
				highlight:showHighlightPrompt(function(...)
					self.selection_snapshot = nil
					if dict_close_callback then
						pcall(dict_close_callback, ...)
					end
				end)
			elseif type(highlight.saveHighlight) == "function" then
				local index = highlight:saveHighlight(true)
				if type(highlight.clear) == "function" then
					highlight:clear()
				end
				self.selection_snapshot = nil
				if dict_close_callback then
					pcall(dict_close_callback, index)
				end
			end
		end)

		if not ok then
			logger.warn("FloatingDictionary: highlight action failed:", err)
		end
	end)

	return true
end

-- Hands the current selection over to KOReader's Wikipedia lookup, then ends
-- this plugin's lookup session (issue #19).
function FloatingDictionary:lookupWikipedia(dict_self, search_text, dict_close_callback)
	local highlight = self:restoreSelection(dict_self)

	-- Guard so this only runs once: fireLookupEvent's own close_callback and
	-- the "couldn't even fire the lookup" fallback below could otherwise both
	-- call it.
	local ended = false
	local function endLookupSession()
		if ended then
			return
		end
		ended = true
		self.selection_snapshot = nil
		-- Both calls are idempotent: dict_self.highlight and `highlight`
		-- are normally the same ReaderHighlight instance.
		self:clearOriginalHighlight(dict_self)
		if highlight and type(highlight.clear) == "function" then
			pcall(function()
				highlight:clear()
			end)
		end
		self:clearSelection()
		if dict_close_callback then
			pcall(dict_close_callback)
		end
	end

	-- Fires the same "LookupWikipedia" event KOReader's own DictQuickLookup
	-- fires (word, is_sane, box, get_fullpage, forced_lang, dict_close_callback)
	-- -- crucially with our own close callback threaded through as the 6th
	-- argument, instead of calling ReaderHighlight:lookupWikipedia() (which
	-- has no close_callback parameter at all) or firing the event with just
	-- a word. ReaderWikipedia only calls that callback once the Wikipedia
	-- popup itself is closed by the user, so the highlight/selection now
	-- stays until then instead of being cleared the instant Wikipedia opens
	-- -- fixes github issue #19 (word still highlighted after closing
	-- Wikipedia, and a stray new floating dictionary popup on top of it).
	local function fireLookupEvent(word, box)
		word = U.trim(word)
		if word == "" or not (self.ui and self.ui.handleEvent) then
			return false
		end
		self.ui:handleEvent(Event:new("LookupWikipedia", word, false, box, false, nil, endLookupSession))
		return true
	end

	if highlight and self:hasHighlightSelection(highlight) then
		if not highlight.selected_text
			and highlight.hold_pos
			and type(highlight.highlightFromHoldPos) == "function" then
			pcall(function()
				highlight:highlightFromHoldPos()
			end)
		end

		local selected = highlight.selected_text
		local word = selected and selected.text or search_text
		if type(word) == "string" then
			word = util.cleanupSelectedText(word)
		end
		local box = selected and selected.sboxes

		if fireLookupEvent(word, box) then
			return true
		end
		-- Couldn't build a query from the restored selection; fall through to
		-- the plain search_text path below.
	end

	if fireLookupEvent(search_text, nil) then
		return true
	end

	endLookupSession()
	return self:notify(_("No selection to look up."))
end

-- Translates the looked-up word/phrase using KOReader's own built-in
-- translator (frontend/ui/translator.lua). This is a core module present in
-- every KOReader install -- not a separate plugin file -- so there is
-- nothing extra to import: it already knows the user's configured source/
-- target languages (Settings > Dictionary/Translation > Translate settings,
-- the same menu the stock "Translate" button in the original dictionary
-- popup uses), and shows its results in KOReader's own translation viewer
-- popup layered on top of this one.
function FloatingDictionary:translateText(search_text)
	search_text = U.trim(search_text)
	if search_text == "" then
		return self:notify(_("No text to translate."))
	end

	local ok, err = pcall(function()
		local Translator = require("ui/translator")
		-- (text, detailed_view, source_lang, target_lang, from_highlight, index)
		-- Leaving source/target nil makes it fall back to the user's saved
		-- translator_from_language / translator_to_language settings.
		Translator:showTranslation(search_text, true, nil, nil, false)
	end)

	if not ok then
		logger.warn("FloatingDictionary: translate action failed:", err)
		return self:notify(_("Could not translate this word."))
	end

	return true
end

-- Opens an InputDialog pre-filled with the looked-up word so the user can
-- remove diacritics or adjust letters and re-run the dictionary lookup.
-- Also surfaces "Find in definition" (when a floating card is open) and
-- "Search with preset" (when KOReader dictionary presets are configured),
-- matching the conveniences in KOReader's default dictionary dialog.
-- Leaving the dialog via Cancel keeps the current floating card open.
-- plain = true: bare "Search dictionary" box (no Find in definition / preset
-- rows), opened empty with the keyboard ready.
function FloatingDictionary:showEditWordDialog(dict_self, word, plain)
	local initial_word = type(word) == "string" and U.trim(word) or ""
	local dialog
	local buttons = {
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
					local edited = U.trim(dialog:getInputText())
					if edited == "" then
						return
					end
					UIManager:close(dialog)
					self:lookupSelectedWord(dict_self, edited)
				end,
			},
		},
	}

	local extra_row = {}
	local active_popup = not plain and self.current_popup or nil
	if active_popup and type(active_popup.searchInDefinition) == "function" then
		table.insert(extra_row, {
			text = _("Find in definition"),
			callback = function()
				local needle = U.trim(dialog:getInputText())
				if needle == "" then
					return
				end
				UIManager:close(dialog)
				local found = active_popup:searchInDefinition(needle)
				if not found then
					local ok_im, InfoMessage = pcall(require, "ui/widget/infomessage")
					if ok_im and InfoMessage then
						UIManager:show(InfoMessage:new({
							text = T(_("No matches for '%1' were found."), needle),
							timeout = 2,
						}))
					end
				end
			end,
		})
	end

	local rd = dict_self or (self.ui and self.ui.dictionary)
	local preset_names
	if rd and rd.preset_obj and type(rd.buildPreset) == "function" and type(rd.loadPreset) == "function" then
		local ok_p, Presets = pcall(require, "ui/presets")
		if ok_p and Presets and type(Presets.getPresets) == "function" then
			local ok_names, names = pcall(Presets.getPresets, rd.preset_obj)
			if ok_names and type(names) == "table" and #names > 0 then
				preset_names = names
			end
		end
	end

	if preset_names and not plain then
		table.insert(extra_row, {
			text = _("Search with preset"),
			callback = function()
				local edited = U.trim(dialog:getInputText())
				if edited == "" then
					return
				end
				local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
				if not ok_bd or not ButtonDialog then
					return
				end
				local current_dict_state = rd:buildPreset()
				local button_dialog
				local dialog_buttons = {}
				for _, preset_name in ipairs(preset_names) do
					table.insert(dialog_buttons, {
						{
							align = "left",
							text = preset_name,
							callback = function()
								local preset = rd.preset_obj and rd.preset_obj.presets and rd.preset_obj.presets[preset_name]
								if preset then
									rd:loadPreset(preset, true)
								end
								UIManager:close(button_dialog)
								UIManager:close(dialog)
								local function restorePreset()
									rd._floatingdictionary_preset_lookup_active = nil
									if current_dict_state then
										pcall(rd.loadPreset, rd, current_dict_state, true)
									end
								end
								rd._floatingdictionary_preset_lookup_active = true
								if self.ui and self.ui.handleEvent then
									local ok_ev = pcall(
										self.ui.handleEvent,
										self.ui,
										Event:new("LookupWord", edited, true, nil, nil, nil, restorePreset)
									)
									if not ok_ev then
										restorePreset()
									end
								else
									self:lookupSelectedWord(rd, edited)
									restorePreset()
								end
							end,
						},
					})
				end
				button_dialog = ButtonDialog:new({
					buttons = dialog_buttons,
					shrink_unneeded_width = true,
				})
				if dialog.onCloseKeyboard then
					dialog:onCloseKeyboard()
				end
				UIManager:show(button_dialog)
			end,
		})
	end

	if #extra_row > 0 then
		table.insert(buttons, extra_row)
	end

	dialog = InputDialog:new({
		title = plain and _("Search dictionary") or _("Edit word"),
		input = initial_word,
		input_hint = _("Enter word to look up"),
		buttons = buttons,
	})
	UIManager:show(dialog)
	if dialog.onShowKeyboard then
		dialog:onShowKeyboard()
	end
	return true
end

-- Opens KOReader's dictionary lookup history (same data and page as
-- Menu > Dictionary lookup history) without touching the keyboard.
function FloatingDictionary:showLookupHistory(dict_self, restore_context)
	local ok, history = pcall(function()
		local DataStorage = require("datastorage")
		local LuaData = require("luadata")
		return LuaData:open(DataStorage:getSettingsDir() .. "/lookup_history.lua", "LookupHistory")
	end)
	local entries = ok and history and history:readSetting("lookup_history")
	if type(entries) ~= "table" or #entries == 0 then
		if restore_context and type(self.restoreCascadeContext) == "function" then
			self:restoreCascadeContext(restore_context, false)
		end
		return self:notify(_("No lookup history yet."))
	end
	local KeyValuePage = require("ui/widget/keyvaluepage")
	local kv_pairs, previous_title = {}, nil
	local selected_entry = false
	for i = #entries, 1, -1 do
		local value = entries[i]
		if value.book_title ~= previous_title then
			table.insert(kv_pairs, { (value.book_title or "") .. ":", "" })
		end
		previous_title = value.book_title
		table.insert(kv_pairs, {
			os.date("%Y-%m-%d %H:%M:%S", value.time or 0),
			value.word,
			callback = function()
				selected_entry = true
				self:lookupSelectedWord(dict_self, value.word)
			end,
		})
	end
	UIManager:show(KeyValuePage:new({
		title = _("Dictionary lookup history"),
		value_overflow_align = "right",
		kv_pairs = kv_pairs,
		close_callback = function()
			if not selected_entry and restore_context and type(self.restoreCascadeContext) == "function" then
				UIManager:nextTick(function()
					if selected_entry then
						return
					end
					-- Mark the whole screen dirty before redrawing the card so
					-- KeyValuePage's top header does not linger on e-ink.
					UIManager:setDirty("all", "ui")
					self:restoreCascadeContext(restore_context, false)
				end)
			end
		end,
	}))
	return true
end

-- Opens the Vocabulary Builder list. Unlike "Save for review", saves nothing.
function FloatingDictionary:openVocabBuilder()
	if not self:hasVocabBuilder() or not (self.ui and self.ui.handleEvent) then
		return self:notify(_("Vocabulary Builder is not available. Enable the plugin first."))
	end
	self.ui:handleEvent(Event:new("ShowVocabBuilder"))
	return true
end

function FloatingDictionary:runAction(action_id, dict_self, search_text, dict_close_callback, definition_text)
	-- Edit word opens an InputDialog on top of the current card without
	-- ending the lookup session; cancelling leaves the card intact, and
	-- confirming runs a new lookup through lookupSelectedWord.
	if action_id == C.ACTION_EDIT_WORD then
		return self:showEditWordDialog(dict_self, search_text)
	elseif action_id == C.ACTION_SEARCH_DICT then
		return self:showEditWordDialog(dict_self, "", true)
	elseif action_id == C.ACTION_CLOSE_POPUP then
		return self:popCard()
	elseif action_id == C.ACTION_VOCABULARY then
		-- Keep the dictionary card open (consistent with Classic/Kobo footer
		-- and Small Menu) so closing the card later clears the highlight
		-- cleanly instead of leaving the word stuck highlighted on the page.
		-- Close the Small Menu so it does not float behind any Vocabulary
		-- Builder confirmation dialog (e.g. "Vocabulary exists").
		self:closeActionMenu()
		return self:addSelectionToWordReview(search_text, definition_text)
	elseif action_id == C.ACTION_COPY then
		self:closeActionMenu()
		return self:copyTextToClipboard(search_text)
	end

	-- The card that triggered this was already closed by onActionButton;
	-- any cards still stacked underneath it are no longer needed either,
	-- since choosing an action (Highlight, Wikipedia, Search, ...) ends the
	-- whole lookup session. Their own dict_close_callbacks are skipped since
	-- dict_close_callback (this action's own) is about to run instead.
	local function proceed()
		local restore_context
		if action_id == C.ACTION_LOOKUP_HISTORY and type(self.captureCascadeContext) == "function" then
			restore_context = self:captureCascadeContext()
		end
		if (action_id == C.ACTION_WIKIPEDIA and type(self.isFloatingWikipediaEnabled) == "function" and self:isFloatingWikipediaEnabled())
			or (action_id == C.ACTION_TRANSLATE and type(self.isFloatingTranslateEnabled) == "function" and self:isFloatingTranslateEnabled()) then
			local top_frame = self.cascade_history and self.cascade_history[#self.cascade_history]
			self._pending_bridge_ctx = {
				boxes = top_frame and top_frame.boxes or nil,
				cascade_ctx = type(self.captureCascadeContext) == "function" and self:captureCascadeContext() or nil,
				close_callback = dict_close_callback,
			}
		end
		self:closeAllCards(false, action_id == C.SMALL_MENU_ACTION_ADD_NOTE or action_id == C.ACTION_HIGHLIGHT)

		if action_id == C.ACTION_HIGHLIGHT then
			-- Do not clear the selection before highlighting. ReaderHighlight
			-- needs the original selected_text/hold_pos to create the
			-- annotation.
			return self:highlightSelection(dict_self, dict_close_callback)
		elseif action_id == C.SMALL_MENU_ACTION_ADD_NOTE then
			-- Do not clear the selection before adding a note. ReaderHighlight
			-- needs the original selected_text/hold_pos to create the annotation.
			return self:addNoteForSelection(dict_self, dict_close_callback)
		elseif action_id == C.ACTION_WIKIPEDIA then
			return self:lookupWikipedia(dict_self, search_text, dict_close_callback)
		elseif action_id == C.ACTION_LOOKUP_HISTORY then
			return self:showLookupHistory(dict_self, restore_context)
		elseif action_id == C.ACTION_OPEN_VOCAB then
			self.selection_snapshot = nil
			self:scheduleClearOriginalHighlight(dict_self)
			if dict_close_callback then
				pcall(dict_close_callback)
			end
			return self:openVocabBuilder()
		elseif action_id == C.ACTION_SETTINGS then
			self.selection_snapshot = nil
			self:scheduleClearOriginalHighlight(dict_self)
			if dict_close_callback then
				pcall(dict_close_callback)
			end
			return self:onFloatDictOpenMenu()
		elseif action_id == C.ACTION_TRANSLATE then
			-- Keep the selection/highlight state around, same reasoning as
			-- ACTION_VOCABULARY: translating doesn't consume the selection,
			-- and the translation viewer is a separate popup layered on top.
			return self:translateText(search_text)
		end

		-- Default: fulltext search in the book.
		self.selection_snapshot = nil
		self:clearOriginalHighlight(dict_self)
		self:clearSelection()
		if dict_close_callback then
			pcall(dict_close_callback)
		end
		return self:showSearchDialog(search_text)
	end

	-- Wikipedia and Translate are the only two actions here that need a
	-- working connection. Gate them behind NetworkMgr:runWhenOnline so the
	-- card (and any cards stacked under it) is only closed once the lookup
	-- can actually happen. If wifi is off and the user says "no" to the
	-- "connect to wifi?" prompt NetworkMgr shows, `proceed` above is simply
	-- never called -- so this card stays open with the word still selected,
	-- instead of closing while leaving the word marked with no dictionary
	-- popup to show for it.
	if action_id == C.ACTION_WIKIPEDIA or action_id == C.ACTION_TRANSLATE then
		local NetworkMgr = require("ui/network/manager")
		NetworkMgr:runWhenOnline(proceed)
		return true
	end

	return proceed()
end

end

return M
