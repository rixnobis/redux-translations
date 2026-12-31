-- The Translate tool as a web page, over the same model as the ImGui tab
-- (translate-model.lua): with the web server enabled, open
--
--   http://localhost:8080/api/v1/lua/vp
--
-- It lists the scripts of the loaded disc, the ones outside the rooms (world
-- map, menus, battle) first, with what is left to translate in each (the lines
-- every room shares counted once), edits one string at a time
-- with the database's versioned save (a stale version shows both versions),
-- runs the fit check, and shows the game screen from /api/v1/screen/still.
--
-- The web server has no authentication: anyone who can reach the port can
-- edit the database. Run it on localhost only.
--
-- Routes are in the query string, since a Lua handler only matches its exact
-- name: ?p=list[&q=filter][&todo=1][&draft=1][&sort=room|left|draft|done|total], ?p=edit&path=...&i=N,
-- ?p=search&words=..., and POSTs to ?p=save and
-- ?p=preview (application/x-www-form-urlencoded).

VP.tweb = VP.tweb or {}
local W = VP.tweb
local M = VP.tmodel
local H = PCSX.Html
local BASE = '/api/v1/lua/vp'

local web = require 'web'
local link, html, redirect, parseForm = web.linker(BASE), web.html, web.redirect, web.parseForm
local richPair = web.richPair

-- The rich editor's script: common/ in the zip, ../common in a source tree.
web.loadRichScript(VP.readFile, { 'common/rich-text.js', '../common/rich-text.js' })

-- path -> script viewer, over the whole disc, built on first use.
function W.index() return M.scripts() end

local function ensureDb()
    if not M.db and not M.dbError then M.open(M.path) end
    M.tick()
    return M.db, M.dbError
end

local function header(back)
    local target, source = M.languages()
    return H.div {
        H.a { href = link { { 'p', 'list' } }, 'Scripts' }, ' | ',
        H.a { href = link { { 'p', 'search' } }, 'Search' }, ' | ', H.a { href = link { { 'p', 'glyphs' } }, 'Glyphs' },
        ' | ', H.a { href = link { { 'p', 'tags' } }, 'Control codes' },
        ' | database ', H.code(W.shared or M.openPath or M.path),
        M.db and H.form { method = 'post', action = link { { 'p', 'languages' } }, style = 'display: inline',
            ' | translating from ',
            H.input { type = 'text', name = 'source', value = source, size = 6, title = 'BCP 47 tag, e.g. en' },
            ' to ', H.input { type = 'text', name = 'target', value = target, size = 6, title = 'BCP 47 tag, e.g. fr' },
            H.input { type = 'hidden', name = 'back', value = back or BASE },
            ' ', H.input { type = 'submit', value = 'Set' }, ' ', VP.languages.describe(target),
        } or false,
        -- The disc is opened on the host, so its path is set from the emulator
        -- (Translate tab or VP_DISC_JP), never from this page.
        ' | Japanese disc ', VP.jp.status() == 'ok' and H.code(VP.jp.disc.exe) or
            H.span { class = 'dim', VP.jp.status() == 'unset' and 'not opened' or VP.jp.status() },
    }
end

-- A bar of reviewed (green), draft (yellow) and untranslated (grey) lines.
local function bar(c, total)
    if total == 0 then return H.span { class = 'dim', '-' } end
    local function seg(n, color)
        if n == 0 then return false end
        return H.span { style = string.format('display: inline-block; height: 0.8em; width: %.2f%%; background: %s',
            100 * n / total, color) }
    end
    -- Its own height: a room with nothing translated has no segment to give it one.
    return H.span { style = 'display: inline-block; width: 12em; height: 0.8em; background: #444; line-height: 0',
        seg(c[2], '#6d6'), seg(c[1], '#ec4') }
end

local function pct(c, total)
    if total == 0 then return '-' end
    return string.format('%d%%', math.floor(100 * (c[1] + c[2]) / total))
end

local function searchForm(words)
    return H.form { method = 'get', action = BASE,
        H.input { type = 'hidden', name = 'p', value = 'search' },
        H.input { type = 'text', name = 'words', size = 40, value = words or '',
            placeholder = 'words of a line, original or translated' },
        ' ', H.input { type = 'submit', value = 'Search' },
    }
end

local MAX_HITS, MAX_ROOMS = 200, 6

-- Query: words, all of which a line has to hold (M.search).
local function searchPage(words)
    words = words or ''
    local db, dberr = ensureDb()
    if not db then return html('200 OK', 'Error', { H.p { class = 'red', dberr } }) end
    local hits, err = M.search(db, words)
    if not hits then return html('200 OK', 'Error', { H.p { class = 'red', err } }) end
    -- The words are looked for without the control codes, so show none.
    local function plain(text) return (M.plain(text):gsub('%s*\n%s*', ' / '):gsub('^ / ', '')) end
    local rows = {}
    for n, hit in ipairs(hits) do
        if n > MAX_HITS then break end
        local rooms = {}
        for k, place in ipairs(hit.places) do
            if k > MAX_ROOMS then
                rooms[#rooms + 1] = H.span { class = 'dim', string.format('+%d', #hit.places - MAX_ROOMS) }
                break
            end
            rooms[#rooms + 1] = H.a { href = link { { 'p', 'edit' }, { 'path', place.path }, { 'i', place.i } },
                (M.scriptName(place.path)) }
            rooms[#rooms + 1] = ' '
        end
        rows[#rows + 1] = H.tr { H.td(rooms), H.td(plain(hit.text)),
            H.td { hit.trans and plain(hit.trans) or H.span { class = 'dim', 'untranslated' } } }
    end
    return html('200 OK', 'Search', {
        H.h1 'Search',
        header(),
        searchForm(words),
        words:find('%S') and H.p(string.format('%d lines found%s.', #hits,
            #hits > MAX_HITS and string.format(', the first %d shown: add a word', MAX_HITS) or '')) or false,
        #rows > 0 and H.table { class = 'list',
            H.tr { H.th 'Script', H.th 'Original', H.th 'Translation' }, rows } or false,
    })
end

-- The recap: what is left per script, the lines every room shares, and
-- the whole disc. Query: q filters on the path and the name, todo=1 keeps those with
-- untranslated lines, draft=1 those with drafts, sort = room | left | draft |
-- done | total.
local function listPage(q, todo, draft, sort)
    local idx, err = W.index()
    if not idx then return html('200 OK', 'Error', { H.p { class = 'red', err } }) end
    local db, dberr = ensureDb()
    if not db then return html('200 OK', 'Error', { H.p { class = 'red', dberr } }) end
    local recap, rerr = M.recap(db)
    if not recap then return html('200 OK', 'Error', { H.p { class = 'red', rerr } }) end
    sort = sort or 'room'
    local function done(r) return r.total == 0 and 2 or (r[1] + r[2]) / r.total end
    local order = {
        room = function(a, b) return a.path < b.path end,
        left = function(a, b) if a[0] ~= b[0] then return a[0] > b[0] end return a.path < b.path end,
        draft = function(a, b) if a[1] ~= b[1] then return a[1] > b[1] end return a.path < b.path end,
        done = function(a, b) if done(a) ~= done(b) then return done(a) < done(b) end return a.path < b.path end,
        total = function(a, b) if a.total ~= b.total then return a.total > b.total end return a.path < b.path end,
    }
    table.sort(recap.rooms, order[sort] or order.room)
    local function here(extra)
        local params = { { 'p', 'list' } }
        if q and q ~= '' then params[#params + 1] = { 'q', q } end
        if todo then params[#params + 1] = { 'todo', '1' } end
        if draft then params[#params + 1] = { 'draft', '1' } end
        params[#params + 1] = { 'sort', sort }
        for _, kv in ipairs(extra or {}) do
            for k, p in ipairs(params) do if p[1] == kv[1] then table.remove(params, k) break end end
            params[#params + 1] = kv
        end
        return link(params)
    end
    local function th(label, key)
        return H.th { key == sort and label or H.a { href = here { { 'sort', key } }, label } }
    end
    local function rowOf(r)
        local name, about = M.scriptName(r.path)
        local keep = (not q or q == '' or (r.path .. ' ' .. name):lower():find(q:lower(), 1, true)) and
            (not todo or r[0] > 0) and (not draft or r[1] > 0)
        if keep then
            return H.tr {
                H.td { H.a { href = link { { 'p', 'edit' }, { 'path', r.path },
                    { 'i', draft and r.draft or r.todo or idx.byPath[r.path].extra.first } }, name },
                    r.paths > 1 and H.span { class = 'dim', string.format(' (+%d)', r.paths - 1) } or false },
                H.td { about and { about, ' ' } or false, H.span { class = 'dim', r.path } },
                not r.other and H.td(r.discs or ''),
                H.td(tostring(r.total)), H.td(tostring(r[0])),
                H.td { r.draft and H.a { href = link { { 'p', 'edit' }, { 'path', r.path }, { 'i', r.draft } }, tostring(r[1]) } or
                    tostring(r[1]) },
                H.td(tostring(r[2])),
                H.td { bar(r, r.total) }, H.td(pct(r, r.total)),
            }
        end
    end
    local rows, otherRows = {}, {}
    for _, r in ipairs(recap.rooms) do rows[#rows + 1] = rowOf(r) end
    local others = recap.others
    for _, r in ipairs(others.list) do otherRows[#otherRows + 1] = rowOf(r) end
    local sh = recap.shared
    local sharedRows = {}
    for _, t in ipairs(sh.list or {}) do
        local room = idx.byPath[t.path]
        sharedRows[#sharedRows + 1] = H.li {
            H.a { href = link { { 'p', 'edit' }, { 'path', t.path }, { 'i', t.i } },
                (VP.text.toEditable(room.extra.tokens[t.i], room.lookup or resolveFont(room.extra.font), room.extra.style)
                    :gsub('\n', ' / ')) },
            ' ', H.span { class = 'dim', string.format('(%s, %d rooms)', VP.tdb.statusNames[t.status], t.rows) },
        }
    end
    local T = recap.total
    -- A line on both discs is one row and counts on each.
    local discRows = {}
    for _, d in ipairs(recap.discs or {}) do
        discRows[#discRows + 1] = d.err and H.p { class = 'red', 'Disc ' .. tostring(d.disc) .. ': ' .. d.err } or
            H.p { string.format('Disc %s: %d room scripts, %d lines, %d untranslated, %d draft, %d reviewed (%s). ',
                tostring(d.disc), d.rooms, d.slots, d[0], d[1], d[2], pct(d, d.slots)), bar(d, d.slots) }
    end
    return html('200 OK', 'VP translation', {
        H.h1 'Valkyrie Profile translation',
        header(),
        H.p { string.format('Rooms, all discs: %d lines to translate, %d untranslated, %d draft, %d reviewed (%s). ',
            T.slots, T[0], T[1], T[2], pct(T, T.slots)), bar(T, T.slots) },
        discRows,
        H.p { string.format('Outside the rooms: %d different lines, %d untranslated, %d draft, %d reviewed (%s). ',
            others.texts, others[0], others[1], others[2], pct(others, others.texts)), bar(others, others.texts) },
        H.p { string.format('Shared lines (in every room, counted once): %d, %d untranslated, %d draft, %d reviewed. ',
            sh.texts, sh[0], sh[1], sh[2]), bar(sh, sh.texts) },
        H.ul(sharedRows),
        searchForm(),
        H.form { method = 'get', action = BASE,
            H.input { type = 'hidden', name = 'p', value = 'list' },
            H.input { type = 'hidden', name = 'sort', value = sort },
            H.input { type = 'text', name = 'q', value = q or '', placeholder = 'room number or name, e.g. 3613', size = 28 }, ' ',
            H.label { H.input { type = 'checkbox', name = 'todo', value = '1', checked = todo and true or nil },
                ' only scripts with untranslated lines' }, ' ',
            H.label { H.input { type = 'checkbox', name = 'draft', value = '1', checked = draft and true or nil },
                ' only scripts with drafts' },
            ' ', H.input { type = 'submit', value = 'Filter' },
        },
        #otherRows > 0 and {
            H.h3 'Outside the rooms',
            H.p { class = 'dim', 'The menus repeat many of the same names: a translation saved on one also fills the others.' },
            H.table { class = 'list',
                H.tr { H.th 'Script', H.th 'What is in it', H.th 'Lines', H.th 'Untranslated', H.th 'Draft', H.th 'Reviewed',
                    H.th 'Progress', H.th '' },
                otherRows },
        } or false,
        H.h3 'Rooms',
        H.p(string.format('%d of %d room scripts (%d paths; rooms sharing a script are one row)', #rows, #recap.rooms, #idx.list)),
        H.table { class = 'list',
            H.tr { th('Room', 'room'), H.th 'Script', H.th 'Discs', th('Lines', 'total'), th('Untranslated', 'left'), th('Draft', 'draft'),
                H.th 'Reviewed', th('Progress', 'done'), H.th '' },
            rows },
    })
end

-- Each page drawn in the game font (VP.glyphs.pagePng, the layout the ImGui
-- preview draws), at twice the game's resolution, with its text as alt text.
local function pagesBlock(window, pages, font)
    local out = {}
    for p, lines in ipairs(pages) do
        if #pages > 1 then out[#out + 1] = H.div(string.format('page %d/%d', p, #pages)) end
        local png = VP.glyphs.pagePng(window, lines, font)
        local text = table.concat(lines, '\n')
        out[#out + 1] = H.img { class = 'gamepage', width = 640, height = 480, alt = text, title = text,
            src = 'data:image/png;base64,' .. base64.encode(png) }
    end
    return out
end

local function screenBlock()
    -- A shared server has no game running for one translator to watch.
    if W.shared then return false end
    local armed = VP.preview.armed()
    return H.div { class = 'screen',
        H.h3 'Game screen',
        H.img { id = 'screen', src = '/api/v1/screen/still', alt = 'game screen' },
        H.form { method = 'post', action = link { { 'p', 'preview' } },
            H.input { type = 'hidden', name = 'back', value = '' , id = 'back' },
            H.input { type = 'hidden', name = 'on', value = armed and '0' or '1' },
            H.input { type = 'submit', value = armed and 'Stop showing translations in game' or
                'Show translations in game' },
            ' ', armed and 'Applies when the game next loads a room. Needs the debugger enabled.' or 'Off.',
        },
        #VP.preview.log > 0 and H.p('Last: ' .. VP.preview.log[#VP.preview.log]) or false,
        H.label { H.input { type = 'checkbox', id = 'live', checked = true }, ' refresh every second' },
        H.script(H.raw [[
document.getElementById('back').value = location.pathname + location.search;
setInterval(function() {
  if (document.getElementById('live').checked)
    document.getElementById('screen').src = '/api/v1/screen/still?t=' + Date.now();
}, 1000);
]]),
    }
end

-- The edit page. `e` is the edit state to show (the database's, or the one
-- just posted when a save failed), `conflict` their row on a stale save.
local function editPage(path, i, e, message, conflict)
    local idx, err = W.index()
    if not idx then return html('200 OK', 'Error', { H.p { class = 'red', err } }) end
    local room = idx.byPath[path]
    if not room then return html('404 Not Found', 'Not found', { H.p { class = 'red', 'No script ' .. tostring(path) } }) end
    local db, dberr = ensureDb()
    if not db then return html('200 OK', 'Error', { H.p { class = 'red', dberr } }) end
    local ptrs, perr = VP.vfs.ptrs(room)
    if not ptrs then return html('200 OK', 'Error', { H.p { class = 'red', tostring(perr) } }) end
    local extra = room.extra
    room.lookup = room.lookup or resolveFont(extra.font)
    local lookup = room.lookup
    i = math.max(extra.first, math.min(#ptrs, i or extra.first))
    e = e or M.loadEdit(extra, i, lookup)

    local c = M.counts(extra, #ptrs)
    local nx = M.nextWithStatus(extra, #ptrs, i, VP.tdb.status.untranslated)
    local nd = M.nextWithStatus(extra, #ptrs, i, VP.tdb.status.draft)
    local function at(n) return link { { 'p', 'edit' }, { 'path', path }, { 'i', n } } end
    local nav = H.p {
        string.format('Script %s: %d strings, %d untranslated, %d draft, %d reviewed. ', extra.key,
            #ptrs - extra.first + 1, c[0], c[1], c[2]),
        i > extra.first and H.a { href = at(i - 1), '< previous' } or '< previous', ' | ',
        string.format('pointer %d of %d', i, #ptrs), ' | ',
        i < #ptrs and H.a { href = at(i + 1), 'next >' } or 'next >', ' | ',
        nx and H.a { href = at(nx), 'next untranslated' } or 'every string is translated', ' | ',
        nd and nd ~= i and H.a { href = at(nd), 'next draft' } or
            nd and 'no other draft here' or 'no draft here', ' | ',
        H.a { href = link { { 'p', 'list' }, { 'draft', '1' } }, 'scripts with drafts' },
    }

    local tokens, perr2, ppos = M.parse(extra, e)
    local fit = {}
    local trPages, trWindow = {}, nil
    if tokens then
        local window, pages, problems, notes = M.translationPreview(extra, i, e, tokens, lookup)
        trPages, trWindow = pages, window
        if #problems == 0 and #notes == 0 then fit[1] = H.p { class = 'green', 'Fits the box.' } end
        local lb = M.lineBox(extra, i)
        if lb.cuts then
            fit[#fit + 1] = H.p { class = 'dim', string.format('The box here grows with the text, up to %d pixels wide and %d lines. ' ..
                'It does not wrap: break the lines yourself.', lb.width, math.floor((lb.height + 2) / 14)) }
        end
        for _, p in ipairs(problems) do fit[#fit + 1] = H.p { class = 'red', p } end
        for _, n in ipairs(notes) do fit[#fit + 1] = H.p { class = 'yellow', n } end
    else
        fit[1] = H.p { class = 'red', string.format('At byte %d: %s', ppos, perr2) }
    end
    local origWindow, origPages = M.originalPreview(ptrs[i], extra, i, lookup)
    local jps, jerr = VP.jp.string(extra, i)
    local jpBlock
    if jps then
        jpBlock = H.div {
            H.h3 { 'Japanese original ', H.span { class = 'dim', string.format('(JP pointer %d, %s)', jps.ptr,
                jps.how == 'same' and 'same index' or 'paired by the room logic') } },
            H.textarea { rows = 4, readonly = true, lang = 'ja', spellcheck = 'false', jps.text },
        }
    else
        jpBlock = H.div { H.h3 'Japanese original', H.p { class = 'dim', jerr } }
    end

    local statuses = {}
    for s = 0, 2 do
        statuses[#statuses + 1] = H.label {
            H.input { type = 'radio', name = 'status', value = s, checked = e.status == s }, ' ',
            VP.tdb.statusNames[s], ' ',
        }
    end
    -- A size the game sets itself is blank, not 0.
    local ob = M.originalBox(extra.textboxes[i])
    local known = { boxX = ob.x, boxY = ob.y, boxW = ob.width, boxH = ob.height }
    local function boxField(label, name)
        local value = (e.override or known[name]) and e[name] or ''
        return H.label { ' ', label, ' ', H.input { type = 'number', name = name, value = value, min = 0, size = 5,
            placeholder = '?' } }
    end

    local target, source = M.languages()
    local conflictBlock = false
    if conflict then
        conflictBlock = H.div { class = 'red',
            H.h3 'Save conflict',
            H.p(string.format('%s saved version %d of this string while you were editing version %d.',
                conflict.author or 'Someone', conflict.version, e.base)),
            conflict.deletedAt and H.p 'Their version deletes the translation.' or false,
            H.p('Theirs (' .. (VP.tdb.statusNames[conflict.status] or '?') .. '):'),
            richPair(H.textarea { rows = 4, readonly = true,
                conflict.tokens and VP.text.toEditable(conflict.tokens, lookup, extra.style) or '' }, target, true),
            H.p 'Yours is in the editor below. Save again to keep yours over theirs, or',
            H.a { href = at(i), 'take theirs' }, '.',
        }
    end

    -- The other lines with this same original text, and the box that copies
    -- a save to them.
    local occ = M.editOccurrences(extra, i, e)
    local occBlock = false
    if occ and occ.total > 0 then
        local differ = {}
        for k, o in ipairs(occ.differ) do
            if k > 20 then
                differ[#differ + 1] = string.format(' and %d more', #occ.differ - 20)
                break
            end
            differ[#differ + 1] = ' '
            differ[#differ + 1] = H.a { href = link { { 'p', 'edit' }, { 'path', o.path }, { 'i', o.i } },
                M.scriptName(o.path) .. ' #' .. o.i }
        end
        occBlock = H.div {
            H.p { class = #occ.differ > 0 and 'yellow' or 'dim', M.occurrenceLine(occ) },
            #occ.differ > 0 and H.p { 'Different translation in:', differ } or false,
            H.label { H.input { type = 'checkbox', name = 'propagate', value = '1', checked = e.propagate ~= false },
                string.format(' Also save on the %d untranslated line%s and those holding this line\'s current translation',
                    #occ.untranslated, #occ.untranslated == 1 and '' or 's') },
            H.input { type = 'hidden', name = 'occ', value = '1' },
        }
    end

    local hist = {}
    for _, line in ipairs(M.history(extra, i, lookup)) do hist[#hist + 1] = H.div(line) end

    local name, about = M.scriptName(path)
    return html('200 OK', name .. ' #' .. i, {
        H.h1 { about and name or path, ' #', i },
        about and H.p { about, ' ', H.span { class = 'dim', path } } or false,
        VP.text.toEditable(extra.tokens[i], lookup, extra.style):find('空欄') and H.p { class = 'yellow',
            'An unused line of the Japanese original ("empty"): it needs no translation.' } or false,
        header(at(i)),
        nav,
        conflictBlock,
        H.div { class = 'cols',
            H.div {
                H.h3 'Original',
                richPair(H.textarea { rows = 4, readonly = true, VP.text.toEditable(extra.tokens[i], lookup, extra.style) },
                    source, true),
                jpBlock,
                H.form { method = 'post', action = link { { 'p', 'save' } },
                    H.input { type = 'hidden', name = 'path', value = path },
                    H.input { type = 'hidden', name = 'i', value = i },
                    -- The version this edit started from; a conflict raises it to theirs.
                    H.input { type = 'hidden', name = 'base', value = conflict and conflict.version or e.base },
                    H.h3 'Translation',
                    H.p {
                        H.label { H.input { type = 'checkbox', id = 'rich-toggle' }, ' control codes as chips' },
                        ' (as plain text they are {tags}, and {{ and }} are braces) ',
                        H.span { id = 'rich-message', class = 'red' },
                    },
                    richPair(H.textarea { name = 'text', rows = 6, e.text }, target, false),
                    e.sourceChanged and H.p { class = 'red', 'The original text changed since this translation was saved.' }
                        or false,
                    -- A script outside the rooms has no box of its own to change.
                    not extra.simple and H.p {
                        H.label { H.input { type = 'checkbox', name = 'override', value = '1', checked = e.override },
                            ' Override box' },
                        boxField('x', 'boxX'), boxField('y', 'boxY'), boxField('width', 'boxW'),
                        boxField('height', 'boxH'),
                    } or false,
                    H.p(statuses),
                    occBlock,
                    H.p {
                        H.label { 'translator ', H.input { type = 'text', name = 'author', size = 12,
                            value = W.shared and M.author or e.author or M.author, readonly = W.shared and true or nil } }, ' ',
                        H.input { type = 'text', name = 'note', value = e.note, placeholder = 'note', size = 40 }, ' ',
                        H.input { type = 'submit', value = 'Save' },
                        string.format(' (editing version %d)', e.base),
                    },
                },
                message and H.p { class = message.class, message.text } or false,
                fit,
                W.scene and W.scene(path, i) or false,
                H.div { class = 'pages',
                    H.div { H.h3 'Original page', pagesBlock(origWindow, origPages) },
                    jps and H.div { H.h3 'Japanese page', pagesBlock(jps.window, jps.pages, 'JP') } or false,
                    H.div { H.h3 'Translated page', pagesBlock(trWindow, trPages, M.charset()) },
                },
                H.h3 'History',
                H.div { class = 'hist', hist },
            },
            H.div { screenBlock() },
        },
        web.richScriptTag(),
    })
end

local function save(form)
    local path, i = form.path, tonumber(form.i)
    local idx = W.index()
    local room = idx and idx.byPath[path or '']
    if not room or not i then return html('400 Bad Request', 'Bad request', { H.p 'Missing path or pointer.' }) end
    local db, dberr = ensureDb()
    if not db then return html('200 OK', 'Error', { H.p { class = 'red', dberr } }) end
    VP.vfs.ptrs(room)
    local extra = room.extra
    room.lookup = room.lookup or resolveFont(extra.font)
    local e = M.loadEdit(extra, i, room.lookup)
    e.text = (form.text or ''):gsub('\r\n', '\n')
    e.status = tonumber(form.status) or e.status
    e.note = form.note or ''
    if form.author and form.author ~= '' then e.author = form.author end
    -- The page offers no box outside the rooms: a stored one stays as it is.
    if not extra.simple then e.override = form.override == '1' end
    -- The box is only on the page when the line has other occurrences.
    if form.occ == '1' then e.propagate = form.propagate == '1' end
    for _, k in ipairs({ 'boxX', 'boxY', 'boxW', 'boxH' }) do e[k] = math.max(0, tonumber(form[k]) or e[k]) end
    local expected = tonumber(form.base) or 0
    e.base = expected
    if e.override and (e.boxW == 0 or e.boxH == 0) then
        return editPage(path, i, e, { class = 'red', text = 'Not saved: an overridden box needs a width and a height.' })
    end
    local tokens, perr = M.parse(extra, e)
    if not tokens then return editPage(path, i, e, { class = 'red', text = 'Not saved: ' .. perr }) end
    local result, r = M.save(extra, i, e, tokens, expected, room.lookup)
    if result == 'saved' then
        local n = e.propagated
        return redirect(link { { 'p', 'edit' }, { 'path', path }, { 'i', i }, { 'saved', r.version },
            n and { 'filled', n.written } or nil, n and { 'skipped', n.changed } or nil,
            n and { 'refused', n.refused } or nil })
    elseif result == 'conflict' then
        return editPage(path, i, e, nil, r)
    end
    return editPage(path, i, e, { class = 'red', text = tostring(r) })
end

function W.handle(request)
    local q = parseForm(request.urlData.query)
    local p = q.p or 'list'
    local form = request.method == 'POST' and parseForm(request.body) or {}
    if p == 'search' then return searchPage(q.words) end
    if p == 'list' then return listPage(q.q, q.todo == '1', q.draft == '1', q.sort) end
    if p == 'edit' then
        local msg = q.saved and { class = 'green', text = 'Saved as version ' .. q.saved } or nil
        if msg and q.filled then
            msg.text = msg.text .. '. ' .. M.propagatedLine({ propagated = { written = tonumber(q.filled) or 0,
                changed = tonumber(q.skipped) or 0, refused = tonumber(q.refused) or 0 } })
        end
        return editPage(q.path, tonumber(q.i), nil, msg)
    end
    if p == 'save' and request.method == 'POST' then return save(form) end
    if p == 'languages' and request.method == 'POST' then
        local db, dberr = ensureDb()
        if not db then return html('200 OK', 'Error', { H.p { class = 'red', dberr } }) end
        local ok, err = M.setLanguages(form.target or '', form.source or '')
        if not ok then return html('400 Bad Request', 'Bad language', { H.p { class = 'red', err } }) end
        local back = form.back or ''
        if not back:match('^/') then back = BASE end
        return redirect(back)
    end
    if p == 'preview' and request.method == 'POST' then
        if W.shared then return html('403 Forbidden', 'Not here', { H.p 'No game runs on the shared server.' }) end
        local db, dberr = ensureDb()
        if form.on == '1' and db then VP.preview.arm(db) elseif form.on == '0' then VP.preview.disarm() end
        local back = form.back or ''
        if not back:match('^/') then back = BASE end
        return redirect(back)
    end
    local route = W.routes[p]
    if route then return route(request, q, form) end
    return html('404 Not Found', 'Not found', { H.p('Unknown page ' .. p) })
end

-- Other pages (translate-web-glyphs.lua) register here: routes[p](request,
-- query, form), with the helpers they share.
W.routes = W.routes or {}
W.util = { html = html, link = link, redirect = redirect, header = header, ensureDb = ensureDb, BASE = BASE }

PCSX.WebServer = PCSX.WebServer or {}
PCSX.WebServer.Handlers = PCSX.WebServer.Handlers or {}
PCSX.WebServer.Handlers['vp'] = function(request)
    local ok, r = pcall(W.handle, request)
    if ok then return r end
    return html('500 Internal Server Error', 'Error', { H.pre { class = 'red', tostring(r) } })
end
