local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local stardict = require("stardict")

T.case("stardict: parse_ifo", function()
    local info = assert(stardict.parse_ifo(T.fixtures .. "/dz/fixture.ifo"))
    T.eq(info.bookname, "Fixture fixture h")
    T.eq(info.wordcount, "6")
    T.eq(info.synwordcount, "4")
    T.eq(info.sametypesequence, "h")
    local bad = stardict.parse_ifo(T.fixtures .. "/dz/fixture.idx")
    T.eq(bad, nil, "idx is not an ifo")
end)

T.case("stardict: parse_ifo handles long description before other fields", function()
    local path = os.tmpname()
    local f = assert(io.open(path, "wb"))
    f:write("StarDict's dict ifo file\n")
    f:write("version=2.4.2\n")
    f:write("description=" .. string.rep("x", 4000) .. "\n")
    f:write("bookname=Long Desc Dict\n")
    f:write("wordcount=1\n")
    f:write("sametypesequence=h\n")
    f:close()
    local info = assert(stardict.parse_ifo(path))
    T.eq(info.bookname, "Long Desc Dict")
    T.eq(info.sametypesequence, "h")
    os.remove(path)
end)

T.case("stardict: cmp is stardict_strcmp", function()
    T.eq(stardict.cmp("a", "a"), 0)
    T.eq(stardict.cmp("a", "b"), -1)
    T.eq(stardict.cmp("b", "a"), 1)
    -- caseless primary: 'B' sorts with 'b', before 'c'
    T.eq(stardict.cmp("Book", "car"), -1)
    T.eq(stardict.cmp("car", "Book"), 1)
    -- strcmp tiebreak on caseless equality: "Book" < "book" ('B'=66 < 'b'=98)
    T.eq(stardict.cmp("Book", "book"), -1)
    T.eq(stardict.cmp("book", "Book"), 1)
    T.eq(stardict.cmp("book", "book"), 0)
    -- prefix ordering
    T.eq(stardict.cmp("book", "books"), -1)
    T.eq(stardict.cmp("books", "book"), 1)
    -- high bytes compare unsigned (UTF-8 Cyrillic after ASCII)
    T.eq(stardict.cmp("zebra", "яблуко"), -1)
    T.eq(stardict.cmp("яблуко", "яблуко"), 0)
end)

T.case("stardict: open reads metadata and support flags", function()
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    T.eq(d.bookname, "Fixture fixture h")
    T.eq(d.wordcount, 6)
    T.eq(d.synwordcount, 4)
    T.eq(d.supported, true)
    local p = assert(stardict.open(T.fixtures .. "/plain/fixture.ifo", "/tmp"))
    T.eq(p.synwordcount, 0)
    T.eq(p.supported, true)
end)

T.case("stardict: scan_offsets finds entry boundaries", function()
    -- fixture idx: 6 entries, each word\0 + 8 bytes
    local offs, err = stardict.scan_offsets(T.fixtures .. "/dz/fixture.idx", 8, 6)
    assert(offs, err)
    T.eq(offs[0], 0)
    local size = stardict._file_stat(T.fixtures .. "/dz/fixture.idx")
    T.eq(offs[6], size, "sentinel must equal idx file size")
    -- syn: 4 entries, word\0 + 4 bytes
    local soffs = assert(stardict.scan_offsets(T.fixtures .. "/dz/fixture.syn", 4, 4))
    local ssize = stardict._file_stat(T.fixtures .. "/dz/fixture.syn")
    T.eq(soffs[4], ssize)
    -- wrong expected count must fail
    local bad, berr = stardict.scan_offsets(T.fixtures .. "/dz/fixture.idx", 8, 5)
    T.eq(bad, nil)
    assert(berr:match("mismatch"), "expected mismatch error, got: " .. tostring(berr))
end)

T.case("stardict: ensure_index builds then reloads sidecar", function()
    os.remove(T.fixtures .. "/dz/fixture.fdx")
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d:ensure_index())
    T.eq(d.n_idx, 6)
    T.eq(d.n_syn, 4)
    assert(stardict._file_stat(d:cache_path()), "sidecar file must exist")
    -- second open must LOAD (not rebuild): corrupt detection sanity —
    -- loading again gives identical arrays
    local d2 = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d2:ensure_index())
    for i = 0, 6 do T.eq(d2.idx_off[i], d.idx_off[i]) end
    for i = 0, 4 do T.eq(d2.syn_off[i], d.syn_off[i]) end
end)

T.case("stardict: stale/corrupt sidecar is rebuilt", function()
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d:ensure_index())
    local cp = d:cache_path()
    local f = assert(io.open(cp, "r+b"))
    f:write("JUNK")  -- clobber magic
    f:close()
    local d3 = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d3:ensure_index(), "must rebuild after corruption")
    T.eq(d3.n_idx, 6)
    local f2 = assert(io.open(cp, "rb"))
    T.eq(f2:read(4), "FDX1", "magic restored by rebuild")
    f2:close()
end)

T.case("stardict: close releases cache blob and FFI views, then reopens", function()
    os.remove(T.fixtures .. "/dz/fixture.fdx")
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d:prepare_index())
    T.check(d._cache_blob ~= nil, "loaded cache blob anchored")
    T.check(d.idx_off ~= nil and d.syn_off ~= nil, "FFI views present while ready")
    T.eq(d.n_idx, 6)
    T.eq(d.n_syn, 4)
    d:close()
    T.eq(d.ready, false)
    T.eq(d._cache_blob, nil, "cache blob released")
    T.eq(d.idx_off, nil, "idx FFI view released")
    T.eq(d.syn_off, nil, "syn FFI view released")
    T.eq(d.n_idx, nil)
    T.eq(d.n_syn, nil)
    T.eq(d.dict_f, nil)
    T.eq(d.idx_f, nil)
    T.eq(d.syn_f, nil)
    -- A closed dictionary can be prepared again from the still-present sidecar.
    assert(d:prepare_index())
    T.eq(d.ready, true)
    T.check(d._cache_blob ~= nil)
    T.eq(#d:lookup("book"), 2)
    d:close()
end)

local function open_dz()
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d:ensure_index())
    return d
end

T.case("stardict: exact idx lookup, case-sensitive", function()
    local d = open_dz()
    local r = d:lookup("book")
    T.eq(#r, 2, "two lowercase 'book' entries")
    T.eq(r[1].word, "book")
    T.eq(r[1].definition, "\n<b>book</b>: bound pages, distinct from the capitalized entry.")
    T.eq(r[2].definition, "\n<b>book</b> (2): a second entry with the same headword.")
    local rc = d:lookup("Book")
    T.eq(#rc, 1, "capitalized query matches only capitalized entry")
    T.eq(rc[1].word, "Book")
    T.eq(#d:lookup("BOOK"), 0, "no exact entry for BOOK")
    T.eq(#d:lookup("nosuchword"), 0)
end)

T.case("stardict: syn lookup resolves to idx entries", function()
    local d = open_dz()
    local r = d:lookup("apples")
    T.eq(#r, 1)
    T.eq(r[1].word, "apple", "result word is the idx headword, not the syn form")
    T.eq(r[1].definition, "\n<b>apple</b>: a fruit.")
    local u = d:lookup("яблуками")
    T.eq(#u, 1)
    T.eq(u[1].word, "яблуко")
    -- syn 'зебра' (Cyrillic) resolves to Latin 'zebra'
    T.eq(d:lookup("зебра")[1].word, "zebra")
end)

T.case("stardict: syn+idx dedup and ordering", function()
    local d = open_dz()
    -- 'books' resolves via syn to one 'book' entry; direct idx query must not dup
    local r = d:lookup("books")
    T.eq(#r, 1)
end)

T.case("stardict: xdxf definition conversion", function()
    local d = assert(stardict.open(T.fixtures .. "/plain/fixture.ifo", "/tmp"))
    assert(d:ensure_index())
    local r = d:lookup("cat")
    T.eq(#r, 1)
    -- '<k>cat</k>' removed, '<tr>'->'[', '</tr>'->']', '&amp;'->'&', '<b>' tags dropped
    T.eq(r[1].definition, "\nkit[kaet] & feline")
    local r2 = d:lookup("dog")
    T.eq(r2[1].definition, "\npes <canine>")
end)

T.case("stardict: neighbors handles exact, duplicates, boundaries, syn, and missing words", function()
    local d = open_dz()
    -- Fixture idx order: apple, Book, book, book, zebra, яблуко
    local nb = d:neighbors("book", 2)
    T.eq(#nb.prev, 2)
    T.eq(nb.prev[1], "Book")
    T.eq(nb.prev[2], "apple")
    T.eq(#nb.next, 2)
    T.eq(nb.next[1], "zebra")
    T.eq(nb.next[2], "яблуко")

    -- Walking backwards across duplicate 'book' entries deduplicates them
    local nb_z = d:neighbors("zebra", 2)
    T.eq(#nb_z.prev, 2)
    T.eq(nb_z.prev[1], "book")
    T.eq(nb_z.prev[2], "Book")
    T.eq(#nb_z.next, 1)
    T.eq(nb_z.next[1], "яблуко")

    -- Start and end boundaries
    local nb_start = d:neighbors("apple", 1)
    T.eq(#nb_start.prev, 0)
    T.eq(nb_start.next[1], "Book")
    local nb_end = d:neighbors("яблуко", 1)
    T.eq(nb_end.prev[1], "zebra")
    T.eq(#nb_end.next, 0)

    -- Synonym 'apples' resolves to idx entry 'apple'
    local nb_syn = d:neighbors("apples", 1)
    T.eq(#nb_syn.prev, 0)
    T.eq(nb_syn.next[1], "Book")

    -- Missing word 'car' uses insertion point between 'book' and 'zebra'
    local nb_miss = d:neighbors("car", 1)
    T.eq(nb_miss.prev[1], "book")
    T.eq(nb_miss.next[1], "zebra")

    -- Empty word returns empty tables
    local nb_empty = d:neighbors("", 1)
    T.eq(#nb_empty.prev, 0)
    T.eq(#nb_empty.next, 0)
end)

T.case("stardict: streaming cache build matches scan_offsets byte-for-byte", function()
    local ffi = require("ffi")
    local cp = T.fixtures .. "/dz/fixture.fdx"
    os.remove(cp)
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    assert(d:prepare_index())
    T.eq(d.n_idx, 6)
    T.eq(d.n_syn, 4)
    local f = assert(io.open(cp, "rb"))
    local blob = f:read("a")
    f:close()
    T.eq(blob:sub(1, 4), "FDX1", "magic")
    T.eq(#blob, 32 + (6 + 1 + 4 + 1) * 4, "header + idx offsets + syn offsets")
    local idx_offs = assert(stardict.scan_offsets(T.fixtures .. "/dz/fixture.idx", 8, 6))
    local syn_offs = assert(stardict.scan_offsets(T.fixtures .. "/dz/fixture.syn", 4, 4))
    T.eq(blob:sub(33), ffi.string(idx_offs, 7 * 4) .. ffi.string(syn_offs, 5 * 4),
        "offsets block must equal a fresh scan")
end)

T.case("stardict: oversized index is not built inline during lookups", function()
    local cp = T.fixtures .. "/dz/fixture.fdx"
    os.remove(cp)
    local saved = stardict.INLINE_BUILD_MAX_INDEX_BYTES
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = 10 -- the fixture index alone is bigger
    local d = assert(stardict.open(T.fixtures .. "/dz/fixture.ifo", "/tmp"))
    local ok, err = d:ensure_index()
    T.eq(ok, nil, "cold oversized dictionary must not be scanned inline")
    T.eq(d.cache_missing, true)
    assert(err and err:match("too large"), tostring(err))
    local sz = stardict._file_stat(cp)
    T.eq(sz == nil or sz == 0, true, "no sidecar content may be written inline")
    -- the explicit build path still builds regardless of size
    stardict.INLINE_BUILD_MAX_INDEX_BYTES = saved
    assert(d:prepare_index(), "prepare_index builds regardless of size")
    T.eq(d.ready, true)
    T.eq(d.n_idx, 6)
    assert(stardict._file_stat(cp) > 32, "sidecar written by prepare_index")
end)

T.case("stardict: large-index build keeps peak memory flat", function()
    if not io.open("/proc/self/status", "r") then
        return -- no VmHWM probe (non-Linux host): nothing to measure
    end
    local function vm_hwm_kb()
        local f = assert(io.open("/proc/self/status", "r"))
        local v
        for line in f:lines() do
            v = line:match("^VmHWM:%s+(%d+)")
            if v then break end
        end
        f:close()
        return tonumber(v)
    end
    local dir = os.tmpname()
    os.remove(dir)
    os.execute(string.format("mkdir -p %q", dir))
    local N = 500000 -- ~8 MB index
    local f = assert(io.open(dir .. "/big.ifo", "wb"))
    f:write(string.format(
        "StarDict's dict ifo file\nversion=2.4.2\nbookname=Big\nwordcount=%d\nsametypesequence=m\n", N))
    f:close()
    -- write the index incrementally so generation itself does not raise the
    -- process high-water mark above what the build will reach
    f = assert(io.open(dir .. "/big.idx", "wb"))
    local payload = string.rep("\0", 8)
    for i = 1, N, 2000 do
        local chunk = {}
        local last = math.min(i + 1999, N)
        for j = i, last do
            chunk[#chunk + 1] = "w" .. j .. "\0" .. payload
        end
        f:write(table.concat(chunk))
    end
    f:close()
    local d = assert(stardict.open(dir .. "/big.ifo", dir))
    local before = vm_hwm_kb()
    local ok, err = d:_build_cache()
    assert(ok, err)
    local delta_kb = vm_hwm_kb() - before
    -- streaming build: 1 MiB scan chunks + 16 KiB write batches. The old
    -- full-array builder additionally materialized the offsets array and
    -- its string copy, adding several MB of peak on a file this size.
    T.check(delta_kb < 5 * 1024,
        string.format("build peak grew by %.1f MB", delta_kb / 1024))
    for _, name in ipairs({ "big.ifo", "big.idx", "big.fdx", "big.fdx.tmp" }) do
        os.remove(dir .. "/" .. name)
    end
    os.execute(string.format("rmdir %q", dir))
end)

T.finish("test_stardict")
