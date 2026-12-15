-- Editor-level half of remote-client-live.sh (LIVE_LUA=editor-live.lua): two translators, marie and jean, each
-- with their own tmodel (the model behind the Translate views) set up for the
-- remote database, against one handler served by this same Redux. The editor
-- calls are made where nothing can yield (inside a string.gsub callback, as a
-- stand-in for an ImGui draw or a web handler); the network waits happen in the
-- queue's own coroutine (remote-cache.lua) and the checks only wait for the
-- queues to drain.
--
-- Runs under the test binary as a luaunit suite:
--   LIVE_LUA=editor-live.lua common/remote-client-live.sh <pcsx-redux-tests>
-- or standalone with a full build:
--   EDITOR_LIVE=standalone TRANSLATIONS_COMMON=common \
--     pcsx-redux -cli -testmode -no-ui -webserver -webserver-port 18943 -dofile common/editor-live.lua
-- Env: TRANSLATIONS_COMMON, REMOTE_CLIENT_PORT, EDITOR_BREAK (queue | refresh:
-- break the cache layer, to show the checks catch it).

local common = assert(os.getenv('TRANSLATIONS_COMMON'), 'TRANSLATIONS_COMMON must name the common/ directory')
package.path = common .. '/?.lua;' .. package.path
local tdb = require 'tdb'
local remote = require 'remote'
local rh = require 'remote-http'
local rc = require 'remote-cache'
local tmodel = require 'tmodel'

local port = os.getenv('REMOTE_CLIENT_PORT') or '18943'
local base = 'http://127.0.0.1:' .. port .. '/api/v1/lua/'
local url = base .. 'tdb'
local brk = os.getenv('EDITOR_BREAK')
if brk == '' then brk = nil end
if brk == 'queue' then rc.enqueue = function() end end
if brk == 'refresh' then rc.refresh = function() end end

local tokens = { ['tok-marie'] = 'marie', ['tok-jean'] = 'jean' }
local auth = {}
function auth:authenticate(request)
    local v
    for k, x in pairs(request.headers or {}) do if k:lower() == 'authorization' then v = x[1] end end
    local who = v and tokens[v:match('^Bearer (.+)$') or '']
    if who then return who end
    return nil, 'unknown'
end
function auth:stamp(who, rec) local c = {} for k, v in pairs(rec) do c[k] = v end c.author = who return c end

local path = os.tmpname()
local server = tdb.backends.sqlite.open(path, {})
PCSX.WebServer.Handlers['tdb'] = remote.handler(server, auth)
PCSX.WebServer.Handlers['tdbping'] = function() return 'HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n' end

local sent = 0
local function send(opts, cb)
    sent = sent + 1
    return Support.File.httpRequest(opts, cb)
end

-- A tiny game: strings are text, tokens one { ch = c } per character.
local game = {
    open = function(target) return tdb.open(target) end,
    key = function(s) return s.key end,
    first = function() return 0 end,
    source = function(s, i) return { { ch = 'src' .. i } } end,
    hash = function() return 'h' end,
    editable = function(toks)
        local t = {}
        for _, k in ipairs(toks) do t[#t + 1] = k.ch end
        return table.concat(t)
    end,
    parse = function(s, text)
        local toks = {}
        for c in text:gmatch('.') do toks[#toks + 1] = { ch = c } end
        return toks
    end,
    originalBox = function() return {} end,
    saveContext = function() return {} end,
    defaultCharset = function() return {} end,
    glyph = {},
}
local script = { key = 'k1' }

local function editor(name, token)
    local M = tmodel.install({}, game)
    M.author = name
    M.remote = { url = url, token = token, httpRequest = send }
    return M
end

local pass, fail = 0, 0
local function eq(name, got, want)
    if got == want then
        pass = pass + 1
        print('PASS ' .. name)
    else
        fail = fail + 1
        print(string.format('FAIL %s: got %s want %s', name, tostring(got), tostring(want)))
    end
end
local function step(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        fail = fail + 1
        print('FAIL ' .. name .. ' raised: ' .. tostring(err))
    end
end

-- One pass of Redux's loop: a request to a handler that answers at once.
local function turn()
    local co = coroutine.running()
    local done = false
    Support.File.httpRequest({ url = base .. 'tdbping', timeout = 5000 }, function()
        done = true
        coroutine.resume(co)
    end)
    if not done then coroutine.yield() end
end

local function waitIdle(...)
    local models = { ... }
    for _ = 1, 300 do
        local all = true
        for _, m in ipairs(models) do
            if m.db and m.db.backend.idle and not m.db.backend:idle() then all = false end
        end
        if all then return true end
        turn()
    end
    return false
end

-- Runs fn where a yield is impossible, like a draw: inside a gsub callback.
-- Returns what fn returned, or raises what it raised.
local function nonYielding(fn)
    local out, err
    ('x'):gsub('x', function()
        local ok, a, b = pcall(fn)
        if ok then out = { a, b } else err = a end
    end)
    if err then error(err, 0) end
    return out[1], out[2]
end

local function text(M, i) return game.editable(M.db:get('k1', i).tokens) end

local function checks()
    local marie, jean = editor('marie', 'tok-marie'), editor('jean', 'tok-jean')
    step('open', function()
        nonYielding(function() marie.open(); jean.open() end)
        eq('both editors open the remote database', marie.db ~= nil and jean.db ~= nil, true)
        eq('open waits for nothing: queue still draining or done', waitIdle(marie, jean), true)
    end)

    local me
    step('marie-saves', function()
        local result, row = nonYielding(function()
            me = marie.loadEdit(script, 3)
            me.text = 'Bonjour'
            return marie.save(script, 3, me, marie.parse(script, me), me.base)
        end)
        eq('positive control: marie save from a non-yielding context answers saved', result, 'saved')
        eq('marie save is provisional version 1', row and row.version, 1)
        eq('marie cache holds her text at once', text(marie, 3), 'Bonjour')
        eq('the server has nothing yet (write is queued)', server:get('k1', 3), nil)
        eq('marie queue drains', waitIdle(marie), true)
        local s = server:get('k1', 3)
        eq('server row arrived at version 1', s and s.version, 1)
        eq('server row authored by marie', s and s.author, 'marie')
    end)

    step('jean-refreshes', function()
        eq('jean sees nothing before refresh', jean.db:get('k1', 3), nil)
        nonYielding(function() jean.tick(1000000) end)
        eq('jean queue drains', waitIdle(jean), true)
        local je = nonYielding(function() return jean.loadEdit(script, 3) end)
        eq('jean sees marie text after refresh', je.text, 'Bonjour')
        eq('jean edit base is version 1', je.base, 1)
        eq('jean sees marie as author', jean.db:get('k1', 3).author, 'marie')
        eq('jean saves over it', (nonYielding(function()
            je.text = 'Salut'
            return jean.save(script, 3, je, jean.parse(script, je), je.base)
        end)), 'saved')
        eq('jean queue drains after save', waitIdle(jean), true)
        local s = server:get('k1', 3)
        eq('server row is jean version 2', s and s.version == 2 and s.author, 'jean')
    end)

    step('marie-stale', function()
        eq('marie cache is still at version 1', marie.db:get('k1', 3).version, 1)
        local result = nonYielding(function()
            me.text = 'Coucou'
            return (marie.save(script, 3, me, marie.parse(script, me), 1))
        end)
        eq('stale write is first answered as saved (cache could not know)', result, 'saved')
        eq('marie queue drains', waitIdle(marie), true)
        eq('409 fed the conflict dialog: e.conflict set', me.conflict ~= nil, true)
        eq('conflict carries jean author', me.conflict and me.conflict.author, 'jean')
        eq('conflict carries version 2', me.conflict and me.conflict.version, 2)
        eq('conflict carries jean tokens', me.conflict and game.editable(me.conflict.tokens), 'Salut')
        eq('dialog opens: e.openConflict', me.openConflict, true)
        eq('e.base back to version the edit started from', me.base, 1)
        eq('marie cache now holds their row', text(marie, 3), 'Salut')
        eq('server row untouched by the stale write', server:get('k1', 3).version, 2)
        eq('conflict recorded in M.conflicts', #marie.conflicts, 1)

        local before = sent
        local again = nonYielding(function()
            return (marie.save(script, 3, me, marie.parse(script, me), 1))
        end)
        eq('stale against the refreshed cache conflicts without the network', again, 'conflict')
        eq('no request sent for it', sent, before)

        local keep = nonYielding(function()
            return (marie.save(script, 3, me, marie.parse(script, me), me.conflict.version))
        end)
        eq('keep mine saves on top of theirs', keep, 'saved')
        eq('queue drains', waitIdle(marie), true)
        local s = server:get('k1', 3)
        eq('server row is marie version 3', s and s.version == 3 and s.author, 'marie')
        eq('server text is the kept one', s and game.editable(tdb.deserialize(s.tokens)), 'Coucou')
    end)

    step('history', function()
        local first = nonYielding(function() return #jean.history(script, 3) end)
        eq('history reads empty until fetched', first, 0)
        eq('queue drains', waitIdle(jean), true)
        eq('then lists the three versions', #jean.history(script, 3), 3)
    end)

    step('two-saves-in-a-row', function()
        local e = nonYielding(function() return marie.loadEdit(script, 4) end)
        nonYielding(function()
            e.text = 'a'
            marie.save(script, 4, e, marie.parse(script, e), e.base)
            e.text = 'ab'
            marie.save(script, 4, e, marie.parse(script, e), e.base)
        end)
        eq('queue drains', waitIdle(marie), true)
        eq('second queued save applies on top of the first, no conflict', server:get('k1', 4).version, 2)
        eq('no conflict raised', e.conflict, nil)
    end)

    step('refused-token', function()
        local bad = editor('nobody', 'tok-nobody')
        nonYielding(function() bad.open() end)
        waitIdle(bad)
        local e = nonYielding(function() return bad.loadEdit(script, 9) end)
        nonYielding(function()
            e.text = 'x'
            bad.save(script, 9, e, bad.parse(script, e), e.base)
        end)
        eq('queue drains', waitIdle(bad), true)
        eq('failed write reports the refusal', tostring(e.error):find('refused the token', 1, true) ~= nil, true)
        eq('cache goes back to no row', bad.db:get('k1', 9), nil)
        eq('server never saw it', server:get('k1', 9), nil)
    end)

    step('cache-transaction-read-only', function()
        local before = sent
        local v = nonYielding(function()
            return marie.db:transaction(function(tx) local r = tx:get('k1', 3) return r and r.version end)
        end)
        eq('read inside a cache transaction answers', v ~= nil, true)
        local ok, err = pcall(function() nonYielding(function()
            marie.db:transaction(function(tx)
                tx:put({ key = 'k1', idx = 7, srcHash = 'h', tokens = { { ch = 'T' } }, status = 1 }, 0)
            end)
        end) end)
        eq('write inside a cache transaction raises', ok, false)
        eq('with the no-transaction message', tostring(err):find('no transactions', 1, true) ~= nil, true)
        eq('the refused write is not cached', marie.db:get('k1', 7), nil)
        eq('and nothing was queued or sent', marie.db.backend:idle() and sent == before, true)
        eq('setting write inside a cache transaction raises', pcall(function() nonYielding(function()
            marie.db:transaction(function(tx) tx.backend:setSetting('target_language', 'de') end)
        end) end), false)
        eq('setting unchanged in the cache', marie.db.backend:getSetting('target_language') ~= 'de', true)
    end)

    step('old-path-control', function()
        local old = tdb.open { backend = 'remote', path = { url = url, token = 'tok-marie', httpRequest = send } }
        local ok = pcall(function() nonYielding(function() return old:get('k1', 3) end) end)
        eq('control: plain remote backend raises where it cannot yield', ok, false)
    end)

    step('local-unchanged', function()
        local lp = os.tmpname()
        local L = tmodel.install({}, game)
        L.author = 'lena'
        L.open(lp)
        local e = L.loadEdit(script, 1)
        e.text = 'a'
        local r, row = L.save(script, 1, e, L.parse(script, e), e.base)
        eq('local save is synchronous, saved', r, 'saved')
        eq('local row version 1 readable at once', L.db:get('k1', 1).version, 1)
        local stale = L.save(script, 1, e, L.parse(script, e), 0)
        eq('local stale save conflicts synchronously', stale, 'conflict')
        eq('tick and refresh do nothing locally', (L.tick(1e9)), nil)
        eq('no watch or conflict state used locally', next(L.watched) == nil and #L.conflicts == 0, true)
        L.db:close()
        os.remove(lp)
    end)

    print(string.format('summary: %d passed, %d failed%s', pass, fail, brk and (' (broken: ' .. brk .. ')') or ''))
    os.remove(path)
    return fail
end

if os.getenv('EDITOR_LIVE') == 'standalone' then
    rh.run(checks, function(ok, res)
        if not ok then print('FAIL checks raised: ' .. tostring(res)) end
        PCSX.quit(ok and res == 0 and 0 or 1)
    end)
else
    TestEditorLive = {}
    function TestEditorLive:test_twoEditors()
        require('luaunit').assertEquals(checks(), 0)
    end
end
