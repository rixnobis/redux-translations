-- Builds two discs from USA disc 1 through VP.build.disc:
--   identity.bin with an empty database: no room may be rebuilt;
--   fr.bin with one line of room 3613 translated ("I must hurry!" ->
--   "Je dois me dépêcher !"): exactly that room is rebuilt and placed, and
--   its new index entry reads back through readIndex to the rebuilt archive,
--   whose script decodes to the translation.
--
--   VP_OUT=<dir> pcsx-redux -cli -iso <USA disc 1.cue> -dofile valkyrie-profile/build-test.lua
--
-- Each .bin gets a .cue beside it. VP_BUILD_RED=1 skips the database write,
-- so the fr disc carries no change and the test must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local ROOM, FIND, REPL = 3613, 'I must hurry!', 'Je dois me dépêcher !'
local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local red = os.getenv('VP_BUILD_RED') == '1'
local results = { pass = 0, fail = 0 }
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    results[cond and 'pass' or 'fail'] = results[cond and 'pass' or 'fail'] + 1
end

local iso = PCSX.getCurrentIso()
assert(VP.vfs.identify(iso), 'load USA disc 1 with -iso')

local function writeDisc(name, db, options)
    local path = outDir .. '/' .. name .. '.bin'
    local out = Support.File.open(path, 'TRUNCATE')
    assert(not out:failed(), 'cannot write ' .. path)
    local lines = {}
    local ok, n = VP.build.disc(iso, db, out, function(l) lines[#lines + 1] = l print('  ' .. l) end, options or { menu = false })
    out:close()
    local cue = io.open(outDir .. '/' .. name .. '.cue', 'w')
    cue:write('FILE "' .. name .. '.bin" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n')
    cue:close()
    return ok, n, lines
end

-- Identity.
local emptyPath = os.tmpname()
local empty = VP.tdb.open(emptyPath)
local ok, n = writeDisc('identity', empty)
empty:close()
os.remove(emptyPath)
check(ok == true, 'identity build succeeded (' .. tostring(n) .. ')')
check(n == 0, 'identity build rebuilt no room')
local roomEntry = VP.globals.index.entries[ROOM]
local origFontLen
do
    local data = tostring(iso:open(roomEntry.lba, roomEntry.size * 2048, 'M2_FORM1'):read(roomEntry.size * 2048))
    for _, m in ipairs(VP.build.parseArchive(data)) do
        if m.tag == 4 then origFontLen = #VP.slz.decode(VP.slz.chunks(VP.build.bufferOf(m.data))[2]) end
    end
end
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

-- The translated line, found the way the editor shows it.
local function findViewer()
    local found
    local function walk(node, depth)
        if found or depth > 4 then return end
        for _, c in ipairs(VP.vfs.expand(node)) do
            if c.name == ROOM .. '.arm' or node.name == ROOM .. '.arm' then
                for _, v in ipairs(c.viewers) do
                    if v.name == 'Room script' then found = v end
                end
            end
            if found then return end
            if c.isDir or c.name == ROOM .. '.arm' then walk(c, depth + 1) end
        end
    end
    walk(VP.vfs.root(iso), 0)
    return found
end
local v = assert(findViewer(), 'no Room script viewer for room ' .. ROOM)
VP.vfs.ptrs(v)
local extra = v.extra
local lookup = resolveFont(extra.font)
local idx, edited
local i = extra.first
while extra.tokens[i] do
    local ed = VP.text.toEditable(extra.tokens[i], lookup, 'primary')
    if ed:find(FIND, 1, true) then
        idx, edited = i, ed:gsub(FIND:gsub('%p', '%%%0'), REPL)
        break
    end
    i = i + 1
end
check(idx ~= nil, 'found "' .. FIND .. '" in room ' .. ROOM)

local dbPath = os.tmpname()
local db = VP.tdb.open(dbPath)
if not red then
    local toks = assert(VP.text.fromEditable(edited, 'primary'))
    assert(db:put({ key = extra.key, idx = idx, tokens = toks, status = VP.tdb.status.draft, author = 'test',
                    srcHash = VP.text.fnv1a64(extra.raw[idx]) }, 0))
end
-- Through VP.build.write, the call the Translate tab's Build disc button makes.
local lines = {}
local msg, n2 = VP.build.write(iso, db, outDir .. '/fr.bin', function(l) lines[#lines + 1] = l print('  ' .. l) end, options or { menu = false })
print('  ' .. tostring(msg))
local ok2 = msg ~= nil and n2 ~= nil
db:close()
os.remove(dbPath)
check(ok2 == true, 'fr build succeeded')
check(n2 == 1, 'fr build rebuilt exactly one room (' .. tostring(n2) .. ')')
check(lines[1] and lines[1]:match('^room ' .. ROOM .. ':') ~= nil, 'the rebuilt room is ' .. ROOM)

-- Read the new disc back through the same index reader the browser uses.
local fr = PCSX.openIso(outDir .. '/fr.cue')
check(fr and not fr:failed(), 'fr disc opens')
VP.globals.index.entries = {}
VP.globals.isos = { US = { CD1 = { iso = fr } }, JP = {} }
readIndex()
local e = VP.globals.index.entries[ROOM]
check(placed(e), 'room ' .. ROOM .. ' shares its sectors with no other file (LBA ' .. tostring(e and e.lba) .. ')')
local same, total = 0, 0
for k, o in pairs(origEntries) do
    if k ~= ROOM then
        total = total + 1
        local a = VP.globals.index.entries[k]
        if a and a.lba == o.lba and a.size == o.size then same = same + 1 end
    end
end
check(total > 0 and same == total, string.format('every other index entry unchanged (%d of %d)', same, total))
if e then
    local data = tostring(fr:open(e.lba, e.size * 2048, 'M2_FORM1'):read(e.size * 2048))
    local members = VP.build.parseArchive(data)
    local text, fontLen
    for _, m in ipairs(members) do
        if m.tag == 4 then
            local chunks = VP.slz.chunks(VP.build.bufferOf(m.data))
            text = VP.slz.decode(chunks[1])
            fontLen = #VP.slz.decode(chunks[2])
        end
    end
    check(text ~= nil, 'rebuilt archive decodes')
    check(text ~= nil and VP.text.fnv1a64(text) ~= extra.key, 'its script differs from the retail one')
    check(fontLen and origFontLen and fontLen > origFontLen, 'its font grew (' .. tostring(origFontLen) .. ' -> ' .. tostring(fontLen) .. ' bytes)')
end

-- The title menu (indexes 1 and 7), from the menu files of the original
-- translation work: VP_MENU_DIR=<dir with 00001.ips and 00007.tim>, or
-- main-menu/ next to browser.lua. VP_BUILD_RED=1 builds without them, so
-- the checks below must FAIL.
local function slurp(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local t = f:read('*a')
    f:close()
    return t
end
local menuDir = os.getenv('VP_MENU_DIR')
local menu = menuDir and { ips = slurp(menuDir .. '/00001.ips'), tim = slurp(menuDir .. '/00007.tim') } or VP.build.menuFiles()
check(menu and menu.ips and menu.tim, 'menu files present')
if menu and menu.ips and menu.tim then
    local mpath = os.tmpname()
    local mdb = VP.tdb.open(mpath)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = iso } }, JP = {} }
    readIndex()
    local lines = {}
    local mok, mrooms = writeDisc('menu', mdb, { menu = (not red) and menu or false })
    mdb:close()
    os.remove(mpath)
    check(mok == true and mrooms == 0, 'menu build succeeded with no room rebuilt')
    local function plainOf(disc, i)
        local en = VP.globals.index.entries[i]
        local d = tostring(disc:open(en.lba, en.size * 2048, 'M2_FORM1'):read(en.size * 2048))
        local chunks = VP.slz.chunks(VP.build.bufferOf(d))
        return VP.slz.decode(chunks[1]), en
    end
    local orig1, orig7 = plainOf(iso, 1), plainOf(iso, 7)
    local md = PCSX.openIso(outDir .. '/menu.cue')
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = md } }, JP = {} }
    readIndex()
    local new1, e1 = plainOf(md, 1)
    local new7, e7 = plainOf(md, 7)
    check(placed(e1) and placed(e7), 'both menu files share their sectors with no other file')
    check(#new1 == #orig1, 'index 1 keeps its length (' .. #new1 .. ')')
    -- Bytes the IPS file holds, read off it independently of build.ips.
    local function at(d, off, hex) return d:sub(off + 1, off + #hex / 2):gsub('.', function(c) return string.format('%02x', c:byte()) end) == hex end
    check(at(new1, 0x8034, '2178e003') and at(orig1, 0x8034, '00000000'), 'index 1: the code hook at 0x8034 is in, the nop it replaces was there')
    check(at(new1, 0x30098, '14010a01ac') and not at(orig1, 0x30098, '14010a01ac'), 'index 1: the first coordinate record at 0x30098 is in')
    -- Every byte that differs from retail lies inside a record of the IPS file.
    local ranges, p = {}, 6
    while menu.ips:sub(p, p + 2) ~= 'EOF' do
        local off = menu.ips:byte(p) * 65536 + menu.ips:byte(p + 1) * 256 + menu.ips:byte(p + 2)
        local size = menu.ips:byte(p + 3) * 256 + menu.ips:byte(p + 4)
        p = p + 5
        ranges[#ranges + 1] = { off, size }
        p = p + size
    end
    local differ, outside = 0, 0
    for k = 0, #orig1 - 1 do
        if orig1:byte(k + 1) ~= new1:byte(k + 1) then
            differ = differ + 1
            local inside = false
            for _, r in ipairs(ranges) do
                if k >= r[1] and k < r[1] + r[2] then inside = true break end
            end
            if not inside then outside = outside + 1 end
        end
    end
    check(differ > 0 and outside == 0, string.format('index 1 differs from retail inside the %d IPS records only (%d bytes differ, %d outside)', #ranges, differ, outside))
    check(new7 == menu.tim and #new7 ~= #orig7, 'index 7 holds the replacement texture (' .. #orig7 .. ' -> ' .. #new7 .. ' bytes)')
    local same = 0
    local total = 0
    for k, o in pairs(origEntries) do
        if k ~= 1 and k ~= 7 then
            total = total + 1
            local a = VP.globals.index.entries[k]
            if a and a.lba == o.lba and a.size == o.size then same = same + 1 end
        end
    end
    check(total > 0 and same == total, string.format('every other index entry unchanged (%d of %d)', same, total))
end

print(string.format('%d passed, %d failed', results.pass, results.fail))
print(results.fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(results.fail == 0 and 0 or 1)
