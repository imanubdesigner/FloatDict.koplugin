--[[--
Regression tests for wordreview.lua: the random generator is seeded when the
module loads, and words marked as mastered are never picked for review.

wordreview.lua pulls in dozens of KOReader widgets that are irrelevant to the
logic under test. The ones it needs at load time are real stubs in kostubs/;
every other module is answered by a no-op proxy appended to package.loaders.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local function noop() end
local proxy_mt = { __index = function() return noop end }

-- last resort: runs only when neither kostubs nor the plugin provide the module
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

-- 1. the PRNG is seeded once, when the module loads
local seed_calls = {}
local orig_randomseed = math.randomseed
math.randomseed = function(seed)
    table.insert(seed_calls, seed)
    return orig_randomseed(seed)
end

package.loaded["dump"] = function(t)
    local parts = {}
    for k in pairs((t and t.words) or {}) do
        parts[#parts + 1] = k
    end
    return "{ words = { " .. table.concat(parts, ", ") .. " } }"
end

local WordReview = dofile(T.plugin .. "/wordreview.lua")
math.randomseed = orig_randomseed

T.check(#seed_calls >= 1, "math.randomseed is called on module load")
T.check(type(seed_calls[1]) == "number", "the seed is numeric")

-- 2. mastered words are never picked
local history = {
    words = {
        alpha = { word = "alpha", count = 100, mastered = true },
        beta = { word = "beta", count = 1, mastered = false },
        gamma = { word = "gamma", count = 1 },
    },
}

local orig_random = math.random
local rolls = { 0.0, 0.01, 0.25, 0.49, 0.5, 0.75, 0.99, 0.999999 }
for _, r in ipairs(rolls) do
    math.random = function() return r end
    local entry, key = WordReview:pickFromHistory(history)
    T.check(entry ~= nil, "a pending entry exists for roll " .. r)
    T.check(entry and not entry.mastered, "mastered entry returned for roll " .. r)
    T.check(key == "beta" or key == "gamma", "unexpected key: " .. tostring(key))
end
math.random = orig_random

-- 3. nothing left to review when every word is mastered
local all_mastered = {
    words = {
        alpha = { word = "alpha", count = 5, mastered = true },
        beta = { word = "beta", count = 2, mastered = true },
    },
}
T.check(WordReview:pickFromHistory(all_mastered) == nil,
    "nil when every entry is mastered")

-- 4. Vocabulary Builder detection matches KOReader's ui.vocabbuilder registration
package.loaded["ui/event"] = {
    new = function(_, name, ...)
        return { name = name, args = { ... } }
    end,
}
local Actions = dofile(T.plugin .. "/modules/actions.lua")
local FD = {}
Actions.attach(FD)

local function make_fd(ui)
    return setmetatable({ ui = ui }, { __index = FD })
end

T.check(make_fd(nil):hasVocabBuilder() == false, "false when ui is nil")
T.check(make_fd({}):hasVocabBuilder() == false, "false when vocabbuilder not loaded")
T.check(make_fd({ vocabbuilder = {} }):hasVocabBuilder() == true,
    "true when KOReader registers ui.vocabbuilder")
T.check(make_fd({ vocabulary_builder = {} }):hasVocabBuilder() == true,
    "true on legacy ui.vocabulary_builder fallback")

local fired
local fd_with_vb = make_fd({
    vocabbuilder = {},
    doc_props = { display_title = "Test Book" },
    handleEvent = function(_, ev) fired = ev end,
})
T.check(fd_with_vb:mirrorWordToVocabBuilder("serendipity") == true,
    "mirrorWordToVocabBuilder succeeds with ui.vocabbuilder")
T.check(fired and fired.name == "WordLookedUp"
    and fired.args[1] == "serendipity"
    and fired.args[2] == "Test Book"
    and fired.args[3] == true,
    "mirrorWordToVocabBuilder emits manual WordLookedUp event")
T.check(make_fd({}):mirrorWordToVocabBuilder("serendipity") == false,
    "mirrorWordToVocabBuilder returns false without vocabbuilder")

-- 5. Opt-in auto-save of looked-up words into Word Review (off by default)
local wr_settings = {}
G_reader_settings = {
    readSetting = function(_, k) return wr_settings[k] end,
    saveSetting = function(_, k, v) wr_settings[k] = v end,
    isTrue = function(_, k) return wr_settings[k] == true end,
    nilOrTrue = function(_, k) return wr_settings[k] == nil or wr_settings[k] == true end,
}

T.check(WordReview:isAutoSaveEnabled() == false,
    "WordReview auto-save is off by default")

local recorded = {}
local orig_recordLookup = WordReview.recordLookup
-- Actions loaded WordReview via package.loaded["floatingdictionary.wordreview"]
local loaded_wr = package.loaded["floatingdictionary.wordreview"] or WordReview
local orig_loaded_record = loaded_wr.recordLookup
local function hookRecord(fn)
    WordReview.recordLookup = fn
    loaded_wr.recordLookup = fn
end
hookRecord(function(_, _, w, ctx)
    table.insert(recorded, { word = w, context = ctx })
end)

local vb_events = 0
local fd_auto = make_fd({
    vocabbuilder = {},
    doc_props = { display_title = "Solenoide" },
    handleEvent = function() vb_events = vb_events + 1 end,
})
fd_auto.getResolvedLookupWord = function(_, _word, results)
    return results and results[1] and results[1].word or _word
end
fd_auto.getSelectionContext = function(_, w)
    return "context around " .. w
end

local real_results = { { word = "informe", dict = "RAE", definition = "Noticia" } }
local empty_results = { { word = "xyz", dict = "Not available", definition = "No results.", no_result = true } }

T.check(fd_auto:maybeAutoSaveLookup("informes", real_results, true) == false,
    "maybeAutoSaveLookup does nothing while setting is off")
T.check(#recorded == 0, "nothing recorded while auto-save is off")

WordReview:setAutoSaveEnabled(true)
T.check(WordReview:isAutoSaveEnabled() == true, "setAutoSaveEnabled(true) enables auto-save")

T.check(fd_auto:maybeAutoSaveLookup("xyz", empty_results, true) == false,
    "maybeAutoSaveLookup skips no_result placeholders")
T.check(#recorded == 0, "no_result lookup is not recorded")

fd_auto.ui.vocabbuilder.widget = {}
T.check(fd_auto:maybeAutoSaveLookup("informes", real_results, true) == false,
    "maybeAutoSaveLookup skips lookups from inside Vocabulary Builder review screen")
fd_auto.ui.vocabbuilder.widget = nil

T.check(fd_auto:maybeAutoSaveLookup("informes", real_results, true) == true,
    "maybeAutoSaveLookup records real root lookup when enabled")
T.check(#recorded == 1 and recorded[1].word == "informe"
    and recorded[1].context == "context around informe",
    "root auto-save stores resolved headword with book context")
T.check(vb_events == 0,
    "auto-save to Word Review does not mirror WordLookedUp to Vocabulary Builder")

T.check(fd_auto:maybeAutoSaveLookup("noticia", { { word = "noticia", dict = "RAE", definition = "Info" } }, false) == true,
    "maybeAutoSaveLookup records cascaded lookup when enabled")
T.check(#recorded == 2 and recorded[2].word == "noticia" and recorded[2].context == nil,
    "cascaded auto-save omits root book context")

-- Verify menu entry toggles setting
local menu = WordReview:genMenu(fd_auto)
local auto_item
for _, item in ipairs(menu) do
    if item.text == "Auto-save looked-up words" then
        auto_item = item
        break
    end
end
T.check(auto_item ~= nil, "WordReview:genMenu includes Auto-save looked-up words entry")
T.check(auto_item and auto_item.checked_func() == true, "menu item reflects enabled state")
auto_item.callback()
T.check(WordReview:isAutoSaveEnabled() == false and auto_item.checked_func() == false,
    "menu callback toggles auto-save back off")

WordReview.recordLookup = orig_recordLookup
loaded_wr.recordLookup = orig_loaded_record

-- 6. Safe FAT/vfat replace in saveHistoryToPath (overwrite + rollback)
do
    local tmp_dir = "/tmp/floatdict_wr_test_" .. tostring(math.random(100000, 999999))
    os.execute('mkdir -p "' .. tmp_dir .. '"')
    local hist_path = tmp_dir .. "/wordreview_history.lua"
    local orig_rename = os.rename
    local orig_lfs_attr = package.loaded["libs/libkoreader-lfs"].attributes
    package.loaded["libs/libkoreader-lfs"].attributes = function(p, field)
        if field == "mode" then
            if p == tmp_dir then return "directory" end
            return T.fileExists(p) and "file" or nil
        end
        return orig_lfs_attr and orig_lfs_attr(p, field) or nil
    end

    T.check(WordReview:saveHistoryToPath(hist_path, { words = { first = { word = "first", count = 1 } } }) == true,
        "initial saveHistoryToPath succeeds")
    T.check(T.contains(T.readFile(hist_path), "first"), "initial history file written")

    -- Simulate FAT/vfat refusing to overwrite an existing destination directly.
    os.rename = function(src, dst)
        if dst == hist_path and T.fileExists(dst) then
            return nil, "exists"
        end
        return orig_rename(src, dst)
    end
    T.check(WordReview:saveHistoryToPath(hist_path, { words = { second = { word = "second", count = 2 } } }) == true,
        "saveHistoryToPath overwrites existing file on FAT/vfat rename error")
    T.check(T.contains(T.readFile(hist_path), "second"), "updated history file written via backup swap")
    T.check(not T.fileExists(hist_path .. ".bak") and not T.fileExists(hist_path .. ".tmp"),
        "no leftover .bak or .tmp after FAT/vfat swap")

    -- Simulate failure on the second rename (tmp -> path) and verify rollback preserves previous file.
    os.rename = function(src, dst)
        if dst == hist_path and src == hist_path .. ".tmp" then
            return nil, "simulated failure"
        end
        return orig_rename(src, dst)
    end
    T.check(WordReview:saveHistoryToPath(hist_path, { words = { third = { word = "third", count = 3 } } }) == false,
        "saveHistoryToPath returns false when second rename fails")
    T.check(T.contains(T.readFile(hist_path), "second"),
        "previous history file restored intact after failed replace")
    T.check(not T.fileExists(hist_path .. ".bak") and not T.fileExists(hist_path .. ".tmp"),
        "no leftover .bak or .tmp after rollback")

    os.rename = orig_rename
    package.loaded["libs/libkoreader-lfs"].attributes = orig_lfs_attr
    T.rmrf(tmp_dir)
end

T.finish("test_wordreview")
