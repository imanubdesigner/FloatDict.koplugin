local Device = require("device")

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

local Utils = {}

-- Text-fallback footer buttons (used when no icon file is available) show
-- only the capitalized first letter of the label by default, so they always
-- fit the narrow button width regardless of translation length (e.g.
-- "Highlight" -> "H") instead of being clipped mid-word. The user can
-- override this per-button with their own short text from "Buttons shown in
-- preview" -- see getActionButtonLabel/getActionIconSpec; an empty or
-- reset field simply falls back to this same initial-letter behavior.
local function getButtonInitial(text)
	if type(text) ~= "string" or text == "" then
		return "?"
	end
	local first = text:match("^([%z\1-\127\194-\244][\128-\191]*)") or text:sub(1, 1)
	if #first == 1 then
		return first:upper()
	end
	return first
end

-- Small helpers --------------------------------------------------------------

local function trim(text)
	return tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

-- Truncate to at most `max_bytes` without splitting a multi-byte UTF-8
-- sequence. Lua strings are byte arrays, so a plain string.sub(text, 1, N)
-- can cut a Chinese/Japanese/Korean character in half and leave invalid
-- UTF-8 for the HTML/CSS popup renderer to consume.
local function truncateUtf8(text, max_bytes)
	text = tostring(text or "")
	if not max_bytes or max_bytes <= 0 or #text <= max_bytes then
		return text
	end
	local cut = max_bytes
	while cut > 0 do
		local next_byte = text:byte(cut + 1)
		if not next_byte or next_byte < 0x80 or next_byte >= 0xC0 then
			break
		end
		cut = cut - 1
	end
	return text:sub(1, cut)
end

-- Turns a (usually sdcv-produced) HTML definition into a short, plain-text
-- string suitable for storing outside this plugin -- specifically, as the
-- definition text shown in this plugin's own Word Review context. No
-- longer used for Vocabulary Builder itself (see mirrorWordToVocabBuilder):
-- that plugin now captures its own context directly via the native
-- "WordLookedUp" event, the same as its own "Add to vocabulary builder"
-- button does. Same block-tag-to-newline + tag-stripping +
-- entity-decoding approach already used by FloatingDictionaryPopup:
-- estimateHtmlContentHeight, kept here as a small standalone helper since
-- this needs the resulting *text*, not just its height.
local function htmlToPlainText(html, max_chars)
	if not html or html == "" then
		return ""
	end

	local text = html
	text = text:gsub("<%s*br%s*/?%s*>", "\n")
	text = text:gsub("<%s*/?%s*p[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*div[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*li[^>]*>", "\n")
	text = text:gsub("<%s*/?%s*h[1-6][^>]*>", "\n")
	text = text:gsub("<[^>]+>", "")
	text = text:gsub("&nbsp;", " ")
	text = text:gsub("&amp;", "&")
	text = text:gsub("&lt;", "<")
	text = text:gsub("&gt;", ">")
	text = text:gsub("&quot;", '"')
	text = text:gsub("&#39;", "'")
	-- Collapse runs of blank lines/whitespace down to single spaces: this is
	-- meant to read as one compact definition string, not a formatted block.
	text = text:gsub("%s+", " ")
	text = trim(text)

	if max_chars and #text > max_chars then
		text = truncateUtf8(text, max_chars)
	end

	return text
end

-- Compact header for a dictionary card: a single word/short selection is
-- shown in full, but anything longer (e.g. a whole selected paragraph) is
-- cut down to just its first two words followed by "...", so the header
-- always stays a single short line regardless of how much text was
-- selected. Examples: "The Count...", "Once upon...".
local function truncateHeaderText(text)
	text = trim(text)
	if text == "" then
		return text
	end

	local tokens = {}
	for token in text:gmatch("%S+") do
		table.insert(tokens, token)
		if #tokens >= 3 then
			break -- only ever need to know "more than 2" plus the first 2
		end
	end

	if #tokens <= 2 then
		return text
	end

	return tokens[1] .. " " .. tokens[2] .. "..."
end

-- Kobo-style selection classification -----------------------------------
--
-- Kobo's own e-reader dictionary shows the definition popup directly when
-- the user selects a single word (or a hyphenated/compound word, still one
-- token), but falls back to a "Highlight / Add Note / Search" context menu
-- the moment the selection spans more than one word. This counts the
-- whitespace-separated tokens in the *raw selected text* (not the resolved
-- dictionary headword) to replicate that exact split: hyphenated compounds
-- like "well-known" stay a single token since they contain no whitespace.
--
-- Punctuation-only artifacts around a genuinely single selected word (a
-- trailing period from "end of sentence.", an opening quote, etc.) must not
-- accidentally count as a second "word", so tokens are stripped of leading/
-- trailing punctuation before being counted, and any token that ends up
-- empty after stripping is discarded rather than counted.
local function countSelectionWords(text)
	text = trim(text)
	if text == "" then
		return 0
	end

	local count = 0
	for token in text:gmatch("%S+") do
		local stripped = token:gsub("^[%p]+", ""):gsub("[%p]+$", "")
		if stripped ~= "" then
			count = count + 1
		end
	end

	return count
end

-- true when the given selection should be treated as a Kobo-style "phrase"
-- (2+ words) rather than a single dictionary-lookup word.
local function isPhraseSelection(text)
	return countSelectionWords(text) > 1
end

-- Decides whether a floating card anchored to the selection should float
-- near the top of the screen instead of the bottom. This matters when the
-- highlighted selection sits in the lower part of the screen: a
-- bottom-anchored card would land right on top of the very text the user
-- just selected. Used both by the dictionary definition popup and by
-- FloatingActionMenu (the Highlight/Add Note card for a phrase selection),
-- which anchors to the *opposite* edge from whichever edge this returns for
-- the dictionary card, so the two never overlap.
local function shouldAnchorTop(boxes)
	if type(boxes) ~= "table" or #boxes == 0 then
		return false
	end

	local selection_bottom
	for _, box in ipairs(boxes) do
		if type(box) == "table" and box.y and box.h then
			local box_bottom = box.y + box.h
			if not selection_bottom or box_bottom > selection_bottom then
				selection_bottom = box_bottom
			end
		end
	end

	if not selection_bottom then
		return false
	end

	-- If the selection's lowest edge is already past the screen midpoint,
	-- a bottom-anchored card (which sits in that same lower half) would
	-- very likely cover it. Anchor to the top instead in that case.
	return selection_bottom > (Screen:getHeight() / 2)
end

local cached_lfs

local function getLfs()
	local loaded = package.loaded["libs/libkoreader-lfs"]
	if loaded ~= nil then
		return loaded
	end
	if cached_lfs == nil then
		local ok, mod = pcall(require, "libs/libkoreader-lfs")
		cached_lfs = (ok and type(mod) == "table" and mod) or false
	end
	return cached_lfs
end

local function fileExists(path)
	if not path or path == "" then
		return false
	end

	local lfs = getLfs()
	if lfs and type(lfs.attributes) == "function" then
		return lfs.attributes(path, "mode") == "file"
	end

	local file = io.open(path, "rb")
	if file then
		file:close()
		return true
	end

	return false
end

local function copyTable(value, seen)
	if type(value) ~= "table" then
		return value
	end

	seen = seen or {}
	if seen[value] then
		return seen[value]
	end

	local copy = {}
	seen[value] = copy

	for key, item in pairs(value) do
		copy[copyTable(key, seen)] = copyTable(item, seen)
	end

	return copy
end

local function htmlEscape(text)
	text = tostring(text or "")
	text = text:gsub("&", "&amp;")
	text = text:gsub("<", "&lt;")
	text = text:gsub(">", "&gt;")
	text = text:gsub('"', "&quot;")
	return text
end

local function looksLikeHtml(text)
	return tostring(text or ""):find("<%s*[%a/][^>]*>") ~= nil
end

local function plainTextToHtml(text)
	text = htmlEscape(text)
	text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
	text = text:gsub("\n\n+", "</p><p>"):gsub("\n", "<br/>")
	return "<p>" .. text .. "</p>"
end

local function normalizeDictionaryHtml(definition)
	definition = tostring(definition or "")

	if definition == "" then
		return "<p>" .. htmlEscape(_("No definition.")) .. "</p>"
	end

	if looksLikeHtml(definition) then
		return definition
	end

	return plainTextToHtml(definition)
end

local function appendStyleAttr(attrs, style)
	attrs = attrs or ""

	if attrs:find("style%s*=") then
		return attrs:gsub('style%s*=%s*"([^"]*)"', 'style="%1; ' .. style .. '"', 1)
	end

	return attrs .. ' style="' .. style .. '"'
end

-- Fallback HTML normalization ------------------------------------------------
-- Used only when a dictionary result does not provide its own CSS. Some
-- dictionaries use heading tags for long grammatical forms; without CSS these
-- headings become too large in the preview panel.

local dictionary_class_styles = {
	hw = "font-size:1.15em; font-weight:bold;",
	ctx = "font-size:0.85em; font-style:italic;",
	pron = "font-size:0.9em;",
	gr = "font-size:0.85em; font-style:italic;",
	use = "font-size:0.85em; font-style:italic;",
	ge = "font-size:0.85em; font-style:italic;",
	la = "font-size:0.85em; font-style:italic;",
	d = "font-size:0.85em;",
	num = "font-size:0.95em; font-weight:bold;",
	rm = "font-size:1em; font-weight:bold;",
	s1 = "display:block; margin:0.15em 0 0.35em 0;",
	ib = "display:block; margin:0.25em 0 0.45em 0.8em; font-size:0.92em;",
	ql = "display:inline;",
	q = "display:inline;",
	a = "font-size:0.9em; font-weight:bold;",
	w = "font-size:0.9em; font-style:italic;",
	phg = "display:block; margin-top:0.6em; font-size:0.95em;",
	sub = "display:block; margin-left:0.8em; margin-top:0.15em;",
	et = "display:block; margin-top:0.5em; font-size:0.92em;",
	xr = "font-style:italic;",
}

local function buildStyleFromClassList(classes)
	local style_parts = {}

	for class_name in tostring(classes or ""):gmatch("%S+") do
		if dictionary_class_styles[class_name] then
			table.insert(style_parts, dictionary_class_styles[class_name])
		end
	end

	if #style_parts == 0 then
		return nil
	end

	return table.concat(style_parts, " ")
end

local function normalizeHeadingTags(html)
	html = html:gsub("<%s*[hH][1-6]([^>]*)>", function(attrs)
		return "<div"
			.. appendStyleAttr(attrs, "font-size:1em; line-height:1.25; margin:0.35em 0 0.25em 0; font-weight:normal;")
			.. ">"
	end)

	return html:gsub("</%s*[hH][1-6]%s*>", "</div>")
end

local function normalizeDictionaryClasses(html)
	return html:gsub('(<%w+)([^>]-class%s*=%s*"([^"]*)"[^>]*)(>)', function(tag, attrs, classes, close)
		local style = buildStyleFromClassList(classes)
		if style then
			return tag .. appendStyleAttr(attrs, style) .. close
		end
		return tag .. attrs .. close
	end)
end

local function normalizeDictionaryLists(html)
	html = html:gsub("<%s*[uU][lL]([^>]*)>", function(attrs)
		return "<ul" .. appendStyleAttr(attrs, "margin:0.25em 0 0.35em 1.1em; padding:0;") .. ">"
	end)

	html = html:gsub("<%s*[oO][lL]([^>]*)>", function(attrs)
		return "<ol" .. appendStyleAttr(attrs, "margin:0.25em 0 0.35em 1.1em; padding:0;") .. ">"
	end)

	return html:gsub("<%s*[lL][iI]([^>]*)>", function(attrs)
		return "<li" .. appendStyleAttr(attrs, "margin:0.18em 0;") .. ">"
	end)
end

local function shouldNormalizeFloatingDictionaryHtml(html)
	return html:find("<%s*[hH][1-6]")
		or html:find('class%s*=%s*"hw"')
		or html:find('class%s*=%s*"pron"')
		or html:find('class%s*=%s*"ctx"')
		or html:find('class%s*=%s*"ib"')
		or html:find('class%s*=%s*"ql"')
		or html:find('class%s*=%s*"phg"')
end

local function normalizeFloatingDictionaryHtml(definition)
	local html = normalizeDictionaryHtml(definition)

	if not shouldNormalizeFloatingDictionaryHtml(html) then
		return html
	end

	html = normalizeHeadingTags(html)
	html = normalizeDictionaryClasses(html)
	return normalizeDictionaryLists(html)
end

-- Trims `text` (the words immediately BEFORE the selected word) down to
-- everything from the start of its sentence onward: the text following the
-- LAST ". " + uppercase-letter boundary found in it. Returns `text`
-- unchanged if no such boundary exists (best available fragment).
local function trimContextToSentenceStart(text)
	if not text or text == "" then
		return text
	end
	local last_boundary
	local search_from = 1
	while true do
		local start_idx, end_idx = text:find("%.%s+%u", search_from)
		if not start_idx then
			break
		end
		last_boundary = end_idx
		search_from = end_idx + 1
	end
	if last_boundary then
		return text:sub(last_boundary)
	end
	return text
end

-- Trims `text` (the words immediately AFTER the selected word) down to
-- everything up to and including the FIRST sentence-ending "." found in it.
-- Returns `text` unchanged if no such "." exists (best available fragment).
local function trimContextToSentenceEnd(text)
	if not text or text == "" then
		return text
	end
	local dot_idx = text:find("%.")
	if dot_idx then
		return text:sub(1, dot_idx)
	end
	return text
end

local function getResultCount(results)
	if type(results) ~= "table" then
		return 0
	end
	return #results
end

local function normalizeResultIndex(index, count)
	if not count or count <= 0 then
		return 1
	end

	index = tonumber(index) or 1

	if index < 1 then
		return count
	elseif index > count then
		return 1
	end

	return index
end

local function reorderResultsFromIndex(results, index)
	local count = getResultCount(results)
	if count <= 1 or index == 1 then
		return results
	end

	local reordered = {}
	for i = index, count do
		table.insert(reordered, results[i])
	end
	for i = 1, index - 1 do
		table.insert(reordered, results[i])
	end
	return reordered
end

-- Replaces entries belonging to `target_dict` inside `existing_results` with
-- `new_results`, keeping every other dictionary's entries intact so stepping
-- to a nearby word inside one dictionary never drops the rest of the list.
local function mergeNearbyResults(existing_results, target_dict, new_results)
	if type(new_results) ~= "table" or #new_results == 0 then
		return existing_results
	end
	if type(existing_results) ~= "table" or #existing_results == 0 then
		return new_results
	end
	if type(target_dict) ~= "string" or target_dict == "" then
		return new_results
	end

	local merged = {}
	local replaced = false
	for _, entry in ipairs(existing_results) do
		if entry and entry.dict == target_dict then
			if not replaced then
				for _, new_entry in ipairs(new_results) do
					table.insert(merged, new_entry)
				end
				replaced = true
			end
		else
			table.insert(merged, entry)
		end
	end

	if not replaced then
		for _, new_entry in ipairs(new_results) do
			table.insert(merged, new_entry)
		end
	end

	return merged
end

Utils.getButtonInitial = getButtonInitial
Utils.trim = trim
Utils.truncateUtf8 = truncateUtf8
Utils.htmlToPlainText = htmlToPlainText
Utils.truncateHeaderText = truncateHeaderText
Utils.countSelectionWords = countSelectionWords
Utils.isPhraseSelection = isPhraseSelection
Utils.shouldAnchorTop = shouldAnchorTop
Utils.fileExists = fileExists
Utils.copyTable = copyTable
Utils.htmlEscape = htmlEscape
Utils.looksLikeHtml = looksLikeHtml
Utils.plainTextToHtml = plainTextToHtml
Utils.normalizeDictionaryHtml = normalizeDictionaryHtml
Utils.appendStyleAttr = appendStyleAttr
Utils.dictionary_class_styles = dictionary_class_styles
Utils.buildStyleFromClassList = buildStyleFromClassList
Utils.normalizeHeadingTags = normalizeHeadingTags
Utils.normalizeDictionaryClasses = normalizeDictionaryClasses
Utils.normalizeDictionaryLists = normalizeDictionaryLists
Utils.shouldNormalizeFloatingDictionaryHtml = shouldNormalizeFloatingDictionaryHtml
Utils.normalizeFloatingDictionaryHtml = normalizeFloatingDictionaryHtml
Utils.trimContextToSentenceStart = trimContextToSentenceStart
Utils.trimContextToSentenceEnd = trimContextToSentenceEnd
Utils.getResultCount = getResultCount
Utils.normalizeResultIndex = normalizeResultIndex
Utils.reorderResultsFromIndex = reorderResultsFromIndex
Utils.mergeNearbyResults = mergeNearbyResults

return Utils
