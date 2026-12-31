-- The web Translate view (translate-web.lua) served to translators, next to
-- common/serve.lua and on the same database:
--
--   pcsx-redux -cli -testmode -no-ui -iso <VP USA disc 1 .cue> -webserver -webserver-port <port> \
--       -dofile valkyrie-profile/serve-web.lua
--
-- Env: VP_TDB (the sqlite file common/serve.lua serves as TDB_DB), TDB_TOKENS
-- (the same auth.lua tokens file); optional VP_DISC_US2 (the other US disc,
-- for the per-disc recap) and VP_DISC_JP (a Japanese disc 1, for the
-- Japanese pane), VP_PUBLIC (the address of the view as a translator's
-- emulator reaches it, for scene.lua). Every request needs a token: the page asks
-- for it once and keeps it in a cookie, or a client sends it as a Bearer
-- Authorization header. Every save is stamped with the token's name, whatever
-- the form says. The view answers at /api/v1/lua/vp; as with serve.lua, the
-- emulator's own web API shares the port, so put it behind a reverse proxy.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '../common/?.lua;' .. package.path
assert(os.getenv('VP_TDB'), 'VP_TDB is not set')
local tokens = assert(os.getenv('TDB_TOKENS'), 'TDB_TOKENS is not set')
Support.extra.dofile(here .. 'browser.lua')

local authModule = require 'auth'
local auth = authModule.open(tokens)
local scene = require 'vp.scene'
local web = require 'web'
local H = PCSX.Html
local W, M = VP.tweb, VP.tmodel
local BASE = '/api/v1/lua/vp'
local COOKIE = 'vptoken'
local PUBLIC = os.getenv('VP_PUBLIC') or 'https://translate.grumpycoder.net' .. BASE
W.shared = 'shared server'
W.scene = scene.block

local function header(request, name)
    for k, v in pairs(request.headers or {}) do
        if k:lower() == name then return type(v) == 'table' and v[1] or v end
    end
end

local function cookieToken(request)
    local c = header(request, 'cookie')
    return c and c:match('%f[%w]' .. COOKIE .. '=([^;%s]+)')
end

-- The token from the cookie, unless the request carries its own header.
local function who(request)
    if not header(request, 'authorization') then
        local t = cookieToken(request)
        if not t then return nil end
        request.headers = request.headers or {}
        request.headers.Authorization = { 'Bearer ' .. web.decode(t) }
    end
    return auth:authenticate(request)
end

local function loginPage(status, message)
    return web.html(status, 'VP translation: sign in', {
        H.h1 'Valkyrie Profile translation',
        message and H.p { class = 'red', message } or false,
        H.form { method = 'post', action = BASE .. '?p=login',
            H.label { 'Token ', H.input { type = 'password', name = 'token', size = 40, autofocus = true } },
            ' ', H.input { type = 'submit', value = 'Sign in' },
        },
    })
end

local function cookie(value, maxAge)
    return string.format('%s=%s; Path=%s; Max-Age=%d; HttpOnly; Secure; SameSite=Lax', COOKIE, value, BASE, maxAge)
end

local handle = PCSX.WebServer.Handlers['vp']
PCSX.WebServer.Handlers['vp'] = function(request)
    local q = web.parseForm(request.urlData and request.urlData.query or '')
    if q.p == 'login' and request.method == 'POST' then
        local token = web.parseForm(request.body or '').token or ''
        local name = token ~= '' and auth:authenticate({ headers = { Authorization = { 'Bearer ' .. token } } })
        if not name then return loginPage('401 Unauthorized', 'Unknown token.') end
        return web.response('303 See Other', '',
            { Location = BASE, ['Set-Cookie'] = cookie(web.encode(token), 60 * 60 * 24 * 365) })
    end
    if q.p == 'logout' then
        return web.response('303 See Other', '', { Location = BASE, ['Set-Cookie'] = cookie('', 0) })
    end
    -- The translator's emulator asks for the scene to play with a ticket of its own.
    local r = scene.withTicket(authModule, auth, q)
    if r then return r end
    local name = who(request)
    if not name then return loginPage('401 Unauthorized') end
    if q.p == 'scene-zip' or q.p == 'play' and request.method == 'POST' then
        local form = request.method == 'POST' and web.parseForm(request.body or '') or {}
        r = scene.signedIn(authModule, auth, name, PUBLIC, q, form)
        if r then return r end
    end
    -- The handler runs to completion before the next request, so the author
    -- set here belongs to this request only.
    if request.method == 'POST' and request.body then
        local form = web.parseForm(request.body)
        if form.author then
            local parts = {}
            for k, v in pairs(form) do
                if k ~= 'author' then parts[#parts + 1] = web.encode(k) .. '=' .. web.encode(v) end
            end
            parts[#parts + 1] = 'author=' .. web.encode(name)
            request.body = table.concat(parts, '&')
        end
    end
    local saved = M.author
    M.author = name
    local ok, page = pcall(handle, request)
    M.author = saved
    if not ok then error(page) end
    return page
end

-- The script index takes 20 s or so; build it now rather than on the first page.
local t0 = os.clock()
local idx, err = W.index()
print(string.format('serve-web: %s, tokens %s, %s', os.getenv('VP_TDB'), tokens,
    idx and (#idx.list .. ' room scripts in ' .. string.format('%.1f', os.clock() - t0) .. ' s') or err))
-- Same for the original-text index behind "N other lines" and propagation.
if idx then
    t0 = os.clock()
    local texts = 0
    for _ in pairs(M.sourceIndex()) do texts = texts + 1 end
    print(string.format('serve-web: %d distinct original texts in %.1f s', texts, os.clock() - t0))
    -- The other US disc (VP_DISC_US2) for the per-disc recap, and the
    -- Japanese disc (VP_DISC_JP) for the Japanese pane.
    t0 = os.clock()
    for _, d in ipairs(M.discs() or {}) do
        local n = 0
        for _ in pairs(d.keys or {}) do n = n + 1 end
        print(string.format('serve-web: US disc %s: %s', tostring(d.disc), d.err or (n .. ' room scripts')))
    end
    print(string.format('serve-web: Japanese disc %s (%.1f s)', VP.jp.status(), os.clock() - t0))
end
