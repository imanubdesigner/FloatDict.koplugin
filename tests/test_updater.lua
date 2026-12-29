--[[--
Tests for updater.lua: semver pre-release ordering, archive extraction guards
(including symlinks and path traversal), POSIX shell quoting, UTF-8 safe note
truncation, NetworkMgr:isConnected/runWhenConnected gating, and Trapper:wrap
usage for dismissableRunInSubprocess.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

-- Minimal stubs for updater.lua top-level requires.
package.loaded["ui/uimanager"] = {
    show = function() end,
    close = function() end,
    scheduleIn = function(_, _, fn) fn() end,
    restartKOReader = function() end,
    quit = function() end,
}
package.loaded["ui/widget/infomessage"] = {
    new = function(_, o) return o end,
}
package.loaded["ffi/util"] = {
    template = function(s, ...)
        local args = { ... }
        return (s:gsub("%%(%d)", function(n) return tostring(args[tonumber(n)] or "") end))
    end,
}

-- Track Trapper and NetworkMgr calls.
local trapper_log = { wrapped = 0, third_arg = nil, calls = 0 }
package.loaded["ui/trapper"] = {
    wrap = function(_, fn)
        trapper_log.wrapped = trapper_log.wrapped + 1
        fn()
    end,
    dismissableRunInSubprocess = function(_, task, _, arg3)
        trapper_log.calls = trapper_log.calls + 1
        trapper_log.third_arg = arg3
        return true, task()
    end,
}

local net_log = { connected = false, used_runWhenConnected = false, used_runWhenOnline = false }
package.loaded["ui/network/manager"] = {
    isConnected = function() return net_log.connected end,
    runWhenConnected = function(_, cb)
        net_log.used_runWhenConnected = true
        net_log.connected = true
        cb()
    end,
    runWhenOnline = function(_, cb)
        net_log.used_runWhenOnline = true
        cb()
    end,
}

local Updater = dofile(T.plugin .. "/updater.lua")

-- 1. semver & pre-release ordering (#0012)
T.case("versionLessThan handles beta ordering correctly", function()
    local lt = Updater._versionLessThan
    T.eq(lt("6.4.0", "6.4.1"), true)
    T.eq(lt("v6.4.0", "6.4.1"), true)
    T.eq(lt("6.4.1", "6.4.0"), false)
    T.eq(lt("6.4.1", "6.4.1"), false)
    T.eq(lt("6.4.1", "6.4.1-beta.1"), false, "stable must not be less than beta of same core")
    T.eq(lt("6.4.1-beta.1", "6.4.1"), true, "beta must be less than stable of same core")
    T.eq(lt("6.4.1-beta", "6.4.1-beta.1"), true)
    T.eq(lt("6.4.1-beta.1", "6.4.1-beta.2"), true)
    T.eq(lt("6.4.1-beta.2", "6.4.1-beta.10"), true)
    T.eq(lt("6.4.1-beta.1", "6.4.1-beta.1"), false)
    T.eq(lt("6.4.0", "6.4.1-beta.1"), true)
    T.eq(lt("6.4.1-beta.1", "6.4.2"), true)
end)

-- 2. _shellQuote safety
T.case("shellQuote single-quotes special shell chars", function()
    T.eq(Updater._shellQuote("https://example.com/a'b$c`d"), "'https://example.com/a'\\''b$c`d'")
    T.eq(Updater._shellQuote("/tmp/my file.zip"), "'/tmp/my file.zip'")
end)

-- 3. UTF-8 safe note truncation
local function isValidUtf8(s)
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        if b < 0x80 then
            i = i + 1
        elseif b >= 0xC2 and b <= 0xDF then
            local b2 = s:byte(i + 1)
            if not b2 or b2 < 0x80 or b2 >= 0xC0 then return false end
            i = i + 2
        elseif b >= 0xE0 and b <= 0xEF then
            local b2, b3 = s:byte(i + 1, i + 2)
            if not b2 or not b3 or b2 < 0x80 or b2 >= 0xC0 or b3 < 0x80 or b3 >= 0xC0 then return false end
            i = i + 3
        elseif b >= 0xF0 and b <= 0xF4 then
            local b2, b3, b4 = s:byte(i + 1, i + 3)
            if not b2 or not b3 or not b4 or b2 < 0x80 or b2 >= 0xC0 or b3 < 0x80 or b3 >= 0xC0 or b4 < 0x80 or b4 >= 0xC0 then return false end
            i = i + 4
        else
            return false
        end
    end
    return true
end

T.case("cleanReleaseNotes and formatInlineNotes preserve valid UTF-8", function()
    local long_cjk = string.rep("中", 1500)
    local cleaned = Updater._cleanReleaseNotes(long_cjk)
    T.check(cleaned and cleaned:sub(-3) == "...", "long notes truncated with ellipsis")
    T.check(isValidUtf8(cleaned), "cleanReleaseNotes output is valid UTF-8")

    local preview, truncated = Updater._formatInlineNotes(string.rep("日", 200), 650)
    T.eq(truncated, true)
    T.check(preview and isValidUtf8(preview), "formatInlineNotes output is valid UTF-8")
end)

-- 4. _unpack symlink, traversal, and wrapped/flat layout guards
local function withStubArchiver(entries, fn)
    local extracted = {}
    package.loaded["ffi/archiver"] = {
        Reader = {
            new = function()
                return {
                    open = function() return true end,
                    close = function() end,
                    iterate = function()
                        local i = 0
                        return function()
                            i = i + 1
                            return entries[i]
                        end
                    end,
                    extractToPath = function(_, src, dst)
                        extracted[#extracted + 1] = { src = src, dst = dst }
                        return true
                    end,
                }
            end,
        },
    }
    local ok, err = pcall(fn, extracted)
    package.loaded["ffi/archiver"] = nil
    if not ok then error(err, 0) end
end

T.case("unpack accepts wrapped zip and strips root", function()
    withStubArchiver({
        { path = "FloatDict.koplugin/", mode = "directory" },
        { path = "FloatDict.koplugin/main.lua", mode = "file" },
        { path = "FloatDict.koplugin/modules/a.lua", mode = "file" },
    }, function(extracted)
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, true, err)
        T.eq(#extracted, 2)
        T.eq(extracted[1].dst, "/dest/main.lua")
        T.eq(extracted[2].dst, "/dest/modules/a.lua")
    end)
end)

T.case("unpack accepts flat zip", function()
    withStubArchiver({
        { path = "main.lua", mode = "file" },
        { path = "_meta.lua", mode = "file" },
    }, function(extracted)
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, true, err)
        T.eq(#extracted, 2)
        T.eq(extracted[1].dst, "/dest/main.lua")
    end)
end)

T.case("unpack rejects symlink entries", function()
    withStubArchiver({
        { path = "FloatDict.koplugin/main.lua", mode = "file" },
        { path = "FloatDict.koplugin/evil", mode = "symlink" },
    }, function()
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, nil)
        T.check(T.contains(err, "unsafe entry"), "expected unsafe entry error, got " .. tostring(err))
    end)
end)

T.case("unpack rejects path traversal", function()
    withStubArchiver({
        { path = "FloatDict.koplugin/main.lua", mode = "file" },
        { path = "FloatDict.koplugin/../escape.lua", mode = "file" },
    }, function()
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, nil)
        T.check(T.contains(err, "unsafe path"), "expected unsafe path error, got " .. tostring(err))
    end)
end)

T.case("unpack rejects package without main.lua", function()
    withStubArchiver({
        { path = "FloatDict.koplugin/README.md", mode = "file" },
    }, function()
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, nil)
        T.check(T.contains(err, "main.lua"), "expected missing main.lua error, got " .. tostring(err))
    end)
end)

-- 5. checkForUpdates gates on runWhenConnected and wraps Trapper (#0011)
T.case("checkForUpdates uses runWhenConnected and Trapper:wrap without callback 3rd arg", function()
    local saved_do = Updater._doCheckForUpdates
    local invoked = 0
    Updater._doCheckForUpdates = function() invoked = invoked + 1 end
    net_log.connected = false
    net_log.used_runWhenConnected = false
    net_log.used_runWhenOnline = false
    Updater.checkForUpdates(false)
    Updater._doCheckForUpdates = saved_do

    T.eq(net_log.used_runWhenConnected, true, "must use runWhenConnected")
    T.eq(net_log.used_runWhenOnline, false, "must not use runWhenOnline")
    T.eq(invoked, 1, "must invoke _doCheckForUpdates once connected")

    -- Verify _doCheckForUpdates wraps Trapper and omits 3rd arg.
    package.loaded["socket/http"] = {
        request = function() return 1, {}, "HTTP/1.1 404 Not Found" end,
    }
    package.loaded["ltn12"] = { sink = { table = function() return function() return 1 end end } }
    package.loaded["socket"] = { skip = function(_, a) return a end }
    package.loaded["json"] = nil
    trapper_log.wrapped = 0
    trapper_log.calls = 0
    trapper_log.third_arg = "sentinel"
    Updater._doCheckForUpdates("6.4.1-beta.1", false)
    package.loaded["socket/http"] = nil
    package.loaded["ltn12"] = nil
    package.loaded["socket"] = nil
    T.eq(trapper_log.wrapped, 1, "must call Trapper:wrap")
    T.eq(trapper_log.calls, 1, "must call Trapper:dismissableRunInSubprocess")
    T.eq(trapper_log.third_arg, nil, "3rd arg task_returns_simple_string must not be a callback")
end)

-- 6. runtime file allowlist parity and zipball filtering
T.case("isRuntimeFile matches release-zip allowlist", function()
    local isRt = Updater._isRuntimeFile
    T.eq(isRt("main.lua"), true)
    T.eq(isRt("_meta.lua"), true)
    T.eq(isRt("LICENSE"), true)
    T.eq(isRt("updater.lua"), true)
    T.eq(isRt("modules/fastdict.lua"), true)
    T.eq(isRt("l10n/it.po"), true)
    T.eq(isRt("floatingdictionary-images/logo.svg"), true)

    T.eq(isRt("README.md"), false)
    T.eq(isRt(".luacheckrc"), false)
    T.eq(isRt(".github/workflows/ci.yml"), false)
    T.eq(isRt("tests/test_updater.lua"), false)
    T.eq(isRt("docs/brand/logo.svg"), false)
    T.eq(isRt("tools/release-zip.sh"), false)
    T.eq(isRt("modules/sub/nested.lua"), false)
    T.eq(isRt("l10n/notes.txt"), false)
    T.eq(isRt("floatingdictionary-images/icon.png"), false)
end)

T.case("unpack filters GitHub zipball to runtime files only", function()
    withStubArchiver({
        { path = "imanubdesigner-FloatDict.koplugin-abc123/", mode = "directory" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/main.lua", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/_meta.lua", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/modules/fastdict.lua", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/README.md", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/tests/test_updater.lua", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/docs/brand/hero.svg", mode = "file" },
        { path = "imanubdesigner-FloatDict.koplugin-abc123/.github/workflows/ci.yml", mode = "file" },
    }, function(extracted)
        local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
        T.eq(ok, true, err)
        T.eq(#extracted, 3, "only runtime files should be extracted")
        T.eq(extracted[1].dst, "/dest/main.lua")
        T.eq(extracted[2].dst, "/dest/_meta.lua")
        T.eq(extracted[3].dst, "/dest/modules/fastdict.lua")
    end)
end)

-- 7. composeBranchUrl validation and encoding
T.case("composeBranchUrl validates and encodes branch names", function()
    local url = Updater.composeBranchUrl
    T.eq(url("dev"), "https://api.github.com/repos/imanubdesigner/FloatDict.koplugin/zipball/dev")
    T.eq(url("feature/my-fix"), "https://api.github.com/repos/imanubdesigner/FloatDict.koplugin/zipball/feature/my-fix")
    T.eq(url(""), nil)
    T.eq(url(nil), nil)
    T.eq(url("../other/repo"), nil)
    T.eq(url("feat/../main"), nil)
    T.eq(url("/dev"), nil)
    T.eq(url("dev/"), nil)
    T.eq(url("bad branch"), nil)
end)

-- 8. Legacy bundled SVG cleanup in _unpack
local function withStubLfs(files, fn)
    local saved_lfs = package.loaded["libs/libkoreader-lfs"]
    local saved_remove = os.remove
    local removed = {}
    package.loaded["libs/libkoreader-lfs"] = {
        dir = function(d)
            local list = files[d]
            if not list then
                error("cannot open " .. tostring(d))
            end
            local i = 0
            return function()
                i = i + 1
                return list[i]
            end
        end,
        attributes = function(path, field)
            local dir, name = path:match("^(.*)/([^/]+)$")
            local list = files[dir]
            if list then
                for _, entry in ipairs(list) do
                    if entry == name then
                        if field == "mode" then return "file" end
                        return { mode = "file" }
                    end
                end
            end
            return nil
        end,
    }
    os.remove = function(path)
        removed[path] = true
        return true
    end
    local ok, err = pcall(fn, removed)
    os.remove = saved_remove
    package.loaded["libs/libkoreader-lfs"] = saved_lfs
    if not ok then error(err, 0) end
end

T.case("unpack cleans obsolete legacy icons safely (including FAT32 vs ext4 case-only)", function()
    Updater.setLegacyIconAliases({
        ["RESALTADOR.svg"] = "Highlight.svg",
        ["TRADUCIR (Duotone).svg"] = "Translate (Duotone).svg",
        ["LUPA.svg"] = "Search.svg",
        ["LAPIZ.svg"] = "Edit.svg",
        ["AI.svg"] = "AI.svg",
        ["ANKI.svg"] = "Anki.svg",
        ["WIKIPEDIA.svg"] = "Wikipedia.svg",
    })

    local icons_dir = "/dest/floatingdictionary-images"
    -- FAT32 simulation: ANKI.svg is a single entry (no separate Anki.svg).
    -- ext4 simulation: both WIKIPEDIA.svg and Wikipedia.svg coexist.
    local disk_files = {
        [icons_dir] = {
            ".", "..",
            "RESALTADOR.svg", "Highlight.svg",
            "TRADUCIR (Duotone).svg", "Translate (Duotone).svg",
            "LUPA.svg",
            "LAPIZ.svg", "Edit.svg",
            "AI.svg",
            "ANKI.svg",
            "WIKIPEDIA.svg", "Wikipedia.svg",
            "MyCustom.svg",
            "logo.svg",
        },
    }
    local archive_entries = {
        { path = "FloatDict.koplugin/main.lua", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/Highlight.svg", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/Translate (Duotone).svg", mode = "file" },
        -- Search.svg intentionally omitted (simulates partial archive/missing replacement).
        -- LAPIZ.svg intentionally included (simulates downgrade to v6.4.x).
        { path = "FloatDict.koplugin/floatingdictionary-images/LAPIZ.svg", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/Edit.svg", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/AI.svg", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/Anki.svg", mode = "file" },
        { path = "FloatDict.koplugin/floatingdictionary-images/Wikipedia.svg", mode = "file" },
    }

    withStubLfs(disk_files, function(removed)
        withStubArchiver(archive_entries, function()
            local ok, err = Updater._unpack("/tmp/fake.zip", "/dest")
            T.eq(ok, true, err)
        end)
        T.eq(removed[icons_dir .. "/RESALTADOR.svg"], true, "removes obsolete RESALTADOR.svg")
        T.eq(removed[icons_dir .. "/TRADUCIR (Duotone).svg"], true, "removes obsolete TRADUCIR (Duotone).svg")
        T.eq(removed[icons_dir .. "/LUPA.svg"], nil, "keeps LUPA.svg when Search.svg was not extracted")
        T.eq(removed[icons_dir .. "/LAPIZ.svg"], nil, "keeps LAPIZ.svg when archive itself contains LAPIZ.svg")
        T.eq(removed[icons_dir .. "/AI.svg"], nil, "keeps identity alias AI.svg")
        T.eq(removed[icons_dir .. "/ANKI.svg"], nil, "keeps single FAT32 entry ANKI.svg")
        T.eq(removed[icons_dir .. "/WIKIPEDIA.svg"], true, "removes duplicate WIKIPEDIA.svg when Wikipedia.svg exists separately")
        T.eq(removed[icons_dir .. "/Wikipedia.svg"], nil, "keeps Wikipedia.svg")
        T.eq(removed[icons_dir .. "/MyCustom.svg"], nil, "keeps user custom file MyCustom.svg")
        T.eq(removed[icons_dir .. "/logo.svg"], nil, "keeps logo.svg")
    end)

    -- Extraction failure must not delete any legacy icon.
    withStubLfs(disk_files, function(removed)
        withStubArchiver({
            { path = "FloatDict.koplugin/main.lua", mode = "file" },
            { path = "FloatDict.koplugin/floatingdictionary-images/Highlight.svg", mode = "file" },
            { path = "FloatDict.koplugin/evil", mode = "symlink" },
        }, function()
            local ok = Updater._unpack("/tmp/fake.zip", "/dest")
            T.eq(ok, nil)
        end)
        T.eq(next(removed), nil, "failed unpack removes zero legacy icons")
    end)

    Updater.setLegacyIconAliases(nil)
end)

T.finish("test_updater")
