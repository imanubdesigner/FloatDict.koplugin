--[[--
Tests for l10n.lua and the .po files: every language offered in the Language
menu ships a catalog and the other way round (pt and pt-BR once had
catalogs but were missing from the menu), catalogs cover the same strings as
en.po, placeholders survive translation, and lookups fall back to the msgid.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

-- the real module, loaded the way main.lua loads it (dofile, not require:
-- kostubs/l10n.lua is the identity stub used by the other tests)
G_reader_settings = {
    value = nil,
    readSetting = function(self) return self.value end,
    saveSetting = function(self, _, v) self.value = v end,
}
local L = dofile(T.plugin .. "/l10n.lua")

local L10N_DIR = T.plugin .. "/l10n"

-- msgid -> msgstr, straight from the file (independent of l10n.lua's parser)
local function readCatalog(path)
    local data = T.readFile(path)
    assert(data, "cannot read " .. path)
    local cat = {}
    for id, str in data:gmatch('\nmsgid "([^\n]*)"\nmsgstr "([^\n]*)"') do
        if id ~= "" then
            cat[id] = str
        end
    end
    return cat
end

local function placeholders(s)
    local found = {}
    for n in s:gmatch("%%(%d)") do
        found[#found + 1] = n
    end
    table.sort(found)
    return table.concat(found, ",")
end

-- 1. the menu and the files on disk agree
local listed = {}
for _, lang in ipairs(L.AVAILABLE_LANGUAGES) do
    listed[lang.code] = true
    T.check(T.fileExists(L10N_DIR .. "/" .. lang.code .. ".po"),
        "menu language " .. lang.code .. " has a .po file")
end
local ls = io.popen('ls "' .. L10N_DIR .. '"')
for name in ls:lines() do
    local code = name:match("^(.+)%.po$")
    if code then
        T.check(listed[code], name .. " is offered in the Language menu")
    end
end
ls:close()
T.check(listed.en and listed.es and listed.it and listed.pt and listed["pt-BR"],
    "en, es, it, pt and pt-BR are all offered")

-- 2. every catalog covers the same strings as en.po, with the same placeholders
local en = readCatalog(L10N_DIR .. "/en.po")
T.check(next(en) ~= nil, "en.po is not empty")
for _, lang in ipairs(L.AVAILABLE_LANGUAGES) do
    if lang.code ~= "en" then
        local cat = readCatalog(L10N_DIR .. "/" .. lang.code .. ".po")
        for msgid in pairs(en) do
            T.check(cat[msgid] ~= nil, lang.code .. ": missing msgid " .. msgid)
        end
        for msgid in pairs(cat) do
            T.check(en[msgid] ~= nil, lang.code .. ": msgid not in en.po: " .. msgid)
        end
        for msgid, str in pairs(cat) do
            if str ~= "" then
                T.check(placeholders(str) == placeholders(msgid),
                    lang.code .. ": placeholders differ in " .. msgid)
            end
        end
    end
end

-- 3. lookups through the plugin's own loader
L.setLanguage(nil)
T.check(L.getLanguage() == "en", "no saved language -> en")
T.check(L.gettext("string that does not exist") == "string that does not exist",
    "unknown msgid is returned unchanged")

L.setLanguage("klingon")
T.check(L.getLanguage() == "en", "an unknown saved language falls back to en")

for _, code in ipairs({ "es", "it", "pt", "pt-BR" }) do
    L.setLanguage(code)
    T.check(L.getLanguage() == code, code .. " can be selected")
    local cat = readCatalog(L10N_DIR .. "/" .. code .. ".po")
    local checked = 0
    for msgid, str in pairs(cat) do
        if str ~= "" and not msgid:find("\\", 1, true) and checked < 5 then
            T.check(L.gettext(msgid) == str, code .. ": gettext(" .. msgid .. ")")
            checked = checked + 1
        end
    end
end

T.finish("test_l10n")
