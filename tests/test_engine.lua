local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local engine_mod = require("engine")

local function new_engine()
    -- both fixture dicts in one "data dir" tree: pass the parent so the
    -- recursive .ifo scan finds dz/ and plain/
    return engine_mod.new{ dict_dirs = { T.fixtures }, cache_dir = "/tmp" }
end

T.case("engine: lookup across dicts with per-word result arrays", function()
    local e = new_engine()
    local res, err = e:lookup_words({ "apples", "cat", "nosuch" })
    assert(res, err)
    T.eq(#res, 3, "one result array per input word")
    T.eq(#res[1], 1)
    T.eq(res[1][1].dict, "Fixture fixture h")
    T.eq(res[1][1].word, "apple")
    T.eq(#res[2], 1)
    T.eq(res[2][1].dict, "Fixture fixture x")
    T.eq(#res[3], 0)
end)

T.case("engine: dict_names filters and orders dictionaries", function()
    local e = new_engine()
    -- only the x dict enabled: 'apples' must find nothing
    local res = assert(e:lookup_words({ "apples", "cat" }, { "Fixture fixture x" }))
    T.eq(#res[1], 0)
    T.eq(#res[2], 1)
    -- unknown names are skipped like sdcv skips unknown -u values
    local res2 = assert(e:lookup_words({ "cat" }, { "No Such Dict", "Fixture fixture x" }))
    T.eq(#res2[1], 1)
    -- empty dict_names behaves like nil (sdcv without -u uses all dicts)
    local res3 = assert(e:lookup_words({ "cat" }, {}))
    T.eq(#res3[1], 1)
end)

T.case("engine: special query characters defer to sdcv", function()
    local e = new_engine()
    local res, reason = e:lookup_words({ "ca*t" })
    T.eq(res, nil, "glob chars are sdcv regex territory")
    assert(reason, "must give a reason")
    T.eq(e:lookup_words({ "/fuzzy" }), nil)
    T.eq(e:lookup_words({ "|data" }), nil)
    -- a backslash is also special in sdcv's analyze_query
    T.eq(e:lookup_words({ "back\\slash" }), nil)
end)

T.case("engine: broken dict is quarantined, call defers once", function()
    local e = new_engine()
    assert(e:lookup_words({ "cat" })) -- loads dicts
    -- simulate a dict whose lookup explodes
    local victim
    for _, d in ipairs(e.dicts) do
        if d.bookname == "Fixture fixture h" then victim = d end
    end
    victim.lookup = function() error("simulated corruption") end
    local closed = false
    local orig_close = victim.close
    victim.close = function(self)
        closed = true
        return orig_close(self)
    end
    local res, reason = e:lookup_words({ "cat" })
    T.eq(res, nil, "call with broken dict defers to sdcv")
    assert(reason:match("simulated corruption"), reason)
    T.eq(victim.supported, false, "broken dict quarantined")
    T.eq(closed, true, "broken dict closed before quarantine")
    -- subsequent calls with the remaining dict named explicitly still work
    local res2 = assert(e:lookup_words({ "cat" }, { "Fixture fixture x" }))
    T.eq(#res2[1], 1)
    -- but unfiltered calls keep deferring (a dict the user enabled is broken)
    T.eq(e:lookup_words({ "cat" }), nil)
end)

T.case("engine: build_all and status", function()
    local e = new_engine()
    assert(e:build_all())
    local st = e:status()
    T.eq(#st, 2)
    for _, s in ipairs(st) do
        T.eq(s.supported, true)
        T.eq(s.ready, true)
    end
end)

T.case("engine: rebuild_all clears quarantine and rebuilds caches", function()
    local e = new_engine()
    assert(e:lookup_words({ "cat" })) -- loads dicts
    local victim
    for _, d in ipairs(e.dicts) do
        if d.bookname == "Fixture fixture h" then victim = d end
    end
    local cache_file = victim:cache_path()
    victim.lookup = function() error("transient failure") end
    T.eq(e:lookup_words({ "cat" }), nil, "quarantined call defers")
    T.eq(victim.supported, false)
    assert(e:rebuild_all())
    -- after rebuild, the dict set is re-loaded from disk: quarantine cleared
    local res = assert(e:lookup_words({ "apples" }))
    T.eq(#res[1], 1)
    T.eq(res[1][1].word, "apple")
    local f = io.open(cache_file, "rb")
    assert(f, "sidecar cache rebuilt")
    f:close()
end)

T.case("engine: empty dict dir defers to sdcv", function()
    local tmp = os.tmpname()
    os.remove(tmp)
    os.execute(string.format("mkdir -p %q", tmp))
    local e = engine_mod.new{ dict_dirs = { tmp }, cache_dir = "/tmp" }
    local res, reason = e:lookup_words({ "cat" })
    T.eq(res, nil, "no dicts must defer")
    assert(reason, "must give a reason")
    os.execute(string.format("rmdir %q", tmp))
end)

T.case("engine: neighbors and lookup_in_dict", function()
    local e = new_engine()
    local nb, err = e:neighbors("Fixture fixture h", "book", 1)
    assert(nb, err)
    T.eq(nb.dict, "Fixture fixture h")
    T.eq(nb.prev[1], "Book")
    T.eq(nb.next[1], "zebra")

    -- nil dict_name uses fallback_names priority (no_result browsing)
    local nb_fb = assert(e:neighbors(nil, "car", 1, { "No Such Dict", "Fixture fixture h" }))
    T.eq(nb_fb.dict, "Fixture fixture h")
    T.eq(nb_fb.prev[1], "book")
    T.eq(nb_fb.next[1], "zebra")

    -- unknown explicit dict fails cleanly
    local nb_bad, reason = e:neighbors("No Such Dict", "book", 1)
    T.eq(nb_bad, nil)
    assert(reason)

    -- lookup_in_dict stays scoped to the requested dictionary
    local entries = assert(e:lookup_in_dict("Fixture fixture h", "book"))
    T.eq(#entries, 2)
    T.eq(entries[1].dict, "Fixture fixture h")
    T.eq(entries[1].word, "book")
    local miss = assert(e:lookup_in_dict("Fixture fixture h", "cat"))
    T.eq(#miss, 0)
end)

local stardict_tests_helper = dofile(T.dir .. "/make_big_dict.lua")

-- Fake runner: "spawn" runs the child body inline, polling reports done at once.
local function sync_runner(log)
    return {
        spawn = function(fn) log[#log + 1] = "spawn"; fn(); return 1 end,
        done = function() return true end,
        schedule = function(fn) fn() end,
    }
end

T.case("engine: cold large dictionary defers to sdcv, queues, builds in background", function()
    local dir = stardict_tests_helper(300000, "bigdict")
    local e = engine_mod.new{ dict_dirs = { dir }, cache_dir = dir }
    local res, why = e:lookup_words({ "w0000007" })
    T.eq(res, nil, "cold large cache must defer to sdcv")
    assert(why and why:find("cache not ready"), why)
    assert(e:has_pending_builds(), "dictionary must be queued")
    -- a second lookup must not queue it twice
    e:lookup_words({ "w0000007" })
    T.eq(#e.build_queue, 1)
    T.eq(e:neighbors("bigdict", "w0000007", 1), nil, "neighbors defer too")
    local log = {}
    e:pump_builds(sync_runner(log))
    T.eq(#log, 1, "one subprocess for one dictionary")
    T.eq(e:has_pending_builds(), false)
    T.eq(e.build_running, false)
    local ok = assert(e:lookup_words({ "w0000007" }))
    T.eq(ok[1][1].definition, "\ndef7")
    local nb = assert(e:neighbors("bigdict", "w0000007", 1))
    T.eq(nb.prev[1], "w0000006")
    os.execute(string.format("rm -rf %q", dir))
end)

T.case("engine: failed background build quarantines the dictionary, no retry loop", function()
    local dir = stardict_tests_helper(300000, "baddict")
    local e = engine_mod.new{ dict_dirs = { dir }, cache_dir = dir }
    e:lookup_words({ "w0000001" })
    local spawned = 0
    -- child "crashes": writes nothing
    e:pump_builds({
        spawn = function() spawned = spawned + 1; return 1 end,
        done = function() return true end,
        schedule = function(fn) fn() end,
    })
    T.eq(spawned, 1)
    T.eq(e.dicts[1].supported, false)
    assert(e.dicts[1].unsupported_reason:find("missing or invalid"), e.dicts[1].unsupported_reason)
    local res, why = e:lookup_words({ "w0000001" })
    T.eq(res, nil)
    assert(why:find("unsupported"), why)
    T.eq(e:has_pending_builds(), false, "quarantined dictionary is not requeued")
    -- spawn failure is also quarantined
    local e2 = engine_mod.new{ dict_dirs = { dir }, cache_dir = dir }
    e2:lookup_words({ "w0000001" })
    e2:pump_builds({ spawn = function() return false, "fork failed" end })
    T.eq(e2.dicts[1].supported, false)
    T.eq(e2.build_running, false)
    os.execute(string.format("rm -rf %q", dir))
end)

T.case("engine: poll waits while the child is running", function()
    local dir = stardict_tests_helper(300000, "slowdict")
    local e = engine_mod.new{ dict_dirs = { dir }, cache_dir = dir }
    e:lookup_words({ "w0000001" })
    local pending, polls = nil, 0
    e:pump_builds({
        spawn = function(fn) fn(); return 1 end,
        done = function() polls = polls + 1; return polls >= 3 end,
        schedule = function(fn) pending = fn end,
    })
    T.eq(e.build_running, true)
    pending(); pending() -- still running twice, then done
    pending()
    T.eq(e.build_running, false)
    T.eq(e.dicts[1].ready, true)
    os.execute(string.format("rm -rf %q", dir))
end)

T.finish("test_engine")
