-- Per-translator bearer-token auth for the remote string backend.
--
--   local auth = require 'auth'
--   local a = auth.new()
--   local token = a:addTranslator('marie')      -- the token is returned once, only its hash is kept
--   local who, why = a:authenticate(request)    -- request.headers.Authorization = { 'Bearer <token>' }
--   a:authorize(who, 'write', key)              -- true or false
--   local row = a:stamp(who, row)               -- row.author is set from who, whatever row held
--   a:revoke('marie')
--   a:dump()                                    -- the stored state, for tests: no plaintext tokens
--
-- authenticate returns the translator's name, or nil and a reason ('missing',
-- 'malformed', 'unknown', 'revoked'). Header names match case-insensitively.
-- Nothing here touches the database: handlers call authenticate first and
-- answer 401 before any write.

local auth = {}
auth.__index = auth

local function todo(name) return function() error('auth.' .. name .. ' is not implemented') end end

function auth.new() error('auth.new is not implemented') end
auth.addTranslator = todo('addTranslator')
auth.authenticate = todo('authenticate')
auth.authorize = todo('authorize')
auth.stamp = todo('stamp')
auth.revoke = todo('revoke')
auth.dump = todo('dump')

return auth
