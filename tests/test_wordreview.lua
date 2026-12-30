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

-- 7. O(1) random-seek fallback lookup (.idx > 8 KiB) + cached .ifo index scan
do
    local tmp_dir = "/tmp/floatdict_wr_idx_test_" .. tostring(math.random(100000, 999999))
    local small_dir = tmp_dir .. "/small"
    local large_dir = tmp_dir .. "/large"
    os.execute('mkdir -p "' .. small_dir .. '" "' .. large_dir .. '"')

    local function writeIdx(dir, bookname, count)
        local ifo = assert(io.open(dir .. "/d.ifo", "wb"))
        ifo:write("StarDict's dict ifo file\nbookname=" .. bookname .. "\nwordcount=" .. count .. "\n")
        ifo:close()
        local idx = assert(io.open(dir .. "/d.idx", "wb"))
        local tail = "\0\0\0\0\1\0\0\0\12" -- NUL terminator + 4-byte offset + 4-byte size (with NUL bytes)
        for i = 1, count do
            idx:write("word_" .. string.format("%04d", i) .. tail)
        end
        idx:close()
        return dir .. "/d.idx"
    end

    local small_idx = writeIdx(small_dir, "SmallDict", 10)
    local large_idx = writeIdx(large_dir, "LargeDict", 1200) -- > 20 KiB (> 8 KiB threshold)

    local dir_scans = 0
    local lfs_mod = package.loaded["libs/libkoreader-lfs"]
    local orig_attr, orig_dir = lfs_mod.attributes, lfs_mod.dir
    local files = {
        [small_dir .. "/d.ifo"] = true,
        [small_idx] = true,
        [large_dir .. "/d.ifo"] = true,
        [large_idx] = true,
    }
    local sizes = {}
    for p in pairs(files) do
        local d = T.readFile(p)
        sizes[p] = d and #d or 0
    end
    lfs_mod.attributes = function(p, field)
        local mode = nil
        if p == small_dir or p == large_dir then
            mode = "directory"
        elseif files[p] then
            mode = "file"
        end
        if not mode then return nil end
        if field == "mode" then return mode end
        if field == "size" then return sizes[p] or 0 end
        if field == "modification" then return 12345 end
        return { mode = mode, size = sizes[p] or 0, modification = 12345 }
    end
    lfs_mod.dir = function(p)
        dir_scans = dir_scans + 1
        local list = (p == small_dir or p == large_dir) and { "d.ifo", "d.idx" } or {}
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end

    local function make_fb_plugin(dir, name)
        return {
            ui = { dictionary = { data_dir = dir } },
            getActiveDictionaryNames = function() return { name } end,
        }
    end

    local s_pick = WordReview:pickFallbackWord(make_fb_plugin(small_dir, "SmallDict"))
    T.check(s_pick and s_pick.word and s_pick.word:match("^word_%d%d%d%d$") ~= nil,
        "small .idx fallback returns a valid headword")

    dir_scans = 0
    local l_pick1 = WordReview:pickFallbackWord(make_fb_plugin(large_dir, "LargeDict"))
    T.check(l_pick1 and l_pick1.word and l_pick1.word:match("^word_%d%d%d%d$") ~= nil,
        "large .idx (>8 KiB) random-seek fallback returns a valid headword despite NUL tails")
    T.check(dir_scans == 1, "large .idx fallback scans data_dir only once (got " .. dir_scans .. ")")

    local l_pick2 = WordReview:pickFallbackWord(make_fb_plugin(large_dir, "LargeDict"))
    T.check(l_pick2 and l_pick2.word and l_pick2.word:match("^word_%d%d%d%d$") ~= nil,
        "second large .idx fallback returns a valid headword")
    T.check(dir_scans == 1, "cached .ifo index avoids rescanning data_dir on second call (got " .. dir_scans .. ")")

    lfs_mod.attributes, lfs_mod.dir = orig_attr, orig_dir
    T.rmrf(tmp_dir)
end

-- 8. FullScreenPanel refreshes with "ui" instead of "full" (Audit #7)
do
    local src = T.readFile(T.plugin .. "/wordreview.lua") or ""
    local show_body = src:match("function FullScreenPanel:onShow%(%)(.-)end") or ""
    local close_body = src:match("function FullScreenPanel:onCloseWidget%(%)(.-)end") or ""
    T.check(show_body:find('setDirty%(self, "ui"%)') ~= nil
        and show_body:find('"full"', 1, true) == nil,
        "FullScreenPanel:onShow uses 'ui' refresh instead of 'full'")
    T.check(close_body:find('setDirty%(nil, "ui"%)') ~= nil
        and close_body:find('"full"', 1, true) == nil,
        "FullScreenPanel:onCloseWidget uses 'ui' refresh instead of 'full'")
end

-- 9. Word Review pinned scope (P1 global persistence, menu toggle, lookupWord
--    explicit bypass, and pickFallbackWord preferring pinned dictionaries)
do
    T.eq(WordReview:isPinnedOnlyEnabled(), false,
        "WordReview:isPinnedOnlyEnabled defaults to false (All dictionaries)")
    WordReview:setPinnedOnlyEnabled(true)
    T.eq(WordReview:isPinnedOnlyEnabled(), true,
        "WordReview:setPinnedOnlyEnabled persists global true")

    local p_nopin = {
        getPinnedDictionaries = function() return {} end,
        hasVocabBuilder = function() return false end,
    }
    local p_pin = {
        getPinnedDictionaries = function() return { "PinnedDict" } end,
        hasVocabBuilder = function() return false end,
    }
    T.eq(WordReview:isPinnedOnlyActive(p_nopin), false,
        "isPinnedOnlyActive is false when book has 0 pinned dictionaries")
    T.eq(WordReview:isPinnedOnlyActive(p_pin), true,
        "isPinnedOnlyActive is true when enabled and book has pinned dictionaries")

    -- WordReview:genMenu includes the synchronized checkbox
    local menu = WordReview:genMenu(p_pin)
    local found_cb = nil
    for _, item in ipairs(menu) do
        if item.text == "Use only pinned dictionaries" then
            found_cb = item
        end
    end
    T.check(found_cb ~= nil and found_cb.checked_func() == true,
        "WordReview:genMenu exposes 'Use only pinned dictionaries' checkbox")
    found_cb.callback()
    T.eq(WordReview:isPinnedOnlyEnabled(), false,
        "toggling WordReview menu checkbox updates global setting")
    T.eq(found_cb.checked_func(), false, "checkbox reflects updated false state")

    -- WordReview:lookupWord sets _floatingdictionary_explicit_dict_lookup and restores it even on error
    local seen_explicit = nil
    local seen_dicts = nil
    local fake_rd = {
        lookup_progress_msg = "msg",
        startSdcv = function(self_rd, _word, dicts)
            seen_explicit = self_rd._floatingdictionary_explicit_dict_lookup
            seen_dicts = dicts
            return { { dict = dicts[1], word = "test", definition = "ok" } }
        end,
    }
    local fake_plugin = {
        ui = { dictionary = fake_rd },
        getWordReviewDictionaryNames = function(_, _rd, pinned_only)
            return pinned_only and { "PinnedDict" } or { "PinnedDict", "GlobalDict" }
        end,
    }
    local ok, res = WordReview:lookupWord(fake_plugin, "test", false)
    T.eq(ok, true, "lookupWord succeeds in All mode")
    T.eq(seen_explicit, true, "lookupWord sets explicit bypass flag during startSdcv")
    T.eq(fake_rd._floatingdictionary_explicit_dict_lookup, nil, "lookupWord restores explicit flag")
    T.eq(fake_rd.lookup_progress_msg, "msg", "lookupWord restores lookup_progress_msg")
    T.eq(#seen_dicts, 2, "lookupWord queries all active + pinned dicts when pinned_only=false")
    T.eq(#res, 1)

    -- Error path still restores flags cleanly
    fake_rd.startSdcv = function() error("boom") end
    local ok_err = WordReview:lookupWord(fake_plugin, "test", true)
    T.eq(ok_err, false, "lookupWord returns false on sdcv error")
    T.eq(fake_rd._floatingdictionary_explicit_dict_lookup, nil, "explicit flag restored after error")
    T.eq(fake_rd.lookup_progress_msg, "msg", "lookup_progress_msg restored after error")

    -- pickFallbackWord prefers pinned dictionaries when >= 1 dict is pinned
    local tmp_dir2 = "/tmp/floatdict_wr_pin_fb_" .. tostring(math.random(100000, 999999))
    local pin_dir = tmp_dir2 .. "/dicts"
    os.execute('mkdir -p "' .. pin_dir .. '"')
    local function writeMiniDict(base, bookname, prefix)
        local f_ifo = assert(io.open(base .. ".ifo", "wb"))
        f_ifo:write("StarDict's dict ifo file\nversion=2.4.2\nbookname=" .. bookname .. "\n")
        f_ifo:close()
        local f_idx = assert(io.open(base .. ".idx", "wb"))
        for i = 1, 5 do
            f_idx:write(string.format("%s_%d\0\0\0\0\0\0\0\0\1", prefix, i))
        end
        f_idx:close()
    end
    writeMiniDict(pin_dir .. "/global", "GlobalEnglish", "eng")
    writeMiniDict(pin_dir .. "/pinned", "PinnedItalian", "ita")

    local lfs_mod = package.loaded["libs/libkoreader-lfs"]
    local orig_attr, orig_dir = lfs_mod.attributes, lfs_mod.dir
    local file_map = {
        [pin_dir .. "/global.ifo"] = true,
        [pin_dir .. "/global.idx"] = true,
        [pin_dir .. "/pinned.ifo"] = true,
        [pin_dir .. "/pinned.idx"] = true,
    }
    lfs_mod.attributes = function(p, field)
        local mode = (p == pin_dir) and "directory" or (file_map[p] and "file" or nil)
        if not mode then return nil end
        local sz = 0
        if mode == "file" then
            local d = T.readFile(p)
            sz = d and #d or 0
        end
        if field == "mode" then return mode end
        if field == "size" then return sz end
        if field == "modification" then return 99999 end
        return { mode = mode, size = sz, modification = 99999 }
    end
    lfs_mod.dir = function(p)
        local list = (p == pin_dir)
            and { "global.ifo", "global.idx", "pinned.ifo", "pinned.idx" }
            or {}
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end

    local pin_fb_plugin = {
        ui = { dictionary = { data_dir = pin_dir } },
        getPinnedDictionaries = function() return { "PinnedItalian" } end,
        getWordReviewDictionaryNames = function(_, _rd, pinned_only)
            return pinned_only and { "PinnedItalian" } or { "GlobalEnglish", "PinnedItalian" }
        end,
    }
    local picked = WordReview:pickFallbackWord(pin_fb_plugin)
    T.check(picked ~= nil and picked.word:match("^ita_%d$") ~= nil,
        "pickFallbackWord samples from pinned dictionary first even when Word Review scope is All")

    -- If pinned dict has no usable .idx and Word Review is All, falls back to global active dicts
    local fallback_plugin = {
        ui = { dictionary = { data_dir = pin_dir } },
        getPinnedDictionaries = function() return { "MissingOrCompressedDict" } end,
        getWordReviewDictionaryNames = function(_, _rd, pinned_only)
            return pinned_only and { "MissingOrCompressedDict" } or { "GlobalEnglish" }
        end,
    }
    local picked_fb = WordReview:pickFallbackWord(fallback_plugin)
    T.check(picked_fb ~= nil and picked_fb.word:match("^eng_%d$") ~= nil,
        "pickFallbackWord falls back to active dicts when pinned dict has no uncompressed .idx")

    lfs_mod.attributes, lfs_mod.dir = orig_attr, orig_dir
    T.rmrf(tmp_dir2)
end

-- 7. Flashcards HTML definition normalization (FreeDict/WikDict/Wiktionary)
do
    T.eq(WordReview.stripHtml(nil), "", "stripHtml handles nil")
    T.eq(WordReview.stripHtml(""), "", "stripHtml handles empty string")
    T.eq(
        WordReview.stripHtml("<div>noun</div><div>father</div><div>dad</div><div>daddy</div>"),
        "noun\nfather\ndad\ndaddy",
        "FreeDict/WikDict adjacent <div> blocks become newline-separated lines"
    )
    T.eq(
        WordReview.stripHtml("<DIV class=\"pos\">noun</DIV><ol><li><div>father</div></li><li><div>dad</div></li></ol>"),
        "noun\nfather\ndad",
        "nested uppercase/attribute block tags and <li> collapse cleanly without blank lines"
    )
    T.eq(
        WordReview.stripHtml("<p>First sense.</p><p>Second sense.</p>"),
        "First sense.\nSecond sense.",
        "paragraphs separate cleanly onto distinct lines"
    )
    T.eq(
        WordReview.stripHtml("Line one<br>Line two<br/><BR />Line three"),
        "Line one\nLine two\nLine three",
        "<br> variants convert to single newlines"
    )
    T.eq(
        WordReview.stripHtml("<table><tr><th>Term</th><th>Gloss</th></tr><tr><td>papa</td><td>father</td></tr></table>"),
        "Term Gloss\npapa father",
        "table cells separate by space and rows by newline"
    )
    T.eq(
        WordReview.stripHtml("<style>.pos { color: gray; }</style><div><b>un</b><i>believ</i>able</div><div>&nbsp;a &lt; b &amp; c &amp;lt; d&nbsp;</div>"),
        "unbelievable\na < b & c &lt; d",
        "strips <style>, keeps inline tags joined, decodes entities without double-unescaping"
    )
    T.eq(
        WordReview.stripHtml("<div>   </div><br/><br/>"),
        "",
        "whitespace-only HTML normalizes to empty string"
    )
end

-- 10. patchVocabBuilder skips multi-word auto-add while keeping single words and manual saves
do
    local ReaderPatches = dofile(T.plugin .. "/modules/reader_patches.lua")
    local saved_calls = {}
    local vb = {
        onWordLookedUp = function(_, word, title, is_manual)
            table.insert(saved_calls, { word = word, title = title, is_manual = is_manual })
        end,
    }
    local preview_enabled = true
    local fd_vb = {
        ui = { vocabbuilder = vb },
        isPreviewEnabled = function() return preview_enabled end,
    }
    ReaderPatches.attach(fd_vb)
    fd_vb:patchVocabBuilder()
    fd_vb:patchVocabBuilder() -- idempotent

    vb:onWordLookedUp("ofrenda", "GEB", nil)
    T.check(#saved_calls == 1 and saved_calls[1].word == "ofrenda",
        "single-word auto-add passes through to Vocabulary Builder")

    vb:onWordLookedUp("una creación bellísima", "GEB", nil)
    T.check(#saved_calls == 1,
        "multi-word phrase auto-add is skipped when FloatDict is enabled")

    vb:onWordLookedUp("una creación bellísima", "GEB", true)
    T.check(#saved_calls == 2 and saved_calls[2].is_manual == true,
        "explicit manual save (is_manual=true) still saves multi-word phrases")

    preview_enabled = false
    vb:onWordLookedUp("dos palabras", "GEB", nil)
    T.check(#saved_calls == 3 and saved_calls[3].word == "dos palabras",
        "multi-word auto-add passes through untouched when FloatDict is disabled")

    -- KOReader PluginLoader wraps every plugin's on* handler in a callable
    -- HandlerSandbox table on the prototype (type == "table", metatable __call).
    local sandbox_calls = {}
    local sandbox_handler = setmetatable({
        f = function(vb_self, word, title, is_manual)
            table.insert(sandbox_calls, {
                vb_self = vb_self,
                word = word,
                title = title,
                is_manual = is_manual,
            })
            return true
        end,
    }, {
        __call = function(sb, module, ...)
            return sb.f(module, ...)
        end,
    })
    local VocabProto = { onWordLookedUp = sandbox_handler }
    local vb_sandboxed = setmetatable({}, { __index = VocabProto })
    preview_enabled = true
    local fd_sb = {
        ui = { vocabbuilder = vb_sandboxed },
        isPreviewEnabled = function() return preview_enabled end,
    }
    ReaderPatches.attach(fd_sb)
    fd_sb:patchVocabBuilder()
    T.check(vb_sandboxed._floatingdictionary_vocab_patched == true,
        "patchVocabBuilder patches HandlerSandbox callable-table handlers from KOReader PluginLoader")
    T.check(fd_sb.original_vocab_onWordLookedUp_was_own == false,
        "patchVocabBuilder tracks prototype-inherited onWordLookedUp cleanly")

    local ret_single = vb_sandboxed:onWordLookedUp("Bucle", "Gödel, Escher, Bach", nil)
    T.check(ret_single == true and #sandbox_calls == 1 and sandbox_calls[1].vb_self == vb_sandboxed
        and sandbox_calls[1].word == "Bucle",
        "single-word lookup delegates through HandlerSandbox with vb_self intact")

    local ret_phrase = vb_sandboxed:onWordLookedUp(
        "Gödel, de un Bucle Extraño en los sistemas matemáticos tiene su origen en intuiciones simples",
        "Gödel, Escher, Bach", nil)
    T.check(ret_phrase == nil and #sandbox_calls == 1,
        "multi-word sentence auto-add is skipped even when onWordLookedUp is a HandlerSandbox table")

    local ret_manual = vb_sandboxed:onWordLookedUp("Bucles Extraños", "Gödel, Escher, Bach", true)
    T.check(ret_manual == true and #sandbox_calls == 2 and sandbox_calls[2].is_manual == true,
        "manual multi-word save still delegates through HandlerSandbox")

    -- Non-callable table without __call is safely ignored
    local vb_bad = { onWordLookedUp = {} }
    local fd_bad = {
        ui = { vocabbuilder = vb_bad },
        isPreviewEnabled = function() return true end,
    }
    ReaderPatches.attach(fd_bad)
    fd_bad:patchVocabBuilder()
    T.check(vb_bad._floatingdictionary_vocab_patched == nil,
        "non-callable table onWordLookedUp is ignored safely")
end

T.finish("test_wordreview")
