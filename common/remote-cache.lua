-- The editor's view of a remote translation database: a local cache with a
-- write queue, so code that cannot yield (an ImGui draw, a web handler) can
-- use the remote backend (remote-http.lua yields the running coroutine to wait
-- for the network, and those callers have none).
--
--   local b = require('remote-cache').wrap(client, { run = rh.run, onConflict = f, onFail = f })
--
-- It is a tdb backend (get, compareAndSet, query, history, settings, glyphs).
-- Reads are answered from the cache and never touch the network. A history,
-- setting or glyph list that is not cached yet reads as empty and is fetched
-- in the background. refresh() pulls every string row and the known settings
-- and glyphs, and is how other translators' edits arrive.
--
-- compareAndSet checks the expected version against the cached row, so a stale
-- edit conflicts at once. Otherwise it answers as saved with a provisional row
-- (version + 1), applies that to the cache and queues the real call. One
-- worker coroutine drains the queue in order. When the server answers:
--   200  the stored row replaces the provisional one;
--   409  their row replaces it, onConflict(kind, rec, theirs) is called, and
--        queued writes to the same row are dropped with it (they were built
--        on a version that never existed);
--   an error (unreachable, refused token), the cache goes back to what it held
--        before the write, same drops, and onFail(kind, rec, message) is called.
-- kind is 'string', 'glyph' or 'setting' (settings only fail: the old value goes
-- back and later writes to it are dropped). A refresh that fails leaves the
-- cache as it was and sets refreshError (cleared by the next one that works).
-- idle() says whether the queue is empty and
-- the worker finished.
--
-- Offline: an error the server never answered (unreachable, or a 5xx from a
-- proxy in front of it) does not fail a write. The write goes back to the head
-- of the queue, offline is set to the message, and tick(now) retries the queue
-- after a delay that doubles up to 30 seconds; the first call that gets an
-- answer clears offline. pendingWrites() counts the writes still to send.
-- With opts.snapshot (a path prefix) and opts.snapshotKey (the server URL),
-- the cache is saved to <prefix>-rows.lua by tick at most every 2 seconds and
-- the write queue to <prefix>-queue.lua whenever it changes, and wrap loads
-- both back when the key matches, so a closed page reopens with its rows and
-- sends the writes it still owed. A write replayed against a row the server
-- changed in between comes back as a 409 and goes through onConflict.

local C = {}
C.__index = C

local function skey(key, idx) return key .. '\0' .. tostring(idx) end
local function gkey(lang, ch) return lang .. '\0' .. ch end
local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end

function C.wrap(client, opts)
    opts = opts or {}
    return setmetatable({
        client = client,
        run = opts.run,
        onConflict = opts.onConflict or function() end,
        onFail = opts.onFail or function() end,
        rows = {}, glyphRows = {}, settings = {}, hist = {}, ghist = {}, glyphLangs = {},
        pending = {}, queue = {}, working = false, asked = {}, refreshes = 0, closed = false,
        snapshot = opts.snapshot, snapshotKey = opts.snapshotKey, retryDelay = 2,
    }, C):load()
end

local function offlineError(message)
    return message:find('^remote database unreachable') ~= nil or message:find('^remote database error 5%d%d') ~= nil
end

-- A plain-data serializer for the snapshot files, loaded back with an empty environment.
local function serialize(v, out)
    local t = type(v)
    if t == 'table' then
        out[#out + 1] = '{'
        for k, x in pairs(v) do
            out[#out + 1] = '['
            serialize(k, out)
            out[#out + 1] = ']='
            serialize(x, out)
            out[#out + 1] = ','
        end
        out[#out + 1] = '}'
    elseif t == 'string' then
        out[#out + 1] = string.format('%q', v)
    elseif t == 'number' then
        out[#out + 1] = string.format('%.17g', v)
    elseif t == 'boolean' then
        out[#out + 1] = tostring(v)
    else
        out[#out + 1] = 'nil'
    end
end

local function writeFile(path, value)
    local out = { 'return ' }
    serialize(value, out)
    local tmp = path .. '.tmp'
    local f = io.open(tmp, 'wb')
    if not f then return end
    f:write(table.concat(out))
    f:close()
    os.remove(path)
    os.rename(tmp, path)
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    local chunk
    if setfenv then
        chunk = loadstring(text, '=snapshot')
        if chunk then setfenv(chunk, {}) end
    else
        chunk = load(text, '=snapshot', 't', {})
    end
    if not chunk then return nil end
    local ok, value = pcall(chunk)
    return ok and type(value) == 'table' and value or nil
end

function C:idle() return not self.working and #self.queue == 0 end

function C:pendingWrites()
    local n = 0
    for _, o in ipairs(self.queue) do if o.save then n = n + 1 end end
    return n + (self.inFlight and self.inFlight.save and 1 or 0)
end

-- Runs queued operations in order, in one coroutine (self.run) so the
-- transport may yield. An inline transport finishes before enqueue returns.
function C:enqueue(op)
    self.queue[#self.queue + 1] = op
    if op.save then self:saveQueue() end
    if not self.offline then self:start() end
end

function C:start()
    if self.working then return end
    self.working = true
    self.run(function()
        while #self.queue > 0 and not self.closed do
            local o = table.remove(self.queue, 1)
            self.inFlight = o
            local ok, err = pcall(o.go, self, o)
            self.inFlight = nil
            if ok then
                self.offline, self.retryDelay = nil, 2
            elseif offlineError(tostring(err)) then
                self.offline = tostring(err)
                if o.save then
                    table.insert(self.queue, 1, o)
                elseif o.fail then
                    o.fail(self, o, tostring(err))
                end
                break
            else
                self.lastError = tostring(err)
                if o.fail then o.fail(self, o, tostring(err)) end
            end
            if o.save then self:saveQueue() end
        end
    end, function(ok, err)
        self.working = false
        if not ok then self.lastError = tostring(err) end
        if self.offline then
            self.retryAt = (self.clock or os.time)() + self.retryDelay
            self.retryDelay = math.min(self.retryDelay * 2, 30)
        end
    end)
end

-- Called from the editor's frame: retries an offline queue when its delay is
-- up, and saves the cache snapshot when it changed.
function C:tick(now)
    now = now or os.time()
    if self.offline and not self.working and now >= (self.retryAt or 0) then self:start() end
    if self.snapshot and self.rowsDirty and now - (self.savedAt or 0) >= 2 then
        self.savedAt, self.rowsDirty = now, false
        writeFile(self.snapshot .. '-rows.lua', { key = self.snapshotKey, rows = self.rows,
            glyphRows = self.glyphRows, settings = self.settings })
    end
end

function C:saveQueue()
    self.rowsDirty = true
    if not self.snapshot then return end
    local list = {}
    local function add(o) if o and o.save then list[#list + 1] = o.save end end
    add(self.inFlight)
    for _, o in ipairs(self.queue) do add(o) end
    writeFile(self.snapshot .. '-queue.lua', { key = self.snapshotKey, writes = list })
end

function C:load()
    if not self.snapshot then return self end
    local rows = readFile(self.snapshot .. '-rows.lua')
    if rows and rows.key == self.snapshotKey then
        self.rows, self.glyphRows, self.settings = rows.rows or {}, rows.glyphRows or {}, rows.settings or {}
    end
    local q = readFile(self.snapshot .. '-queue.lua')
    if q and q.key == self.snapshotKey then
        for _, w in ipairs(q.writes or {}) do self:replay(w) end
    end
    return self
end

local function settle(self, op)
    self.pending[op.row] = (self.pending[op.row] or 1) - 1
    if self.pending[op.row] <= 0 then self.pending[op.row] = nil end
end

-- Drops queued writes to the same row as op, undoing their provisional state.
-- The queue is replaced before any callback runs, so a write a callback
-- queues (a retry) stays queued.
local function dropSame(self, op, kind, message, theirs)
    local keep, dropped = {}, {}
    for _, o in ipairs(self.queue) do
        if o.row == op.row and o.kind == kind then
            settle(self, o)
            dropped[#dropped + 1] = o
        else
            keep[#keep + 1] = o
        end
    end
    self.queue = keep
    for _, o in ipairs(dropped) do
        if message then self.onFail(kind, o.rec, message) else self.onConflict(kind, o.rec, theirs) end
    end
end

local function failWrite(self, op, message)
    settle(self, op)
    self.store(self, op.row, op.prev)
    dropSame(self, op, op.kind, message)
    self.onFail(op.kind, op.rec, message)
end

function C.store(self, row, value)
    local tbl = row:sub(1, 1) == 'g' and self.glyphRows or self.rows
    tbl[row:sub(2)] = value
    self.rowsDirty = true
end

-- Reads: from the cache.
function C:get(key, idx) return self.rows[skey(key, idx)] end
function C:getGlyph(lang, ch) return self.glyphRows[gkey(lang, ch)] end

function C:query(filter)
    filter = filter or {}
    local list = {}
    for _, r in pairs(self.rows) do
        if (filter.status == nil or r.status == filter.status)
            and (filter.script == nil or r.key == filter.script)
            and (filter.author == nil or r.author == filter.author)
            and (filter.deleted or not r.deletedAt) then
            list[#list + 1] = r
        end
    end
    table.sort(list, function(a, b) if a.key ~= b.key then return a.key < b.key end return a.idx < b.idx end)
    return list
end

function C:glyphs(lang, deleted)
    self.glyphLangs[lang] = true
    if not self.asked['gl' .. lang] then self:fetchGlyphs(lang) end
    local list = {}
    for _, r in pairs(self.glyphRows) do
        if r.lang == lang and (deleted or not r.deletedAt) then list[#list + 1] = r end
    end
    table.sort(list, function(a, b) return a.ch < b.ch end)
    return list
end

local function cached(self, store, k, fetch)
    local e = store[k]
    if not e or e.stale then
        if not self.asked['h' .. k] then
            self.asked['h' .. k] = true
            fetch()
        end
    end
    return e and e.list or {}
end

function C:history(key, idx)
    local k = skey(key, idx)
    return cached(self, self.hist, k, function()
        self:enqueue { kind = 'read', go = function(s)
            local list = s.client:history(key, idx)
            s.hist[k] = { list = list }
            s.asked['h' .. k] = nil
        end, fail = function(s) s.asked['h' .. k] = nil end }
    end)
end

function C:glyphHistory(lang, ch)
    local k = gkey(lang, ch)
    return cached(self, self.ghist, k, function()
        self:enqueue { kind = 'read', go = function(s)
            local list = s.client:glyphHistory(lang, ch)
            s.ghist[k] = { list = list }
            s.asked['h' .. k] = nil
        end, fail = function(s) s.asked['h' .. k] = nil end }
    end)
end

function C:getSetting(name)
    if not self.asked['s' .. name] then
        self.asked['s' .. name] = true
        self:fetchSetting(name)
    end
    return self.settings[name]
end

function C:fetchSetting(name)
    self:enqueue { kind = 'read', go = function(s)
        local v = s.client:getSetting(name)
        if v ~= nil and not s.pending['n' .. name] then s.settings[name] = v end
    end, fail = function(s) s.asked['s' .. name] = nil end }
end

function C:fetchGlyphs(lang)
    self.asked['gl' .. lang] = true
    self:enqueue { kind = 'read', go = function(s)
        local list = s.client:glyphs(lang, true)
        for _, r in ipairs(list) do
            local k = gkey(lang, r.ch)
            if not s.pending['g' .. k] then s.glyphRows[k] = r end
        end
    end, fail = function(s) s.asked['gl' .. lang] = nil end }
end

-- Fetches every string row (deleted ones too), the settings and the glyph
-- languages asked for. Rows with a write in flight keep their provisional state.
function C:refresh()
    self.refreshes = self.refreshes + 1
    self:enqueue { kind = 'read', fail = function(s, _, message) s.refreshError = message end, go = function(s)
        local list = s.client:query { deleted = true }
        for _, r in ipairs(list) do
            local k = skey(r.key, r.idx)
            if not s.pending['s' .. k] then s.rows[k] = r end
        end
        for name in pairs(s.asked) do
            if name:sub(1, 1) == 's' then
                local v = s.client:getSetting(name:sub(2))
                if v ~= nil and not s.pending['n' .. name:sub(2)] then s.settings[name:sub(2)] = v end
            end
        end
        for lang in pairs(s.glyphLangs) do
            for _, r in ipairs(s.client:glyphs(lang, true)) do
                local k = gkey(lang, r.ch)
                if not s.pending['g' .. k] then s.glyphRows[k] = r end
            end
        end
        for k, e in pairs(s.hist) do e.stale = true end
        for k, e in pairs(s.ghist) do e.stale = true end
        s.refreshedAt = (s.refreshedAt or 0) + 1
        s.refreshError = nil
        s.rowsDirty = true
    end }
end

local function writable(self)
    if (self.txDepth or 0) > 0 then
        error('remote database has no transactions: a write inside db:transaction is refused', 0)
    end
end

local calls = {
    string = function(c, r, e, n) return c:compareAndSet(r, e, n) end,
    glyph = function(c, r, e, n) return c:compareAndSetGlyph(r, e, n) end,
}

local queueWrite

local function write(self, kind, rec, expected, now, cur, curKey)
    writable(self)
    local curV = cur and cur.version or 0
    if curV ~= expected then return false, cur end
    local stored = copy(rec)
    stored.version, stored.createdAt, stored.updatedAt = curV + 1, cur and cur.createdAt or now, now
    local row = (kind == 'glyph' and 'g' or 's') .. curKey
    self.pending[row] = (self.pending[row] or 0) + 1
    self.store(self, row, stored)
    queueWrite(self, kind, rec, expected, now, cur, curKey)
    return true, stored
end

-- The queued half of a write, also what a snapshot replays: the cache already
-- holds the provisional row.
queueWrite = function(self, kind, rec, expected, now, cur, curKey)
    local call = calls[kind]
    local row = (kind == 'glyph' and 'g' or 's') .. curKey
    local tdbHist = kind == 'glyph' and self.ghist or self.hist
    local hk = curKey
    local op = { kind = kind, row = row, rec = rec, prev = cur,
        save = { kind = kind, rec = rec, expected = expected, now = now, prev = cur, key = curKey } }
    op.go = function(s)
        local ok, theirs = call(s.client, rec, expected, now)
        settle(s, op)
        if s.closed then return end
        local h = tdbHist[hk]
        if h then h.stale = true end
        if ok then
            s.store(s, row, theirs)
        else
            s.store(s, row, theirs)
            dropSame(s, op, kind, nil, theirs)
            s.onConflict(kind, rec, theirs)
        end
    end
    op.fail = function(s, o, message) failWrite(s, o, message) end
    self:enqueue(op)
end

function C:compareAndSet(rec, expected, now)
    return write(self, 'string', rec, expected, now, self.rows[skey(rec.key, rec.idx)], skey(rec.key, rec.idx))
end

function C:compareAndSetGlyph(rec, expected, now)
    return write(self, 'glyph', rec, expected, now, self.glyphRows[gkey(rec.lang, rec.ch)], gkey(rec.lang, rec.ch))
end

-- Puts a write from the queue snapshot back in the queue (load).
function C:replay(w)
    if w.kind == 'setting' then return self:queueSetting(w.name, w.value, w.prev) end
    local row = (w.kind == 'glyph' and 'g' or 's') .. w.key
    self.pending[row] = (self.pending[row] or 0) + 1
    queueWrite(self, w.kind, w.rec, w.expected, w.now, w.prev, w.key)
end

function C:setSetting(name, value)
    writable(self)
    local prev = self.settings[name]
    self.settings[name] = value
    self.rowsDirty = true
    self:queueSetting(name, value, prev)
end

function C:queueSetting(name, value, prev)
    local op = { kind = 'setting', row = 'n' .. name, rec = { name = name, value = value }, prev = prev,
        save = { kind = 'setting', name = name, value = value, prev = prev } }
    self.asked['s' .. name] = true
    -- Pending writes are counted in self.pending under the row 'n' .. name, apart
    -- from the values, so a setting may have any name.
    self.pending[op.row] = (self.pending[op.row] or 0) + 1
    op.go = function(s)
        s.client:setSetting(name, value)
        settle(s, op)
    end
    -- A refused write puts back what the setting held before it, and drops the
    -- queued writes to the same setting that were built on it.
    op.fail = function(s, o, message)
        settle(s, o)
        s.settings[name] = o.prev
        dropSame(s, o, 'setting', message)
        s.onFail('setting', o.rec, message)
    end
    self:enqueue(op)
end

-- Read-only, as on the client (remote.lua): a queued write cannot be taken
-- back if fn raises after it, so a write inside fn raises before it is cached
-- or queued.
local function pack(...) return { n = select('#', ...), ... } end
function C:transaction(fn)
    self.txDepth = (self.txDepth or 0) + 1
    local res = pack(pcall(fn, self))
    self.txDepth = self.txDepth - 1
    if not res[1] then error(res[2], 0) end
    return unpack(res, 2, res.n)
end
function C:close() self.closed = true end

return C
