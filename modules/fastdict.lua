local DataStorage = require("datastorage")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local ffiutil = require("ffi/util")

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
local MorphStemmer = requireLocal("modules/morph_stemmer")

-- FastDict: in-process StarDict engine used to answer instant dictionary
-- lookups. Pure LuaJIT module, no unconditional KOReader dependency of its own.
requireLocal("dictzip")
requireLocal("stardict")
local engine_mod = requireLocal("engine")

-- =============================================================================
-- FastDict: instant (in-process) dictionary lookups.
--
-- Hooks ReaderDictionary.rawSdcv -- a layer *below* the showDict patch this
-- plugin already installs above -- and answers exact-search lookups with
-- the in-process StarDict engine (engine.lua/stardict.lua/dictzip.lua).
-- Fuzzy searches, special query syntax, unsupported dictionaries, and any
-- engine error fall through to the original sdcv code path unchanged, so
-- this can only ever speed lookups up: the showDict patch above still sees
-- exactly the same shape of results it always did, from whichever path
-- produced them, and renders the floating popup exactly as before.
--
-- Kept as its own clearly-delimited section so it can be read/maintained
-- independently of the popup/rendering code above: nothing in this section
-- touches popup_stack, cascade state, or any display-mode logic, and
-- nothing above this line depends on FastDict being present.
-- =============================================================================

-- Shared across FloatingDictionary instances (a new instance is created per
-- document, but the rawSdcv hook -- like the showDict one above -- must
-- only ever be installed once per app run).
local fastdict_shared = {
	engine = nil,
	orig_rawSdcv = nil,
	session_disabled = false,
	fix_html_cache = {},
	css_cache = {},
}

local function isFastDictSettingEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_FASTDICT_ENABLED)
end

local function sanitizePinnedDicts(list)
	local cleaned = {}
	local seen = {}
	if type(list) == "table" then
		for _, name in ipairs(list) do
			if type(name) == "string" and name ~= "" and not seen[name] then
				seen[name] = true
				cleaned[#cleaned + 1] = name
			end
		end
	end
	return cleaned
end

local function isDefaultLookupDictList(rd, dict_names)
	if dict_names == nil then
		return true
	end
	if type(dict_names) ~= "table" or not rd or type(rd.enabled_dict_names) ~= "table" then
		return false
	end
	if dict_names == rd.enabled_dict_names then
		return true
	end
	local doc_disabled = type(rd.doc_disabled_dicts) == "table" and rd.doc_disabled_dicts or nil
	local expected = {}
	local seen = {}
	for _, name in ipairs(rd.enabled_dict_names) do
		if not seen[name] and not (doc_disabled and doc_disabled[name]) then
			seen[name] = true
			expected[#expected + 1] = name
		end
	end
	if #dict_names ~= #expected then
		return false
	end
	for i = 1, #expected do
		if dict_names[i] ~= expected[i] then
			return false
		end
	end
	return true
end

-- Returns the book's pinned dictionary list when FloatDict is enabled,
-- per-book exclusive pinned mode is active (default ON), at least one
-- dictionary is pinned, and this rawSdcv call is a regular book lookup
-- (never overriding explicit caller-provided dict lists or preset searches).
local function resolveExclusivePinnedDictNames(rd, dict_names)
	if G_reader_settings and type(G_reader_settings.nilOrTrue) == "function"
		and not G_reader_settings:nilOrTrue(C.SETTING_ENABLED) then
		return nil
	end
	if not rd or rd._floatingdictionary_explicit_dict_lookup
		or rd._floatingdictionary_preset_lookup_active then
		return nil
	end
	local ds = rd.ui and rd.ui.doc_settings
	if not ds then
		return nil
	end
	local pinned_only
	if type(ds.nilOrTrue) == "function" then
		pinned_only = ds:nilOrTrue(C.SETTING_PINNED_DICTS_ONLY)
	elseif type(ds.readSetting) == "function" then
		pinned_only = ds:readSetting(C.SETTING_PINNED_DICTS_ONLY) ~= false
	else
		pinned_only = true
	end
	if not pinned_only then
		return nil
	end
	if not isDefaultLookupDictList(rd, dict_names) then
		return nil
	end
	local raw_pinned = type(ds.readSetting) == "function"
		and ds:readSetting("preferred_dictionaries")
		or nil
	local pinned = sanitizePinnedDicts(raw_pinned)
	if #pinned == 0 then
		return nil
	end
	return pinned
end

-- Builds (memoized) the engine for a given ReaderDictionary instance: dict
-- dirs are its data_dir plus a sibling "_ext" dir when present, matching
-- how KOReader itself locates user-installed dictionaries alongside the
-- built-in ones.
local function getOrCreateEngine(rd)
	if not fastdict_shared.engine then
		if not rd or not rd.data_dir then
			return nil
		end
		local dict_dirs = { rd.data_dir }
		local dict_ext = rd.data_dir .. "_ext"
		if lfs.attributes(dict_ext, "mode") == "directory" then
			table.insert(dict_dirs, dict_ext)
		end
		local cache_dir = DataStorage:getDataDir() .. "/cache"
		util.makePath(cache_dir)
		fastdict_shared.engine = engine_mod.new({
			dict_dirs = dict_dirs,
			cache_dir = cache_dir,
		})
	end
	return fastdict_shared.engine
end

-- Runs queued cache builds in a forked subprocess (low priority, killable)
-- so a large dictionary's index scan never blocks the UI thread. The child
-- only writes the .fdx file; the engine attaches it afterwards.
local build_runner = {
	poll_seconds = 1,
	spawn = function(fn)
		return ffiutil.runInSubProcess(fn)
	end,
	done = function(pid)
		return ffiutil.isSubProcessDone(pid)
	end,
	schedule = function(fn, seconds)
		UIManager:scheduleIn(seconds, fn)
	end,
}

-- Starts draining the engine's build queue, off the lookup path. No-op when
-- nothing is queued, a build is running, or FastDict is off.
local function scheduleCacheBuilds()
	local engine = fastdict_shared.engine
	if not engine or not engine:has_pending_builds() then
		return
	end
	UIManager:nextTick(function()
		if isFastDictSettingEnabled() and not fastdict_shared.session_disabled then
			local ok, err = pcall(engine.pump_builds, engine, build_runner)
			if not ok then
				logger.warn("FastDict: background cache build failed to start:", err)
			end
		end
	end)
end

-- rawSdcv contract: one array of {dict, word, definition} strings per word.
-- A malformed engine answer would crash ReaderDictionary:startSdcv, so reject
-- it here and let sdcv answer instead.
local function isWellFormedResults(results, words)
	if type(results) ~= "table" or #results ~= #words then
		return false
	end
	for i = 1, #words do
		if type(results[i]) ~= "table" then
			return false
		end
		for _, e in ipairs(results[i]) do
			if type(e) ~= "table" or type(e.dict) ~= "string"
				or type(e.word) ~= "string" or type(e.definition) ~= "string" then
				return false
			end
		end
	end
	return true
end

local function hasAnyResult(results)
	if type(results) ~= "table" then
		return false
	end
	for i = 1, #results do
		if type(results[i]) == "table" and #results[i] > 0 then
			return true
		end
	end
	return false
end

-- Detects lookup language(s) from book metadata first (doc_props.language),
-- falling back to active dictionaries' .ifo lang= header (lang_in).
local function getActiveLangs(rd, engine, dict_names)
	local doc_lang = rd and rd.ui and rd.ui.doc_props and rd.ui.doc_props.language
	local norm = MorphStemmer.normalizeLang(doc_lang)
	if norm then
		return { norm }
	end
	local langs, seen = {}, {}
	local function addFromDict(d)
		local raw = d and d.info and d.info.lang
		if type(raw) ~= "string" or raw == "" then
			return
		end
		local lang_in = raw:match("^([^%-_]+)") or raw
		local code = MorphStemmer.normalizeLang(lang_in)
		if code and not seen[code] then
			seen[code] = true
			langs[#langs + 1] = code
		end
	end
	if engine then
		if dict_names and #dict_names > 0 then
			for _, name in ipairs(dict_names) do
				addFromDict(engine.by_name and engine.by_name[name])
			end
		elseif engine.dicts then
			for _, d in ipairs(engine.dicts) do
				addFromDict(d)
			end
		end
	end
	return langs
end

local function tryMorphFallback(rd, engine, words, dict_names, results)
	if #words == 0 or type(words[1]) ~= "string" or words[1] == "" then
		return results, nil
	end
	local langs = getActiveLangs(rd, engine, dict_names)
	if #langs == 0 then
		return results, nil
	end
	local candidates = MorphStemmer.candidates(words[1], langs, 5)
	if #candidates == 0 then
		return results, nil
	end
	local tried = {}
	for _, w in ipairs(words) do
		tried[w] = true
	end
	for _, cand in ipairs(candidates) do
		if not tried[cand] then
			tried[cand] = true
			local cand_results = engine:lookup_words({ cand }, dict_names)
			if isWellFormedResults(cand_results, { cand }) and #cand_results[1] > 0 then
				results[1] = cand_results[1]
				return results, cand
			end
		end
	end
	return results, nil
end

local function getBilingualDictsMap()
	if not G_reader_settings or type(G_reader_settings.readSetting) ~= "function" then
		return nil
	end
	local raw = G_reader_settings:readSetting(C.SETTING_BILINGUAL_DICTS)
	if type(raw) ~= "table" then
		return nil
	end
	local cleaned = {}
	for k, v in pairs(raw) do
		if type(k) == "string" and k ~= "" and v == true then
			cleaned[k] = true
		elseif type(k) == "number" and type(v) == "string" and v ~= "" then
			cleaned[v] = true
		end
	end
	if next(cleaned) == nil then
		return nil
	end
	return cleaned
end

local function hasAnyPrimaryResult(results, bilingual_map)
	if type(results) ~= "table" then
		return false
	end
	for i = 1, #results do
		if type(results[i]) == "table" then
			for _, e in ipairs(results[i]) do
				if type(e) == "table" and not bilingual_map[e.dict] then
					return true
				end
			end
		end
	end
	return false
end

local function collectPrimaryDictNames(engine, dict_names, bilingual_map)
	local primary = {}
	local seen = {}
	if type(dict_names) == "table" and #dict_names > 0 then
		for _, name in ipairs(dict_names) do
			if type(name) == "string" and name ~= "" and not seen[name] and not bilingual_map[name] then
				seen[name] = true
				primary[#primary + 1] = name
			end
		end
		return primary
	end
	if engine and type(engine.dicts) == "table" then
		for _, d in ipairs(engine.dicts) do
			local name = d and d.bookname
			if type(name) == "string" and name ~= "" and not seen[name] and not bilingual_map[name] then
				seen[name] = true
				primary[#primary + 1] = name
			end
		end
	end
	return primary
end

-- When bilingual separation is active and the exact lookup hit only bilingual
-- dictionaries (e.g. an inflected form exists in the bilingual dict while the
-- monolingual dict stores only the lemma), run morphological stemming on the
-- primary dictionaries and prepend any found monolingual hits before the
-- existing bilingual entries.
local function tryPrimaryMorphFallback(rd, engine, words, dict_names, results, bilingual_map)
	if type(bilingual_map) ~= "table" or next(bilingual_map) == nil then
		return results, nil
	end
	if rd and rd._floatingdictionary_preset_lookup_active then
		return results, nil
	end
	if hasAnyPrimaryResult(results, bilingual_map) then
		return results, nil
	end
	local primary_names = collectPrimaryDictNames(engine, dict_names, bilingual_map)
	if #primary_names == 0 then
		return results, nil
	end
	local primary_seed = { {} }
	local morph_results, matched_cand = tryMorphFallback(rd, engine, words, primary_names, primary_seed)
	if matched_cand and type(morph_results) == "table" and type(morph_results[1]) == "table" and #morph_results[1] > 0 then
		local merged = {}
		for _, entry in ipairs(morph_results[1]) do
			merged[#merged + 1] = entry
		end
		for _, entry in ipairs(results[1] or {}) do
			merged[#merged + 1] = entry
		end
		results[1] = merged
		return results, matched_cand
	end
	return results, nil
end

local M = {
	resolveExclusivePinnedDictNames = resolveExclusivePinnedDictNames,
	tryPrimaryMorphFallback = tryPrimaryMorphFallback,
}

function M.attach(FloatingDictionary)

function FloatingDictionary:isFastDictEnabled()
	return isFastDictSettingEnabled()
end

function FloatingDictionary:setFastDictEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_FASTDICT_ENABLED, enabled and true or false)
	fastdict_shared.session_disabled = false
end

function FloatingDictionary:getFastDictEngine(rd)
	return getOrCreateEngine(rd)
end

-- Returns { dict = bookname, prev_word = string|nil, next_word = string|nil }
-- for the dictionary currently displayed in `result` (or the highest-priority
-- StarDict dictionary when `result.no_result`), or nil when FastDict is
-- disabled/unavailable.
function FloatingDictionary:getNearbyDictionaryWords(rd, result, word)
	if not self:isFastDictEnabled() or fastdict_shared.session_disabled then
		return nil
	end
	rd = rd or (self.ui and self.ui.dictionary)
	if not rd or not rd.data_dir then
		return nil
	end
	local dict_name = (result and not result.no_result and result.dict and result.dict ~= "") and result.dict or nil
	local target_word = (result and not result.no_result and result.word and result.word ~= "") and result.word or word
	if type(target_word) ~= "string" or target_word == "" then
		return nil
	end
	local fallback_names
	if not dict_name then
		if self.getActiveDictionaryNames then
			fallback_names = self:getActiveDictionaryNames(rd)
		elseif self.getDictionaryOrderSetting then
			fallback_names = self:getDictionaryOrderSetting()
		end
		if type(fallback_names) == "table" and #fallback_names == 0 then
			return nil
		end
	end
	local ok, nb, reason = pcall(function()
		return self:getFastDictEngine(rd):neighbors(dict_name, target_word, 1, fallback_names)
	end)
	if not ok then
		logger.warn("FastDict: neighbors lookup failed:", nb)
		return nil
	end
	if not nb then
		logger.dbg("FastDict: neighbors unavailable:", reason)
		scheduleCacheBuilds() -- a cold cache here is queued too
		return nil
	end
	return {
		dict = nb.dict,
		prev_word = nb.prev and nb.prev[1] or nil,
		next_word = nb.next and nb.next[1] or nil,
	}
end

local function getDictEntry(engine, dict_name)
	if not engine or type(dict_name) ~= "string" or dict_name == "" then
		return nil
	end
	if type(engine.by_name) == "table" then
		return engine.by_name[dict_name]
	end
	return nil
end

local function isHtmlDict(dict)
	return dict and type(dict.sametypesequence) == "string" and dict.sametypesequence:sub(1, 1) == "h"
end

-- Loads the optional per-dictionary .lua HTML fixer next to the .ifo file,
-- cached by path + mtime so changes on disk take effect without restarting.
-- Matches KOReader's ReaderDictionary loader contract and warning text.
local function getFixHtmlFunc(dict)
	if not dict or type(dict.base) ~= "string" or dict.base == "" then
		return nil
	end
	local path = dict.base .. ".lua"
	local attrs = lfs.attributes(path)
	if not attrs or attrs.mode ~= "file" then
		fastdict_shared.fix_html_cache[path] = nil
		return nil
	end
	local mtime = attrs.modification
	local cached = fastdict_shared.fix_html_cache[path]
	if cached and cached.mtime == mtime then
		return cached.func
	end
	local ok, func = pcall(dofile, path)
	if ok and type(func) == "function" then
		fastdict_shared.fix_html_cache[path] = { mtime = mtime, func = func }
		return func
	end
	if not ok then
		logger.warn("Dict's user provided file failed:", func)
	elseif func ~= nil then
		logger.warn("Dict's user provided file failed: expected function, got", type(func))
	end
	fastdict_shared.fix_html_cache[path] = { mtime = mtime, func = nil }
	return nil
end

local function getDictCss(dict)
	if not dict or type(dict.base) ~= "string" or dict.base == "" then
		return nil
	end
	local path = dict.base .. ".css"
	local attrs = lfs.attributes(path)
	if not attrs or attrs.mode ~= "file" then
		fastdict_shared.css_cache[path] = nil
		return nil
	end
	local mtime = attrs.modification
	local cached = fastdict_shared.css_cache[path]
	if cached and cached.mtime == mtime then
		return cached.css
	end
	local f = io.open(path, "r")
	if not f then
		fastdict_shared.css_cache[path] = { mtime = mtime, css = nil }
		return nil
	end
	local content = f:read("*all")
	f:close()
	fastdict_shared.css_cache[path] = { mtime = mtime, css = content }
	return content
end

local function getDictResourceDir(dict_path)
	if type(dict_path) ~= "string" or dict_path == "" then
		return nil
	end
	local res_dir = dict_path .. "res"
	if lfs.attributes(res_dir, "mode") == "directory" then
		return res_dir
	end
	return nil
end

-- Looks up an exact headword inside one StarDict dictionary via FastDict,
-- loading dictionary CSS, resource directory, and optional .lua HTML fixer
-- directly from the target dictionary (falling back to template_result when
-- staying in the same dictionary).
function FloatingDictionary:lookupWordInFastDict(rd, dict_name, word, template_result)
	if not self:isFastDictEnabled() or fastdict_shared.session_disabled then
		return nil
	end
	rd = rd or (self.ui and self.ui.dictionary)
	if not rd or not rd.data_dir then
		return nil
	end
	local engine
	local ok, entries, reason = pcall(function()
		engine = self:getFastDictEngine(rd)
		return engine:lookup_in_dict(dict_name, word)
	end)
	if not ok then
		logger.warn("FastDict: neighbor word lookup failed:", entries)
		return nil
	end
	if not entries or #entries == 0 then
		logger.dbg("FastDict: neighbor word lookup empty:", reason)
		scheduleCacheBuilds()
		return nil
	end
	local same_dict = template_result and template_result.dict == dict_name
	local dict = getDictEntry(engine, dict_name)
	local is_html = isHtmlDict(dict)
	local fix_html_func = is_html and getFixHtmlFunc(dict) or nil
	local dict_path = dict and dict.ifo_path and util.splitFilePathName(dict.ifo_path) or nil
	local css = (same_dict and template_result.css ~= nil) and template_result.css
		or (is_html and getDictCss(dict) or nil)
	local res_dir = (same_dict and template_result.dictionary_resource_directory ~= nil)
		and template_result.dictionary_resource_directory
		or (is_html and getDictResourceDir(dict_path) or nil)
	for _, entry in ipairs(entries) do
		if css ~= nil then
			entry.css = css
		end
		if res_dir ~= nil then
			entry.dictionary_resource_directory = res_dir
		end
		if fix_html_func then
			local ok_fix, fixed_definition = pcall(fix_html_func, entry.definition, dict_path)
			if ok_fix then
				if type(fixed_definition) == "string" then
					entry.definition = fixed_definition
				else
					logger.warn("Dict's user provided function failed: expected string, got", type(fixed_definition))
				end
			else
				logger.warn("Dict's user provided function failed:", fixed_definition)
			end
		end
	end
	return entries
end

-- Installs the rawSdcv hook exactly once per app run (idempotent, like
-- patchDictionary above), regardless of how many FloatingDictionary
-- instances get init()ed across documents.
function FloatingDictionary:patchFastDict()
	if fastdict_shared.orig_rawSdcv then
		return
	end

	local ReaderDictionary = self.ui and self.ui.dictionary and self.ui.dictionary.class
	if not ReaderDictionary then
		-- Fall back to requiring the module directly: works whether or not
		-- self.ui.dictionary exposes its own class table.
		local ok, mod = pcall(require, "apps/reader/modules/readerdictionary")
		if not ok or not mod then
			logger.warn("FastDict: ReaderDictionary module not available, instant lookups disabled.")
			return
		end
		ReaderDictionary = mod
	end

	fastdict_shared.orig_rawSdcv = ReaderDictionary.rawSdcv

	-- Deliberately does not capture `self` (a per-document FloatingDictionary
	-- instance) so closing a book never pins its ReaderUI/document graph in
	-- memory for the rest of the session.
	ReaderDictionary.rawSdcv = function(rd, words, dict_names, fuzzy_search, lookup_progress_msg)
		local effective_dict_names = resolveExclusivePinnedDictNames(rd, dict_names) or dict_names
		if isFastDictSettingEnabled()
			and not fastdict_shared.session_disabled
			and not fuzzy_search
			and rd and rd.data_dir
			and type(words) == "table" then
			local t0 = os.clock()
			local ok, results_or_err, reason = pcall(function()
				local engine = getOrCreateEngine(rd)
				if not engine then
					return nil, "engine unavailable"
				end
				local results, why = engine:lookup_words(words, effective_dict_names)
				if results ~= nil and not isWellFormedResults(results, words) then
					return nil, "malformed engine result"
				end
				if results ~= nil and not hasAnyResult(results) then
					local matched_cand
					results, matched_cand = tryMorphFallback(rd, engine, words, effective_dict_names, results)
					if matched_cand then
						logger.dbg(string.format("FastDict: morph fallback %q -> %q", words[1], matched_cand))
					end
				elseif results ~= nil then
					local bilingual_map = getBilingualDictsMap()
					if bilingual_map then
						local matched_cand
						results, matched_cand = tryPrimaryMorphFallback(
							rd, engine, words, effective_dict_names, results, bilingual_map
						)
						if matched_cand then
							logger.dbg(string.format(
								"FastDict: primary morph fallback %q -> %q", words[1], matched_cand
							))
						end
					end
				end
				return results, why
			end)
			if ok then
				-- a cold large dictionary may have been queued: build it in
				-- the background, never on this lookup
				scheduleCacheBuilds()
				if results_or_err then
					logger.dbg(string.format(
						"FastDict: answered lookup in %.1f ms", (os.clock() - t0) * 1000))
					return false, results_or_err
				end
				logger.dbg("FastDict: deferring to sdcv:", reason)
			else
				logger.warn("FastDict: engine error, disabled for this session:", results_or_err)
				fastdict_shared.session_disabled = true
			end
		end
		return fastdict_shared.orig_rawSdcv(rd, words, effective_dict_names, fuzzy_search, lookup_progress_msg)
	end
end

-- Builds (or rebuilds) the sidecar offset caches for every installed
-- dictionary. Runs on UIManager:nextTick so the "building…" InfoMessage
-- actually gets painted before the (potentially slow, first-run-only) scan
-- blocks the UI thread.
function FloatingDictionary:buildFastDictCaches(rebuild)
	local rd = self.ui and self.ui.dictionary
	if not rd or not rd.data_dir then
		return
	end
	local InfoMessage = require("ui/widget/infomessage")
	local info = InfoMessage:new({ text = _("FastDict: building dictionary index caches…") })
	UIManager:show(info)
	UIManager:forceRePaint()
	UIManager:nextTick(function()
		local t0 = os.clock()
		local call_ok, ok, err = pcall(function()
			local engine = getOrCreateEngine(rd)
			if not engine then
				return nil, "engine unavailable"
			end
			if rebuild then
				return engine:rebuild_all()
			end
			return engine:build_all()
		end)
		UIManager:close(info)
		if call_ok and ok then
			UIManager:show(InfoMessage:new({
				text = T(_("FastDict: caches ready (%1 s)."),
					string.format("%.1f", os.clock() - t0)),
			}))
		else
			UIManager:show(InfoMessage:new({
				text = T(_("FastDict: cache build failed: %1"), tostring(call_ok and err or ok)),
			}))
		end
	end)
end

-- Radio-free (independent) submenu for FastDict, nested under "Floating
-- Dictionary" in the KOReader menu: FastDict is a lookup-speed optimization
-- layered underneath the popup/display-mode features above it, not another
-- exclusive display mode, so it gets its own toggle rather than joining the
-- Display mode radio group.
function FloatingDictionary:genFastDictMenu()
	return {
		{
			text = _("Enable instant lookups"),
			checked_func = function()
				return self:isFastDictEnabled()
			end,
			callback = function()
				self:setFastDictEnabled(not self:isFastDictEnabled())
			end,
		},
		{
			text = _("Build index caches now"),
			callback = function()
				self:buildFastDictCaches(false)
			end,
		},
		{
			text = _("Rebuild index caches"),
			callback = function()
				self:buildFastDictCaches(true)
			end,
			separator = true,
		},
		{
			text_func = function()
				if fastdict_shared.session_disabled then
					return _("Status: error — using sdcv (see log)")
				end
				if not fastdict_shared.engine then
					return _("Status: idle (loads on first lookup)")
				end
				local n_ok, n_bad = 0, 0
				for _, s in ipairs(fastdict_shared.engine:status()) do
					if s.supported then
						n_ok = n_ok + 1
					else
						n_bad = n_bad + 1
					end
				end
				return T(_("Status: %1 dictionaries via FastDict, %2 via sdcv"), n_ok, n_bad)
			end,
			keep_menu_open = true,
			callback = function() end,
		},
	}
end

end

return M
