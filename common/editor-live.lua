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
-- or with a full build, from the repository root. A full build's httpRequest is
-- answered one loop pass at a time; editor-live-fakeharness.lua stands in for
-- that here, answering from the same web handler:
--   EDITOR_LIVE=standalone TRANSLATIONS_COMMON=common \
--     pcsx-redux -cli -testmode -no-ui -webserver -webserver-port 18943 \
--     -dofile common/editor-live-fakeharness.lua -dofile common/editor-live.lua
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
-- down = true plays an unreachable server: every request goes to a port
-- nothing listens on, so it fails as a refused connection, never reaching the handler.
local down = false
local function send(opts, cb)
    sent = sent + 1
    if down then
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.url = 'http://127.0.0.1:1/'
        return Support.File.httpRequest(o, cb)
    end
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

    step('offline', function()
        -- Offline work: edits queue while the server is unreachable, survive a
        -- reload through the snapshot files, and go out when it answers again.
        local function stopped(M)
            for _ = 1, 300 do
                if not M.db.backend.working then return true end
                turn()
            end
            return false
        end
        local prefix = os.tmpname()
        local M = editor('marie', 'tok-marie')
        M.cacheFile = prefix
        nonYielding(function() M.open() end)
        eq('offline: opens online', waitIdle(M), true)
        down = true
        local e = nonYielding(function() return M.loadEdit(script, 900) end)
        eq('offline: save answers saved', (nonYielding(function()
            e.text = 'Hors ligne'
            return M.save(script, 900, e, M.parse(script, e), e.base)
        end)), 'saved')
        eq('offline: worker stops', stopped(M), true)
        local why, n = M.offline()
        eq('offline: state says offline', why ~= nil, true)
        eq('offline: one edit pending', n, 1)
        eq('offline: the edit stays in the cache', text(M, 900), 'Hors ligne')
        eq('offline: nothing reached the server', server:get('k1', 900), nil)
        local f = io.open(prefix .. '-queue.lua')
        eq('offline: queue snapshot written', f ~= nil, true)
        if f then f:close() end
        nonYielding(function() M.tick(os.time() + 100) end)
        eq('offline: still offline after a retry while down', (M.offline()) ~= nil, true)
        M.db:close()

        -- The page reloads while still offline: same snapshot, new model.
        local N = editor('marie', 'tok-marie')
        N.cacheFile = prefix
        nonYielding(function() N.open() end)
        stopped(N)
        eq('reload: the unsent edit is back in the cache', text(N, 900), 'Hors ligne')
        local _, n2 = N.offline()
        eq('reload: still one pending', n2, 1)

        -- Jean changes row 901 on the server while marie edits it offline.
        local e2 = nonYielding(function() return N.loadEdit(script, 901) end)
        nonYielding(function()
            e2.text = 'Version de marie'
            return N.save(script, 901, e2, N.parse(script, e2), e2.base)
        end)
        down = false
        local jean = editor('jean', 'tok-jean')
        nonYielding(function() jean.open() end)
        waitIdle(jean)
        local je = nonYielding(function() return jean.loadEdit(script, 901) end)
        nonYielding(function()
            je.text = 'Version de jean'
            return jean.save(script, 901, je, jean.parse(script, je), je.base)
        end)
        waitIdle(jean)

        -- Back online: the retry sends both; 21 comes back as a conflict.
        local before = #N.conflicts
        nonYielding(function() N.tick(os.time() + 100) end)
        eq('online: queue drains', waitIdle(N), true)
        eq('online: offline cleared', N.offline(), nil)
        local s20 = server:get('k1', 900)
        eq('online: row 900 reached the server', s20 and s20.version == 1 and s20.author, 'marie')
        eq('online: marie cache holds the stored row 900', text(N, 900), 'Hors ligne')
        local s21 = server:get('k1', 901)
        eq('online: jean keeps row 901', s21 and s21.version == 1 and s21.author, 'jean')
        eq('online: marie gets a conflict for 901', #N.conflicts, before + 1)
        local c = N.conflicts[#N.conflicts]
        eq('online: the conflict names row 901', c and c.rec.idx, 901)
        eq('online: the conflict keeps her text', c and game.editable(tdb.deserialize(c.rec.tokens)), 'Version de marie')
        f = io.open(prefix .. '-queue.lua')
        local q = f and f:read('*a') or ''
        if f then f:close() end
        eq('online: queue snapshot empty again', q:find('Hors ligne', 1, true), nil)
        N.db:close()
        jean.db:close()
        for _, x in ipairs({ prefix, prefix .. '-queue.lua', prefix .. '-rows.lua' }) do os.remove(x) end
    end)

    step('url-path', function()
        -- The browser route: a URL typed in the Database field, the token beside it,
        -- through the real Support.File.httpRequest rather than the test transport.
        local M = tmodel.install({}, game)
        M.author, M.token = 'jean', 'tok-jean'
        nonYielding(function() M.open(url) end)
        eq('a URL path opens the remote database', M.db ~= nil and M.remote and M.remote.url, url)
        eq('url-path queue drains', waitIdle(M), true)
        eq('url-path reads the shared rows', text(M, 4), text(marie, 4))
        local file = os.tmpname()
        nonYielding(function() M.open(file) end)
        eq('a file path after it drops the remote', M.remote, nil)
        os.remove(file)
        M.connectionFile = os.tmpname()
        M.path = url
        M.saveConnection()
        local N = tmodel.install({}, game)
        N.connectionFile = M.connectionFile
        eq('saved connection loads', N.loadConnection(), true)
        eq('loaded url', N.path, url)
        eq('loaded token', N.token, 'tok-jean')
        local f = io.open(N.connectionFile, 'w') f:write('vp-fr.tdb\n') f:close()
        N.path, N.token = 'unchanged', nil
        eq('a non-URL line is not a connection', N.loadConnection(), false)
        eq('path left alone', N.path, 'unchanged')
        os.remove(N.connectionFile)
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

    step('refresh-open-edits', function()
        -- A reader (jean's token) has strings 20 and 21 open before marie saves them.
        local rj = editor('jean', 'tok-jean')
        nonYielding(function() rj.open() end)
        waitIdle(rj)
        local edits = {}
        nonYielding(function() edits[20], edits[21] = rj.loadEdit(script, 20), rj.loadEdit(script, 21) end)
        eq('open edit starts unmodified at version 0', edits[20].base, 0)
        local jb = edits[21]
        jb.text = 'mien'
        nonYielding(function()
            for i, t in pairs({ [20] = 'Un', [21] = 'Deux' }) do
                local e = marie.loadEdit(script, i)
                e.text = t
                marie.save(script, i, e, marie.parse(script, e), e.base)
            end
        end)
        eq('marie queue drains', waitIdle(marie), true)
        eq('nothing synced before jean refreshes', nonYielding(function() return rj.syncEdits(script, edits) end), 0)
        nonYielding(function() rj.tick(3000000) end)
        eq('jean queue drains', waitIdle(rj), true)
        local ja = edits[20]
        local reloaded = nonYielding(function() return rj.syncEdits(script, edits) end)
        eq('exactly the unmodified edit state was reloaded', reloaded, 1)
        eq('unmodified open edit shows marie text', ja.text, 'Un')
        eq('unmodified open edit is at marie version', ja.base, 1)
        eq('reloaded edit is the same table', edits[20], ja)
        eq('unmodified reload sets no server marker', ja.serverChanged, nil)
        eq('unsaved typing is kept', jb.text, 'mien')
        eq('unsaved edit keeps its base', jb.base, 0)
        eq('unsaved edit is flagged with the server row', jb.serverChanged and jb.serverChanged.version, 1)
        eq('marker names the other translator', jb.serverChanged and jb.serverChanged.author, 'marie')
        eq('second sync reloads nothing', nonYielding(function() return rj.syncEdits(script, edits) end), 0)
        local r = nonYielding(function() return (rj.save(script, 21, jb, rj.parse(script, jb), jb.base)) end)
        eq('saving the flagged edit on its old base is a conflict', r, 'conflict')
        local ok = nonYielding(function() return (rj.save(script, 21, jb, rj.parse(script, jb), jb.serverChanged.version)) end)
        eq('saving on the server version works and clears the marker', ok == 'saved' and jb.serverChanged == nil, true)
        eq('queue drains', waitIdle(rj), true)
    end)

    step('refresh-refused', function()
        local bad = editor('nobody', 'tok-nobody')
        nonYielding(function() bad.open() end)
        eq('queue drains', waitIdle(bad), true)
        eq('open with a refused token exposes the error', tostring(bad.refreshError()):find('refused the token', 1, true) ~= nil, true)
        eq('a working editor has no refresh error', jean.refreshError(), nil)
        local good = editor('jean', 'tok-jean')
        nonYielding(function() good.open() end)
        waitIdle(good)
        eq('good open has no error', good.refreshError(), nil)
        good.db.backend.client.token = 'tok-nobody'
        nonYielding(function() good.refresh() end)
        eq('queue drains', waitIdle(good), true)
        eq('a refresh refused later sets the error', tostring(good.refreshError()):find('refused the token', 1, true) ~= nil, true)
        eq('cache keeps its rows', good.db:get('k1', 3) ~= nil, true)
        good.db.backend.client.token = 'tok-jean'
        nonYielding(function() good.refresh() end)
        waitIdle(good)
        eq('the error clears after a good refresh', good.refreshError(), nil)
    end)

    local function glyph(ch, width, who) return { ch = ch, width = width, height = 8, data = 'd' .. width, author = who } end

    step('glyph-save', function()
        local ok, row = nonYielding(function() return marie.db:putGlyph(glyph('A', 5, 'marie'), 0) end)
        eq('glyph save from a non-yielding context answers saved', ok, true)
        eq('glyph save is provisional version 1', row and row.version, 1)
        eq('marie reads her glyph at once', marie.db:glyph('A') and marie.db:glyph('A').width, 5)
        eq('the server has no glyph yet', server:getGlyph('fr', 'A'), nil)
        eq('marie queue drains', waitIdle(marie), true)
        local s = server:getGlyph('fr', 'A')
        eq('server glyph arrived at version 1', s and s.version, 1)
        eq('server glyph authored by marie', s and s.author, 'marie')
        eq('server glyph width', s and s.width, 5)
    end)

    step('glyph-stale', function()
        eq('jean has not seen marie glyph before a refresh', jean.db:glyph('A'), nil)
        nonYielding(function() jean.tick(2000000) end)
        eq('jean queue drains', waitIdle(jean), true)
        local g = jean.db:glyph('A')
        eq('jean sees marie glyph after the background fetch', g and g.version, 1)
        local ok = nonYielding(function() return jean.db:putGlyph(glyph('A', 6, 'jean'), 1) end)
        eq('jean saves over it', ok, true)
        eq('jean queue drains', waitIdle(jean), true)
        local s = server:getGlyph('fr', 'A')
        eq('server glyph is jean version 2', s and s.version == 2 and s.author, 'jean')

        local conflicts = #marie.conflicts
        eq('marie cache is still at glyph version 1', marie.db:glyph('A').version, 1)
        local ok2 = nonYielding(function() return marie.db:putGlyph(glyph('A', 7, 'marie'), 1) end)
        eq('stale glyph write is first answered as saved', ok2, true)
        eq('marie queue drains', waitIdle(marie), true)
        eq('conflict recorded in M.conflicts', #marie.conflicts, conflicts + 1)
        local c = marie.conflicts[#marie.conflicts]
        eq('conflict is of kind glyph', c and c.kind, 'glyph')
        eq('conflict carries jean glyph at version 2', c and c.theirs and c.theirs.version == 2 and c.theirs.author, 'jean')
        eq('conflict carries the rejected record', c and c.rec.width, 7)
        eq('marie cache now holds their glyph', marie.db:glyph('A').width, 6)
        eq('server glyph untouched by the stale write', server:getGlyph('fr', 'A').width, 6)
        eq('no failure reported', #marie.failures, 0)

        local before = sent
        local again, cur = nonYielding(function() return marie.db:putGlyph(glyph('A', 7, 'marie'), 1) end)
        eq('second stale glyph save conflicts at once', again, false)
        eq('and returns their row', cur and cur.version, 2)
        eq('no request sent for it', sent, before)

        local keep = nonYielding(function() return marie.db:putGlyph(glyph('A', 7, 'marie'), 2) end)
        eq('keep mine saves on top of theirs', keep, true)
        eq('queue drains', waitIdle(marie), true)
        local k = server:getGlyph('fr', 'A')
        eq('server glyph is marie version 3', k and k.version == 3 and k.width, 7)
    end)

    step('glyph-history', function()
        eq('glyph history reads empty until fetched', nonYielding(function() return #jean.db:glyphHistory('A') end), 0)
        eq('queue drains', waitIdle(jean), true)
        local h = jean.db:glyphHistory('A')
        eq('then lists the stored versions', #h, 3)
        eq('oldest is marie first save', h[1] and h[1].author, 'marie')
        eq('newest is the kept save', h[3] and h[3].width, 7)
        eq('a glyph nobody wrote has no history', #jean.db:glyphHistory('Z'), 0)
        eq('queue drains', waitIdle(jean), true)
    end)

    step('settings', function()
        local ok = nonYielding(function() return marie.db:setLanguage('target', 'de') end)
        eq('setLanguage answers true from a non-yielding context', ok, true)
        eq('marie reads the new language at once', marie.db:targetLanguage(), 'de')
        eq('the server still has the old one', server:getSetting('target_language'), 'fr')
        eq('marie queue drains', waitIdle(marie), true)
        eq('the server setting arrived through the queue', server:getSetting('target_language'), 'de')
        nonYielding(function() marie.db:setLanguage('source', 'ja') end)
        nonYielding(function() marie.db.backend:setSetting('custom', 'x1') end)
        eq('marie queue drains again', waitIdle(marie), true)
        eq('server source language', server:getSetting('source_language'), 'ja')
        eq('server custom setting', server:getSetting('custom'), 'x1')

        eq('jean still reads the old target before refresh', nonYielding(function() return jean.db:targetLanguage() end), 'fr')
        nonYielding(function() jean.db.backend:getSetting('custom'); jean.db:sourceLanguage() end)
        waitIdle(jean)
        nonYielding(function() jean.tick(5000000) end)
        eq('jean queue drains', waitIdle(jean), true)
        local t, s = nonYielding(function() return jean.languages() end)
        eq('jean reads marie target language after refresh', t, 'de')
        eq('jean reads marie source language after refresh', s, 'ja')
        eq('jean reads the custom setting after refresh', jean.db.backend:getSetting('custom'), 'x1')

        -- A setting may have any name: one spelled like the old pending marker
        -- must not get in the way of the language write it would have shadowed.
        nonYielding(function() marie.db.backend:setSetting('pending:source_language', 'x1') end)
        eq('marie queue drains after the marker-named setting', waitIdle(marie), true)
        local okLang = pcall(function() nonYielding(function() marie.db:setLanguage('source', 'en') end) end)
        eq('setLanguage after a marker-named setting does not raise', okLang, true)
        eq('marie queue drains once more', waitIdle(marie), true)
        eq('server source language took the write', server:getSetting('source_language'), 'en')
        eq('server kept the marker-named setting', server:getSetting('pending:source_language'), 'x1')
    end)

    step('glyph-and-setting-refused', function()
        local bad = editor('nobody', 'tok-nobody')
        nonYielding(function() bad.open() end)
        waitIdle(bad)
        local ok = nonYielding(function() return bad.db:putGlyph(glyph('B', 4, 'nobody'), 0) end)
        eq('refused glyph save is first answered as saved', ok, true)
        eq('cache shows it meanwhile', bad.db:glyph('B') ~= nil, true)
        eq('queue drains', waitIdle(bad), true)
        eq('cache goes back to no glyph', bad.db:glyph('B'), nil)
        local f = bad.failures[#bad.failures]
        eq('failure is of kind glyph', f and f.kind, 'glyph')
        eq('failure reports the refusal', tostring(f and f.message):find('refused the token', 1, true) ~= nil, true)
        eq('server never saw the glyph', server:getGlyph('fr', 'B'), nil)

        local lang = nonYielding(function() return bad.db:targetLanguage() end)
        nonYielding(function() bad.db:setLanguage('target', 'it') end)
        eq('setting shows meanwhile', bad.db:targetLanguage(), 'it')
        eq('queue drains', waitIdle(bad), true)
        local sf = bad.failures[#bad.failures]
        eq('failure is of kind setting', sf and sf.kind, 'setting')
        eq('refused setting goes back to what it held', bad.db:targetLanguage(), lang)
        eq('server setting untouched', server:getSetting('target_language'), 'de')

        -- A failure callback that queues a retry while the dropped same-setting
        -- writes are being settled: the retry stays queued, is sent, and its
        -- refusal puts the setting back.
        local cache = bad.db.backend
        local base, retried, sent = cache.onFail, false, 0
        local client = cache.client
        local realSet = client.setSetting
        client.setSetting = function(c, ...) sent = sent + 1; return realSet(c, ...) end
        cache.onFail = function(kind, rec, message)
            base(kind, rec, message)
            if kind == 'setting' and rec.value == 'es' and not retried then
                retried = true
                cache:setSetting('target_language', 'pt')
            end
        end
        local before = #bad.failures
        nonYielding(function()
            cache:setSetting('target_language', 'it')
            cache:setSetting('target_language', 'es')
        end)
        eq('queue drains after the retry', waitIdle(bad), true)
        eq('the callback queued its retry', retried, true)
        eq('the retry was sent, not dropped', sent, 2)
        eq('three failures reported (it, es dropped, pt)', #bad.failures - before, 3)
        eq('setting back to what it held after the retry', bad.db:targetLanguage(), lang)
        cache.onFail, client.setSetting = base, realSet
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
        eq('an untranslated line opens as draft', e.status, tdb.status.draft)
        e.text = 'a'
        local r, row = L.save(script, 1, e, L.parse(script, e), e.base)
        eq('local save is synchronous, saved', r, 'saved')
        eq('local row version 1 readable at once', L.db:get('k1', 1).version, 1)
        eq('the first save stored draft', L.db:get('k1', 1).status, tdb.status.draft)
        local u = L.loadEdit(script, 1)
        u.status = tdb.status.untranslated
        eq('a save marked untranslated is stored', (L.save(script, 1, u, L.parse(script, u), u.base)), 'saved')
        eq('the stored row is untranslated', L.db:get('k1', 1).status, tdb.status.untranslated)
        eq('a row saved untranslated reopens as draft', L.loadEdit(script, 1).status, tdb.status.draft)
        local rv = L.loadEdit(script, 1)
        rv.status = tdb.status.reviewed
        eq('a save marked reviewed is stored', (L.save(script, 1, rv, L.parse(script, rv), rv.base)), 'saved')
        eq('a reviewed row keeps its status', L.loadEdit(script, 1).status, tdb.status.reviewed)
        e = L.loadEdit(script, 1)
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
