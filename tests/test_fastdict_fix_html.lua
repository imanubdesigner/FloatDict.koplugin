--[[--
Tests for P5: FastDict neighbor lookups apply KOReader's per-dictionary .lua
fix_html_func with the same error handling as ReaderDictionary:tidyMarkup.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
local warnings = {}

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
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return nil end }
package.loaded["logger"] = {
    dbg = noop,
    info = noop,
    warn = function(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[i] = tostring(select(i, ...))
        end
        warnings[#warnings + 1] = table.concat(parts, " ")
    end,
}
package.loaded["util"] = {
    makePath = noop,
    splitFilePathName = function(p)
        local dir = p:match("^(.*[/\\])") or ""
        return dir
    end,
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

-- Stub engine returning raw HTML entries.
local stub_entries = {}
package.loaded["floatingdictionary.dictzip"] = {}
package.loaded["floatingdictionary.stardict"] = {}
package.loaded["floatingdictionary.engine"] = {
    new = function()
        return {
            lookup_in_dict = function(_, _, _)
                local copy = {}
                for i, e in ipairs(stub_entries) do
                    copy[i] = { dict = e.dict, word = e.word, definition = e.definition }
                end
                return copy
            end,
            has_pending_builds = function() return false end,
        }
    end,
}

local available_ifos = {}
local fake_rd_class = {
    init = function() return available_ifos end,
}
package.loaded["apps/reader/modules/readerdictionary"] = fake_rd_class

local plugin = {}
load("modules/fastdict").attach(plugin)

local rd = { data_dir = "/tmp/dict", class = fake_rd_class }

-- 1. Valid fixer receives (definition, dict_path) and transforms definition.
local seen_path
available_ifos = {
    {
        name = "FloatDict Test",
        file = "/tmp/dict/floatdict-test/floatdict-test.ifo",
        is_html = true,
        fix_html_func = function(html, dict_path)
            seen_path = dict_path
            return html:gsub("<hr>", "<hr/>") .. '<p class="lua-ok">FIXED</p>'
        end,
    },
}
stub_entries = {
    { dict = "FloatDict Test", word = "mirk", definition = "<p>mirk</p><hr>" },
}
local res = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", {
    dict = "FloatDict Test",
    css = ".x{}",
    dictionary_resource_directory = "/tmp/dict/res",
})
T.check(res ~= nil and #res == 1, "lookupWordInFastDict returned 1 entry")
T.check(seen_path == "/tmp/dict/floatdict-test/", "fix_html_func received dict directory path")
T.check(res[1].definition == '<p>mirk</p><hr/><p class="lua-ok">FIXED</p>', "fix_html_func transformed definition")
T.check(res[1].css == ".x{}", "template_result.css preserved")
T.check(res[1].dictionary_resource_directory == "/tmp/dict/res", "resource dir preserved")

-- 2. Failing fixer is caught, logged with KOReader's warning message, and raw definition stays intact.
warnings = {}
available_ifos[1].fix_html_func = function()
    error("boom")
end
local res_err = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(res_err ~= nil and res_err[1].definition == "<p>mirk</p><hr>", "failing fixer preserves raw definition")
T.check(#warnings == 1 and warnings[1]:find("Dict's user provided function failed:", 1, true) ~= nil,
    "failing fixer logs KOReader warning")

-- 3. Non-HTML dictionary does not run fix_html_func.
local called_non_html = false
available_ifos[1].is_html = false
available_ifos[1].fix_html_func = function(html)
    called_non_html = true
    return html .. "BAD"
end
local res_plain = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(not called_non_html and res_plain[1].definition == "<p>mirk</p><hr>",
    "non-HTML dict skips fix_html_func")

T.finish("test_fastdict_fix_html")
