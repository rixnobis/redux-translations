-- Client half of remote-client-live.sh: the real transport (remote-http.lua)
-- against a handler served by this same Redux through -webserver. Two
-- translators, marie and jean, go through tdb.open { backend = 'remote' }.
--
-- Runs two ways. Under the test binary the script is loaded as a luaunit
-- suite (TestRemoteClient). With a full build, run it directly:
--   REMOTE_CLIENT_LIVE=standalone TRANSLATIONS_COMMON=common \
--     pcsx-redux -cli -testmode -no-ui -webserver -webserver-port 18943 -dofile common/remote-client-live.lua
-- Env: TRANSLATIONS_COMMON (the common/ directory), REMOTE_CLIENT_PORT,
-- REMOTE_CLIENT_BREAK (method | auth | body: break the request on its way out, to
-- show the checks catch a bad transport).

local common = assert(os.getenv('TRANSLATIONS_COMMON'), 'TRANSLATIONS_COMMON must name the common/ directory')
package.path = common .. '/?.lua;' .. package.path
local tdb = require 'tdb'
local remote = require 'remote'
local rh = require 'remote-http'

local port = os.getenv('REMOTE_CLIENT_PORT') or '18943'
local url = 'http://127.0.0.1:' .. port .. '/api/v1/lua/tdb'
local brk = os.getenv('REMOTE_CLIENT_BREAK')
if brk == '' then brk = nil end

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

-- The binding as the transport calls it, optionally broken on the way out.
local function send(opts, cb)
    if brk == 'method' then opts.method = 'GET' end
    if brk == 'auth' then opts.headers.Authorization = nil end
    if brk == 'body' then opts.body = '' end
    return Support.File.httpRequest(opts, cb)
end

local function open(token)
    return tdb.open { backend = 'remote', path = { url = url, token = token, httpRequest = send } }
end

-- Called from the main chunk, outside any coroutine.
local outsideOk, outsideErr = pcall(rh.transport { url = url }, { method = 'POST', form = {} })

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

-- A section that raises counts as a failure and the run goes on.
local function step(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        fail = fail + 1
        print('FAIL ' .. name .. ' raised: ' .. tostring(err))
    end
end

local function checks()
    local marie, jean = open('tok-marie'), open('tok-jean')
    local recA = { idx = 3, key = 'k1', srcHash = 'h', status = 1, tokens = '{{ch="B"},{ch="o"}}' }
    local recB = { idx = 3, key = 'k1', srcHash = 'h', status = 1, tokens = '{{ch="X"}}' }
    local recC = { idx = 3, key = 'k1', srcHash = 'h', status = 1, tokens = '{{ch="Y"}}' }

    step('marie-writes', function()
        local ok, stored = marie.backend:compareAndSet(recA, 0, 1)
        eq('positive control: marie first write accepted over the real transport', ok, true)
        eq('marie write stamped author=marie', stored and stored.author, 'marie')
        eq('marie write is version 1', stored and stored.version, 1)
    end)

    step('jean-reads', function()
        local row = jean:get('k1', 3)
        eq('jean reads marie row through tdb', row and row.author, 'marie')
    end)

    step('jean-writes', function()
        local jok, js = jean.backend:compareAndSet(recB, 1, 2)
        eq('jean write at expected=1 accepted', jok, true)
        eq('jean write is version 2', js and js.version, 2)
        eq('jean write authored by jean', js and js.author, 'jean')
    end)

    step('stale', function()
        local sok, cur = marie.backend:compareAndSet(recC, 1, 3)
        eq('marie stale write returns false (409 path)', sok, false)
        eq('409 carries jean row author', cur and cur.author, 'jean')
        eq('409 carries version 2', cur and cur.version, 2)
    end)

    step('history', function()
        local hist = jean.backend:history('k1', 3)
        eq('history has two versions', #hist, 2)
    end)

    local bad = open('tok-nobody')
    local bok, berr = pcall(bad.get, bad, 'k1', 3)
    eq('wrong token raises', bok, false)
    eq('wrong token message names the token', tostring(berr):find('refused the token', 1, true) ~= nil, true)

    eq('call outside a coroutine raises', outsideOk, false)
    eq('outside-coroutine message says so', tostring(outsideErr):find('outside a coroutine', 1, true) ~= nil, true)

    print(string.format('summary: %d passed, %d failed%s', pass, fail, brk and (' (broken transport: ' .. brk .. ')') or ''))
    os.remove(path)
    return fail
end

if os.getenv('REMOTE_CLIENT_LIVE') == 'standalone' then
    rh.run(checks, function(ok, res)
        if not ok then print('FAIL checks raised: ' .. tostring(res)) end
        PCSX.quit(ok and res == 0 and 0 or 1)
    end)
else
    TestRemoteClient = {}
    function TestRemoteClient:test_twoTranslators()
        local failed = checks()
        require('luaunit').assertEquals(failed, 0)
    end
end
