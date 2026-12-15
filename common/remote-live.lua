-- Live server for remote-live.sh: the remote backend over Redux's real web server.
--   pcsx-redux -cli -testmode -no-ui -webserver -webserver-port <port> -dofile common/remote-live.lua
-- Never quits by itself; the shell test kills it by pid.
-- Env: REMOTE_LIVE_DB (sqlite path, default a temp file), REMOTE_LIVE_DUMP
-- (file that receives what each request looked like to the handler).

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. package.path
local tdb = require 'tdb'
local remote = require 'remote'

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

local path = os.getenv('REMOTE_LIVE_DB') or os.tmpname()
local backend = tdb.backends.sqlite.open(path, {})
local handler = remote.handler(backend, fake)

local dump = os.getenv('REMOTE_LIVE_DUMP')
local function sorted(t)
    local ks = {}
    for k in pairs(t or {}) do ks[#ks + 1] = tostring(k) end
    table.sort(ks)
    return ks
end
local function log(request)
    if not dump then return end
    local f = io.open(dump, 'a')
    if not f then return end
    f:write('--- request method=', tostring(request.method), '\n')
    for _, k in ipairs(sorted(request)) do f:write('field: ', k, '\n') end
    for _, k in ipairs(sorted(request.headers)) do
        f:write('header: [', k, '] = ', table.concat(request.headers[k], ' | '), '\n')
    end
    local b = request.body
    f:write('body: type=', type(b), ' tostring=', tostring(b):sub(1, 300), '\n')
    if type(b) == 'string' then f:write('body string: ', b:sub(1, 300), '\n') end
    for _, k in ipairs(sorted(request.form)) do
        f:write('form: [', k, '] = ', table.concat(request.form[k], ' | '), '\n')
    end
    f:close()
end

PCSX.WebServer.Handlers['tdb'] = function(request)
    log(request)
    return handler(request)
end
print('remote-live: tdb handler registered, db ' .. path)
