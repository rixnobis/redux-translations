-- Tests for remote.lua: two translators through one handler, in process.
--   pcsx-redux -cli -dofile common/remote-test.lua
-- The handler runs over a real tdb sqlite backend (this build needs PCSX.SQLite).
-- Auth is a minimal fake with auth.lua's interface; common/auth-test.lua
-- tests the real one.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. package.path
local tdb = require 'tdb'
local remote = require 'remote'

local pass, fail = 0, 0
local function eq(name, got, want)
    if got == want then pass = pass + 1 else
        fail = fail + 1
        print(string.format('FAIL %s: got %s, want %s', name, tostring(got), tostring(want)))
    end
end

local tokens = { ['tok-marie'] = 'marie', ['tok-jean'] = 'jean' }
local fake = {}
function fake:authenticate(request)
    local v
    for k, x in pairs(request.headers or {}) do if k:lower() == 'authorization' then v = x[1] end end
    local who = v and tokens[v:match('^Bearer (.+)$') or '']
    if who then return who end
    return nil, 'unknown'
end
function fake:stamp(who, rec) local c = {} for k, v in pairs(rec) do c[k] = v end c.author = who return c end

local path = os.tmpname()
local server = tdb.backends.sqlite.open(path, {})
local handler = remote.handler(server, fake)
local function transport(request)
    local resp = handler(request)
    local status, body = resp:match('^HTTP/1%.1 (%d+) [^\r]*\r\nContent%-Length: %d+\r\n\r\n(.*)$')
    return tonumber(status), body
end
local function db(token)
    return tdb.open({ backend = 'remote', path = { transport = transport, token = token } })
end
tdb.backends.remote = { open = function(opts) return remote.client(opts) end }

local marie, jean = db('tok-marie'), db('tok-jean')
local rowA = { key = 'k1', idx = 3, srcHash = 'h', tokens = { { ch = 'B' }, { ch = 'o' } }, status = tdb.status.draft }

-- A write goes through, authored by the token's translator, whatever the row said.
local ok, stored = marie:put({ key = 'k1', idx = 3, srcHash = 'h', tokens = rowA.tokens, status = 1, author = 'jean' }, 0)
eq('first write ok', ok, true)
eq('author stamped from the token', stored and stored.author, 'marie')
eq('version 1', stored and stored.version, 1)

-- The other translator reads it, then both write from version 1: one wins, one gets the stored row back.
local seen = jean:get('k1', 3)
eq('jean reads marie\'s row', seen and seen.author, 'marie')
eq('tokens survive the wire', seen and #seen.tokens, 2)
local ok2, s2 = jean:put({ key = 'k1', idx = 3, srcHash = 'h', tokens = { { ch = 'X' } }, status = 1 }, 1)
eq('jean writes v1 -> v2', ok2, true)
eq('v2 authored by jean', s2 and s2.author, 'jean')
local ok3, theirs = marie:put({ key = 'k1', idx = 3, srcHash = 'h', tokens = { { ch = 'Y' } }, status = 1 }, 1)
eq('marie writes a stale v1', ok3, false)
eq('conflict returns the stored row', theirs and theirs.author, 'jean')
eq('and its version', theirs and theirs.version, 2)
local ok4 = marie:put({ key = 'k1', idx = 3, srcHash = 'h', tokens = { { ch = 'Y' } }, status = 1 }, 2)
eq('marie retries at v2', ok4, true)

-- History shows both authors in order.
local h = jean:history('k1', 3)
eq('three versions', #h, 3)
eq('v1 marie', h[1] and h[1].author, 'marie')
eq('v2 jean', h[2] and h[2].author, 'jean')
eq('v3 marie', h[3] and h[3].author, 'marie')

-- Query goes through, with a filter.
local n = 0
for _ in jean:query({ author = 'marie' }) do n = n + 1 end
eq('query by author', n, 1)

-- An unknown token is refused before anything is written.
local bad = db('tok-nobody')
local refused = pcall(bad.put, bad, { key = 'k2', idx = 1, tokens = { { ch = 'Z' } } }, 0)
eq('bad token raises', refused, false)
eq('nothing written', marie:get('k2', 1), nil)

-- Settings roundtrip through the wire.
eq('unset setting is nil', marie.backend:getSetting('nope'), nil)
eq('default target language', marie.backend:getSetting('target_language'), 'fr')
marie.backend:setSetting('target_language', 'de')
eq('setting read by the other translator', jean.backend:getSetting('target_language'), 'de')
marie.backend:setSetting('target_language', 'fr')
eq('setting overwritten', jean.backend:getSetting('target_language'), 'fr')

-- Glyphs: write, stale write, history with two authors.
local g1 = { lang = 'fr', ch = 'e', width = 8, height = 12, data = 'abc', author = 'jean', note = 'n' }
local gok, gs = marie.backend:compareAndSetGlyph(g1, 0, 100)
eq('glyph write ok', gok, true)
eq('glyph author stamped from the token', gs and gs.author, 'marie')
eq('glyph version 1', gs and gs.version, 1)
local g2 = { lang = 'fr', ch = 'e', width = 9, height = 12, data = 'abd' }
local gok2, gs2 = jean.backend:compareAndSetGlyph(g2, 1, 200)
eq('glyph v1 -> v2', gok2, true)
eq('glyph v2 author', gs2 and gs2.author, 'jean')
local gok3, gcur = marie.backend:compareAndSetGlyph({ lang = 'fr', ch = 'e', width = 7, height = 12, data = 'zzz' }, 1, 300)
eq('stale glyph write is false', gok3, false)
eq('stale glyph returns stored row author', gcur and gcur.author, 'jean')
eq('stale glyph returns stored row version', gcur and gcur.version, 2)
eq('stale glyph returns stored data', gcur and gcur.data, 'abd')
local gg = jean.backend:getGlyph('fr', 'e')
eq('getGlyph width', gg and gg.width, 9)
eq('getGlyph missing', jean.backend:getGlyph('fr', 'q'), nil)
local gh = jean.backend:glyphHistory('fr', 'e')
eq('glyph history length', #gh, 2)
eq('glyph history v1 author', gh[1] and gh[1].author, 'marie')
eq('glyph history v2 author', gh[2] and gh[2].author, 'jean')
eq('glyphs lists live', #marie.backend:glyphs('fr'), 1)
marie.backend:compareAndSetGlyph({ lang = 'fr', ch = 'e', width = 9, height = 12, data = 'abd', deletedAt = 400 }, 2, 400)
eq('glyphs hides deleted', #marie.backend:glyphs('fr'), 0)
eq('glyphs can include deleted', #marie.backend:glyphs('fr', true), 1)

-- Binary-safe: every byte, plus & = newline and percent, through encode/decode and the wire.
local bytes = {}
for i = 0, 255 do bytes[#bytes + 1] = string.char(i) end
local bin = table.concat(bytes) .. '&=\n&&==%25\r\n'
local back = remote.decode(remote.encode({ data = bin, n = 1.5 }))
eq('encode/decode binary', back.data, bin)
eq('encode/decode number', back.n, 1.5)
eq('encoded record has no raw newline', remote.encode({ data = bin }):find('\n', 1, true), nil)
local bok = marie.backend:compareAndSetGlyph({ lang = 'fr', ch = 'b', width = 8, height = 16, data = bin }, 0, 500)
eq('binary glyph written', bok, true)
local bb = jean.backend:getGlyph('fr', 'b')
eq('binary glyph survives the wire and the database', bb and bb.data, bin)
eq('binary glyph length', bb and #bb.data, #bin)

-- Staleness: the client's current srcHash against the stored row's. Reads flag, never rewrite.
local sok, sstored = marie:put({ key = 'k3', idx = 1, srcHash = 'old', tokens = { { ch = 'Q' } }, status = 2 }, 0)
eq('stale fixture written', sok, true)
local before = jean:history('k3', 1)
local stored3 = server:get('k3', 1).tokens
local diff = jean.backend:get('k3', 1, 'new')
eq('differing srcHash is stale', diff and diff.stale, true)
eq('stale row still has stored srcHash', diff and diff.srcHash, 'old')
eq('stale row still has stored translation', diff and diff.tokens, stored3)
eq('stale row keeps its status', diff and diff.status, 2)
local same = jean.backend:get('k3', 1, 'old')
eq('equal srcHash is not stale', same and same.stale, nil)
eq('equal srcHash returns the row', same and same.version, 1)
local none = jean.backend:get('k3', 1)
eq('no srcHash sent is not stale', none and none.stale, nil)
eq('no srcHash still returns the row', none and none.version, 1)
eq('stale read of a missing row is nil', jean.backend:get('nope', 9, 'new'), nil)
local after = jean:get('k3', 1)
eq('stored translation unchanged after stale read', after and after.tokens[1].ch, 'Q')
eq('stored srcHash unchanged after stale read', after and after.srcHash, 'old')
eq('stored version unchanged after stale read', after and after.version, 1)
eq('stored row carries no stale field', after and after.stale, nil)
eq('no history written by stale reads', #jean:history('k3', 1), #before)

-- The same through query, each row against its own hash: only the rows whose hash differs are flagged.
marie:put({ key = 'k3', idx = 2, srcHash = 'two', tokens = { { ch = 'R' } }, status = 2 }, 0)
marie:put({ key = 'k3', idx = 5, srcHash = 'five', tokens = { { ch = 'S' } }, status = 2 }, 0)
local hashes = { { key = 'k3', idx = 1, srcHash = 'new' }, { key = 'k3', idx = 2, srcHash = 'two' } }
local flags = {}
for _, r in ipairs(jean.backend:query({ script = 'k3' }, hashes)) do flags[r.idx] = r.stale end
eq('query flags the differing row', flags[1], true)
eq('query does not flag the row matching its own hash', flags[2], nil)
eq('query does not flag a row with no hash sent', flags[5], nil)
local nflags = 0
for _, r in ipairs(jean.backend:query({ script = 'k3' })) do if r.stale then nflags = nflags + 1 end end
eq('query without hashes flags nothing', nflags, 0)
local qrow = jean.backend:query({ script = 'k3' }, hashes)[1]
eq('query keeps the stored translation', qrow and qrow.tokens, stored3)
eq('query leaves history alone', #jean:history('k3', 1), #before)
local viaTdb = {}
for r in jean:query({ script = 'k3' }) do viaTdb[#viaTdb + 1] = r end
eq('tdb query rows are not stale', viaTdb[1] and viaTdb[1].stale, nil)

-- No server-side transactions: a read-only transaction runs and returns its values,
-- a write inside one raises before it is sent, and the depth resets after the error.
local tr, tv = marie:transaction(function(tx) local r = tx:get('k1', 3) return r and r.version, 'second' end)
eq('read-only transaction returns', tr, 3)
eq('read-only transaction second value', tv, 'second')
local tok, terr = pcall(marie.transaction, marie, function(tx)
    tx:put({ key = 'k4', idx = 1, srcHash = 'h', tokens = { { ch = 'T' } }, status = 1 }, 0)
end)
eq('write inside a transaction raises', tok, false)
eq('with the no-transaction message', tostring(terr):find('no transactions', 1, true) ~= nil, true)
eq('the refused write was not sent', jean:get('k4', 1), nil)
eq('setting write inside a transaction raises', pcall(marie.transaction, marie, function(tx)
    tx.backend:setSetting('target_language', 'de') end), false)
eq('setting unchanged', jean.backend:getSetting('target_language'), 'fr')
eq('glyph write inside a transaction raises', pcall(marie.transaction, marie, function(tx)
    tx.backend:compareAndSetGlyph({ lang = 'fr', ch = 't', width = 8, height = 12, data = 'x' }, 0, 600) end), false)
eq('glyph not written', jean.backend:getGlyph('fr', 't'), nil)
local after = marie:put({ key = 'k4', idx = 1, srcHash = 'h', tokens = { { ch = 'T' } }, status = 1 }, 0)
eq('a write after the refused transaction goes through', after, true)

-- CORS for a browser client on another origin.
local site = 'https://tools.psx.dev'
local reached = 0
local wrapped = remote.cors(function(request) reached = reached + 1 return handler(request) end, { site })
local function cors(method, origin, token)
    local h = {}
    if origin then h.Origin = { origin } end
    if token then h.Authorization = { 'Bearer ' .. token } end
    return wrapped({ method = method, headers = h, form = { op = { 'get' }, key = { 'k1' }, idx = { '3' } }, body = '' })
end
local r = cors('OPTIONS', site)
eq('preflight 204', r:match('^HTTP/1%.1 (%d+)'), '204')
eq('preflight allows the origin', r:match('Access%-Control%-Allow%-Origin: ([^\r]+)'), site)
eq('preflight allows Authorization', r:match('Allow%-Headers: [^\r]*Authorization') ~= nil, true)
eq('preflight does not reach the handler', reached, 0)
r = cors('OPTIONS', 'https://evil.example')
eq('preflight from another origin refused', r:match('^HTTP/1%.1 (%d+)'), '403')
eq('refused preflight has no allow-origin', r:find('Allow%-Origin') == nil, true)
r = cors('POST', site, 'tok-marie')
eq('allowed origin gets its answer', r:match('^HTTP/1%.1 (%d+)'), '200')
eq('answer carries allow-origin', r:match('Access%-Control%-Allow%-Origin: ([^\r]+)'), site)
eq('answer body intact', r:match('\r\n\r\n(.*)$') ~= nil and #r:match('\r\n\r\n(.*)$') == tonumber(r:match('Content%-Length: (%d+)')), true)
r = cors('POST', site, 'tok-nobody')
eq('allowed origin, bad token still 401', r:match('^HTTP/1%.1 (%d+)'), '401')
r = cors('POST', 'https://evil.example', 'tok-marie')
eq('other origin gets no allow-origin', r:find('Allow%-Origin') == nil, true)

os.remove(path)
print(string.format('%d passed, %d failed', pass, fail))
PCSX.quit(fail > 0 and 1 or 0)
