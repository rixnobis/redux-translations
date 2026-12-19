-- A translation database served to translators over Redux's web server.
--   pcsx-redux -cli -testmode -no-ui -webserver -webserver-port <port> -dofile common/serve.lua
-- Env: TDB_DB (sqlite file, created if missing), TDB_TOKENS (auth.lua tokens
-- file), TDB_ORIGINS (comma-separated web origins allowed to call it, e.g.
-- https://tools.psx.dev; empty allows none). The database answers at
-- /api/v1/lua/tdb. The web server listens on every interface, so put it behind
-- a reverse proxy or a firewall: every request needs a token, but the
-- emulator's own web API (RAM, VRAM, execution) shares the port.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. package.path
local tdb = require 'tdb'
local remote = require 'remote'
local auth = require 'auth'

local db = assert(os.getenv('TDB_DB'), 'TDB_DB is not set')
local tokens = assert(os.getenv('TDB_TOKENS'), 'TDB_TOKENS is not set')
local origins = {}
for o in (os.getenv('TDB_ORIGINS') or ''):gmatch('[^,%s]+') do table.insert(origins, o) end

local backend = tdb.backends.sqlite.open(db, {})
PCSX.WebServer.Handlers['tdb'] = remote.cors(remote.handler(backend, auth.open(tokens)), origins)
print(string.format('serve: %s, tokens %s, origins %s', db, tokens, table.concat(origins, ' ')))
