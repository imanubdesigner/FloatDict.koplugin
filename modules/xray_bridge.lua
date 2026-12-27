-- Optional bridge to xray.koplugin (self.ui.xray).
-- Reuses the active plugin's in-RAM data and spoiler-safe helpers instead of
-- duplicating sidecar cache parsing or temporal gate logic.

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
local T = require("ffi/util").template
local C = requireLocal("modules/constants")
local U = requireLocal("modules/utils")

local XRayBridge = {}

local function getTypeLabel(item_type)
	local norm = tostring(item_type or ""):lower():gsub("%s+", "_")
	if norm == "character" then
		return _("Character")
	elseif norm == "historical" or norm == "historical_figure" or norm == "historicalfigure" then
		return _("Historical figure")
	elseif norm == "location" then
		return _("Location")
	elseif norm == "term" then
		return _("Term")
	end
	return nil
end

local function trimText(v)
	return (U.trim(v))
end

local function isNonEmptyText(v)
	return type(v) == "string" and trimText(v) ~= "" and trimText(v) ~= "---"
end

local function formatTextBlock(text)
	local escaped = U.htmlEscape(trimText(text))
	escaped = escaped:gsub("\r\n", "\n"):gsub("\r", "\n")
	escaped = escaped:gsub("\n\n+", "</p><p>"):gsub("\n", "<br/>")
	return "<p>" .. escaped .. "</p>"
end

function XRayBridge.getActivePlugin(owner)
	local xray = owner and owner.ui and owner.ui.xray
	if type(xray) ~= "table" or xray.destroyed then
		return nil
	end
	if xray.xray_mode_enabled == false then
		return nil
	end
	local lm = xray.lookup_manager
	if type(lm) ~= "table" or type(lm.lookupAll) ~= "function" then
		return nil
	end
	return xray
end

function XRayBridge.isAvailable(owner)
	return XRayBridge.getActivePlugin(owner) ~= nil
end

local function resolveCandidate(xray, cand, fallback_word)
	local item = cand and cand.item
	if type(item) ~= "table" then
		return nil
	end

	local display_name
	if type(xray.getDisplayName) == "function" then
		local ok, name = pcall(xray.getDisplayName, xray, item)
		if ok and isNonEmptyText(name) then
			display_name = trimText(name)
		end
	end
	if not display_name then
		display_name = isNonEmptyText(item.name) and trimText(item.name) or fallback_word
	end

	local role, status, desc
	if type(xray.resolveEntityState) == "function" then
		local ok, r, s, d = pcall(xray.resolveEntityState, xray, item)
		if ok then
			role, status, desc = r, s, d
		end
	end
	if not isNonEmptyText(role) then
		role = item.role or item.category
	end
	if not isNonEmptyText(status) then
		status = item.status
	end
	if not isNonEmptyText(desc) then
		desc = item.description or item.biography or item.definition
	end

	local aliases = {}
	local raw_aliases = item.aliases
	if type(xray.getUnlockedAliases) == "function" then
		local ok, unlocked = pcall(xray.getUnlockedAliases, xray, item)
		if ok then
			raw_aliases = unlocked
		end
	end
	if type(raw_aliases) == "table" then
		for _, alias in ipairs(raw_aliases) do
			if isNonEmptyText(alias) then
				table.insert(aliases, trimText(alias))
			end
		end
	end

	return {
		item = item,
		item_type = cand.item_type,
		score = cand.score,
		display_name = display_name,
		role = isNonEmptyText(role) and trimText(role) or nil,
		status = isNonEmptyText(status) and trimText(status) or nil,
		desc = isNonEmptyText(desc) and trimText(desc) or nil,
		aliases = aliases,
	}
end

local function renderSection(resolved, show_heading)
	local parts = {}
	if show_heading then
		table.insert(parts, "<p><b>" .. U.htmlEscape(resolved.display_name) .. "</b></p>")
	end

	local meta_parts = {}
	local type_label = getTypeLabel(resolved.item_type)
	if type_label then
		table.insert(meta_parts, type_label)
	end
	if resolved.role then
		table.insert(meta_parts, resolved.role)
	end
	if resolved.status then
		table.insert(meta_parts, resolved.status)
	end
	if #meta_parts > 0 then
		table.insert(parts, "<p><i>" .. U.htmlEscape(table.concat(meta_parts, " \xC2\xB7 ")) .. "</i></p>")
	end

	if resolved.desc then
		table.insert(parts, formatTextBlock(resolved.desc))
	end

	if #resolved.aliases > 0 then
		local alias_text = table.concat(resolved.aliases, ", ")
		table.insert(parts, "<p><i>" .. U.htmlEscape(T(_("Aliases: %1"), alias_text)) .. "</i></p>")
	end

	if #parts == 0 then
		return formatTextBlock(resolved.display_name)
	end
	return table.concat(parts, "")
end

-- Queries xray.koplugin for `word` and returns a single combined synthetic
-- dictionary result entry (`_is_xray = true`), or nil if unavailable/no match.
function XRayBridge.lookupEntry(owner, word)
	if type(word) ~= "string" or trimText(word) == "" then
		return nil
	end
	local xray = XRayBridge.getActivePlugin(owner)
	if not xray then
		return nil
	end
	local lm = xray.lookup_manager

	local ok, candidates = pcall(lm.lookupAll, lm, word)
	if not ok or type(candidates) ~= "table" or #candidates == 0 then
		return nil
	end

	local query = word:lower()
	if type(lm.normalize) == "function" then
		local ok_n, norm = pcall(lm.normalize, lm, word)
		if ok_n and type(norm) == "string" and norm ~= "" then
			query = norm
		end
	end

	local has_filter = type(lm.isAutoPopupTargetMatch) == "function"
	local matched = {}
	for _, cand in ipairs(candidates) do
		local keep
		if has_filter then
			local ok_m, res = pcall(lm.isAutoPopupTargetMatch, lm, query, cand)
			keep = ok_m and res and true or false
		else
			keep = (tonumber(cand and cand.score) or 0) >= C.XRAY_MIN_FALLBACK_SCORE
		end
		if keep then
			local resolved = resolveCandidate(xray, cand, word)
			if resolved then
				table.insert(matched, resolved)
				if #matched >= C.XRAY_MAX_RESULTS then
					break
				end
			end
		end
	end

	if #matched == 0 then
		return nil
	end

	local show_headings = #matched > 1
	local sections = {}
	local raw_candidates = {}
	for i, resolved in ipairs(matched) do
		sections[i] = renderSection(resolved, show_headings)
		raw_candidates[i] = {
			item = resolved.item,
			item_type = resolved.item_type,
			score = resolved.score,
		}
	end

	return {
		word = matched[1].display_name,
		dict = "X-Ray",
		definition = table.concat(sections, "<hr/>"),
		no_result = false,
		_is_xray = true,
		_xray_item = matched[1].item,
		_xray_item_type = matched[1].item_type,
		_xray_candidates = raw_candidates,
	}
end

-- Opens the full native X-Ray detail popup (or disambiguation picker when the
-- card grouped multiple matches). Returns true if handled.
function XRayBridge.openNativeResult(owner, entry)
	if type(entry) ~= "table" or not entry._is_xray then
		return false
	end
	local xray = XRayBridge.getActivePlugin(owner)
	if not xray then
		return false
	end
	local lm = xray.lookup_manager
	local candidates = entry._xray_candidates
	if type(candidates) == "table" and #candidates > 1 and type(lm.handleLookup) == "function" then
		local ok = pcall(lm.handleLookup, lm, entry.word, nil, nil, { candidates = candidates })
		if ok then
			return true
		end
	end
	if type(lm.showResult) == "function" and entry._xray_item then
		local ok = pcall(lm.showResult, lm, entry._xray_item, entry._xray_item_type)
		if ok then
			return true
		end
	end
	return false
end

return XRayBridge
