-- Test helper: writes a synthetic plain-.dict StarDict dictionary of `n`
-- entries (sorted "w%07d" headwords, definitions "def<i>") into a fresh temp
-- dir and returns that dir. A 300000-entry dictionary has a ~5 MB .idx, above
-- stardict.INLINE_BUILD_MAX_INDEX_BYTES.
return function(n, name)
    local dir = os.tmpname()
    os.remove(dir)
    os.execute(string.format("mkdir -p %q", dir))
    local function be32(v)
        return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256, v % 256)
    end
    local idx = assert(io.open(dir .. "/" .. name .. ".idx", "wb"))
    local dict = assert(io.open(dir .. "/" .. name .. ".dict", "wb"))
    local off = 0
    for i = 1, n do
        local def = "def" .. i
        idx:write(string.format("w%07d", i), "\0", be32(off), be32(#def))
        dict:write(def)
        off = off + #def
    end
    idx:close()
    dict:close()
    local ifo = assert(io.open(dir .. "/" .. name .. ".ifo", "wb"))
    ifo:write(string.format(
        "StarDict's dict ifo file\nversion=2.4.2\nbookname=%s\nwordcount=%d\nsametypesequence=m\n", name, n))
    ifo:close()
    return dir
end
