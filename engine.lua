--[[--
FastDict: multi-dictionary lookup orchestration.

Scans dictionary directories for .ifo files, opens them with stardict.lua,
and answers batched exact lookups with the same dictionary filtering and
ordering semantics as KOReader's sdcv invocation (-u bookname options).

Pure LuaJIT; no unconditional KOReader dependencies.
]]

local stardict = package.loaded["floatingdictionary.stardict"] or require("stardict")

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs then
    ok_lfs, lfs = pcall(require, "lfs")
end

local M = {}

local Engine = {}
Engine.__index = Engine

function M.new(opts)
    return setmetatable({
        dict_dirs = assert(opts.dict_dirs),
        cache_dir = opts.cache_dir or "/tmp",
        dicts = nil,
        build_queue = {},
        build_running = false,
    }, Engine)
end

local function find_ifos(dir, out)
    if ok_lfs then
        local mode = lfs.attributes(dir, "mode")
        if mode ~= "directory" then return end
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." and not name:match("^%.") then
                local path = dir .. "/" .. name
                local m = lfs.attributes(path, "mode")
                if m == "directory" then
                    find_ifos(path, out)
                elseif m == "file" and name:match("%.ifo$") then
                    out[#out + 1] = path
                end
            end
        end
    else
        -- desktop test fallback without lfs. %q is Lua quoting (adequate
        -- here for test-only use); -not -path '*/.*' also excludes a root
        -- dir that itself lives under a dot-directory.
        local p = io.popen(string.format("find %q -name '*.ifo' -not -path '*/.*' 2>/dev/null", dir))
        if p then
            for line in p:lines() do out[#out + 1] = line end
            p:close()
        end
    end
end

function Engine:load()
    self.dicts = {}
    self.by_name = {}
    -- queued Dict objects belong to the previous scan
    self.build_queue = {}
    for _, dir in ipairs(self.dict_dirs) do
        local ifos = {}
        find_ifos(dir, ifos)
        -- sdcv uses readdir order; sorted order is a deliberate deterministic
        -- choice (only observable when no dict_names filter is passed).
        table.sort(ifos)
        for _, ifo in ipairs(ifos) do
            local d = stardict.open(ifo, self.cache_dir)
            if d then
                self.dicts[#self.dicts + 1] = d
                if d.bookname and not self.by_name[d.bookname] then
                    self.by_name[d.bookname] = d
                end
            end
        end
    end
end

--- Queue a dictionary whose sidecar cache is missing for background build.
function Engine:_queue_build(d)
    if d._build_queued or not d.supported or d.ready then
        return
    end
    d._build_queued = true
    self.build_queue[#self.build_queue + 1] = d
end

function Engine:has_pending_builds()
    return #self.build_queue > 0
end

--- Pop the next queued dictionary that still needs its cache, or nil.
function Engine:pop_build_next()
    while #self.build_queue > 0 do
        local d = table.remove(self.build_queue, 1)
        d._build_queued = nil
        if d.supported and not d.ready then
            return d
        end
    end
    return nil
end

local function quarantine(d, reason)
    d.supported = false
    d.unsupported_reason = reason
end

--- Build queued caches one at a time in the background, without ever
-- scanning on the UI thread. KOReader specifics are injected so this file
-- stays dependency free:
--   runner.spawn(fn)      run fn in a separate process; returns a handle, or
--                         false, err
--   runner.done(handle)   true once that process has finished (non-blocking)
--   runner.schedule(fn, seconds)  call fn later on the main loop
-- The child only writes the .fdx file; the parent then attaches it, so a
-- crashed or killed child just leaves the dictionary on sdcv.
function Engine:pump_builds(runner)
    if self.build_running then
        return
    end
    local d = self:pop_build_next()
    if not d then
        return
    end
    local handle, err = runner.spawn(function()
        local ok, e = d:_build_cache()
        if not ok then
            print("FastDict: background cache build failed:", e)
        end
    end)
    if not handle then
        quarantine(d, "cannot start background cache build: " .. tostring(err))
        return self:pump_builds(runner)
    end
    self.build_running = true
    local function poll()
        if not runner.done(handle) then
            runner.schedule(poll, runner.poll_seconds or 1)
            return
        end
        self.build_running = false
        local ok, e = d:attach_built_cache()
        if not ok then
            quarantine(d, e)
        end
        self:pump_builds(runner)
    end
    runner.schedule(poll, runner.poll_seconds or 1)
end

--- Make `d` ready without scanning a large index on the caller's thread.
-- @return true, or nil, reason, is_transient (transient = cache queued for
-- background build; the dictionary is fine, just not ready yet)
function Engine:_ensure_ready(d)
    if d.ready then
        return true
    end
    local ok, err = d:ensure_index()
    if ok then
        return true
    end
    if d.cache_missing then
        self:_queue_build(d)
        return nil, "cache not ready: " .. tostring(d.bookname or d.ifo_path), true
    end
    return nil, "index error: " .. tostring(err), false
end

-- Words sdcv would route to regex/fuzzy/data lookup instead of simple lookup
-- (analyze_query): leading '/' or '|', any '*', '?' or '\'.
local function is_special(word)
    return word:sub(1, 1) == "/" or word:sub(1, 1) == "|"
        or word:find("[*?\\]") ~= nil
end

--- Batched exact lookup.
-- @param words array of query strings
-- @param dict_names optional array of booknames (KOReader's enabled dicts, in
--   priority order); nil or empty = all dictionaries, like sdcv without -u.
-- @return results[i] = array of {dict, word, definition} for words[i],
--   or nil, reason when this call must be answered by sdcv instead.
function Engine:lookup_words(words, dict_names)
    for _, w in ipairs(words) do
        if is_special(w) then
            return nil, "special query syntax: " .. w
        end
    end
    if not self.dicts then
        self:load()
    end
    if #self.dicts == 0 then
        return nil, "no dictionaries found"
    end
    local order = {}
    if dict_names and #dict_names > 0 then
        for _, name in ipairs(dict_names) do
            local d = self.by_name[name]
            if d then -- unknown names are skipped, like sdcv's unknown -u
                if not d.supported then
                    return nil, "unsupported dictionary enabled: " .. name
                end
                order[#order + 1] = d
            end
        end
    else
        -- Deliberate deviation from sdcv: sdcv is invoked once per dict dir
        -- (all data/dict results precede data/dict_ext per word) and queries
        -- same-bookname duplicates in both dirs, while the engine merges
        -- dirs, orders strictly by dict_names priority, and first-wins on
        -- duplicate booknames.
        for _, d in ipairs(self.dicts) do
            if not d.supported then
                return nil, "unsupported dictionary present: " .. (d.bookname or d.ifo_path)
            end
            order[#order + 1] = d
        end
    end
    -- Prepare every dictionary first so all cold large caches get queued by
    -- one lookup; a cold one defers this call to sdcv.
    local deferred
    for _, d in ipairs(order) do
        local ok, err, transient = self:_ensure_ready(d)
        if not ok then
            if transient then
                deferred = deferred or err
            else
                quarantine(d, err)
                return nil, "dictionary failed, deferring to sdcv: " .. err
            end
        end
    end
    if deferred then
        return nil, deferred
    end
    local all = {}
    for wi, word in ipairs(words) do
        local per = {}
        for _, d in ipairs(order) do
            local ok, entries = pcall(d.lookup, d, word)
            if not ok then
                -- quarantine this dictionary and let sdcv answer the call
                pcall(d.close, d)
                d.supported = false
                d.unsupported_reason = "lookup error: " .. tostring(entries)
                return nil, "dictionary failed, deferring to sdcv: " .. tostring(entries)
            end
            for _, r in ipairs(entries) do
                per[#per + 1] = { dict = d.bookname, word = r.word, definition = r.definition }
            end
        end
        all[wi] = per
    end
    return all
end

-- Resolve a single supported dictionary by bookname, or fall back to the first
-- supported dictionary in `fallback_names` (if given) or `self.dicts`.
function Engine:_resolve_dict(dict_name, fallback_names)
    if not self.dicts then
        self:load()
    end
    if dict_name and dict_name ~= "" then
        local d = self.by_name and self.by_name[dict_name]
        if d and d.supported then
            return d
        end
        return nil, "dictionary unavailable: " .. tostring(dict_name)
    end
    if type(fallback_names) == "table" then
        for _, name in ipairs(fallback_names) do
            local d = self.by_name and self.by_name[name]
            if d and d.supported then
                return d
            end
        end
    end
    for _, d in ipairs(self.dicts or {}) do
        if d.supported then
            return d
        end
    end
    return nil, "no supported dictionaries"
end

--- Return up to `count` adjacent headwords before/after `word` in `dict_name`.
-- @return { dict = bookname, prev = { ... }, next = { ... } } or nil, reason
function Engine:neighbors(dict_name, word, count, fallback_names)
    if type(word) ~= "string" or word == "" then
        return nil, "empty word"
    end
    local d, err = self:_resolve_dict(dict_name, fallback_names)
    if not d then
        return nil, err
    end
    local ready, why = self:_ensure_ready(d)
    if not ready then
        return nil, why
    end
    local ok, res = pcall(d.neighbors, d, word, count)
    if not ok then
        return nil, "neighbors error: " .. tostring(res)
    end
    return {
        dict = d.bookname,
        prev = res.prev or {},
        next = res.next or {},
    }
end

--- Exact lookup restricted to a single dictionary (used when stepping through
-- adjacent headwords inside the active StarDict dictionary).
-- @return array of { dict, word, definition } or nil, reason
function Engine:lookup_in_dict(dict_name, word)
    if type(word) ~= "string" or word == "" then
        return nil, "empty word"
    end
    local d, err = self:_resolve_dict(dict_name)
    if not d then
        return nil, err
    end
    local ready, why = self:_ensure_ready(d)
    if not ready then
        return nil, why
    end
    local ok, entries = pcall(d.lookup, d, word)
    if not ok then
        return nil, "lookup error: " .. tostring(entries)
    end
    local out = {}
    for _, r in ipairs(entries) do
        out[#out + 1] = { dict = d.bookname, word = r.word, definition = r.definition }
    end
    return out
end

--- Build (or load) sidecar caches for every supported dictionary.
function Engine:build_all()
    if not self.dicts then
        self:load()
    end
    local first_err
    for _, d in ipairs(self.dicts) do
        if d.supported then
            local ok, err = d:prepare_index()
            if not ok then
                first_err = first_err or err
            end
        end
    end
    if first_err then
        return nil, first_err
    end
    return true
end

--- Delete sidecar caches and rebuild from scratch, re-scanning dictionaries
-- (this also clears any quarantine from transient lookup failures).
function Engine:rebuild_all()
    if not self.dicts then
        self:load()
    end
    for _, d in ipairs(self.dicts) do
        d:close()
        d.ready = false
        os.remove(d:cache_path())
    end
    self.dicts = nil
    self.by_name = nil
    return self:build_all()
end

function Engine:status()
    if not self.dicts then
        self:load()
    end
    local st = {}
    for _, d in ipairs(self.dicts) do
        st[#st + 1] = {
            bookname = d.bookname or d.ifo_path,
            supported = d.supported,
            ready = d.ready or false,
            reason = d.unsupported_reason,
        }
    end
    return st
end

return M
