-- The real transport for remote.client, over Support.File.httpRequest.
--
--   local rh = require 'remote-http'       -- also registers tdb backend 'remote'
--   tdb.open { backend = 'remote', path = { url = '...', token = '...' } }
--
-- httpRequest answers on Redux's main loop, never inline, and nothing in Lua
-- can run that loop from inside a call. So a request blocks by yielding the
-- running coroutine; the callback resumes it with the answer. Code that is not
-- in a coroutine (a bare script, a web handler, an ImGui draw) has nothing to
-- yield, and the call fails with a plain error rather than hanging. Run the
-- database work in a coroutine (rh.run) or an async continuation.

local remote = require 'remote'
local tdb = require 'tdb'

local M = {}

local function esc(s)
    return (tostring(s):gsub('[^%w%-%._~]', function(c) return string.format('%%%02X', c:byte()) end))
end

-- Redux's table of header value lists as the { name = value } httpRequest takes.
local function headers(h)
    local out = { ['Content-Type'] = 'application/x-www-form-urlencoded' }
    for k, v in pairs(h or {}) do out[k] = type(v) == 'table' and v[1] or v end
    return out
end

local function body(form)
    local parts = {}
    for k, v in pairs(form or {}) do parts[#parts + 1] = esc(k) .. '=' .. esc(type(v) == 'table' and v[1] or v) end
    table.sort(parts)
    return table.concat(parts, '&')
end

-- A transport for remote.client: request in, status and body out.
-- opts: url, timeout (milliseconds, default 10000), httpRequest (for tests).
function M.transport(opts)
    local send = opts.httpRequest or (Support and Support.File and Support.File.httpRequest)
    if type(send) ~= 'function' then
        error('this Redux has no Support.File.httpRequest, so the remote database cannot be reached;'
                  .. ' update Redux', 0)
    end
    return function(request)
        local co, main = coroutine.running()
        if not co or main then error('remote database call outside a coroutine (see remote-http.lua)', 0) end
        local done, status, data, err = false
        local waiting = false
        send({
            method = request.method,
            url = opts.url,
            headers = headers(request.headers),
            body = body(request.form),
            timeout = opts.timeout or 10000,
        }, function(s, b, e)
            done, status, data, err = true, s, b, e
            if waiting then coroutine.resume(co) end
        end)
        if not done then
            waiting = true
            coroutine.yield()
        end
        if err then error('remote database unreachable: ' .. tostring(err), 0) end
        return status, data
    end
end

-- Runs fn(...) in a coroutine; returns it so the caller can see how it ended.
-- Errors surface through the second callback argument.
function M.run(fn, finish)
    local co = coroutine.create(function()
        local ok, res = pcall(fn)
        if finish then finish(ok, res) end
    end)
    assert(coroutine.resume(co))
    return co
end

tdb.backends.remote = {
    open = function(opts)
        return remote.client { transport = opts.transport or M.transport(opts), token = opts.token }
    end,
}

-- The backend the editor uses: the same client behind a cache and a write
-- queue (remote-cache.lua), so callers that cannot yield still work. opts as
-- for 'remote', plus onConflict, onFail and snapshot (see remote-cache.lua).
tdb.backends['remote-cache'] = {
    open = function(opts)
        local client = remote.client { transport = opts.transport or M.transport(opts), token = opts.token }
        return require('remote-cache').wrap(client, { run = M.run, onConflict = opts.onConflict, onFail = opts.onFail,
            snapshot = opts.snapshot, snapshotKey = opts.snapshot and opts.url })
    end,
}

return M
