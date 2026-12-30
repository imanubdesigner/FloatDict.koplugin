--[[--
Unit tests for issue #24 X-Ray integration:
  - XRayBridge safely ignores missing / destroyed / disabled xray.koplugin
  - Filters matches using isAutoPopupTargetMatch (and score >= 95 fallback)
  - Groups up to 3 matches into a single "X-Ray" XHTML card with <hr/>
  - Escapes HTML special characters (&, <, >, ") for XHTML safety
  - Preserves spoiler-safe helpers (getDisplayName, resolveEntityState, getUnlockedAliases)
  - reader_patches intercepts X-Ray-only lookups (no dictionary hit) and orders
    X-Ray before/after dictionaries without passing _is_xray to auto-save
  - buildPreviewResults keeps X-Ray pinned even with custom Dictionary order
  - openNativeResult delegates to showResult (1 hit) or handleLookup (>1 hits)
  - Dictionary menu & Appearance menu organization match KOReader UX guidelines
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(n) return tostring(args[tonumber(n)] or "") end))
    end,
}

package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }
package.loaded["ui/uimanager"] = {
    show = function() end,
    close = function() end,
    scheduleIn = function() end,
    setDirty = function() end,
}
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
package.loaded["ui/size"] = {
    border = { thin = 1 },
    line = { thin = 1 },
    padding = { button = 4, default = 8 },
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 255,
    COLOR_BLACK = 0,
    COLOR_GRAY = 128,
    COLOR_DARK_GRAY = 64,
    COLOR_LIGHT_GRAY = 204,
    Color8 = function(v) return v end,
}
package.loaded["fontlist"] = {}
package.loaded["ui/widget/spinwidget"] = { new = function(_, o) return o end }
package.loaded["ui/widget/container/inputcontainer"] = {
    extend = function(_, t) t = t or {}; t.__index = t; return t end,
}

local function noop() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

local store = {}
G_reader_settings = {
    readSetting = function(_, k) return store[k] end,
    saveSetting = function(_, k, v) store[k] = v end,
    nilOrTrue = function(_, k) return store[k] ~= false end,
    isTrue = function(_, k) return store[k] == true end,
}

local PLUGIN_DIR = T.plugin .. "/"
package.loaded["floatingdictionary._require"] = function(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end

local C = package.loaded["floatingdictionary._require"]("modules/constants")
local XRayBridge = package.loaded["floatingdictionary._require"]("modules/xray_bridge")
local Preview = package.loaded["floatingdictionary._require"]("modules/preview")
local ReaderPatches = package.loaded["floatingdictionary._require"]("modules/reader_patches")
local AppearanceSettings = package.loaded["floatingdictionary._require"]("modules/appearance_settings")
local Actions = package.loaded["floatingdictionary._require"]("modules/actions")

-- 1. Safe guards when xray.koplugin is absent, destroyed, or disabled
do
    T.check(XRayBridge.isAvailable({ ui = {} }) == false, "unavailable when ui.xray missing")
    T.check(XRayBridge.lookupEntry({ ui = {} }, "Gandalf") == nil, "lookup returns nil when ui.xray missing")
    T.check(XRayBridge.isAvailable({ ui = { xray = { destroyed = true, lookup_manager = { lookupAll = function() return {} end } } } }) == false,
        "unavailable when xray.destroyed is true")
    T.check(XRayBridge.isAvailable({ ui = { xray = { xray_mode_enabled = false, lookup_manager = { lookupAll = function() return {} end } } } }) == false,
        "unavailable when xray_mode_enabled is false")
    -- Error inside lookupAll must not throw
    local crashing_xray = {
        lookup_manager = {
            lookupAll = function() error("boom") end,
        },
    }
    T.check(XRayBridge.lookupEntry({ ui = { xray = crashing_xray } }, "Gandalf") == nil,
        "pcall catches errors inside lookupAll cleanly")
end

-- 2. Single match: spoiler-safe state, display name, unlocked aliases, HTML escaping
local function makeStubXRay(candidates, opts)
    opts = opts or {}
    local calls = { show = 0, handle = 0 }
    local xray = {
        xray_mode_enabled = true,
        getDisplayName = function(_, item) return item._display_name or item.name end,
        resolveEntityState = function(_, item) return item._role or item.role, item._status or item.status, item._desc or item.description end,
        getUnlockedAliases = function(_, item) return item._unlocked_aliases end,
        lookup_manager = {
            normalize = function(_, s) return tostring(s or ""):lower() end,
            lookupAll = function() return candidates end,
            isAutoPopupTargetMatch = opts.disable_filter and nil or function(_, query, cand)
                return cand.score >= 70 or (cand.item.name:lower() == query)
            end,
            showResult = function(_, item, item_type)
                calls.show = calls.show + 1
                calls.last_item = item
                calls.last_type = item_type
            end,
            handleLookup = function(_, word, _, _, o)
                calls.handle = calls.handle + 1
                calls.last_word = word
                calls.last_candidates = o and o.candidates
            end,
        },
    }
    return xray, calls
end

do
    local item = {
        name = "Strider",
        _display_name = "Aragorn <Ranger>",
        _role = "Guide & Heir",
        _status = "alive",
        _desc = "Known at Bree.\n\nUses the sword \"Anduril\".",
        _unlocked_aliases = { "Estel", "Dunedain" },
    }
    local xray, calls = makeStubXRay({
        { item = item, item_type = "character", score = 100 },
        { item = { name = "Stridering", description = "noise" }, item_type = "term", score = 30 },
    })
    local owner = { ui = { xray = xray } }
    local entry = XRayBridge.lookupEntry(owner, "Strider")
    T.check(entry ~= nil and entry._is_xray == true, "lookupEntry builds synthetic _is_xray entry")
    T.check(entry.dict == "X-Ray" and entry.word == "Aragorn <Ranger>",
        "entry uses dict='X-Ray' and getDisplayName()")
    T.check(entry.definition:find("Aragorn &lt;Ranger&gt;", 1, true) == nil,
        "single-match card avoids redundant heading")
    T.check(entry.definition:find("Character · Guide &amp; Heir · alive", 1, true) ~= nil,
        "meta escapes '&' and joins type/role/status")
    T.check(entry.definition:find("</p><p>Uses the sword &quot;Anduril&quot;.</p>", 1, true) ~= nil,
        "description splits paragraphs and escapes quotes")
    T.check(entry.definition:find("Aliases: Estel, Dunedain", 1, true) ~= nil,
        "unlocked aliases rendered")
    T.check(entry.definition:find("noise", 1, true) == nil,
        "low-score non-target candidate filtered out by isAutoPopupTargetMatch")

    T.check(XRayBridge.openNativeResult(owner, entry) == true and calls.show == 1
        and calls.last_item == item and calls.last_type == "character",
        "openNativeResult delegates single hit to showResult")
end

-- 3. Multi-match cap (max 3), grouped with <hr/>, plus score >= 95 fallback
do
    local cands = {
        { item = { name = "Alex One", description = "First" }, item_type = "character", score = 100 },
        { item = { name = "Alex Two", description = "Second" }, item_type = "historical", score = 95 },
        { item = { name = "Alex Three", description = "Third" }, item_type = "location", score = 95 },
        { item = { name = "Alex Four", description = "Fourth" }, item_type = "term", score = 95 },
        { item = { name = "Alex Partial", description = "Dropped" }, item_type = "character", score = 50 },
    }
    local xray, calls = makeStubXRay(cands, { disable_filter = true })
    local owner = { ui = { xray = xray } }
    local entry = XRayBridge.lookupEntry(owner, "Alex")
    T.check(entry ~= nil and #entry._xray_candidates == 3,
        "caps grouped matches at XRAY_MAX_RESULTS (3) and uses score >= 95 fallback")
    local _, hr_count = entry.definition:gsub("<hr/>", "")
    T.check(hr_count == 2, "separates 3 grouped matches with 2 self-closing <hr/> tags")
    T.check(entry.definition:find("<b>Alex One</b>", 1, true) ~= nil
        and entry.definition:find("<b>Alex Three</b>", 1, true) ~= nil
        and entry.definition:find("Alex Four", 1, true) == nil
        and entry.definition:find("Alex Partial", 1, true) == nil,
        "multi-match card shows headings for top 3 and excludes 4th and score<95")
    T.check(XRayBridge.openNativeResult(owner, entry) == true and calls.handle == 1
        and #calls.last_candidates == 3,
        "openNativeResult delegates multi-match card to handleLookup disambiguation")
end

-- 4. buildPreviewResults pinning, reader_patches X-Ray-only + ordering, auto-save exclusion
do
    local dict_a = { word = "cat", dict = "DictA", definition = "feline", no_result = false }
    local dict_b = { word = "cat", dict = "DictB", definition = "gato", no_result = false }
    local xr = { word = "Cat", dict = "X-Ray", definition = "<p>Character</p>", no_result = false, _is_xray = true }
    local rank = { DictB = 1, DictA = 2 }

    local first = Preview.buildPreviewResults({ dict_a, xr, dict_b }, false, rank, C.XRAY_POSITION_FIRST)
    T.check(first[1].result == xr and first[2].result == dict_b and first[3].result == dict_a,
        "XRAY_POSITION_FIRST pins X-Ray ahead of custom Dictionary order")

    local last = Preview.buildPreviewResults({ xr, dict_a, dict_b }, false, rank, C.XRAY_POSITION_LAST)
    T.check(last[1].result == dict_b and last[2].result == dict_a and last[3].result == xr,
        "XRAY_POSITION_LAST pins X-Ray after custom Dictionary order")

    -- reader_patches showDict integration
    local Plugin = {}
    Plugin.__index = Plugin
    AppearanceSettings.attach(Plugin)
    ReaderPatches.attach(Plugin)
    Actions.attach(Plugin)
    Preview.attach(Plugin)

    local shown_results, autosaved_results, orig_called = nil, nil, 0
    local dict_obj = {
        showDict = function() orig_called = orig_called + 1 end,
        dismissLookupInfo = function() end,
    }
    local xray = makeStubXRay({
        { item = { name = "Gandalf", role = "Wizard", description = "Grey pilgrim." }, item_type = "character", score = 100 },
    })
    local plugin = setmetatable({
        ui = { dictionary = dict_obj, xray = xray },
        isSmallMenuEnabled = function() return false end,
        isMinimalModeEnabled = function() return false end,
        rememberSelection = function() end,
        getDictionaryRankMap = function() return {} end,
        getSearchText = function(_, w) return w end,
        maybeAutoSaveLookup = function(_, _, res) autosaved_results = res end,
        showPreview = function(_, _, _, res) shown_results = res; return true end,
    }, Plugin)
    plugin:patchDictionary()

    -- Default settings: enabled=true, position=first
    T.check(plugin:isXRayIntegrationEnabled() == true, "X-Ray integration defaults to true")
    T.check(plugin:getXRayResultPosition() == C.XRAY_POSITION_FIRST, "X-Ray position defaults to first")

    -- X-Ray-only word (empty dict results) still opens FloatDict preview and skips auto-save
    dict_obj:showDict("Gandalf", {}, nil, nil, nil)
    T.check(orig_called == 0 and shown_results ~= nil and #shown_results == 1 and shown_results[1]._is_xray == true,
        "X-Ray-only word opens preview instead of native not-found fallback")
    T.check(autosaved_results == nil, "X-Ray-only word never triggers maybeAutoSaveLookup")

    -- Mixed word: X-Ray placed before dicts, auto-save receives original results only
    dict_obj:showDict("Gandalf", { dict_a }, nil, nil, nil)
    T.check(#shown_results == 2 and shown_results[1]._is_xray == true and shown_results[2] == dict_a,
        "Before dictionaries puts X-Ray entry first")
    T.check(#autosaved_results == 1 and autosaved_results[1] == dict_a,
        "maybeAutoSaveLookup excludes _is_xray entry")

    -- Switch to After dictionaries
    plugin:setXRayResultPosition(C.XRAY_POSITION_LAST)
    dict_obj:showDict("Gandalf", { dict_a }, nil, nil, nil)
    T.check(#shown_results == 2 and shown_results[1] == dict_a and shown_results[2]._is_xray == true,
        "After dictionaries puts X-Ray entry last")

    -- getResolvedLookupWord skips _is_xray
    T.check(plugin:getResolvedLookupWord("Gandalf", { xr, dict_a }) == "cat",
        "getResolvedLookupWord skips synthetic _is_xray entries")

    -- Disable integration: X-Ray omitted, empty dict falls through to original_showDict
    plugin:setXRayIntegrationEnabled(false)
    dict_obj:showDict("Gandalf", {}, nil, nil, nil)
    T.check(orig_called == 1, "disabled X-Ray lets empty dict hit original_showDict")

    -- 5. Menu organization checks
    local app_menu = plugin:genAppearanceMenu()
    local card_idx, fixed_idx, font_idx
    for i, item in ipairs(app_menu) do
        local label = item.text or (item.text_func and item.text_func()) or ""
        if label:find("Max card height:", 1, true) then card_idx = i end
        if label == "Fixed card height" then fixed_idx = i end
        if label:find("Popup font size:", 1, true) then font_idx = i end
    end
    T.check(card_idx ~= nil and fixed_idx == card_idx + 1 and font_idx == fixed_idx + 1
        and app_menu[fixed_idx].separator == true,
        "Appearance groups Card height + Fixed card height followed by separator before Popup font size")

    local dict_menu = plugin:genDictionaryMenu()
    T.check(#dict_menu == 4 and dict_menu[3].separator == true,
        "Dictionary menu has Dictionary order, Bilingual dictionaries, FastDict (with separator), and X-Ray integration")
    plugin:setXRayIntegrationEnabled(true)
    T.check(dict_menu[4].text_func() == "X-Ray integration: on",
        "Dictionary menu shows X-Ray integration: on when available and enabled")
    local xr_sub = dict_menu[4].sub_item_table_func()
    T.check(#xr_sub == 2 and xr_sub[1].text == "Show X-Ray entries"
        and xr_sub[1].enabled_func() == true and xr_sub[2].enabled_func() == true,
        "X-Ray submenu enables Show X-Ray entries and X-Ray position when active & enabled")
    plugin:setXRayIntegrationEnabled(false)
    T.check(xr_sub[2].enabled_func() == false,
        "X-Ray position disabled when Show X-Ray entries is OFF")

    -- Graceful unavailable state when xray.koplugin missing
    plugin.ui.xray = nil
    T.check(dict_menu[4].text_func() == "X-Ray integration: unavailable",
        "Dictionary menu shows X-Ray integration: unavailable when plugin absent")
    local xr_unavail = dict_menu[4].sub_item_table_func()
    T.check(xr_unavail[1].enabled_func() == false and xr_unavail[2].enabled_func() == false
        and xr_unavail[1].help_text ~= nil and xr_unavail[1].help_text:find("xray.koplugin", 1, true) ~= nil,
        "X-Ray submenu disables controls gracefully with clear help_text when plugin absent")
end

T.finish("test_xray_bridge")
