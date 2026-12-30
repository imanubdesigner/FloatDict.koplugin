local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local FontList = require("fontlist")
local SpinWidget = require("ui/widget/spinwidget")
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
local Styles = requireLocal("modules/styles")
local Screen = Device.screen

local M = {}

-- Returns which of the 5 popup position modes are offered for the given card
-- height and style. The rule is about usefulness while reading, not pure
-- geometry, and ignores Fixed card height so that toggle never changes which
-- buttons are active (the argument is kept for callers' signature):
--   - up to NEAR_WORD_MAX_CARD_RATIO (50%): all modes (Kindle excludes near_word);
--   - above it (55%-80%): no near_word, the card would often cover the selection;
--   - from POSITION_LOCK_CARD_RATIO (85%): none, positions barely differ.
function M.getPositionAvailability(ratio, _fixed_height, style_id)
	ratio = tonumber(ratio) or C.PANEL_MAX_HEIGHT_RATIO
	ratio = math.max(C.CARD_HEIGHT_RATIO_MIN, math.min(C.CARD_HEIGHT_RATIO_MAX, ratio))
	style_id = style_id or C.POPUP_STYLE_DEFAULT

	local movable = ratio < C.POSITION_LOCK_CARD_RATIO
	return {
		[C.POPUP_POSITION_NEAR_WORD] = style_id ~= C.POPUP_STYLE_KINDLE
			and ratio <= C.NEAR_WORD_MAX_CARD_RATIO,
		[C.POPUP_POSITION_SCREEN_EDGE] = movable,
		[C.POPUP_POSITION_TOP] = movable,
		[C.POPUP_POSITION_CENTER] = movable,
		[C.POPUP_POSITION_BOTTOM] = movable,
	}
end

-- Short reason shown in PopupAppearanceEditor when some position is unavailable.
function M.getPositionHint(ratio, style_id)
	local avail = M.getPositionAvailability(ratio, false, style_id)
	if not avail[C.POPUP_POSITION_SCREEN_EDGE] then
		return T(_("Position has no effect from %1 % card height"),
			math.floor(C.POSITION_LOCK_CARD_RATIO * 100 + 0.5))
	elseif avail[C.POPUP_POSITION_NEAR_WORD] then
		return nil
	elseif style_id == C.POPUP_STYLE_KINDLE then
		return _("Near word is not available in Kindle style")
	end
	return T(_("Near word: card height up to %1 %"),
		math.floor(C.NEAR_WORD_MAX_CARD_RATIO * 100 + 0.5))
end

function M.attach(FloatingDictionary)

-- Position TouchMenu entry label; a disabled entry gets a compact suffix so it
-- stays readable without truncation on 6" e-ink screens.
function FloatingDictionary:getPositionMenuText(label, mode)
	local style_id = self:getPopupStyle()
	local ratio = self:getCardHeightRatio()
	local avail = M.getPositionAvailability(ratio, false, style_id)
	if avail[mode] then
		return label
	end
	if not avail[C.POPUP_POSITION_SCREEN_EDGE] then
		return T("%1 (< %2 %)", label, math.floor(C.POSITION_LOCK_CARD_RATIO * 100 + 0.5))
	elseif style_id == C.POPUP_STYLE_KINDLE then
		return T("%1 (%2)", label, _("Kindle"))
	end
	return T("%1 (≤ %2 %)", label, math.floor(C.NEAR_WORD_MAX_CARD_RATIO * 100 + 0.5))
end

-- Settings menu, reorganized into logical groups -------------------------
--
-- The flat list of settings this plugin has accumulated over time is
-- regrouped here into a handful of named submenus (Appearance, Dictionary,
-- Context menu, Word Review) so a user can find any one setting without
-- scanning through everything else -- no settings were added, removed, or
-- had their behavior changed; only where they live in the menu changed.
-- "Enable Floating Dictionary" and "Word Review" are left at the top level
-- (see addToMainMenu above): the former is the plugin's master on/off
-- switch and the latter is already its own self-contained group (see
-- WordReview:genMenu), so neither benefits from being nested one level
-- deeper.

-- Appearance: everything about how the popup/card itself looks -- preview
-- language, fonts, colors/borders, card size, popup style, the highlight
-- styles it absorbed from KOReader's own Highlights menu, and the card
-- transition animation toggle.
-- NOTE: The old "Display mode" entry (Personal / Minimal / Full / Language
-- learner) has been removed from this menu (and from the plugin entirely).
-- Popup style now governs Kindle layout (Dictionary-first tab row) and
-- visibility continues to be driven solely by "Buttons shown in preview".
function FloatingDictionary:genAppearanceMenu()
	local is_minimal = function()
		return not self:isMinimalModeEnabled()
	end
	local items = {
		-- Visual editor with live wireframe card preview
		{
			text = _("Customize appearance"),
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				self:showPopupAppearanceEditor(touchmenu_instance)
			end,
		},
		-- Section 1: Identity & style (rows 2-5, fixed on page 1)
		{
			text_func = function()
				for _idx, lang in ipairs(L10n.AVAILABLE_LANGUAGES) do
					if lang.code == L10n.getLanguage() then
						return T(_("Language: %1"), lang.name)
					end
				end
				return _("Language")
			end,
			sub_item_table_func = function()
				return self:genLanguageMenu()
			end,
		},
		{
			text_func = function()
				local override = self:getFontFamilyOverride()
				if override then
					return T(_("Preview font: %1"), override)
				end
				return _("Preview font")
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:showFontPickerPopup(touchmenu_instance)
			end,
		},
		{
			text_func = function()
				for _idx, style in ipairs(Styles.POPUP_STYLES) do
					if style.id == self:getPopupStyle() then
						return T(_("Popup style: %1"), style.text)
					end
				end
				return _("Popup style")
			end,
			sub_item_table_func = function()
				return self:genPopupStyleMenu()
			end,
		},
		{
			text = _("Minimal mode"),
			help_text = _("Show only the word and its definition: no buttons, tabs, dictionary name or result counter. Swipe left/right to change dictionary; tap outside the card to close it."),
			checked_func = function()
				return self:isMinimalModeEnabled()
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				self:setMinimalModeEnabled(not self:isMinimalModeEnabled())
				if touchmenu_instance then
					touchmenu_instance.item_table = self:genAppearanceMenu()
					touchmenu_instance:updateItems()
				end
			end,
		},
		-- Section 2: Card layout & typography (rows 5-7, fixed on page 1)
		{
			text_func = function()
				local mode = self:getPopupPositionMode()
				local label
				if mode == C.POPUP_POSITION_TOP then
					label = _("Top")
				elseif mode == C.POPUP_POSITION_CENTER then
					label = _("Center")
				elseif mode == C.POPUP_POSITION_BOTTOM then
					label = _("Bottom")
				elseif mode == C.POPUP_POSITION_SCREEN_EDGE then
					label = _("Screen edge")
				else
					label = _("Near word")
				end
				return T(_("Popup position: %1"), label)
			end,
			sub_item_table = {
				{
					text_func = function()
						return self:getPositionMenuText(_("Near word (hug the selection)"), C.POPUP_POSITION_NEAR_WORD)
					end,
					radio = true,
					enabled_func = function()
						return M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), self:getPopupStyle())[C.POPUP_POSITION_NEAR_WORD]
					end,
					checked_func = function()
						return self:getPopupPositionMode() == C.POPUP_POSITION_NEAR_WORD
					end,
					callback = function()
						self:setPopupPositionMode(C.POPUP_POSITION_NEAR_WORD)
					end,
				},
				{
					text_func = function()
						return self:getPositionMenuText(_("Screen edge (top/bottom, always)"), C.POPUP_POSITION_SCREEN_EDGE)
					end,
					radio = true,
					enabled_func = function()
						return M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), self:getPopupStyle())[C.POPUP_POSITION_SCREEN_EDGE]
					end,
					checked_func = function()
						return self:getPopupPositionMode() == C.POPUP_POSITION_SCREEN_EDGE
					end,
					callback = function()
						self:setPopupPositionMode(C.POPUP_POSITION_SCREEN_EDGE)
					end,
				},
				{
					text_func = function()
						return self:getPositionMenuText(_("Pin to top (always)"), C.POPUP_POSITION_TOP)
					end,
					radio = true,
					enabled_func = function()
						return M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), self:getPopupStyle())[C.POPUP_POSITION_TOP]
					end,
					checked_func = function()
						return self:getPopupPositionMode() == C.POPUP_POSITION_TOP
					end,
					callback = function()
						self:setPopupPositionMode(C.POPUP_POSITION_TOP)
					end,
				},
				{
					text_func = function()
						return self:getPositionMenuText(_("Pin to center (always)"), C.POPUP_POSITION_CENTER)
					end,
					radio = true,
					enabled_func = function()
						return M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), self:getPopupStyle())[C.POPUP_POSITION_CENTER]
					end,
					checked_func = function()
						return self:getPopupPositionMode() == C.POPUP_POSITION_CENTER
					end,
					callback = function()
						self:setPopupPositionMode(C.POPUP_POSITION_CENTER)
					end,
				},
				{
					text_func = function()
						return self:getPositionMenuText(_("Pin to bottom (always)"), C.POPUP_POSITION_BOTTOM)
					end,
					radio = true,
					enabled_func = function()
						return M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), self:getPopupStyle())[C.POPUP_POSITION_BOTTOM]
					end,
					checked_func = function()
						return self:getPopupPositionMode() == C.POPUP_POSITION_BOTTOM
					end,
					callback = function()
						self:setPopupPositionMode(C.POPUP_POSITION_BOTTOM)
					end,
				},
			},
		},
		{
			text_func = function()
				local percent = math.floor(self:getCardHeightRatio() * 100 + 0.5)
				if self:isCardHeightFixed() then
					return T(_("Card height: %1 % of screen"), percent)
				end
				return T(_("Max card height: %1 % (auto-fit)"), percent)
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:showCardHeightDialog(touchmenu_instance)
			end,
		},
		{
			text = _("Fixed card height"),
			help_text = _("Always use the full configured card height instead of shrinking to fit short definitions."),
			checked_func = function()
				return self:isCardHeightFixed()
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				self:setCardHeightFixed(not self:isCardHeightFixed())
				if touchmenu_instance then
					touchmenu_instance.item_table = self:genAppearanceMenu()
					touchmenu_instance:updateItems()
				end
			end,
		},
		{
			text_func = function()
				return T(_("Popup font size: %1"), self:getPopupFontSize())
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				self:showPopupFontSizeDialog(touchmenu_instance)
			end,
		},
		-- Section 3: Visual borders & transitions (rows 8-10)
		{
			text_func = function()
				return T(_("Popup border thickness: %1"), self:getPopupBorderThickness())
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:showPopupBorderThicknessDialog(touchmenu_instance)
			end,
		},
		{
			text_func = function()
				local percent = math.floor(self:getPopupBorderDarkness() * 100 + 0.5)
				return T(_("Popup border darkness: %1 %"), percent)
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:showPopupBorderDarknessDialog(touchmenu_instance)
			end,
		},
		{
			text_func = function()
				if self:getPopupStyle() == C.POPUP_STYLE_KINDLE then
					return T(_("Popup corners: %1 (%2)"), _("Square"), _("Kindle"))
				end
				local mode = self:getPopupCorners()
				local label
				if mode == C.POPUP_CORNERS_ROUNDED then
					label = _("Rounded")
				elseif mode == C.POPUP_CORNERS_SQUARE then
					label = _("Square")
				else
					label = _("Style default")
				end
				return T(_("Popup corners: %1"), label)
			end,
			enabled_func = function()
				return self:getPopupStyle() ~= C.POPUP_STYLE_KINDLE
			end,
			sub_item_table = {
				{
					text = _("Style default"),
					radio = true,
					checked_func = function()
						return self:getPopupCorners() == C.POPUP_CORNERS_DEFAULT
					end,
					callback = function()
						self:setPopupCorners(C.POPUP_CORNERS_DEFAULT)
					end,
				},
				{
					text = _("Rounded"),
					radio = true,
					checked_func = function()
						return self:getPopupCorners() == C.POPUP_CORNERS_ROUNDED
					end,
					callback = function()
						self:setPopupCorners(C.POPUP_CORNERS_ROUNDED)
					end,
				},
				{
					text = _("Square"),
					radio = true,
					checked_func = function()
						return self:getPopupCorners() == C.POPUP_CORNERS_SQUARE
					end,
					callback = function()
						self:setPopupCorners(C.POPUP_CORNERS_SQUARE)
					end,
				},
			},
		},
		{
			text = _("Enable card transition animations"),
			checked_func = function()
				return self:areAnimationsEnabled()
			end,
			callback = function()
				self:setAnimationsEnabled(not self:areAnimationsEnabled())
			end,
		},
		{
			text = _("Show cascade breadcrumbs"),
			help_text = _("Show the word trail when looking up words inside definitions. In Kobo Compact, fits inline in the header when space allows."),
			checked_func = function()
				return self:isBreadcrumbsEnabled()
			end,
			callback = function()
				self:setBreadcrumbsEnabled(not self:isBreadcrumbsEnabled())
			end,
		},
	}

	-- Section 4: Conditional options (always at the end, never pushing page 1)
	local has_close_icon = self:getCardHeightRatio() >= C.CARD_FULLSCREEN_CLOSE_RATIO
	local is_kindle = self:getPopupStyle() == C.POPUP_STYLE_KINDLE
	if has_close_icon or is_kindle then
		items[#items].separator = true
	end

	if has_close_icon then
		table.insert(items, {
			text_func = function()
				local icon_path = self:getActionCustomIcon(C.ACTION_CLOSE)
				local current = icon_path and icon_path:match("([^/]+)$") or _("default (×)")
				return T(_("Close button icon: %1"), current)
			end,
			enabled_func = is_minimal,
			keep_menu_open = true,
			separator = is_kindle or nil,
			callback = function(touchmenu_instance)
				self:showActionCustomIconPicker(C.ACTION_CLOSE, touchmenu_instance, self.genAppearanceMenu)
			end,
		})
	end

	if is_kindle then
		local kindle_items = {
			{
				text = _("Kindle layout"),
				enabled = false,
			},
			{
				text_func = function()
					return T(_("Top bar height: %1"), self:getKindleTopBarHeight())
				end,
				enabled_func = is_minimal,
				keep_menu_open = true,
				callback = function(touchmenu_instance)
					self:showKindleTopBarHeightDialog(touchmenu_instance)
				end,
			},
			{
				text_func = function()
					return T(_("Bottom bar height: %1"), self:getKindleBottomBarHeight())
				end,
				enabled_func = is_minimal,
				keep_menu_open = true,
				callback = function(touchmenu_instance)
					self:showKindleBottomBarHeightDialog(touchmenu_instance)
				end,
			},
		}
		for _, item in ipairs(kindle_items) do
			table.insert(items, item)
		end
	end

	return items
end

-- Dictionary: the lookup engine itself -- which installed dictionaries are
-- consulted and in what order, FastDict fast-lookup toggle, and optional
-- X-Ray integration.
function FloatingDictionary:genDictionaryMenu()
	local has_doc = (self.ui and self.ui.doc_settings) ~= nil
	local items = {
		{
			text_func = function()
				if not has_doc then
					return _("Dictionary order")
				end
				local pinned = type(self.getPinnedDictionaries) == "function"
					and self:getPinnedDictionaries()
					or {}
				if #pinned > 0 then
					return T(_("Dictionaries & order (%1 pinned)"), #pinned)
				end
				return _("Dictionaries & order")
			end,
			help_text = has_doc
				and _("Pin dictionaries for the current book or set the global fallback order for all books.")
				or _("Set the global display order for installed dictionaries."),
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:invalidateInstalledDictionariesCache()
				self:showDictionariesPopup(touchmenu_instance)
			end,
		},
		{
			text_func = function()
				local count = type(self.getBilingualDictionariesCount) == "function"
					and self:getBilingualDictionariesCount()
					or 0
				if count > 0 then
					return T(_("Bilingual dictionaries: %1"), count)
				end
				return _("Bilingual dictionaries")
			end,
			help_text = _("Mark bilingual or translation dictionaries so monolingual definitions appear first and bilingual ones open on demand."),
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:invalidateInstalledDictionariesCache()
				self:showBilingualDictionariesPopup(touchmenu_instance)
			end,
			separator = true,
		},
	}
	table.insert(items, {
		text_func = function()
			if self:isFastDictEnabled() then
				return _("Fast lookups (FastDict): on")
			end
			return _("Fast lookups (FastDict): off")
		end,
		sub_item_table_func = function()
			return self:genFastDictMenu()
		end,
		separator = true,
	})
	table.insert(items, {
		text_func = function()
			if not self:isXRayPluginAvailable() then
				return _("X-Ray integration: unavailable")
			elseif self:isXRayIntegrationEnabled() then
				return _("X-Ray integration: on")
			end
			return _("X-Ray integration: off")
		end,
		help_text = _("Show matching entities from xray.koplugin as an \"X-Ray\" card alongside dictionary entries."),
		sub_item_table_func = function()
			return self:genXRayIntegrationMenu()
		end,
	})
	return items
end

function FloatingDictionary:isXRayPluginAvailable()
	local XRayBridge = requireLocal("modules/xray_bridge")
	return XRayBridge.isAvailable(self)
end

function FloatingDictionary:isXRayIntegrationEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_XRAY_INTEGRATION_ENABLED)
end

function FloatingDictionary:setXRayIntegrationEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_XRAY_INTEGRATION_ENABLED, enabled and true or false)
end

function FloatingDictionary:getXRayResultPosition()
	local saved = G_reader_settings:readSetting(C.SETTING_XRAY_RESULT_POSITION)
	if type(saved) == "string" and C.VALID_XRAY_POSITIONS[saved] then
		return saved
	end
	return C.XRAY_POSITION_FIRST
end

function FloatingDictionary:setXRayResultPosition(position)
	if not C.VALID_XRAY_POSITIONS[position] then
		position = C.XRAY_POSITION_FIRST
	end
	G_reader_settings:saveSetting(C.SETTING_XRAY_RESULT_POSITION, position)
	return position
end

function FloatingDictionary:genXRayIntegrationMenu()
	local available = self:isXRayPluginAvailable()
	local unavailable_help = _("X-Ray plugin (xray.koplugin) is not active for this book.")
	return {
		{
			text = _("Show X-Ray entries"),
			help_text = available
				and _("Include matching X-Ray entities as an \"X-Ray\" card alongside dictionary results (follows X-Ray's spoiler settings).")
				or unavailable_help,
			enabled_func = function()
				return self:isXRayPluginAvailable()
			end,
			checked_func = function()
				return self:isXRayIntegrationEnabled()
			end,
			callback = function()
				self:setXRayIntegrationEnabled(not self:isXRayIntegrationEnabled())
			end,
		},
		{
			text_func = function()
				local label = self:getXRayResultPosition() == C.XRAY_POSITION_LAST
					and _("After dictionaries")
					or _("Before dictionaries")
				return T(_("X-Ray position: %1"), label)
			end,
			help_text = (not available) and unavailable_help or nil,
			enabled_func = function()
				return self:isXRayPluginAvailable() and self:isXRayIntegrationEnabled()
			end,
			sub_item_table = {
				{
					text = _("Before dictionaries"),
					radio = true,
					checked_func = function()
						return self:getXRayResultPosition() == C.XRAY_POSITION_FIRST
					end,
					callback = function()
						self:setXRayResultPosition(C.XRAY_POSITION_FIRST)
					end,
				},
				{
					text = _("After dictionaries"),
					radio = true,
					checked_func = function()
						return self:getXRayResultPosition() == C.XRAY_POSITION_LAST
					end,
					callback = function()
						self:setXRayResultPosition(C.XRAY_POSITION_LAST)
					end,
				},
			},
		},
	}
end

-- Selection & Small menu: controls scoped to text selection (independent from
-- the dictionary popup card's own Buttons & Icons menu).
function FloatingDictionary:genContextMenuSettingsMenu()
	return {
		{
			text_func = function()
				if self:getCardHeightRatio() >= C.SMALL_MENU_MAX_CARD_RATIO then
					return _("Enable small menu (card <60% height)")
				end
				return _("Enable small menu")
			end,
			enabled_func = function()
				return self:getCardHeightRatio() < C.SMALL_MENU_MAX_CARD_RATIO
			end,
			checked_func = function()
				return self:isSmallMenuEnabled()
			end,
			callback = function()
				self:setSmallMenuEnabled(not self:isSmallMenuEnabled())
			end,
			help_text = _("Show the small Highlight / Add Note / Save for review menu next to a selection (requires Floating Dictionary enabled and card height below 60%)."),
		},
		{
			text = _("Small menu buttons (text only)"),
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:showSmallMenuButtonsPopup(touchmenu_instance)
			end,
			separator = true,
		},
		{
			text = _("Smart Highlight"),
			checked_func = function()
				return self:isSmartHighlightEnabled()
			end,
			callback = function()
				self:setSmartHighlightEnabled(not self:isSmartHighlightEnabled())
			end,
			help_text = _("Treat a 2+ word selection as a highlight instead of a dictionary lookup. The text is highlighted instantly with no popup, using your current highlight settings. Single words (including hyphenated ones like well-known) are unaffected. When this is off, multi-word selections follow KOReader's own \"long-press on text\" setting instead, exactly as if this plugin were not installed."),
		},
	}
end

function FloatingDictionary:areAnimationsEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_ANIMATIONS_ENABLED)
end

function FloatingDictionary:setAnimationsEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_ANIMATIONS_ENABLED, enabled and true or false)
end

function FloatingDictionary:isBreadcrumbsEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_SHOW_BREADCRUMBS)
end

function FloatingDictionary:setBreadcrumbsEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_SHOW_BREADCRUMBS, enabled and true or false)
end

function FloatingDictionary:isPreviewEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_ENABLED)
end

function FloatingDictionary:setPreviewEnabled(enabled)
	self.enabled = enabled and true or false
	G_reader_settings:saveSetting(C.SETTING_ENABLED, self.enabled)
	if not self.enabled then
		if type(self.closeActionMenu) == "function" then
			self:closeActionMenu(true)
		end
		if type(self.closeAllCards) == "function" then
			self:closeAllCards(false, true)
		end
	end
end

-- Popup text size, chosen from the fixed POPUP_FONT_SIZES list in the
-- settings menu. Persisted so it's remembered across lookups and app
-- restarts. Only affects the word/meta/definition text (rendered via CSS)
-- and the footer buttons, which scale proportionally to it.
function FloatingDictionary:getPopupFontSize()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_FONT_SIZE)
	if type(saved) ~= "number" then
		return C.POPUP_FONT_SIZE_DEFAULT
	end
	for _, size in ipairs(C.POPUP_FONT_SIZES) do
		if size == saved then
			return saved
		end
	end
	return C.POPUP_FONT_SIZE_DEFAULT
end

function FloatingDictionary:setPopupFontSize(size)
	local valid = C.POPUP_FONT_SIZE_DEFAULT
	for _, candidate in ipairs(C.POPUP_FONT_SIZES) do
		if candidate == size then
			valid = size
			break
		end
	end
	G_reader_settings:saveSetting(C.SETTING_POPUP_FONT_SIZE, valid)
	return valid
end

-- Kindle style options -------------------------------------------------------
function FloatingDictionary:isKindleTabIconsEnabled()
	return G_reader_settings:isTrue(C.SETTING_KINDLE_TAB_ICONS)
end

function FloatingDictionary:setKindleTabIconsEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_KINDLE_TAB_ICONS, enabled and true or false)
end

function FloatingDictionary:getKindleTopBarHeight()
	local saved = G_reader_settings:readSetting(C.SETTING_KINDLE_TOP_BAR_HEIGHT)
	if type(saved) ~= "number" then
		return C.KINDLE_TOP_BAR_HEIGHT_DEFAULT
	end
	return math.floor(math.max(C.KINDLE_TOP_BAR_HEIGHT_MIN, math.min(C.KINDLE_TOP_BAR_HEIGHT_MAX, saved)) + 0.5)
end

function FloatingDictionary:setKindleTopBarHeight(height)
	height = math.floor(math.max(
		C.KINDLE_TOP_BAR_HEIGHT_MIN,
		math.min(C.KINDLE_TOP_BAR_HEIGHT_MAX, tonumber(height) or C.KINDLE_TOP_BAR_HEIGHT_DEFAULT)
	) + 0.5)
	G_reader_settings:saveSetting(C.SETTING_KINDLE_TOP_BAR_HEIGHT, height)
	return height
end

function FloatingDictionary:getKindleBottomBarHeight()
	local saved = G_reader_settings:readSetting(C.SETTING_KINDLE_BOTTOM_BAR_HEIGHT)
	if type(saved) ~= "number" then
		return C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT
	end
	return math.floor(math.max(C.KINDLE_BOTTOM_BAR_HEIGHT_MIN, math.min(C.KINDLE_BOTTOM_BAR_HEIGHT_MAX, saved)) + 0.5)
end

function FloatingDictionary:setKindleBottomBarHeight(height)
	height = math.floor(math.max(
		C.KINDLE_BOTTOM_BAR_HEIGHT_MIN,
		math.min(C.KINDLE_BOTTOM_BAR_HEIGHT_MAX, tonumber(height) or C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT)
	) + 0.5)
	G_reader_settings:saveSetting(C.SETTING_KINDLE_BOTTOM_BAR_HEIGHT, height)
	return height
end

function FloatingDictionary:showKindleTopBarHeightDialog(touchmenu_instance)
	UIManager:show(SpinWidget:new({
		title_text = _("Top bar height"),
		info_text = _("Height of the top tab bar in Kindle style."),
		value = self:getKindleTopBarHeight(),
		value_min = C.KINDLE_TOP_BAR_HEIGHT_MIN,
		value_max = C.KINDLE_TOP_BAR_HEIGHT_MAX,
		value_step = 2,
		value_hold_step = 6,
		default_value = C.KINDLE_TOP_BAR_HEIGHT_DEFAULT,
		ok_text = _("Set"),
		callback = function(spin)
			self:setKindleTopBarHeight(spin.value)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	}))
end

function FloatingDictionary:showKindleBottomBarHeightDialog(touchmenu_instance)
	UIManager:show(SpinWidget:new({
		title_text = _("Bottom bar height"),
		info_text = _("Height of the bottom navigation bar in Kindle style."),
		value = self:getKindleBottomBarHeight(),
		value_min = C.KINDLE_BOTTOM_BAR_HEIGHT_MIN,
		value_max = C.KINDLE_BOTTOM_BAR_HEIGHT_MAX,
		value_step = 2,
		value_hold_step = 6,
		default_value = C.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT,
		ok_text = _("Set"),
		callback = function(spin)
			self:setKindleBottomBarHeight(spin.value)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	}))
end

-- Card height, as a fraction of the screen height. Persisted so it's
-- remembered across lookups and app restarts. Lets the user fit the card to
-- small screens (e.g. 6" readers) or large ones (10"+ tablets).
function FloatingDictionary:getCardHeightRatio()
	local saved = G_reader_settings:readSetting(C.SETTING_CARD_HEIGHT_RATIO)
	if type(saved) ~= "number" then
		return C.PANEL_MAX_HEIGHT_RATIO
	end
	return math.max(C.CARD_HEIGHT_RATIO_MIN, math.min(C.CARD_HEIGHT_RATIO_MAX, saved))
end

function FloatingDictionary:setCardHeightRatio(ratio)
	ratio = math.max(C.CARD_HEIGHT_RATIO_MIN, math.min(C.CARD_HEIGHT_RATIO_MAX, ratio or C.PANEL_MAX_HEIGHT_RATIO))
	G_reader_settings:saveSetting(C.SETTING_CARD_HEIGHT_RATIO, ratio)
	return ratio
end

function FloatingDictionary:isCardHeightFixed()
	return G_reader_settings:isTrue(C.SETTING_CARD_FIXED_HEIGHT)
end

function FloatingDictionary:setCardHeightFixed(fixed)
	G_reader_settings:saveSetting(C.SETTING_CARD_FIXED_HEIGHT, fixed and true or false)
end

-- Popup position mode ("near_word", "screen_edge", "top", "center", or
-- "bottom") -- see SETTING_POPUP_POSITION_MODE above for what each means. Same
-- valid-value-guarding pattern as getSaveDestination: an unrecognized or
-- unset saved value falls back to the default rather than being trusted
-- as-is.
function FloatingDictionary:getPopupPositionMode()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_POSITION_MODE)
	local style_id = self:getPopupStyle()
	local mode = (type(saved) == "string" and C.VALID_POPUP_POSITION_MODES[saved])
		and saved
		or C.POPUP_POSITION_NEAR_WORD
	-- Keep the saved preference intact so lowering card height or leaving
	-- Kindle restores it automatically. Any unavailable mode falls back
	-- consistently to screen_edge.
	local avail = M.getPositionAvailability(self:getCardHeightRatio(), self:isCardHeightFixed(), style_id)
	if not avail[mode] then
		return C.POPUP_POSITION_SCREEN_EDGE
	end
	return mode
end

function FloatingDictionary:setPopupPositionMode(mode)
	if not C.VALID_POPUP_POSITION_MODES[mode] then
		mode = C.POPUP_POSITION_NEAR_WORD
	end
	G_reader_settings:saveSetting(C.SETTING_POPUP_POSITION_MODE, mode)
	return mode
end


-- they're remembered across lookups and app restarts. Applied to every
-- dictionary popup card (see getPopupBorderColor below for the darkness ->
-- color conversion).
function FloatingDictionary:getPopupBorderThickness()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_BORDER_THICKNESS)
	if type(saved) ~= "number" then
		return C.POPUP_BORDER_THICKNESS_DEFAULT
	end
	return math.floor(math.max(C.POPUP_BORDER_THICKNESS_MIN, math.min(C.POPUP_BORDER_THICKNESS_MAX, saved)) + 0.5)
end

function FloatingDictionary:setPopupBorderThickness(thickness)
	thickness = math.floor(math.max(C.POPUP_BORDER_THICKNESS_MIN, math.min(C.POPUP_BORDER_THICKNESS_MAX, thickness or C.POPUP_BORDER_THICKNESS_DEFAULT)) + 0.5)
	G_reader_settings:saveSetting(C.SETTING_POPUP_BORDER_THICKNESS, thickness)
	return thickness
end

function FloatingDictionary:getPopupBorderDarkness()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_BORDER_DARKNESS)
	if type(saved) ~= "number" then
		return C.POPUP_BORDER_DARKNESS_DEFAULT
	end
	return math.max(C.POPUP_BORDER_DARKNESS_MIN, math.min(C.POPUP_BORDER_DARKNESS_MAX, saved))
end

function FloatingDictionary:setPopupBorderDarkness(darkness)
	darkness = math.max(C.POPUP_BORDER_DARKNESS_MIN, math.min(C.POPUP_BORDER_DARKNESS_MAX, darkness or C.POPUP_BORDER_DARKNESS_DEFAULT))
	G_reader_settings:saveSetting(C.SETTING_POPUP_BORDER_DARKNESS, darkness)
	return darkness
end

-- Converts the persisted 0.0-1.0 darkness into the grayscale Blitbuffer
-- color used by the popup FrameContainers: 1.0 (fully dark) maps to black
-- (0), 0.0 (fully light) maps to white (255), matching how "Gray highlight
-- opacity" maps its own 0.0-1.0 setting to a paint intensity.
function FloatingDictionary:getPopupBorderColor()
	local darkness = self:getPopupBorderDarkness()
	local level = math.floor((1 - darkness) * 255 + 0.5)
	level = math.max(0, math.min(255, level))
	return Blitbuffer.Color8(level)
end

-- Popup corner shape ("default", "rounded", or "square"). Saved preference is
-- preserved when switching to Kindle (which renders square regardless).
function FloatingDictionary:getPopupCorners()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_CORNERS)
	if type(saved) == "string" and C.VALID_POPUP_CORNERS[saved] then
		return saved
	end
	return C.POPUP_CORNERS_DEFAULT
end

function FloatingDictionary:setPopupCorners(mode)
	if not C.VALID_POPUP_CORNERS[mode] then
		mode = C.POPUP_CORNERS_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_POPUP_CORNERS, mode)
	return mode
end

-- Language ------------------------------------------------------------------
-- Independent of KOReader's own system-language setting: this plugin reads
-- its own bundled .po files (see l10n.lua) and lets the user pick a UI
-- language for Floating Dictionary specifically. Selecting a language here
-- immediately closes and reopens the settings menu so every label already
-- on screen re-renders in the newly selected language right away.
function FloatingDictionary:genLanguageMenu()
	local items = {}
	for _idx, lang in ipairs(L10n.AVAILABLE_LANGUAGES) do
		table.insert(items, {
			text = lang.name,
			radio = true,
			checked_func = function()
				return L10n.getLanguage() == lang.code
			end,
			callback = function(touchmenu_instance)
				L10n.setLanguage(lang.code)
				if touchmenu_instance then
					touchmenu_instance:closeMenu()
				end
			end,
		})
	end
	return items
end

-- NOTE: getDisplayMode / setDisplayMode / genDisplayModeMenu have been
-- removed entirely along with the whole "Display mode" feature. Footer
-- visibility is now driven solely by isActionVisible()/isShowExternalButtonsEnabled().

-- Popup style -------------------------------------------------------------

function FloatingDictionary:getPopupStyle()
	local saved = G_reader_settings:readSetting(C.SETTING_POPUP_STYLE)
	for _idx, style in ipairs(Styles.POPUP_STYLES) do
		if style.id == saved then
			return saved
		end
	end
	return C.POPUP_STYLE_DEFAULT
end

function FloatingDictionary:setPopupStyle(style_id)
	local valid = false
	for _idx, style in ipairs(Styles.POPUP_STYLES) do
		if style.id == style_id then
			valid = true
			break
		end
	end
	if not valid then
		style_id = C.POPUP_STYLE_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_POPUP_STYLE, style_id)
end

-- Minimal mode (off by default): works on top of whichever popup style is
-- selected, leaving only the word and its definition on the card.
function FloatingDictionary:isMinimalModeEnabled()
	return G_reader_settings:isTrue(C.SETTING_MINIMAL_MODE)
end

function FloatingDictionary:setMinimalModeEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_MINIMAL_MODE, enabled and true or false)
end

-- Radio-button submenu listing the available popup presentation styles.
-- Selecting one immediately persists it and every render path re-reads
-- getPopupStyle() live (via buildPreviewPayload), so the effect is applied
-- on the very next popup shown -- no restart needed. Every current and
-- future popup feature keeps working identically under any style; only the
-- presentation (layout constants + header CSS) changes -- see the "Popup
-- style" block near the top of this file.
function FloatingDictionary:genPopupStyleMenu()
	local items = {}
	for _idx, style in ipairs(Styles.POPUP_STYLES) do
		table.insert(items, {
			text = style.text,
			radio = true,
			checked_func = function()
				return self:getPopupStyle() == style.id
			end,
			callback = function(touchmenu_instance)
				self:setPopupStyle(style.id)
				-- Refresh the parent Appearance menu in TouchMenu's stack so
				-- inline Kindle options appear/disappear immediately on going back.
				local stack = touchmenu_instance and touchmenu_instance.item_table_stack
				if type(stack) == "table" and #stack > 0 then
					local parent = stack[#stack]
					local updated = self:genAppearanceMenu()
					updated.title = parent and parent.title or _("Appearance")
					stack[#stack] = updated
				end
			end,
		})
	end
	return items
end

-- Preview font family override -------------------------------------------

-- Returns the font *name* the user picked from the settings menu, or nil if
-- they haven't picked one (in which case getDocFontFamily() falls back to
-- the book's font, then the global CRE font, then our own default).
function FloatingDictionary:getFontFamilyOverride()
	local name = G_reader_settings:readSetting(C.SETTING_FONT_FAMILY)
	if name and name ~= "" then
		return name
	end
	return nil
end

function FloatingDictionary:setFontFamilyOverride(name)
	if name and name ~= "" then
		G_reader_settings:saveSetting(C.SETTING_FONT_FAMILY, name)
	else
		G_reader_settings:delSetting(C.SETTING_FONT_FAMILY)
	end
end

-- Builds the "Preview font" radio-button submenu, listing every font face
-- CRE knows about (same list ReaderFont's own font menu uses) plus a
-- "Use book font" entry at the top to go back to the automatic behaviour.
function FloatingDictionary:genFontFamilyMenu()
	local items = {}

	table.insert(items, {
		text = _("Use book font (default)"),
		radio = true,
		checked_func = function()
			return self:getFontFamilyOverride() == nil
		end,
		callback = function()
			self:setFontFamilyOverride(nil)
		end,
	})

	local ok, credoc = pcall(require, "document/credocument")
	if not ok or not credoc or not credoc.engineInit then
		return items
	end
	local ok2, cre = pcall(credoc.engineInit, credoc)
	if not ok2 or not cre or not cre.getFontFaces then
		return items
	end

	local ok3, fonts = pcall(cre.getFontFaces)
	if not ok3 or not fonts then
		return items
	end
	table.sort(fonts, function(a, b)
		return a:lower() < b:lower()
	end)

	for _, font_name in ipairs(fonts) do
		local font_filename, font_faceindex = cre.getFontFaceFilenameAndFaceIndex(font_name)
		if not font_filename then
			font_filename, font_faceindex = cre.getFontFaceFilenameAndFaceIndex(font_name, nil, true)
		end

		table.insert(items, {
			_font_filename = font_filename,
			_font_faceindex = font_faceindex,
			text_func = function()
				local text = font_name
				if font_filename and font_faceindex and FontList and FontList.getLocalizedFontName then
					local ok4, localized = pcall(FontList.getLocalizedFontName, FontList, font_filename, font_faceindex)
					if ok4 and localized then
						text = localized
					end
				end
				return text
			end,
			radio = true,
			checked_func = function()
				return self:getFontFamilyOverride() == font_name
			end,
			callback = function()
				self:setFontFamilyOverride(font_name)
			end,
		})
	end

	items.max_per_page = 8
	return items
end

-- Opens the visual font picker (reuses ButtonBarEditor in font_only mode with
-- a live "lexicon" sample rendered via safeGetFace).
function FloatingDictionary:showFontPickerPopup(touchmenu_instance)
	local ButtonBarEditor = requireLocal("modules/button_bar_editor")
	local editor = ButtonBarEditor:new({
		font_only = true,
		get_font_items = function() return self:genFontFamilyMenu() end,
		border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil,
		border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil,
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance.item_table = self:genAppearanceMenu()
				touchmenu_instance:updateItems()
			end
		end,
	})
	UIManager:show(editor)
	return editor
end

-- Opens the visual PopupAppearanceEditor modal with live wireframe card preview.
function FloatingDictionary:showPopupAppearanceEditor(touchmenu_instance)
	local PopupAppearanceEditor = requireLocal("modules/popup_appearance_editor")
	local dialog_dispatch = {
		card_height = self.showCardHeightDialog,
		font_size = self.showPopupFontSizeDialog,
		border_thickness = self.showPopupBorderThicknessDialog,
		border_darkness = self.showPopupBorderDarknessDialog,
		kindle_top = self.showKindleTopBarHeightDialog,
		kindle_bottom = self.showKindleBottomBarHeightDialog,
	}

	local editor = PopupAppearanceEditor:new({
		get_style = function() return self:getPopupStyle() end,
		set_style = function(s) self:setPopupStyle(s) end,
		get_position = function() return self:getPopupPositionMode() end,
		set_position = function(m) self:setPopupPositionMode(m) end,
		is_minimal = function() return self:isMinimalModeEnabled() end,
		set_minimal = function(v) self:setMinimalModeEnabled(v) end,
		is_fixed_height = function() return self:isCardHeightFixed() end,
		set_fixed_height = function(v) self:setCardHeightFixed(v) end,
		is_animations_enabled = function() return self:areAnimationsEnabled() end,
		set_animations_enabled = function(v) self:setAnimationsEnabled(v) end,
		is_breadcrumbs_enabled = function() return self:isBreadcrumbsEnabled() end,
		set_breadcrumbs_enabled = function(v) self:setBreadcrumbsEnabled(v) end,
		get_card_height = function() return self:getCardHeightRatio() end,
		set_card_height = function(r) self:setCardHeightRatio(r) end,
		get_font_size = function() return self:getPopupFontSize() end,
		set_font_size = function(sz) self:setPopupFontSize(sz) end,
		get_border_thickness = function() return self:getPopupBorderThickness() end,
		set_border_thickness = function(t) self:setPopupBorderThickness(t) end,
		get_border_darkness = function() return self:getPopupBorderDarkness() end,
		set_border_darkness = function(d) self:setPopupBorderDarkness(d) end,
		get_border_color = function() return self:getPopupBorderColor() end,
		get_corners = function() return self:getPopupCorners() end,
		set_corners = function(m) self:setPopupCorners(m) end,
		get_kindle_top_height = function() return self:getKindleTopBarHeight() end,
		set_kindle_top_height = function(h) self:setKindleTopBarHeight(h) end,
		get_kindle_bottom_height = function() return self:getKindleBottomBarHeight() end,
		set_kindle_bottom_height = function(h) self:setKindleBottomBarHeight(h) end,
		get_active_font_face_info = function()
			local override = self:getFontFamilyOverride()
			if not override then
				return nil, nil
			end
			for _i, item in ipairs(self:genFontFamilyMenu()) do
				if item.checked_func and item.checked_func() and item._font_filename then
					return item._font_filename, item._font_faceindex
				end
			end
			return nil, nil
		end,
		on_open_dialog = function(kind, ed)
			local fn = dialog_dispatch[kind]
			if not fn then
				return
			end
			local shim = {
				updateItems = function()
					if ed and not ed._closed then
						ed:rebuild()
					end
				end,
			}
			fn(self, shim)
		end,
		on_open_buttons = type(self.showButtonBarEditor) == "function" and function()
			self:showButtonBarEditor(nil)
		end or nil,
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance.item_table = self:genAppearanceMenu()
				touchmenu_instance:updateItems()
			end
		end,
	})
	UIManager:show(editor)
	return editor
end

-- SpinWidget picker for card height (20-100% of screen height), matching
-- font size and border pickers (no virtual keyboard).
function FloatingDictionary:showCardHeightDialog(touchmenu_instance)
	local min_percent = math.floor(C.CARD_HEIGHT_RATIO_MIN * 100 + 0.5)
	local max_percent = math.floor(C.CARD_HEIGHT_RATIO_MAX * 100 + 0.5)
	local default_percent = math.floor(C.PANEL_MAX_HEIGHT_RATIO * 100 + 0.5)
	local current_percent = math.floor(self:getCardHeightRatio() * 100 + 0.5)

	local is_fixed = self:isCardHeightFixed()

	UIManager:show(SpinWidget:new{
		title_text = is_fixed and _("Card height") or _("Max card height"),
		info_text = T(
			is_fixed
				and _("Percentage of the screen height used by the dictionary card (%1-%2).")
				or _("Maximum percentage of the screen height (%1-%2). Short definitions shrink to fit below this limit."),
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
		callback = function(spin)
			self:setCardHeightRatio(spin.value / 100)
			if G_reader_settings and G_reader_settings.flush then
				G_reader_settings:flush()
			end
			if touchmenu_instance then
				touchmenu_instance.item_table = self:genAppearanceMenu()
				touchmenu_instance:updateItems()
			end
		end,
	})
end

-- Popup font size dialog ------------------------------------------------------
-- Same SpinWidget-based picker (increment/decrement + confirm) used below for
-- "Popup border thickness", for visual/interaction consistency. Uses
-- SpinWidget's value_table/value_index mode (the same mechanism KOReader's
-- own menus use for picking among a fixed list of values) so only the sizes
-- in POPUP_FONT_SIZES are ever selectable, instead of a continuous range.
-- Applied to every dictionary popup (read fresh each time a popup is built
-- via getPopupFontSize, so the new value takes effect immediately on the
-- very next popup shown -- no restart needed) and persisted so it's
-- remembered across app restarts.
function FloatingDictionary:showPopupFontSizeDialog(touchmenu_instance)
	local current_size = self:getPopupFontSize()
	local current_index = 1
	for i, size in ipairs(C.POPUP_FONT_SIZES) do
		if size == current_size then
			current_index = i
			break
		end
	end

	UIManager:show(SpinWidget:new{
		title_text = _("Popup font size"),
		info_text = _("Font size for the word/definition text in every dictionary popup."),
		value_table = C.POPUP_FONT_SIZES,
		value_index = current_index,
		value_step = 1,
		value_hold_step = 2,
		ok_text = _("Set"),
		callback = function(spin)
			self:setPopupFontSize(spin.value)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

-- Popup border dialogs -------------------------------------------------------
-- Same SpinWidget-based picker (increment/decrement + confirm) KOReader's
-- own "Gray highlight opacity" setting uses, reused here for consistency
-- with the rest of the KOReader UI. Applies to every dictionary popup card
-- (see getPopupBorderColor/getPopupBorderThickness, read fresh each time a
-- popup is built, so the new value takes effect immediately on the very
-- next popup shown -- no restart needed).
function FloatingDictionary:showPopupBorderThicknessDialog(touchmenu_instance)
	UIManager:show(SpinWidget:new{
		title_text = _("Popup border thickness"),
		info_text = T(
			_("Border thickness, in pixels, for every dictionary popup (%1-%2)."),
			C.POPUP_BORDER_THICKNESS_MIN, C.POPUP_BORDER_THICKNESS_MAX
		),
		value = self:getPopupBorderThickness(),
		value_min = C.POPUP_BORDER_THICKNESS_MIN,
		value_max = C.POPUP_BORDER_THICKNESS_MAX,
		value_step = 1,
		value_hold_step = 2,
		ok_text = _("Set"),
		callback = function(spin)
			self:setPopupBorderThickness(spin.value)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

function FloatingDictionary:showPopupBorderDarknessDialog(touchmenu_instance)
	UIManager:show(SpinWidget:new{
		title_text = _("Popup border darkness"),
		info_text = _("Border darkness for every dictionary popup, from 0 (white/invisible) to 1 (solid black)."),
		value = self:getPopupBorderDarkness(),
		value_min = C.POPUP_BORDER_DARKNESS_MIN,
		value_max = C.POPUP_BORDER_DARKNESS_MAX,
		value_step = C.POPUP_BORDER_DARKNESS_STEP,
		value_hold_step = C.POPUP_BORDER_DARKNESS_STEP * 2,
		precision = "%.1f",
		ok_text = _("Set"),
		callback = function(spin)
			self:setPopupBorderDarkness(spin.value)
			if touchmenu_instance then
				touchmenu_instance:updateItems()
			end
		end,
	})
end

-- Default OFF, unlike most of this plugin's other toggles (which default
-- to nilOrTrue/on): Smart Highlight changes what a 2+ word selection *does*
-- (silently highlights instead of offering a dictionary lookup / the
-- Highlight-Add Note card), so an opt-in default keeps existing users'
-- current behavior unchanged until they deliberately turn it on.
function FloatingDictionary:isSmartHighlightEnabled()
	return G_reader_settings:isTrue(C.SETTING_SMART_HIGHLIGHT_ENABLED)
end

function FloatingDictionary:setSmartHighlightEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_SMART_HIGHLIGHT_ENABLED, enabled and true or false)
end

-- On/off switch for the small menu (FloatingActionMenu). Runtime display also
-- requires the master "Enable Floating Dictionary" toggle (isPreviewEnabled)
-- in reader_patches.lua and showFloatingActionMenuForSelection.
-- Forced off while the card is tall (it would overlap the menu);
-- the saved preference is kept and applies again at smaller heights.
function FloatingDictionary:isSmallMenuEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_SMALL_MENU_ENABLED)
		and self:getCardHeightRatio() < C.SMALL_MENU_MAX_CARD_RATIO
end

function FloatingDictionary:setSmallMenuEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_SMALL_MENU_ENABLED, enabled and true or false)
end

function FloatingDictionary:getInterfaceFontSize()
	return Screen:scaleBySize(self:getPopupFontSize())
end

end

return M
