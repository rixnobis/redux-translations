-- Translator authentication for remote.lua.
--
--   local auth = require('auth').open('/path/to/tokens')
--   PCSX.WebServer.Handlers['tdb'] = remote.handler(backend, auth)
--
-- Each translator has a bearer token. The server never stores the token, only
-- its SHA-256: the tokens file holds one "name hexdigest" per line (blank lines
-- and lines starting with # are skipped). auth-mint.sh makes a token and its
-- line. The file is re-read on every request, so a token can be added or
-- revoked without restarting the server, and a missing file refuses everyone.
--
-- authenticate(request) returns the translator's name, or nil and a reason.
-- stamp(name, rec) returns a copy of rec authored by that name.

-- The bitwise operators are 32-bit signed on Redux's LuaJIT and 64-bit on
-- PUC-Lua 5.4 (the browser build), so every value is masked back to 32 bits
-- before it is shifted right or rotated, and the digits are formatted from the
-- value modulo 2^32, which is the same unsigned number on both.
local M32 = 0xffffffff
local function ror(x, n) return ((x >> n) | (x << (32 - n))) & M32 end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function sha256(msg)
    local len = #msg
    local bits = len * 8
    msg = msg .. '\128' .. string.rep('\0', (55 - len) % 64)
    -- 64-bit big-endian length; strings here are far below 2^32 bytes.
    msg = msg .. '\0\0\0' .. string.char(math.floor(bits / 2 ^ 32) % 256)
        .. string.char((bits >> 24) & 0xff, (bits >> 16) & 0xff, (bits >> 8) & 0xff, bits & 0xff)
    local h = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
    local w = {}
    for chunk = 1, #msg, 64 do
        for i = 0, 15 do
            local a, b, c, d = msg:byte(chunk + i * 4, chunk + i * 4 + 3)
            w[i] = (a << 24 | b << 16 | c << 8 | d) & M32
        end
        for i = 16, 63 do
            local x, y = w[i - 15], w[i - 2]
            local s0 = ror(x, 7) ~ ror(x, 18) ~ (x >> 3)
            local s1 = ror(y, 17) ~ ror(y, 19) ~ (y >> 10)
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & M32
        end
        local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
        for i = 0, 63 do
            local S1 = ror(e, 6) ~ ror(e, 11) ~ ror(e, 25)
            local ch = (e & f) ~ (~e & g)
            local t1 = (hh + S1 + ch + K[i + 1] + w[i]) & M32
            local S0 = ror(a, 2) ~ ror(a, 13) ~ ror(a, 22)
            local maj = (a & b) ~ (a & c) ~ (b & c)
            local t2 = (S0 + maj) & M32
            hh, g, f, e, d, c, b, a = g, f, e, (d + t1) & M32, c, b, a, (t1 + t2) & M32
        end
        h[1], h[2], h[3], h[4] = (h[1] + a) & M32, (h[2] + b) & M32, (h[3] + c) & M32, (h[4] + d) & M32
        h[5], h[6], h[7], h[8] = (h[5] + e) & M32, (h[6] + f) & M32, (h[7] + g) & M32, (h[8] + hh) & M32
    end
    local out = {}
    for i = 1, 8 do out[i] = string.format('%08x', h[i] % 0x100000000) end
    return table.concat(out)
end

-- Compares two digests without stopping at the first difference.
local function same(x, y)
    if #x ~= #y then return false end
    local diff = 0
    for i = 1, #x do diff = diff | (x:byte(i) ~ y:byte(i)) end
    return diff == 0
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local s = f:read('*a')
    f:close()
    return s
end

local function parse(text)
    local entries = {}
    for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        line = line:gsub('\r$', '')
        if line:match('%S') and not line:match('^%s*#') then
            local name, digest = line:match('^%s*(%S+)%s+(%x+)%s*$')
            if name and #digest == 64 then table.insert(entries, { name = name, digest = digest:lower() }) end
        end
    end
    return entries
end

local Auth = {}
Auth.__index = Auth

function Auth:reload()
    local text = readFile(self.path)
    if text == nil then
        -- A missing file refuses everyone; it never falls back to the last list.
        self.text, self.entries = nil, {}
    elseif text ~= self.text then
        self.text, self.entries = text, parse(text)
    end
end

function Auth:authenticate(request)
    local header
    for k, v in pairs(request.headers or {}) do
        if k:lower() == 'authorization' then header = type(v) == 'table' and v[1] or v end
    end
    if not header then return nil, 'no token' end
    local scheme, token = header:match('^%s*(%a+)%s+(%S+)%s*$')
    if not scheme or scheme:lower() ~= 'bearer' then token = nil end
    if not token then return nil, 'malformed authorization' end
    self:reload()
    local digest = sha256(token)
    local who
    for _, e in ipairs(self.entries) do
        if same(digest, e.digest) then who = who or e.name end
    end
    if who then return who end
    return nil, 'unknown token'
end

function Auth:stamp(name, rec)
    local c = {}
    for k, v in pairs(rec) do c[k] = v end
    c.author = name
    return c
end

local auth = { sha256 = sha256 }

function auth.open(path)
    local self = setmetatable({ path = path, entries = {} }, Auth)
    self:reload()
    return self
end

return auth
