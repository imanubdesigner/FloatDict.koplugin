--[[--
Tests for FastDict per-dictionary .lua HTML fixer loading via engine.by_name:
  1. Loads d.base .. ".lua" directly (no debug.getupvalue), passes (definition, dict_path),
     and caches by path + mtime (reloads only when mtime changes).
  2. Logs load errors and execution errors using KOReader's warning format.
  3. Skips fixers for non-HTML dictionaries (sametypesequence ~= "h").
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
local warnings = {}
local tmp_dir = "/tmp/floatdict_fastdict_fix_" .. tostring(os.time())
os.execute('rm -rf "' .. tmp_dir .. '" && mkdir -p "' .. tmp_dir .. '"')

local dict_base = tmp_dir .. "/floatdict-test"
local lua_path = dict_base .. ".lua"
local ifo_path = dict_base .. ".ifo"

local file_mtimes = {}
local file_modes = {}

local function writeText(path, content, mtime)
    local f = assert(io.open(path, "w"))
    f:write(content)
    f:close()
    file_modes[path] = "file"
    file_mtimes[path] = mtime
end

package.loaded["datastorage"] = { getDataDir = function() return tmp_dir end }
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
    attributes = function(path, field)
        local mode = file_modes[path]
        if not mode then return nil end
        if field == "mode" then return mode end
        local attr = { mode = mode, modification = file_mtimes[path] or 0 }
        if field then return attr[field] end
        return attr
    end,
}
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
        return p:match("^(.*[/\\])") or ""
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

local stub_entries = {}
local stub_dict = {
    ifo_path = ifo_path,
    base = dict_base,
    sametypesequence = "h",
}
package.loaded["floatingdictionary.dictzip"] = {}
package.loaded["floatingdictionary.stardict"] = {}
package.loaded["floatingdictionary.engine"] = {
    new = function()
        return {
            by_name = { ["FloatDict Test"] = stub_dict },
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

local plugin = {}
load("modules/fastdict").attach(plugin)

local rd = { data_dir = tmp_dir }
stub_entries = {
    { dict = "FloatDict Test", word = "mirk", definition = "<p>mirk</p><hr>" },
}

-- 1. Loads fixer directly from d.base .. ".lua" and passes (definition, dict_path).
_G.__fd_fix_loads = 0
writeText(lua_path, [[
_G.__fd_fix_loads = _G.__fd_fix_loads + 1
return function(html, dict_path)
    return html:gsub("<hr>", "<hr/>") .. "[" .. dict_path .. "]"
end
]], 100)

local res1 = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", {
    dict = "FloatDict Test",
    css = ".x{}",
    dictionary_resource_directory = tmp_dir .. "/res",
})
T.check(res1 ~= nil and res1[1].definition == "<p>mirk</p><hr/>[" .. tmp_dir .. "/]",
    "fixer transforms definition and receives dict_path")
T.check(res1[1].css == ".x{}", "template_result.css preserved")
T.check(res1[1].dictionary_resource_directory == tmp_dir .. "/res", "resource dir preserved")
T.check(_G.__fd_fix_loads == 1, "fixer loaded once")

-- 2. Cache hit when mtime is unchanged.
local res2 = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(_G.__fd_fix_loads == 1, "cached fixer reused when mtime unchanged")
T.check(res2[1].definition == "<p>mirk</p><hr/>[" .. tmp_dir .. "/]", "cached fixer output matches")

-- 3. Reloads when mtime changes.
writeText(lua_path, [[
_G.__fd_fix_loads = _G.__fd_fix_loads + 1
return function(html)
    return html .. "[V2]"
end
]], 200)
local res3 = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(_G.__fd_fix_loads == 2, "fixer reloaded when mtime changes")
T.check(res3[1].definition == "<p>mirk</p><hr>[V2]", "updated fixer applied")

-- 4. Runtime error is caught and logged with KOReader's warning message.
warnings = {}
writeText(lua_path, [[
return function()
    error("boom")
end
]], 300)
local res_err = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(res_err[1].definition == "<p>mirk</p><hr>", "runtime error preserves raw definition")
T.check(#warnings == 1 and warnings[1]:find("Dict's user provided function failed:", 1, true) ~= nil,
    "runtime error logs KOReader warning")

-- 5. Load error (syntax error) is caught and logged.
warnings = {}
writeText(lua_path, "this is not valid lua (", 400)
local res_load_err = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(res_load_err[1].definition == "<p>mirk</p><hr>", "load error preserves raw definition")
T.check(#warnings == 1 and warnings[1]:find("Dict's user provided file failed:", 1, true) ~= nil,
    "load error logs KOReader warning")

-- 6. Loads .css (cached by mtime) and res/ directory when same_dict == false.
local css_path = dict_base .. ".css"
local res_dir = tmp_dir .. "/res"
file_modes[res_dir] = "directory"
writeText(css_path, ".other { font-size: 12pt; }", 600)
writeText(lua_path, [[
return function(html)
    return html .. "[OTHER]"
end
]], 600)
local res_other = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", {
    dict = "Different Dict",
    css = ".wrong { color: red; }",
    dictionary_resource_directory = "/wrong/res",
})
T.check(res_other[1].css == ".other { font-size: 12pt; }",
    "same_dict=false loads target dictionary .css")
T.check(res_other[1].dictionary_resource_directory == res_dir,
    "same_dict=false loads target dictionary res/ dir")
T.check(res_other[1].definition == "<p>mirk</p><hr>[OTHER]",
    "same_dict=false still applies target dictionary .lua fixer")

-- CSS reloads when mtime changes.
writeText(css_path, ".other { font-size: 14pt; }", 700)
local res_other_v2 = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", {
    dict = "Different Dict",
})
T.check(res_other_v2[1].css == ".other { font-size: 14pt; }",
    "CSS cache reloads when mtime changes")

-- 7. Non-string return value from fixer keeps original definition and logs warning.
warnings = {}
writeText(lua_path, [[
return function()
    return nil
end
]], 750)
local res_nil = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(res_nil[1].definition == "<p>mirk</p><hr>", "nil return keeps original definition")
T.check(#warnings == 1 and warnings[1]:find("expected string", 1, true) ~= nil,
    "nil return logs warning")

writeText(lua_path, [[
return function()
    return 123
end
]], 760)
warnings = {}
local res_num = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "FloatDict Test" })
T.check(res_num[1].definition == "<p>mirk</p><hr>" and #warnings == 1,
    "number return keeps original definition and logs warning")

-- 8. Non-HTML dictionary skips fixer, css, and res/.
warnings = {}
stub_dict.sametypesequence = "m"
writeText(lua_path, "error('should not load')", 800)
local res_plain = plugin:lookupWordInFastDict(rd, "FloatDict Test", "mirk", { dict = "Different Dict" })
T.check(res_plain[1].definition == "<p>mirk</p><hr>"
    and res_plain[1].css == nil
    and res_plain[1].dictionary_resource_directory == nil
    and #warnings == 0,
    "non-HTML dict skips fixer, css, and res/")

_G.__fd_fix_loads = nil
os.execute('rm -rf "' .. tmp_dir .. '"')
T.finish("test_fastdict_fix_html")
