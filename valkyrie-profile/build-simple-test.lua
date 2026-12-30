-- Builds a disc with text of a .sarc simple script translated: index 6, the
-- title and menu text (difficulty screen, ...), through VP.build.disc.
--   identity: an empty database rebuilds nothing;
--   fr: the strings below translated: exactly index 6 is rebuilt and moved,
--       its script reads back as the translation, its font (the tag 7 member
--       behind it) grew by the accented letters, every other index entry is
--       unchanged.
--
--   VP_OUT=<dir> pcsx-redux -cli -iso <USA disc 1.cue> -dofile valkyrie-profile/build-simple-test.lua
--
-- VP_BUILD_RED=1 skips the database write: the fr checks must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local INDEX = 6
local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local red = os.getenv('VP_BUILD_RED') == '1'
local results = { pass = 0, fail = 0 }
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    results[cond and 'pass' or 'fail'] = results[cond and 'pass' or 'fail'] + 1
end

-- Whole-string matches and substrings, as the editor shows them.
local EXACT = { Easy = 'Facile', Hard = 'Difficile' }
local SUBSTR = {
    { 'Degree of difficulty', 'Niveau de difficult\195\169' },
}

local iso = PCSX.getCurrentIso()
assert(VP.vfs.identify(iso), 'load USA disc 1 with -iso')

local function writeDisc(name, db)
    local path = outDir .. '/' .. name .. '.bin'
    local out = Support.File.open(path, 'TRUNCATE')
    assert(not out:failed(), 'cannot write ' .. path)
    local lines = {}
    local ok, n = VP.build.disc(iso, db, out, function(l) lines[#lines + 1] = l print('  ' .. l) end, { menu = false })
    out:close()
    local cue = io.open(outDir .. '/' .. name .. '.cue', 'w')
    cue:write('FILE "' .. name .. '.bin" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n')
    cue:close()
    return ok, n, lines
end

local emptyPath = os.tmpname()
local empty = VP.tdb.open(emptyPath)
local ok, n, lines = writeDisc('identity-simple', empty)
empty:close()
os.remove(emptyPath)
check(ok == true and n == 0 and #lines == 0, 'identity build rebuilt nothing')
local origEntries = {}
for k, e in pairs(VP.globals.index.entries) do origEntries[k] = { lba = e.lba, size = e.size } end

-- A rebuilt file has its own place: no other file of the disc's index is in it.
local function placed(e)
    if not e then return false end
    for _, other in pairs(VP.globals.index.entries) do
        if other ~= e and other.lba < e.lba + e.size and e.lba < other.lba + other.size then return false end
    end
    return true
end

local function find()
    local found
    local function walk(node, depth)
        if found or depth > 4 then return end
        for _, c in ipairs(VP.vfs.expand(node)) do
            for _, v in ipairs(c.viewers) do
                if v.name == 'Script' and v.script and c.name:match('^0048') and node.name == '0006.sarc' then found = v end
            end
            if found then return end
            if c.isDir or c.name == '0006.sarc' then walk(c, depth + 1) end
        end
    end
    walk(VP.vfs.root(iso), 0)
    return found
end
local v = assert(find(), 'no translatable Script viewer in index ' .. INDEX)
VP.vfs.ptrs(v)
local extra = v.extra
check(extra.simple and extra.first == 2, 'the script is a simple one whose first string is 2 (' .. tostring(extra.first) .. ')')

local dbPath = os.tmpname()
local db = VP.tdb.open(dbPath)
local lookup = resolveFont(extra.font)
local translated, rows = 0, {}
for i = extra.first, #extra.tokens do
    local ed = VP.text.toEditable(extra.tokens[i], lookup, 'primary')
    local new = EXACT[ed]
    if not new then
        for _, s in ipairs(SUBSTR) do
            if ed:find(s[1], 1, true) then new = ed:gsub(s[1]:gsub('%p', '%%%0'), (s[2]:gsub('%%', '%%%%'))) end
        end
    end
    if new then
        translated = translated + 1
        rows[i] = new
        if not red then
            local toks = assert(VP.text.fromEditable(new, 'primary'))
            assert(db:put({ key = extra.key, idx = i, tokens = toks, status = VP.tdb.status.draft, author = 'test',
                            srcHash = VP.text.fnv1a64(extra.raw[i]) }, 0))
        end
    end
end
check(translated >= 3, 'found the strings to translate (' .. translated .. ')')

local lines2 = {}
local msg, n2 = VP.build.write(iso, db, outDir .. '/fr-simple.bin', function(l) lines2[#lines2 + 1] = l print('  ' .. l) end, { menu = false })
print('  ' .. tostring(msg))
db:close()
os.remove(dbPath)
check(msg ~= nil, 'fr build succeeded')
check(lines2[1] and lines2[1]:match('^sarc ' .. INDEX .. ':') ~= nil and #lines2 == 1, 'exactly index ' .. INDEX .. ' was rebuilt')

local fr = PCSX.openIso(outDir .. '/fr-simple.cue')
check(fr and not fr:failed(), 'fr disc opens')
VP.globals.index.entries = {}
VP.globals.isos = { US = { CD1 = { iso = fr } }, JP = {} }
readIndex()
local e = VP.globals.index.entries[INDEX]
check(placed(e), 'index ' .. INDEX .. ' shares its sectors with no other file')
local same, total = 0, 0
for k, o in pairs(origEntries) do
    if k ~= INDEX then
        total = total + 1
        local a = VP.globals.index.entries[k]
        if a and a.lba == o.lba and a.size == o.size then same = same + 1 end
    end
end
check(total > 0 and same == total, string.format('every other index entry unchanged (%d of %d)', same, total))
if e then
    local data = tostring(fr:open(e.lba, e.size * 2048, 'M2_FORM1'):read(e.size * 2048))
    local members = VP.build.parseArchive(data)
    local script, font
    for k, m in ipairs(members) do
        if m.tag == 4 then
            script = VP.slz.decode(VP.slz.chunks(VP.build.bufferOf(m.data))[1])
            font = VP.slz.decode(VP.slz.chunks(VP.build.bufferOf(members[k + 1].data))[1])
        end
    end
    check(script ~= nil and VP.text.fnv1a64(script) ~= extra.key, 'its script differs from the retail one')
    local origFont = tostring(v.fontFile:readAt(v.fontFile:size(), 0))
    check(font and #font > #origFont, 'its font grew (' .. #origFont .. ' -> ' .. tostring(font and #font) .. ' bytes)')
    if script and font then
        -- Read the script back with the new font, as the editor would.
        local buf = Support.File.buffer()
        buf:write(script)
        local nf = VP.preview.parseFont(font)
        local p = VP.preview.parseSimple(script)
        local o = VP.preview.parseSimple(tostring(v.script:readAt(v.script:size(), 0)))
        check(p.n == o.n and p.start == o.start, 'the pointer table keeps its size')
        local same2 = 0
        -- Each translated string read back through the rebuilt font is the
        -- text that was asked for, not just some other text.
        local sf, ff = Support.File.buffer(), Support.File.buffer()
        sf:write(script)
        ff:write(font)
        local _, rextra = extract_simple_script('rebuilt', sf, ff, 'primary')
        local rlookup = resolveFont(rextra.font)
        for i = 1, p.n do
            local a = p.text:sub(p.offsets[i] + 1, p.offsets[i + 1])
            local b = o.text:sub(o.offsets[i] + 1, o.offsets[i + 1])
            if rows[i] then
                local got = VP.text.toEditable(rextra.tokens[i], rlookup, 'primary')
                check(got == rows[i], 'string ' .. i .. ' reads back as ' .. rows[i] .. ' (got ' .. got .. ')')
            elseif a == b then
                same2 = same2 + 1
            end
        end
        check(same2 == p.n - translated, 'every other string is byte for byte the original')
        check(nf ~= nil, 'the new font parses')
    end
end

print(string.format('%d passed, %d failed', results.pass, results.fail))
print(results.fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(results.fail == 0 and 0 or 1)
