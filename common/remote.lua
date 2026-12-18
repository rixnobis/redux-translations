-- A translation database shared through Redux's web server.
--
-- Two halves over one wire format:
--
--   local remote = require 'remote'
--   -- server, on the machine that holds the database:
--   PCSX.WebServer.Handlers['tdb'] = remote.handler(backend, auth)
--   -- client, anywhere:
--   local b = remote.client { transport = fn, token = '...' }
--   -- tdb.open { backend = 'remote', ... } needs the backend registered first:
--   tdb.backends.remote = { open = function(opts) return remote.client(opts) end }
--   b:get(key, idx); b:compareAndSet(rec, expectedVersion, now); b:query(filter); b:history(key, idx)
--
-- backend is a tdb backend (common/tdb.lua: get, compareAndSet, query, history).
-- auth is common/auth.lua's interface: auth:authenticate(request) returns the
-- translator's name or nil and a reason; auth:stamp(name, rec) returns the
-- record with its author set from that name. Every request is authenticated
-- first; a refusal answers 401 and touches nothing. The author of a write is
-- always the authenticated translator, whatever author the request names.
--
-- The client's transport takes a request table ({ method, headers, form }, the
-- shape Redux hands a Lua handler, form values being lists) and returns the
-- HTTP status and body. Requests are application/x-www-form-urlencoded: the
-- operation in the form field `op`, a record as one field per record field,
-- each value tagged s: (string) or n: (number). Responses are one such
-- encoded record per line.
--
-- Settings and glyph records (getSetting, setSetting, getGlyph,
-- compareAndSetGlyph, glyphs, glyphHistory) use the same encoding; a setting's
-- value travels as the one-field record { value = ... }.
--
-- Staleness: get takes an optional srcHash field, the hash of the source
-- string the client holds now; query takes an optional hashes field, one
-- encoded { key, idx, srcHash } record per line, since each string has its own
-- source. A returned row whose stored srcHash is set and differs from the one
-- sent for it carries stale = 1 on the wire (the client surfaces
-- row.stale = true). Nothing is rewritten; a row with no hash sent is not flagged.
--
-- Statuses: 200 ok; 409 a put (string or glyph) whose expected version is stale, the body being
-- the stored record (empty when none); 401 not authenticated; 400 a request
-- this code cannot read.

local remote = {}

local function esc(s)
    return (tostring(s):gsub('[^%w%-%._~]', function(c) return string.format('%%%02X', c:byte()) end))
end
local function unesc(s)
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end

local function tagged(v)
    if type(v) == 'number' then return 'n:' .. string.format('%.17g', v) end
    return 's:' .. tostring(v)
end
local function untag(s)
    local kind, rest = s:sub(1, 2), s:sub(3)
    if kind == 'n:' then return tonumber(rest) end
    if kind == 's:' then return rest end
    error('bad value tag', 0)
end

-- A record (flat table of strings and numbers) as one line of key=value&....
function remote.encode(rec)
    local parts = {}
    for k, v in pairs(rec) do parts[#parts + 1] = esc(k) .. '=' .. esc(tagged(v)) end
    table.sort(parts)
    return table.concat(parts, '&')
end

function remote.decode(line)
    local rec = {}
    for pair in line:gmatch('[^&]+') do
        local k, v = pair:match('^([^=]*)=(.*)$')
        if not k then error('bad field', 0) end
        rec[unesc(k)] = untag(unesc(v))
    end
    return rec
end

local function first(v)
    if type(v) == 'table' then return v[1] end
    return v
end

-- A form (values as lists, as Redux hands them) as a flat table.
local function flat(form)
    local t = {}
    for k, v in pairs(form or {}) do t[k] = first(v) end
    return t
end

-- This build's web server fills request.form only for multipart/form-data
-- (and then with part headers, not values). A urlencoded POST arrives as the
-- raw string request.body, so read the fields from there when form is empty.
local function formOf(request)
    if next(request.form or {}) == nil and type(request.body) == 'string' then
        local t = {}
        for pair in request.body:gmatch('[^&]+') do
            local k, v = pair:match('^([^=]*)=?(.*)$')
            local function dec(s) return (s:gsub('%+', ' '):gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)) end
            t[dec(k)] = { dec(v) }
        end
        return t
    end
    return request.form
end

local function reply(status, body)
    local text = ({ [200] = 'OK', [400] = 'Bad Request', [401] = 'Unauthorized', [409] = 'Conflict' })[status] or ''
    body = body or ''
    return string.format('HTTP/1.1 %d %s\r\nContent-Length: %d\r\n\r\n%s', status, text, #body, body)
end

-- Flags rec as stale (on a copy) when the client sent a srcHash and the stored one differs.
local function flagged(rec, srcHash)
    if srcHash == nil or rec.srcHash == nil or rec.srcHash == srcHash then return rec end
    local c = {}
    for k, v in pairs(rec) do c[k] = v end
    c.stale = 1
    return c
end

-- hashOf(rec) is the srcHash the client sent for that row, or nil.
local function lines(list, hashOf)
    local out = {}
    for i, rec in ipairs(list) do out[i] = remote.encode(hashOf and flagged(rec, hashOf(rec)) or rec) end
    return table.concat(out, '\n')
end

-- The query's hashes field as a lookup by (key, idx).
local function hashLookup(field)
    if not field then return nil end
    local by = {}
    for line in field:gmatch('[^\n]+') do
        local h = remote.decode(line)
        by[tostring(h.key) .. '\0' .. tostring(h.idx)] = h.srcHash
    end
    return function(rec) return by[tostring(rec.key) .. '\0' .. tostring(rec.idx)] end
end

-- The Lua handler for Redux's web server.
function remote.handler(backend, auth)
    return function(request)
        local who, why = auth:authenticate(request)
        if not who then return reply(401, why or 'unauthenticated') end
        local ok, res = pcall(function()
            local f = flat(formOf(request))
            local op = f.op
            if op == 'get' then
                local rec = backend:get(f.key, tonumber(f.idx))
                return reply(200, rec and remote.encode(flagged(rec, f.srcHash)) or '')
            elseif op == 'put' then
                local rec = remote.decode(f.rec)
                rec = auth:stamp(who, rec)
                local stored, cur = backend:compareAndSet(rec, tonumber(f.expected), tonumber(f.now))
                if stored then return reply(200, remote.encode(cur)) end
                return reply(409, cur and remote.encode(cur) or '')
            elseif op == 'query' then
                local filter = f.filter and remote.decode(f.filter) or {}
                if filter.deleted ~= nil then filter.deleted = filter.deleted == 1 end
                return reply(200, lines(backend:query(filter), hashLookup(f.hashes)))
            elseif op == 'history' then
                return reply(200, lines(backend:history(f.key, tonumber(f.idx))))
            elseif op == 'getSetting' then
                local v = backend:getSetting(f.name)
                return reply(200, v ~= nil and remote.encode({ value = v }) or '')
            elseif op == 'setSetting' then
                backend:setSetting(f.name, remote.decode(f.rec).value)
                return reply(200, '')
            elseif op == 'getGlyph' then
                local rec = backend:getGlyph(f.lang, f.ch)
                return reply(200, rec and remote.encode(rec) or '')
            elseif op == 'putGlyph' then
                local rec = auth:stamp(who, remote.decode(f.rec))
                local stored, cur = backend:compareAndSetGlyph(rec, tonumber(f.expected), tonumber(f.now))
                if stored then return reply(200, remote.encode(cur)) end
                return reply(409, cur and remote.encode(cur) or '')
            elseif op == 'glyphs' then
                return reply(200, lines(backend:glyphs(f.lang, tonumber(f.deleted) == 1)))
            elseif op == 'glyphHistory' then
                return reply(200, lines(backend:glyphHistory(f.lang, f.ch)))
            end
            return reply(400, 'unknown op')
        end)
        if ok then return res end
        return reply(400, tostring(res))
    end
end

local function split(body)
    local list = {}
    for line in (body or ''):gmatch('[^\n]+') do
        local rec = remote.decode(line)
        if rec.stale ~= nil then rec.stale = rec.stale == 1 end
        list[#list + 1] = rec
    end
    return list
end

-- The tdb backend that talks to a handler through a transport.
local client = {}
client.__index = client

function remote.client(opts)
    return setmetatable({ transport = opts.transport, token = opts.token }, client)
end

function client:call(form)
    local f = {}
    for k, v in pairs(form) do f[k] = { v } end
    local status, body = self.transport({
        method = 'POST',
        headers = { Authorization = { 'Bearer ' .. tostring(self.token) } },
        form = f,
    })
    return status, body
end

local function writable(self)
    if (self.txDepth or 0) > 0 then
        error('remote database has no transactions: a write inside db:transaction is refused', 0)
    end
end

local function check(status, body)
    if status == 401 then error('remote database refused the token: ' .. tostring(body), 0) end
    if status ~= 200 and status ~= 409 then error('remote database error ' .. tostring(status) .. ': ' .. tostring(body), 0) end
end

-- srcHash (optional): the hash of the source string the caller holds now; the
-- returned row has stale = true when the stored one differs.
function client:get(key, idx, srcHash)
    local status, body = self:call({ op = 'get', key = key, idx = idx, srcHash = srcHash })
    check(status, body)
    return split(body)[1]
end

function client:compareAndSet(rec, expectedVersion, now)
    writable(self)
    local status, body = self:call({ op = 'put', rec = remote.encode(rec), expected = expectedVersion, now = now })
    check(status, body)
    return status == 200, split(body)[1]
end

-- hashes (optional): a list of { key, idx, srcHash }, the source hashes the
-- caller holds now; each returned row with an entry here has stale = true when
-- its stored srcHash differs.
function client:query(filter, hashes)
    local f = {}
    for k, v in pairs(filter or {}) do f[k] = (k == 'deleted') and (v and 1 or 0) or v end
    local h
    if hashes then
        local out = {}
        for i, e in ipairs(hashes) do out[i] = remote.encode({ key = e.key, idx = e.idx, srcHash = e.srcHash }) end
        h = table.concat(out, '\n')
    end
    local status, body = self:call({ op = 'query', filter = remote.encode(f), hashes = h })
    check(status, body)
    return split(body)
end

function client:history(key, idx)
    local status, body = self:call({ op = 'history', key = key, idx = idx })
    check(status, body)
    return split(body)
end

function client:getSetting(name)
    local status, body = self:call({ op = 'getSetting', name = name })
    check(status, body)
    local r = split(body)[1]
    return r and r.value
end

function client:setSetting(name, value)
    writable(self)
    local status, body = self:call({ op = 'setSetting', name = name, rec = remote.encode({ value = value }) })
    check(status, body)
end

function client:getGlyph(lang, ch)
    local status, body = self:call({ op = 'getGlyph', lang = lang, ch = ch })
    check(status, body)
    return split(body)[1]
end

function client:compareAndSetGlyph(rec, expectedVersion, now)
    writable(self)
    local status, body = self:call({ op = 'putGlyph', rec = remote.encode(rec), expected = expectedVersion, now = now })
    check(status, body)
    return status == 200, split(body)[1]
end

function client:glyphs(lang, deleted)
    local status, body = self:call({ op = 'glyphs', lang = lang, deleted = deleted and 1 or 0 })
    check(status, body)
    return split(body)
end

function client:glyphHistory(lang, ch)
    local status, body = self:call({ op = 'glyphHistory', lang = lang, ch = ch })
    check(status, body)
    return split(body)
end

-- There is no server-side transaction: each write is its own request and is
-- committed when it answers, so a callback that raised after a write could not
-- be rolled back. A transaction on this backend is read-only: fn runs, and a
-- write inside it raises before anything is sent.
local function pack(...) return { n = select('#', ...), ... } end
function client:transaction(fn)
    self.txDepth = (self.txDepth or 0) + 1
    local res = pack(pcall(fn, self))
    self.txDepth = self.txDepth - 1
    if not res[1] then error(res[2], 0) end
    return unpack(res, 2, res.n)
end
function client:close() end

-- Wraps a handler for browser clients on other origins (Redux in a web page).
-- origins lists the allowed origins exactly, e.g. { 'https://tools.psx.dev' }.
-- A preflight (OPTIONS) from an allowed origin answers 204 with the methods and
-- headers the client sends, without reaching the handler, so it needs no token;
-- every other request goes through the handler, and an allowed origin gets
-- Access-Control-Allow-Origin added to the answer. Other origins get no CORS
-- headers, so a browser on them cannot read any answer.
function remote.cors(handler, origins)
    local allowed = {}
    for _, o in ipairs(origins or {}) do allowed[o] = true end
    return function(request)
        local origin
        for k, v in pairs(request.headers or {}) do
            if k:lower() == 'origin' then origin = type(v) == 'table' and v[1] or v end
        end
        local ok = origin and allowed[origin]
        if request.method == 'OPTIONS' then
            if not ok then return 'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n' end
            return 'HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: ' .. origin
                .. '\r\nAccess-Control-Allow-Methods: GET, POST\r\n'
                .. 'Access-Control-Allow-Headers: Authorization, Content-Type\r\n'
                .. 'Access-Control-Max-Age: 600\r\nVary: Origin\r\nContent-Length: 0\r\n\r\n'
        end
        local resp = handler(request)
        if ok and type(resp) == 'string' then
            resp = resp:gsub('^(HTTP/[^\r]*\r\n)', function(line)
                return line .. 'Access-Control-Allow-Origin: ' .. origin .. '\r\nVary: Origin\r\n'
            end, 1)
        end
        return resp
    end
end

return remote
