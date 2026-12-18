-- Tests for auth.lua.
--   pcsx-redux -cli -dofile common/auth-test.lua
-- Plain Lua; nothing here needs the emulator.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. package.path
local auth = require 'auth'

local pass, fail = 0, 0
local function eq(name, got, want)
    if got == want then pass = pass + 1 else
        fail = fail + 1
        print(string.format('FAIL %s: got %s, want %s', name, tostring(got), tostring(want)))
    end
end

-- FIPS 180-2 vectors, plus lengths on both sides of the one-block padding edge.
eq('sha256 empty', auth.sha256(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
eq('sha256 abc', auth.sha256('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
eq('sha256 two blocks', auth.sha256('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
    '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1')
eq('sha256 55', auth.sha256(string.rep('a', 55)), '9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318')
eq('sha256 56', auth.sha256(string.rep('a', 56)), 'b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a')
eq('sha256 64', auth.sha256(string.rep('a', 64)), 'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb')

local path = os.tmpname()
local function write(text) local f = assert(io.open(path, 'wb')) f:write(text) f:close() end
write('# translators\n\nmarie ' .. auth.sha256('tok-marie') .. '\r\njean ' .. auth.sha256('tok-jean'):upper() .. '\nbroken line\n')
local a = auth.open(path)
local function req(v) return { headers = v and { Authorization = { v } } or {} } end

eq('marie', a:authenticate(req('Bearer tok-marie')), 'marie')
eq('jean, uppercase digest in the file', a:authenticate(req('Bearer tok-jean')), 'jean')
eq('uppercase scheme', a:authenticate(req('BEARER tok-marie')), 'marie')
eq('lowercase scheme and header name', a:authenticate({ headers = { authorization = { 'bearer tok-marie' } } }), 'marie')

-- Refusals: each must return nil and say why.
local who, why = a:authenticate(req(nil))
eq('no header refused', who, nil) eq('no header reason', why, 'no token')
who, why = a:authenticate(req('Bearer tok-nobody'))
eq('unknown token refused', who, nil) eq('unknown token reason', why, 'unknown token')
who, why = a:authenticate(req('Basic dG9rLW1hcmll'))
eq('other scheme refused', who, nil) eq('other scheme reason', why, 'malformed authorization')
who = a:authenticate(req('Bearer ' .. auth.sha256('tok-marie')))
eq('the stored digest is not a token', who, nil)
who = a:authenticate(req('Bearer tok-mari'))
eq('a prefix is not a token', who, nil)
who = a:authenticate(req('Bearer broken'))
eq('a malformed line names nobody', who, nil)

-- The file is re-read: revoking marie takes effect on the next request.
write('jean ' .. auth.sha256('tok-jean') .. '\n')
eq('revoked', a:authenticate(req('Bearer tok-marie')), nil)
eq('still jean', a:authenticate(req('Bearer tok-jean')), 'jean')
os.remove(path)
eq('missing file refuses', a:authenticate(req('Bearer tok-jean')), nil)

local rec = { key = 'k', author = 'mallory' }
local s = a:stamp('jean', rec)
eq('stamped', s.author, 'jean')
eq('original untouched', rec.author, 'mallory')

print(string.format('auth-test: %d passed, %d failed', pass, fail))
if PCSX and PCSX.quit then PCSX.quit(fail == 0 and 0 or 1) elseif fail > 0 then os.exit(1) end
