local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

-- Load plugin-local modules directly from this plugin's directory and cache
-- them under a plugin-scoped package.loaded key so generic filenames like
-- "updater", "l10n", or "engine" cannot collide with other installed plugins
-- (e.g. AI_Dictionary.koplugin also ships an updater.lua).
local PLUGIN_DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*/)") or ""
local function requireLocal(name)
	local key = "floatingdictionary." .. name
	if package.loaded[key] == nil then
		package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
	end
	return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = requireLocal

local C = requireLocal("modules/constants")
local L10n = requireLocal("l10n")
local _ = L10n.gettext
local T = require("ffi/util").template
-- OTA updater: checks GitHub Releases for a newer version and installs it.
local Updater = requireLocal("updater")
-- About screen (logo, credits to the original author, copyright, repo URL).
local About = requireLocal("about")
-- WordReview: "Palabra recordada" -- per-book spaced-repetition-style word
-- review shown automatically when a book is opened.
local WordReview = requireLocal("wordreview")

-- Load-time patches (idempotent once per app run, preserving exact init order):
-- 1. Embedded page-turn wipe animation (UIManager._repaint / Screen)
requireLocal("modules/animation")
-- 2. Embedded fancy highlight styles (ReaderHighlight / ReaderView.drawHighlightRect)
local HighlightStyles = requireLocal("modules/highlight_styles")

local FloatingDictionary = WidgetContainer:extend({
	name = "floatingdictionary",
	-- Item 16: the plugin now also loads with no book open (e.g. from the
	-- file browser), so it can offer a small "Word Review" / "Manage saved
	-- words" menu there -- see addToMainMenu below, which shows a much
	-- simpler menu in that case, and init(), which skips all the
	-- reader-only patching when there's no document to patch against.
	is_doc_only = false,
})

-- Attach domain modules onto FloatingDictionary in strict topological order.
HighlightStyles.attach(FloatingDictionary)
requireLocal("modules/fastdict").attach(FloatingDictionary)
requireLocal("modules/dictionaries").attach(FloatingDictionary)
requireLocal("modules/external_plugins").attach(FloatingDictionary)
requireLocal("modules/appearance_settings").attach(FloatingDictionary)
local ButtonSettings = requireLocal("modules/button_settings")
ButtonSettings.attach(FloatingDictionary)
Updater.setLegacyIconAliases(ButtonSettings.LEGACY_BUNDLE_ICON_ALIASES)
requireLocal("modules/actions").attach(FloatingDictionary)
requireLocal("modules/reader_patches").attach(FloatingDictionary)
requireLocal("modules/preview").attach(FloatingDictionary)
requireLocal("modules/floating_translate").attach(FloatingDictionary)
requireLocal("modules/floating_wikipedia").attach(FloatingDictionary)
requireLocal("modules/wiki_fullpage").attach(FloatingDictionary)

-- Plugin lifecycle -----------------------------------------------------------

function FloatingDictionary:init()
	self.enabled = self:isPreviewEnabled()
	self.current_popup = nil -- kept for backwards compatibility; always mirrors the stack's top
	self.popup_stack = {} -- ordered list of currently shown preview cards, bottom to top
	self.original_showDict = nil
	self.patched_dictionary = nil
	self.opening_original_popup = false
	self.native_dict_popup_active = false
	self.native_dict_popup_count = 0
	self.selection_snapshot = nil
	self.plugin_icon_cache = {}
	self:migrateLegacyBundledIcons()
	self.close_review_popup = nil
	self._suspended = false
	self.pending_word_review_task = nil
	self.action_menu_popup = nil -- currently shown FloatingActionMenu (Highlight/Add Note card for a phrase selection), if any

	-- Cascade state: ordered list of frames { word, results, boxes, link,
	-- dict_close_callback } representing the trail of lookups in the current
	-- session, plus the dict_self/anchor decided by the *root* lookup (reused
	-- for every cascaded step so the card doesn't jump top/bottom mid-trail).
	self.cascade_history = {}
	self.cascade_anchor_top = false
	self.cascade_dict_self = nil
	self.pending_cascade_step = false -- set true right before triggering a lookup from a held/selected word inside a popup, so showPreview treats it as a cascade push instead of a fresh root lookup

	-- Word review: guards against onReaderReady firing more than once for
	-- the same book-open (KOReader can, in some flows, re-fire ready events,
	-- e.g. after certain settings changes). Only onReaderReady checks/sets
	-- this -- onResume deliberately ignores it, since the requested behavior
	-- there is "show the popup every single time the device wakes up",
	-- however many times that happens during one reading session.
	self.word_review_shown_for_this_book = false

	self:onDispatcherRegisterActions()
	if self.ui and self.ui.menu then
		self.ui.menu:registerToMainMenu(self)
	end

	-- Everything below assumes a real reader session (self.ui.document,
	-- self.ui.dictionary, self.ui.highlight, ...); none of that exists when
	-- this plugin is loaded docless from the file browser (item 16), so it
	-- is skipped entirely in that case -- the docless menu built by
	-- addToMainMenu below only ever calls into WordReview, which already
	-- tolerates a nil/missing document.
	if self.ui and self.ui.document then
		self:patchDictionary()
		self:patchFastDict()
		self:patchHighlightMenu()
		self:patchHoldRelease()
		self:patchVocabBuilder()
		if type(self.ui.registerPostInitCallback) == "function" then
			self.ui:registerPostInitCallback(function()
				self:patchVocabBuilder()
			end)
		end
		self:patchTranslator()
		self:patchWikipedia()
	end
end

-- Fired once by KOReader after a document has finished loading and the
-- reader UI is fully ready. This -- not onShowingReader or page-turn events
-- -- is the single correct hook for "just opened this book": it fires
-- exactly once per open (including re-opening a book that was just closed),
-- and never fires again on ordinary page turns or while reading, which is
-- exactly the behavior requested for the review popup.
function FloatingDictionary:onReaderReady()
	self._ext_actions = nil
	-- vocabbuilder.koplugin loads alphabetically after FloatDict.koplugin, so
	-- install the idempotent phrase auto-add guard once all plugins are ready.
	self:patchVocabBuilder()
	if self.word_review_shown_for_this_book then
		return
	end
	self.word_review_shown_for_this_book = true
	self:scheduleWordReview(false)
end

-- Fired by KOReader every time the device wakes up from suspend (sleep),
-- whether or not a book was ever closed in between -- this is the correct,
-- documented hook for "device went to sleep, then woke back up" (confirmed
-- against KOReader's own AutoSuspend/AutoWarmth plugins, which use this same
-- event for their own onResume housekeeping). Unlike onReaderReady, this is
-- deliberately NOT gated by word_review_shown_for_this_book: the requested
-- behavior is one popup per wake-up, every single time the device resumes
-- (even if it was asleep for only a few seconds), not just once per book
-- session.
--
-- Scheduled with a short scheduleIn delay rather than nextTick/immediately:
-- right after a resume, KOReader is still closing the screensaver widget,
-- repainting the screen, and re-enabling input handling (all logged
-- separately, slightly after the Resume event itself fires) -- showing the
-- popup immediately races that in-progress teardown and can result in it
-- being covered or its first paint discarded, which is why it previously
-- appeared not to show up at all. A short delay lets that settle first.
function FloatingDictionary:onResume()
	self._suspended = false
	self:scheduleWordReview(true)
end

-- Fired by KOReader right before/when the device goes to sleep (screen off,
-- suspend, or lock). Without this, any floating dictionary popup(s) left open
-- at suspend time stay in UIManager's window stack: the screen simply turns
-- back on later with them still there. Repeating the screen-off/screen-on
-- cycle without ever dismissing a popup in between would then let a new
-- lookup stack a fresh popup on top of the still-open old one(s) each time,
-- producing the duplicated/overlapping popups described in the bug report.
--
-- popCard() (used elsewhere for a normal tap-outside/swipe/Back dismissal)
-- closes the *entire* cascade stack in one call, however many cards are
-- currently open, so this is robust regardless of how many popups have
-- accumulated or how many suspend/resume cycles have happened. It's wrapped
-- in pcall so a failure here (e.g. nothing open, or a widget already mid
-- teardown) can never block or break the suspend process itself.
function FloatingDictionary:onSuspend()
	self._suspended = true

	-- Cancel any word-review popup still waiting on its 1s post-resume delay
	-- (scheduleWordReview/onResume). Without this, a quick screen-off ->
	-- screen-on -> screen-off again inside that window would let the
	-- scheduled task fire *after* this suspend, popping up a brand new
	-- review card while the screen is off -- which then survives straight
	-- through to the next wake, exactly like the bug being fixed here.
	if self.pending_word_review_task then
		pcall(function()
			UIManager:unschedule(self.pending_word_review_task)
		end)
		self.pending_word_review_task = nil
	end
	self._word_review_token = nil

	if self.popup_stack and #self.popup_stack > 0 then
		pcall(function()
			self:popCard()
		end)
	end
	-- The "Word to review" popup (shown by WordReview:maybeShowReview via
	-- showReviewPopup) is deliberately its own self-contained card, kept
	-- outside popup_stack/cascade_history, so popCard() above never touches
	-- it. Close it separately here for the same reason: otherwise it would
	-- survive a screen-off/screen-on cycle exactly like the bug being fixed,
	-- and could pile up alongside/underneath a new one shown on the next wake.
	if self.close_review_popup then
		pcall(self.close_review_popup)
	end
	self._pending_bridge_ctx = nil
	if self.closeTranslatePopup then
		pcall(self.closeTranslatePopup, self)
	end
	if self.closeWikipediaPopup then
		pcall(self.closeWikipediaPopup, self)
	end
	if self.closeWikiFullpages then
		pcall(self.closeWikiFullpages, self, true)
	end
end

-- Shared by onReaderReady and onResume.
--   * Fast-returns when Word Review is disabled for this trigger so opening a
--     book or waking up does zero extra work.
--   * onReaderReady (book just opened): uses tickAfterNext so KOReader's
--     Profiles auto-exec (which runs on nextTick during ReaderReady) finishes
--     applying any book-language dictionary preset before WordReview runs.
--   * onResume (device just woke up): uses a 1s delay so screensaver teardown,
--     repaint, and input restoration settle before the card is painted.
function FloatingDictionary:scheduleWordReview(is_resume)
	if is_resume then
		if not WordReview:isEnabledOnResume() then
			return
		end
	else
		if not WordReview:isEnabledOnOpen() then
			return
		end
	end

	local trigger = is_resume and "resume" or "open"
	local token = {}
	self._word_review_token = token
	local function doShow()
		if self._word_review_token ~= token then
			return
		end
		self._word_review_token = nil
		self.pending_word_review_task = nil
		-- If the device suspended again while this was still waiting to
		-- fire (e.g. screen turned off, briefly on, then off again inside
		-- the delay window), don't show a brand new popup into a screen
		-- that's already off again -- it would otherwise leak straight
		-- through into the next wake-up exactly like the bug being fixed.
		if self._suspended then
			return
		end
		local ok, err = pcall(function()
			WordReview:maybeShowReview(self, trigger)
		end)
		if not ok then
			logger.warn("FloatingDictionary: word review failed:", err)
		end
	end

	if is_resume then
		self.pending_word_review_task = doShow
		UIManager:scheduleIn(1, doShow)
	else
		if type(UIManager.tickAfterNext) == "function" then
			self.pending_word_review_task = UIManager:tickAfterNext(doShow)
		else
			self.pending_word_review_task = doShow
			UIManager:nextTick(doShow)
		end
	end
end

local function getDevBranch()
	local b = G_reader_settings:readSetting(C.SETTING_UPDATE_DEV_BRANCH)
	if type(b) == "string" and b ~= "" then
		return b
	end
	return nil
end

local function onReleaseInstalled()
	G_reader_settings:saveSetting(C.SETTING_UPDATE_INSTALL_SOURCE, "release")
	G_reader_settings:saveSetting(C.SETTING_UPDATE_DEV_BRANCH, nil)
	G_reader_settings:flush()
end

local function editDevBranch(touchmenu_instance)
	local InputDialog = require("ui/widget/inputdialog")
	local dlg
	dlg = InputDialog:new({
		title = _("Development branch"),
		input = getDevBranch() or "",
		input_hint = _("Branch name (leave empty for stable)"),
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
					local raw = dlg:getInputText() or ""
					local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
					G_reader_settings:saveSetting(
						C.SETTING_UPDATE_DEV_BRANCH,
						trimmed ~= "" and trimmed or nil
					)
					G_reader_settings:flush()
					UIManager:close(dlg)
					if touchmenu_instance and touchmenu_instance.updateItems then
						touchmenu_instance:updateItems()
					end
				end,
			},
		} },
	})
	UIManager:show(dlg)
	dlg:onShowKeyboard()
end

local function buildAboutUpdatesMenu()
	return {
		{
			text_func = function() return _("About") end,
			keep_menu_open = true,
			separator = true,
			callback = function()
				About.show()
			end,
		},
		{
			text_func = function() return _("Check for updates") end,
			keep_menu_open = true,
			callback = function()
				Updater.checkForUpdates(false, onReleaseInstalled)
			end,
		},
		{
			text_func = function() return _("Check for beta updates") end,
			keep_menu_open = true,
			separator = true,
			callback = function()
				Updater.checkForUpdates(true, onReleaseInstalled)
			end,
		},
		{
			text_func = function()
				local b = getDevBranch()
				if not b then return _("Developer updates") end
				return T(_("Developer updates: %1"), b)
			end,
			sub_item_table_func = function()
				return {
					{
						text_func = function()
							local b = getDevBranch()
							if not b then return _("Development branch") end
							return T(_("Development branch: %1"), b)
						end,
						keep_menu_open = true,
						callback = function(touchmenu_instance)
							editDevBranch(touchmenu_instance)
						end,
					},
					{
						text_func = function()
							local b = getDevBranch()
							if not b then return _("Install branch") end
							return T(_("Install branch: %1"), b)
						end,
						enabled_func = function()
							return getDevBranch() ~= nil
						end,
						keep_menu_open = true,
						callback = function()
							local b = getDevBranch()
							if b then
								Updater.installBranch(b, function()
									G_reader_settings:saveSetting(C.SETTING_UPDATE_INSTALL_SOURCE, "branch:" .. b)
									G_reader_settings:flush()
								end)
							end
						end,
					},
					{
						text_func = function() return _("Reset to latest stable release") end,
						keep_menu_open = true,
						separator = true,
						callback = function()
							Updater.installLatestStable(onReleaseInstalled)
						end,
					},
					{
						text_func = function()
							local ver = Updater.getInstalledVersion()
							local src = G_reader_settings:readSetting(C.SETTING_UPDATE_INSTALL_SOURCE) or "release"
							local branch = src:match("^branch:(.+)$")
							if branch then
								return T(_("Installed: %1 (branch: %2)"), ver, branch)
							end
							return T(_("Installed: %1 (release)"), ver)
						end,
						enabled_func = function() return false end,
						keep_menu_open = true,
					},
				}
			end,
		},
	}
end

function FloatingDictionary:onDispatcherRegisterActions()
	Dispatcher:registerAction("floatdict_open_menu", {
		category = "none",
		event = "FloatDictOpenMenu",
		title = _("Open FloatDict menu"),
		-- Keep only general = true: Dispatcher:isActionEnabled disables actions
		-- in FileManager when reader/rolling/paging is set alongside general.
		general = true,
	})
end

local function findMenuItemById(items, target_id, path)
	if type(items) ~= "table" then
		return nil
	end
	for idx, item in ipairs(items) do
		if type(item) == "table" then
			if item.id == target_id then
				return item, idx, path
			end
			-- Inspect static sub_item_table only; avoid invoking lazy
			-- sub_item_table_func on unrelated menus during lookup.
			local sub = item.sub_item_table
			if type(sub) == "table" then
				local found, found_idx, found_path = findMenuItemById(sub, target_id, path)
				if found then
					local label = item.text or (item.text_func and item.text_func()) or ""
					table.insert(found_path, 1, { idx = idx, text = label, sub_count = #sub })
					return found, found_idx, found_path
				end
			end
		end
	end
	return nil
end

function FloatingDictionary:_buildMainMenuEntry()
	if not (self.ui and self.ui.document) then
		-- Docless (file browser) context: a much simpler menu than the full
		-- reader one below -- just the two entries requested, both opening
		-- the same Word Review screen (which, with no book open, only shows
		-- the All/Mastered tabs -- see WordReview:showManageWordsScreen).
		--
		-- text_func (not a static text string) so this label re-translates
		-- live on every menu open, the same way the sub_item_table_func
		-- submenus below already do -- addToMainMenu itself only runs once
		-- per reading session, so a plain `text = _(...)` would freeze on
		-- whatever language was active the first time the menu was built,
		-- even after switching languages from the settings menu.
		return {
			text_func = function() return _("Floating Dictionary") end,
			sorting_hint = "setting",
			sub_item_table = {
				{
					text_func = function() return _("Word Review") end,
					keep_menu_open = true,
					separator = true,
					callback = function()
						WordReview:showManageWordsScreen(self)
					end,
				},
				{
					text_func = function() return _("About & Updates") end,
					sub_item_table_func = buildAboutUpdatesMenu,
				},
			},
		}
	end

	-- Every label below uses text_func rather than a static text string for
	-- the same reason as the docless branch above: addToMainMenu builds
	-- this table once per session, so only text_func (re-evaluated live by
	-- the Menu widget on every open) keeps these labels in sync with the
	-- language the user currently has selected -- the same approach already
	-- used by each sub_item_table_func submenu's own dynamic entries (e.g.
	-- the "Language: %1" row in genAppearanceMenu).
	return {
		text_func = function() return _("Floating Dictionary") end,
		sorting_hint = "setting",
		sub_item_table = {
			{
				text_func = function() return _("Enable Floating Dictionary") end,
				separator = true,
				checked_func = function()
					return self:isPreviewEnabled()
				end,
				callback = function()
					self:setPreviewEnabled(not self:isPreviewEnabled())
				end,
			},
			{
				text_func = function() return _("Appearance") end,
				sub_item_table_func = function()
					return self:genAppearanceMenu()
				end,
			},
			{
				text_func = function() return _("Buttons & Icons") end,
				sub_item_table_func = function()
					self._ext_actions = nil
					return self:genButtonsAndIconsMenu()
				end,
			},
			{
				text_func = function() return _("Selection & Small menu") end,
				sub_item_table_func = function()
					return self:genContextMenuSettingsMenu()
				end,
			},
			{
				text_func = function() return _("Highlight styles") end,
				sub_item_table_func = function()
					return self:genMergedHighlightStylesMenu()
				end,
			},
			{
				text_func = function() return _("Dictionary") end,
				sub_item_table_func = function()
					return self:genDictionaryMenu()
				end,
			},
			{
				text_func = function() return _("Translate") end,
				sub_item_table_func = function()
					return self:genTranslateMenu()
				end,
			},
			{
				text_func = function() return _("Wikipedia") end,
				sub_item_table_func = function()
					return self:genWikipediaMenu()
				end,
			},
			{
				text_func = function() return _("Word Review") end,
				sub_item_table_func = function()
					return WordReview:genMenu(self)
				end,
				separator = true,
			},
			{
				text_func = function() return _("About & Updates") end,
				sub_item_table_func = buildAboutUpdatesMenu,
			},
		},
	}
end

function FloatingDictionary:addToMainMenu(menu_items)
	menu_items.floatingdictionary = self:_buildMainMenuEntry()
end

function FloatingDictionary:onFloatDictOpenMenu()
	local menu = self.ui and self.ui.menu
	if menu and menu.onShowMenu then
		if menu.menu_container then
			if menu.onCloseReaderMenu then
				menu:onCloseReaderMenu()
			elseif menu.onCloseFileManagerMenu then
				menu:onCloseFileManagerMenu()
			else
				UIManager:close(menu.menu_container)
				menu.menu_container = nil
			end
		end
		if menu.tab_item_table == nil and menu.setUpdateItemTable then
			menu:setUpdateItemTable()
		end
		local target_tab, target_item, target_idx, target_path
		if type(menu.tab_item_table) == "table" then
			for tab_idx, tab_items in ipairs(menu.tab_item_table) do
				local found, found_idx, found_path = findMenuItemById(tab_items, "floatingdictionary", {})
				if found then
					target_tab = tab_idx
					target_item = found
					target_idx = found_idx
					target_path = found_path
					break
				end
			end
		end
		if target_item then
			menu:onShowMenu(target_tab, true)
			local container = menu.menu_container
			local touch_menu = container and container[1]
			if touch_menu then
				if #target_path > 0 then
					touch_menu:restoreState(target_path, 1)
				end
				target_item.idx = target_idx
				touch_menu:onMenuSelect(target_item)
				touch_menu.is_fresh = true
			end
			if container then
				UIManager:show(container)
			end
			return true
		end
	end

	-- Fallback when hidden via KOMenu:disabled or host menu lacks onShowMenu.
	local CenterContainer = require("ui/widget/container/centercontainer")
	local Screen = require("device").screen
	local TouchMenu = require("ui/widget/touchmenu")
	local entry = self:_buildMainMenuEntry()
	local tab_items = entry.sub_item_table or {}
	tab_items.icon = "appbar.settings"
	local container = CenterContainer:new({
		covers_header = true,
		ignore = "height",
		dimen = Screen:getSize(),
	})
	local touch_menu = TouchMenu:new({
		width = Screen:getWidth(),
		last_index = 1,
		tab_item_table = { tab_items },
		show_parent = container,
		close_callback = function()
			UIManager:close(container)
		end,
	})
	container[1] = touch_menu
	UIManager:show(container)
	return true
end

function FloatingDictionary:destroy()
	self:closeActionMenu()
	self:closeAllCards(false)
	self:closeTranslatePopup()
	self:closeWikipediaPopup()
	self:closeWikiFullpages(true)
	self:unpatchTranslator()
	self:unpatchWikipedia()
	if self.pending_word_review_task then
		pcall(function()
			UIManager:unschedule(self.pending_word_review_task)
		end)
		self.pending_word_review_task = nil
	end
	self._word_review_token = nil
	if self.close_review_popup then
		pcall(self.close_review_popup)
	end

	if self.patched_dictionary then
		if self.original_showDict and self.patched_dictionary._floatingdictionary_patched then
			self.patched_dictionary.showDict = self.original_showDict
			self.patched_dictionary._floatingdictionary_patched = nil
		end
		if self.original_showNoResultsDialog and self.patched_dictionary._floatingdictionary_noresults_patched then
			self.patched_dictionary.showNoResultsDialog = self.original_showNoResultsDialog
			self.patched_dictionary._floatingdictionary_noresults_patched = nil
		end
		if self.original_addToDictButtons and self.patched_dictionary._floatingdictionary_addbuttons_patched then
			self.patched_dictionary.addToDictButtons = self.original_addToDictButtons
			self.patched_dictionary._floatingdictionary_addbuttons_patched = nil
		end
	end

	if self.patched_highlight then
		if self.original_onHoldRelease and self.patched_highlight._floatingdictionary_holdrelease_patched then
			self.patched_highlight.onHoldRelease = self.original_onHoldRelease
			self.patched_highlight._floatingdictionary_holdrelease_patched = nil
		end
		if self.original_resetHoldTimer and self.patched_highlight._floatingdictionary_holdtimer_patched then
			self.patched_highlight._resetHoldTimer = self.original_resetHoldTimer
			self.patched_highlight._floatingdictionary_holdtimer_patched = nil
		end
	end

	if self.patched_vocabbuilder then
		if self.original_vocab_onWordLookedUp and self.patched_vocabbuilder._floatingdictionary_vocab_patched then
			if self.original_vocab_onWordLookedUp_was_own then
				self.patched_vocabbuilder.onWordLookedUp = self.original_vocab_onWordLookedUp
			else
				self.patched_vocabbuilder.onWordLookedUp = nil
			end
			self.patched_vocabbuilder._floatingdictionary_vocab_patched = nil
		end
	end

	self.original_showDict = nil
	self.original_showNoResultsDialog = nil
	self.original_addToDictButtons = nil
	self.patched_dictionary = nil
	self.original_onHoldRelease = nil
	self.original_resetHoldTimer = nil
	self.patched_highlight = nil
	self.original_vocab_onWordLookedUp = nil
	self.original_vocab_onWordLookedUp_was_own = nil
	self.patched_vocabbuilder = nil
	self.selection_snapshot = nil
	self.plugin_icon_cache = nil
	self.cascade_history = {}
	self.cascade_dict_self = nil
	self.word_review_shown_for_this_book = false
	self:resetNativeDictionaryPopupGuard()

	if WidgetContainer.destroy then
		WidgetContainer.destroy(self)
	end
end

return FloatingDictionary