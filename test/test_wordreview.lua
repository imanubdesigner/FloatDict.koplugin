-- Standalone regression tests for WordReview randomization and mastered filtering.
-- Usage: luajit test/test_wordreview.lua

local function noop() end
local stub_mt = { __index = function() return noop end }

local modules = {
	["device"] = { screen = { scaleBySize = function(_, n) return n end } },
	["ui/size"] = { border = { thin = 1 } },
	["ffi/blitbuffer"] = { COLOR_GRAY = 1, COLOR_BLACK = 2 },
	["ui/widget/container/inputcontainer"] = { extend = function(_, t) return t end },
	["ffi/util"] = { template = function(s) return s end },
	["l10n"] = { gettext = function(s) return s end },
}

table.insert(package.loaders, 1, function(name)
	if modules[name] then
		return function() return modules[name] end
	end
	if name == "wordreview" then
		return nil
	end
	return function() return setmetatable({}, stub_mt) end
end)

local seed_calls = {}
local orig_randomseed = math.randomseed
math.randomseed = function(seed)
	table.insert(seed_calls, seed)
	return orig_randomseed(seed)
end

local WordReview = dofile("wordreview.lua")
math.randomseed = orig_randomseed

assert(#seed_calls >= 1, "expected math.randomseed to be called on module load")
assert(type(seed_calls[1]) == "number", "expected numeric seed")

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
	assert(entry ~= nil, "expected a pending entry for roll " .. r)
	assert(not entry.mastered, "pickFromHistory returned mastered entry: " .. tostring(key))
	assert(key == "beta" or key == "gamma", "unexpected key: " .. tostring(key))
end
math.random = orig_random

local all_mastered = {
	words = {
		alpha = { word = "alpha", count = 5, mastered = true },
		beta = { word = "beta", count = 2, mastered = true },
	},
}
assert(WordReview:pickFromHistory(all_mastered) == nil, "expected nil when all entries are mastered")

io.write("PASS test_wordreview\n")
