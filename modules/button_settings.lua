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
local ExternalPlugins = requireLocal("modules/external_plugins")
local ButtonWidgets = requireLocal("modules/button_widgets")
local PreviewButton = ButtonWidgets.PreviewButton
local OverlayWidgets = requireLocal("modules/overlay_widgets")
local FloatingDictionaryButtonSettingsPopup = OverlayWidgets.FloatingDictionaryButtonSettingsPopup
local Screen = Device.screen

local M = {}

-- Exact 44 bundled SVG filenames shipped in v6.4.0/v6.4.1 mapped to their
-- standardized English names in v6.5.0.
local LEGACY_BUNDLE_ICON_ALIASES = {
	["A.svg"] = "Font.svg",
	["A (Duotone).svg"] = "Font (Duotone).svg",
	["A+.svg"] = "Font Plus.svg",
	["A+ (Duotone).svg"] = "Font Plus (Duotone).svg",
	["AI.svg"] = "AI.svg",
	["AI (Duotone).svg"] = "AI (Duotone).svg",
	["ANKI.svg"] = "Anki.svg",
	["ANKI (Duotone).svg"] = "Anki (Duotone).svg",
	["CAJA.svg"] = "Box.svg",
	["CAJA (Duotone).svg"] = "Box (Duotone).svg",
	["DICCIONARIO.svg"] = "Dictionary.svg",
	["DICCIONARIO (Duotone).svg"] = "Dictionary (Duotone).svg",
	["FLECHA ABAJO.svg"] = "Arrow Down.svg",
	["FLECHA ABAJO (Duotone).svg"] = "Arrow Down (Duotone).svg",
	["FLECHA ARRIBA.svg"] = "Arrow Up.svg",
	["FLECHA ARRIBA (Duotone).svg"] = "Arrow Up (Duotone).svg",
	["FLECHA DERECHA.svg"] = "Arrow Right.svg",
	["FLECHA DERECHA (Duotone).svg"] = "Arrow Right (Duotone).svg",
	["FLECHA IZQUIERDA.svg"] = "Arrow Left.svg",
	["FLECHA IZQUIERDA (Duotone).svg"] = "Arrow Left (Duotone).svg",
	["FULLTEXT.svg"] = "Fulltext Search.svg",
	["FULLTEXT (Duotone).svg"] = "Fulltext Search (Duotone).svg",
	["HISTORIAL.svg"] = "History.svg",
	["HISTORIAL (Duotone).svg"] = "History (Duotone).svg",
	["LAPIZ.svg"] = "Edit.svg",
	["LAPIZ (Duotone).svg"] = "Edit (Duotone).svg",
	["LUPA.svg"] = "Search.svg",
	["LUPA (Duotone).svg"] = "Search (Duotone).svg",
	["MARCADOR.svg"] = "Bookmark.svg",
	["MARCADOR (Duotone).svg"] = "Bookmark (Duotone).svg",
	["NOTA.svg"] = "Note.svg",
	["NOTA (Duotone).svg"] = "Note (Duotone).svg",
	["RESALTADOR.svg"] = "Highlight.svg",
	["RESALTADOR (Duotone).svg"] = "Highlight (Duotone).svg",
	["TRADUCIR.svg"] = "Translate.svg",
	["TRADUCIR (Duotone).svg"] = "Translate (Duotone).svg",
	["TRADUCTOR.svg"] = "Translator.svg",
	["TRADUCTOR (Duotone).svg"] = "Translator (Duotone).svg",
	["VOCABULARIO.svg"] = "Vocabulary.svg",
	["VOCABULARIO (Duotone).svg"] = "Vocabulary (Duotone).svg",
	["WIKIPEDIA.svg"] = "Wikipedia.svg",
	["WIKIPEDIA (Duotone).svg"] = "Wikipedia (Duotone).svg",
	["XRAY.svg"] = "X-Ray.svg",
	["XRAY (Duotone).svg"] = "X-Ray (Duotone).svg",
}
M.LEGACY_BUNDLE_ICON_ALIASES = LEGACY_BUNDLE_ICON_ALIASES

-- Extracts the bare filename when `entry` is a bare name or sits directly
-- inside floatingdictionary-images/. Returns nil for external user paths.
local function extractBundledIconFilename(entry)
	if type(entry) ~= "string" or entry == "" then
		return nil, nil, nil
	end
	if not entry:find("[/\\]") then
		return entry, "", nil
	end
	local dir_name = C.CUSTOM_ICONS_DIR_NAME
	local marker = "/" .. dir_name .. "/"
	local idx = entry:find(marker, 1, true)
	local prefix, filename
	if idx then
		prefix = entry:sub(1, idx + #marker - 1)
		filename = entry:sub(idx + #marker)
	elseif entry:sub(1, #dir_name + 1) == dir_name .. "/" then
		prefix = dir_name .. "/"
		filename = entry:sub(#dir_name + 2)
	else
		return nil, nil, nil
	end
	if filename:find("[/\\]") then
		return nil, nil, nil
	end
	return filename, prefix, prefix
end

local function resolveLegacyBundledIcon(entry, default_dir)
	if not default_dir then
		return nil, nil
	end
	local filename = extractBundledIconFilename(entry)
	local new_name = filename and LEGACY_BUNDLE_ICON_ALIASES[filename] or nil
	if not new_name then
		return nil, nil
	end
	local candidate = default_dir .. "/" .. new_name
	if U.fileExists(candidate) then
		return candidate, new_name
	end
	return nil, nil
end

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
		if action_id == C.ACTION_WIKI_FULL then
			return G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON) ~= false
		end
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
	local flag = visible and true or false
	saved[action_id] = flag
	G_reader_settings:saveSetting(C.SETTING_VISIBLE_ACTIONS, saved)
	if action_id == C.ACTION_WIKI_FULL then
		G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON, flag)
		local wiki_vis = G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS)
		if type(wiki_vis) == "table" then
			wiki_vis[C.ACTION_WIKI_FULL] = flag
			G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS, wiki_vis)
		end
	end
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
function FloatingDictionary:getActionOrderSetting(include_dormant)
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
		local is_dormant_ext = include_dormant
			and type(action_id) == "string"
			and action_id:sub(1, 4) == "ext:"
			and not ext_by_id[action_id]
		if action_id == C.ACTION_EXTERNAL then
			ext_insert_pos = ext_insert_pos or (#order + 1)
		elseif (C.ACTION_BY_ID[action_id] or ext_by_id[action_id] or is_dormant_ext) and not seen[action_id] then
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

-- Swaps action_id with its nearest active neighbor in the given direction
-- (-1 = up/earlier, 1 = down/later) while preserving dormant ext:* slots in
-- the persisted order. No-op at either end of the list.
function FloatingDictionary:moveAction(action_id, direction)
	local order = self:getActionOrderSetting(true)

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
	while target_pos >= 1 and target_pos <= #order and not self:getActionById(order[target_pos]) do
		target_pos = target_pos + direction
	end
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

-- Raw saved small-menu order preserving dormant ext:* IDs so temporarily
-- missing/uninstalled plugins keep their slot when other buttons change.
local function readRawSmallMenuIds(self)
	local saved = G_reader_settings:readSetting(C.SETTING_SMALL_MENU_BUTTONS)
	local raw = {}
	local seen = {}
	if type(saved) == "table" then
		for _, id in ipairs(saved) do
			local is_dormant_ext = type(id) == "string" and id:sub(1, 4) == "ext:" and not self:getActionById(id)
			if (self:getActionById(id) or is_dormant_ext) and not seen[id] then
				seen[id] = true
				table.insert(raw, id)
			end
		end
	end
	if #raw == 0 then
		for _, id in ipairs(self:getSmallMenuButtonIds()) do
			raw[#raw + 1] = id
		end
	end
	return raw
end

-- Enables/disables one action, appending newly-enabled ones to the end of
-- the current order. Refuses to enable a button beyond SMALL_MENU_MAX_BUTTONS
-- active slots (returns false plus a user-facing message). Dormant ext:* IDs
-- from uninstalled plugins are preserved in place without consuming active slots.
function FloatingDictionary:toggleSmallMenuButton(action_id)
	local active = self:getSmallMenuButtonIds()
	local raw = readRawSmallMenuIds(self)

	for pos, id in ipairs(raw) do
		if id == action_id then
			table.remove(raw, pos)
			self:setSmallMenuButtonIds(raw)
			return true
		end
	end

	if #active >= C.SMALL_MENU_MAX_BUTTONS then
		return false, T(_("Maximum of %1 buttons. Remove one first."), C.SMALL_MENU_MAX_BUTTONS)
	end

	table.insert(raw, action_id)
	self:setSmallMenuButtonIds(raw)
	return true
end

function FloatingDictionary:moveSmallMenuButton(action_id, direction)
	local active = self:getSmallMenuButtonIds()
	local active_pos
	for pos, id in ipairs(active) do
		if id == action_id then
			active_pos = pos
			break
		end
	end
	local neighbor_id = active_pos and active[active_pos + direction] or nil
	if not neighbor_id then
		return
	end

	local raw = readRawSmallMenuIds(self)
	local idx_a, idx_b
	for pos, id in ipairs(raw) do
		if id == action_id then
			idx_a = pos
		elseif id == neighbor_id then
			idx_b = pos
		end
	end
	if not idx_a or not idx_b then
		return
	end

	raw[idx_a], raw[idx_b] = raw[idx_b], raw[idx_a]
	self:setSmallMenuButtonIds(raw)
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
local function formatActionDisplayName(action)
	if not action then
		return ""
	end
	local label = action.label or action.id or ""
	if action.kind == "external_button"
		and type(action.source_plugin) == "string"
		and action.source_plugin ~= "" then
		if action.source_plugin:lower() == label:lower() then
			return T(_("%1 (Plugin)"), label)
		end
		return T("%1 (%2)", label, action.source_plugin)
	end
	if action.kind == "context_button" then
		local ctx_label = action.card_context == "wikipedia" and _("Wikipedia")
			or (action.card_context == "translate" and _("Translate"))
		if ctx_label then
			return T("%1 (%2)", label, ctx_label)
		end
	end
	return label
end

-- Shared candidate list for Small menu buttons (FloatDict core actions,
-- Add Note, and external plugins grouped alphabetically by source_plugin,
-- with unknown plugins placed last under "Other plugins"). Deduplicated by id.
local function buildSmallMenuCandidates(self)
	local candidates = {}
	local seen = {}

	for __, action in ipairs(C.ACTIONS) do
		if not action.kind and not seen[action.id] then
			seen[action.id] = true
			table.insert(candidates, {
				id = action.id, label = action.label, source = "FloatDict",
			})
		end
	end

	for __, action in ipairs(C.SMALL_MENU_ACTIONS) do
		if not seen[action.id] then
			seen[action.id] = true
			table.insert(candidates, {
				id = action.id, label = action.label, source = "FloatDict",
			})
		end
	end

	local other_label = _("Other plugins")
	local ext_groups = {}
	local ext_group_names = {}
	self:getExternalActions()
	for __, action in ipairs(self._ext_actions or {}) do
		if not seen[action.id] then
			seen[action.id] = true
			local group_name = (type(action.source_plugin) == "string" and action.source_plugin ~= "")
				and action.source_plugin or other_label
			if not ext_groups[group_name] then
				ext_groups[group_name] = {}
				ext_group_names[#ext_group_names + 1] = group_name
			end
			table.insert(ext_groups[group_name], {
				id = action.id,
				label = action.label,
				short_label = action.short_label,
				source = group_name,
				source_plugin = action.source_plugin,
				external = true,
			})
		end
	end

	table.sort(ext_group_names, function(a, b)
		if a == other_label and b ~= other_label then return false end
		if b == other_label and a ~= other_label then return true end
		return a:lower() < b:lower()
	end)
	for __, group_name in ipairs(ext_group_names) do
		local group = ext_groups[group_name]
		table.sort(group, function(a, b)
			local la, lb = tostring(a.label):lower(), tostring(b.label):lower()
			if la ~= lb then
				return la < lb
			end
			return tostring(a.id) < tostring(b.id)
		end)
		for _j, cand in ipairs(group) do
			table.insert(candidates, cand)
		end
	end

	return candidates
end

-- Visual paginated modal for Small menu buttons: Selected section with inline
-- ↑/↓/× controls + Available section grouped by FloatDict and plugin name.
-- Reuses ReorderListPopup.
function FloatingDictionary:showSmallMenuButtonsPopup(touchmenu_instance)
	self._ext_actions = nil
	local ReorderListPopup = requireLocal("modules/reorder_list_popup")

	local popup = ReorderListPopup:new({
		title = _("Small menu buttons (text only)"),
		border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil,
		border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil,
		get_rows = function()
			local rows = {}
			local enabled_order = self:getSmallMenuButtonIds()
			table.insert(rows, {
				kind = "heading",
				text = T(_("Selected (%1/%2)"), #enabled_order, C.SMALL_MENU_MAX_BUTTONS),
			})
			if #enabled_order == 0 then
				table.insert(rows, {
					kind = "empty",
					text = _("No buttons shown"),
				})
			else
				for pos, action_id in ipairs(enabled_order) do
					local action = self:getActionById(action_id)
					local custom = self:getSmallMenuCustomLabel(action_id)
					local base_label = action and (action.kind == "external_button" and formatActionDisplayName(action) or action.label) or action_id
					local label = custom and T('%1 → "%2"', base_label, custom) or base_label
					table.insert(rows, {
						kind = "selected",
						id = action_id,
						label = T("%1. %2", pos, label),
						can_up = pos > 1,
						can_down = pos < #enabled_order,
						show_remove = true,
						on_up = function(pop)
							self:moveSmallMenuButton(action_id, -1)
							pop:followId(action_id, "selected")
							pop:rebuild()
						end,
						on_down = function(pop)
							self:moveSmallMenuButton(action_id, 1)
							pop:followId(action_id, "selected")
							pop:rebuild()
						end,
						on_remove = function(pop)
							self:toggleSmallMenuButton(action_id)
							pop:rebuild()
						end,
					})
				end
			end

			local function makeAvailableRow(cand, separator_dark)
				local label = cand.label
				if cand.external then
					local custom = self:getSmallMenuCustomLabel(cand.id)
					local effective = custom or cand.short_label or cand.label
					if effective ~= cand.label or custom then
						label = T('%1 → "%2"', cand.label, effective)
					end
				end
				return {
					kind = "available",
					id = cand.id,
					label = label,
					checked = self:isSmallMenuButtonEnabled(cand.id),
					separator_dark = separator_dark or nil,
					on_toggle = function(pop)
						local ok, err = self:toggleSmallMenuButton(cand.id)
						if not ok and err and type(self.notify) == "function" then
							self:notify(err)
						end
						pop:rebuild()
					end,
					on_tap = cand.external and function(pop)
						local shim = {
							updateItems = function()
								if pop and not pop._closed then
									pop:rebuild()
								end
							end,
						}
						self:showActionCustomLabelDialog(cand.id, shim, function() return {} end, {
							description = _("Text shown on this button. Leave blank to use the plugin's own name."),
							input_hint = cand.short_label or cand.label,
							get = function(id) return self:getSmallMenuCustomLabel(id) end,
							set = function(id, text) self:setSmallMenuCustomLabel(id, text) end,
						})
					end or nil,
				}
			end

			local function appendPartitioned(group)
				local checked_list, unchecked_list = {}, {}
				for __, cand in ipairs(group) do
					if self:isSmallMenuButtonEnabled(cand.id) then
						checked_list[#checked_list + 1] = cand
					else
						unchecked_list[#unchecked_list + 1] = cand
					end
				end
				for i, cand in ipairs(checked_list) do
					local is_boundary = (i == #checked_list and #unchecked_list > 0)
					table.insert(rows, makeAvailableRow(cand, is_boundary))
				end
				for __, cand in ipairs(unchecked_list) do
					table.insert(rows, makeAvailableRow(cand, false))
				end
			end

			local group_order = {}
			local groups = {}
			for __, candidate in ipairs(buildSmallMenuCandidates(self)) do
				local g = candidate.source or "FloatDict"
				if not groups[g] then
					groups[g] = {}
					group_order[#group_order + 1] = g
				end
				groups[g][#groups[g] + 1] = candidate
			end
			for __, g in ipairs(group_order) do
				table.insert(rows, {
					kind = "heading",
					text = g,
				})
				appendPartitioned(groups[g])
			end

			return rows
		end,
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end,
	})
	UIManager:show(popup)
	return popup
end

function FloatingDictionary:genSmallMenuButtonsMenu()
	self._ext_actions = nil
	local items = {}

	table.insert(items, {
		text = T(_("Choose up to %1 buttons for the small selection menu, and set their order."), C.SMALL_MENU_MAX_BUTTONS),
		enabled = false,
		separator = true,
	})

	local enabled_order = self:getSmallMenuButtonIds()
	for pos, action_id in ipairs(enabled_order) do
		local action = self:getActionById(action_id)
		table.insert(items, {
			text_func = function()
				local display = action and (action.kind == "external_button" and formatActionDisplayName(action) or action.label) or action_id
				return T("%1. %2", pos, display)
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
	for __, candidate in ipairs(buildSmallMenuCandidates(self)) do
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
	if action.footer_label then
		return action.footer_label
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
	self.plugin_icon_cache = {}
	self._custom_folder_index = nil
end

function FloatingDictionary:getCustomIconsDir()
	return self:getCustomIconsDirOverride() or self:getDefaultCustomIconsDir()
end

-- Separate browse memory for the single-button icon picker so navigating to a
-- folder for one button never mutates the global Custom folder pack setting.
function FloatingDictionary:getLastBrowsedIconsDir()
	local saved = normalizeDirPath(G_reader_settings:readSetting("floatingdictionary_last_browsed_icons_dir"))
	if not saved then
		return nil
	end
	local attr = lfs.attributes(saved)
	if not attr or attr.mode ~= "directory" then
		return nil
	end
	return saved
end

function FloatingDictionary:setLastBrowsedIconsDir(dir)
	local normalized = normalizeDirPath(dir)
	local default_dir = self:getDefaultCustomIconsDir()
	if not normalized or (default_dir and normalized == default_dir) then
		G_reader_settings:saveSetting("floatingdictionary_last_browsed_icons_dir", nil)
	else
		G_reader_settings:saveSetting("floatingdictionary_last_browsed_icons_dir", normalized)
	end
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
	local is_default_dir = default_dir ~= nil and resolveRealDir(dir) == default_dir
	local exact_names = is_default_dir and {} or nil

	for entry in iter, dir_obj do
		if entry ~= "." and entry ~= ".." then
			local lower = entry:lower()
			local skip_about_logo = is_default_dir and (lower == "logo.svg" or lower == "logo.png")
			if not skip_about_logo and isSupportedIconFilename(entry) then
				if lfs.attributes(dir .. "/" .. entry, "mode") == "file" then
					table.insert(entries, { name = entry, key = lower })
					if exact_names then
						exact_names[entry] = true
					end
				end
			end
		end
	end

	if is_default_dir then
		local filtered = {}
		for i = 1, #entries do
			local item = entries[i]
			local alias = LEGACY_BUNDLE_ICON_ALIASES[item.name]
			local is_duplicate_legacy = alias ~= nil
				and alias ~= item.name
				and exact_names[alias] == true
			if not is_duplicate_legacy then
				table.insert(filtered, item)
			end
		end
		entries = filtered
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

-- Global button display mode ("icons" | "text" | "mixed") and bundled icon set
-- ("line" | "duotone"). Default is "icons" + Editorial Line for all installs
-- so buttons show icons instead of single letters out of the box; existing
-- per-button custom icons remain intact.
function FloatingDictionary:getButtonDisplay()
	local saved = G_reader_settings:readSetting(C.SETTING_BUTTON_DISPLAY)
	if saved == C.BUTTON_DISPLAY_TEXT
		or saved == C.BUTTON_DISPLAY_ICONS
		or saved == C.BUTTON_DISPLAY_MIXED then
		return saved
	end
	return C.BUTTON_DISPLAY_DEFAULT
end

function FloatingDictionary:getButtonDisplayBase()
	local saved = G_reader_settings:readSetting(C.SETTING_BUTTON_DISPLAY_BASE)
	if saved == C.BUTTON_DISPLAY_TEXT or saved == C.BUTTON_DISPLAY_ICONS then
		return saved
	end
	return C.BUTTON_DISPLAY_ICONS
end

function FloatingDictionary:setButtonDisplay(mode)
	if mode ~= C.BUTTON_DISPLAY_TEXT
		and mode ~= C.BUTTON_DISPLAY_ICONS
		and mode ~= C.BUTTON_DISPLAY_MIXED then
		mode = C.BUTTON_DISPLAY_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY, mode)
	if mode == C.BUTTON_DISPLAY_ICONS then
		G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY_BASE, C.BUTTON_DISPLAY_ICONS)
		-- Clear sentinel overrides so selecting global Icons really restores
		-- bundled defaults everywhere, while keeping custom SVG/PNG choices.
		local saved = self:getActionCustomIconsSetting()
		local changed = false
		for id, entry in pairs(saved) do
			if entry == C.DEFAULT_ICON_NONE_SENTINEL or entry == C.DEFAULT_ICON_USE_BUNDLE_SENTINEL then
				saved[id] = nil
				changed = true
			end
		end
		if changed then
			G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_ICONS, saved)
		end
	elseif mode == C.BUTTON_DISPLAY_TEXT then
		G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY_BASE, C.BUTTON_DISPLAY_TEXT)
	end
	self.plugin_icon_cache = {}
	return mode
end

function FloatingDictionary:getIconSet()
	local saved = G_reader_settings:readSetting(C.SETTING_ICON_SET)
	if saved == C.ICON_SET_DUOTONE or saved == C.ICON_SET_LINE or saved == C.ICON_SET_CUSTOM then
		return saved
	end
	return C.ICON_SET_DEFAULT
end

-- Adapts a bundled icon (bare filename or path inside floatingdictionary-images/)
-- to the matching Editorial Line / Bold Duotone SVG on disk. Leaves external
-- user folder paths, sentinels, and non-SVG files untouched.
local function adaptBundledIconToSet(value, icon_set, default_dir)
	if type(value) ~= "string"
		or value == ""
		or value == C.DEFAULT_ICON_NONE_SENTINEL
		or value == C.DEFAULT_ICON_USE_BUNDLE_SENTINEL then
		return value
	end

	local filename, prefix, check_dir = extractBundledIconFilename(value)
	if not filename then
		return value
	end
	if not check_dir then
		if not default_dir then
			return value
		end
		check_dir = default_dir .. "/"
	end
	filename = LEGACY_BUNDLE_ICON_ALIASES[filename] or filename

	local stem, ext = filename:match("^(.*)(%.[sS][vV][gG])$")
	if not stem then
		return value
	end

	local base = stem:gsub(" %(Duotone%)$", "")
	local target_name = icon_set == C.ICON_SET_DUOTONE
		and (base .. " (Duotone)" .. ext)
		or (base .. ext)
	if target_name == filename then
		return value
	end

	if U.fileExists(check_dir .. target_name) then
		return prefix .. target_name
	end
	return value
end

function FloatingDictionary:setIconSet(icon_set)
	if icon_set ~= C.ICON_SET_DUOTONE and icon_set ~= C.ICON_SET_LINE and icon_set ~= C.ICON_SET_CUSTOM then
		icon_set = C.ICON_SET_DEFAULT
	end
	G_reader_settings:saveSetting(C.SETTING_ICON_SET, icon_set)
	if icon_set == C.ICON_SET_LINE or icon_set == C.ICON_SET_DUOTONE then
		local saved = self:getActionCustomIconsSetting()
		local default_dir = self:getDefaultCustomIconsDir()
		local changed = false
		for id, entry in pairs(saved) do
			local adapted = adaptBundledIconToSet(entry, icon_set, default_dir)
			if adapted ~= entry then
				saved[id] = adapted
				changed = true
			end
		end
		if changed then
			G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_ICONS, saved)
		end
	end
	self.plugin_icon_cache = {}
	self._custom_folder_index = nil
	return icon_set
end

function FloatingDictionary:getActionCustomIconsSetting()
	local saved = G_reader_settings:readSetting(C.SETTING_ACTION_CUSTOM_ICONS)
	if type(saved) ~= "table" then
		saved = {}
	end
	return saved
end

function FloatingDictionary:hasActionIconOverride(action_id)
	local entry = self:getActionCustomIconsSetting()[action_id]
	return type(entry) == "string" and entry ~= ""
end

function FloatingDictionary:isActionIconForcedText(action_id)
	return self:getActionCustomIconsSetting()[action_id] == C.DEFAULT_ICON_NONE_SENTINEL
end

function FloatingDictionary:isActionIconForcedBundle(action_id)
	return self:getActionCustomIconsSetting()[action_id] == C.DEFAULT_ICON_USE_BUNDLE_SENTINEL
end

-- Returns the full path to action_id's chosen icon file, or nil if none is
-- set, a sentinel override (__none__/__icon__) is active, *or* the previously
-- chosen file no longer exists on disk. Supports both bare filenames (resolved
-- inside floatingdictionary-images/) and absolute paths from user-chosen
-- folders (including hidden /.*** directories). Deliberately does not delete
-- dangling entries so restored files start working again.
-- Eagerly migrates all legacy v6.4.0/v6.4.1 bundled icon names stored in
-- SETTING_ACTION_CUSTOM_ICONS (including hidden and virtual action ids such
-- as ACTION_CLOSE / ACTION_KINDLE_DICTIONARY) while leaving external user
-- folder paths untouched. Flushes only when at least one entry changed.
function FloatingDictionary:migrateLegacyBundledIcons()
	local default_dir = self:getDefaultCustomIconsDir()
	if not default_dir then
		return false
	end
	local saved = G_reader_settings:readSetting(C.SETTING_ACTION_CUSTOM_ICONS)
	if type(saved) ~= "table" then
		return false
	end
	local changed = false
	for action_id, entry in pairs(saved) do
		if type(entry) == "string"
			and entry ~= ""
			and entry ~= C.DEFAULT_ICON_NONE_SENTINEL
			and entry ~= C.DEFAULT_ICON_USE_BUNDLE_SENTINEL then
			local migrated_path, new_name = resolveLegacyBundledIcon(entry, default_dir)
			if migrated_path and new_name ~= entry then
				saved[action_id] = new_name
				changed = true
			end
		end
	end
	if changed then
		G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_ICONS, saved)
		if type(G_reader_settings.flush) == "function" then
			G_reader_settings:flush()
		end
		self.plugin_icon_cache = {}
	end
	return changed
end

function FloatingDictionary:getActionCustomIcon(action_id)
	local saved = self:getActionCustomIconsSetting()
	local entry = saved[action_id]
	if type(entry) ~= "string"
		or entry == ""
		or entry == C.DEFAULT_ICON_NONE_SENTINEL
		or entry == C.DEFAULT_ICON_USE_BUNDLE_SENTINEL then
		return nil
	end

	local default_dir = self:getDefaultCustomIconsDir()
	-- Silently migrate legacy v6.4.0/v6.4.1 bundled icon names to their new
	-- English filenames first (even if the obsolete SVG still exists on disk),
	-- while leaving external user folder paths untouched.
	local migrated_path, new_name = resolveLegacyBundledIcon(entry, default_dir)
	if migrated_path then
		if new_name ~= entry then
			saved[action_id] = new_name
			G_reader_settings:saveSetting(C.SETTING_ACTION_CUSTOM_ICONS, saved)
		end
		return migrated_path
	end

	local fullpath
	if isAbsolutePath(entry) then
		fullpath = entry
		if U.fileExists(fullpath) then
			return fullpath
		end
	else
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
	end
	return nil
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
	-- Auto-switch to Mixed when a single button override contradicts the
	-- active global display mode (e.g. forcing text in Icons mode, or picking
	-- an icon while in Text mode).
	if type(value) == "string" and value ~= "" then
		local display = self:getButtonDisplay()
		if value == C.DEFAULT_ICON_NONE_SENTINEL and display == C.BUTTON_DISPLAY_ICONS then
			G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY_BASE, C.BUTTON_DISPLAY_ICONS)
			G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY, C.BUTTON_DISPLAY_MIXED)
			self.plugin_icon_cache = {}
		elseif value ~= C.DEFAULT_ICON_NONE_SENTINEL and display == C.BUTTON_DISPLAY_TEXT then
			G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY_BASE, C.BUTTON_DISPLAY_TEXT)
			G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY, C.BUTTON_DISPLAY_MIXED)
			self.plugin_icon_cache = {}
		end
	end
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

function FloatingDictionary:getDefaultBundleIconBasename(action_id)
	if C.DEFAULT_BUNDLE_ICONS[action_id] then
		return C.DEFAULT_BUNDLE_ICONS[action_id]
	end
	local action = type(action_id) == "string" and action_id:sub(1, 4) == "ext:"
		and self._ext_actions_by_id and self._ext_actions_by_id[action_id] or nil
	return ExternalPlugins.getIconBasename(action_id, action and action.label, action)
end

local function normalizeIconMatchKey(name)
	return tostring(name or ""):lower():gsub("[%s_%-]+", "")
end

-- Auto-matches an action's English bundle icon name against .svg/.png files in
-- the user's configured custom icons folder (case-insensitive, ignoring spaces,
-- hyphens, and underscores; prefers .svg over .png on collision).
function FloatingDictionary:getCustomFolderIconFile(action_id)
	local basename = self:getDefaultBundleIconBasename(action_id)
	local custom_dir = self:getCustomIconsDirOverride()
	if not basename or not custom_dir then
		return nil
	end
	if not self._custom_folder_index or self._custom_folder_index.dir ~= custom_dir then
		local map = {}
		for _, filename in ipairs(self:getAvailableCustomIcons(custom_dir)) do
			local stem = filename:match("^(.*)%.([sS][vV][gG])$")
			local is_svg = true
			if not stem then
				stem = filename:match("^(.*)%.([pP][nN][gG])$")
				is_svg = false
			end
			if stem then
				local key = normalizeIconMatchKey(stem)
				if key ~= "" and (not map[key] or (is_svg and not map[key].is_svg)) then
					map[key] = { path = custom_dir .. "/" .. filename, is_svg = is_svg }
				end
			end
		end
		self._custom_folder_index = { dir = custom_dir, map = map }
	end
	local hit = self._custom_folder_index.map[normalizeIconMatchKey(basename)]
	return hit and hit.path or nil
end

function FloatingDictionary:getPluginIconFile(action_id)
	local icon_set = self:getIconSet()
	self.plugin_icon_cache = self.plugin_icon_cache or {}
	local cache_key = icon_set .. ":" .. tostring(action_id)
	if self.plugin_icon_cache[cache_key] ~= nil then
		return self.plugin_icon_cache[cache_key] or nil
	end

	if icon_set == C.ICON_SET_CUSTOM then
		local custom_match = self:getCustomFolderIconFile(action_id)
		if custom_match then
			self.plugin_icon_cache[cache_key] = custom_match
			return custom_match
		end
	end

	local basename = self:getDefaultBundleIconBasename(action_id)
	local default_dir = self:getDefaultCustomIconsDir()
	if not basename or not default_dir then
		self.plugin_icon_cache[cache_key] = false
		return nil
	end

	local candidates = icon_set == C.ICON_SET_DUOTONE
		and { basename .. " (Duotone).svg", basename .. ".svg" }
		or { basename .. ".svg" }
	for _, filename in ipairs(candidates) do
		local path = default_dir .. "/" .. filename
		if U.fileExists(path) then
			self.plugin_icon_cache[cache_key] = path
			return path
		end
	end

	self.plugin_icon_cache[cache_key] = false
	return nil
end

-- Icon (or text-fallback) spec for a single footer button. Priority order:
-- 1. Global "text" mode: always return the text label (saved custom icons
--    stay intact so switching back to "icons" or "mixed" restores them).
-- 2. Explicit per-button text override (DEFAULT_ICON_NONE_SENTINEL).
-- 3. User-chosen custom SVG/PNG icon, if set and the file still exists.
-- 4. In "mixed" mode with base "text": un-overridden buttons stay text.
-- 5. Default bundled SVG icon from floatingdictionary-images/ for the active
--    icon set (Editorial Line or Bold Duotone).
-- 6. Text label -- custom text if set, otherwise the single-letter initial.
function FloatingDictionary:getActionIconSpec(action_id)
	local action = self:getActionById(action_id)
	if not action then
		return { icon = C.ICON_SEARCH }
	end

	local display = self:getButtonDisplay()
	if display == C.BUTTON_DISPLAY_TEXT then
		return { text = self:getActionButtonLabel(action) }
	end

	if self:isActionIconForcedText(action_id) then
		return { text = self:getActionButtonLabel(action) }
	end

	local custom_icon = self:getActionCustomIcon(action_id)
	if custom_icon then
		local icon_set = self:getIconSet()
		if icon_set == C.ICON_SET_LINE or icon_set == C.ICON_SET_DUOTONE then
			custom_icon = adaptBundledIconToSet(custom_icon, icon_set, self:getDefaultCustomIconsDir())
		end
		return { icon_file = custom_icon }
	end

	if self:isActionIconForcedBundle(action_id) then
		local plugin_icon = self:getPluginIconFile(action_id)
		if plugin_icon then
			return { icon_file = plugin_icon }
		end
		return { text = self:getActionButtonLabel(action) }
	end

	if display == C.BUTTON_DISPLAY_MIXED and self:getButtonDisplayBase() == C.BUTTON_DISPLAY_TEXT then
		return { text = self:getActionButtonLabel(action) }
	end

	local plugin_icon = self:getPluginIconFile(action_id)
	if plugin_icon then
		return { icon_file = plugin_icon }
	end

	return { text = self:getActionButtonLabel(action) }
end

-- Icon spec for a pinned Close button (ignores global Text display mode and
-- forced-text override so the corner "×" always stays an icon). Second return
-- value is true only when a user-chosen custom icon is active (so >=85% auto
-- Close can fall back to ACTION_CLOSE's custom icon before bundled Close.svg).
function FloatingDictionary:getActionPinnedIconSpec(action_id)
	local custom_icon = self:getActionCustomIcon(action_id)
	if custom_icon then
		local icon_set = self:getIconSet()
		if icon_set == C.ICON_SET_LINE or icon_set == C.ICON_SET_DUOTONE then
			custom_icon = adaptBundledIconToSet(custom_icon, icon_set, self:getDefaultCustomIconsDir())
		end
		return { icon_file = custom_icon }, true
	end
	local plugin_icon = self:getPluginIconFile(action_id)
	return plugin_icon and { icon_file = plugin_icon } or nil, false
end

local function isActionShownInBar(self, action)
	if not action then
		return false
	end
	if action.kind == "external_button" then
		return self:isShowExternalButtonsEnabled() and self:isActionVisible(action.id)
	end
	return self:isActionVisible(action.id)
end

-- Shifts action_id among currently-shown buttons in the persisted order so
-- Hidden items stay untouched at their existing slots.
function FloatingDictionary:isPinCloseRightEnabled()
	return G_reader_settings:readSetting(C.SETTING_PIN_CLOSE_RIGHT) ~= false
end

function FloatingDictionary:setPinCloseRightEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_PIN_CLOSE_RIGHT, enabled and true or false)
end

local function isPinnedCloseAction(self, action)
	return action ~= nil and action.id == C.ACTION_CLOSE_POPUP and self:isPinCloseRightEnabled()
end

local function getReorderableVisibleActions(self)
	local out = {}
	for _, action in ipairs(self:getVisibleActions()) do
		if not isPinnedCloseAction(self, action) then
			table.insert(out, action)
		end
	end
	return out
end

local function moveVisibleActionTo(self, action_id, target_idx)
	local order = self:getActionOrderSetting(true)
	local visible_positions = {}
	local cur_idx
	for pos, id in ipairs(order) do
		local action = self:getActionById(id)
		if isActionShownInBar(self, action) and not isPinnedCloseAction(self, action) then
			table.insert(visible_positions, pos)
			if id == action_id then
				cur_idx = #visible_positions
			end
		end
	end
	if not cur_idx or not target_idx or target_idx < 1 or target_idx > #visible_positions or target_idx == cur_idx then
		return
	end
	local moved_id = order[visible_positions[cur_idx]]
	if target_idx < cur_idx then
		for i = cur_idx, target_idx + 1, -1 do
			order[visible_positions[i]] = order[visible_positions[i - 1]]
		end
	else
		for i = cur_idx, target_idx - 1 do
			order[visible_positions[i]] = order[visible_positions[i + 1]]
		end
	end
	order[visible_positions[target_idx]] = moved_id
	self:setActionOrderSetting(order)
end

-- Swaps action_id with its nearest currently-shown neighbor in the persisted
-- order so Move up / Move down always shifts its visible card position by 1.
local function moveVisibleAction(self, action_id, direction)
	local visible = getReorderableVisibleActions(self)
	for idx, action in ipairs(visible) do
		if action.id == action_id then
			moveVisibleActionTo(self, action_id, idx + direction)
			return
		end
	end
end

local function refreshMenuInStack(touchmenu_instance, rebuild_fn, title_fallback, offset_from_top)
	if not touchmenu_instance then
		return
	end
	local stack = touchmenu_instance.item_table_stack
	local idx = type(stack) == "table" and (#stack - (offset_from_top or 0)) or 0
	if idx >= 1 then
		local parent = stack[idx]
		local updated = rebuild_fn()
		updated.title = parent and parent.title or title_fallback
		stack[idx] = updated
	end
end

local function formatButtonBadge(self, action)
	local spec = self:getActionIconSpec(action.id)
	if spec and spec.icon_file then
		return _("[Ico]")
	end
	return T(_("[Txt: %1]"), self:getActionButtonLabel(action))
end

local function formatIconStatusLabel(self, action_id, override_spec)
	local spec = override_spec or self:getActionIconSpec(action_id)
	if not (spec and spec.icon_file) then
		return _("none")
	end
	local custom = self:getActionCustomIcon(action_id)
	if custom then
		return T(_("%1 (custom)"), custom:match("([^/]+)$") or custom)
	end
	local bundled = (override_spec and override_spec.icon_file) or self:getPluginIconFile(action_id)
	if bundled then
		return T(_("default (%1)"), bundled:match("([^/]+)$") or bundled)
	end
	return _("none")
end

local function formatIconSetLabel(icon_set)
	if icon_set == C.ICON_SET_DUOTONE then
		return _("Bold Duotone")
	elseif icon_set == C.ICON_SET_CUSTOM then
		return _("Custom folder")
	end
	return _("Editorial Line")
end

local function formatDisplaySummary(self)
	local display = self:getButtonDisplay()
	if display == C.BUTTON_DISPLAY_TEXT then
		return _("Text")
	elseif display == C.BUTTON_DISPLAY_MIXED then
		return _("Mixed")
	end
	return _("Icons")
end

local function toggleActionUseIcon(self, action_id, open_icon_picker_fn)
	local spec = self:getActionIconSpec(action_id)
	if spec and spec.icon_file then
		self:setActionCustomIcon(action_id, C.DEFAULT_ICON_NONE_SENTINEL)
		return true
	end
	local existing = self:getActionCustomIcon(action_id)
	local bundled = self:getPluginIconFile(action_id)
	if not existing and not bundled then
		if open_icon_picker_fn then
			open_icon_picker_fn()
		end
		return false
	end
	local display = self:getButtonDisplay()
	if display == C.BUTTON_DISPLAY_TEXT and existing then
		G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY_BASE, C.BUTTON_DISPLAY_TEXT)
		G_reader_settings:saveSetting(C.SETTING_BUTTON_DISPLAY, C.BUTTON_DISPLAY_MIXED)
		self.plugin_icon_cache = {}
	elseif (display == C.BUTTON_DISPLAY_TEXT
		or (display == C.BUTTON_DISPLAY_MIXED and self:getButtonDisplayBase() == C.BUTTON_DISPLAY_TEXT))
		and not existing then
		self:setActionCustomIcon(action_id, C.DEFAULT_ICON_USE_BUNDLE_SENTINEL)
	else
		self:setActionCustomIcon(action_id, nil)
	end
	return true
end

local function pickCustomIconsFolder(self, activate_custom, on_done)
	self:showCustomIconsFolderChooser(
		self:getCustomIconsDir(),
		function(chosen_path)
			local mode = chosen_path and lfs.attributes(chosen_path, "mode") or nil
			local target = chosen_path
			if mode == "file" then
				target = chosen_path:match("^(.*)/[^/]+$")
			end
			local default_dir = self:getDefaultCustomIconsDir()
			local resolved_target = resolveRealDir(target)
			if default_dir and resolved_target and resolved_target == default_dir then
				local ok_im, InfoMessage = pcall(require, "ui/widget/infomessage")
				if ok_im and InfoMessage then
					UIManager:show(InfoMessage:new({
						text = _("Use Editorial Line or Bold Duotone for built-in icons."),
					}))
				end
				if on_done then
					on_done(false)
				end
				return
			end
			self:setCustomIconsDirOverride(target)
			if activate_custom and self:getCustomIconsDirOverride() then
				self:setIconSet(C.ICON_SET_CUSTOM)
			end
			if on_done then
				on_done(true)
			end
		end,
		function()
			if on_done then
				on_done(false)
			end
		end
	)
end

-- Helper submenu for one button (used by both genVisibleActionsMenu and
-- genOtherPluginsMenu): Shown toggle, Icon picker, optional Reset icon to
-- default, Text label editor, and Move up / Move down (shown only when the
-- button is currently In bar).
function FloatingDictionary:genSingleButtonSubmenu(action_id, rebuild_parent_fn, parent_title)
	local action = self:getActionById(action_id)

	local function refreshParentAndSelf(touchmenu_instance)
		if not touchmenu_instance then
			return
		end
		refreshMenuInStack(touchmenu_instance, rebuild_parent_fn, parent_title)
		touchmenu_instance.item_table = self:genSingleButtonSubmenu(action_id, rebuild_parent_fn, parent_title)
		touchmenu_instance:updateItems()
	end

	local function findShownPos()
		local visible = self:getVisibleActions()
		for i, a in ipairs(visible) do
			if a.id == action_id then
				return i, #visible
			end
		end
		return nil, #visible
	end

	local in_bar = isActionShownInBar(self, action)

	local function openIconPicker(touchmenu_instance)
		self:showActionCustomIconPicker(action_id, touchmenu_instance, function(owner)
			refreshMenuInStack(touchmenu_instance, rebuild_parent_fn, parent_title)
			return owner:genSingleButtonSubmenu(action_id, rebuild_parent_fn, parent_title)
		end)
	end

	local items = {
		{
			text = _("Shown"),
			checked_func = function()
				return self:isActionVisible(action_id)
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:setActionVisible(action_id, not self:isActionVisible(action_id))
				refreshParentAndSelf(touchmenu_instance)
			end,
		},
		{
			text = _("Use icon"),
			checked_func = function()
				local spec = self:getActionIconSpec(action_id)
				return spec ~= nil and spec.icon_file ~= nil
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				if toggleActionUseIcon(self, action_id, function() openIconPicker(touchmenu_instance) end) then
					refreshParentAndSelf(touchmenu_instance)
				end
			end,
		},
		{
			text_func = function()
				local status = formatIconStatusLabel(self, action_id)
				if self:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT then
					return T(_("Icon: %1 (switches to Mixed)"), status)
				end
				return T(_("Icon: %1"), status)
			end,
			keep_menu_open = true,
			callback = openIconPicker,
		},
	}

	local active_spec = self:getActionIconSpec(action_id)
	if active_spec and active_spec.icon_file and self:getActionCustomIcon(action_id) ~= nil then
		table.insert(items, {
			text = self:getIconSet() == C.ICON_SET_CUSTOM
				and _("Use set default") or _("Reset icon to default"),
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self:setActionCustomIcon(action_id, nil)
				refreshParentAndSelf(touchmenu_instance)
			end,
		})
	end

	table.insert(items, {
		text_func = function()
			local custom = self:getActionCustomLabel(action_id)
			local current = custom or (action and U.getButtonInitial(action.short_label or action.label)) or "?"
			local spec = self:getActionIconSpec(action_id)
			if spec and spec.icon_file then
				return T(_("Text label (fallback): %1"), current)
			end
			return T(_("Text label: %1"), current)
		end,
		keep_menu_open = true,
		separator = in_bar,
		callback = function(touchmenu_instance)
			self:showActionCustomLabelDialog(action_id, touchmenu_instance, function(owner)
				refreshMenuInStack(touchmenu_instance, rebuild_parent_fn, parent_title)
				return owner:genSingleButtonSubmenu(action_id, rebuild_parent_fn, parent_title)
			end)
		end,
	})

	if in_bar then
		table.insert(items, {
			text_func = function()
				local pos, total = findShownPos()
				if pos then
					return T(_("Move up (%1 of %2)"), pos, total)
				end
				return _("Move up")
			end,
			enabled_func = function()
				local pos = findShownPos()
				return pos ~= nil and pos > 1
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				moveVisibleAction(self, action_id, -1)
				refreshParentAndSelf(touchmenu_instance)
			end,
		})
		table.insert(items, {
			text_func = function()
				local pos, total = findShownPos()
				if pos then
					return T(_("Move down (%1 of %2)"), pos, total)
				end
				return _("Move down")
			end,
			enabled_func = function()
				local pos, total = findShownPos()
				return pos ~= nil and pos < total
			end,
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				moveVisibleAction(self, action_id, 1)
				refreshParentAndSelf(touchmenu_instance)
			end,
		})
		local visible_total = #self:getVisibleActions()
		if visible_total > 2 then
			local function buildPositionSubmenu()
				local visible = self:getVisibleActions()
				local pos_items = {}
				for slot_idx, slot_action in ipairs(visible) do
					local slot_id = slot_action.id
					local is_current = (slot_id == action_id)
					table.insert(pos_items, {
						text_func = function()
							local name = formatActionDisplayName(slot_action)
							if is_current then
								return T(_("%1. %2 (current)"), slot_idx, name)
							end
							return T("%1. %2", slot_idx, name)
						end,
						radio = true,
						checked_func = function()
							local cur_pos = findShownPos()
							return cur_pos == slot_idx
						end,
						keep_menu_open = true,
						callback = function(touchmenu_instance)
							moveVisibleActionTo(self, action_id, slot_idx)
							if touchmenu_instance then
								refreshMenuInStack(touchmenu_instance, rebuild_parent_fn, parent_title, 1)
								refreshMenuInStack(touchmenu_instance, function()
									return self:genSingleButtonSubmenu(action_id, rebuild_parent_fn, parent_title)
								end, action and action.label or "", 0)
								touchmenu_instance.item_table = buildPositionSubmenu()
								touchmenu_instance:updateItems()
							end
						end,
					})
				end
				return pos_items
			end
			table.insert(items, {
				text = _("Move to position..."),
				sub_item_table_func = buildPositionSubmenu,
			})
		end
	end

	return items
end

-- Two-level unified list of all popup card buttons split into two sections:
--   1. In bar (numbered 1..N in the exact real card order)
--   2. Hidden (unnumbered), preceded by the contextual external plugins switch.
function FloatingDictionary:genVisibleActionsMenu()
	local ordered = self:getOrderedActions()
	if #ordered == 0 then
		return {
			{
				text = _("No buttons available."),
				enabled = false,
			},
		}
	end

	local function rebuildList()
		return self:genVisibleActionsMenu()
	end

	local shown_list = {}
	local hidden_list = {}
	for _, action in ipairs(ordered) do
		if isActionShownInBar(self, action) then
			table.insert(shown_list, action)
		else
			table.insert(hidden_list, action)
		end
	end

	local items = {
		{
			text = _("Show buttons from other plugins"),
			checked_func = function()
				return self:isShowExternalButtonsEnabled()
			end,
			keep_menu_open = true,
			separator = true,
			callback = function(touchmenu_instance)
				self:setShowExternalButtonsEnabled(not self:isShowExternalButtonsEnabled())
				if touchmenu_instance then
					touchmenu_instance.item_table = self:genVisibleActionsMenu()
					touchmenu_instance:updateItems()
				end
			end,
		},
	}

	for pos, action in ipairs(shown_list) do
		local action_id = action.id
		table.insert(items, {
			text_func = function()
				return T("%1. %2 %3", pos, formatButtonBadge(self, action), formatActionDisplayName(action))
			end,
			sub_item_table_func = function()
				return self:genSingleButtonSubmenu(action_id, rebuildList, _("Dictionary bar buttons"))
			end,
		})
	end

	if #hidden_list > 0 then
		if #shown_list > 0 then
			items[#items].separator = true
		end
		table.insert(items, {
			text = _("Hidden"),
			enabled = false,
		})
		for __, action in ipairs(hidden_list) do
			local action_id = action.id
			table.insert(items, {
				text_func = function()
					local suffix = ""
					if action.kind == "external_button" and not self:isShowExternalButtonsEnabled() then
						suffix = " " .. _("(plugins off)")
					end
					return T("%1 %2%3", formatButtonBadge(self, action), formatActionDisplayName(action), suffix)
				end,
				sub_item_table_func = function()
					return self:genSingleButtonSubmenu(action_id, rebuildList, _("Dictionary bar buttons"))
				end,
			})
		end
	end

	return items
end

-- Unified "Buttons & Icons" top-level menu:
--   - Button display: Icons | Text | Mixed
--   - Icon set: Editorial Line | Bold Duotone | Custom folder (+ path picker)
--   - Dictionary bar buttons (external switch + 1..N + Hidden)
function FloatingDictionary:genButtonsAndIconsMenu()
	local function rebuildSelf()
		return self:genButtonsAndIconsMenu()
	end

	local function pickCustomFolder(touchmenu_instance, activate_custom)
		pickCustomIconsFolder(self, activate_custom, function(applied)
			refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
			if applied and touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
		end)
	end

	local items = {
		{
			text_func = function()
				return T(_("Button display: %1"), formatDisplaySummary(self))
			end,
			sub_item_table = {
				{
					text = _("Icons"),
					radio = true,
					checked_func = function()
						return self:getButtonDisplay() == C.BUTTON_DISPLAY_ICONS
					end,
					callback = function(touchmenu_instance)
						self:setButtonDisplay(C.BUTTON_DISPLAY_ICONS)
						refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
					end,
				},
				{
					text = _("Text"),
					radio = true,
					checked_func = function()
						return self:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT
					end,
					callback = function(touchmenu_instance)
						self:setButtonDisplay(C.BUTTON_DISPLAY_TEXT)
						refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
					end,
				},
				{
					text = _("Mixed"),
					help_text = _("Set individual buttons to icon or text inside Dictionary bar buttons."),
					radio = true,
					checked_func = function()
						return self:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED
					end,
					callback = function(touchmenu_instance)
						self:setButtonDisplay(C.BUTTON_DISPLAY_MIXED)
						refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
					end,
				},
			},
		},
		{
			text_func = function()
				return T(_("Icon set: %1"), formatIconSetLabel(self:getIconSet()))
			end,
			enabled_func = function()
				return self:getButtonDisplay() ~= C.BUTTON_DISPLAY_TEXT
			end,
			separator = true,
			sub_item_table = {
				{
					text = _("Editorial Line"),
					radio = true,
					checked_func = function()
						return self:getIconSet() == C.ICON_SET_LINE
					end,
					callback = function(touchmenu_instance)
						self:setIconSet(C.ICON_SET_LINE)
						refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
					end,
				},
				{
					text = _("Bold Duotone"),
					radio = true,
					checked_func = function()
						return self:getIconSet() == C.ICON_SET_DUOTONE
					end,
					callback = function(touchmenu_instance)
						self:setIconSet(C.ICON_SET_DUOTONE)
						refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
					end,
				},
				{
					text = _("Custom folder"),
					radio = true,
					separator = true,
					checked_func = function()
						return self:getIconSet() == C.ICON_SET_CUSTOM
					end,
					callback = function(touchmenu_instance)
						if not self:getCustomIconsDirOverride() then
							pickCustomFolder(touchmenu_instance, true)
						else
							self:setIconSet(C.ICON_SET_CUSTOM)
							refreshMenuInStack(touchmenu_instance, rebuildSelf, _("Buttons & Icons"))
						end
					end,
				},
				{
					text_func = function()
						local override = self:getCustomIconsDirOverride()
						if not override then
							return T(_("Custom folder path: %1"), _("not set"))
						end
						return T(_("Custom folder path: %1"), formatFolderLabel(override, self:getDefaultCustomIconsDir()))
					end,
					enabled_func = function()
						return self:getIconSet() == C.ICON_SET_CUSTOM
					end,
					keep_menu_open = true,
					callback = function(touchmenu_instance)
						pickCustomFolder(touchmenu_instance, false)
					end,
				},
			},
		},
		{
			text = _("Dictionary bar buttons"),
			keep_menu_open = true,
			callback = function(touchmenu_instance)
				self._ext_actions = nil
				self:showButtonBarEditor(touchmenu_instance)
			end,
		},
	}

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
		input_hint = opts.input_hint or action.footer_label or U.getButtonInitial(action.short_label or action.label),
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
	local active_dir = self:getLastBrowsedIconsDir() or self:getCustomIconsDir()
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
						self:setLastBrowsedIconsDir(parent_dir)
					end
					selectAndClose(chosen_path)
					return
				end
				local normalized = normalizeDirPath(chosen_path)
				if normalized then
					self:setLastBrowsedIconsDir(normalized)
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
					self:setLastBrowsedIconsDir(nil)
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
			and (self:isActionIconForcedText(action_id)
				or self:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT
				or (self:getButtonDisplay() == C.BUTTON_DISPLAY_MIXED and self:getButtonDisplayBase() == C.BUTTON_DISPLAY_TEXT)
				or not self:getPluginIconFile(action_id))
		local on_select_none = function()
			if self:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT then
				selectAndClose(nil)
			elseif self:getDefaultBundleIconBasename(action_id) then
				selectAndClose(C.DEFAULT_ICON_NONE_SENTINEL)
			else
				selectAndClose(nil)
			end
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

-- Context-aware bar button helpers (Translate & Wikipedia inherit from
-- Dictionary; Wikipedia full-screen inherits from Wikipedia, each with an
-- optional per-context override).
local function getContextSpec(context_id)
	if context_id == "translate" then
		return {
			inherit_key = C.SETTING_TRANSLATE_INHERIT_BUTTONS,
			order_key = C.SETTING_TRANSLATE_BUTTONS_ORDER,
			visible_key = C.SETTING_TRANSLATE_VISIBLE_BUTTONS,
			allowed_ids = C.TRANSLATE_ALLOWED_ACTIONS,
		}
	elseif context_id == "wikipedia" then
		return {
			inherit_key = C.SETTING_WIKIPEDIA_INHERIT_BUTTONS,
			order_key = C.SETTING_WIKIPEDIA_BUTTONS_ORDER,
			visible_key = C.SETTING_WIKIPEDIA_VISIBLE_BUTTONS,
			allowed_ids = C.WIKIPEDIA_ALLOWED_ACTIONS,
		}
	elseif context_id == "wikipedia_fullpage" then
		return {
			parent_context = "wikipedia",
			inherit_key = C.SETTING_WIKIPEDIA_FULLPAGE_INHERIT_BUTTONS,
			order_key = C.SETTING_WIKIPEDIA_FULLPAGE_BUTTONS_ORDER,
			visible_key = C.SETTING_WIKIPEDIA_FULLPAGE_VISIBLE_BUTTONS,
			allowed_ids = C.WIKIPEDIA_FULLPAGE_ALLOWED_ACTIONS,
		}
	end
	return nil
end

local function isExternalActionId(action_id)
	return type(action_id) == "string" and action_id:sub(1, 4) == "ext:"
end

local function isExternalAction(action)
	return action ~= nil and (action.kind == "external_button" or isExternalActionId(action.id))
end

local function isContextAllowed(spec, action_id)
	if not spec then
		return false
	end
	return spec.allowed_ids[action_id] == true or isExternalActionId(action_id)
end

local function isContextOwnedButton(action, context_id)
	return action ~= nil and action.kind == "context_button" and action.card_context == context_id
end

function FloatingDictionary:isContextInheritEnabled(context_id)
	local spec = getContextSpec(context_id)
	if not spec then
		return false
	end
	return G_reader_settings:readSetting(spec.inherit_key) ~= false
end

function FloatingDictionary:isContextActionVisible(context_id, action_id)
	local spec = getContextSpec(context_id)
	if not spec then
		return self:isActionVisible(action_id)
	end
	if not isContextAllowed(spec, action_id) then
		return false
	end
	if spec.parent_context then
		local action = self:getActionById(action_id)
		if self:isContextInheritEnabled(context_id) then
			if isContextOwnedButton(action, context_id) then
				return self:isActionVisible(action_id)
			end
			return self:isContextActionVisible(spec.parent_context, action_id)
		end
		local saved = G_reader_settings:readSetting(spec.visible_key)
		if type(saved) == "table" and saved[action_id] ~= nil then
			return saved[action_id] and true or false
		end
		if isContextOwnedButton(action, context_id) then
			return self:isActionVisible(action_id)
		end
		return self:isContextActionVisible(spec.parent_context, action_id)
	end
	if self:isContextInheritEnabled(context_id) then
		if action_id == C.ACTION_WIKI_FULL then
			local saved = self:getVisibleActionsSetting()
			if saved[action_id] ~= nil then
				return saved[action_id] and true or false
			end
			return G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON) ~= false
		end
		if action_id == C.ACTION_SEARCH_DICT then
			return true
		end
		return self:isActionVisible(action_id)
	end
	local saved = G_reader_settings:readSetting(spec.visible_key)
	if type(saved) == "table" and saved[action_id] ~= nil then
		return saved[action_id] and true or false
	end
	if action_id == C.ACTION_WIKI_FULL then
		return G_reader_settings:readSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON) ~= false
	end
	if action_id == C.ACTION_SEARCH_DICT then
		return true
	end
	return self:isActionVisible(action_id)
end

function FloatingDictionary:getContextOrderedActions(context_id)
	local spec = getContextSpec(context_id)
	if not spec then
		local out = {}
		for _i, action in ipairs(self:getOrderedActions()) do
			if action.kind ~= "context_button" then
				table.insert(out, action)
			end
		end
		return out
	end
	local inherited_order = {}
	if spec.parent_context then
		local seen_parent = {}
		for _i, action in ipairs(self:getContextOrderedActions(spec.parent_context)) do
			if isContextAllowed(spec, action.id) then
				seen_parent[action.id] = true
				table.insert(inherited_order, action.id)
			end
		end
		for _i, action in ipairs(self:getOrderedActions()) do
			if isContextAllowed(spec, action.id) and not seen_parent[action.id] then
				seen_parent[action.id] = true
				table.insert(inherited_order, action.id)
			end
		end
	else
		for _i, action in ipairs(self:getOrderedActions()) do
			if isContextAllowed(spec, action.id) then
				table.insert(inherited_order, action.id)
			end
		end
	end
	local order
	if self:isContextInheritEnabled(context_id) then
		order = inherited_order
	else
		local saved = G_reader_settings:readSetting(spec.order_key)
		if type(saved) ~= "table" then
			saved = {}
		end
		local seen = {}
		order = {}
		for _i, id in ipairs(saved) do
			if isContextAllowed(spec, id) and not seen[id] then
				seen[id] = true
				table.insert(order, id)
			end
		end
		for _i, id in ipairs(inherited_order) do
			if not seen[id] then
				seen[id] = true
				table.insert(order, id)
			end
		end
	end
	local out = {}
	for _i, id in ipairs(order) do
		local action = self:getActionById(id)
		if action then
			table.insert(out, action)
		end
	end
	return out
end

function FloatingDictionary:getContextVisibleActions(context_id)
	local spec = getContextSpec(context_id)
	if not spec then
		local out = {}
		for _i, action in ipairs(self:getVisibleActions()) do
			if action.kind ~= "context_button" then
				table.insert(out, action)
			end
		end
		return out
	end
	local ext_enabled = self:isShowExternalButtonsEnabled()
	local out = {}
	for _i, action in ipairs(self:getContextOrderedActions(context_id)) do
		local allowed_ext = (not isExternalAction(action)) or ext_enabled
		if allowed_ext and self:isContextActionVisible(context_id, action.id) then
			table.insert(out, action)
		end
	end
	return out
end

function FloatingDictionary:setContextInheritEnabled(context_id, enabled)
	local spec = getContextSpec(context_id)
	if not spec then
		return
	end
	local flag = enabled and true or false
	local was_inheriting = self:isContextInheritEnabled(context_id)
	if not flag and was_inheriting then
		-- Snapshot current effective order + visibility so switching to override
		-- never reshuffles or drops buttons unexpectedly.
		local snap_order = {}
		local snap_vis = {}
		for _i, action in ipairs(self:getContextOrderedActions(context_id)) do
			table.insert(snap_order, action.id)
			snap_vis[action.id] = self:isContextActionVisible(context_id, action.id)
		end
		G_reader_settings:saveSetting(spec.order_key, snap_order)
		G_reader_settings:saveSetting(spec.visible_key, snap_vis)
	end
	G_reader_settings:saveSetting(spec.inherit_key, flag)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

function FloatingDictionary:setContextActionVisible(context_id, action_id, visible)
	local spec = getContextSpec(context_id)
	if not spec then
		return self:setActionVisible(action_id, visible)
	end
	local flag = visible and true or false
	local action = self:getActionById(action_id)
	if self:isContextInheritEnabled(context_id) then
		if action and action.kind == "context_button" then
			self:setActionVisible(action_id, flag)
			if G_reader_settings.flush then
				G_reader_settings:flush()
			end
		end
		return
	end
	local saved = G_reader_settings:readSetting(spec.visible_key)
	if type(saved) ~= "table" then
		saved = {}
	end
	saved[action_id] = flag
	G_reader_settings:saveSetting(spec.visible_key, saved)
	if context_id == "wikipedia" and action_id == C.ACTION_WIKI_FULL then
		G_reader_settings:saveSetting(C.SETTING_WIKIPEDIA_SHOW_FULL_BUTTON, flag)
		local global_vis = self:getVisibleActionsSetting()
		global_vis[C.ACTION_WIKI_FULL] = flag
		G_reader_settings:saveSetting(C.SETTING_VISIBLE_ACTIONS, global_vis)
	elseif context_id == "wikipedia_fullpage" and action_id == C.ACTION_WIKI_EPUB then
		local global_vis = self:getVisibleActionsSetting()
		global_vis[C.ACTION_WIKI_EPUB] = flag
		G_reader_settings:saveSetting(C.SETTING_VISIBLE_ACTIONS, global_vis)
	end
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

local function isActionShownInContextBar(self, context_id, action)
	if not action then
		return false
	end
	if getContextSpec(context_id) then
		if isExternalAction(action) and not self:isShowExternalButtonsEnabled() then
			return false
		end
		return self:isContextActionVisible(context_id, action.id)
	end
	return isActionShownInBar(self, action)
end

local function getReorderableContextVisibleActions(self, context_id)
	if not getContextSpec(context_id) then
		local out = {}
		for _i, action in ipairs(self:getContextVisibleActions("dictionary")) do
			if not isPinnedCloseAction(self, action) then
				table.insert(out, action)
			end
		end
		return out
	end
	local out = {}
	for _i, action in ipairs(self:getContextVisibleActions(context_id)) do
		if not isPinnedCloseAction(self, action) then
			table.insert(out, action)
		end
	end
	return out
end

local function moveContextVisibleActionTo(self, context_id, action_id, target_idx)
	local spec = getContextSpec(context_id)
	if not spec then
		return moveVisibleActionTo(self, action_id, target_idx)
	end
	if self:isContextInheritEnabled(context_id) then
		return
	end
	local order = {}
	for _i, action in ipairs(self:getContextOrderedActions(context_id)) do
		table.insert(order, action.id)
	end
	local visible_positions = {}
	local cur_idx
	for pos, id in ipairs(order) do
		local action = self:getActionById(id)
		if action and self:isContextActionVisible(context_id, id) and not isPinnedCloseAction(self, action) then
			table.insert(visible_positions, pos)
			if id == action_id then
				cur_idx = #visible_positions
			end
		end
	end
	if not cur_idx or not target_idx or target_idx < 1 or target_idx > #visible_positions or target_idx == cur_idx then
		return
	end
	local moved_id = order[visible_positions[cur_idx]]
	if target_idx < cur_idx then
		for i = cur_idx, target_idx + 1, -1 do
			order[visible_positions[i]] = order[visible_positions[i - 1]]
		end
	else
		for i = cur_idx, target_idx - 1 do
			order[visible_positions[i]] = order[visible_positions[i + 1]]
		end
	end
	order[visible_positions[target_idx]] = moved_id
	G_reader_settings:saveSetting(spec.order_key, order)
	if G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

local function moveContextVisibleAction(self, context_id, action_id, direction)
	if not getContextSpec(context_id) then
		return moveVisibleAction(self, action_id, direction)
	end
	if self:isContextInheritEnabled(context_id) then
		return
	end
	local visible = getReorderableContextVisibleActions(self, context_id)
	local cur_idx
	for i, a in ipairs(visible) do
		if a.id == action_id then
			cur_idx = i
			break
		end
	end
	if not cur_idx then
		return
	end
	moveContextVisibleActionTo(self, context_id, action_id, cur_idx + direction)
end

-- Compact per-button inspector opened when tapping a button row or preview
-- slot inside ButtonBarEditor. Reuses showActionCustomIconPicker,
-- showActionCustomLabelDialog, and SpinWidget for Move to position...
function FloatingDictionary:openButtonInspector(action_id, editor)
	local action = self:getActionById(action_id)
	if not action then
		return nil
	end
	local ok_bd, ButtonDialog = pcall(require, "ui/widget/buttondialog")
	if not ok_bd or not ButtonDialog then
		return nil
	end

	local refresh_shim = {
		updateItems = function()
			if editor and not editor._closed then
				editor:rebuild()
			end
		end,
	}
	local noop_menu = function() return {} end

	local dlg
	local function closeDlg()
		if dlg then
			UIManager:close(dlg)
			dlg = nil
		end
	end

	local function openIconPicker()
		closeDlg()
		self:showActionCustomIconPicker(action_id, refresh_shim, noop_menu)
	end

	local bar_ctx = (editor and editor.bar_context) or "dictionary"
	local ctx_spec = getContextSpec(bar_ctx)
	local is_inherited_locked = ctx_spec ~= nil
		and self:isContextInheritEnabled(bar_ctx)
		and action.kind ~= "context_button"

	local is_vis = self:isContextActionVisible(bar_ctx, action_id)
	local in_bar = isActionShownInContextBar(self, bar_ctx, action)
	local pinned_close = isPinnedCloseAction(self, action)
	local visible = getReorderableContextVisibleActions(self, bar_ctx)
	local cur_pos
	for i, a in ipairs(visible) do
		if a.id == action_id then
			cur_pos = i
			break
		end
	end
	local active_spec = (editor and editor.get_action_icon_spec and editor.get_action_icon_spec(action_id))
		or self:getActionIconSpec(action_id)
	local has_icon = active_spec ~= nil and active_spec.icon_file ~= nil
	local status = formatIconStatusLabel(self, action_id, active_spec)
	local icon_text = self:getButtonDisplay() == C.BUTTON_DISPLAY_TEXT
		and T(_("Icon: %1 (switches to Mixed)"), status)
		or T(_("Icon: %1"), status)
	local label_val = self:getActionButtonLabel(action)
	local label_text = has_icon
		and T(_("Text label (fallback): %1"), label_val)
		or T(_("Text label: %1"), label_val)

	local buttons = {}
	if not is_inherited_locked then
		table.insert(buttons, {
			{
				text = (is_vis and "✓ " or "") .. _("Shown"),
				align = "left",
				callback = function()
					closeDlg()
					self:setContextActionVisible(bar_ctx, action_id, not is_vis)
					if editor and not editor._closed then
						editor:rebuild()
					end
				end,
			},
		})
	end
	table.insert(buttons, {
		{
			text = (has_icon and "✓ " or "") .. _("Use icon"),
			align = "left",
			callback = function()
				closeDlg()
				if toggleActionUseIcon(self, action_id, openIconPicker) and editor and not editor._closed then
					editor:rebuild()
				end
			end,
		},
	})
	table.insert(buttons, {
		{
			text = icon_text,
			align = "left",
			callback = openIconPicker,
		},
	})

	if has_icon and self:getActionCustomIcon(action_id) ~= nil then
		table.insert(buttons, {
			{
				text = self:getIconSet() == C.ICON_SET_CUSTOM
					and _("Use set default") or _("Reset icon to default"),
				align = "left",
				callback = function()
					closeDlg()
					self:setActionCustomIcon(action_id, nil)
					if editor and not editor._closed then
						editor:rebuild()
					end
				end,
			},
		})
	end

	table.insert(buttons, {
		{
			text = label_text,
			align = "left",
			callback = function()
				closeDlg()
				self:showActionCustomLabelDialog(action_id, refresh_shim, noop_menu)
			end,
		},
	})

	if in_bar and not is_inherited_locked and not (ctx_spec and self:isContextInheritEnabled(bar_ctx))
		and not pinned_close and cur_pos and #visible > 2 then
		table.insert(buttons, {
			{
				text = _("Move to position..."),
				align = "left",
				callback = function()
					closeDlg()
					local ok_sw, SpinWidget = pcall(require, "ui/widget/spinwidget")
					if not ok_sw or not SpinWidget then
						return
					end
					UIManager:show(SpinWidget:new({
						title_text = T(_("Move %1 to position"), formatActionDisplayName(action)),
						value = cur_pos,
						value_min = 1,
						value_max = #visible,
						value_step = 1,
						value_hold_step = 2,
						ok_text = _("Set"),
						callback = function(spin)
							moveContextVisibleActionTo(self, bar_ctx, action_id, spin.value)
							if editor and not editor._closed then
								editor:followAction(action_id)
								editor:rebuild()
							end
						end,
					}))
				end,
			},
		})
	end

	table.insert(buttons, {
		{
			text = _("Close"),
			callback = closeDlg,
		},
	})

	dlg = ButtonDialog:new({
		title = formatActionDisplayName(action),
		title_align = "center",
		buttons = buttons,
	})
	UIManager:show(dlg)
	return dlg
end

-- Opens the unified visual ButtonBarEditor modal (used by both Settings ->
-- Buttons & Icons -> Dictionary bar buttons and the card gear button).
function FloatingDictionary:showButtonBarEditor(touchmenu_instance, opts)
	opts = opts or {}
	self._ext_actions = nil
	local ButtonBarEditor = requireLocal("modules/button_bar_editor")

	local editor
	local function activeCtx()
		return (editor and editor.bar_context) or "dictionary"
	end
	editor = ButtonBarEditor:new({
		show_font_tab = opts.show_font_tab == true,
		enable_context_tabs = true,
		is_context_inherit = function(ctx) return self:isContextInheritEnabled(ctx) end,
		set_context_inherit = function(ctx, enabled) self:setContextInheritEnabled(ctx, enabled) end,
		get_button_display = function() return self:getButtonDisplay() end,
		set_button_display = function(mode) self:setButtonDisplay(mode) end,
		get_icon_set = function() return self:getIconSet() end,
		set_icon_set = function(icon_set) self:setIconSet(icon_set) end,
		has_custom_folder = function() return self:getCustomIconsDirOverride() ~= nil end,
		on_pick_custom_folder = function(ed)
			pickCustomIconsFolder(self, true, function()
				if ed and not ed._closed then
					ed:rebuild()
				end
			end)
		end,
		get_ordered_actions = function() return self:getContextOrderedActions(activeCtx()) end,
		get_visible_actions = function() return self:getContextVisibleActions(activeCtx()) end,
		get_action_by_id = function(id) return self:getActionById(id) end,
		is_action_visible = function(id) return self:isContextActionVisible(activeCtx(), id) end,
		is_action_shown_in_bar = function(action) return isActionShownInContextBar(self, activeCtx(), action) end,
		set_action_visible = function(id, visible) self:setContextActionVisible(activeCtx(), id, visible) end,
		get_action_icon_spec = function(id) return self:getActionIconSpec(id) end,
		get_action_default_icon_spec = function(id)
			if type(self.getActionPinnedIconSpec) == "function" then
				local spec = self:getActionPinnedIconSpec(id)
				return spec
			end
			local icon_file = type(self.getPluginIconFile) == "function" and self:getPluginIconFile(id) or nil
			return icon_file and { icon_file = icon_file } or nil
		end,
		get_action_label = function(action) return self:getActionButtonLabel(action) end,
		format_action_name = formatActionDisplayName,
		is_external_enabled = function() return self:isShowExternalButtonsEnabled() end,
		set_external_enabled = function(enabled) self:setShowExternalButtonsEnabled(enabled) end,
		is_pin_close_right = function() return self:isPinCloseRightEnabled() end,
		set_pin_close_right = function(enabled) self:setPinCloseRightEnabled(enabled) end,
		is_kindle_style = function()
			return type(self.getPopupStyle) == "function"
				and self:getPopupStyle() == C.POPUP_STYLE_KINDLE
		end,
		is_kindle_tab_icons_enabled = function()
			return type(self.isKindleTabIconsEnabled) == "function"
				and self:isKindleTabIconsEnabled()
		end,
		set_kindle_tab_icons_enabled = function(enabled)
			if type(self.setKindleTabIconsEnabled) == "function" then
				self:setKindleTabIconsEnabled(enabled)
			end
		end,
		get_kindle_dict_icon_label = function()
			local icon_path = type(self.getActionCustomIcon) == "function"
				and self:getActionCustomIcon(C.ACTION_KINDLE_DICTIONARY)
				or nil
			return icon_path and icon_path:match("([^/]+)$") or _("none")
		end,
		on_pick_kindle_dict_icon = function(ed)
			if type(self.showActionCustomIconPicker) ~= "function" then
				return
			end
			local refresh_shim = {
				updateItems = function()
					if ed and not ed._closed then
						ed:rebuild()
					end
				end,
			}
			self:showActionCustomIconPicker(C.ACTION_KINDLE_DICTIONARY, refresh_shim, function() return {} end)
		end,
		get_action_tab_label = function(action)
			if not action then
				return "?"
			end
			local custom = type(self.getActionCustomLabel) == "function"
				and self:getActionCustomLabel(action.id)
				or nil
			return custom or action.label or action.id
		end,
		move_visible_action = function(id, delta) moveContextVisibleAction(self, activeCtx(), id, delta) end,
		move_visible_action_to = function(id, pos) moveContextVisibleActionTo(self, activeCtx(), id, pos) end,
		on_open_inspector = function(id, ed) self:openButtonInspector(id, ed) end,
		get_font_items = opts.show_font_tab and function() return self:genFontFamilyMenu() end or nil,
		on_font_selected = opts.on_close,
		border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil,
		border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil,
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance.item_table = self:genButtonsAndIconsMenu()
				touchmenu_instance:updateItems()
			end
			if opts.on_close then
				opts.on_close()
			end
		end,
	})
	UIManager:show(editor)
	return editor
end

-- Dedicated visual button-bar editor for full-screen Wikipedia articles.
-- Reuses ButtonBarEditor with wikipedia_fullpage context inheriting from
-- Wikipedia (2-level hierarchy: Dictionary -> Wikipedia -> Full-screen).
function FloatingDictionary:showWikiFullpageButtonBarEditor(touchmenu_instance, opts)
	opts = opts or {}
	self._ext_actions = nil
	local ButtonBarEditor = requireLocal("modules/button_bar_editor")
	local WikiFullpage = requireLocal("modules/wiki_fullpage")
	local ctx = "wikipedia_fullpage"

	local editor
	editor = ButtonBarEditor:new({
		title = _("Full-screen bar buttons"),
		show_font_tab = false,
		enable_context_tabs = false,
		bar_context = ctx,
		inherit_label = _("Inherit from Wikipedia"),
		kindle_active_tab_label = _("Wikipedia"),
		is_context_inherit = function(c) return self:isContextInheritEnabled(c) end,
		set_context_inherit = function(c, enabled) self:setContextInheritEnabled(c, enabled) end,
		get_button_display = function() return self:getButtonDisplay() end,
		set_button_display = function(mode) self:setButtonDisplay(mode) end,
		get_icon_set = function() return self:getIconSet() end,
		set_icon_set = function(icon_set) self:setIconSet(icon_set) end,
		has_custom_folder = function() return self:getCustomIconsDirOverride() ~= nil end,
		on_pick_custom_folder = function(ed)
			pickCustomIconsFolder(self, true, function()
				if ed and not ed._closed then
					ed:rebuild()
				end
			end)
		end,
		get_ordered_actions = function() return self:getContextOrderedActions(ctx) end,
		get_visible_actions = function() return self:getContextVisibleActions(ctx) end,
		get_action_by_id = function(id) return self:getActionById(id) end,
		is_action_visible = function(id) return self:isContextActionVisible(ctx, id) end,
		is_action_shown_in_bar = function(action) return isActionShownInContextBar(self, ctx, action) end,
		set_action_visible = function(id, visible) self:setContextActionVisible(ctx, id, visible) end,
		get_action_icon_spec = function(id)
			local action = self:getActionById(id)
			return WikiFullpage.resolveActionSpec(self, id, action and self:getActionButtonLabel(action))
		end,
		get_action_default_icon_spec = function(id)
			if type(self.getActionPinnedIconSpec) == "function" then
				return self:getActionPinnedIconSpec(id)
			end
			local icon_file = type(self.getPluginIconFile) == "function" and self:getPluginIconFile(id) or nil
			return icon_file and { icon_file = icon_file } or nil
		end,
		get_action_label = function(action) return self:getActionButtonLabel(action) end,
		format_action_name = formatActionDisplayName,
		is_external_enabled = function() return self:isShowExternalButtonsEnabled() end,
		set_external_enabled = function(enabled) self:setShowExternalButtonsEnabled(enabled) end,
		is_kindle_style = function()
			return type(self.getWikipediaFullpageStyle) == "function"
				and self:getWikipediaFullpageStyle() == C.POPUP_STYLE_KINDLE
		end,
		is_kindle_tab_icons_enabled = function()
			return type(self.isKindleTabIconsEnabled) == "function"
				and self:isKindleTabIconsEnabled()
		end,
		set_kindle_tab_icons_enabled = function(enabled)
			if type(self.setKindleTabIconsEnabled) == "function" then
				self:setKindleTabIconsEnabled(enabled)
			end
		end,
		get_action_tab_label = function(action)
			if not action then
				return "?"
			end
			local custom = type(self.getActionCustomLabel) == "function"
				and self:getActionCustomLabel(action.id)
				or nil
			return custom or action.footer_label or action.short_label or action.label or action.id
		end,
		move_visible_action = function(id, delta) moveContextVisibleAction(self, ctx, id, delta) end,
		move_visible_action_to = function(id, pos) moveContextVisibleActionTo(self, ctx, id, pos) end,
		on_open_inspector = function(id, ed) self:openButtonInspector(id, ed) end,
		border_thickness = type(self.getPopupBorderThickness) == "function" and self:getPopupBorderThickness() or nil,
		border_color = type(self.getPopupBorderColor) == "function" and self:getPopupBorderColor() or nil,
		on_close = function()
			if touchmenu_instance and touchmenu_instance.updateItems then
				touchmenu_instance:updateItems()
			end
			if opts.on_close then
				opts.on_close()
			end
		end,
	})
	UIManager:show(editor)
	return editor
end

-- Centered popup opened from the gear button next to the word: reuses the
-- unified ButtonBarEditor with the Font tab enabled.
function FloatingDictionary:showButtonSettingsMenu(on_close)
	return self:showButtonBarEditor(nil, {
		on_close = on_close,
		show_font_tab = true,
	})
end

end

return M
