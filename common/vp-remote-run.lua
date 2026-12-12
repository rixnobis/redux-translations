-- Real-GUI run of the Valkyrie Profile Translate tab (valkyrie-profile/translate.lua
-- over translate-model.lua and common/translate-tab.lua) on a real room script of
-- the USA disc, against the remote backend. Started twice by vp-remote-run.sh,
-- one Redux per role (VPRUN_ROLE):
--   server  serves the 'tdb' handler (tokens tok-marie, tok-jean) through -webserver.
--   client  loads the disc and the VP modules (browser.lua), picks a room script
--           with enough strings, and draws the real tab from a DrawImguiFrame hook
--           with VP_TDB_URL / VP_TDB_TOKEN. It walks a list of steps; the state
--           is driven from Lua through the same model calls the buttons make
--           (M.save, M.refresh, the tab's own edit state), and each step writes
--           $VPRUN_OUT/ready-<name> then waits for the shell to screenshot and
--           create ack-<name>.
-- Jean's writes go through the real HTTP transport (remote-http) with his token.
-- Env: TRANSLATIONS_COMMON (common/), VPRUN_VP (valkyrie-profile/), VPRUN_OUT, VPRUN_PORT, VPRUN_ROLE, VPRUN_SCALE,
--      VP_DISC1 (disc .cue), VPRUN_ROOM (optional substring of the script path),
--      VPRUN_STEPS (optional: 'negative' runs only the open and save steps).

local common = assert(os.getenv('TRANSLATIONS_COMMON'), 'TRANSLATIONS_COMMON must name the common/ directory')
package.path = common .. '/?.lua;' .. package.path
local out = assert(os.getenv('VPRUN_OUT'), 'VPRUN_OUT')
local port = os.getenv('VPRUN_PORT') or '18952'
local url = 'http://127.0.0.1:' .. port .. '/api/v1/lua/tdb'
local tdb = require 'tdb'

-- The GUI prints to its Lua console, not stdout, so lines also go to a file.
local logfile = io.open(out .. '/' .. (os.getenv('VPRUN_ROLE') or 'x') .. '-steps.log', 'a')
local function log(...)
    local line = 'vp-remote-run: ' .. string.format(...)
    print(line)
    if logfile then logfile:write(line, '\n') logfile:flush() end
end

if os.getenv('VPRUN_ROLE') == 'server' then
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
    PCSX.WebServer.Handlers['tdb'] = remote.handler(server, auth)
    log('server up, handler registered')
    return
end

-- Client. Absolute path so browser.lua's relative dofiles resolve.
local here = assert(os.getenv('VPRUN_VP'), 'VPRUN_VP must name the valkyrie-profile/ directory')
Support.extra.dofile(here .. '/browser.lua')
local rh = require 'remote-http'
local M, T = VP.tmodel, VP.translate

local iso = PCSX.getCurrentIso()
assert(VP.vfs.identify(iso), 'the loaded disc is not Valkyrie Profile')

-- First room script (in disc order) with enough strings, or the first whose
-- path contains VPRUN_ROOM.
local want = os.getenv('VPRUN_ROOM')
local found
-- With a Japanese disc open (VP_DISC_JP) only a script whose first strings all
-- have a paired Japanese string qualifies, so that column is exercised too.
local function pairedWithJapanese(x)
    if not os.getenv('VP_DISC_JP') then return true end
    if VP.jp.status() ~= 'ok' then return true end
    for i = x.first, x.first + 3 do
        if not VP.jp.string(x, i) then return false end
    end
    return true
end
local function walk(node, path)
    if found then return end
    local children = VP.vfs.expand(node)
    for _, v in ipairs(node.viewers) do
        if v.load and not found then
            local ptrs = VP.vfs.ptrs(v)
            if ptrs and v.extra and v.extra.key and #ptrs - v.extra.first >= 10 and (not want or path:find(want, 1, true)) and pairedWithJapanese(v.extra) then
                found = { viewer = v, path = path, ptrs = ptrs }
            end
        end
    end
    for _, c in ipairs(children) do walk(c, path .. '/' .. c.name) end
end
local function walkDir(dir, path)
    for _, c in ipairs(VP.vfs.expand(dir)) do
        if found then return end
        if c.isDir then walkDir(c, path .. '/' .. c.name) else walk(c, path .. '/' .. c.name) end
    end
end
walkDir(VP.vfs.expand(VP.vfs.root(iso))[2], '')
assert(found, 'no room script found')
local room, extra, ptrs = found.viewer, found.viewer.extra, found.ptrs
log('room %s key=%s first=%d strings=%d', found.path, tostring(extra.key), extra.first, #ptrs)
for i = extra.first, extra.first + 5 do
    log('  string %d original: %s', i, (VP.text.toEditable(extra.tokens[i], resolveFont(extra.font), extra.style):gsub('\n', ' / ')))
end

M.author = 'marie'
M.path = 'remote'
M.remote = { url = os.getenv('VP_TDB_URL') or url, token = os.getenv('VP_TDB_TOKEN') or '' }
M.refreshSeconds = 1e9 -- refreshes are driven by the steps, not by the clock
local tv = T.viewer(room) -- the real viewer: its state is tv.cur, tv.edits
local FIRST = extra.first
-- Redux's window is 1280 wide, so the three page previews (320 game pixels each)
-- only fit side by side at 1 pixel per game pixel; the tab's default is 2.
T.previewScale = tonumber(os.getenv('VPRUN_SCALE')) or 1

local function exists(p) local f = io.open(p) if f then f:close() return true end end
local function ready(name) local f = io.open(out .. '/ready-' .. name, 'w') f:write('x') f:close() log('ready %s', name) end

-- Jean writes through the server, with his own token, from a coroutine.
local function jeanWrites(i, text, expected)
    rh.run(function()
        local c = VP.tdb.open { backend = 'remote', path = { url = url, token = 'tok-jean' } }
        local lookup = resolveFont(extra.font)
        local tokens, perr = VP.text.fromEditable(text, extra.style, c:charset())
        if not tokens then return log('jean parse failed: %s', tostring(perr)) end
        local row = { key = extra.key, idx = i, srcHash = VP.text.fnv1a64(extra.raw[i]), tokens = tokens, status = 1 }
        local ok, r = c:put(row, expected, { box = M.originalBox(extra.textboxes[i]), lookup = lookup })
        log('jean write idx=%d expected=%d -> %s version=%s', i, expected, tostring(ok), tostring(type(r) == 'table' and r.version or r))
    end, function(ok, err) if not ok then log('jean write raised: %s', tostring(err)) end end)
end

local function edit(i, text)
    local e = tv.edits[i] or M.loadEdit(extra, i, resolveFont(extra.font))
    tv.edits[i] = e
    e.text, e.status = text, 1
    return e
end

local function marieSaves(i, text)
    local e = edit(i, text)
    local tokens, perr = M.parse(extra, e)
    if not tokens then e.message, e.messageColor = 'Not saved: ' .. tostring(perr), 0xff5050ff return log('parse failed: %s', tostring(perr)) end
    local result, r = M.save(extra, i, e, tokens, e.base, resolveFont(extra.font))
    log('marie save idx=%d -> %s', i, result)
    e.message = result == 'saved' and ('Saved as version ' .. r.version) or tostring(r)
    e.messageColor = result == 'saved' and 0xff60d060 or 0xff5050ff
end

local steps, si, frames, waiting = {}, 1, 0, nil
local function step(name, fn, settle, nowait, scroll)
    steps[#steps + 1] = { name = name, fn = fn, settle = settle or 90, nowait = nowait, scroll = scroll }
end
local function idle() return M.db and M.db.backend:idle() end

step('01-open', function() tv.cur = FIRST end, 120)
step('02-marie-saves-french', function() tv.cur = FIRST; marieSaves(FIRST, 'Je dois me d\u{e9}p\u{ea}cher !') end, 3, true)
step('03-save-drained', function() end, 60)
if os.getenv('VPRUN_STEPS') ~= 'negative' then
    step('04-jean-writes-not-yet-refreshed', function()
        jeanWrites(FIRST + 1, 'Bonjour, \u{e7}a va ? \u{e0} bient\u{f4}t.', 0)
    end, 60)
    step('05-after-refresh-jean-row', function() M.refresh(); tv.cur = FIRST + 1; tv.edits[FIRST + 1] = nil end, 90)
    step('06-stale-save-armed', function()
        tv.cur = FIRST + 2
        local e = M.loadEdit(extra, FIRST + 2, resolveFont(extra.font))
        tv.edits[FIRST + 2] = e
        jeanWrites(FIRST + 2, 'Jean first', 0) -- lands after marie loaded version 0
        e.text = 'Marie arrive en retard'
    end, 60)
    step('07-conflict-dialog', function()
        local e = tv.edits[FIRST + 2]
        local tokens = M.parse(extra, e)
        M.save(extra, FIRST + 2, e, tokens, e.base, resolveFont(extra.font)) -- queued; the server answers 409
    end, 150)
end

-- Each step: wait a moment, run it, let the remote cache drain, then ask the
-- shell script for one screenshot and wait for its acknowledgement.
function DrawImguiFrame()
    pcall(imgui.SetNextWindowPos, 0, 0, imgui.constant.Cond.Always)
    pcall(imgui.SetNextWindowSize, 1500, 960, imgui.constant.Cond.Always)
    imgui.safe.Begin('Translate (VP, remote)', true, function()
        tv.draw()
        if M.dbError then log('dbError %s', M.dbError) end
    end)
    frames = frames + 1
    local s = steps[si]
    if not s then
        if frames % 120 == 0 then PCSX.quit(0) end
        return
    end
    if waiting then
        if exists(out .. '/ack-' .. waiting) then waiting, si, frames = nil, si + 1, 0 end
    elseif not s.ran then
        if frames > 60 then
            s.ran, frames = true, 0
            local ok, err = pcall(s.fn)
            if not ok then log('step %s raised: %s', s.name, tostring(err)) end
        end
    elseif frames > s.settle and (s.nowait or idle() or frames > 600) then
        waiting = s.name
        ready(s.name)
    end
end
log('client armed, token=%s', tostring(M.remote.token))
