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

os.remove(path)
print(string.format('%d passed, %d failed', pass, fail))
PCSX.quit(fail > 0 and 1 or 0)
