-- Tests for auth.lua. Run them with any PCSX-Redux build:
--   pcsx-redux -cli -dofile common/auth-test.lua
-- One line per failure and a summary, then Redux quits with the failure count.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. package.path
local auth = require 'auth'

local pass, fail = 0, 0
local function eq(name, got, want)
    if got == want then
        pass = pass + 1
    else
        fail = fail + 1
        print(string.format('FAIL %s: got %s, want %s', name, tostring(got), tostring(want)))
    end
end
-- Runs f; an error counts as a failed check, so a stub fails every test.
local function try(name, f)
    local ok, err = pcall(f)
    if not ok then
        fail = fail + 1
        print('FAIL ' .. name .. ': ' .. tostring(err))
    end
end
local function req(token, headerName)
    local h = {}
    if token then h[headerName or 'Authorization'] = { 'Bearer ' .. token } end
    return { method = 'POST', headers = h }
end

try('valid token', function()
    local a = auth.new()
    local t = a:addTranslator('marie')
    eq('marie authenticates', a:authenticate(req(t)), 'marie')
    eq('lowercase header name', a:authenticate(req(t, 'authorization')), 'marie')
end)

try('missing, malformed, wrong', function()
    local a = auth.new()
    local t = a:addTranslator('marie')
    local who, why = a:authenticate(req(nil))
    eq('no header', who, nil)
    eq('no header reason', why, 'missing')
    who, why = a:authenticate({ method = 'POST', headers = { Authorization = { 'Basic ' .. t } } })
    eq('not a bearer', who, nil)
    eq('not a bearer reason', why, 'malformed')
    who, why = a:authenticate(req(t .. 'x'))
    eq('wrong token', who, nil)
    eq('wrong token reason', why, 'unknown')
end)

try('revoked', function()
    local a = auth.new()
    local t = a:addTranslator('marie')
    a:revoke('marie')
    local who, why = a:authenticate(req(t))
    eq('revoked token', who, nil)
    eq('revoked reason', why, 'revoked')
end)

try('two translators keep their own names', function()
    local a = auth.new()
    local tm, tj = a:addTranslator('marie'), a:addTranslator('jean')
    eq('tokens differ', tm ~= tj, true)
    local m, j = a:authenticate(req(tm)), a:authenticate(req(tj))
    eq('marie', m, 'marie')
    eq('jean', j, 'jean')
    eq('marie authorised to write', a:authorize(m, 'write', 'k'), true)
    eq('nobody is authorised', a:authorize(nil, 'write', 'k'), false)
end)

-- The trap: the client's own `author` field must never survive.
try('author comes from the token, not the body', function()
    local a = auth.new()
    a:addTranslator('marie')
    local row = a:stamp('marie', { key = 'k', idx = 3, author = 'jean' })
    eq('spoofed author replaced', row.author, 'marie')
    eq('other fields kept', row.idx, 3)
    eq('input row not mutated', ({ author = 'jean' }).author, 'jean')
    local input = { key = 'k', author = 'jean' }
    a:stamp('marie', input)
    eq('stamp returns a copy', input.author, 'jean')
end)

-- The second trap: no plaintext token in what is stored.
try('no plaintext token stored', function()
    local a = auth.new()
    local t = a:addTranslator('marie')
    local found = false
    local function walk(v, depth)
        if depth > 6 then return end
        if type(v) == 'string' and v:find(t, 1, true) then found = true end
        if type(v) == 'table' then
            for k, x in pairs(v) do walk(k, depth + 1) walk(x, depth + 1) end
        end
    end
    walk(a:dump(), 0)
    eq('token absent from the stored state', found, false)
end)

print(string.format('%d passed, %d failed', pass, fail))
PCSX.quit(fail > 0 and 1 or 0)
