-- "Play this scene" on the translators' page: sends a line's scene to the
-- translator's own emulator, with the saved translation in it.
--
-- The page and the emulator are two tabs of two sites, so they meet here. The
-- button stores the line under the translator's name, and the emulator, which
-- runs scene-client.lua, asks for it. The translator opens vp-scene.zip in the
-- emulator once for each session, with the disc: it holds the address to ask
-- and a ticket. The ticket comes from the token's digest and changes with it.
-- It opens only the pages marked below, never the database.
--
--   ?p=play        POST path, i: this line next (signed in)
--   ?p=scene-zip   vp-scene.zip for whoever is signed in
--   ?p=scene-code  scene-client.lua (ticket)
--   ?p=scene       the line, if there is one after number n (ticket)
--   ?p=scene-room  the text of a room the scene goes on to (ticket)
--
-- scenes.txt says how each room text is reached.

VP.scene = VP.scene or {}
local S = VP.scene
local M, W = VP.tmodel, VP.tweb
local H = PCSX.Html
local web = require 'web'

S.wanted = S.wanted or {}

-- room number -> string index -> way
function S.ways()
    if S.table then return S.table end
    local rooms = {}
    for line in assert(VP.readFile('scenes.txt'), 'scenes.txt is missing'):gmatch('[^\n]+') do
        if line:sub(1, 1) ~= '#' then
            local f = {}
            for v in line:gmatch('%S+') do f[#f + 1] = v end
            local way = { room = tonumber(f[1]), kind = f[2], from = f[3], x = f[4], y = f[5], low = f[6], flag = f[7],
                globals = f[8] }
            rooms[way.room] = rooms[way.room] or {}
            for t in f[9]:gmatch('%d+') do rooms[way.room][tonumber(t) + 1] = way end
        end
    end
    S.table = rooms
    return rooms
end

local FIRST_ROOM = 3610

function S.way(path, i)
    local file = tonumber((path or ''):match('/(%d+)%.arm/'))
    local room = file and S.ways()[file - FIRST_ROOM]
    return room and room[i]
end

-- FNV-1a, 32 bits, as in scene-client.lua.
function S.hash(s)
    local h = 0x811c9dc5
    for i = 1, #s do
        local low = h % 256
        h = h - low + ((low ~ s:byte(i)) & 0xff)
        h = (h * 0x193 + (h % 256) * 0x1000000) % 0x100000000
    end
    return h
end

local function hex(s) return (s:gsub('.', function(c) return string.format('%02x', c:byte()) end)) end
local function whole(file) return tostring(file:readAt(file:size(), 0)) end

-- Adds the saved translation of the script at path to the lines of out.
local function addText(out, path)
    local room = M.scripts().byPath[path]
    local script, font = whole(room.script), whole(room.fontFile)
    local db = VP.preview.db
    VP.preview.db = M.db
    local ok, entry = pcall(VP.preview.patched, script, font)
    VP.preview.db = db
    if not ok then error(entry, 0) end
    if entry.error then error(entry.error, 0) end
    if entry.script then
        out[#out + 1] = string.format('script %d %.0f %s', #script, S.hash(script), hex(entry.script))
        if entry.font then out[#out + 1] = string.format('font %d %.0f %s', #font, S.hash(font), hex(entry.font)) end
    end
    return out
end

local function lines(out) return #out > 0 and table.concat(out, '\n') .. '\n' or '' end

-- What the emulator needs to play string i of the script at path.
function S.answer(path, i, n)
    local way = assert(S.way(path, i), 'no known way to this line')
    local out = { 'n ' .. n, 'title ' .. M.scriptName(path) .. ' #' .. i, 'room ' .. way.room, 'kind ' .. way.kind }
    for _, k in ipairs { 'from', 'x', 'y', 'low', 'flag', 'globals' } do out[#out + 1] = k .. ' ' .. way[k] end
    return lines(addText(out, path))
end

-- The translation of a room by its number, empty without one.
function S.roomText(room)
    if not S.paths then
        S.paths = {}
        for _, path in ipairs(M.scripts().list) do S.paths[tonumber(path:match('/(%d+)%.arm/')) or 0] = path end
    end
    local path = room and S.paths[FIRST_ROOM + room]
    return path and lines(addText({}, path)) or ''
end

local crcTable
local function crc32(s)
    if not crcTable then
        crcTable = {}
        for i = 0, 255 do
            local c = i
            for _ = 1, 8 do c = (c & 1) ~= 0 and (((c >> 1) & 0x7fffffff) ~ 0xedb88320) or ((c >> 1) & 0x7fffffff) end
            crcTable[i] = c
        end
    end
    local c = 0xffffffff
    for i = 1, #s do c = crcTable[(c ~ s:byte(i)) & 0xff] ~ ((c >> 8) & 0xffffff) end
    return (c ~ 0xffffffff) % 0x100000000
end

local function le(v, size)
    local t = {}
    for i = 1, size do
        t[i] = string.char(v % 256)
        v = math.floor(v / 256)
    end
    return table.concat(t)
end

-- A zip of one stored file.
function S.zip(name, data)
    local common = le(20, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0x21, 2) .. le(crc32(data), 4)
        .. le(#data, 4) .. le(#data, 4) .. le(#name, 2) .. le(0, 2)
    local file = 'PK\3\4' .. common .. name .. data
    local entry = 'PK\1\2' .. le(20, 2) .. common .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 4) .. le(0, 4) .. name
    return file .. entry .. 'PK\5\6' .. le(0, 4) .. le(1, 2) .. le(1, 2) .. le(#entry, 4) .. le(#file, 4) .. le(0, 2)
end

function S.autoexec(url)
    return string.format([[
-- Plays the scenes chosen on the translation page. Made for one translator: do not pass it on.
local url = %q
Support.File.httpRequest({ method = 'GET', url = url .. '&p=scene-code', timeout = 20000 }, function(status, body, err)
    if err or status ~= 200 then
        print('vp-scene: ' .. (err and tostring(err) or 'HTTP ' .. tostring(status) .. ', get a new vp-scene.zip'))
        return
    end
    assert((loadstring or load)(tostring(body), '@scene-client.lua'))(url)
end)
]], url)
end

function S.ticket(auth, digest) return auth.sha256(digest .. ' scene'):sub(1, 40) end

-- The translator a ticket belongs to.
function S.holder(auth, tokens, ticket)
    tokens:reload()
    local who
    for _, e in ipairs(tokens.entries) do
        if S.ticket(auth, e.digest) == ticket then who = e.name end
    end
    return who
end

local function plain(status, body)
    return web.response(status, body, { ['Content-Type'] = 'text/plain; charset=utf-8',
        ['Access-Control-Allow-Origin'] = '*', ['Cache-Control'] = 'no-store' })
end

-- The pages a ticket opens, nil for any other request.
function S.withTicket(auth, tokens, q)
    if q.p ~= 'scene' and q.p ~= 'scene-code' and q.p ~= 'scene-room' then return nil end
    local name = S.holder(auth, tokens, q.t or '')
    if not name then return plain('401 Unauthorized', '') end
    if q.p == 'scene-code' then return plain('200 OK', VP.readFile('scene-client.lua')) end
    if q.p == 'scene-room' then
        W.util.ensureDb()
        local ok, body = pcall(S.roomText, tonumber(q.room))
        if ok then return plain('200 OK', body) end
        print('scene: ' .. tostring(body))
        return plain('500 Internal Server Error', '')
    end
    local want = S.wanted[name]
    local n = tonumber(q.n) or 0
    -- An emulator that was just opened (n is 0) doesn't start on yesterday's line.
    if not want or want.n <= n or n == 0 and os.time() - want.n > 900 then return plain('200 OK', '') end
    -- Read from the database now, so that what was saved since is in it.
    local ok, body = pcall(S.answer, want.path, want.i, want.n)
    if not ok then
        print('scene: ' .. tostring(body))
        return plain('500 Internal Server Error', '')
    end
    return plain('200 OK', body)
end

-- The pages of somebody signed in as name. base is this view's public address.
function S.signedIn(auth, tokens, name, base, q, form)
    if q.p == 'play' then
        local i = tonumber(form.i)
        if not i or not S.way(form.path, i) then return plain('404 Not Found', 'No scene is known for this line.') end
        local _, err = W.util.ensureDb()
        if err then return plain('500 Internal Server Error', err) end
        -- Tried here first, so that a line that can't be shown says why on the page.
        local ok, r = pcall(S.answer, form.path, i, 0)
        if not ok then return plain('500 Internal Server Error', 'Not sent: ' .. tostring(r)) end
        -- The clock, and not a count from 1: the emulator outlives a restart of this service.
        local last = S.wanted[name]
        S.wanted[name] = { path = form.path, i = i, n = math.max(os.time(), last and last.n + 1 or 0) }
        return plain('200 OK', 'Sent. Go to the emulator\'s tab.')
    end
    if q.p == 'scene-zip' then
        for _, e in ipairs(tokens.entries) do
            if e.name == name then
                local url = base .. '?t=' .. S.ticket(auth, e.digest)
                return web.response('200 OK', S.zip('autoexec.lua', S.autoexec(url)), { ['Content-Type'] = 'application/zip',
                    ['Content-Disposition'] = 'attachment; filename="vp-scene.zip"', ['Cache-Control'] = 'no-store' })
            end
        end
    end
end

local EMULATOR = 'https://tools.psx.dev/redux/'

-- The button, and how to set the emulator up. False for a line without a scene.
function S.block(path, i)
    if not S.way(path, i) then return false end
    return H.div {
        H.p {
            H.button { type = 'button', id = 'play-scene', ['data-path'] = path, ['data-i'] = i, 'Play this scene' }, ' ',
            H.span { id = 'play-answer', class = 'dim', 'with what is saved' },
        },
        H.details {
            H.summary 'First time today? Set up the emulator',
            H.p { '1. Keep this file, once and for all: ', H.a { href = W.util.link { { 'p', 'scene-zip' } }, 'vp-scene.zip' },
                '. It is yours only.' },
            H.p { '2. Open the ', H.a { href = EMULATOR, target = '_blank', rel = 'noopener', 'emulator' },
                '. With its button "Load disc or exe...", open both files of USA disc 1 together (.cue and .bin).' },
            H.p '3. With the same button, open vp-scene.zip. A small window says it is ready.',
            H.p '4. Leave that tab open. Press "Play this scene" here, then go to that tab.',
        },
        H.script(H.raw [[
(() => {
    const button = document.getElementById('play-scene'), answer = document.getElementById('play-answer');
    button.addEventListener('click', async () => {
        button.disabled = true;
        answer.className = 'dim';
        answer.textContent = '...';
        try {
            const r = await fetch('?p=play', { method: 'POST', body: new URLSearchParams({ path: button.dataset.path, i: button.dataset.i }) });
            answer.textContent = await r.text();
            answer.className = r.ok ? 'green' : 'red';
        } catch (e) {
            answer.textContent = String(e);
            answer.className = 'red';
        }
        button.disabled = false;
    });
})();
]]),
    }
end

return S
