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

-- msgid -> msgstr, parsed block-by-block (independent of l10n.lua's parser),
-- tracking duplicates, fuzzy entries, multiline strings, and empty msgstr.
local function readCatalog(path)
    local data = T.readFile(path)
    assert(data, "cannot read " .. path)
    local cat = {}
    local dups = {}
    local empties = {}
    local fuzzies = {}
    local state = nil
    local cur_id, cur_str = nil, nil
    local cur_fuzzy = false

    local function flush()
        if cur_id == nil then
            return
        end
        if cur_id ~= "" then
            if cur_fuzzy then
                fuzzies[#fuzzies + 1] = cur_id
            end
            if cat[cur_id] ~= nil then
                dups[#dups + 1] = cur_id
            end
            if (cur_str or "") == "" then
                empties[#empties + 1] = cur_id
            end
            cat[cur_id] = cur_str or ""
        end
        cur_id, cur_str, cur_fuzzy, state = nil, nil, false, nil
    end

    for raw_line in (data .. "\n"):gmatch("([^\n]*)\n") do
        local line = raw_line:gsub("\r$", "")
        if line:match("^%s*$") then
            flush()
        elseif line:match("^#,.*fuzzy") then
            cur_fuzzy = true
        elseif line:match("^#") then
            -- comment line
        else
            local id = line:match('^msgid%s+"(.*)"%s*$')
            local str = line:match('^msgstr%s+"(.*)"%s*$')
            local cont = line:match('^"(.*)"%s*$')
            if id then
                flush()
                cur_id = id
                state = "id"
            elseif str and state == "id" then
                cur_str = str
                state = "str"
            elseif cont and state == "id" then
                cur_id = cur_id .. cont
            elseif cont and state == "str" then
                cur_str = cur_str .. cont
            end
        end
    end
    flush()
    return cat, dups, empties, fuzzies
end

local function placeholders(s)
    local found = {}
    for n in s:gmatch("%%([1-9ds])") do
        found[#found + 1] = n
    end
    table.sort(found)
    return table.concat(found, ",")
end

local function collectSourceMsgids()
    local files = {}
    local cmd = 'ls "' .. T.plugin .. '"/*.lua "' .. T.plugin .. '"/modules/*.lua'
    local p = io.popen(cmd)
    for path in p:lines() do
        local base = path:match("([^/]+)$")
        -- _meta.lua uses KOReader's gettext; l10n.lua implements gettext.
        if base ~= "_meta.lua" and base ~= "l10n.lua" then
            files[#files + 1] = path
        end
    end
    p:close()

    local found = {}
    for _, path in ipairs(files) do
        local src = T.readFile(path) or ""
        local i, n = 1, #src
        while i <= n do
            local ch = src:sub(i, i)
            if ch == "-" and src:sub(i + 1, i + 1) == "-" then
                local eq = src:match("^%-%-%[(=*)%[", i)
                if eq then
                    local close_s, close_e = src:find("]" .. eq .. "]", i + 4 + #eq, true)
                    i = close_e and (close_e + 1) or (n + 1)
                else
                    local nl = src:find("\n", i + 2, true)
                    i = nl and (nl + 1) or (n + 1)
                end
            elseif ch == '"' or ch == "'" then
                local j = i + 1
                while j <= n do
                    local c = src:sub(j, j)
                    if c == "\\" then
                        j = j + 2
                    elseif c == ch then
                        break
                    else
                        j = j + 1
                    end
                end
                i = j + 1
            else
                local _, call_e = src:find("^_%(%s*\"", i)
                if not call_e then
                    _, call_e = src:find("^gettext%(%s*\"", i)
                end
                local prev = i > 1 and src:sub(i - 1, i - 1) or ""
                if call_e and not prev:match("[%w_]") then
                    local j = call_e + 1
                    while j <= n do
                        local c = src:sub(j, j)
                        if c == "\\" then
                            j = j + 2
                        elseif c == '"' then
                            break
                        else
                            j = j + 1
                        end
                    end
                    local lit = src:sub(call_e + 1, j - 1)
                    if lit ~= "" then
                        found[lit] = path:match("([^/]+)$")
                    end
                    i = j + 1
                else
                    i = i + 1
                end
            end
        end
    end
    return found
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

-- 2. every catalog covers the same strings as en.po, with the same placeholders,
--    no duplicates, no empty msgstr, no fuzzy entries, and covers source _() calls.
local en, en_dups, en_empties, en_fuzzies = readCatalog(L10N_DIR .. "/en.po")
T.check(next(en) ~= nil, "en.po is not empty")
T.check(#en_dups == 0, "en.po has no duplicate msgids (" .. table.concat(en_dups, ", ") .. ")")
T.check(#en_empties == 0, "en.po has no empty msgstr (" .. table.concat(en_empties, ", ") .. ")")
T.check(#en_fuzzies == 0, "en.po has no fuzzy entries (" .. table.concat(en_fuzzies, ", ") .. ")")

local src_msgids = collectSourceMsgids()
for msgid, src_file in pairs(src_msgids) do
    T.check(en[msgid] ~= nil, "en.po covers source _() from " .. src_file .. ": " .. msgid)
end

for _, lang in ipairs(L.AVAILABLE_LANGUAGES) do
    if lang.code ~= "en" then
        local cat, dups, empties, fuzzies = readCatalog(L10N_DIR .. "/" .. lang.code .. ".po")
        T.check(#dups == 0, lang.code .. ": no duplicate msgids (" .. table.concat(dups, ", ") .. ")")
        T.check(#empties == 0, lang.code .. ": no empty msgstr (" .. table.concat(empties, ", ") .. ")")
        T.check(#fuzzies == 0, lang.code .. ": no fuzzy entries (" .. table.concat(fuzzies, ", ") .. ")")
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

-- 4. language code is cached across gettext() calls and invalidated by setLanguage()
do
    local read_count = 0
    local orig_read = G_reader_settings.readSetting
    G_reader_settings.readSetting = function(self, ...)
        read_count = read_count + 1
        return orig_read(self, ...)
    end
    L.setLanguage("it")
    local first_it = L.gettext("Highlight")
    local before = read_count
    for _ = 1, 50 do
        T.check(L.gettext("Highlight") == first_it, "cached gettext keeps Italian translation")
    end
    T.check(read_count == before, "repeated gettext() calls do not re-read settings")
    L.setLanguage("en")
    T.check(L.getLanguage() == "en", "setLanguage updates cached language immediately")
    T.check(L.gettext("Highlight") == "Highlight", "gettext switches to English after setLanguage('en')")
    G_reader_settings.readSetting = orig_read
end

T.finish("test_l10n")
