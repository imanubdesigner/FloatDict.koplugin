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

T.finish("test_wordreview")
