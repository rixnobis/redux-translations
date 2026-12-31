-- The model behind a game's Translate views: the open translation database
-- (common/tdb.lua), one string's edit state, the versioned save, the history,
-- and the glyph edits. Nothing here draws, and nothing here knows a game's
-- text format: that comes from the game table given to install().
--
--   local M = require('tmodel').install({}, game)
--
-- A script is whatever object the game uses for one set of strings; this
-- module only hands it back to the game. The game table provides:
--   open(path)                 -> a database (tdb.open with the game's options)
--                              (path is a { backend = 'remote', ... } target when M.remote is set)
--   onOpen(db)                 optional, called after a database opens
--   key(script), first(script) the database key and the first string index
--   source(script, i)          the original tokens of string i
--   hash(script, i)            the hash stored as srcHash for string i
--   editable(tokens, lookup, script)  tokens as the text a translator edits
--   parse(script, text, charset) -> tokens, or nil, message, byte position
--   originalBox(script, i)     { x, y, width, height } of string i, numbers or nil
--   saveContext(script, i, lookup)  the context handed to beforeSave hooks
--   defaultCharset()           the characters allowed with no database open
--   occurrences(script, i)     optional: the other strings with the same original
--                              text, a list of { script, i, lookup, path }
--   accepts(target, tokens, script)  optional: whether tokens saved on script can be
--                              copied to target, one of its occurrences
--   glyph                      the glyph format, see the Glyphs section below
--
-- An edit state is a plain table: base (the version it was loaded from), text,
-- status, note, override and boxX/boxY/boxW/boxH, sourceChanged, and
-- optionally author (the translator saving it, M.author when absent).

local tdb = require 'tdb'

local T = {}

function T.install(M, game)
    M.game = game
    M.author = M.author or os.getenv('USER') or ''

    function M.open(path)
        if M.db then M.db:close() end
        M.db, M.dbError = nil, nil
        -- A path that is an http(s) URL opens the shared remote database there,
        -- with M.token, instead of a file (M.remote is then { url, token }).
        -- A remote set by the caller stays in use whatever the path.
        local target = path
        if type(path) == 'string' and path:match('^https?://') then
            M.remote, M.remoteFromPath = { url = path, token = M.token or '' }, true
        elseif M.remoteFromPath then
            M.remote, M.remoteFromPath = nil, nil
        end
        if M.remote then
            require 'remote-http'
            target = { backend = 'remote-cache', path = M.remoteOptions() }
        end
        local ok, db = pcall(game.open, target)
        if ok then
            M.db, M.openPath = db, M.remote and M.remote.url or path
            if game.onOpen then game.onOpen(db) end
            if M.remote then M.refresh() end
        else
            M.dbError = tostring(db)
        end
        return M.db
    end

    -- M.connectionFile, when the game sets it, remembers the last server opened
    -- (URL and token, one per line) so the next session reconnects by itself.
    function M.loadConnection()
        local f = M.connectionFile and io.open(M.connectionFile, 'r')
        if not f then return false end
        local url, token = f:read('*l'), f:read('*l')
        f:close()
        if not (url and url:match('^https?://')) then return false end
        M.path, M.token = url, token or ''
        return true
    end

    function M.saveConnection()
        local f = M.connectionFile and io.open(M.connectionFile, 'w')
        if not f then return end
        f:write(M.path, '\n', M.token or '', '\n')
        f:close()
    end

    -- The remote database is used through a local cache and a write queue
    -- (common/remote-cache.lua), because the editor cannot yield to wait for
    -- the network. A save is answered as saved at once; if the server later
    -- refuses it as stale, the edit state that made it gets e.conflict (their
    -- row) and e.openConflict, the same fields M.save's 'conflict' result
    -- feeds the conflict dialog, and e.base goes back to the version the edit
    -- started from. A failed write (unreachable, token refused) puts the old
    -- row back and sets e.message and e.error. M.conflicts lists the stale
    -- saves for views that cannot reach the edit state; M.failures the failed ones.
    M.watched, M.conflicts, M.failures = {}, {}, {}

    function M.remoteOptions()
        local o = {}
        for k, v in pairs(M.remote) do o[k] = v end
        o.onConflict = function(kind, rec, theirs)
            if kind ~= 'string' then
                M.conflicts[#M.conflicts + 1] = { kind = kind, rec = rec, theirs = theirs }
                return
            end
            local w = M.watched[rec.key .. '\0' .. rec.idx]
            local row = M.db and M.db:get(rec.key, rec.idx)
            M.conflicts[#M.conflicts + 1] = { kind = kind, rec = rec, theirs = row or theirs }
            if w then
                w.e.conflict, w.e.openConflict, w.e.base = row, true, w.expected
                w.e.message = nil
                M.watched[rec.key .. '\0' .. rec.idx] = nil
            end
        end
        o.onFail = function(kind, rec, message)
            M.failures[#M.failures + 1] = { kind = kind, rec = rec, message = message }
            local w = kind == 'string' and M.watched[rec.key .. '\0' .. rec.idx]
            if w then
                w.e.base, w.e.error, w.e.message, w.e.messageColor = w.expected, message, message, 0xff5050ff
                M.watched[rec.key .. '\0' .. rec.idx] = nil
            end
        end
        -- M.cacheFile, when the game sets it, keeps the server's rows and the
        -- unsent writes on disk, so work goes on offline and survives a reload.
        if M.cacheFile and not o.snapshot then o.snapshot = M.cacheFile end
        return o
    end

    -- Fetches the remote rows again (other translators' saves arrive). Does
    -- nothing for a local file.
    function M.refresh()
        if M.remote and M.db and M.db.backend.refresh then M.db.backend:refresh() end
    end

    -- The message of the last refresh (or open) that failed, nil when it
    -- worked or for a local file.
    function M.refreshError()
        return M.remote and M.db and M.db.backend.refreshError or nil
    end

    -- Called from a draw or a handler: refreshes at most every M.refreshSeconds
    -- (default 5) and not while the last refresh is still queued.
    -- nil when connected, else the error that made the server unreachable and
    -- how many edits wait to be sent.
    function M.offline()
        local b = M.remote and M.db and M.db.backend
        if not (b and b.offline) then return nil end
        return b.offline, b:pendingWrites()
    end

    function M.tick(now)
        if not (M.remote and M.db and M.db.backend.refresh) then return end
        now = now or os.time()
        if M.db.backend.tick then M.db.backend:tick(now) end
        if M.db.backend:idle() and now - (M.refreshedAt or 0) >= (M.refreshSeconds or 5) then
            M.refreshedAt = now
            M.refresh()
        end
    end

    local function snapshot(e)
        return { text = e.text, status = e.status, note = e.note, override = e.override,
            boxX = e.boxX, boxY = e.boxY, boxW = e.boxW, boxH = e.boxH }
    end
    local function modified(e)
        local o = e.orig
        if not o then return false end
        for k, val in pairs(o) do if e[k] ~= val then return true end end
        return false
    end

    -- After a refresh: for each open edit state whose row is now newer than
    -- the version it was loaded from, an unmodified one is reloaded in place
    -- (same table), one with unsaved changes keeps them and gets
    -- e.serverChanged (their row) for the view to flag. States with a
    -- conflict or a save in flight are left to those paths. Returns how many
    -- were reloaded.
    function M.syncEdits(script, edits, lookup)
        if not (M.remote and M.db) then return 0 end
        local key, n = game.key(script), 0
        for i, e in pairs(edits) do
            local row = M.db:get(key, i)
            local w = M.watched[key .. '\0' .. i]
            if row and row.version > e.base and not e.conflict and not e.openConflict and not (w and w.e == e) then
                if modified(e) then
                    e.serverChanged = row
                else
                    for k in pairs(e) do e[k] = nil end
                    for k, val in pairs(M.loadEdit(script, i, lookup)) do e[k] = val end
                    n = n + 1
                end
            elseif e.serverChanged and (not row or row.version <= e.base) then
                e.serverChanged = nil
            end
        end
        return n
    end

    -- The edit state of string i as the database holds it now.
    function M.loadEdit(script, i, lookup)
        local row = M.db:get(game.key(script), i)
        local live = row and not row.deletedAt
        local e = {
            base = row and row.version or 0,
            text = game.editable(live and row.tokens or game.source(script, i), lookup, script),
            -- A line still untranslated opens as draft, so saving a first
            -- translation marks it draft unless the translator picks otherwise.
            status = live and row.status ~= tdb.status.untranslated and row.status or tdb.status.draft,
            note = live and row.note or '',
            override = live and (row.boxX or row.boxY or row.boxW or row.boxH) and true or false,
            sourceChanged = row and row.srcHash and row.srcHash ~= game.hash(script, i),
        }
        local box = game.originalBox(script, i)
        e.boxX = live and row.boxX or box.x or 0
        e.boxY = live and row.boxY or box.y or 0
        e.boxW = live and row.boxW or box.width or 0
        e.boxH = live and row.boxH or box.height or 0
        e.orig = snapshot(e)
        return e
    end

    -- The edit's text as tokens, or nil, message, byte position. Only
    -- characters of the database's target language parse.
    function M.parse(script, e) return game.parse(script, e.text, M.charset()) end

    -- Characters the open database's target language may use.
    function M.charset() return M.db and M.db:charset() or game.defaultCharset() end

    -- Sets the open database's languages (BCP 47 tags). Returns true, or nil
    -- and a message, in which case neither changed.
    function M.setLanguages(target, source)
        if not M.db then return nil, 'No database open' end
        for _, t in ipairs({ target, source }) do
            if not M.db.languages.valid(t) then return nil, 'Not a language tag: ' .. tostring(t) end
        end
        M.db:setLanguage('target', target)
        M.db:setLanguage('source', source)
        return true
    end

    -- The open database's target and source languages, or the defaults.
    function M.languages()
        if not M.db then return 'fr', 'en' end
        return M.db:targetLanguage(), M.db:sourceLanguage()
    end

    local function rowFromEdit(script, i, e, tokens)
        local author = e.author or M.author
        local row = {
            key = game.key(script), idx = i, srcHash = game.hash(script, i), tokens = tokens, status = e.status,
            author = author ~= '' and author or nil, note = e.note ~= '' and e.note or nil,
        }
        if e.override then row.boxX, row.boxY, row.boxW, row.boxH = e.boxX, e.boxY, e.boxW, e.boxH end
        return row
    end

    -- A row that holds a translation: live and not untranslated.
    local function translated(row)
        return row and not row.deletedAt and row.status ~= tdb.status.untranslated
    end
    local function same(a, b) return tdb.serialize(a) == tdb.serialize(b) end

    -- The other strings with the same original text as string i, sorted by
    -- what they hold against string i's stored translation: same (the same
    -- translation), untranslated, and differ (another translation). Each entry
    -- is the game's occurrence plus key and row. nil when the game cannot list
    -- occurrences.
    function M.occurrences(script, i)
        if not (game.occurrences and M.db) then return nil end
        local list = game.occurrences(script, i)
        if not list then return nil end
        local mine = M.db:get(game.key(script), i)
        mine = translated(mine) and mine or nil
        local r = { total = 0, same = {}, untranslated = {}, differ = {} }
        local myKey = game.key(script)
        for _, o in ipairs(list) do
            local key = game.key(o.script)
            if not (key == myKey and o.i == i) then
                local row = M.db:get(key, o.i)
                local entry = { script = o.script, i = o.i, lookup = o.lookup, path = o.path, key = key, row = row }
                local into
                if not translated(row) then
                    into = r.untranslated
                elseif mine and same(row.tokens, mine.tokens) then
                    into = r.same
                else
                    into = r.differ
                end
                into[#into + 1] = entry
                r.total = r.total + 1
            end
        end
        return r
    end

    -- M.occurrences for an edit state, kept on it until its next save (a
    -- view draws every frame; the list can run to a thousand strings).
    function M.editOccurrences(script, i, e)
        if e.occurrences == nil then e.occurrences = M.occurrences(script, i) or false end
        return e.occurrences or nil
    end

    -- One line for a view: the other strings sharing this original, and what
    -- a save would do to them. nil when there are none.
    function M.occurrenceLine(occ)
        if not occ or occ.total == 0 then return nil end
        local s = string.format('Same original text in %d other line%s: %d with this translation, %d untranslated, %d with a different translation.',
            occ.total, occ.total == 1 and '' or 's', #occ.same, #occ.untranslated, #occ.differ)
        return s
    end

    -- What the last save did to the other lines, or nil.
    function M.propagatedLine(e)
        local n = e.propagated
        if not n then return nil end
        local s = string.format('Also saved on %d other line%s.', n.written, n.written == 1 and '' or 's')
        if n.changed > 0 then s = s .. string.format(' %d changed meanwhile and were left alone.', n.changed) end
        if n.refused > 0 then s = s .. string.format(' %d refused it (see those lines).', n.refused) end
        return s
    end

    -- Copies a translation just saved on one string to the targets (entries of
    -- M.occurrences, read before that save). A target is written only if it
    -- still holds what it held then: no translation, or `previous` (the
    -- tokens the saved string held, so lines that followed it follow it
    -- again). Each target keeps its own box override and note. A status the
    -- target's box refuses (a reviewed line that does not fit) is saved as
    -- draft. A target that already holds `tokens` only ever goes from draft to
    -- reviewed, when the saved line is reviewed and the target's box takes it.
    -- Returns counts: written, already, changed (moved on meanwhile, skipped),
    -- refused (by the box check, or by the game for that target).
    local function propagate(script, targets, e, tokens, previous)
        local n = { written = 0, changed = 0, refused = 0, already = 0 }
        for _, t in ipairs(targets) do
            local cur = M.db:get(t.key, t.i)
            local still = not translated(cur) or (previous and same(cur.tokens, previous))
            local holds = translated(cur) and same(cur.tokens, tokens)
            if holds and not (e.status == tdb.status.reviewed and cur.status == tdb.status.draft) then
                n.already = n.already + 1
            elseif not holds and not still then
                n.changed = n.changed + 1
            elseif game.accepts and not game.accepts(t.script, tokens, script) then
                n.refused = n.refused + 1
            else
                local author = e.author or M.author
                local row = {
                    key = t.key, idx = t.i, srcHash = game.hash(t.script, t.i), tokens = tokens, status = e.status,
                    author = author ~= '' and author or nil,
                    note = cur and not cur.deletedAt and cur.note or nil,
                }
                if cur and not cur.deletedAt then
                    row.boxX, row.boxY, row.boxW, row.boxH = cur.boxX, cur.boxY, cur.boxW, cur.boxH
                end
                local expected = cur and cur.version or 0
                local context = game.saveContext(t.script, t.i, t.lookup)
                local ok = M.db:put(row, expected, context)
                if ok == nil and row.status ~= tdb.status.draft and not holds then
                    row.status = tdb.status.draft
                    ok = M.db:put(row, expected, context)
                end
                if ok then
                    n.written = n.written + 1
                elseif ok == false then
                    n.changed = n.changed + 1
                elseif holds then
                    n.already = n.already + 1
                else
                    n.refused = n.refused + 1
                end
            end
        end
        return n
    end

    -- Saves e as the version after `expected`. Returns 'saved', row;
    -- 'conflict', their row; or 'error', message. On success e.base and
    -- e.sourceChanged follow. Unless e.propagate is false, a translated save
    -- also fills the strings with the same original text that are still
    -- untranslated or still hold this string's previous translation; the
    -- counts are in e.propagated.
    function M.save(script, i, e, tokens, expected, lookup)
        local targets, previous
        e.propagated = nil
        if e.propagate ~= false and e.status ~= tdb.status.untranslated then
            local occ = M.occurrences(script, i)
            if occ and occ.total > 0 then
                targets = {}
                for _, t in ipairs(occ.untranslated) do targets[#targets + 1] = t end
                for _, t in ipairs(occ.same) do targets[#targets + 1] = t end
                local old = M.db:get(game.key(script), i)
                previous = translated(old) and old.tokens or nil
            end
        end
        local ok, r = M.db:put(rowFromEdit(script, i, e, tokens), expected, game.saveContext(script, i, lookup))
        if ok then
            e.base, e.sourceChanged, e.serverChanged, e.orig = r.version, false, nil, snapshot(e)
            if M.remote then M.watched[game.key(script) .. '\0' .. i] = { e = e, expected = expected } end
            if targets and #targets > 0 then e.propagated = propagate(script, targets, e, tokens, previous) end
            e.occurrences = nil
            return 'saved', r
        elseif ok == false then
            return 'conflict', r
        end
        return 'error', r
    end

    -- First string after `from` with this status, wrapping around and ending
    -- on `from` itself. A string with no live row is untranslated.
    function M.nextWithStatus(script, count, from, status)
        local first, key = game.first(script), game.key(script)
        local n = count - first + 1
        for k = 1, n do
            local i = (from - first + k) % n + first
            local row = M.db:get(key, i)
            local st = row and not row.deletedAt and row.status or tdb.status.untranslated
            if st == status then return i end
        end
        return nil
    end

    -- Counts by status over strings first..count, indexed 0..2.
    function M.counts(script, count)
        local first = game.first(script)
        local c = { [0] = 0, 0, 0 }
        local seen = 0
        for row in M.db:query { script = game.key(script) } do
            if row.idx >= first and row.idx <= count then
                c[row.status] = (c[row.status] or 0) + 1
                seen = seen + 1
            end
        end
        c[0] = c[0] + (count - first + 1 - seen)
        return c
    end

    -- One line per saved version of string i, oldest first.
    function M.history(script, i, lookup)
        local out = {}
        for _, h in ipairs(M.db:history(game.key(script), i)) do
            local t = h.tokens and game.editable(h.tokens, lookup, script):gsub('\n', ' / ') or ''
            if #t > 80 then t = t:sub(1, 80) .. '...' end
            out[#out + 1] = string.format('v%d %s %s %s%s: %s', h.version, os.date('!%Y-%m-%d %H:%M', h.updatedAt),
                h.author or '?', tdb.statusNames[h.status] or '?', h.deletedAt and ' (deleted)' or '', t)
        end
        return out
    end

    -- Glyphs. The database's target language owns a set of edited and added
    -- glyphs (tdb putGlyph); the views edit them through these. game.glyph
    -- provides rows(data, height), blank(), encode(rows), extent(rows),
    -- origin(ch, lang, live), entries(lang, edits), check(glyph, charset) and
    -- height. A glyph edit state is: ch, base (the stored version it was read
    -- at, 0 for none), rows, width (the advance), origin ('retail', 'letter',
    -- 'edited', 'added' or 'new'), note, and conflict after a stale save.
    local G = game.glyph

    function M.glyphEntries()
        return G.entries(M.db:glyphLanguage(), M.db:glyphEdits())
    end

    function M.loadGlyph(ch)
        local row = M.db:glyph(ch)
        local g = M.db:charset()[ch]
        local live = row and not row.deletedAt
        return {
            ch = ch,
            base = row and row.version or 0,
            rows = g and G.rows(g.data, g.height) or G.blank(),
            width = g and g.width or 1,
            origin = g and G.origin(ch, M.db:targetLanguage(), live) or 'new',
            note = live and row.note or '',
        }
    end

    -- The glyph an edit state describes, as tdb:putGlyph takes it.
    function M.glyphOf(ge)
        return { ch = ge.ch, width = ge.width, height = G.height, data = G.encode(ge.rows),
            note = ge.note ~= '' and ge.note or nil, author = ge.author or M.author }
    end

    -- Problems (refusals) and notes of an edit state.
    function M.checkGlyph(ge) return G.check(M.glyphOf(ge), M.db:charset()) end

    -- Returns 'saved' and the row, 'conflict' and the stored row, or 'error'
    -- and a message. expected defaults to the version the state was read at.
    function M.saveGlyph(ge, expected)
        local ok, r = M.db:putGlyph(M.glyphOf(ge), expected or ge.base)
        if ok then return 'saved', r end
        if ok == false then return 'conflict', r end
        return 'error', r
    end

    -- Back to the retail or language glyph (an added character goes away).
    function M.revertGlyph(ge, expected)
        local ok, r = M.db:deleteGlyph(ge.ch, expected or ge.base, ge.author or M.author)
        if ok then return 'saved', r end
        if ok == false then return r and 'conflict' or 'error', r or 'Nothing to revert: the glyph was never edited.' end
    end

    -- One line per stored version of ch.
    function M.glyphHistory(ch)
        local out = {}
        for _, h in ipairs(M.db:glyphHistory(ch)) do
            out[#out + 1] = string.format('v%d %s %s: %s, advance %d, extent %d%s', h.version,
                os.date('!%Y-%m-%d %H:%M', h.updatedAt), h.author or '?', h.deletedAt and 'reverted' or 'saved',
                h.width, G.extent(G.rows(h.data, h.height)), h.note and (' (' .. h.note .. ')') or '')
        end
        return out
    end

    return M
end

return T
