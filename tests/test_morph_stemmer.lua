--[[--
Tests for modules/morph_stemmer.lua and its on-miss integration in
modules/fastdict.lua:
  1. All 6 languages (it, es, pt, fr, de, en).
  2. Proper-noun false-positive protection (Kalle, Rowena, Bertone).
  3. Language normalization and gating (doc_props.language -> .ifo lang fallback).
  4. FastDict rawSdcv hook:
     - Direct hit does 0 extra lookups (0ms overhead).
     - Total miss triggers morph stemmer on-miss and stops at first hit.
     - Capitalized proper nouns are NOT turned into false lemmas.
     - Hook closure does not capture a per-document FloatingDictionary `self`.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local Morph = dofile(T.plugin .. "/modules/morph_stemmer.lua")

local function has(list, target)
    for _, v in ipairs(list) do
        if v == target then
            return true
        end
    end
    return false
end

-- 1. Language normalization
T.check(Morph.normalizeLang("it") == "it", "normalize it")
T.check(Morph.normalizeLang("it-IT") == "it", "normalize it-IT")
T.check(Morph.normalizeLang("Italiano") == "it", "normalize Italiano")
T.check(Morph.normalizeLang("es_ES") == "es", "normalize es_ES")
T.check(Morph.normalizeLang("espa\195\177ol") == "es", "normalize español")
T.check(Morph.normalizeLang("pt-BR") == "pt", "normalize pt-BR")
T.check(Morph.normalizeLang("fr-FR") == "fr", "normalize fr-FR")
T.check(Morph.normalizeLang("de-DE") == "de", "normalize de-DE")
T.check(Morph.normalizeLang("English") == "en", "normalize English")
T.check(Morph.normalizeLang("ja") == nil, "unsupported ja -> nil")
T.check(Morph.normalizeLang("") == nil, "empty lang -> nil")

-- 2. Italian
local it_tenendosi = Morph.candidates("tenendosi", "it")
T.check(has(it_tenendosi, "tenendo") and has(it_tenendosi, "tenere"), "it: tenendosi -> tenendo, tenere")
T.check(#it_tenendosi <= 5, "it: tenendosi <= 5 candidates")

local it_guardandolo = Morph.candidates("guardandolo", "it")
T.check(has(it_guardandolo, "guardando") and has(it_guardandolo, "guardare"), "it: guardandolo -> guardando, guardare")

local it_alzandosi = Morph.candidates("alzandosi", "it")
T.check(has(it_alzandosi, "alzando") and has(it_alzandosi, "alzare"), "it: alzandosi -> alzando, alzare")

local it_tenerlo = Morph.candidates("tenerlo", "it")
T.check(has(it_tenerlo, "tenere"), "it: tenerlo -> tenere")

local it_vederci = Morph.candidates("vederci", "it")
T.check(has(it_vederci, "vedere"), "it: vederci -> vedere")

local it_dirgli = Morph.candidates("dirgli", "it")
T.check(has(it_dirgli, "dire"), "it: dirgli -> dire")

local it_farlo = Morph.candidates("farlo", "it")
T.check(has(it_farlo, "fare"), "it: farlo -> fare")

local it_darlo = Morph.candidates("darlo", "it")
T.check(has(it_darlo, "dare"), "it: darlo -> dare")

local it_porlo = Morph.candidates("porlo", "it")
T.check(has(it_porlo, "porre"), "it: porlo -> porre")

local it_cap_tenendosi = Morph.candidates("Tenendosi", "it")
T.check(has(it_cap_tenendosi, "tenere"), "it: capitalized Tenendosi still resolves unambiguous gerund+enclitic")

local it_double = Morph.candidates("dandoglielo", "it")
T.check(has(it_double, "dando"), "it: double enclitic dandoglielo -> dando")

-- 3. Spanish
local es_mirandolo = Morph.candidates("mir\195\161ndolo", "es")
T.check(has(es_mirandolo, "mirando") and has(es_mirandolo, "mirar"), "es: mirándolo -> mirando, mirar")

local es_decirselo = Morph.candidates("dec\195\173rselo", "es")
T.check(has(es_decirselo, "decir"), "es: decírselo -> decir")

local es_levantarse = Morph.candidates("levantarse", "es")
T.check(has(es_levantarse, "levantar"), "es: levantarse -> levantar")

-- 4. Portuguese
local pt_fazelo = Morph.candidates("faz\195\170-lo", "pt")
T.check(has(pt_fazelo, "fazer"), "pt: fazê-lo -> fazer")

local pt_dizendo = Morph.candidates("dizendo-lhe", "pt")
T.check(has(pt_dizendo, "dizendo") and has(pt_dizendo, "dizer"), "pt: dizendo-lhe -> dizendo, dizer")

local pt_plural = Morph.candidates("a\195\167\195\181es", "pt") -- ações
T.check(has(pt_plural, "a\195\167\195\163o"), "pt: ações -> ação")

-- 5. French
local fr_allees = Morph.candidates("all\195\169es", "fr")
T.check(has(fr_allees, "aller"), "fr: allées -> aller")

local fr_parlaient = Morph.candidates("parlaient", "fr")
T.check(has(fr_parlaient, "parler"), "fr: parlaient -> parler")

local fr_elision = Morph.candidates("l\226\128\153arbre", "fr")
T.check(has(fr_elision, "arbre"), "fr: l’arbre -> arbre")

local fr_journaux = Morph.candidates("journaux", "fr")
T.check(has(fr_journaux, "journal"), "fr: journaux -> journal")

local fr_heureuse = Morph.candidates("heureuse", "fr")
T.check(has(fr_heureuse, "heureux"), "fr: heureuse -> heureux")

-- 6. German
local de_gemacht = Morph.candidates("gemacht", "de")
T.check(has(de_gemacht, "machen"), "de: gemacht -> machen")

local de_gesehen = Morph.candidates("gesehen", "de")
T.check(has(de_gesehen, "sehen"), "de: gesehen -> sehen")

local de_spielte = Morph.candidates("spielte", "de")
T.check(has(de_spielte, "spielen"), "de: spielte -> spielen")

local de_grosses = Morph.candidates("gro\195\159es", "de") -- großes
T.check(has(de_grosses, "gro\195\159"), "de: großes -> groß")

-- 7. English
local en_running = Morph.candidates("running", "en")
T.check(en_running[1] == "run", "en: running -> run first")

local en_studied = Morph.candidates("studied", "en")
T.check(has(en_studied, "study"), "en: studied -> study")

local en_cities = Morph.candidates("cities", "en")
T.check(has(en_cities, "city"), "en: cities -> city")

local en_liked = Morph.candidates("liked", "en")
T.check(has(en_liked, "like"), "en: liked -> like")

local en_making = Morph.candidates("making", "en")
T.check(has(en_making, "make"), "en: making -> make")

local en_stopped = Morph.candidates("stopped", "en")
T.check(en_stopped[1] == "stop", "en: stopped -> stop first")

-- 8. Proper nouns & gating
for _, lang in ipairs({ "it", "es", "pt", "fr", "de", "en" }) do
    T.check(#Morph.candidates("Kalle", lang) == 0, lang .. ": Kalle produces 0 candidates")
    T.check(#Morph.candidates("Rowena", lang) == 0, lang .. ": Rowena produces 0 candidates")
    T.check(#Morph.candidates("Bertone", lang) == 0, lang .. ": Bertone produces 0 candidates")
end

-- Language gating: Italian word under English mode must NOT produce Italian enclitic candidates
T.check(not has(Morph.candidates("tenendosi", "en"), "tenere"), "en gating skips Italian rules for tenendosi")
T.check(#Morph.candidates("tenendosi", "ja") == 0, "unsupported lang produces 0 candidates")
T.check(#Morph.candidates("two words", "it") == 0, "phrase produces 0 candidates")
T.check(#Morph.candidates("/regex", "it") == 0, "special syntax produces 0 candidates")
T.check(#Morph.candidates("casa", "it") == 0, "short word (< 5 chars) produces 0 candidates")

-- 9. Integration with modules/fastdict.lua rawSdcv hook
local noop = function() end
package.loaded["datastorage"] = { getDataDir = function() return "/tmp" end }
package.loaded["ffi/util"] = {
    template = function(s) return s end,
    runInSubProcess = noop,
    isSubProcessDone = function() return true end,
}
package.loaded["ui/uimanager"] = {
    scheduleIn = noop,
    nextTick = noop,
    show = noop,
    close = noop,
    forceRePaint = noop,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function() return nil end,
}
package.loaded["logger"] = { dbg = noop, info = noop, warn = noop }
package.loaded["util"] = {
    makePath = noop,
    splitFilePathName = function(p) return p:match("^(.*[/\\])") or "" end,
}
G_reader_settings = {
    readSetting = noop,
    nilOrTrue = function() return true end,
    saveSetting = noop,
}

local function load(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = load

local lookup_calls = {}
local fake_dict = {
    ["casa"] = { { dict = "IT Dict", word = "casa", definition = "home" } },
    ["tenere"] = { { dict = "IT Dict", word = "tenere", definition = "to hold" } },
    ["berto"] = { { dict = "IT Dict", word = "berto", definition = "FALSE POSITIVE" } },
}
local fake_dict_obj = { info = { lang = "it-it" } }

package.loaded["floatingdictionary.dictzip"] = {}
package.loaded["floatingdictionary.stardict"] = {}
package.loaded["floatingdictionary.engine"] = {
    new = function()
        return {
            by_name = { ["IT Dict"] = fake_dict_obj },
            dicts = { fake_dict_obj },
            has_pending_builds = function() return false end,
            lookup_words = function(_, words)
                local out = {}
                for i, w in ipairs(words) do
                    lookup_calls[#lookup_calls + 1] = w
                    out[i] = fake_dict[w] or {}
                end
                return out
            end,
        }
    end,
}

local FakeRD = {
    rawSdcv = function()
        error("orig_rawSdcv should not be called in FastDict morph tests")
    end,
}

local plugin = { ui = { dictionary = { class = FakeRD } } }
load("modules/fastdict").attach(plugin)
plugin:patchFastDict()

-- Verify rawSdcv closure does not capture `plugin` (no memory leak on doc close).
local captures_plugin = false
for i = 1, 50 do
    local name, val = debug.getupvalue(FakeRD.rawSdcv, i)
    if not name then
        break
    end
    if val == plugin then
        captures_plugin = true
    end
end
T.check(not captures_plugin, "rawSdcv hook does not capture FloatingDictionary self")

-- Direct hit: 0 extra lookups
lookup_calls = {}
local rd_it = { data_dir = "/tmp", ui = { doc_props = { language = "it-IT" } } }
local _, hit_res = FakeRD.rawSdcv(rd_it, { "casa" }, { "IT Dict" }, false, false)
T.check(#lookup_calls == 1 and lookup_calls[1] == "casa", "direct hit performs exactly 1 lookup")
T.check(hit_res[1][1].word == "casa", "direct hit returns casa")

-- On-miss Italian enclitic with doc_props.language: stops at first hit ("tenere")
lookup_calls = {}
local _, morph_res = FakeRD.rawSdcv(rd_it, { "tenendosi" }, { "IT Dict" }, false, false)
T.check(morph_res[1][1] and morph_res[1][1].word == "tenere", "on-miss tenendosi resolves to tenere")
T.check(#lookup_calls == 3 and lookup_calls[1] == "tenendosi" and lookup_calls[2] == "tenendo" and lookup_calls[3] == "tenere",
    "stops at first hit without trying tenersi")

-- Fallback to .ifo lang when doc_props.language is missing
lookup_calls = {}
local rd_no_doc_lang = { data_dir = "/tmp", ui = { doc_props = {} } }
local _, ifo_res = FakeRD.rawSdcv(rd_no_doc_lang, { "tenendosi" }, { "IT Dict" }, false, false)
T.check(ifo_res[1][1] and ifo_res[1][1].word == "tenere", "falls back to .ifo lang when doc_props.language missing")

-- Capitalized proper noun Bertone must NOT resolve to fake entry "berto"
-- even though startSdcv passes { "Bertone", "bertone" }
lookup_calls = {}
local _, bertone_res = FakeRD.rawSdcv(rd_it, { "Bertone", "bertone" }, { "IT Dict" }, false, false)
T.check(#bertone_res[1] == 0 and #bertone_res[2] == 0, "capitalized Bertone does not false-positive to berto")
T.check(#lookup_calls == 2, "Bertone triggers 0 extra stemmer lookups")

-- English book gating: tenendosi must NOT invoke Italian stemmer
lookup_calls = {}
local rd_en = { data_dir = "/tmp", ui = { doc_props = { language = "en-US" } } }
local _, en_gated = FakeRD.rawSdcv(rd_en, { "tenendosi" }, { "IT Dict" }, false, false)
T.check(#en_gated[1] == 0 and #lookup_calls == 1, "en doc_props gates out Italian stemming")

T.finish("test_morph_stemmer")
