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
    local res, reason = e:lookup_words({ "cat" })
    T.eq(res, nil, "call with broken dict defers to sdcv")
    assert(reason:match("simulated corruption"), reason)
    T.eq(victim.supported, false, "broken dict quarantined")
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

T.case("engine: cold oversized dictionary defers and queues a background build", function()
    local stardict = require("stardict")
    os.remove(T.fixtures .. "/dz/fixture.fdx")
    os.remove(T.fixtures .. "/plain/fixture.fdx")
    local saved = stardict.INLINE_BUILD_MAX_INDEX_BYTES
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = 10 -- every fixture dict is "oversized"
    local e = new_engine()
    local res, reason = e:lookup_words({ "cat" })
    T.eq(res, nil, "cold oversized dictionary must not be scanned inline")
    assert(reason and reason:match("cache not ready"), tostring(reason))
    T.eq(e:has_pending_builds(), true, "dictionary queued for background build")
    -- repeated deferrals must not duplicate the queue entry
    T.eq(e:lookup_words({ "cat" }), nil)
    T.eq(e:lookup_words({ "cat" }), nil)
    local popped = 0
    while e:pop_build_next() do
        popped = popped + 1
    end
    T.eq(popped, 1, "queue dedupes")
    T.eq(e:has_pending_builds(), false)
    -- after an explicit build the lookup is answered directly
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = saved
    assert(e:build_all())
    local res2 = assert(e:lookup_words({ "cat" }))
    T.eq(#res2[1], 1)
end)

T.case("engine: build_all keeps going when one dictionary fails", function()
    local e = new_engine()
    e:load()
    local victim, other
    for _, d in ipairs(e.dicts) do
        if d.bookname == "Fixture fixture h" then victim = d end
        if d.bookname == "Fixture fixture x" then other = d end
    end
    victim.prepare_index = function() error("simulated build explosion") end
    local ok, err = e:build_all()
    T.eq(ok, nil, "the first failure is reported")
    assert(err and err:match("simulated build explosion"), tostring(err))
    T.eq(other.ready, true, "remaining dictionaries still build")
    local res = assert(e:lookup_words({ "cat" }, { "Fixture fixture x" }))
    T.eq(#res[1], 1)
end)

T.case("engine: neighbors and lookup_in_dict queue cold oversized dictionaries", function()
    local stardict = require("stardict")
    os.remove(T.fixtures .. "/dz/fixture.fdx")
    local saved = stardict.INLINE_BUILD_MAX_INDEX_BYTES
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = 10
    local e = new_engine()
    local nb, reason = e:neighbors("Fixture fixture h", "book", 1)
    T.eq(nb, nil)
    assert(reason and reason:match("cache not ready"), tostring(reason))
    T.eq(e:has_pending_builds(), true)
    -- same dictionary via lookup_in_dict: still one queue entry
    local entries, reason2 = e:lookup_in_dict("Fixture fixture h", "book")
    T.eq(entries, nil)
    assert(reason2 and reason2:match("cache not ready"), tostring(reason2))
    local popped = 0
    while e:pop_build_next() do
        popped = popped + 1
    end
    T.eq(popped, 1, "queue dedupes across entry points")
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = saved
    assert(e:build_all())
    local nb2 = assert(e:neighbors("Fixture fixture h", "book", 1))
    T.eq(nb2.prev[1], "Book")
end)

T.case("engine: rebuild_all resets the background build queue", function()
    local stardict = require("stardict")
    os.remove(T.fixtures .. "/dz/fixture.fdx")
    os.remove(T.fixtures .. "/plain/fixture.fdx")
    local saved = stardict.INLINE_BUILD_MAX_INDEX_BYTES
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = 10
    local e = new_engine()
    T.eq(e:lookup_words({ "cat" }), nil)
    T.eq(e:has_pending_builds(), true, "cold dictionary queued")
    local old_dict = e.dicts[1]
    T.eq(old_dict._build_queued, true, "old dictionary marked queued")
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = saved
    assert(e:lookup_words({ "cat" }), "warm lookup after threshold restored")
    T.check(old_dict._cache_blob ~= nil, "old dictionary loaded its cache blob")
    assert(e:rebuild_all())
    T.eq(e:has_pending_builds(), false, "queue reset with the fresh dictionary objects")
    T.eq(old_dict._build_queued, nil, "queued flag cleared on old dictionary")
    T.eq(old_dict._cache_blob, nil, "old dictionary blob released during rebuild")
    T.eq(old_dict.ready, false)
    local res = assert(e:lookup_words({ "cat" }))
    T.eq(#res[1], 1)
end)

T.finish("test_engine")
