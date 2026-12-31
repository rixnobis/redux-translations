-- The model behind the Translate views (translate.lua for ImGui, the web view
-- for a browser): common/tmodel.lua with Valkyrie Profile's text format,
-- textboxes and glyphs, plus the page previews. Nothing here draws.
--
-- A script here is a script viewer's `extra` (VP.vfs.ptrs): key, first,
-- tokens, raw, textboxes and style. Edit texts are VP.text.toEditable, in the
-- script's own style: a control code can take other arguments in the other one.
--
-- The database file is VP_TDB from the environment, or vp-fr.tdb in the current
-- directory, unless VP_TDB_URL names a remote one or the Database field holds
-- a URL (M.connectionFile remembers the last one opened).

VP.tmodel = VP.tmodel or {}
local M = VP.tmodel
-- In the browser build the current directory is memory only and gone on reload, so
-- the file goes in Redux's settings directory there, which the browser keeps.
local browserBuild = os.getenv('HOME') == '/home/web_user'
M.path = M.path or os.getenv('VP_TDB') or (browserBuild and '/home/web_user/.config/pcsx-redux/vp-fr.tdb' or 'vp-fr.tdb')
M.author = M.author or os.getenv('VP_AUTHOR') or os.getenv('USER') or ''

-- VP_TDB_URL (with VP_TDB_TOKEN) opens the shared database served by another
-- Redux (common/remote.lua) instead of the file. Its calls wait on the network
-- by yielding, so they only work from a coroutine (common/remote-http.lua).
if os.getenv('VP_TDB_URL') then
    M.path, M.token = os.getenv('VP_TDB_URL'), os.getenv('VP_TDB_TOKEN') or ''
end

-- Redux's settings directory on Linux and in the browser (where it is kept in
-- the browser's storage), so the last server opened is remembered, and its rows
-- and unsent edits are kept there for working offline.
M.connectionFile = M.connectionFile or ((os.getenv('HOME') or '.') .. '/.config/pcsx-redux/vp-tdb-server.txt')
M.cacheFile = M.cacheFile or ((os.getenv('HOME') or '.') .. '/.config/pcsx-redux/vp-tdb-cache')

-- A 16x16 box at 16,16 is the placeholder rooms pass for messages the field
-- executable opens with its own geometry (room.lua, nativeWindows).
function M.placeholderBox(tb) return tb and tb.x == 16 and tb.y == 16 and tb.width == 16 and tb.height == 16 end

-- The <window .../> line glyphs.windowGeometry reads, for a textbox as
-- extractTextboxes found it, with the row's overrides applied.
function M.windowHead(tb, row)
    if not tb then return nil end
    local over = row and (row.boxX or row.boxY or row.boxW or row.boxH)
    if not over then
        if M.placeholderBox(tb) then return nil end
        if tb.typ == 'fixed' then return '<window type="fixed"/>' end
        if tb.typ == 'auto' then return '<window type="auto"/>' end
    end
    local x, y = row and row.boxX or tb.x, row and row.boxY or tb.y
    local w, h = row and row.boxW or tb.width, row and row.boxH or tb.height
    if tb.typ == 'fixed' then x, y, w, h = row.boxX or 64, row.boxY or 32, row.boxW or 192, row.boxH or 14 end
    return string.format('<window x="%s" y="%s" width="%s" height="%s"%s/>', tostring(x), tostring(y), tostring(w),
        tostring(h), tb.placement and ' placement="helper"' or '')
end

-- The original box, as the fit check sees it: numbers where they are known.
-- A 16x16 box at 16,16 is the placeholder rooms pass for messages the field
-- executable opens with its own geometry (room.lua, nativeWindows); the real
-- size is unknown unless extraction already replaced it. On USA disc 1 it is
-- 1120 of the 1164 retail strings wider than their recorded box.
function M.originalBox(tb)
    if not tb then return {} end
    if tb.typ == 'fixed' then return { x = 64, y = 32, width = 192, height = 14 } end
    if M.placeholderBox(tb) then return {} end
    return { x = tonumber(tb.x), y = tonumber(tb.y), width = tonumber(tb.width), height = tonumber(tb.height) }
end

-- Boxes of the scripts outside the rooms that are known, by script key. World
-- map: the dialogue opener (executable 4796, 0x8003d638) fits the box to the
-- text, up to 256 pixels and three lines. A longer line is cut at the edge, a
-- fourth line scrolls (both seen in game).
local dialogueBox = { x = 32, y = 24, width = 256, height = 42, cuts = true }
local simpleBoxes = {
    ['5abe593c1ba3a8f4'] = function(tag) return tag >= 300 and dialogueBox or nil end,
}

-- The original box of string i, as the fit check sees it (M.originalBox).
function M.lineBox(extra, i)
    local known = extra.simple and simpleBoxes[extra.key]
    return known and known(extra.tags[i]) or M.originalBox(extra.textboxes[i])
end

require('tmodel').install(M, {
    open = function(path) return VP.tdb.open(path) end,
    -- An armed in-game preview follows the database the editor uses.
    onOpen = function(db) if VP.preview and VP.preview.armed() then VP.preview.db = db end end,
    key = function(extra) return extra.key end,
    first = function(extra) return extra.first end,
    source = function(extra, i) return extra.tokens[i] end,
    hash = function(extra, i) return VP.text.fnv1a64(extra.raw[i]) end,
    editable = function(tokens, lookup, extra) return VP.text.toEditable(tokens, lookup, extra and extra.style) end,
    parse = function(extra, text, charset) return VP.text.fromEditable(text, extra.style, charset) end,
    originalBox = function(extra, i) return M.lineBox(extra, i) end,
    saveContext = function(extra, i, lookup) 
        return { box = M.lineBox(extra, i), lookup = lookup, style = extra.style }
    end,
    defaultCharset = function() return VP.constants.font end,
    occurrences = function(extra, i) return M.occurrencesOf(extra, i) end,
    accepts = function(target, tokens, extra) return target.style == extra.style or not M.styled(tokens, target.style, extra.style) end,
    glyph = setmetatable({}, { __index = function(_, k)
        local F = VP.fontedit
        if k == 'height' then return F.HEIGHT end
        if k == 'blank' then return function() return F.blank() end end
        return F[k]
    end }),
})

-- No database named in the environment: reconnect to the last server opened.
if not os.getenv('VP_TDB') and not os.getenv('VP_TDB_URL') then M.loadConnection() end

-- The original page as the game leaves it: window, pages.
function M.originalPreview(ptrText, extra, i, lookup)
    local tb = extra.textboxes[i]
    local ob = M.lineBox(extra, i)
    local pages = VP.glyphs.pagesFromTokens(extra.tokens[i], lookup, extra.style)
    local window = ob.cuts and ob or not M.placeholderBox(tb) and VP.glyphs.parse(ptrText) or nil
    return window, VP.glyphs.scrollPages((VP.glyphs.wrapPages(pages, not ob.cuts and ob.width or nil)), ob.height)
end

-- The translation in its (possibly overridden) box: window, pages (wrapped,
-- and a page taller than the box scrolled to its last lines), problems, notes.
function M.translationPreview(extra, i, e, tokens, lookup)
    local tb = extra.textboxes[i]
    local row = e.override and { boxX = e.boxX, boxY = e.boxY, boxW = e.boxW, boxH = e.boxH } or nil
    local head = M.windowHead(tb, row)
    local window = head and VP.glyphs.windowGeometry(head) or nil
    local box = VP.tdb.effectiveBox(row or {}, M.lineBox(extra, i))
    if box.cuts then window = box end
    local problems, notes, wrapped = VP.tdb.fitProblems(tokens, box, lookup, M.charset(), extra.style)
    local unknown = not box.width and not box.height and 'size' or not box.width and 'width' or
        not box.height and 'height'
    if unknown then
        notes[#notes + 1] = string.format('The game sets the %s of this box itself and it is not known here, so it is not checked.',
            unknown)
    end
    return window, VP.glyphs.scrollPages(wrapped, box.height), problems, notes
end

-- The scripts outside the rooms, in the order they are listed: { name, what is
-- in it }. Keyed by index, plus the entry's tag where a file holds two.
local otherOrder = { 4797, 4807, 6, 2175, 2176, 2177, 2178, 2179, 2180, 2181, 2182, 2183, 2184, 2185, 4734,
    1500, 1501, 1806, 1988, 2294 }
local otherNames = {
    [4797] = { 'World map', 'place names and descriptions, start of the Sacred Phase, Freya and Valkyrie over Midgard' },
    [4807] = { 'Sacred Phase', "Freya's report, the heroes' deeds and scenes in Asgard" },
    [6] = { 'Title menu', 'new game, difficulty, sound mode, memory card, options' },
    [2175] = { 'Main menu', 'menu entries and party names' },
    [2176] = { 'Skills menu', 'with the names and descriptions of skills and items' },
    [2177] = { 'Transfer menu', 'with the names and descriptions of items' },
    [2178] = { 'Abilities menu', 'attacks and magic, with their names and descriptions' },
    [2179] = { 'Use Item menu', 'with the names and descriptions of items' },
    [2180] = { 'Divine Item menu', 'with the names and descriptions of items' },
    [2181] = { 'Status menu', 'with the names of items, attacks and traits' },
    [2182] = { 'Party menu', 'and combination practice, with the names of items and attacks' },
    [2183] = { 'Equipment menu', 'with the names and descriptions of items' },
    [2184] = { 'Configure menu', 'sound, text speed, buttons' },
    [2185] = { 'Data menu', 'save, load, memory card' },
    [4734] = { 'Dungeon map', 'its controls and the dungeon names' },
    ['1500-00300900'] = { 'Battle menu', 'commands, skills, attacks and magic' },
    ['1500-00300910'] = { 'Battle names', 'characters and enemies' },
    [1806] = { 'Battle items', 'names and descriptions of items and magic' },
    [1988] = { 'Battle advice', "explanations and Valkyrie's lines before some fights" },
    [2294] = { 'Debug menu', 'test flags and the list of maps' },
}
otherNames['1501-00300900'], otherNames['1501-00300910'] = otherNames['1500-00300900'], otherNames['1500-00300910']
local otherRank = {}
for k, i in ipairs(otherOrder) do otherRank[i] = k end

-- What a translator sees for a script's path: a room's number, or the name of
-- a script outside the rooms and what is in it.
function M.scriptName(path)
    local room = path:match('/(%d+)%.arm/')
    if room then return room end
    local index = tonumber(path:match('/(%d+)%.%a+$') or path:match('/(%d+)%.%a+/'))
    local n = index and (otherNames[index] or otherNames[index .. '-' .. (path:match('%-(%x+)$') or '')])
    if n then return n[1], n[2] end
    return path
end

-- The scripts of a disc image: list of the room scripts' paths, path -> script
-- viewer, list of the other scripts' paths.
local function walkScripts(iso)
    local list, byPath, others = {}, {}, {}
    local function walk(node, path)
        local children = VP.vfs.expand(node)
        for _, v in ipairs(node.viewers or {}) do
            if v.name == 'Room script' then
                list[#list + 1] = path
                byPath[path] = v
            elseif v.name == 'Script' then
                others[#others + 1] = path
                byPath[path] = v
            end
        end
        for _, c in ipairs(children) do walk(c, path .. '/' .. c.name) end
    end
    local function walkDir(dir, path)
        for _, c in ipairs(VP.vfs.expand(dir)) do
            if c.isDir then walkDir(c, path .. '/' .. c.name) else walk(c, path .. '/' .. c.name) end
        end
    end
    walkDir(VP.vfs.expand(VP.vfs.root(iso))[2], '')
    local function rank(path) return otherRank[tonumber(path:match('/(%d+)%.'))] or math.huge end
    table.sort(others, function(a, b)
        local p, q = rank(a), rank(b)
        if p ~= q then return p < q end
        return a < b
    end)
    return list, byPath, others
end

-- The scripts of the loaded disc: { list = the room scripts' paths, others =
-- the other scripts' paths, byPath = path -> script viewer }, or nil and a
-- message. Built on first use.
function M.scripts()
    if M.rooms then return M.rooms end
    local iso = PCSX.getCurrentIso()
    if not VP.vfs.identify(iso) then return nil, 'The loaded disc is not Valkyrie Profile.' end
    local list, byPath, others = walkScripts(iso)
    M.rooms, M.sources = { list = list, others = others, byPath = byPath }, nil
    return M.rooms
end

-- Which room scripts each US disc carries: a list of { disc = n, keys = set of
-- script keys, err }, the loaded disc first, then the disc image VP_DISC_US2
-- names (the other US disc). A room script on both discs has one key and so
-- one set of rows. Built on first use; the other disc is only read, never
-- edited from.
function M.discs()
    if M.discList then return M.discList end
    local rooms, err = M.scripts()
    if not rooms then return nil, err end
    local function keysOf(list, byPath)
        local keys = {}
        for _, path in ipairs(list) do
            local room = byPath[path]
            if VP.vfs.ptrs(room) and room.extra.key then keys[room.extra.key] = true end
        end
        return keys
    end
    local here = VP.vfs.identify(PCSX.getCurrentIso())
    local out = { { disc = here.disc, keys = keysOf(rooms.list, rooms.byPath) } }
    local other = os.getenv('VP_DISC_US2')
    if other and other ~= '' then
        local entry = { disc = '?' }
        local iso = PCSX.openIso(other)
        local id = VP.vfs.identify(iso)
        if not id or id.region ~= 'US' then
            entry.err = 'VP_DISC_US2 is not a US Valkyrie Profile disc'
        else
            entry.disc = id.disc
            -- Expanding a disc's index rewrites the globals the loaded disc's
            -- tree reads its own index from (as in jp.lua); put them back.
            local savedEntries, savedIsos = VP.globals.index.entries, VP.globals.isos
            local ok, r = pcall(function()
                local list, byPath = walkScripts(iso)
                return keysOf(list, byPath)
            end)
            VP.globals.index.entries, VP.globals.isos = savedEntries, savedIsos
            if ok then entry.keys = r else entry.err = tostring(r) end
        end
        out[#out + 1] = entry
    end
    table.sort(out, function(a, b) return tostring(a.disc) < tostring(b.disc) end)
    M.discList = out
    return out
end

-- Whether tokens hold a control code that belongs to one style only: all but
-- line breaks, new pages and pauses. In a menu, there is only a colour where
-- the others have a new page. The styles are those it is between.
function M.styled(tokens, ...)
    local menu = false
    for _, style in ipairs({ ... }) do menu = menu or style == 'menu' end
    for _, t in ipairs(tokens) do if t.c and (t.c > 2 or menu and t.c > 0) then return true end end
    return false
end

-- What two strings share when a translation of one fits the other: the original
-- text, and the style too when it holds a code of that style only.
local function sourceId(tokens, text, style)
    return style ~= 'primary' and M.styled(tokens, style) and style .. '\0' .. text or text
end

-- Original text (sourceId) -> the script strings that hold it, one entry per
-- database row ({ script = extra, i, lookup, path }), with `text` the editable
-- form. Built on first use by reading every script of the disc.
function M.sourceIndex()
    local rooms, err = M.scripts()
    if not rooms then return nil, err end
    if M.sources then return M.sources end
    local byText, seen = {}, {}
    local paths = {}
    for _, path in ipairs(rooms.others) do paths[#paths + 1] = path end
    for _, path in ipairs(rooms.list) do paths[#paths + 1] = path end
    for _, path in ipairs(paths) do
        local room = rooms.byPath[path]
        local ptrs = VP.vfs.ptrs(room)
        if ptrs then
            local extra = room.extra
            room.lookup = room.lookup or resolveFont(extra.font)
            for i = extra.first, #ptrs do
                local id = extra.key .. '\0' .. i
                if not seen[id] then
                    seen[id] = true
                    local text = VP.text.toEditable(extra.tokens[i], room.lookup, extra.style)
                    local t = sourceId(extra.tokens[i], text, extra.style)
                    local l = byText[t]
                    if not l then
                        l = { text = text }
                        byText[t] = l
                    end
                    l[#l + 1] = { script = extra, i = i, lookup = room.lookup, path = path }
                end
            end
        end
    end
    M.sources = byText
    return byText
end

-- The strings of the disc with the same original text as string i of extra
-- (itself included), or nil when the disc cannot be indexed. Grouped on the
-- exact text: control codes and speaker tags count, glyph encodings do not.
function M.occurrencesOf(extra, i)
    local idx = M.sourceIndex()
    if not idx then return nil end
    local text = VP.text.toEditable(extra.tokens[i], resolveFont(extra.font), extra.style)
    return idx[sourceId(extra.tokens[i], text, extra.style)]
end

-- Text as the word search compares it: control codes dropped, line breaks as
-- spaces, no case, no accents, and the game's wide punctuation as ASCII.
local folded = { ['\194\160'] = ' ', ['\227\128\128'] = ' ', ['’'] = "'", ['‘'] = "'", ['“'] = '"', ['”'] = '"', ['…'] = '...', ['œ'] = 'oe',
    ['Œ'] = 'oe', ['æ'] = 'ae', ['Æ'] = 'ae' }
for plain, letters in pairs { a = 'àáâãäåÀÁÂÃÄÅ', c = 'çÇ', e = 'éèêëÉÈÊË', i = 'ìíîïÌÍÎÏ', n = 'ñÑ', o = 'òóôõöÒÓÔÕÖ',
    u = 'ùúûüÙÚÛÜ', y = 'ýÿÝŸ' } do
    for ch in letters:gmatch('[\194-\244][\128-\191]+') do folded[ch] = plain end
end
for c = 0x21, 0x7e do
    local low = c - 0x20
    folded[string.char(0xef, low < 0x40 and 0xbc or 0xbd, 0x80 + low % 0x40)] = string.char(c)
end

-- The editable form without its control codes, {{ and }} as the braces they are.
function M.plain(text)
    return (text:gsub('{{', '\1'):gsub('}}', '\2'):gsub('{[^{}]*}', ''):gsub('\1', '{'):gsub('\2', '}'))
end

function M.fold(text)
    text = M.plain(text):gsub('[\194-\244][\128-\191]+', folded)
    return (text:lower():gsub('%s+', ' '))
end

-- The lines whose original or translation holds every word of `words` (or a
-- longer word starting with it), in path order: { text, trans (nil when
-- untranslated), places = { { path, i } } }. A line repeated in several rooms is
-- listed once per translation it has, so rooms that differ can be told apart.
function M.search(db, words)
    local idx, err = M.sourceIndex()
    if not idx then return nil, err end
    local wanted = {}
    for w in M.fold(words):gmatch('%S+') do
        wanted[#wanted + 1] = (w:match('^%w') and '%f[%w]' or '') .. w:gsub('%p', '%%%0')
    end
    if #wanted == 0 then return {} end
    local function holds(text)
        text = M.fold(text)
        for _, w in ipairs(wanted) do if not text:find(w) then return false end end
        return true
    end
    local rows = {}
    for row in db:query {} do
        if row.status ~= VP.tdb.status.untranslated then rows[row.key .. '\0' .. row.idx] = row end
    end
    local out = {}
    for _, list in pairs(idx) do
        local text = list.text
        local inSource = holds(text)
        -- Rooms can translate one original differently: a hit per translation.
        local hits = {}
        for _, o in ipairs(list) do
            local row = rows[o.script.key .. '\0' .. o.i]
            local trans = row and VP.text.toEditable(row.tokens, o.lookup, o.script.style) or nil
            local hit = hits[trans or false]
            if hit == nil then
                hit = (inSource or trans and holds(trans)) and { text = text, trans = trans, places = {} } or false
                hits[trans or false] = hit
                if hit then out[#out + 1] = hit end
            end
            if hit then hit.places[#hit.places + 1] = { path = o.path, i = o.i } end
        end
    end
    table.sort(out, function(a, b)
        local p, q = a.places[1], b.places[1]
        if p.path ~= q.path then return p.path < q.path end
        if p.i ~= q.i then return p.i < q.i end
        return a.text < b.text
    end)
    return out
end

-- What is left to translate, per script, from the database as it is now
-- (rows written by translate-once count under the status they were saved
-- with). An original text found in more than half of the room scripts (the
-- item, artifact and exit messages every room carries) is counted once, in
-- `shared`, instead of in every room. A text's shared status is the lowest
-- of its rows. Returns { rooms = { { key, path, paths, total, [0..2] counts,
-- todo = first untranslated index, draft = first draft index } }, shared = { texts, [0..2], list = {
-- { path, i, status, rows } } } (a shared text's first row),
-- total = { slots = rows counted, [0..2] } }, or nil and a message. rooms,
-- shared and total are the rooms only; the other scripts are in others.list,
-- rows like those of rooms in the order of M.scripts, with others.texts and others[0..2]
-- counting each text once at its lowest status (the menus repeat the same names).
function M.recap(db)
    local idx, err = M.sourceIndex()
    if not idx then return nil, err end
    local status = {}
    for row in db:query {} do status[row.key .. '\0' .. row.idx] = row.status end
    local keys, nkeys = {}, 0
    local rooms = M.scripts()
    local others = { list = {}, texts = 0, [0] = 0, 0, 0 }
    local function add(path, other)
        local extra = rooms.byPath[path].extra
        if not extra then return end
        local r = keys[extra.key]
        if r then
            r.paths = r.paths + 1
            return
        end
        r = { key = extra.key, path = path, paths = 1, other = other, total = 0, [0] = 0, 0, 0 }
        keys[extra.key] = r
        if other then others.list[#others.list + 1] = r else nkeys = nkeys + 1 end
    end
    for _, path in ipairs(rooms.others) do add(path, true) end
    for _, path in ipairs(rooms.list) do add(path, false) end
    local shared = { texts = 0, [0] = 0, 0, 0 }
    for _, list in pairs(idx) do
        local first, inRooms = nil, 0
        for _, o in ipairs(list) do
            if not keys[o.script.key].other then first, inRooms = first or o, inRooms + 1 end
        end
        local isShared = inRooms * 2 > nkeys
        local low, otherLow = 2, nil
        for _, o in ipairs(list) do
            local st = status[o.script.key .. '\0' .. o.i] or 0
            local r = keys[o.script.key]
            if r.other then otherLow = math.min(otherLow or 2, st) end
            if isShared and not r.other then
                if st < low then low = st end
            else
                r.total, r[st] = r.total + 1, r[st] + 1
                if st == 0 and (not r.todo or o.i < r.todo) then r.todo = o.i end
                if st == 1 and (not r.draft or o.i < r.draft) then r.draft = o.i end
            end
        end
        if isShared then
            shared.texts, shared[low] = shared.texts + 1, shared[low] + 1
            shared.list = shared.list or {}
            shared.list[#shared.list + 1] = { path = first.path, i = first.i, status = low, rows = inRooms }
        end
        if otherLow then others.texts, others[otherLow] = others.texts + 1, others[otherLow] + 1 end
    end
    table.sort(shared.list or {}, function(a, b) return a.i < b.i end)
    local out, total = {}, { slots = shared.texts, [0] = shared[0], shared[1], shared[2] }
    for _, r in pairs(keys) do
        if not r.other then
            out[#out + 1] = r
            total.slots = total.slots + r.total
            for s = 0, 2 do total[s] = total[s] + r[s] end
        end
    end
    -- Per disc: the rooms it carries, with the shared lines counted once.
    local perDisc = {}
    for _, d in ipairs(M.discs() or {}) do
        local t = { disc = d.disc, err = d.err, rooms = 0, slots = 0, [0] = 0, 0, 0 }
        if d.keys then
            for _, r in ipairs(out) do
                if d.keys[r.key] then
                    r.discs = r.discs and (r.discs .. ', ' .. d.disc) or tostring(d.disc)
                    t.rooms, t.slots = t.rooms + 1, t.slots + r.total
                    for s = 0, 2 do t[s] = t[s] + r[s] end
                end
            end
            if t.rooms > 0 then
                t.slots = t.slots + shared.texts
                for s = 0, 2 do t[s] = t[s] + shared[s] end
            end
        end
        perDisc[#perDisc + 1] = t
    end
    return { rooms = out, others = others, shared = shared, total = total, discs = perDisc }
end
