-- scene.lua without the web server: every line of scenes.txt is a string of
-- the disc, a ticket opens its pages and nothing else, and what the
-- emulator gets is the room's script with the saved translation in it.
--
--   VP_TDB=<a file that does not exist> pcsx-redux -cli -testmode -no-ui -iso <USA disc 1.cue> \
--       -dofile valkyrie-profile/scene-test.lua
--
-- The other half, scene-client.lua, needs the game running: play a line from
-- the page (serve-web.lua) in the browser build.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local M, W = VP.tmodel, VP.tweb
local failed = 0
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    if not cond then failed = failed + 1 end
end

assert(os.getenv('VP_TDB') and not io.open(os.getenv('VP_TDB')), 'VP_TDB has to name a file that does not exist yet')
assert(VP.vfs.identify(PCSX.getCurrentIso()), 'load USA disc 1 with -iso')
local auth, S = require 'auth', require 'vp.scene'
local rooms = assert(M.scripts())

local lines, lost = 0, 0
local paths = {}
for _, path in ipairs(rooms.list) do paths[tonumber(path:match('/(%d+)%.arm/'))] = path end
for room, strings in pairs(S.ways()) do
    local script = rooms.byPath[paths[3610 + room]]
    local ptrs = script and VP.vfs.ptrs(script)
    for i in pairs(strings) do
        lines = lines + 1
        if not ptrs or not ptrs[i] then lost = lost + 1 end
    end
end
check(lines > 2000 and lost == 0, lines .. ' lines have a way, ' .. lost .. ' of them are no string of the disc')

-- One translator, whose token is 'secret'.
local tokens = { entries = { { name = 'ann', digest = auth.sha256('secret') } }, reload = function() end }
local ticket = S.ticket(auth, tokens.entries[1].digest)
local function ask(q) return S.withTicket(auth, tokens, q) end
local function body(r) return r:match('\r\n\r\n(.*)$') end
check(ask { p = 'scene', t = 'wrong' }:match('^HTTP/1.1 401'), 'a wrong ticket is refused')
check(ask { p = 'scene' }:match('^HTTP/1.1 401'), 'so is none')
check(ask { p = 'list', t = ticket } == nil, 'a ticket does not open the list')
check(body(ask { p = 'scene-code', t = ticket }):find('scene.tick', 1, true), 'it opens the code')
check(body(ask { p = 'scene', t = ticket, n = '0' }) == '', 'nothing to play yet')

local path = paths[3611]
local function play(form) return S.signedIn(auth, tokens, 'ann', 'http://x/vp', { p = 'play' }, form) end
check(play { path = path, i = '3' }:match('^HTTP/1.1 404'), 'a line every room shares has no scene')
check(play { path = path, i = '21' }:match('^HTTP/1.1 200'), 'line 21 of 3611 is sent')
local plain = body(ask { p = 'scene', t = ticket, n = '0' })
check(plain:match('\nroom 1\n') and not plain:find('\nscript '), 'without a translation only the way is')
local n = plain:match('^n (%d+)\n')
check(body(ask { p = 'scene', t = ticket, n = n }) == '', 'once')

-- A translation, saved as the page saves it.
local extra = rooms.byPath[path].extra
local lookup = resolveFont(extra.font)
local e = M.loadEdit(extra, 21, lookup)
e.text, e.status = 'Essai', VP.tdb.status.draft
local got, why = M.save(extra, 21, e, assert(M.parse(extra, e)), 0, lookup)
check(got == 'saved', 'a translation is saved ' .. (got == 'saved' and '' or tostring(why)))
play { path = path, i = '21' }
local full = body(ask { p = 'scene', t = ticket, n = n })
local size, sum, hex = full:match('\nscript (%d+) (%d+) (%x+)\n')
local whole = rooms.byPath[path].script
whole = tostring(whole:readAt(whole:size(), 0))
check(tonumber(size) == #whole and tonumber(sum) == S.hash(whole), 'the original is named by size and sum')
local bytes = hex and hex:gsub('%x%x', function(h) return string.char(tonumber(h, 16)) end)
check(bytes and bytes ~= whole and VP.preview.parse(bytes).nPtrs == VP.preview.parse(whole).nPtrs, 'the new script is whole')
local other = body(ask { p = 'scene-room', t = ticket, room = '1' })
check(other:match('^script %d+ %d+ %x+\n') and full:find(other, 1, true), 'a room by its number has the same text')
check(body(ask { p = 'scene-room', t = ticket, room = '2' }) == '', 'a room without a translation has none')
check(ask { p = 'scene-room', room = '1' }:match('^HTTP/1.1 401'), 'the room needs the ticket too')
check(S.hash('foobar') == 0xbf9cf968, 'the sum is FNV-1a')

local zip = S.zip('a.lua', '123456789')
check(zip:sub(15, 18) == '\x26\x39\xf4\xcb', 'the zip has the right CRC')
check(not S.autoexec('http://x/vp?t=' .. ticket):find('secret', 1, true), 'the token is not in the file')

print(failed == 0 and 'PASSED' or 'FAILED ' .. failed)
PCSX.quit(failed == 0 and 0 or 1)
