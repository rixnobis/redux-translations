-- Builds a disc with text of a .agx simple script translated: index 1500,
-- the battle menu (End Turn, Use Item, Magic, ...), through VP.build.disc.
--   identity: an empty database rebuilds nothing;
--   fail: a rebuild that fails is returned as an error naming the archive;
--   fr: the strings below translated: indexes 1500 and 1501 (the same
--       script) are rebuilt and moved, each one's script reads back as the
--       translation and its font grew by the accented letters, every index
--       entry not rebuilt is unchanged.
--
--   VP_OUT=<dir> pcsx-redux -cli -iso <USA disc 1.cue> -dofile valkyrie-profile/build-agx-test.lua
--
-- VP_BUILD_RED=1 skips the database write: the fr checks must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local INDEX = 1500
local SHARED = 1501 -- carries the same battle menu script
local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local red = os.getenv('VP_BUILD_RED') == '1'
local results = { pass = 0, fail = 0 }
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    results[cond and 'pass' or 'fail'] = results[cond and 'pass' or 'fail'] + 1
end

-- Whole-string matches and substrings, as the editor shows them.
local EXACT = { ['End Turn'] = 'Fin du tour', ['Use Item'] = 'Utiliser objet', Magic = 'Magie', Reorder = 'R\195\169ordonner' }
local SUBSTR = {}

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
local ok, n, lines = writeDisc('identity-agx', empty)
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

local hasTranslate
local function find()
    local found
    local function walk(node, depth)
        if found or depth > 4 then return end
        for _, c in ipairs(VP.vfs.expand(node)) do
            local script, translate
            for _, v in ipairs(c.viewers) do
                if v.name == 'Script' and v.script then script = v end
                if v.name == 'Translate' then translate = v end
            end
            if script and c.name:match('^0008') and node.name == '1500.agx' then found, hasTranslate = script, translate ~= nil end
            if found then return end
            if c.isDir or c.name == '1500.agx' then walk(c, depth + 1) end
        end
    end
    walk(VP.vfs.root(iso), 0)
    return found
end
local v = assert(find(), 'no translatable Script viewer in index ' .. INDEX)
check(hasTranslate, 'the script has a Translate tab')
VP.vfs.ptrs(v)
local extra = v.extra
check(extra.simple and extra.first == 1, 'the script is a simple one whose first string is 1 (' .. tostring(extra.first) .. ')')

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
check(translated >= 4, 'found the strings to translate (' .. translated .. ')')

-- A truncated archive is refused before its header or entry table is read.
local okH, errH = pcall(VP.build.agx, '\1\0\0\0', db)
check(not okH and tostring(errH):find('shorter than its header', 1, true) ~= nil, 'a cut header is refused (' .. tostring(errH) .. ')')
local okT, errT = pcall(VP.build.agx, '\100\0\0\0\0\0\0\0' .. string.rep('\0', 16), db)
check(not okT and tostring(errT):find('entry table', 1, true) ~= nil, 'an entry table past the file is refused (' .. tostring(errT) .. ')')

-- A rebuild that fails comes back through Build disc's error return, naming
-- the archive, instead of raising out of VP.build.write.
local origPatched = VP.preview.patched
VP.preview.patched = function(s, f, kind)
    local entry = origPatched(s, f, kind)
    if entry.script and kind == 'simple' and VP.text.fnv1a64(s) == extra.key then return { key = entry.key, error = 'forced failure' } end
    return entry
end
local okW, emsg, eerr = pcall(VP.build.write, iso, db, outDir .. '/fr-agx-fail.bin', nil, { menu = false })
VP.preview.patched = origPatched
check(okW and emsg == nil and tostring(eerr):find('agx ' .. INDEX .. ':', 1, true) ~= nil,
      'a failed agx rebuild is returned as an error naming index ' .. INDEX .. ' (' .. tostring(okW and eerr or emsg) .. ')')

local lines2 = {}
local msg, n2 = VP.build.write(iso, db, outDir .. '/fr-agx.bin', function(l) lines2[#lines2 + 1] = l print('  ' .. l) end, { menu = false })
print('  ' .. tostring(msg))
db:close()
os.remove(dbPath)
check(msg ~= nil, 'fr build succeeded')
local rebuilt = {}
for _, l in ipairs(lines2) do local k = l:match('^agx (%d+):') if k then rebuilt[tonumber(k)] = true end end
check(rebuilt[INDEX] and rebuilt[SHARED] and #lines2 >= 2,
      'indexes ' .. INDEX .. ' and ' .. SHARED .. ' were rebuilt (' .. #lines2 .. ' archive(s) in all)')

local fr = PCSX.openIso(outDir .. '/fr-agx.cue')
check(fr and not fr:failed(), 'fr disc opens')
VP.globals.index.entries = {}
VP.globals.isos = { US = { CD1 = { iso = fr } }, JP = {} }
readIndex()
local same, total = 0, 0
for k, o in pairs(origEntries) do
    if not rebuilt[k] then
        total = total + 1
        local a = VP.globals.index.entries[k]
        if a and a.lba == o.lba and a.size == o.size then same = same + 1 end
    end
end
check(total > 0 and same == total, string.format('every index entry not rebuilt is unchanged (%d of %d)', same, total))

-- Both archives carrying the battle menu script read back as the translation.
local origScript = tostring(v.script:readAt(v.script:size(), 0))
local origFont = tostring(v.fontFile:readAt(v.fontFile:size(), 0))
local o = VP.preview.parseSimple(origScript)
local function readBack(index)
    local e = VP.globals.index.entries[index]
    check(placed(e), 'index ' .. index .. ' shares its sectors with no other file')
    if not e then return end
    local data = tostring(fr:open(e.lba, e.size * 2048, 'M2_FORM1'):read(e.size * 2048))
    local function u32(o) local a, b, c, d = data:byte(o + 1, o + 4) return a + 256 * b + 65536 * c + 16777216 * d end
    local count, off = u32(0), 8 + 8 * u32(0)
    local script, font
    for i = 1, count do
        local tag, size = u32(8 * i), u32(8 * i + 4)
        local member = data:sub(off + 1, off + size)
        off = off + size
        local hi = tag & 0xffffff00
        if hi == 0x00300900 and not script then script = VP.slz.decode(VP.slz.chunks(VP.build.bufferOf(member))[1]) end
        if hi == 0x00300800 and not font then font = VP.slz.decode(VP.slz.chunks(VP.build.bufferOf(member))[1]) end
    end
    check(script ~= nil and VP.text.fnv1a64(script) ~= extra.key, 'index ' .. index .. ': its script differs from the retail one')
    check(font and #font > #origFont, 'index ' .. index .. ': its font grew (' .. #origFont .. ' -> ' .. tostring(font and #font) .. ' bytes)')
    if not (script and font) then return end
    -- Read the script back with the new font, as the editor would.
    local nf = VP.preview.parseFont(font)
    local p = VP.preview.parseSimple(script)
    check(p.n == o.n and p.start == o.start, 'index ' .. index .. ': the pointer table keeps its size')
    local same2 = 0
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
            check(got == rows[i], 'index ' .. index .. ': string ' .. i .. ' reads back as ' .. rows[i] .. ' (got ' .. got .. ')')
        elseif a == b then
            same2 = same2 + 1
        end
    end
    check(same2 == p.n - translated, 'index ' .. index .. ': every other string is byte for byte the original')
    check(nf ~= nil, 'index ' .. index .. ': the new font parses')
end
readBack(INDEX)
readBack(SHARED)

print(string.format('%d passed, %d failed', results.pass, results.fail))
print(results.fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(results.fail == 0 and 0 or 1)
