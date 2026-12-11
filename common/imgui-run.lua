-- Real-GUI run of the Translate tab (common/translate-tab.lua) over the remote
-- backend. Started twice by imgui-run.sh, one Redux per role (IMGUI_ROLE):
--   server  serves the 'tdb' handler (tokens tok-marie, tok-jean) through -webserver
--           and seeds one row written as jean.
--   client  draws the tab from a DrawImguiFrame hook with VP_TDB_URL / VP_TDB_TOKEN
--           for marie, and walks a script of steps. The state is driven from Lua
--           (not by mouse clicks): each step changes editor state through the same
--           tmodel/tab calls the buttons make, then writes $IMGUI_OUT/ready-<name>
--           and waits for imgui-run.sh to screenshot and create ack-<name>.
-- Env: TRANSLATIONS_COMMON, IMGUI_OUT, IMGUI_PORT, IMGUI_TOKEN (client), IMGUI_ROLE.

local common = assert(os.getenv('TRANSLATIONS_COMMON'), 'TRANSLATIONS_COMMON must name the common/ directory')
package.path = common .. '/?.lua;' .. package.path
local out = assert(os.getenv('IMGUI_OUT'), 'IMGUI_OUT')
local port = os.getenv('IMGUI_PORT') or '18943'
local base = 'http://127.0.0.1:' .. port .. '/api/v1/lua/'
local url = base .. 'tdb'
local tdb = require 'tdb'

local function log(...) print('imgui-run: ' .. string.format(...)) end

if os.getenv('IMGUI_ROLE') == 'server' then
    local remote = require 'remote'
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
    local server = tdb.backends.sqlite.open(out .. '/server.tdb', {})
    -- Seed: string 1 of script k1 already translated by jean before marie opens.
    server:compareAndSet(auth:stamp('jean', { idx = 1, key = 'k1', srcHash = 'h', status = 1, tokens = '{{ch="S"},{ch="e"},{ch="e"},{ch="d"}}' }), 0, 1)
    PCSX.WebServer.Handlers['tdb'] = remote.handler(server, auth)
    log('server up, handler registered, seeded k1/1')
    return
end

local rh = require 'remote-http'
local tmodel = require 'tmodel'
local tab = require 'translate-tab'

local game = {
    open = function(target) return tdb.open(target) end,
    key = function(s) return s.key end,
    first = function() return 0 end,
    source = function(s, i) return { { ch = 'original text ' .. i } } end,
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
local script, COUNT = { key = 'k1' }, 5
local M = tmodel.install({}, game)
M.author = 'marie'
M.path = 'remote'
M.remote = { url = os.getenv('VP_TDB_URL') or url, token = os.getenv('VP_TDB_TOKEN') or '' }
M.refreshSeconds = 1e9 -- refreshes are driven by the steps, not by the clock
local v = { edits = {} }
local view = { lookup = function() return {} end, title = function() return 'Script k1' end }

local function exists(p) local f = io.open(p) if f then f:close() return true end end
local function wait(name) return exists(out .. '/ack-' .. name) end
local function ready(name) local f = io.open(out .. '/ready-' .. name, 'w') f:write('x') f:close() log('ready %s', name) end

-- Jean writes through the server, with his own token, from a coroutine.
local function jeanWrites(idx, text, expected)
    rh.run(function()
        local c = tdb.open { backend = 'remote', path = { url = url, token = 'tok-jean' } }
        local toks = {}
        for ch in text:gmatch('.') do toks[#toks + 1] = { ch = ch } end
        local ok, r = c.backend:compareAndSet({ idx = idx, key = 'k1', srcHash = 'h', status = 1, tokens = tdb.serialize and tdb.serialize(toks) or '' }, expected, expected + 1)
        log('jean write idx=%d expected=%d -> %s version=%s', idx, expected, tostring(ok), tostring(r and r.version))
    end, function(ok, err) if not ok then log('jean write raised: %s', tostring(err)) end end)
end

local function trySave(i, text)
    local e = v.edits[i] or M.loadEdit(script, i, {})
    v.edits[i] = e
    e.text, e.status = text, 1
    local toks = M.parse(script, e)
    local result, r = M.save(script, i, e, toks, e.base, {})
    log('marie save idx=%d -> %s', i, result)
    e.message = result == 'saved' and ('Saved as version ' .. r.version) or tostring(r)
    e.messageColor = tab.GREEN
end

-- Steps run one per frame once the previous one's screenshot is acknowledged.
local steps, si, frames, waiting = {}, 1, 0, nil
local function step(name, fn, settle, nowait) steps[#steps + 1] = { name = name, fn = fn, settle = settle or 90, nowait = nowait } end
local function idle() return M.db and M.db.backend:idle() end

step('01-open', function() v.cur = 0 end)
step('02-seed-row-visible', function() v.cur = 1; v.edits[1] = nil end, 30)
step('03a-saved-immediately', function() v.cur = 2; trySave(2, 'Bonjour marie') end, 3, true)
step('03b-save-drained', function() end, 60)
step('04-jean-writes', function() jeanWrites(3, 'From jean', 0) end, 60)
-- 05 opens string 3 in the same frame as the refresh is queued, so the edit state is built from
-- the cache before jean's row arrives and the tab keeps it (it never drops v.edits on a refresh).
step('05-after-refresh-same-frame', function() M.refresh(); v.cur = 3; v.edits[3] = nil end, 90)
step('05b-reopen-after-refresh', function() v.edits[3] = nil end, 30)
step('06-stale-save', function()
    v.cur = 4
    local e = M.loadEdit(script, 4, {})
    v.edits[4] = e
    jeanWrites(4, 'Jean first', 0) -- lands on the server after marie loaded version 0
    e.text = 'Marie late'
    v.stale = true
end, 60)
step('07-conflict-dialog', function()
    local e = v.edits[4]
    local toks = M.parse(script, e)
    M.save(script, 4, e, toks, e.base, {}) -- marie's cache still has no row: queued, the server answers 409
end, 120)

function DrawImguiFrame()
    imgui.safe.Begin('Translate (remote)', true, function()
        tab.draw(M, v, script, COUNT, view)
        if M.dbError then log('dbError %s', M.dbError) end
    end)
    frames = frames + 1
    local s = steps[si]
    if not s then
        if frames % 120 == 0 then PCSX.quit(0) end
        return
    end
    if waiting then
        if wait(waiting) then waiting, si, frames = nil, si + 1, 0 end
    elseif not s.ran then
        if frames > 60 then s.ran, frames = true, 0; s.fn() end
    elseif frames > s.settle and (s.nowait or idle() or frames > 600) then
        waiting = s.name
        ready(s.name)
    end
end
log('client armed, token=%s', tostring(M.remote.token))
