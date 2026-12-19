local DataStorage = require("datastorage")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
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
local C = requireLocal("modules/constants")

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
}

local M = {}

function M.attach(FloatingDictionary)

function FloatingDictionary:isFastDictEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_FASTDICT_ENABLED)
end

function FloatingDictionary:setFastDictEnabled(enabled)
	G_reader_settings:saveSetting(C.SETTING_FASTDICT_ENABLED, enabled and true or false)
	fastdict_shared.session_disabled = false
end

-- Builds (memoized) the engine for a given ReaderDictionary instance: dict
-- dirs are its data_dir plus a sibling "_ext" dir when present, matching
-- how KOReader itself locates user-installed dictionaries alongside the
-- built-in ones.
function FloatingDictionary:getFastDictEngine(rd)
	if not fastdict_shared.engine then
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
	local plugin = self

	ReaderDictionary.rawSdcv = function(rd, words, dict_names, fuzzy_search, lookup_progress_msg)
		if plugin:isFastDictEnabled() and not fastdict_shared.session_disabled and not fuzzy_search then
			local t0 = os.clock()
			local ok, results_or_err, reason = pcall(function()
				return plugin:getFastDictEngine(rd):lookup_words(words, dict_names)
			end)
			if ok then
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
		return fastdict_shared.orig_rawSdcv(rd, words, dict_names, fuzzy_search, lookup_progress_msg)
	end
end

-- Builds (or rebuilds) the sidecar offset caches for every installed
-- dictionary. Runs on UIManager:nextTick so the "building…" InfoMessage
-- actually gets painted before the (potentially slow, first-run-only) scan
-- blocks the UI thread.
function FloatingDictionary:buildFastDictCaches(rebuild)
	local rd = self.ui and self.ui.dictionary
	if not rd then
		return
	end
	local InfoMessage = require("ui/widget/infomessage")
	local info = InfoMessage:new({ text = _("FastDict: building dictionary index caches…") })
	UIManager:show(info)
	UIManager:forceRePaint()
	UIManager:nextTick(function()
		local engine = self:getFastDictEngine(rd)
		local t0 = os.clock()
		local ok, err
		if rebuild then
			ok, err = engine:rebuild_all()
		else
			ok, err = engine:build_all()
		end
		UIManager:close(info)
		if ok then
			UIManager:show(InfoMessage:new({
				text = T(_("FastDict: caches ready (%1 s)."),
					string.format("%.1f", os.clock() - t0)),
			}))
		else
			UIManager:show(InfoMessage:new({
				text = T(_("FastDict: cache build failed: %1"), tostring(err)),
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
