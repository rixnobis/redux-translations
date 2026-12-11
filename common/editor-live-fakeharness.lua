local pending = {}
Support.File.httpRequest = function(opts, cb)
    pending[#pending + 1] = { opts = opts, cb = cb }
    if opts.url:find('tdbping', 1, true) then
        -- one loop pass: answer everything queued, in order, each in its own step
        local batch = pending; pending = {}
        for _, p in ipairs(batch) do
            if p.opts.url:find('tdbping', 1, true) then p.cb(200, '', nil)
            else
                local h = {}
                for k, v in pairs(p.opts.headers or {}) do h[k] = { v } end
                local r = PCSX.WebServer.Handlers['tdb']({ method = p.opts.method, headers = h, form = {}, body = p.opts.body })
                local st, body = r:match('^HTTP/1.1 (%d+)[^\r]*\r\nContent%-Length: %d+\r\n\r\n(.*)$')
                p.cb(tonumber(st), body, nil)
            end
        end
    end
end
