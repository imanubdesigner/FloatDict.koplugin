local Device = require("device")
local Size = require("ui/size")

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
local Screen = Device.screen

local Constants = {}

-- Declared up-front so FloatingDictAnim.isEnabled() and settings share one key.
Constants.SETTING_ANIMATIONS_ENABLED = "floatingdictionary_animations_enabled"

-- UI constants ---------------------------------------------------------------

Constants.UI_FONT_FACE = "Noto Sans"
Constants.UI_FONT_SIZE = 20

-- Default card height (fraction of screen height) and the selectable range
-- exposed in the KOReader settings menu. The actual value in effect is
-- read from SETTING_CARD_HEIGHT_RATIO via FloatingDictionary:getCardHeightRatio().
Constants.PANEL_MAX_HEIGHT_RATIO = 0.38
Constants.CARD_HEIGHT_RATIO_MIN = 0.20
Constants.CARD_HEIGHT_RATIO_MAX = 1.00
-- At or above this height ratio (or when the card leaves too little space
-- outside for reliable e-ink tap-to-dismiss), the popup shows a top-right
-- Close button so the user is never trapped on devices without a Back key,
-- and reserves top safe-area clearance so the card never slices across a top
-- status/header bar (clock, title, battery) on Kindle/Kobo.
Constants.CARD_FULLSCREEN_CLOSE_RATIO = 0.85
-- Popup position availability (same rule with Fixed card height on or off):
-- "Near word" is offered up to NEAR_WORD_MAX_CARD_RATIO; at or above
-- POSITION_LOCK_CARD_RATIO no position can be picked, the card fills most of
-- the screen.
Constants.NEAR_WORD_MAX_CARD_RATIO = 0.50
Constants.POSITION_LOCK_CARD_RATIO = Constants.CARD_FULLSCREEN_CLOSE_RATIO
-- At or above this card height the small menu is forced off: card and menu
-- would overlap, and the footer already offers the same buttons.
Constants.SMALL_MENU_MAX_CARD_RATIO = 0.60
-- Defensive suppression ceiling for live card height inside FloatingActionMenu
-- (also suppresses whenever no position avoids overlapping the card and word).
Constants.SMALL_MENU_OVERLAP_SUPPRESS_RATIO = 0.80
Constants.CARD_FULLSCREEN_TOP_CLEARANCE = Screen:scaleBySize(30)
Constants.MIN_CONTENT_WIDTH = Screen:scaleBySize(120)

Constants.KOREADER_ICON_SIZE = Screen:scaleBySize(24)
Constants.BUTTON_HEIGHT = Screen:scaleBySize(12)
Constants.BUTTON_SEPARATOR_WIDTH = math.max(1, Screen:scaleBySize(1))

-- CARD_RADIUS is still used directly by FloatingDictionaryButtonSettingsPopup
-- (the footer button reorder/show-hide dialog), which is a separate KOReader
-- settings-style surface, not part of the dictionary card itself, so it
-- intentionally stays fixed regardless of which popup style is active.
Constants.CARD_RADIUS = Screen:scaleBySize(14)

-- Popup border thickness/darkness: user-configurable from the settings menu
-- (same SpinWidget dialog KOReader itself uses for things like "Gray
-- highlight opacity"), applied to every dictionary popup card (the main
-- preview card and the footer button-settings card). Thickness is in
-- pixels; darkness is 0.0 (white/invisible) - 1.0 (solid black), converted
-- to a grayscale color via Blitbuffer.Color8 wherever the border is drawn.
Constants.SETTING_POPUP_BORDER_THICKNESS = "floatingdictionary_popup_border_thickness"
Constants.SETTING_POPUP_BORDER_DARKNESS = "floatingdictionary_popup_border_darkness"
Constants.POPUP_BORDER_THICKNESS_DEFAULT = Size.border.thin
Constants.POPUP_BORDER_THICKNESS_MIN = 0
Constants.POPUP_BORDER_THICKNESS_MAX = 10
Constants.POPUP_BORDER_DARKNESS_DEFAULT = 1.0 -- matches the previous fixed Blitbuffer.COLOR_DARK_GRAY look
Constants.POPUP_BORDER_DARKNESS_MIN = 0.0
Constants.POPUP_BORDER_DARKNESS_MAX = 1.0
Constants.POPUP_BORDER_DARKNESS_STEP = 0.1

-- Popup corner shape ("default" follows the active popup style, "rounded"
-- forces CARD_RADIUS, "square" forces 0). Kindle stays square (top_border_only).
Constants.SETTING_POPUP_CORNERS = "floatingdictionary_popup_corners"
Constants.POPUP_CORNERS_DEFAULT = "default"
Constants.POPUP_CORNERS_ROUNDED = "rounded"
Constants.POPUP_CORNERS_SQUARE = "square"
Constants.VALID_POPUP_CORNERS = {
	[Constants.POPUP_CORNERS_DEFAULT] = true,
	[Constants.POPUP_CORNERS_ROUNDED] = true,
	[Constants.POPUP_CORNERS_SQUARE] = true,
}

-- Cascade breadcrumb: a thin strip glued to the top of the card, above the
-- word/definition area, showing the trail of lookups that led to the one
-- currently shown (e.g. "... -> Patas -> Pelo -> ADN -> Vivo -> Hidrocarburo").
-- Its font size/spacing are now per-style (see POPUP_STYLE_LAYOUT); only the
-- arrow/ellipsis glyphs themselves (not style-dependent) stay fixed here.
Constants.BREADCRUMB_ARROW_TEXT = " \xE2\x86\x92 " -- " -> " (U+2192 RIGHTWARDS ARROW)
Constants.BREADCRUMB_ELLIPSIS_TEXT = "..."
-- Hard cap on how many cards a cascade session keeps stacked at once. Once a
-- new lookup would exceed this, the oldest (bottom of the stack) card is
-- dropped to make room, sliding the window forward -- this is what keeps an
-- overeager chain of cross-references ("word -> word -> word -> ...") from
-- growing without bound. The breadcrumb's leading "..." communicates that
-- older steps exist even when they're no longer literally in the stack.
Constants.CASCADE_MAX_DEPTH = 4
Constants.WIKI_CASCADE_MAX_DEPTH = 12
Constants.WIKI_CACHE_TEXT_LIMIT = 3
Constants.WIKI_FULLPAGE_MAX_LIVE = 2
Constants.ICON_SEARCH = "appbar.search"
Constants.ICON_SETTINGS = "appbar.settings"
Constants.ICON_PREVIOUS = "chevron.left"
Constants.ICON_NEXT = "chevron.right"
Constants.ICON_CLOSE = "close"

Constants.SETTING_ENABLED = "floatingdictionary_enabled"
Constants.SETTING_VISIBLE_ACTIONS = "floatingdictionary_visible_actions"
Constants.SETTING_ACTIONS_ORDER = "floatingdictionary_actions_order"
Constants.SETTING_SMALL_MENU_BUTTONS = "floatingdictionary_smallmenu_buttons"
-- Per-action custom footer button labels. Only actions that render as a
-- text-fallback button (see getActionIconSpec/getButtonInitial) are
-- affected; an empty/unset entry means "use the default initial letter".
Constants.SETTING_ACTION_CUSTOM_LABELS = "floatingdictionary_action_custom_labels"
-- Per-action custom SVG/PNG icon, chosen from floatingdictionary-images/ or
-- any user-selected folder. When set for an action, it takes priority over
-- the bundled default icon and that action's custom text label (see
-- getActionIconSpec/getActionCustomIcon); DEFAULT_ICON_NONE_SENTINEL forces
-- text for that button even while Button display is set to "icons".
Constants.SETTING_ACTION_CUSTOM_ICONS = "floatingdictionary_action_custom_icons"
Constants.DEFAULT_ICON_NONE_SENTINEL = "__none__"
Constants.DEFAULT_ICON_USE_BUNDLE_SENTINEL = "__icon__"
-- Global button display mode ("icons" | "text" | "mixed") and default icon
-- family ("line" | "duotone") for bundled SVGs in floatingdictionary-images/.
-- SETTING_BUTTON_DISPLAY_BASE remembers whether un-overridden buttons default
-- to "icons" or "text" while in "mixed" mode.
Constants.SETTING_BUTTON_DISPLAY = "floatingdictionary_button_display"
Constants.SETTING_BUTTON_DISPLAY_BASE = "floatingdictionary_button_display_base"
Constants.BUTTON_DISPLAY_ICONS = "icons"
Constants.BUTTON_DISPLAY_TEXT = "text"
Constants.BUTTON_DISPLAY_MIXED = "mixed"
Constants.BUTTON_DISPLAY_DEFAULT = Constants.BUTTON_DISPLAY_ICONS
Constants.SETTING_ICON_SET = "floatingdictionary_icon_set"
Constants.ICON_SET_LINE = "line"
Constants.ICON_SET_DUOTONE = "duotone"
Constants.ICON_SET_CUSTOM = "custom"
Constants.ICON_SET_DEFAULT = Constants.ICON_SET_LINE
-- Optional user-chosen directory for browsing/previewing custom button icons
-- (persisted so picking icons across multiple buttons stays in that folder).
Constants.SETTING_CUSTOM_ICONS_DIR = "floatingdictionary_custom_icons_dir"
-- Name of the default folder (inside the plugin's own directory) shipped with
-- bundled .svg files for use as button icons.
Constants.CUSTOM_ICONS_DIR_NAME = "floatingdictionary-images"

-- Persisted, user-defined display order for *installed dictionaries*
-- (definitions, translations, synonyms, antonyms, etymology, conjugations,
-- pronunciation, usage examples, thesauri, or any other kind KOReader can
-- query). Stored as a plain array of dictionary display names (the same
-- strings returned by getInstalledDictionaryNames/reported in result.dict),
-- most-preferred first.
Constants.SETTING_DICTIONARY_ORDER = "floatingdictionary_dictionary_order"
-- Per-book opt-out setting (stored in doc_settings; defaults to true): when a
-- book has at least one dictionary in KOReader's `preferred_dictionaries`,
-- query and display only those pinned dictionaries instead of appending
-- globally enabled dictionaries.
Constants.SETTING_PINNED_DICTS_ONLY = "floatingdictionary_pinned_dicts_only"
-- Global Word Review setting (stored in G_reader_settings; defaults to false):
-- when true and the current book has pinned dictionaries, limit Word Review
-- definitions to pinned dictionaries instead of searching all active dicts.
Constants.SETTING_WORDREVIEW_PINNED_ONLY = "floatingdictionary_wordreview_pinned_only"
-- Global set of dictionaries explicitly marked by the user as bilingual /
-- translation dictionaries (`{ [bookname] = true }`). Marked dictionaries are
-- hidden behind a 1-tap toggle while reading so monolingual definitions appear
-- first; when SETTING_BILINGUAL_FALLBACK is true (default), bilingual hits are
-- shown automatically whenever monolingual dictionaries find nothing.
Constants.SETTING_BILINGUAL_DICTS = "floatingdictionary_bilingual_dicts"
Constants.SETTING_BILINGUAL_FALLBACK = "floatingdictionary_bilingual_fallback"
Constants.SETTING_BILINGUAL_INLINE_LINK = "floatingdictionary_bilingual_inline_link"
Constants.SETTING_SHOW_EXTERNAL_BUTTONS = "floatingdictionary_show_external_buttons"
Constants.SETTING_PIN_CLOSE_RIGHT = "floatingdictionary_pin_close_right"
-- Smart Highlight: when enabled, a 2+ word selection is silently turned into
-- a plain KOReader highlight (no dictionary popup, no FloatingActionMenu,
-- no dialog of any kind) instead of going through this plugin's normal
-- phrase-selection flow. Off by default.
Constants.SETTING_SMART_HIGHLIGHT_ENABLED = "floatingdictionary_smart_highlight_enabled"
-- Small menu (FloatingActionMenu -- the compact "Highlight / Add Note / Save
-- for review / ..." card shown next to a selection): its own on/off switch,
-- gated by the master "Enable Floating Dictionary" toggle (isPreviewEnabled).
Constants.SETTING_SMALL_MENU_ENABLED = "floatingdictionary_small_menu_enabled"
-- Popup text size (an absolute point size from the fixed POPUP_FONT_SIZES
-- list), user-configurable from the settings menu.
Constants.SETTING_POPUP_FONT_SIZE = "floatingdictionary_popup_font_size"
-- Card height as a fraction of the screen height, user-configurable from the
-- KOReader settings menu.
Constants.SETTING_CARD_HEIGHT_RATIO = "floatingdictionary_card_height_ratio"
-- When true, keep the card fixed at the configured max height instead of
-- shrinking dynamically to fit short definitions.
Constants.SETTING_CARD_FIXED_HEIGHT = "floatingdictionary_card_fixed_height"
-- When true (default), show the cascade word trail (e.g. "word -> word")
-- on depth >= 2 lookups. In Kobo Compact it fits inline in the header when
-- space allows, falling back to a separate top row when crowded.
Constants.SETTING_SHOW_BREADCRUMBS = "floatingdictionary_show_breadcrumbs"
-- Whether the dictionary popup hugs the selected word itself, anchors flush to
-- the top/bottom screen edge dynamically, or stays pinned to the top, center,
-- or bottom.
Constants.SETTING_POPUP_POSITION_MODE = "floatingdictionary_popup_position_mode"
Constants.POPUP_POSITION_NEAR_WORD = "near_word"
Constants.POPUP_POSITION_SCREEN_EDGE = "screen_edge"
Constants.POPUP_POSITION_TOP = "top"
Constants.POPUP_POSITION_CENTER = "center"
Constants.POPUP_POSITION_BOTTOM = "bottom"
Constants.VALID_POPUP_POSITION_MODES = {
	[Constants.POPUP_POSITION_NEAR_WORD] = true,
	[Constants.POPUP_POSITION_SCREEN_EDGE] = true,
	[Constants.POPUP_POSITION_TOP] = true,
	[Constants.POPUP_POSITION_CENTER] = true,
	[Constants.POPUP_POSITION_BOTTOM] = true,
}
-- Name (not path) of a font face the user picked from the settings menu to
-- always use in the preview, overriding the book/global-CRE font detection
-- done by getDocFontFamily(). nil/unset means "use the book's font" (default).
Constants.SETTING_FONT_FAMILY = "floatingdictionary_font_family"

-- FastDict: whether instant (in-process) lookups are enabled.
Constants.SETTING_FASTDICT_ENABLED = "floatingdictionary_fastdict_enabled"

-- Floating Translate & Floating Wikipedia (independent toggles, default ON).
Constants.SETTING_FLOATING_TRANSLATE_ENABLED = "floatingdictionary_floating_translate_enabled"
Constants.SETTING_TRANSLATE_ENGINE = "floatingdictionary_translate_engine"
Constants.SETTING_TRANSLATE_DEEPL_KEY = "floatingdictionary_translate_deepl_key"
Constants.SETTING_TRANSLATE_GEMINI_KEY = "floatingdictionary_translate_gemini_key"
Constants.SETTING_TRANSLATE_GEMINI_MODEL = "floatingdictionary_translate_gemini_model"
Constants.SETTING_TRANSLATE_SHOW_HEADER = "floatingdictionary_translate_show_header"
Constants.SETTING_TRANSLATE_INHERIT_BUTTONS = "floatingdictionary_translate_inherit_buttons"
Constants.SETTING_TRANSLATE_BUTTONS_ORDER = "floatingdictionary_translate_buttons_order"
Constants.SETTING_TRANSLATE_VISIBLE_BUTTONS = "floatingdictionary_translate_visible_buttons"
Constants.SETTING_FLOATING_WIKIPEDIA_ENABLED = "floatingdictionary_floating_wikipedia_enabled"
Constants.SETTING_WIKIPEDIA_FULLPAGE_ENABLED = "floatingdictionary_wikipedia_fullpage_enabled"
Constants.SETTING_WIKIPEDIA_FULLPAGE_STYLE = "floatingdictionary_wikipedia_fullpage_style"
Constants.SETTING_WIKIPEDIA_FULLPAGE_CORNERS = "floatingdictionary_wikipedia_fullpage_corners"
Constants.SETTING_WIKIPEDIA_FULLPAGE_BREADCRUMBS = "floatingdictionary_wikipedia_fullpage_breadcrumbs"
Constants.WIKIPEDIA_FULLPAGE_STYLE_DEFAULT = "kobo"
Constants.WIKIPEDIA_FULLPAGE_CORNERS_DEFAULT = Constants.POPUP_CORNERS_SQUARE
Constants.VALID_WIKIPEDIA_FULLPAGE_CORNERS = {
	[Constants.POPUP_CORNERS_SQUARE] = true,
	[Constants.POPUP_CORNERS_ROUNDED] = true,
}
Constants.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON = "floatingdictionary_wikipedia_show_full_button"
Constants.SETTING_WIKIPEDIA_SHOW_IMAGES = "floatingdictionary_wikipedia_show_images"
Constants.SETTING_WIKIPEDIA_IMAGE_SIZE = "floatingdictionary_wikipedia_image_size"
Constants.SETTING_WIKIPEDIA_CARD_HEIGHT_RATIO = "floatingdictionary_wikipedia_card_height_ratio"
Constants.WIKIPEDIA_CARD_HEIGHT_DEFAULT_CUSTOM = 0.75
Constants.WIKIPEDIA_IMAGE_SIZE_SMALL = "small"
Constants.WIKIPEDIA_IMAGE_SIZE_MEDIUM = "medium"
Constants.WIKIPEDIA_IMAGE_SIZE_LARGE = "large"
Constants.WIKIPEDIA_IMAGE_SIZE_DEFAULT = Constants.WIKIPEDIA_IMAGE_SIZE_SMALL
Constants.WIKIPEDIA_IMAGE_SIZE_RATIOS = {
	[Constants.WIKIPEDIA_IMAGE_SIZE_SMALL] = 0.28,
	[Constants.WIKIPEDIA_IMAGE_SIZE_MEDIUM] = 0.42,
	[Constants.WIKIPEDIA_IMAGE_SIZE_LARGE] = 0.55,
}
Constants.WIKIPEDIA_IMAGE_SIZE_WIDTH_RATIOS = {
	[Constants.WIKIPEDIA_IMAGE_SIZE_SMALL] = 0.35,
	[Constants.WIKIPEDIA_IMAGE_SIZE_MEDIUM] = 0.55,
	[Constants.WIKIPEDIA_IMAGE_SIZE_LARGE] = 0.85,
}
Constants.SETTING_WIKIPEDIA_INHERIT_BUTTONS = "floatingdictionary_wikipedia_inherit_buttons"
Constants.SETTING_WIKIPEDIA_BUTTONS_ORDER = "floatingdictionary_wikipedia_buttons_order"
Constants.SETTING_WIKIPEDIA_VISIBLE_BUTTONS = "floatingdictionary_wikipedia_visible_buttons"
Constants.SETTING_WIKIPEDIA_FULLPAGE_INHERIT_BUTTONS = "floatingdictionary_wikipedia_fullpage_inherit_buttons"
Constants.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER = "floatingdictionary_wikipedia_fullpage_buttons_order"
Constants.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS = "floatingdictionary_wikipedia_fullpage_visible_buttons"

Constants.TRANSLATE_ENGINE_GOOGLE = "google"
Constants.TRANSLATE_ENGINE_DEEPL = "deepl"
Constants.TRANSLATE_ENGINE_GEMINI = "gemini"
Constants.TRANSLATE_ENGINE_DEFAULT = Constants.TRANSLATE_ENGINE_GOOGLE
Constants.TRANSLATE_GEMINI_MODEL_DEFAULT = "gemini-3.5-flash-lite"

-- X-Ray integration (optional; uses active xray.koplugin via self.ui.xray).
Constants.SETTING_XRAY_INTEGRATION_ENABLED = "floatingdictionary_xray_integration_enabled"
Constants.SETTING_XRAY_RESULT_POSITION = "floatingdictionary_xray_result_position"
Constants.XRAY_POSITION_FIRST = "first"
Constants.XRAY_POSITION_LAST = "last"
Constants.VALID_XRAY_POSITIONS = {
	[Constants.XRAY_POSITION_FIRST] = true,
	[Constants.XRAY_POSITION_LAST] = true,
}
Constants.XRAY_MAX_RESULTS = 3
Constants.XRAY_MIN_FALLBACK_SCORE = 95

-- Updater settings -----------------------------------------------------------
Constants.SETTING_UPDATE_DEV_BRANCH = "floatingdictionary_update_dev_branch"
Constants.SETTING_UPDATE_INSTALL_SOURCE = "floatingdictionary_update_install_source"

-- Popup style keys -----------------------------------------------------------
Constants.SETTING_POPUP_STYLE = "floatingdictionary_popup_style"
Constants.POPUP_STYLE_CLASSIC = "classic"
Constants.POPUP_STYLE_KOBO = "kobo"
Constants.POPUP_STYLE_KOBO_COMPACT = "kobo_compact"
-- "Kindle": word on top, definition body, dictionary source citation last
-- (italic, flush left, hairline rule above it).
Constants.POPUP_STYLE_KINDLE = "kindle"
Constants.POPUP_STYLE_DEFAULT = Constants.POPUP_STYLE_CLASSIC

-- Minimal mode: any popup style, reduced to just the word and its definition.
Constants.SETTING_MINIMAL_MODE = "floatingdictionary_minimal_mode"

-- Kindle style customization settings ----------------------------------------
Constants.SETTING_KINDLE_TAB_ICONS = "floatingdictionary_kindle_tab_icons"
Constants.SETTING_KINDLE_TOP_BAR_HEIGHT = "floatingdictionary_kindle_top_bar_height"
Constants.SETTING_KINDLE_BOTTOM_BAR_HEIGHT = "floatingdictionary_kindle_bottom_bar_height"
Constants.KINDLE_TOP_BAR_HEIGHT_DEFAULT = 40
Constants.KINDLE_TOP_BAR_HEIGHT_MIN = 24
Constants.KINDLE_TOP_BAR_HEIGHT_MAX = 90
Constants.KINDLE_BOTTOM_BAR_HEIGHT_DEFAULT = 46
Constants.KINDLE_BOTTOM_BAR_HEIGHT_MIN = 26
Constants.KINDLE_BOTTOM_BAR_HEIGHT_MAX = 96
-- Virtual action ids used only for customizing dedicated UI icons via the
-- standard icon picker (never included in C.ACTIONS).
Constants.ACTION_KINDLE_DICTIONARY = "kindle_dictionary"
Constants.ACTION_CLOSE = "close_button"
Constants.ACTION_WIKI_FULL = "wiki_full"
Constants.ACTION_WIKI_LANG = "wiki_lang"
Constants.ACTION_WIKI_EPUB = "wiki_epub"
Constants.ACTION_TRANSLATE_COPY = "tr_copy"
Constants.ACTION_TRANSLATE_DETAILS = "tr_details"

-- Popup text size: a fixed, user-chosen point size (not a delta off
-- UI_FONT_SIZE).
Constants.POPUP_FONT_SIZES = { 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 34, 38, 44 }
Constants.POPUP_FONT_SIZE_DEFAULT = Constants.UI_FONT_SIZE

-- Footer & small-menu action identifiers and registries ----------------------
Constants.ACTION_HIGHLIGHT = "highlight"
Constants.ACTION_SEARCH_BOOK = "search_book"
Constants.ACTION_WIKIPEDIA = "wikipedia"
Constants.ACTION_VOCABULARY = "vocabulary"
Constants.ACTION_TRANSLATE = "translate"
Constants.ACTION_BILINGUAL = "bilingual"
Constants.ACTION_EDIT_WORD = "edit_word"
Constants.ACTION_SEARCH_DICT = "search_dict"
Constants.ACTION_COPY = "copy"
Constants.ACTION_LOOKUP_HISTORY = "lookup_history"
Constants.ACTION_OPEN_VOCAB = "open_vocab"
Constants.ACTION_CLOSE_POPUP = "close_popup"
Constants.ACTION_SETTINGS = "settings"
Constants.ACTION_NAV_PREV = "nav_prev"
Constants.ACTION_NAV_NEXT = "nav_next"
Constants.ACTION_WORD_PREV = "word_prev"
Constants.ACTION_WORD_NEXT = "word_next"
Constants.ACTION_EXTERNAL = "external_plugins"

Constants.SMALL_MENU_ACTION_ADD_NOTE = "sm_add_note"

-- Order here is also the default order buttons are drawn in the footer
-- (the user can reorder and hide them from the gear-icon settings popup).
Constants.ACTIONS = {
	{ id = Constants.ACTION_NAV_PREV, label = _("Previous result"), short_label = _("Prev"), kind = "nav_prev" },
	{ id = Constants.ACTION_HIGHLIGHT, label = _("Highlight"), short_label = _("Highlight") },
	{ id = Constants.ACTION_SEARCH_BOOK, label = _("Fulltext search"), short_label = _("Search") },
	{ id = Constants.ACTION_WIKIPEDIA, label = _("Wikipedia"), short_label = _("Wiki") },
	{ id = Constants.ACTION_VOCABULARY, label = _("Save for review"), short_label = _("Save") },
	{ id = Constants.ACTION_TRANSLATE, label = _("Translate"), short_label = _("Translate") },
	{ id = Constants.ACTION_BILINGUAL, label = _("Bilingual"), short_label = _("Bilingual"), kind = "bilingual", default_hidden = true },
	{ id = Constants.ACTION_WIKI_FULL, label = _("Full"), short_label = _("Full"), kind = "context_button", card_context = "wikipedia" },
	{ id = Constants.ACTION_WIKI_LANG, label = _("Language"), short_label = _("Language"), kind = "context_button", card_context = "wikipedia" },
	{ id = Constants.ACTION_TRANSLATE_COPY, label = _("Copy"), short_label = _("Copy"), kind = "context_button", card_context = "translate" },
	{ id = Constants.ACTION_TRANSLATE_DETAILS, label = _("Details"), short_label = _("Details"), kind = "context_button", card_context = "translate" },
	{ id = Constants.ACTION_EDIT_WORD, label = _("Edit word"), short_label = _("Edit"), default_hidden = true },
	{ id = Constants.ACTION_SEARCH_DICT, label = _("Search dictionary"), short_label = _("Dict"), default_hidden = true },
	{ id = Constants.ACTION_COPY, label = _("Copy selected text"), short_label = _("Copy"), default_hidden = true },
	{ id = Constants.ACTION_LOOKUP_HISTORY, label = _("Lookup history"), short_label = _("History"), default_hidden = true },
	{ id = Constants.ACTION_OPEN_VOCAB, label = _("Vocabulary Builder"), short_label = _("Vocab"), default_hidden = true },
	{ id = Constants.SMALL_MENU_ACTION_ADD_NOTE, label = _("Add Note"), short_label = _("Note"), default_hidden = true },
	{ id = Constants.ACTION_SETTINGS, label = _("Settings"), short_label = _("Settings"), default_hidden = true },
	{ id = Constants.ACTION_CLOSE_POPUP, label = _("Close popup"), short_label = _("Close"), default_hidden = true },
	{ id = Constants.ACTION_EXTERNAL, label = _("Buttons from other plugins"), short_label = "+", kind = "external" },
	{ id = Constants.ACTION_WIKI_EPUB, label = _("Save as EPUB"), short_label = _("EPUB"), footer_label = _("EPUB"), kind = "context_button", card_context = "wikipedia_fullpage" },
	{ id = Constants.ACTION_WORD_PREV, label = _("Previous word"), short_label = "↑", kind = "word_prev", default_hidden = true },
	{ id = Constants.ACTION_WORD_NEXT, label = _("Next word"), short_label = "↓", kind = "word_next", default_hidden = true },
	{ id = Constants.ACTION_NAV_NEXT, label = _("Next result"), short_label = _("Next"), kind = "nav_next" },
}

Constants.ACTION_BY_ID = {}
for _, action in ipairs(Constants.ACTIONS) do
	Constants.ACTION_BY_ID[action.id] = action
end

Constants.SMALL_MENU_ACTIONS = {
	{ id = Constants.SMALL_MENU_ACTION_ADD_NOTE, label = _("Add Note"), short_label = _("Note") },
}

Constants.SMALL_MENU_ACTION_BY_ID = {}
for _, action in ipairs(Constants.SMALL_MENU_ACTIONS) do
	Constants.SMALL_MENU_ACTION_BY_ID[action.id] = action
end

Constants.TRANSLATE_ALLOWED_ACTIONS = {
	[Constants.ACTION_HIGHLIGHT] = true,
	[Constants.SMALL_MENU_ACTION_ADD_NOTE] = true,
	[Constants.ACTION_SEARCH_BOOK] = true,
	[Constants.ACTION_WIKIPEDIA] = true,
	[Constants.ACTION_VOCABULARY] = true,
	[Constants.ACTION_EDIT_WORD] = true,
	[Constants.ACTION_SEARCH_DICT] = true,
	[Constants.ACTION_LOOKUP_HISTORY] = true,
	[Constants.ACTION_OPEN_VOCAB] = true,
	[Constants.ACTION_SETTINGS] = true,
	[Constants.ACTION_TRANSLATE_COPY] = true,
	[Constants.ACTION_TRANSLATE_DETAILS] = true,
	[Constants.ACTION_CLOSE_POPUP] = true,
}

Constants.WIKIPEDIA_ALLOWED_ACTIONS = {
	[Constants.ACTION_NAV_PREV] = true,
	[Constants.ACTION_HIGHLIGHT] = true,
	[Constants.SMALL_MENU_ACTION_ADD_NOTE] = true,
	[Constants.ACTION_SEARCH_BOOK] = true,
	[Constants.ACTION_VOCABULARY] = true,
	[Constants.ACTION_TRANSLATE] = true,
	[Constants.ACTION_EDIT_WORD] = true,
	[Constants.ACTION_SEARCH_DICT] = true,
	[Constants.ACTION_COPY] = true,
	[Constants.ACTION_LOOKUP_HISTORY] = true,
	[Constants.ACTION_OPEN_VOCAB] = true,
	[Constants.ACTION_SETTINGS] = true,
	[Constants.ACTION_WIKI_FULL] = true,
	[Constants.ACTION_WIKI_LANG] = true,
	[Constants.ACTION_NAV_NEXT] = true,
	[Constants.ACTION_CLOSE_POPUP] = true,
}

-- Default button lists used when floating_translate/floating_wikipedia run
-- without button_settings attached (e.g. minimal unit test harnesses).
Constants.TRANSLATE_DEFAULT_BUTTONS = {
	Constants.ACTION_SEARCH_DICT,
	Constants.ACTION_WIKIPEDIA,
	Constants.ACTION_VOCABULARY,
	Constants.ACTION_HIGHLIGHT,
	Constants.ACTION_TRANSLATE_COPY,
	Constants.ACTION_TRANSLATE_DETAILS,
	Constants.ACTION_CLOSE_POPUP,
}

Constants.WIKIPEDIA_DEFAULT_BUTTONS = {
	Constants.ACTION_NAV_PREV,
	Constants.ACTION_WIKI_FULL,
	Constants.ACTION_WIKI_LANG,
	Constants.ACTION_SEARCH_DICT,
	Constants.ACTION_TRANSLATE,
	Constants.ACTION_VOCABULARY,
	Constants.ACTION_NAV_NEXT,
	Constants.ACTION_CLOSE_POPUP,
}

Constants.WIKIPEDIA_FULLPAGE_ALLOWED_ACTIONS = {
	[Constants.ACTION_HIGHLIGHT] = true,
	[Constants.SMALL_MENU_ACTION_ADD_NOTE] = true,
	[Constants.ACTION_VOCABULARY] = true,
	[Constants.ACTION_TRANSLATE] = true,
	[Constants.ACTION_EDIT_WORD] = true,
	[Constants.ACTION_COPY] = true,
	[Constants.ACTION_LOOKUP_HISTORY] = true,
	[Constants.ACTION_OPEN_VOCAB] = true,
	[Constants.ACTION_SETTINGS] = true,
	[Constants.ACTION_WIKI_EPUB] = true,
}

Constants.WIKIPEDIA_FULLPAGE_DEFAULT_BUTTONS = {
	Constants.ACTION_TRANSLATE,
	Constants.ACTION_VOCABULARY,
	Constants.ACTION_WIKI_EPUB,
}

-- How much surrounding text to capture as "context" when the user saves a
-- word for review.
Constants.WORD_REVIEW_CONTEXT_MAX_CHARS = 300
Constants.WORD_REVIEW_CONTEXT_SEARCH_WORDS = 40

-- The small menu can show at most 5 buttons at once.
Constants.SMALL_MENU_MAX_BUTTONS = 5
Constants.SMALL_MENU_DEFAULT_BUTTONS = {
	Constants.ACTION_HIGHLIGHT,
	Constants.SMALL_MENU_ACTION_ADD_NOTE,
	Constants.ACTION_VOCABULARY,
}

-- Default bundled icon basenames inside floatingdictionary-images/.
-- Resolved to "<basename>.svg" (Editorial Line) or "<basename> (Duotone).svg"
-- (Bold Duotone) according to SETTING_ICON_SET.
Constants.DEFAULT_BUNDLE_ICONS = {
	[Constants.ACTION_HIGHLIGHT] = "Highlight",
	[Constants.ACTION_SEARCH_BOOK] = "Fulltext Search",
	[Constants.ACTION_WIKIPEDIA] = "Wikipedia",
	[Constants.ACTION_VOCABULARY] = "Bookmark",
	[Constants.ACTION_TRANSLATE] = "Translate",
	[Constants.ACTION_BILINGUAL] = "Bilingual",
	[Constants.ACTION_EDIT_WORD] = "Edit",
	[Constants.ACTION_SEARCH_DICT] = "Dictionary",
	[Constants.ACTION_COPY] = "Copy",
	[Constants.ACTION_LOOKUP_HISTORY] = "History",
	[Constants.ACTION_OPEN_VOCAB] = "Vocabulary",
	[Constants.ACTION_CLOSE_POPUP] = "Close",
	[Constants.ACTION_SETTINGS] = "Settings",
	[Constants.ACTION_NAV_PREV] = "Arrow Left",
	[Constants.ACTION_NAV_NEXT] = "Arrow Right",
	[Constants.ACTION_WORD_PREV] = "Arrow Up",
	[Constants.ACTION_WORD_NEXT] = "Arrow Down",
	[Constants.SMALL_MENU_ACTION_ADD_NOTE] = "Note",
	[Constants.ACTION_WIKI_FULL] = "Full",
	[Constants.ACTION_WIKI_LANG] = "Language",
	[Constants.ACTION_WIKI_EPUB] = "EPUB",
	[Constants.ACTION_TRANSLATE_COPY] = "Copy",
	[Constants.ACTION_TRANSLATE_DETAILS] = "Details",
}

-- Where a "Save for review" action stores the word: this plugin's own Word
-- Review history, the Vocabulary Builder plugin's database, or both.
Constants.SETTING_SAVE_DESTINATION = "floatingdictionary_save_destination"
Constants.SAVE_DESTINATION_WORD_REVIEW = "word_review"
Constants.SAVE_DESTINATION_VOCAB_BUILDER = "vocab_builder"
Constants.SAVE_DESTINATION_BOTH = "both"

Constants.VALID_SAVE_DESTINATIONS = {
	[Constants.SAVE_DESTINATION_WORD_REVIEW] = true,
	[Constants.SAVE_DESTINATION_VOCAB_BUILDER] = true,
	[Constants.SAVE_DESTINATION_BOTH] = true,
}

return Constants
