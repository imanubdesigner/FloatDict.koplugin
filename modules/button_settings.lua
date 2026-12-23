local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputDialog = require("ui/widget/inputdialog")
local LineWidget = require("ui/widget/linewidget")
local T = require("ffi/util").template
local ffiUtil = require("ffi/util")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local lfs = require("libs/libkoreader-lfs")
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
local ButtonWidgets = requireLocal("modules/button_widgets")
local PreviewButton = ButtonWidgets.PreviewButton
local OverlayWidgets = requireLocal("modules/overlay_widgets")
local FloatingDictionaryButtonSettingsPopup = OverlayWidgets.FloatingDictionaryButtonSettingsPopup
local Screen = Device.screen

local M = {}

function M.attach(FloatingDictionary)

function FloatingDictionary:getVisibleActionsSetting()
	local saved = G_reader_settings:readSetting(C.SETTING_VISIBLE_ACTIONS)
	if type(saved) ~= "table" then
		saved = {}
	end
	return saved
end

function FloatingDictionary:isActionVisible(action_id)
	if action_id == C.ACTION_EXTERNAL then
		return self:isShowExternalButtonsEnabled()
	end
	if type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
		return self:isExternalButtonVisible(action_id:sub(5))
	end
	local saved = self:getVisibleActionsSetting()
	if saved[action_id] == nil then
		local action = C.ACTION_BY_ID[action_id]
		if action and action.default_hidden then
			return false
		end
		return true -- shown by default
	end
	return saved[action_id] and true or false
end

function FloatingDictionary:setActionVisible(action_id, visible)
	if action_id == C.ACTION_EXTERNAL then
		self:setShowExternalButtonsEnabled(visible)
		return
	end
	if type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
		return self:setExternalButtonVisible(action_id:sub(5), visible)
	end
	local saved = self:getVisibleActionsSetting()
	saved[action_id] = visible and true or false
	G_reader_settings:saveSetting(C.SETTING_VISIBLE_ACTIONS, saved)
end

-- Button Text for the small menu ONLY. Deliberately its own setting, separate
-- from the "Buttons shown in preview" custom labels, so renaming a button in
-- one place never changes the other.
function FloatingDictionary:getSmallMenuCustomLabel(action_id)
	local saved = G_reader_settings:readSetting("floatingdictionary_small_menu_custom_labels")
	local label = type(saved) == "table" and saved[action_id] or nil
	if type(label) ~= "string" then
		return nil
	end
	label = U.trim(label)
	if label == "" then
		return nil
	end
	return label
end

function FloatingDictionary:setSmallMenuCustomLabel(action_id, new_label)
	local saved = G_reader_settings:readSetting("floatingdictionary_small_menu_custom_labels")
	if type(saved) ~= "table" then
		saved = {}
	end
	local trimmed = U.trim(new_label)
	if trimmed == "" then
		saved[action_id] = nil
	else
		saved[action_id] = trimmed
	end
	G_reader_settings:saveSetting("floatingdictionary_small_menu_custom_labels", saved)
end

function FloatingDictionary:getActionById(action_id)
	local action = C.ACTION_BY_ID[action_id]
	if action then
		return action
	end
	if action_id == C.ACTION_KINDLE_DICTIONARY then
		return {
			id = C.ACTION_KINDLE_DICTIONARY,
			label = _("Dictionary"),
			short_label = _("Dictionary"),
		}
	end
	if action_id == C.ACTION_CLOSE then
		return {
			id = C.ACTION_CLOSE,
			label = _("Close"),
			short_label = "×",
		}
	end
	if type(action_id) == "string" and action_id:sub(1, 4) == "ext:" then
		self:getExternalActions()
		return self._ext_actions_by_id and self._ext_actions_by_id[action_id] or nil
	end
	-- Small selection-menu actions (ids "sm_*") live in their own registry
	-- (SMALL_MENU_ACTION_BY_ID), separate from the footer's ACTION_BY_ID --
	-- see the comment above SMALL_MENU_ACTIONS. Without this branch, every
	-- caller that resolves a small-menu id through this same function
	-- (showFloatingActionMenuForSelection, genSmallMenuButtonsMenu, ...)
	-- always got nil back for "sm_*" ids, which made
	-- showFloatingActionMenuForSelection build zero actions and refuse to
	-- show the small menu at all, regardless of the user's settings.
	local small_menu_action = C.SMALL_MENU_ACTION_BY_ID[action_id]
	if small_menu_action then
		return small_menu_action
	end
	return nil
end

-- Persisted footer button order. Falls back to the default ACTIONS order,
-- and stays in sync with ACTIONS even if it changes between versions: any
-- id missing from the saved order is appended, and any id no longer in
-- ACTIONS (e.g. a removed action) is dropped.
function FloatingDictionary:getActionOrderSetting()
	local saved = G_reader_settings:readSetting(C.SETTING_ACTIONS_ORDER)
	if type(saved) ~= "table" then
		saved = {}
	end

	-- Buttons registered by other plugins are dynamic actions (id "ext:<key>")
	-- ordered together with the built-in ones. ACTION_EXTERNAL is only a
	-- position anchor now: where it sat (default: just before "Next result",
	-- or wherever an older saved order had it) is where newly discovered
	-- external buttons are inserted the first time.
	self:getExternalActions()
	local ext_by_id = self._ext_actions_by_id or {}

	local seen = {}
	local order = {}
	local ext_insert_pos
	for _, action_id in ipairs(saved) do
		if action_id == C.ACTION_EXTERNAL then
			ext_insert_pos = ext_insert_pos or (#order + 1)
		elseif (C.ACTION_BY_ID[action_id] or ext_by_id[action_id]) and not seen[action_id] then
			seen[action_id] = true
			table.insert(order, action_id)
		end
	end

	for _, action in ipairs(C.ACTIONS) do
		if action.id ~= C.ACTION_EXTERNAL and not seen[action.id] then
			seen[action.id] = true
			table.insert(order, action.id)
		end
	end

	local pos = ext_insert_pos
	if not pos then
		pos = #order + 1
		for i, id in ipairs(order) do
			if id == C.ACTION_NAV_NEXT then
				pos = i
				break
			end
		end
	end
	for _, action in ipairs(self._ext_actions or {}) do
		if not seen[action.id] then
			seen[action.id] = true
			table.insert(order, pos, action.id)
			pos = pos + 1
		end
	end

	return order
end

function FloatingDictionary:setActionOrderSetting(order)
	G_reader_settings:saveSetting(C.SETTING_ACTIONS_ORDER, order)
end

-- ACTIONS reordered per the persisted user order (all actions, regardless
-- of visibility; getVisibleActions filters that afterwards).
function FloatingDictionary:getOrderedActions()
	local order = self:getActionOrderSetting()
	local ordered = {}
	for _, action_id in ipairs(order) do
		local action = self:getActionById(action_id)
		if action then
			table.insert(ordered, action)
		end
	end
	return ordered
end

-- Swaps action_id with its neighbor in the given direction (-1 = up/earlier,
-- 1 = down/later) and persists the new order. No-op at either end of the list.
function FloatingDictionary:moveAction(action_id, direction)
	local order = self:getActionOrderSetting()

	local current_pos
	for pos, id in ipairs(order) do
		if id == action_id then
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
	self:setActionOrderSetting(order)
end

-- Small selection menu buttons ------------------------------------------------
-- Which SMALL_MENU_ACTIONS entries the small "Highlight / Add Note" style
-- menu shows, and in what order -- capped at SMALL_MENU_MAX_BUTTONS (5).
-- Falls back to SMALL_MENU_DEFAULT_BUTTONS the first time (nothing saved yet)
-- and, same as getActionOrderSetting above, silently drops any id no longer
-- recognised and any id beyond the cap, so a saved setting can never produce
-- more buttons than the menu is allowed to show.
function FloatingDictionary:getSmallMenuButtonIds()
	local saved = G_reader_settings:readSetting(C.SETTING_SMALL_MENU_BUTTONS)
	local order = {}
	local seen = {}
	if type(saved) == "table" then
		for _, id in ipairs(saved) do
			if self:getActionById(id) and not seen[id] and #order < C.SMALL_MENU_MAX_BUTTONS then
				seen[id] = true
				table.insert(order, id)
			end
		end
	end

	if #order == 0 then
		for _, id in ipairs(C.SMALL_MENU_DEFAULT_BUTTONS) do
			if #order >= C.SMALL_MENU_MAX_BUTTONS then
				break
			end
			if self:getActionById(id) and not seen[id] then
				seen[id] = true
				table.insert(order, id)
			end
		end
	end

	-- Hard cap: never return more than SMALL_MENU_MAX_BUTTONS, regardless of
	-- what's saved or how many sources contribute.
	while #order > C.SMALL_MENU_MAX_BUTTONS do
		table.remove(order)
	end

	return order
end

function FloatingDictionary:setSmallMenuButtonIds(order)
	G_reader_settings:saveSetting(C.SETTING_SMALL_MENU_BUTTONS, order)
end

function FloatingDictionary:isSmallMenuButtonEnabled(action_id)
	for _, id in ipairs(self:getSmallMenuButtonIds()) do
		if id == action_id then
			return true
		end
	end
	return false
end

-- Enables/disables one action, appending newly-enabled ones to the end of
-- the current order. Refuses to enable a button beyond SMALL_MENU_MAX_BUTTONS
-- (returns false plus a user-facing message) rather than silently dropping
-- one of the existing ones -- the user must free up a slot first.
function FloatingDictionary:toggleSmallMenuButton(action_id)
	local order = self:getSmallMenuButtonIds()

	for pos, id in ipairs(order) do
		if id == action_id then
			table.remove(order, pos)
			self:setSmallMenuButtonIds(order)
			return true
		end
	end

	if #order >= C.SMALL_MENU_MAX_BUTTONS then
		return false, T(_("Maximum of %1 buttons. Remove one first."), C.SMALL_MENU_MAX_BUTTONS)
	end

	table.insert(order, action_id)
	self:setSmallMenuButtonIds(order)
	return true
end

function FloatingDictionary:moveSmallMenuButton(action_id, direction)
	local order = self:getSmallMenuButtonIds()

	local current_pos
	for pos, id in ipairs(order) do
		if id == action_id then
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
	self:setSmallMenuButtonIds(order)
end

-- Settings submenu for the small selection menu: a checkbox row per
-- candidate action (toggle show/hide, capped at SMALL_MENU_MAX_BUTTONS) plus,
-- for every currently-enabled one, a small "Move up / Move down / Remove"
-- submenu to set its order -- mirrors the existing "Buttons shown in preview"
-- UX (genVisibleActionsMenu) but simplified, since there's no icon config and
-- no unlimited footer to manage here, only up to 5 plain-text buttons.
--
-- Candidate list is built by combining THREE sources (see issue #7/#8):
--   1. The plain text buttons from ACTIONS (no `kind`) -- the exact same
--      entries "Buttons shown in preview" governs, reusing their ids.
--   2. The small menu's own SMALL_MENU_ACTIONS (Add Note), which has no
--      footer equivalent. It is listed together with the text buttons
--      (no separate heading of its own).
--   3. Every button registered by other dictionary plugins, via the exact
--      same source "Other plugins" (getExternalActions) already uses --
--      no second parallel detection path.
-- Candidates are labelled by source so the user can tell at a glance which
-- is which, and no id is ever listed twice even if it appears in more than
-- one source (deduplication is by id).
function FloatingDictionary:genSmallMenuButtonsMenu()
	local items = {}

	table.insert(items, {
		text = T(_("Choose up to %1 buttons for the small selection menu, and set their order."), C.SMALL_MENU_MAX_BUTTONS),
		enabled = false,
		separator = true,
	})

	-- Built every time the menu is shown, so newly installed plugin buttons
	-- or changed visibility are picked up without a restart.
	local function build_candidates()
		local candidates = {}
		local seen = {}

		for __, action in ipairs(C.ACTIONS) do
			if not action.kind and not seen[action.id] then
				seen[action.id] = true
				table.insert(candidates, {
					id = action.id, label = action.label, source = _("Text buttons"),
				})
			end
		end

		for __, action in ipairs(C.SMALL_MENU_ACTIONS) do
			if not seen[action.id] then
				seen[action.id] = true
				table.insert(candidates, {
					id = action.id, label = action.label, source = _("Text buttons"),
				})
			end
		end

		self:getExternalActions()
		for __, action in ipairs(self._ext_actions or {}) do
			if not seen[action.id] then
				seen[action.id] = true
				table.insert(candidates, {
					id = action.id, label = action.label, source = _("Other plugins"),
					external = true,
				})
			end
		end

		return candidates
	end

	local enabled_order = self:getSmallMenuButtonIds()
	for pos, action_id in ipairs(enabled_order) do
		local action = self:getActionById(action_id)
		table.insert(items, {
			text_func = function()
				return T("%1. %2", pos, action and action.label or action_id)
			end,
			keep_menu_open = true,
			sub_item_table_func = function()
				local current_order = self:getSmallMenuButtonIds()
				local current_pos
				for p, id in ipairs(current_order) do
					if id == action_id then
						current_pos = p
						break
					end
				end
				return {
					{
						text = _("Move up"),
						enabled_func = function()
							return current_pos and current_pos > 1
						end,
						keep_menu_open = true,
						callback = function(touchmenu_instance)
							self:moveSmallMenuButton(action_id, -1)
							if touchmenu_instance then
								touchmenu_instance.item_table = self:genSmallMenuButtonsMenu()
								touchmenu_instance:updateItems()
							end
						end,
					},
					{
						text = _("Move down"),
						enabled_func = function()
							return current_pos and current_pos < #current_order
						end,
						keep_menu_open = true,
						callback = function(touchmenu_instance)
							self:moveSmallMenuButton(action_id, 1)
							if touchmenu_instance then
								touchmenu_instance.item_table = self:genSmallMenuButtonsMenu()
								touchmenu_instance:updateItems()
							end
						end,
					},
					{
						text = _("Remove from small menu"),
						keep_menu_open = true,
						callback = function(touchmenu_instance)
							self:toggleSmallMenuButton(action_id)
							if touchmenu_instance then
								touchmenu_instance.item_table = self:genSmallMenuButtonsMenu()
								touchmenu_instance:updateItems()
							end
						end,
					},
				}
			end,
		})
	end

	table.insert(items, {
		text = _("Available buttons"),
		enabled = false,
		separator = true,
	})

	local current_source = nil
	for __, candidate in ipairs(build_candidates()) do
		-- Only "Other plugins" gets a heading; the plain text buttons are
		-- listed directly, without any title of their own.
		if candidate.source ~= current_source then
			current_source = candidate.source
			if candidate.external then
				table.insert(items, {
					text = candidate.source,
					enabled = false,
				})
			end
		end
		table.insert(items, {
			text = candidate.label,
			checked_func = function()
				return self:isSmallMenuButtonEnabled(candidate.id)
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				local ok, err = self:toggleSmallMenuButton(candidate.id)
				if not ok and err then
					self:notify(err)
				end
				if touchmenu_instance then
					touchmenu_instance.item_table = self:genSmallMenuButtonsMenu()
					touchmenu_instance:updateItems()
				end
			end,
		})

		-- Every button coming from another plugin gets its own Button Text
		-- right under it: the text rendered on that button in the small menu
		-- (and wherever else the button shows a text label). Purely visual --
		-- the button's id/key and the action it runs are never touched.
		if candidate.external then
			table.insert(items, {
				text_func = function()
					local custom = self:getSmallMenuCustomLabel(candidate.id)
					return T(_("    Button Text: %1"), custom or candidate.label)
				end,
				keep_menu_open = true,
				callback = function(touchmenu_instance)
					self:showActionCustomLabelDialog(candidate.id, touchmenu_instance, self.genSmallMenuButtonsMenu, {
						description = _("Text shown on this button. Leave blank to use the plugin's own name."),
						input_hint = candidate.label,
						get = function(id) return self:getSmallMenuCustomLabel(id) end,
						set = function(id, text) self:setSmallMenuCustomLabel(id, text) end,
					})
				end,
			})
		end
	end

	return items
end

-- Custom footer button labels ------------------------------------------------
-- Lets the user replace the single-letter fallback text of a footer button
-- (e.g. "H" for Highlight) with their own short text of choice. Purely
-- cosmetic: it only changes what getActionIconSpec renders as the button's
-- text-fallback label, never the action itself, its icon (when a plugin
-- icon file is present, that still wins over any text label, exactly as
-- before), its visibility, or its order. Stored as {action_id -> string},
-- trimmed on save; an empty/whitespace-only value is treated as "not set"
-- so the button reverts to the default initial letter, matching the
-- "leave blank or reset to restore default" behavior asked for.
function FloatingDictionary:getActionCustomLabelsSetting()
	local saved = G_reader_settings:readSetting(C.SETTING_ACTION_CUSTOM_LABELS)
	if type(saved) ~= "table" then
		saved = {}
	end
	return saved
end

-- Returns the user's custom label for action_id, or nil if none is set (in
-- which case callers should fall back to the default initial letter).
function FloatingDictionary:getActionCustomLabel(action_id)
	local saved = self:getActionCustomLabelsSetting()
	local label = saved[action_id]
	if type(label) ~= "string" then
		return nil
	end
	label = U.trim(label)
	if label == "" then
		return nil
	end
	return label
end

-- Saves (or clears, when new_label is empty/nil) the custom label for
-- action_id.
function FloatingDictionary:setActionCustomLabel(action_id, new_label)
	local saved = self:getActionCustomLabelsSetting()
	local trimmed = U.trim(new_label)
	if trimmed == "" then
		saved[action_id] = nil
	else
		saved[action_id] = trimmed
	end
	G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_LABELS, saved)
end

-- The text actually shown on a text-fallback footer button: the user's
-- custom label when set, otherwise the default single-letter initial.
function FloatingDictionary:getActionButtonLabel(action)
	if not action then
		return "?"
	end
	local custom = self:getActionCustomLabel(action.id)
	if custom then
		return custom
	end
	return U.getButtonInitial(action.short_label or action.label)
end

-- Custom footer button SVG/PNG icons -----------------------------------------
-- Lets the user pick an .svg or .png file from floatingdictionary-images/ (the
-- plugin's bundled folder) or any custom directory on disk (including hidden
-- /.*** folders via PathChooser) to use as a button's icon instead of a text
-- label. Selecting an icon does not erase any custom text the user previously
-- typed for that button (see showActionCustomLabelDialog): it simply takes
-- priority over it while set (getActionIconSpec below). Clearing the icon (via
-- "None (use text)") reveals that text label again unchanged.
local function normalizeDirPath(path)
	if type(path) ~= "string" then
		return nil
	end
	path = U.trim(path)
	if path == "" then
		return nil
	end
	while #path > 1 and path:sub(-1) == "/" do
		path = path:sub(1, -2)
	end
	return path
end

local function resolveRealDir(path)
	local normalized = normalizeDirPath(path)
	if not normalized then
		return nil
	end
	if ffiUtil and type(ffiUtil.realpath) == "function" then
		local ok, resolved = pcall(ffiUtil.realpath, normalized)
		if ok and type(resolved) == "string" and resolved ~= "" then
			return normalizeDirPath(resolved)
		end
	end
	return normalized
end

local function isAbsolutePath(path)
	return type(path) == "string"
		and (path:sub(1, 1) == "/" or path:match("^%a:[/\\]") ~= nil)
end

local function isSupportedIconFilename(filename)
	if type(filename) ~= "string" then
		return false
	end
	local lower = filename:lower()
	return lower:match("%.svg$") ~= nil or lower:match("%.png$") ~= nil
end

local function formatFolderLabel(dir, default_dir)
	if not dir or dir == "" then
		return _("Default")
	end
	if default_dir and dir == default_dir then
		return _("Default")
	end
	local parent, leaf = dir:match("([^/]+)/([^/]+)$")
	if parent and leaf then
		if dir == "/" .. parent .. "/" .. leaf then
			return dir
		end
		return ".../" .. parent .. "/" .. leaf
	end
	return dir
end

function FloatingDictionary:getDefaultCustomIconsDir()
	if not self.path or self.path == "" then
		return nil
	end
	return resolveRealDir(self.path .. "/" .. C.CUSTOM_ICONS_DIR_NAME)
end

function FloatingDictionary:getCustomIconsDirOverride()
	local saved = normalizeDirPath(G_reader_settings:readSetting(C.SETTING_CUSTOM_ICONS_DIR))
	if not saved then
		return nil
	end
	local attr = lfs.attributes(saved)
	if not attr or attr.mode ~= "directory" then
		return nil
	end
	return saved
end

function FloatingDictionary:setCustomIconsDirOverride(dir)
	local normalized = normalizeDirPath(dir)
	local default_dir = self:getDefaultCustomIconsDir()
	if not normalized or (default_dir and normalized == default_dir) then
		G_reader_settings:saveSetting(C.SETTING_CUSTOM_ICONS_DIR, nil)
	else
		G_reader_settings:saveSetting(C.SETTING_CUSTOM_ICONS_DIR, normalized)
	end
end

function FloatingDictionary:getCustomIconsDir()
	return self:getCustomIconsDirOverride() or self:getDefaultCustomIconsDir()
end

-- Scans `dir` (defaulting to the currently selected custom icons folder) for
-- .svg/.png files and returns their plain filenames sorted alphabetically.
-- Uses single-field lfs.attributes(..., "mode") and pre-lowercased sort keys
-- so large icon packs (thousands of files on e-reader flash) stay fast.
-- Missing/unreadable directory yields an empty list rather than erroring.
function FloatingDictionary:getAvailableCustomIcons(dir)
	dir = normalizeDirPath(dir) or self:getCustomIconsDir()
	local entries = {}
	if not dir then
		return entries
	end

	local ok, iter, dir_obj = pcall(lfs.dir, dir)
	if not ok then
		return entries
	end

	local default_dir = self:getDefaultCustomIconsDir()
	local is_default_dir = default_dir ~= nil and dir == default_dir

	for entry in iter, dir_obj do
		if entry ~= "." and entry ~= ".." then
			local lower = entry:lower()
			local skip_about_logo = is_default_dir and (lower == "logo.svg" or lower == "logo.png")
			if not skip_about_logo and isSupportedIconFilename(entry) then
				if lfs.attributes(dir .. "/" .. entry, "mode") == "file" then
					table.insert(entries, { name = entry, key = lower })
				end
			end
		end
	end

	table.sort(entries, function(a, b)
		return a.key < b.key
	end)

	local names = {}
	for i = 1, #entries do
		names[i] = entries[i].name
	end
	return names
end

-- Case-insensitive multi-token plain substring filter for icon filenames.
-- Splitting on whitespace lets queries like "arrow left" match "arrow-left.svg"
-- or "left_arrow_2.svg" cleanly across large icon packs.
function FloatingDictionary:filterCustomIconNames(icons, query)
	if type(icons) ~= "table" then
		return {}
	end
	local trimmed = U.trim(query)
	if trimmed == "" then
		return icons
	end

	local tokens = {}
	for token in trimmed:lower():gmatch("%S+") do
		table.insert(tokens, token)
	end
	if #tokens == 0 then
		return icons
	end

	local matched = {}
	for i = 1, #icons do
		local name = icons[i]
		local lower = name:lower()
		local all_match = true
		for t = 1, #tokens do
			if not lower:find(tokens[t], 1, true) then
				all_match = false
				break
			end
		end
		if all_match then
			table.insert(matched, name)
		end
	end
	return matched
end

function FloatingDictionary:getActionCustomIconsSetting()
	local saved = G_reader_settings:readSetting(C.SETTING_ACTION_CUSTOM_ICONS)
	if type(saved) ~= "table" then
		saved = {}
	end
	return saved
end

-- Returns the full path to action_id's chosen icon file, or nil if none is
-- set *or* the previously chosen file no longer exists on disk. Supports both
-- bare filenames (resolved inside the plugin's default floatingdictionary-images/
-- folder, backwards-compatible with existing configs) and absolute paths from
-- user-chosen folders (including hidden /.*** directories). Deliberately does
-- not delete dangling entries so restored files start working again.
function FloatingDictionary:getActionCustomIcon(action_id)
	local saved = self:getActionCustomIconsSetting()
	local entry = saved[action_id]
	if type(entry) ~= "string" or entry == "" then
		return nil
	end

	local fullpath
	if isAbsolutePath(entry) then
		fullpath = entry
	else
		local default_dir = self:getDefaultCustomIconsDir()
		if default_dir then
			local candidate = default_dir .. "/" .. entry
			if U.fileExists(candidate) then
				return candidate
			end
		end
		-- Recover gracefully if a relative path (e.g. "plugins/FloatDict.koplugin/...")
		-- was previously saved on a device where self.path is relative.
		if U.fileExists(entry) then
			return entry
		end
		return nil
	end

	if not U.fileExists(fullpath) then
		return nil
	end
	return fullpath
end

-- Saves (or clears, when value is empty/nil) the chosen icon for action_id.
-- Files inside the plugin's own floatingdictionary-images/ folder are stored
-- as bare filenames so moving/reinstalling the plugin never breaks them; files
-- from external folders are stored as their full path so each button can point
-- to any directory independently.
function FloatingDictionary:setActionCustomIcon(action_id, value)
	local saved = self:getActionCustomIconsSetting()
	if type(value) == "string" and value ~= "" then
		local default_dir = self:getDefaultCustomIconsDir()
		local raw_default_dir = (self.path and self.path ~= "")
			and normalizeDirPath(self.path .. "/" .. C.CUSTOM_ICONS_DIR_NAME)
			or nil
		local prefixes = {}
		if default_dir then
			table.insert(prefixes, default_dir .. "/")
		end
		if raw_default_dir and raw_default_dir ~= default_dir then
			table.insert(prefixes, raw_default_dir .. "/")
		end
		for _, prefix in ipairs(prefixes) do
			if value:sub(1, #prefix) == prefix then
				value = value:sub(#prefix + 1)
				break
			end
		end
		saved[action_id] = value
	else
		saved[action_id] = nil
	end
	G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_ICONS, saved)
end

-- Opens KOReader's native PathChooser to pick an icons directory. Temporarily
-- enables FileChooser.show_hidden so hidden (/.***) folders are browsable even
-- when hidden files are disabled in File Manager, and restores it on close.
function FloatingDictionary:showCustomIconsFolderChooser(start_dir, on_confirm, on_cancel)
	local ok_pc, PathChooser = pcall(require, "ui/widget/pathchooser")
	if not ok_pc or not PathChooser then
		logger.warn("FloatingDictionary: PathChooser not available:", PathChooser)
		if on_cancel then
			on_cancel()
		end
		return
	end

	local ok_fc, FileChooser = pcall(require, "ui/widget/filechooser")
	local prev_show_hidden
	local restored = false
	local function restoreHidden()
		if not restored and ok_fc and FileChooser then
			FileChooser.show_hidden = prev_show_hidden
			restored = true
		end
	end

	if ok_fc and FileChooser then
		prev_show_hidden = FileChooser.show_hidden
		FileChooser.show_hidden = true
	end

	local chooser_path
	local normalized_start = resolveRealDir(start_dir)
	if normalized_start then
		local attr = lfs.attributes(normalized_start)
		if attr and attr.mode == "directory" then
			chooser_path = normalized_start
		end
	end

	local confirmed_path = nil
	local going_home = false
	local ok_new, chooser = pcall(function()
		return PathChooser:new({
			path = chooser_path,
			select_directory = true,
			select_file = true,
			show_files = true,
			file_filter = function(filename)
				return isSupportedIconFilename(filename)
			end,
			onConfirm = function(chosen_path)
				confirmed_path = chosen_path
			end,
		})
	end)
	if not ok_new or not chooser then
		restoreHidden()
		logger.warn("FloatingDictionary: failed to create PathChooser:", chooser)
		if on_cancel then
			on_cancel()
		end
		return
	end

	local orig_onHome = chooser.onHome
	if orig_onHome then
		chooser.onHome = function(c, ...)
			going_home = true
			return orig_onHome(c, ...)
		end
	end

	local orig_onCloseWidget = chooser.onCloseWidget
	chooser.onCloseWidget = function(c, ...)
		local res
		if orig_onCloseWidget then
			res = orig_onCloseWidget(c, ...)
		end
		restoreHidden()
		if confirmed_path then
			local target = confirmed_path
			confirmed_path = nil
			if on_confirm then
				on_confirm(target)
			end
		elseif not going_home and on_cancel then
			on_cancel()
		end
		return res
	end

	UIManager:show(chooser)
end

-- Ordered list of actions that should currently render as footer buttons.
-- Driven solely by the user's individually configured visibility/order
-- (the previous Display mode overrides have been removed entirely):
--   * A text button hidden via isActionVisible() is never inserted here, so
--     it never reaches makeButtons() and is never rendered (not dimmed,
--     not grayed, not a placeholder -- simply absent).
--   * External buttons always follow both the group switch and their own
--     per-button visibility.
function FloatingDictionary:getVisibleActions()
	local visible = {}
	for _, action in ipairs(self:getOrderedActions()) do
		if action.kind == "external_button" then
			if self:isShowExternalButtonsEnabled() and self:isActionVisible(action.id) then
				table.insert(visible, action)
			end
		else
			-- "Buttons shown in preview" (Shown/Hidden) is the single source
			-- of truth for which buttons render in the floating dictionary
			-- footer: a Hidden button is never inserted here, so it never
			-- reaches makeButtons() and is never rendered (not dimmed,
			-- not grayed, not a placeholder -- simply absent).
			if self:isActionVisible(action.id) then
				table.insert(visible, action)
			end
		end
	end
	return visible
end

function FloatingDictionary:getPluginIconFile(action_id)
	self.plugin_icon_cache = self.plugin_icon_cache or {}
	if self.plugin_icon_cache[action_id] ~= nil then
		return self.plugin_icon_cache[action_id] or nil
	end

	local candidates = C.PLUGIN_ICON_CANDIDATES[action_id]
	if not candidates or not self.path or self.path == "" then
		self.plugin_icon_cache[action_id] = false
		return nil
	end

	local icons_dir = self.path .. "/icons"
	for _, basename in ipairs(candidates) do
		for _, ext in ipairs(C.PLUGIN_ICON_EXTENSIONS) do
			local path = icons_dir .. "/" .. basename .. ext
			if U.fileExists(path) then
				self.plugin_icon_cache[action_id] = path
				return path
			end
		end
	end

	self.plugin_icon_cache[action_id] = false
	return nil
end

-- Icon (or text-fallback) spec for a single footer button. Priority order:
-- 1. User-chosen custom SVG icon (floatingdictionary-images/), if set and
--    the file still exists.
-- 2. This plugin's own bundled icon (icons/), if present for this action.
-- 3. Text label -- the user's custom text if set, otherwise the default
--    single-letter initial.
-- A custom icon whose file has since been deleted is treated as "not set"
-- by getActionCustomIcon, so step 3 (not a blank/broken button) is what the
-- user sees in that case. Every action in ACTIONS goes through this same
-- three-step chain -- none is hardcoded to a fixed icon/text anymore, so
-- every button is equally customizable via "Buttons shown in preview".
function FloatingDictionary:getActionIconSpec(action_id)
	local action = self:getActionById(action_id)
	if not action then
		return { icon = C.ICON_SEARCH }
	end

	local custom_icon = self:getActionCustomIcon(action_id)
	if custom_icon then
		return { icon_file = custom_icon }
	end

	local plugin_icon = self:getPluginIconFile(action_id)
	if plugin_icon then
		return { icon_file = plugin_icon }
	end

	-- Fallback intentionally uses gettext labels from KOReader's catalog,
	-- unless the user has set their own custom text for this button (see
	-- getActionButtonLabel). Reduced to a single capitalized initial by
	-- default so it always fits the button instead of being cut off; a
	-- custom label is shown as-is, and makeButtons() sizes the button to
	-- the label's own natural width so even a long custom label renders
	-- in full instead of being truncated.
	return { text = self:getActionButtonLabel(action) }
end

-- Same pattern as genDictionaryOrderMenu: tap a row (radio) to select a
-- button, then "Move up"/"Move down" reorders it. Visibility keeps its own
-- explicit checkbox-style row (independent of selection) so hiding/showing
-- a button doesn't require selecting it first. Every callback rebuilds
-- touchmenu_instance.item_table from a fresh call to this function before
-- calling updateItems() -- calling updateItems() alone would repaint the
-- same stale closures (captured over the old order) without moving
-- anything, exactly like the earlier dictionary-order bug.
function FloatingDictionary:genVisibleActionsMenu()
	local orderable = {}
	for _, action in ipairs(self:getOrderedActions()) do
		-- "Buttons shown in preview" governs *text* buttons only (Highlight,
		-- Wikipedia, Translate, Search, Save for review, ...). Anything with
		-- a "kind" is an icon-type entry -- the nav arrows, the
		-- external-plugins group marker, or an individual other-plugin
		-- button -- and belongs to its own dedicated control instead (nav
		-- arrows are not user-toggled here; other-plugin buttons live in
		-- "Other plugins", see genOtherPluginsMenu).
		--
		-- This is a deliberate guarantee of issue #3: the "Buttons shown in
		-- preview" list must never include button icons.
		if not action.kind
			or action.kind == "word_prev"
			or action.kind == "word_next"
			or action.kind == "nav_prev"
			or action.kind == "nav_next" then
			table.insert(orderable, action)
		end
	end

	if #orderable == 0 then
		return {
			{
				text = _("No buttons available."),
				enabled = false,
			},
		}
	end

	self._action_order_selected = self._action_order_selected or orderable[1].id
	local selected_still_present = false
	for _, action in ipairs(orderable) do
		if action.id == self._action_order_selected then
			selected_still_present = true
			break
		end
	end
	if not selected_still_present then
		self._action_order_selected = orderable[1].id
	end

	local function refresh(touchmenu_instance)
		if not touchmenu_instance then
			return
		end
		touchmenu_instance.item_table = self:genVisibleActionsMenu()
		touchmenu_instance:updateItems()
	end

	local items = {}

	table.insert(items, {
		text = _("Tap a button to select it, then use \"Move up\" / \"Move down\" to set its position. Use the checkbox row to show/hide it."),
		enabled = false,
		separator = true,
	})

	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._action_order_selected)
			return T(_("Move up: %1"), action and action.label or self._action_order_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveAction(self._action_order_selected, -1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._action_order_selected)
			return T(_("Move down: %1"), action and action.label or self._action_order_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:moveAction(self._action_order_selected, 1)
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._action_order_selected)
			local visible = self:isActionVisible(self._action_order_selected)
			return T(visible and _("Hide: %1") or _("Show: %1"), action and action.label or self._action_order_selected)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:setActionVisible(self._action_order_selected, not self:isActionVisible(self._action_order_selected))
			refresh(touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._action_order_selected)
			local custom = self:getActionCustomLabel(self._action_order_selected)
			local current = custom or (action and U.getButtonInitial(action.short_label or action.label)) or "?"
			return T(_("Button text: %1 (currently \"%2\")"),
				action and action.label or self._action_order_selected, current)
		end,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:showActionCustomLabelDialog(self._action_order_selected, touchmenu_instance)
		end,
	})
	table.insert(items, {
		text_func = function()
			local action = self:getActionById(self._action_order_selected)
			local icon_path = self:getActionCustomIcon(self._action_order_selected)
			local current = icon_path and icon_path:match("([^/]+)$") or _("none, using text")
			return T(_("Button icon: %1 (currently: %2)"),
				action and action.label or self._action_order_selected, current)
		end,
		separator = true,
		keep_menu_open = true,
		callback = function(touchmenu_instance)
			self:showActionCustomIconPicker(self._action_order_selected, touchmenu_instance)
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
				return self._action_order_selected == action_id
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self._action_order_selected = action_id
				refresh(touchmenu_instance)
			end,
		})
	end

	return items
end

-- Small text-input dialog for setting (or clearing) one footer button's
-- custom label. Reuses the same InputDialog pattern as the other numeric
-- dialogs above (showCardHeightDialog, etc.), just with a plain text field
-- instead of input_type = "number". Leaving the field blank and saving
-- clears the custom label, which makes the button fall back to its default
-- initial letter -- exactly the "leave empty to reset" behavior asked for.
-- A separate "Reset to default" button is also offered for a one-tap clear
-- without having to manually empty the field first.
function FloatingDictionary:showActionCustomLabelDialog(action_id, touchmenu_instance, refresh_menu_func, opts)
	local action = self:getActionById(action_id)
	if not action then
		return
	end
	opts = opts or {}

	refresh_menu_func = refresh_menu_func or self.genVisibleActionsMenu

	local get_label = opts.get or function(id) return self:getActionCustomLabel(id) end
	local set_label = opts.set or function(id, text) self:setActionCustomLabel(id, text) end
	local current = get_label(action_id)

	local dialog
	dialog = InputDialog:new{
		title = T(_("Button text: %1"), action.label),
		description = opts.description
			or _("Text shown on this button in the popup. Leave blank to use the default single-letter icon."),
		input = current or "",
		input_hint = opts.input_hint or U.getButtonInitial(action.short_label or action.label),
		buttons = {
			{
				{
					text = _("Cancel"),
					id = "close",
					callback = function()
						UIManager:close(dialog)
					end,
				},
				{
					text = _("Reset to default"),
					callback = function()
						set_label(action_id, nil)
						UIManager:close(dialog)
						if touchmenu_instance then
							touchmenu_instance.item_table = refresh_menu_func(self)
							touchmenu_instance:updateItems()
						end
					end,
				},
				{
					text = _("Save"),
					is_enter_default = true,
					callback = function()
						local input_text = dialog:getInputText()
						set_label(action_id, input_text)
						UIManager:close(dialog)
						if touchmenu_instance then
							touchmenu_instance.item_table = refresh_menu_func(self)
							touchmenu_instance:updateItems()
						end
					end,
				},
			},
		},
	}
	UIManager:show(dialog)
	dialog:onShowKeyboard()
end

-- Radio-button submenu for picking a button's icon: "None (use text)" at
-- the top, then one entry per .svg file found in floatingdictionary-images/
-- (scanned fresh every time the submenu opens, so a file dropped in or
-- removed since the menu was last opened is picked up immediately, no
-- restart needed). The user never types a filename or path -- they just tap
-- the icon they want from the list, exactly like picking a font from
-- "Preview font" (genFontFamilyMenu) above.
function FloatingDictionary:genActionCustomIconMenu(action_id)
	local items = {}

	table.insert(items, {
		text = _("None (use text)"),
		radio = true,
		checked_func = function()
			return self:getActionCustomIcon(action_id) == nil
		end,
		callback = function()
			self:setActionCustomIcon(action_id, nil)
		end,
	})

	local dir = self:getCustomIconsDir()
	local default_dir = self:getDefaultCustomIconsDir()
	local icons = self:getAvailableCustomIcons(dir)

	if #icons == 0 then
		table.insert(items, {
			text = dir
				and T(_("No icon files found in %1"), formatFolderLabel(dir, default_dir))
				or _("Plugin folder not found."),
			enabled = false,
		})
		return items
	end

	for _, filename in ipairs(icons) do
		local fullpath = dir .. "/" .. filename
		table.insert(items, {
			text = filename,
			radio = true,
			checked_func = function()
				return self:getActionCustomIcon(action_id) == fullpath
			end,
			callback = function()
				self:setActionCustomIcon(action_id, fullpath)
			end,
		})
	end

	items.max_per_page = 8
	return items
end

-- Visual icon picker modal styled like showButtonSettingsMenu: shows a folder
-- switcher row (using KOReader's PathChooser so users can browse any folder,
-- including hidden /.*** folders), a pinned "None (use text)" row with the
-- button's current text fallback, and paginated rows with rendered SVG/PNG
-- previews alongside each icon's name. Selecting any row saves the icon,
-- closes the modal, and refreshes the parent TouchMenu.
function FloatingDictionary:showActionCustomIconPicker(action_id, touchmenu_instance, refresh_menu_func)
	local action = self:getActionById(action_id)
	if not action then
		return
	end
	refresh_menu_func = refresh_menu_func or self.genVisibleActionsMenu

	local RADIO_ON = "●"
	local RADIO_OFF = "○"
	local ROW_HEIGHT = Screen:scaleBySize(52)
	local ICON_SIZE = math.max(C.KOREADER_ICON_SIZE, Screen:scaleBySize(28))
	local RADIO_WIDTH = Screen:scaleBySize(38)
	local ICON_COL_WIDTH = Screen:scaleBySize(52)
	local ARROW_WIDTH = Screen:scaleBySize(50)
	local JUMP_WIDTH = Screen:scaleBySize(38)
	local FOLDER_ACTION_WIDTH = Screen:scaleBySize(108)
	local POPUP_WIDTH = math.floor(Screen:getWidth() * 0.82)
	local NAME_WIDTH = math.max(1, POPUP_WIDTH - RADIO_WIDTH - ICON_COL_WIDTH)
	local row_face = Font:getFace("cfont", C.UI_FONT_SIZE)

	local default_dir = self:getDefaultCustomIconsDir()
	local current_icon = self:getActionCustomIcon(action_id)
	local active_dir = self:getCustomIconsDir()
	if current_icon then
		local icon_dir = resolveRealDir(current_icon:match("^(.*)/[^/]+$"))
		if icon_dir then
			local attr = lfs.attributes(icon_dir)
			if attr and attr.mode == "directory" then
				active_dir = icon_dir
			end
		end
	end

	local row_step = ROW_HEIGHT + C.BUTTON_SEPARATOR_WIDTH
	local max_body_height = math.floor(Screen:getHeight() * 0.78)
	local chrome_height = 4 * row_step + Screen:scaleBySize(30)
	local per_page = math.max(4, math.min(8, math.floor((max_body_height - chrome_height) / row_step)))

	local all_icons = {}
	local icons = {}
	local search_query = ""
	local total_pages = 1
	local current_page = 1

	local function getEffectivePerPage()
		if search_query ~= "" then
			return math.max(3, per_page - 1)
		end
		return per_page
	end

	local function applyFilter(seek_selected)
		icons = self:filterCustomIconNames(all_icons, search_query)
		local page_size = getEffectivePerPage()
		total_pages = math.max(1, math.ceil(#icons / page_size))
		current_page = 1
		local selected = seek_selected and self:getActionCustomIcon(action_id) or nil
		if selected and active_dir then
			for idx, filename in ipairs(icons) do
				if active_dir .. "/" .. filename == selected then
					current_page = math.floor((idx - 1) / page_size) + 1
					break
				end
			end
		end
	end

	local function reloadIcons(seek_selected)
		all_icons = self:getAvailableCustomIcons(active_dir)
		applyFilter(seek_selected)
	end
	reloadIcons(true)

	local popup

	local function closePopup()
		if popup then
			local ok, err = pcall(UIManager.close, UIManager, popup)
			if not ok then
				logger.warn("FloatingDictionary: failed to close icon picker:", err)
			end
			popup = nil
		end
	end

	local function selectAndClose(value)
		self:setActionCustomIcon(action_id, value)
		closePopup()
		if touchmenu_instance then
			touchmenu_instance.item_table = refresh_menu_func(self)
			touchmenu_instance:updateItems()
		end
	end

	local function makeChip(text, width, callback, align, bold, disabled)
		return PreviewButton:new({
			text = text,
			face = row_face,
			width = width,
			height = ROW_HEIGHT,
			align = align or "center",
			callback = callback,
			bold = bold,
			disabled = disabled,
		})
	end

	local function makeIconChip(icon, width, callback, disabled)
		return PreviewButton:new({
			icon = icon,
			width = width,
			height = ROW_HEIGHT,
			icon_width = C.KOREADER_ICON_SIZE,
			icon_height = C.KOREADER_ICON_SIZE,
			callback = callback,
			disabled = disabled,
		})
	end

	local function makeIconPreviewChip(fullpath, callback)
		local ok, widget = pcall(PreviewButton.new, PreviewButton, {
			icon_file = fullpath,
			width = ICON_COL_WIDTH,
			height = ROW_HEIGHT,
			icon_width = ICON_SIZE,
			icon_height = ICON_SIZE,
			callback = callback,
		})
		if ok and widget then
			return widget
		end
		logger.warn("FloatingDictionary: failed to render icon preview:", fullpath, widget)
		return makeChip("?", ICON_COL_WIDTH, callback, "center", false, true)
	end

	local function makeSeparatorLine()
		return LineWidget:new({
			background = Blitbuffer.COLOR_LIGHT_GRAY,
			dimen = Geom:new({ w = POPUP_WIDTH, h = C.BUTTON_SEPARATOR_WIDTH }),
		})
	end

	local function makeBlankRow()
		return HorizontalGroup:new({ makeChip("", POPUP_WIDTH, nil, "left", false) })
	end

	local rebuild

	local function openSearchDialog()
		local dialog
		dialog = InputDialog:new({
			title = _("Search icons"),
			input = search_query,
			input_hint = _("Filter by filename"),
			buttons = {
				{
					{
						text = _("Cancel"),
						id = "close",
						callback = function()
							UIManager:close(dialog)
						end,
					},
					{
						text = _("Clear"),
						callback = function()
							search_query = ""
							UIManager:close(dialog)
							applyFilter(true)
							rebuild()
						end,
					},
					{
						text = _("Search"),
						is_enter_default = true,
						callback = function()
							search_query = U.trim(dialog:getInputText())
							UIManager:close(dialog)
							applyFilter(false)
							rebuild()
						end,
					},
				},
			},
		})
		UIManager:show(dialog)
		if dialog.onShowKeyboard then
			dialog:onShowKeyboard()
		end
	end

	local function openPageJumpDialog()
		if total_pages <= 1 then
			return
		end
		local ok_sw, SpinWidget = pcall(require, "ui/widget/spinwidget")
		if not ok_sw or not SpinWidget then
			return
		end
		local hold_step = math.max(10, math.floor(total_pages / 20))
		local spin = SpinWidget:new({
			title_text = _("Go to page"),
			value = current_page,
			value_min = 1,
			value_max = total_pages,
			value_step = 1,
			value_hold_step = hold_step,
			ok_always_enabled = true,
			callback = function(s)
				local target = tonumber(s and s.value) or current_page
				target = math.max(1, math.min(total_pages, math.floor(target)))
				if target ~= current_page then
					current_page = target
					rebuild()
				end
			end,
		})
		UIManager:show(spin)
	end

	local function openFolderChooser()
		closePopup()
		self:showCustomIconsFolderChooser(
			active_dir,
			function(chosen_path)
				local mode = chosen_path and lfs.attributes(chosen_path, "mode") or nil
				if mode == "file" and isSupportedIconFilename(chosen_path) then
					local parent_dir = normalizeDirPath(chosen_path:match("^(.*)/[^/]+$"))
					if parent_dir then
						self:setCustomIconsDirOverride(parent_dir)
					end
					selectAndClose(chosen_path)
					return
				end
				local normalized = normalizeDirPath(chosen_path)
				if normalized then
					self:setCustomIconsDirOverride(normalized)
					active_dir = normalized
					search_query = ""
					reloadIcons(true)
				end
				rebuild()
			end,
			function()
				rebuild()
			end
		)
	end

	local function buildRows()
		local rows = {}
		local selected_path = self:getActionCustomIcon(action_id)
		local is_custom_dir = active_dir ~= nil and default_dir ~= nil and active_dir ~= default_dir
		local folder_display = formatFolderLabel(active_dir, default_dir)
		local page_size = getEffectivePerPage()

		table.insert(rows, HorizontalGroup:new({
			makeChip(T(_("Button icon: %1"), action.label), POPUP_WIDTH - 2 * ARROW_WIDTH, nil, "left", true),
			makeIconChip(C.ICON_SEARCH, ARROW_WIDTH, openSearchDialog, #all_icons == 0),
			makeChip("✕", ARROW_WIDTH, function()
				if popup then
					popup:onClose()
				end
			end),
		}))
		table.insert(rows, makeSeparatorLine())

		local folder_btn_width = math.min(FOLDER_ACTION_WIDTH, math.floor(POPUP_WIDTH / 3))
		local folder_label_width = math.max(1, POPUP_WIDTH - folder_btn_width)
		table.insert(rows, HorizontalGroup:new({
			makeChip(T(_("Folder: %1"), folder_display), folder_label_width, openFolderChooser, "left", false),
			is_custom_dir
				and makeChip(_("Default"), folder_btn_width, function()
					self:setCustomIconsDirOverride(nil)
					active_dir = default_dir
					search_query = ""
					reloadIcons(true)
					rebuild()
				end, "center", true)
				or makeChip(_("Browse"), folder_btn_width, openFolderChooser, "center", true),
		}))
		table.insert(rows, makeSeparatorLine())

		if search_query ~= "" then
			table.insert(rows, HorizontalGroup:new({
				makeChip(
					T(_("Filter: %1 (%2)"), search_query, #icons),
					folder_label_width,
					openSearchDialog,
					"left",
					false
				),
				makeChip(_("Clear"), folder_btn_width, function()
					search_query = ""
					applyFilter(true)
					rebuild()
				end, "center", true),
			}))
			table.insert(rows, makeSeparatorLine())
		end

		local none_selected = selected_path == nil
		local on_select_none = function()
			selectAndClose(nil)
		end
		table.insert(rows, HorizontalGroup:new({
			makeChip(none_selected and RADIO_ON or RADIO_OFF, RADIO_WIDTH, on_select_none, "center", false),
			makeChip(self:getActionButtonLabel(action), ICON_COL_WIDTH, on_select_none, "center", true),
			makeChip(_("None (use text)"), NAME_WIDTH, on_select_none, "left", none_selected),
		}))
		table.insert(rows, makeSeparatorLine())

		if #icons == 0 then
			local empty_text
			if search_query ~= "" then
				empty_text = T(_("No matching icons for \"%1\""), search_query)
			elseif active_dir then
				empty_text = T(_("No icon files found in %1"), folder_display)
			else
				empty_text = _("Plugin folder not found.")
			end
			table.insert(rows, HorizontalGroup:new({
				makeChip(empty_text, POPUP_WIDTH, nil, "left", false, true),
			}))
			return rows
		end

		if current_page > total_pages then
			current_page = total_pages
		end
		local start_idx = (current_page - 1) * page_size + 1
		local end_idx = math.min(#icons, start_idx + page_size - 1)

		for idx = start_idx, end_idx do
			local filename = icons[idx]
			local fullpath = active_dir .. "/" .. filename
			local is_selected = selected_path == fullpath
			local display_name = filename:gsub("%.[sS][vV][gG]$", ""):gsub("%.[pP][nN][gG]$", "")
			local on_select = function()
				selectAndClose(fullpath)
			end
			table.insert(rows, HorizontalGroup:new({
				makeChip(is_selected and RADIO_ON or RADIO_OFF, RADIO_WIDTH, on_select, "center", false),
				makeIconPreviewChip(fullpath, on_select),
				makeChip(display_name, NAME_WIDTH, on_select, "left", is_selected),
			}))
			table.insert(rows, makeSeparatorLine())
		end

		if total_pages > 1 then
			local shown = math.max(0, end_idx - start_idx + 1)
			for _i = shown + 1, page_size do
				table.insert(rows, makeBlankRow())
				table.insert(rows, makeSeparatorLine())
			end

			table.insert(rows, HorizontalGroup:new({
				makeChip("<<", JUMP_WIDTH, function()
					if current_page > 1 then
						current_page = 1
						rebuild()
					end
				end, "center", false, current_page <= 1),
				makeIconChip(C.ICON_PREVIOUS, ARROW_WIDTH, function()
					if current_page > 1 then
						current_page = current_page - 1
						rebuild()
					end
				end, current_page <= 1),
				makeChip(
					string.format("%d / %d", current_page, total_pages),
					POPUP_WIDTH - 2 * ARROW_WIDTH - 2 * JUMP_WIDTH,
					openPageJumpDialog
				),
				makeIconChip(C.ICON_NEXT, ARROW_WIDTH, function()
					if current_page < total_pages then
						current_page = current_page + 1
						rebuild()
					end
				end, current_page >= total_pages),
				makeChip(">>", JUMP_WIDTH, function()
					if current_page < total_pages then
						current_page = total_pages
						rebuild()
					end
				end, "center", false, current_page >= total_pages),
			}))
		else
			table.remove(rows)
		end

		return rows
	end

	rebuild = function()
		closePopup()
		popup = FloatingDictionaryButtonSettingsPopup:new({
			body = VerticalGroup:new(buildRows()),
			close_callback = function()
				popup = nil
			end,
			border_thickness = self:getPopupBorderThickness(),
			border_color = self:getPopupBorderColor(),
			on_swipe = function(direction)
				if total_pages <= 1 then
					return false
				end
				if direction == "west" and current_page < total_pages then
					current_page = current_page + 1
					rebuild()
					return true
				elseif direction == "east" and current_page > 1 then
					current_page = current_page - 1
					rebuild()
					return true
				end
				return false
			end,
		})
		UIManager:show(popup)
	end

	rebuild()
end

-- Centered popup opened from the gear button next to the word: one row per
-- footer button, showing its compact letter, its full name, and an explicit
-- checkbox (checked = shown, empty = hidden), plus its own ↑/↓ chips to
-- reorder it. The whole popup is rebuilt after every tap so the checkbox and
-- arrows immediately reflect the new state. Reuses the same persisted
-- settings as the plugin submenu (genVisibleActionsMenu).
function FloatingDictionary:showButtonSettingsMenu(on_close)
	self._ext_actions = nil
	local CHECKBOX_ON = "☑"
	local CHECKBOX_OFF = "☐"
	local RADIO_ON = "●"
	local RADIO_OFF = "○"
	local ROW_HEIGHT = Screen:scaleBySize(50)
	local ARROW_WIDTH = Screen:scaleBySize(50)
	-- Narrower than ARROW_WIDTH since "<<"/">>" is a shorter label than the
	-- ‹›-style icon chips; keeps the page-number label from getting too
	-- cramped in between all four pager chips.
	local JUMP_WIDTH = Screen:scaleBySize(38)
	local POPUP_WIDTH = math.floor(Screen:getWidth() * 0.82)
	local TAB_WIDTH = math.floor(POPUP_WIDTH / 2)
	local row_face = Font:getFace("cfont", C.UI_FONT_SIZE)
	local popup

	-- Which of the two tabs is currently shown. Persists only for the
	-- lifetime of this popup (not saved), so it always opens on "buttons".
	local current_tab = "buttons"
	-- Current page within the Font tab's list (reset to 1 every time the
	-- Font tab is entered). Paginated, rather than scrollable, so the
	-- popup's box is always exactly the same size as the Buttons tab.
	local font_page = 1

	local function closePopup()
		if popup then
			pcall(function()
				UIManager:close(popup)
			end)
			popup = nil
		end
	end

	local function makeChip(text, width, callback, align, bold, disabled)
		return PreviewButton:new({
			text = text,
			face = row_face,
			width = width,
			height = ROW_HEIGHT,
			align = align or "center",
			callback = callback,
			bold = bold,
			disabled = disabled,
		})
	end

	local function makeIconChip(icon, width, callback)
		return PreviewButton:new({
			icon = icon,
			width = width,
			height = ROW_HEIGHT,
			icon_width = C.KOREADER_ICON_SIZE,
			icon_height = C.KOREADER_ICON_SIZE,
			callback = callback,
		})
	end

	local function makeSeparatorLine()
		return LineWidget:new({
			background = Blitbuffer.COLOR_LIGHT_GRAY,
			dimen = Geom:new({ w = POPUP_WIDTH, h = C.BUTTON_SEPARATOR_WIDTH }),
		})
	end

	local function makeBlankRow()
		return HorizontalGroup:new({ makeChip("", POPUP_WIDTH, nil, "left") })
	end

	-- Number of rows the Buttons tab shows (fixed for a given install: all
	-- actions plus the two nav arrows and the external-plugins group).
	-- Used as the Font tab's page size too, so both tabs always render the
	-- exact same box size.
	local function getButtonsTabRowCount()
		local ordered_actions = self:getOrderedActions()
		return #ordered_actions
	end

	local rebuild -- forward declaration, referenced by row callbacks below

	-- Header ("Floating Dictionary buttons" + close) plus the two-tab bar
	-- used by both tabs' content.
	local function buildHeaderRows()
		local rows = {}

		table.insert(rows, HorizontalGroup:new({
			makeChip(_("Floating Dictionary settings"), POPUP_WIDTH - ARROW_WIDTH, nil, "left"),
			makeChip("✕", ARROW_WIDTH, function()
				popup:onClose()
			end),
		}))
		table.insert(rows, makeSeparatorLine())

		-- Active tab is marked with a bullet and bold text; tapping either
		-- tab (even the active one) just re-renders that tab's content.
		local buttons_label = (current_tab == "buttons" and "● " or "") .. _("Buttons")
		local font_label = (current_tab == "font" and "● " or "") .. _("Font")
		table.insert(rows, HorizontalGroup:new({
			makeChip(buttons_label, TAB_WIDTH, function()
				current_tab = "buttons"
				rebuild()
			end, "center", current_tab == "buttons"),
			makeChip(font_label, POPUP_WIDTH - TAB_WIDTH, function()
				if current_tab ~= "font" then
					font_page = 1
				end
				current_tab = "font"
				rebuild()
			end, "center", current_tab == "font"),
		}))
		table.insert(rows, makeSeparatorLine())

		return rows
	end

	local function buildButtonRows()
		local rows = {}

		local ordered_actions = self:getOrderedActions()
		local visible_ids = {}
		for _, action in ipairs(ordered_actions) do
			table.insert(visible_ids, action.id)
		end

		for list_pos, action_id in ipairs(visible_ids) do
			local action = self:getActionById(action_id)
			local initial = self:getActionButtonLabel(action)
			local is_first = list_pos == 1
			local is_last = list_pos == #visible_ids
			local arrow_count = (is_first and 0 or 1) + (is_last and 0 or 1)

			local row_widgets = {}

			local checkbox = self:isActionVisible(action.id) and CHECKBOX_ON or CHECKBOX_OFF
			table.insert(row_widgets, makeChip(
				string.format("%s  %s  %s", checkbox, initial, action.label),
				POPUP_WIDTH - arrow_count * ARROW_WIDTH,
				function()
					self:setActionVisible(action.id, not self:isActionVisible(action.id))
					rebuild()
				end,
				"left"
			))

			-- ↑ and ↓ are two separate tappable chips (not one shared zone),
			-- so either can be pressed on its own, and they always sit at
			-- the right edge of the row. Whichever direction has nowhere
			-- left to go is simply left out.
			if not is_first then
				table.insert(row_widgets, makeChip("↑", ARROW_WIDTH, function()
					self:moveAction(action.id, -1)
					rebuild()
				end))
			end
			if not is_last then
				table.insert(row_widgets, makeChip("↓", ARROW_WIDTH, function()
					self:moveAction(action.id, 1)
					rebuild()
				end))
			end

			table.insert(rows, HorizontalGroup:new(row_widgets))
			table.insert(rows, makeSeparatorLine())
		end

		return rows
	end

	-- Reuses genFontFamilyMenu()'s items (built for the native KOReader
	-- menu) so the font list logic only lives in one place; here we just
	-- render each item as a full-width tappable row instead. Paginated to
	-- exactly getButtonsTabRowCount() rows per page (blank rows pad out a
	-- short last page), so this tab is always the same box size as Buttons.
	-- Shared by buildFontRows() and the swipe handler so both agree on how
	-- many pages the Font tab currently has.
	local function getFontTotalPages()
		local per_page = math.max(1, getButtonsTabRowCount())
		local count = #self:genFontFamilyMenu()
		return math.max(1, math.ceil(count / per_page))
	end

	local function buildFontRows()
		local rows = {}
		local font_items = self:genFontFamilyMenu()
		local per_page = math.max(1, getButtonsTabRowCount())
		local total_pages = getFontTotalPages()
		if font_page > total_pages then
			font_page = total_pages
		end

		local start_idx = (font_page - 1) * per_page + 1
		local end_idx = math.min(#font_items, start_idx + per_page - 1)

		for idx = start_idx, end_idx do
			local item = font_items[idx]
			local label = item.text_func and item.text_func() or item.text
			local checked = item.checked_func and item.checked_func()
			local marker = checked and RADIO_ON or RADIO_OFF

			table.insert(rows, HorizontalGroup:new({
				makeChip(
					string.format("%s  %s", marker, label),
					POPUP_WIDTH,
					function()
						if item.callback then
							item.callback()
						end
						-- Selecting a font shouldn't require closing this
						-- menu to see it take effect: refresh the dictionary
						-- popup underneath immediately, then rebuild() puts
						-- this settings card back on top of it.
						if on_close then
							on_close()
						end
						rebuild()
					end,
					"left"
				),
			}))
			table.insert(rows, makeSeparatorLine())
		end

		-- Pad a short last page with blank rows so every page (and the
		-- Buttons tab) renders at exactly the same height.
		local shown = math.max(0, end_idx - start_idx + 1)
		for _ = shown + 1, per_page do
			table.insert(rows, makeBlankRow())
			table.insert(rows, makeSeparatorLine())
		end

		if total_pages > 1 then
			table.insert(rows, HorizontalGroup:new({
				makeChip("<<", JUMP_WIDTH, function()
					if font_page > 1 then
						font_page = 1
						rebuild()
					end
				end, "center", false, font_page <= 1),
				makeIconChip(C.ICON_PREVIOUS, ARROW_WIDTH, function()
					if font_page > 1 then
						font_page = font_page - 1
						rebuild()
					end
				end),
				makeChip(
					string.format("%d / %d", font_page, total_pages),
					POPUP_WIDTH - 2 * ARROW_WIDTH - 2 * JUMP_WIDTH,
					nil
				),
				makeIconChip(C.ICON_NEXT, ARROW_WIDTH, function()
					if font_page < total_pages then
						font_page = font_page + 1
						rebuild()
					end
				end),
				makeChip(">>", JUMP_WIDTH, function()
					if font_page < total_pages then
						font_page = total_pages
						rebuild()
					end
				end, "center", false, font_page >= total_pages),
			}))
		end

		return rows
	end

	local function buildRows()
		local rows = buildHeaderRows()
		if current_tab == "font" then
			for _, row in ipairs(buildFontRows()) do
				table.insert(rows, row)
			end
		else
			for _, row in ipairs(buildButtonRows()) do
				table.insert(rows, row)
			end
		end
		return rows
	end

	rebuild = function()
		closePopup()
		popup = FloatingDictionaryButtonSettingsPopup:new({
			body = VerticalGroup:new(buildRows()),
			close_callback = on_close,
			border_thickness = self:getPopupBorderThickness(),
			border_color = self:getPopupBorderColor(),
			-- West/east swipe pages the Font list, same convention the
			-- dictionary popup uses to flip between results. Only wired up
			-- while the Font tab is showing; ignored on the Buttons tab.
			on_swipe = function(direction)
				if current_tab ~= "font" then
					return false
				end

				local total_pages = getFontTotalPages()
				if direction == "west" and font_page < total_pages then
					font_page = font_page + 1
					rebuild()
					return true
				elseif direction == "east" and font_page > 1 then
					font_page = font_page - 1
					rebuild()
					return true
				end

				return false
			end,
		})
		UIManager:show(popup)
	end

	rebuild()
end

end

return M
