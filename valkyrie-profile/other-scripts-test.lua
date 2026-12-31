-- The scripts outside the rooms (world map, menus, battle) in the web view:
-- each is listed under a name, and every line of each goes through the edit
-- page's text and back to the same codes. Then lines of the world map and of
-- the Sacred Phase, whose control codes are of the other style, are
-- translated through the page's own save, read again from a database opened
-- anew, put in the script and decoded from it. Lines of the rooms stay as they
-- were counted.
--
--   VP_TDB=<a file that does not exist> pcsx-redux -cli -testmode -no-ui -iso <USA disc 1.cue> \
--       -dofile valkyrie-profile/other-scripts-test.lua
--
-- VP_EDITABLE_OUT=<file> also writes every line's edit text, one JSON string a
-- line, for translate-web-test.mjs, as preview-test.lua does for the rooms.
-- VP_OTHERS_RED=1 shows every script with the rooms' code names, which must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local M, W = VP.tmodel, VP.tweb
local results = { pass = 0, fail = 0 }
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    results[cond and 'pass' or 'fail'] = results[cond and 'pass' or 'fail'] + 1
end

if os.getenv('VP_OTHERS_RED') == '1' then
    local toEditable = VP.text.toEditable
    VP.text.toEditable = function(tokens, lookup) return toEditable(tokens, lookup) end
end

assert(os.getenv('VP_TDB') and not io.open(os.getenv('VP_TDB')), 'VP_TDB has to name a file that does not exist yet')
assert(VP.vfs.identify(PCSX.getCurrentIso()), 'load USA disc 1 with -iso')
local scripts = assert(M.scripts())
M.open(M.path)
assert(M.db, M.dbError)
M.author = 'test'

local function encode(s) return (s:gsub('[^%w]', function(c) return string.format('%%%02X', c:byte()) end)) end
local function get(query) return W.handle({ method = 'GET', urlData = { query = query } }) end
local function post(form)
    local t = {}
    for k, v in pairs(form) do t[#t + 1] = k .. '=' .. encode(tostring(v)) end
    return W.handle({ method = 'POST', urlData = { query = 'p=save' }, body = table.concat(t, '&') })
end

-- Names.
check(#scripts.others == 22, #scripts.others .. ' scripts outside the rooms')
check(M.scriptName(scripts.others[1]) == 'World map', 'the world map comes first')
local named = 0
for _, path in ipairs(scripts.others) do
    local name, about = M.scriptName(path)
    if about and name ~= path then named = named + 1 else print('  no name: ' .. path) end
end
check(named == #scripts.others, named .. ' of them have a name')

-- A token as the editor's text can express it: a character, or a code.
local function sameTokens(a, b, lookup)
    if #a ~= #b then return false end
    for k, x in ipairs(a) do
        local y = b[k]
        if x.c ~= y.c or x.z ~= y.z then return false end
        for n = 1, math.max(#(x.args or {}), #(y.args or {})) do
            if x.args[n] ~= y.args[n] then return false end
        end
        if x.g and y.g ~= x.g and y.ch ~= lookup[x.g] then return false end
    end
    return true
end

local corpus = os.getenv('VP_EDITABLE_OUT') and assert(io.open(os.getenv('VP_EDITABLE_OUT'), 'w'))
local function json(str)
    return '"' .. str:gsub('[%c"\\]', function(c) return string.format('\\u%04x', c:byte()) end) .. '"'
end

local seen, lines, bad = {}, 0, 0
local colours, pages, rebuilt = 0, 0, 0
for _, path in ipairs(scripts.others) do
    local v = scripts.byPath[path]
    local ptrs = assert(VP.vfs.ptrs(v))
    local extra = v.extra
    v.lookup = resolveFont(extra.font)
    if not seen[extra.key] then
        seen[extra.key] = true
        if extra.style == 'menu' then
            local rows = {}
            for i = extra.first, #ptrs do rows[i] = { tokens = extra.tokens[i] } end
            local original = tostring(v.script:readAt(v.script:size(), 0))
            rebuilt = rebuilt + (VP.preview.rebuildSimple(original, rows, 'menu') == original and 1 or 0)
        end
        for i = extra.first, #ptrs do
            lines = lines + 1
            local e = M.loadEdit(extra, i, v.lookup)
            if corpus then corpus:write(json(e.text), '\n') end
            if extra.style == 'menu' then
                for _ in e.text:gmatch('{clr %d+}') do colours = colours + 1 end
                if e.text:find('{new}', 1, true) then pages = pages + 1 end
            end
            local tokens, err = M.parse(extra, e)
            if not tokens or not sameTokens(extra.tokens[i], tokens, v.lookup) then
                bad = bad + 1
                if bad <= 5 then print(string.format('  %s #%d: %s', M.scriptName(path), i, err or 'other codes')) end
            end
        end
    end
end
if corpus then corpus:close() end
check(lines > 10000 and bad == 0, string.format('%d lines through the edit text and back, %d wrong', lines, bad))

check(colours > 300 and pages == 0, string.format('%d colours in the menus, %d lines with a new page', colours, pages))
check(rebuilt == 13, rebuilt .. ' menu scripts are the same bytes again when nothing is translated')
do
    local menu = { style = 'menu' }
    local t = assert(VP.text.fromEditable('{clr 7}A\nB', 'menu'))
    check(VP.text.encodeTokens({ t[1] }, 'menu') == '\129\128\7', 'a colour is code 1 and one byte')
    check(VP.text.fromEditable('{new}\nA', 'menu') == nil, 'a menu line has no new page')
    check(#VP.glyphs.pagesFromTokens(t, nil, menu.style) == 1, 'and is one page')
    check(not M.styled(assert(VP.text.fromEditable('A{new}\nB', 'primary')), 'primary')
        and M.styled(assert(VP.text.fromEditable('A{new}\nB', 'primary')), 'primary', 'menu'), "a room's new page doesn't go into a menu")
end

-- The world map's dialogue box: every original line fits it, a line past its
-- 256 pixels is refused as reviewed, and the names before it have no known box.
do
    local v = scripts.byPath[scripts.others[1]]
    local extra, wide, known = v.extra, 0, 0
    for i = 1, #extra.tokens do
        if M.lineBox(extra, i).width then
            known = known + 1
            local _, _, problems = M.translationPreview(extra, i, {}, extra.tokens[i], v.lookup)
            wide = wide + #problems
        end
    end
    check(known == 23 and wide == 0, string.format('%d dialogue lines have a box and their original fits it (%d problems)', known, wide))
    local e = M.loadEdit(extra, 114, v.lookup)
    e.text, e.status = 'Freya\n「' .. ('Entends-tu '):rep(8) .. '{pause}', VP.tdb.status.reviewed
    e.override, e.boxX, e.boxY, e.boxW, e.boxH = true, 0, 0, 600, 42
    local result, message = M.save(extra, 114, e, assert(M.parse(extra, e)), 0, v.lookup)
    check(result == 'error' and tostring(message):find('cuts the rest', 1, true) ~= nil, 'a line too long for it cannot be reviewed (' ..
        tostring(message) .. ')')
    local function problemsOf(text)
        return #(select(3, M.translationPreview(extra, 116, {}, assert(M.parse(extra, { text = text })), v.lookup)))
    end
    local line = ('mot '):rep(10)
    check(problemsOf(line .. ('mot '):rep(5)) == 1 and problemsOf(line .. (' '):rep(40)) == 0, 'spaces at the end of a line do not count')
end

-- What the list says before anything is saved.
local before = assert(M.recap(M.db))
check(#before.rooms == 1035 and before.total.slots == 3374, string.format('the rooms still count %d scripts and %d lines',
    #before.rooms, before.total.slots))
check(#before.others.list == 20 and before.others.texts > 0 and before.others[0] == before.others.texts,
    string.format('%d other scripts, %d different lines, all untranslated', #before.others.list, before.others.texts))

-- Saves { [line] = text } on a script through the page, then checks the
-- database and the rebuilt script.
local function translate(path, edits)
    local v = scripts.byPath[path]
    local extra, name = v.extra, M.scriptName(path)
    for i, change in pairs(edits) do
        local e = M.loadEdit(extra, i, v.lookup)
        edits[i] = change(e.text)
        check(edits[i] ~= e.text, name .. ' #' .. i .. ' is changed')
        local r = post { path = path, i = i, base = 0, text = edits[i], status = 1, override = '1', boxX = 1, boxY = 1,
            boxW = 200, boxH = 40 }
        check(r:find('^HTTP/1.1 303') ~= nil and r:find('saved=1', 1, true) ~= nil, name .. ' #' .. i .. ' is saved from the page')
        local page = get('p=edit&path=' .. encode(path) .. '&i=' .. i)
        local known = M.lineBox(extra, i).width ~= nil
        check(page:find(name .. ' #' .. i, 1, true) and not page:find('Override box', 1, true)
            and (page:find('up to 256 pixels wide', 1, true) ~= nil) == known
            and (known or not page:find('Fits the box', 1, true))
            and (page:find('it is not known here', 1, true) ~= nil) == not known,
            name .. ' #' .. i .. ': the page gives the name, offers no box and ' ..
            (known and 'checks the size' or 'says the size is unknown'))
    end
    M.open(M.path)
    for i, text in pairs(edits) do
        local e = M.loadEdit(extra, i, v.lookup)
        check(e.text == text and e.base == 1 and not e.override, name .. ' #' .. i .. ' reads back from the database')
    end
    local scriptBytes = tostring(v.script:readAt(v.script:size(), 0))
    local fontBytes = tostring(v.fontFile:readAt(v.fontFile:size(), 0))
    local ok, err = pcall(function()
        local rows = VP.preview.resolveChars(VP.preview.rowsFor(M.db, extra.key), fontBytes, M.charset())
        local _, font = VP.preview.resolveChars(VP.preview.rowsFor(M.db, extra.key), fontBytes, M.charset())
        local sf, ff = Support.File.buffer(), Support.File.buffer()
        sf:write((VP.preview.rebuildSimple(scriptBytes, rows, extra.style)))
        ff:write(font or fontBytes)
        local _, again = extract_simple_script('rebuilt', sf, ff, extra.style)
        local lookup, same = resolveFont(again.font), 0
        for i = 1, #extra.tokens do
            if edits[i] then
                local got = VP.text.toEditable(again.tokens[i], lookup, extra.style)
                check(got == edits[i], name .. ' #' .. i .. ' decodes from the rebuilt script')
            elseif again.raw[i] == extra.raw[i] then
                same = same + 1
            end
        end
        local n = 0
        for _ in pairs(edits) do n = n + 1 end
        check(#again.tokens == #extra.tokens and same == #extra.tokens - n, name .. ': its other lines are byte for byte the original')
    end)
    if not ok then check(false, name .. ' is rebuilt: ' .. tostring(err)) end
end

local function pathOf(name)
    for _, path in ipairs(scripts.others) do if M.scriptName(path) == name then return path end end
end
local function swap(from, to)
    return function(text) return (text:gsub(from:gsub('%p', '%%%0'), (to:gsub('%%', '%%%%')))) end
end
translate(pathOf 'World map', {
    [89] = swap('Forest of Woe', 'Forêt des âmes'),
    [117] = swap('Yes', 'Oui, déjà'),
    [133] = swap('Lenneth.', 'Lenneth, écoute-moi.'),
})
translate(pathOf 'Sacred Phase', { [799] = swap('I guess this is the end', "C'est donc la fin, à présent") })

-- A translation is copied to the other lines with the same original, but not into
-- the other style when it holds a code that style would read differently.
do
    local from, i, other
    local phase = scripts.byPath[pathOf 'Sacred Phase']
    for k = 1, #phase.extra.tokens do
        for _, o in ipairs(M.occurrencesOf(phase.extra, k)) do
            if o.script.style == 'primary' and o.script.simple then from, i, other = phase, k, o break end
        end
        if from then break end
    end
    local function saved(text)
        local e = M.loadEdit(from.extra, i, from.lookup)
        e.text = text
        assert(M.save(from.extra, i, e, assert(M.parse(from.extra, e)), e.base, from.lookup) == 'saved')
        local row = M.db:get(other.script.key, other.i)
        return row and VP.text.toEditable(row.tokens, other.lookup, other.script.style), e.propagated
    end
    local got = saved('Essai un')
    check(got == 'Essai un', 'a translation reaches the other style (' .. M.scriptName(other.path) .. ' #' .. other.i .. ')')
    local got2, n = saved('Essai {c3 5}deux')
    check(got2 == 'Essai un' and n.refused > 0, 'a translation with a code of its own style does not (' .. tostring(got2) .. ')')
end

-- The list and the search afterwards.
local after = assert(M.recap(M.db))
local map = after.others.list[1]
check(M.scriptName(map.path) == 'World map' and map[1] == 3 and map.total == 136 and map.todo == 1,
    string.format('the list counts %d drafts of %d lines on the world map', map[1], map.total))
local list = get('p=list')
local mapRow = list:match('<tr><td><a[^>]*>World map</a>.-</tr>')
check(mapRow and select(2, mapRow:gsub('<td', '')) == 8 and mapRow:find('<td>136</td><td>' .. map[0] .. '</td>', 1, true),
    'the world map has a row, its counts under their headings')
check(list:find('<h3>Outside the rooms', 1, true) and list:find('ROOMS/3613', 1, true), 'the list page has both tables')
check(get('p=list&q=world'):find('World map', 1, true) and not get('p=list&q=world'):find('ROOMS/3613', 1, true),
    'the filter finds it by name')
local function hit(words, name, i)
    for _, h in ipairs(M.search(M.db, words)) do
        for _, p in ipairs(h.places) do if M.scriptName(p.path) == name and p.i == i then return true end end
    end
    return false
end
check(hit('do you hear something', 'World map', 114), 'the search finds an original line of the world map')
check(hit('oui deja', 'World map', 117), 'the search finds a translated line of the world map')
check(hit('take them into myself', 'World map', 125), 'the search reads across a wide space')

print(string.format('%d passed, %d failed', results.pass, results.fail))
print(results.fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(results.fail == 0 and 0 or 1)
