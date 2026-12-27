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

local make_big_dict_dir = dofile(T.dir .. "/make_big_dict.lua")
local function make_big_dict(n, name)
    local dir = make_big_dict_dir(n, name)
    return dir, dir .. "/" .. name .. ".ifo"
end

local function rm_dir(dir)
    os.execute(string.format("rm -rf %q", dir))
end

T.case("stardict: streaming scan matches a naive scan across chunk boundaries", function()
    -- variable-length words over 2+ MiB force words and 8-byte tails to
    -- straddle the 1 MiB read boundary at many alignments
    local dir = os.tmpname()
    os.remove(dir)
    os.execute(string.format("mkdir -p %q", dir))
    local path = dir .. "/v.idx"
    local f = assert(io.open(path, "wb"))
    local expected, pos, n = { 0 }, 0, 0
    math.randomseed(7)
    local parts = {}
    while pos < 2.5 * 1048576 do
        local w = string.rep("a", math.random(1, 40))
        parts[#parts + 1] = w .. "\0" .. string.rep("\1", 8)
        pos = pos + #w + 9
        n = n + 1
        expected[#expected + 1] = pos
        if #parts == 1000 then f:write(table.concat(parts)); parts = {} end
    end
    f:write(table.concat(parts))
    f:close()
    local offs = assert(stardict.scan_offsets(path, 8, n))
    for i = 0, n do
        if tonumber(offs[i]) ~= expected[i + 1] then
            error(string.format("offset %d: got %d expected %d", i, tonumber(offs[i]), expected[i + 1]))
        end
    end
    local bad, err = stardict.scan_offsets(path, 8, n + 1)
    T.eq(bad, nil)
    assert(err and err:find("mismatch"), err)
    rm_dir(dir)
end)

T.case("stardict: large cold index is not built inline, prepare_index/attach work", function()
    local dir, ifo = make_big_dict(300000, "big") -- ~5 MB .idx > inline limit
    local d = assert(stardict.open(ifo, dir))
    assert(not d:_inline_build_ok(), "test dict must exceed the inline limit")
    local ok, err = d:ensure_index()
    T.eq(ok, nil)
    assert(d.cache_missing and err:find("too large"), err)
    assert(not d.ready)
    T.eq(io.open(d:cache_path(), "rb"), nil, "no cache may be written on the lookup path")
    local _, a_err = d:attach_built_cache()
    assert(a_err and a_err:find("missing"), a_err)
    -- the background child runs exactly this; the parent then attaches
    assert(d:_build_cache())
    assert(d:attach_built_cache())
    T.eq(d.ready, true)
    local res = d:lookup("w0000042")
    T.eq(#res, 1)
    T.eq(res[1].definition, "\ndef42")
    d:close()
    T.eq(d._cache_blob, nil, "close releases the cache blob")
    T.eq(d.idx_off, nil)
    assert(not d.ready)
    -- the explicit path builds regardless of size
    os.remove(d:cache_path())
    assert(d:prepare_index())
    T.eq(d.ready, true)
    d:close()
    rm_dir(dir)
end)

T.case("stardict: streamed build leaves no tmp file and survives reload", function()
    local dir, ifo = make_big_dict(5000, "small")
    local d = assert(stardict.open(ifo, dir))
    assert(d:ensure_index()) -- small: built inline
    T.eq(io.open(d:cache_path() .. ".tmp", "rb"), nil)
    d:close()
    local d2 = assert(stardict.open(ifo, dir))
    assert(d2:ensure_index()) -- loaded from the sidecar
    T.eq(#d2:lookup("w0004999"), 1)
    d2:close()
    rm_dir(dir)
end)

local function u32be(n)
    local b1 = math.floor(n / 16777216) % 256
    local b2 = math.floor(n / 65536) % 256
    local b3 = math.floor(n / 256) % 256
    local b4 = n % 256
    return string.char(b1, b2, b3, b4)
end

local function write_test_stardict(name, idx_entries, syn_entries)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute(string.format("mkdir -p %q", dir))
    local base = dir .. "/" .. name
    local dict_buf, idx_buf, off = {}, {}, 0
    for _, e in ipairs(idx_entries) do
        local def = e[2]
        dict_buf[#dict_buf + 1] = def
        idx_buf[#idx_buf + 1] = e[1] .. "\0" .. u32be(off) .. u32be(#def)
        off = off + #def
    end
    local df = assert(io.open(base .. ".dict", "wb"))
    df:write(table.concat(dict_buf))
    df:close()
    local idx_data = table.concat(idx_buf)
    local idxf = assert(io.open(base .. ".idx", "wb"))
    idxf:write(idx_data)
    idxf:close()
    local syn_data = ""
    if syn_entries and #syn_entries > 0 then
        local syn_buf = {}
        for _, s in ipairs(syn_entries) do
            syn_buf[#syn_buf + 1] = s[1] .. "\0" .. u32be(s[2])
        end
        syn_data = table.concat(syn_buf)
        local sf = assert(io.open(base .. ".syn", "wb"))
        sf:write(syn_data)
        sf:close()
    end
    local ifof = assert(io.open(base .. ".ifo", "wb"))
    ifof:write("StarDict's dict ifo file\n")
    ifof:write("version=2.4.2\n")
    ifof:write("bookname=Wiktionary IT Test\n")
    ifof:write("wordcount=" .. #idx_entries .. "\n")
    if (syn_entries and #syn_entries or 0) > 0 then
        ifof:write("synwordcount=" .. #syn_entries .. "\n")
    end
    ifof:write("idxfilesize=" .. #idx_data .. "\n")
    ifof:write("sametypesequence=h\n")
    ifof:close()
    return dir, base .. ".ifo"
end

T.case("stardict: neighbors skips .syn bounce-back and unresolvable entries", function()
    -- 'passeggia' is intentionally placed out of M.cmp order right after
    -- 'passeggiare' (mimicking collation mismatch in real Wiktionary .idx)
    -- and has a .syn pointing back to 'passeggiare' (index 1).
    -- 'passeggino' (index 3) is the real next distinct lemma.
    local dir, ifo = write_test_stardict("wikt_skip", {
        { "passeggera", "<b>passeggera</b>: passenger" },
        { "passeggiare", "<b>passeggiare</b>: to stroll" },
        { "passeggia", "<b>passeggia</b>: out-of-order bounce" },
        { "passeggino", "<b>passeggino</b>: stroller" },
    }, {
        { "passeggia", 1 },
        { "passeggiando", 1 },
    })
    local d = assert(stardict.open(ifo, dir))
    assert(d:ensure_index())
    local nb = d:neighbors("passeggiare", 1)
    T.eq(nb.prev[1], "passeggera", "prev points to distinct previous lemma")
    T.eq(nb.next[1], "passeggino", "next skips out-of-order .syn bounce-back")
    -- Also verify lookup via lemmatized synonym 'passeggiando' resolves to 'passeggiare'
    local lk = d:lookup("passeggiando")
    T.eq(#lk, 1)
    T.eq(lk[1].word, "passeggiare")
    local nb_syn = d:neighbors("passeggiando", 1)
    T.eq(nb_syn.prev[1], "passeggera")
    T.eq(nb_syn.next[1], "passeggino")
    d:close()
    rm_dir(dir)

    -- When the only trailing entry bounces back to 'passeggiare', next is empty.
    local dir2, ifo2 = write_test_stardict("wikt_end", {
        { "passeggera", "<b>passeggera</b>: passenger" },
        { "passeggiare", "<b>passeggiare</b>: to stroll" },
        { "passeggia", "<b>passeggia</b>: out-of-order bounce" },
    }, {
        { "passeggia", 1 },
    })
    local d2 = assert(stardict.open(ifo2, dir2))
    assert(d2:ensure_index())
    local nb2 = d2:neighbors("passeggiare", 1)
    T.eq(nb2.prev[1], "passeggera")
    T.eq(#nb2.next, 0, "trailing bounce-back leaves no next lemma")
    d2:close()
    rm_dir(dir2)
end)

T.finish("test_stardict")
