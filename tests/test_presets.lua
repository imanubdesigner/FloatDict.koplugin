--[[--
Regression tests for KOReader dictionary preset/profile compatibility and
Word Review opt-in defaults:
  1. getActiveDictionaryNames() mirrors ReaderDictionary.enabled_dict_names
     (preserving preset/profile order) and excludes doc_disabled_dicts.
  2. getDictionaryRankMap() returns nil when no custom FloatDict order is
     saved, returns explicit ranks when configured, and clears on reset.
  3. buildPreviewResults() preserves KOReader's exact result order (including
     bilingual dicts first) when rank_map is nil, and applies explicit ranks
     when provided.
  4. WordReview keeps open/resume enabled by default, defaults source mode
     to "saved" (no popup/scan when nothing is saved), and only queries
     active preset/profile dictionaries when showing a review.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local settings_store = {}
G_reader_settings = {
    readSetting = function(_, k) return settings_store[k] end,
    saveSetting = function(_, k, v) settings_store[k] = v end,
    delSetting = function(_, k) settings_store[k] = nil end,
    isTrue = function(_, k) return settings_store[k] == true end,
    nilOrTrue = function(_, k) return settings_store[k] ~= false end,
}

local function noop() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local Dictionaries = package.loaded["floatingdictionary._require"]("modules/dictionaries")
local Preview = package.loaded["floatingdictionary._require"]("modules/preview")
local WordReview = package.loaded["floatingdictionary._require"]("wordreview")

local function makePlugin(rd)
    local p = { ui = { dictionary = rd } }
    Dictionaries.attach(p)
    -- Stub disk scan so tests stay hermetic regardless of local StarDict dirs.
    function p:getInstalledDictionaryNames()
        return { "Alpha Mono", "English-Spanish", "Zeta Mono" }
    end
    return p
end

-- 1. getActiveDictionaryNames honors preset order & doc_disabled_dicts
do
    local p = makePlugin({
        enabled_dict_names = { "Zeta Mono", "English-Spanish", "Alpha Mono" },
        doc_disabled_dicts = { ["Alpha Mono"] = true },
    })
    local active = p:getActiveDictionaryNames()
    T.eq(#active, 2, "doc_disabled_dicts removed from active list")
    T.eq(active[1], "Zeta Mono", "preset order preserved (1)")
    T.eq(active[2], "English-Spanish", "preset order preserved (2)")

    -- Empty enabled_dict_names (all disabled) stays empty instead of leaking all dicts
    local p_empty = makePlugin({ enabled_dict_names = {} })
    T.eq(#p_empty:getActiveDictionaryNames(), 0, "empty preset stays empty")
end

-- 2. getDictionaryRankMap returns nil by default, honors custom order, clears on reset
do
    settings_store = {}
    local p = makePlugin({ enabled_dict_names = { "Zeta Mono", "Alpha Mono" } })
    T.eq(p:hasCustomDictionaryOrder(), false, "no custom order initially")
    T.eq(p:getDictionaryRankMap(), nil, "rank map nil when using KOReader order")

    p:setDictionaryOrderSetting({ "Alpha Mono", "Zeta Mono" })
    T.eq(p:hasCustomDictionaryOrder(), true, "custom order detected")
    local ranks = p:getDictionaryRankMap()
    T.check(ranks ~= nil, "rank map built when custom order saved")
    T.eq(ranks["Alpha Mono"], 1)
    T.eq(ranks["Zeta Mono"], 2)

    p:resetDictionaryOrderSetting()
    T.eq(p:hasCustomDictionaryOrder(), false, "reset clears custom order")
    T.eq(p:getDictionaryRankMap(), nil, "rank map nil again after reset")
end

-- 3. buildPreviewResults preserves KOReader order (even with bilingual dict first)
do
    local raw = {
        { dict = "English-Spanish", word = "book", definition = "libro" },
        { dict = "Zeta Mono", word = "book", definition = "bound pages" },
        { dict = "Alpha Mono", word = "book", definition = "written work" },
    }
    local out = Preview.buildPreviewResults(raw, false, nil)
    T.eq(#out, 3)
    T.eq(out[1].result.dict, "English-Spanish", "bilingual preset dict stays first")
    T.eq(out[2].result.dict, "Zeta Mono", "KOReader order preserved (2)")
    T.eq(out[3].result.dict, "Alpha Mono", "KOReader order preserved (3)")

    -- Explicit rank_map reorders ranked entries and keeps unranked in KOReader order
    local custom = Preview.buildPreviewResults(raw, false, { ["Alpha Mono"] = 1 })
    T.eq(custom[1].result.dict, "Alpha Mono", "explicit rank 1 first")
    T.eq(custom[2].result.dict, "English-Spanish", "unranked tie-break preserves KOReader order")
    T.eq(custom[3].result.dict, "Zeta Mono", "unranked tie-break preserves KOReader order")
end

-- 4. WordReview defaults to saved-only source (no popup when nothing saved)
--    and respects active preset dictionaries
do
    settings_store = {}
    T.eq(WordReview:isEnabledOnOpen(), true, "WordReview on-open stays enabled by default")
    T.eq(WordReview:isEnabledOnResume(), true, "WordReview on-resume stays enabled by default")
    T.eq(WordReview:getReviewSourceMode(), WordReview.SOURCE_MODE_SAVED,
        "WordReview source defaults to saved words only")

    local queried_dicts = nil
    local shown_word = nil
    local rd = {
        enabled_dict_names = { "Zeta Mono" },
        doc_disabled_dicts = {},
        startSdcv = function(_, word, dicts)
            queried_dicts = dicts
            return { { dict = "Zeta Mono", word = word, definition = "def" } }
        end,
    }
    local p = makePlugin(rd)
    function p:showReviewPopup(word)
        shown_word = word
    end

    -- With no saved history under default saved-only mode, nothing is queried or shown
    local orig_load = WordReview.loadHistory
    WordReview.loadHistory = function()
        return { words = {} }
    end
    T.eq(WordReview:pickWordToReview(p), nil, "no random fallback when nothing is saved")
    WordReview:maybeShowReview(p, "open")
    T.eq(queried_dicts, nil, "no startSdcv call when nothing is saved")
    T.eq(shown_word, nil, "no popup when nothing is saved")

    -- With a saved word, only the active preset dictionary is queried
    WordReview.loadHistory = function()
        return { words = { hello = { word = "hello", count = 1 } } }
    end
    WordReview:maybeShowReview(p, "open")
    T.check(queried_dicts ~= nil, "startSdcv invoked when a saved word exists")
    T.eq(#queried_dicts, 1, "only active preset dictionary queried")
    T.eq(queried_dicts[1], "Zeta Mono", "active preset dictionary passed to startSdcv")
    T.eq(shown_word, "hello", "review popup displayed")

    -- When active preset has 0 enabled dicts, maybeShowReview skips startSdcv
    queried_dicts = nil
    shown_word = nil
    rd.enabled_dict_names = {}
    WordReview:maybeShowReview(p, "open")
    T.eq(queried_dicts, nil, "no lookup when 0 dicts enabled")
    T.eq(shown_word, nil, "no popup when 0 dicts enabled")

    -- Toggling open off prevents review even with saved words
    rd.enabled_dict_names = { "Zeta Mono" }
    WordReview:setEnabledOnOpen(false)
    T.eq(WordReview:isEnabledOnOpen(), false, "WordReview on-open can be disabled")
    WordReview:maybeShowReview(p, "open")
    T.eq(queried_dicts, nil, "no lookup when on-open disabled")
    WordReview.loadHistory = orig_load
end

T.finish("test_presets")
