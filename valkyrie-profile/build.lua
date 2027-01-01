-- Writes a translated Valkyrie Profile disc through PCSX.isoBuilder.
--
-- The original layout is kept for every file that does not change. A room
-- archive whose script or font the translation database changes is rebuilt,
-- and so are the title menu's two files (indexes 1 and 7) when the menu files
-- are present, see build.menuFiles. The rebuilt files go in the space their
-- originals leave, and after the end of VALKYRIE.BIN when that is full; their
-- index entries are pointed there. A line every room carries rebuilds all
-- 1118 rooms, a third of the disc, so writing them all at the end would not
-- fit on a disc. Given USA disc 2 as well (options.disc2), the files only that
-- one has go after the rest, and the game is patched to stop asking for it:
-- one image, over 74 minutes long, with the whole game.
--
--   local ok, err = VP.build.disc(PCSX.getCurrentIso(), db, out)
--
-- with db a translation database (VP.tdb.open) and out a File open for
-- writing. VALKYRIE.BIN spans the game's whole data area: the index sits at
-- its start (sectors 150-162) and every indexed file after it.

VP.build = VP.build or {}
local build = VP.build
local ffi = require('ffi')

local SECTOR = 2048
local INDEX_SECTORS = 13
local TAIL_PAD = 150

local function u32(s, o) return ffi.cast('const uint32_t*', ffi.cast('const char*', s) + o)[0] end
local function w32(v)
    local b = ffi.new('uint32_t[1]', v)
    return ffi.string(b, 4)
end
local function align4(n) return n + (4 - n % 4) % 4 end
local function sectors(bytes) return math.ceil(bytes / SECTOR) end

function build.bufferOf(s)
    local f = Support.File.buffer()
    f:write(s)
    f:rSeek(0)
    return f
end

-- An SLZ container with chunk i replaced by plain[i] where given, encoded
-- with the chunk's original scheme. Chunks are 16-byte headers (signature,
-- size in, size out, offset to the next chunk or 0) followed by the payload,
-- each starting on a 4-byte boundary.
function build.reslz(member, plain)
    local chunks = {}
    local pos = 0
    while true do
        local sig, sizeIn, sizeOut, nextOff = u32(member, pos), u32(member, pos + 4), u32(member, pos + 8), u32(member, pos + 12)
        local scheme = VP.slz.signatures[sig]
        if not scheme then error('not an SLZ chunk at ' .. pos) end
        chunks[#chunks + 1] = { sig = sig, scheme = scheme, sizeOut = sizeOut, data = member:sub(pos + 17, pos + 16 + sizeIn) }
        if nextOff == 0 then break end
        pos = pos + nextOff
    end
    local out = {}
    for i, c in ipairs(chunks) do
        local data, sizeOut = c.data, c.sizeOut
        if plain[i] then
            if c.scheme ~= 1 and c.scheme ~= 2 then error('chunk ' .. i .. ' is SLZ' .. c.scheme .. ', which cannot be re-encoded') end
            data, sizeOut = VP.slz.encode(c.scheme, plain[i]), #plain[i]
        end
        local body = data .. string.rep('\0', align4(16 + #data) - 16 - #data)
        local nextOff = i < #chunks and 16 + #body or 0
        out[i] = w32(c.sig) .. w32(#data) .. w32(sizeOut) .. w32(nextOff) .. body
    end
    return table.concat(out)
end

-- A room archive: u32 count, u32 offset of the first member (8 + 8 * count),
-- then (tag, size) pairs, then the members back to back.
function build.parseArchive(file)
    local n, offset = u32(file, 0), u32(file, 4)
    if offset ~= 8 + 8 * n then error('not a room archive') end
    local members = {}
    for i = 1, n do
        local tag, size = u32(file, 8 * i), u32(file, 8 * i + 4)
        members[i] = { tag = tag, data = file:sub(offset + 1, offset + size) }
        if #members[i].data ~= size then error('room archive member ' .. i .. ' runs past the file') end
        offset = offset + size
    end
    return members
end

local function packArchive(members)
    local head, body = { w32(#members), w32(8 + 8 * #members) }, {}
    for i, m in ipairs(members) do
        head[#head + 1] = w32(m.tag) .. w32(#m.data)
        body[i] = m.data
    end
    return table.concat(head) .. table.concat(body)
end

-- The room archive with its tag 4 member (script, font) rebuilt from the
-- database, or nil when the database changes nothing in it. Returns the new
-- bytes and the rebuild's problem list.
function build.room(file, db)
    local members = build.parseArchive(file)
    local changed, problems = false, {}
    for _, m in ipairs(members) do
        if m.tag == 4 then
            local chunks = {}
            for i, c in ipairs(VP.slz.chunks(build.bufferOf(m.data))) do chunks[i] = VP.slz.decode(c) end
            local saved = VP.preview.db
            VP.preview.db = db
            local entry = VP.preview.patched(chunks[1], chunks[2], 'room')
            VP.preview.db = saved
            if entry.error then error('script ' .. entry.key .. ': ' .. entry.error) end
            if entry.script then
                m.data = build.reslz(m.data, { entry.script, entry.font })
                changed = true
                for _, p in ipairs(entry.problems or {}) do problems[#problems + 1] = p end
            end
        end
    end
    if not changed then return nil, problems end
    return packArchive(members), problems
end

-- A .sarc (menu and system text): the script is the tag 4 member and its
-- font either the member's second chunk or the tag 7 member right behind it.
-- Same contract as build.room.
function build.sarc(file, db)
    local members = build.parseArchive(file)
    local changed, problems = false, {}
    for k, m in ipairs(members) do
        if m.tag == 4 then
            local chunks = {}
            for i, c in ipairs(VP.slz.chunks(build.bufferOf(m.data))) do chunks[i] = VP.slz.decode(c) end
            local fontMember, font = nil, chunks[2]
            if not font and members[k + 1] and members[k + 1].tag == 7 then
                fontMember = members[k + 1]
                local fc = VP.slz.chunks(build.bufferOf(fontMember.data))
                if #fc == 1 then font = VP.slz.decode(fc[1]) end
            end
            if font then
                local saved = VP.preview.db
                VP.preview.db = db
                local entry = VP.preview.patched(chunks[1], font, 'simple', 'menu')
                VP.preview.db = saved
                if entry.error then error('script ' .. entry.key .. ': ' .. entry.error) end
                if entry.script then
                    m.data = build.reslz(m.data, { entry.script, not fontMember and entry.font or nil })
                    if fontMember and entry.font then fontMember.data = build.reslz(fontMember.data, { entry.font }) end
                    changed = true
                    for _, p in ipairs(entry.problems or {}) do problems[#problems + 1] = p end
                end
            end
        end
    end
    if not changed then return nil, problems end
    return packArchive(members), problems
end

-- A .agx graphics archive: u32 count, u32 archive tag, (u32 tag, u32 size)
-- per entry, then the entries. Scripts (tag 0x003009xx) and fonts
-- (0x003008xx) pair up in order, either first; each is a single SLZ chunk.
-- Same contract as build.room.
function build.agx(file, db)
    if #file < 8 then error('agx archive shorter than its header') end
    local n = u32(file, 0)
    local entries, offset = {}, 8 + 8 * n
    if offset > #file then error('agx entry table (' .. n .. ' entries) runs past the file') end
    for i = 1, n do
        local tag, size = u32(file, 8 * i), u32(file, 8 * i + 4)
        entries[i] = { tag = tag, data = file:sub(offset + 1, offset + size) }
        if #entries[i].data ~= size then error('agx entry ' .. i .. ' runs past the file') end
        offset = offset + size
    end
    local changed, problems = false, {}
    local script, font
    for i, e in ipairs(entries) do
        local hi = e.tag & 0xffffff00
        if hi == 0x00300900 then script = i elseif hi == 0x00300800 then font = i end
        if script and font then
            local function plain(entry)
                local chunks = VP.slz.chunks(build.bufferOf(entry.data))
                if #chunks ~= 1 then error('agx script or font with ' .. #chunks .. ' chunks') end
                return VP.slz.decode(chunks[1])
            end
            -- An entry that is not one SLZ chunk is left as it is: the editor reads
            -- it too, but no translation is rebuilt into it.
            local okS, sc = pcall(plain, entries[script])
            local okF, fc = pcall(plain, entries[font])
            local saved = VP.preview.db
            VP.preview.db = db
            local entry = okS and okF and VP.preview.patched(sc, fc, 'simple') or {}
            VP.preview.db = saved
            if entry.error then error('script ' .. entry.key .. ': ' .. entry.error) end
            if entry.script then
                entries[script].data = build.reslz(entries[script].data, { entry.script })
                if entry.font then entries[font].data = build.reslz(entries[font].data, { entry.font }) end
                changed = true
                for _, p in ipairs(entry.problems or {}) do problems[#problems + 1] = p end
            end
            script, font = nil, nil
        end
    end
    if not changed then return nil, problems end
    local head, body = { w32(n), file:sub(5, 8) }, {}
    for i, e in ipairs(entries) do
        head[#head + 1] = w32(e.tag) .. w32(#e.data)
        body[i] = e.data
    end
    return table.concat(head) .. table.concat(body), problems
end

-- The plain content of file i as an SLZ container's single chunk.
local function singleChunk(member)
    local chunks = VP.slz.chunks(build.bufferOf(member))
    if #chunks ~= 1 then error('expected one SLZ chunk, found ' .. #chunks) end
    return VP.slz.decode(chunks[1])
end

-- A simple script and its font (plain bytes) with the database's translations:
-- the new script, the new font (nil when unchanged) and the problem list, or
-- nil when the database changes nothing.
local function translated(script, font, db, style)
    local saved = VP.preview.db
    VP.preview.db = db
    local entry = VP.preview.patched(script, font, 'simple', style)
    VP.preview.db = saved
    if entry.error then error('script ' .. entry.key .. ': ' .. entry.error) end
    if not entry.script then return nil end
    return entry.script, entry.font, entry.problems or {}
end

-- A .carc archive (world map, Sacred Phase): u32 count, then a u32 per entry
-- with its tag in the top byte and its offset in the rest, then the entries,
-- each one SLZ chunk. The script (tag 2) and its font (tag 1) pair up in order,
-- either first. The game takes each entry's memory from its chunk header, so
-- both can grow. Same contract as build.room.
function build.carc(file, db)
    if #file < 4 then error('carc archive shorter than its header') end
    local n = u32(file, 0)
    if 4 + 4 * n > #file then error('carc entry table (' .. n .. ' entries) runs past the file') end
    local entries = {}
    for i = 1, n do
        local packed = u32(file, 4 * i)
        entries[i] = { tag = packed >> 24, offset = packed & 0xffffff }
    end
    local changed, problems = false, {}
    local script, font
    for i, e in ipairs(entries) do
        local stop = entries[i + 1] and entries[i + 1].offset or #file
        if e.offset < 4 + 4 * n or stop < e.offset or stop > #file then error('carc entry ' .. i .. ' runs past the file') end
        e.data = file:sub(e.offset + 1, stop)
        if e.tag == 2 and script or e.tag == 1 and font then error('carc entry ' .. i .. ': two scripts or two fonts in a row') end
        if e.tag == 2 then script = e elseif e.tag == 1 then font = e end
        if script and font then
            local text, glyphs, p = translated(singleChunk(script.data), singleChunk(font.data), db, 'secondary')
            if text then
                script.data = build.reslz(script.data, { text })
                if glyphs then font.data = build.reslz(font.data, { glyphs }) end
                changed = true
                for _, s in ipairs(p) do problems[#problems + 1] = s end
            end
            script, font = nil, nil
        end
    end
    if not changed then return nil, problems end
    -- The last entry runs to the end of the file's last sector: keep its chunk only.
    local last = entries[n]
    if #last.data < 16 or not VP.slz.signatures[u32(last.data, 0)] or u32(last.data, 12) ~= 0 then
        error('the last carc entry is not one SLZ chunk')
    end
    last.data = last.data:sub(1, align4(16 + u32(last.data, 4)))
    local head, body, offset = { w32(n) }, {}, 4 + 4 * n
    for i, e in ipairs(entries) do
        if offset > 0xffffff then error('carc entry ' .. i .. ' is past what an offset reaches') end
        head[#head + 1] = w32(e.tag << 24 | offset)
        body[i] = e.data
        offset = offset + #e.data
    end
    return table.concat(head) .. table.concat(body), problems
end

-- A .script file: an SLZ container whose two chunks are the script and its font.
-- Same contract as build.room.
function build.cscript(file, db)
    local chunks = VP.slz.chunks(build.bufferOf(file))
    if #chunks ~= 2 then error('script file with ' .. #chunks .. ' chunks') end
    local text, glyphs, problems = translated(VP.slz.decode(chunks[1]), VP.slz.decode(chunks[2]), db, 'primary')
    if not text then return nil, {} end
    return build.reslz(file, { text, glyphs }), problems
end

-- An IPS patch applied to data: 'PATCH', records (3-byte offset, 2-byte size
-- and the bytes; size 0 is a run of 2-byte length and a fill byte), 'EOF'.
-- A record past the end of data is an error: the patch is for another file.
function build.ips(data, patch)
    if patch:sub(1, 5) ~= 'PATCH' then error('not an IPS patch') end
    local buf = ffi.new('uint8_t[?]', #data)
    ffi.copy(buf, data, #data)
    local pos, records = 6, 0
    local function be(n)
        local v = 0
        for k = 0, n - 1 do v = v * 256 + patch:byte(pos + k) end
        pos = pos + n
        return v
    end
    while patch:sub(pos, pos + 2) ~= 'EOF' do
        local offset, size = be(3), be(2)
        local bytes
        if size == 0 then
            local run = be(2)
            bytes = string.rep(patch:sub(pos, pos), run)
            pos = pos + 1
        else
            bytes = patch:sub(pos, pos + size - 1)
            if #bytes ~= size then error('IPS record ' .. records + 1 .. ' is cut short') end
            pos = pos + size
        end
        if offset + #bytes > #data then error(string.format('IPS record %d writes past the file (%x + %d > %d)', records + 1, offset, #bytes, #data)) end
        ffi.copy(buf + offset, bytes, #bytes)
        records = records + 1
    end
    return ffi.string(buf, #data), records
end

-- The title menu's files from the original translation work: an IPS patch
-- for index 1 (the main overlay: it moves menu items and carries two code
-- changes) and the replacement menu texture for index 7. They are game
-- data, so they ship in the release zip under main-menu/ and never in the
-- repository. Returns the two files, or nil when the zip does not carry them.
build.menuIndexes = { ips = 1, tim = 7 }
function build.menuFiles()
    local ips, tim = VP.readFile('main-menu/00001.ips'), VP.readFile('main-menu/00007.tim')
    if ips and tim then return { ips = ips, tim = tim } end
end

local function bcd(v) return math.floor(v / 10) * 16 + v % 10 end

-- Writes entry i of the index into the 13 index sectors (a string), keeping
-- the scrambling: each byte is XORed with the key bytes stored at the end of
-- its table, which no room entry reaches, so the keys stay as they were.
local function setEntry(index, i, lba, size)
    local locsLen = VP.constants.indexCount * 4
    local sizeBase = locsLen
    local lk, sk = VP.constants.indexLocsKeySize, VP.constants.indexSizeKeySize
    if i * 4 + 3 >= locsLen - lk or i >= VP.constants.indexCount - sk then error('index entry ' .. i .. ' overlaps the keys') end
    if size >= 65536 then error('entry ' .. i .. ' is too large for the index') end
    local a = lba + 150
    local m, s, f = math.floor(a / 4500), math.floor(a / 75) % 60, a % 75
    local plain = { bcd(m), bcd(s), bcd(f), size >> 8 }
    local bytes = ffi.new('uint8_t[?]', #index)
    ffi.copy(bytes, index, #index)
    for j = 0, 3 do
        bytes[i * 4 + j] = plain[j + 1] ~ bytes[locsLen - lk + (i * 4 + j) % lk]
    end
    bytes[sizeBase + i] = (size & 0xff) ~ bytes[sizeBase + VP.constants.indexCount - sk + i % sk]
    return ffi.string(bytes, #index)
end


-- Gives each rebuilt file ({ i, data }, or { i, file, size }) its lba and size: the first space
-- among those the originals leave that holds it, in index order, or the next
-- sectors from binEnd on. Neighbouring originals make one space. Returns the
-- files and the first sector after them.
local function place(files, entries, binEnd)
    local spaces = {}
    for _, f in ipairs(files) do spaces[#spaces + 1] = { lba = entries[f.i].lba, size = entries[f.i].size } end
    table.sort(spaces, function(a, b) return a.lba < b.lba end)
    local merged = {}
    for _, s in ipairs(spaces) do
        local last = merged[#merged]
        if last and s.lba == last.lba + last.size then
            last.size = last.size + s.size
        else
            merged[#merged + 1] = s
        end
    end
    local placed, next = {}, binEnd
    for _, f in ipairs(files) do
        f.size = f.size or sectors(#f.data)
        for _, s in ipairs(merged) do
            if s.size >= f.size then
                f.lba = s.lba
                s.lba, s.size = s.lba + f.size, s.size - f.size
                break
            end
        end
        if not f.lba then f.lba, next = next, next + f.size end
        placed[#placed + 1] = f
    end
    return placed, next
end

-- With both discs in one image there is no disc to change: the wait for the
-- lid to open and close returns at once, and the wait for the drive to be
-- ready no longer needs the motor to spin down first. Address, retail word,
-- new word, in SLUS_011.56.
build.noDiscChange = {
    { 0x80011f8c, 0x1040fff9, 0 },
    { 0x80011fa0, 0x1040fffc, 0 },
    { 0x80011fb4, 0x1440fff8, 0x00001021 },
    { 0x80012020, 0x1040fff1, 0 },
}

-- A PS-X EXE (a string) with a list of { address, old word, new word } applied.
function build.patchExe(exe, patches)
    local base = u32(exe, 0x18)
    for _, p in ipairs(patches) do
        local off = p[1] - base + 0x800
        if u32(exe, off) ~= p[2] then error(string.format('the executable holds %08x at %08x, not %08x', u32(exe, off), p[1], p[2])) end
        exe = exe:sub(1, off) .. w32(p[3]) .. exe:sub(off + 5)
    end
    return exe
end

-- The files USA disc 2 has and entries (disc 1's index) lacks, in index order:
-- { i, lba, size }.
local function onlyOnDisc2(disc2, entries)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD2 = { iso = disc2 } }, JP = {} }
    readIndex()
    local files = {}
    for i = 1, VP.constants.indexCount - 1 do
        local e = VP.globals.index.entries[i]
        if e and e.size > 0 and not (entries[i] and entries[i].size > 0) then
            files[#files + 1] = { i = i, lba = e.lba, size = e.size }
        end
    end
    return files
end

-- Builds the disc. Returns true, the number of rooms rebuilt, a line on the
-- size of the image and its sectors, or nil and an error. report (optional) is called with one
-- line per rebuilt room and per menu file. options.menu overrides
-- build.menuFiles() ({ips=, tim=}, or false for no menu change);
-- options.disc2 is USA disc 2 (PCSX.openIso), for one image of both discs;
-- options.voices is the two Japanese discs, { disc 1, disc 2 }, whose voices take
-- the place of the English ones (undub.lua);
-- options.limit is the most sectors the image may have; without it, the report says
-- when it is too long;
-- options.step is called with the share done, 0 to 1, after each file that was
-- rebuilt, and once with 1 before the image is written. It can yield.
function build.disc(iso, db, out, report, options)
    report = report or function() end
    local step = options and options.step or function() end
    local disc = VP.vfs.identify(iso)
    if not disc or disc.region ~= 'US' or disc.disc ~= 1 then return nil, 'not Valkyrie Profile USA disc 1' end
    local disc2 = options and options.disc2
    if disc2 then
        local d = VP.vfs.identify(disc2)
        if not d or d.region ~= 'US' or d.disc ~= 2 then return nil, 'the second disc is not Valkyrie Profile USA disc 2' end
    end
    local voices = { files = {}, archives = {}, expected = {} }
    if options and options.voices then
        for n = 1, 2 do
            local d = VP.vfs.identify(options.voices[n])
            if not d or d.region ~= 'JP' or d.disc ~= n then return nil, 'not Valkyrie Profile Japan disc ' .. n end
        end
        voices = VP.undub.voices(options.voices)
    end
    local function lacksVoice(i) return voices.expected[i] and not voices.files[i] and not voices.archives[i] end
    local function voiceFile(v) return v.iso:open(v.lba, v.size * SECTOR, 'M2_FORM1') end
    local function withVoices(i, bytes)
        return VP.undub.merge(i, bytes, tostring(voiceFile(voices.archives[i]):read(voices.archives[i].size * SECTOR)))
    end
    local reader = iso:createReader()
    local binFile = reader:open('VALKYRIE.BIN;1')
    if binFile:failed() then return nil, 'no VALKYRIE.BIN on this disc' end
    local binSectors = sectors(binFile:size())
    binFile:close()
    local binEnd = 150 + binSectors

    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = iso } }, JP = {} }
    readIndex()
    local index = tostring(iso:open(150, INDEX_SECTORS * SECTOR, 'M2_FORM1'):read(INDEX_SECTORS * SECTOR))

    -- Rooms whose archive the database changes, in index order.
    local rebuilt = {}
    for i = 1, VP.constants.indexCount - 1 do
        local entry = VP.globals.index.entries[i]
        local info = VP.globals.filemap[i]
        local kind = info and ((info.ftype == 'arcroom' and (info.ext == 'arm' or info.ext == 'sarc') and info.ext)
            or (info.ftype == 'arcgfx' and info.ext == 'agx' and 'agx') or (info.ftype == 'carc' and 'carc')
            or (info.ftype == 'cscript' and 'cscript'))
        if entry and kind then
            local file = tostring(iso:open(entry.lba, entry.size * SECTOR, 'M2_FORM1'):read(entry.size * SECTOR))
            local rebuild = kind == 'arm' and build.room or build[kind]
            local okR, bytes, problems = pcall(rebuild, file, db)
            if not okR then return nil, string.format('%s %d: %s', kind == 'arm' and 'room' or kind, i, tostring(bytes)) end
            if voices.archives[i] then bytes = withVoices(i, bytes or file) end
            if bytes then
                rebuilt[#rebuilt + 1] = { i = i, data = bytes, what = (kind == 'arm' and 'room' or kind) .. ' ' .. i,
                    note = string.format(', %d fit problem(s)', #problems) }
                step(i / VP.constants.indexCount)
            end
        end
    end

    local roomCount = #rebuilt
    -- The title menu, when the menu files are at hand: index 1 patched and
    -- index 7 replaced, each re-encoded as SLZ2 and placed like a room.
    local menu = options and options.menu
    if menu == nil then menu = build.menuFiles() end
    if menu then
        for _, kind in ipairs({ 'ips', 'tim' }) do
            local i = build.menuIndexes[kind]
            local entry = VP.globals.index.entries[i]
            local file = tostring(iso:open(entry.lba, entry.size * SECTOR, 'M2_FORM1'):read(entry.size * SECTOR))
            local plain, records = singleChunk(file), 0
            if kind == 'ips' then plain, records = build.ips(plain, menu.ips) else plain = menu.tim end
            rebuilt[#rebuilt + 1] = { i = i, data = build.reslz(file, { plain }),
                what = string.format('menu file %d (%s)', i, kind == 'ips' and records .. ' IPS record(s)' or 'replacement texture'), note = '' }
        end
    end

    local placed, next = place(rebuilt, VP.globals.index.entries, binEnd)
    for _, f in ipairs(rebuilt) do
        index = setEntry(index, f.i, f.lba, f.size)
        report(string.format('%s: %d -> %d sectors at LBA %d%s', f.what, VP.globals.index.entries[f.i].size, f.size, f.lba, f.note))
    end
    local summary = string.format('%d file(s) rebuilt, %d sector(s) after the original data', #rebuilt, next - binEnd)

    -- The voices only go where voices were, and then after the rooms.
    local spoken, missing = {}, nil
    for i, entry in pairs(VP.globals.index.entries) do
        if entry.size > 0 and lacksVoice(i) then missing = i end
        local voice = entry.size > 0 and voices.files[i]
        if voice then spoken[#spoken + 1] = { i = i, file = voiceFile(voice), size = voice.size } end
    end
    if missing then return nil, 'the Japanese discs have no voice for file ' .. missing end
    table.sort(spoken, function(a, b) return a.i < b.i end)
    local voiceCount, first = #spoken, next
    spoken, next = place(spoken, VP.globals.index.entries, next)
    for _, f in ipairs(spoken) do
        index = setEntry(index, f.i, f.lba, f.size)
        placed[#placed + 1] = f
    end
    local voiceSectors = next - first

    -- Disc 2 is read after everything else: its index replaces disc 1's.
    if disc2 then
        local entries, isos = VP.globals.index.entries, VP.globals.isos
        local okF, files = pcall(onlyOnDisc2, disc2, entries)
        VP.globals.index.entries, VP.globals.isos = entries, isos
        if not okF then return nil, 'disc 2: ' .. tostring(files) end
        local first = next
        for _, f in ipairs(files) do
            if lacksVoice(f.i) then return nil, 'the Japanese discs have no voice for file ' .. f.i end
            local voice = voices.files[f.i]
            f.file = disc2:open(f.lba, f.size * SECTOR, 'M2_FORM1')
            if voice then
                f.file, f.size, voiceCount = voiceFile(voice), voice.size, voiceCount + 1
            elseif voices.archives[f.i] then
                f.data = withVoices(f.i, tostring(f.file:read(f.size * SECTOR)))
                f.file, f.size = nil, sectors(#f.data)
            end
            f.lba, next = next, next + f.size
            index = setEntry(index, f.i, f.lba, f.size)
            placed[#placed + 1] = f
        end
        summary = summary .. string.format('; disc 2: %d files, %d sectors', #files, next - first)
    end
    if options and options.voices then
        summary = summary .. string.format('; %d Japanese voices, %d sectors of them after the rooms', voiceCount, voiceSectors)
    end
    local length = next + TAIL_PAD
    summary = summary .. string.format('; image: %d sectors, %d:%02d%s', length, math.floor(length / 4500), math.floor(length / 75) % 60,
        length > 360000 and ', too long for an 80-minute disc' or length > 333000 and ', needs an 80-minute disc' or '')

    if options and options.limit and length > options.limit then
        return nil, string.format('the image would have %d sectors, and a disc has %d', length, options.limit)
    end

    local builder = PCSX.isoBuilder(out)
    if builder:failed() then return nil, 'cannot write the output file' end
    builder:writeLicense(iso:open(0, 16 * 2352, 'RAW'))
    local pvd = tostring(iso:open(16, SECTOR, 'M2_FORM1'):read(SECTOR))
    local fields = {
        { 'SystemIdent', 8, 32 }, { 'VolumeIdent', 40, 32 }, { 'VolSetIdent', 190, 128 },
        { 'PublisherIdent', 318, 128 }, { 'DataPreparerIdent', 446, 128 }, { 'ApplicationIdent', 574, 128 },
    }
    for _, f in ipairs(fields) do
        builder['set' .. f[1]](builder, (pvd:sub(f[2] + 1, f[2] + f[3]):gsub(' +$', '')))
    end
    -- Dates of the root directory's records, to copy onto the new ones.
    local dates = {}
    local rootDir = tostring(iso:open(u32(pvd, 158), SECTOR, 'M2_FORM1'):read(SECTOR))
    local pos = 0
    while pos < SECTOR and rootDir:byte(pos + 1) > 0 do
        local len, nameLen = rootDir:byte(pos + 1), rootDir:byte(pos + 33)
        local name = rootDir:sub(pos + 34, pos + 33 + nameLen):gsub(';1$', '')
        local d = { rootDir:byte(pos + 19, pos + 25) }
        if d[7] >= 128 then d[7] = d[7] - 256 end
        dates[name] = d
        pos = pos + len
    end
    local function dated(node, name)
        if dates[name] then node:setDate(unpack(dates[name])) end
        return node
    end
    local root = builder:createRoot(1)
    for _, name in ipairs({ 'SYSTEM.CNF', disc.exe }) do
        local file = reader:open(name .. ';1')
        if disc2 and name == disc.exe then
            file = build.bufferOf(build.patchExe(tostring(file:read(file:size())), build.noDiscChange))
        end
        dated(builder:createFile(root, name, file), name)
    end
    -- VALKYRIE.BIN itself holds the index; its declared size covers the copied
    -- data area and the rebuilt rooms after it.
    local bin = dated(builder:createFile(root, 'VALKYRIE.BIN', build.bufferOf(index)), 'VALKYRIE.BIN')
    bin:setAnchorLBA(150)
    bin:setDeclaredSize((next - 150) * SECTOR)
    local function at(lba, name, file)
        local node = builder:createFile(root, name, file)
        node:setAnchorLBA(lba)
        node:setSkip(true)
    end
    -- The original data, around the files written over it.
    table.sort(placed, function(a, b) return a.lba < b.lba end)
    local from = 150 + INDEX_SECTORS
    local function original(upTo)
        upTo = math.min(upTo, binEnd)
        if upTo > from then at(from, string.format('D%06d', from), iso:open(from, (upTo - from) * SECTOR, 'M2_FORM1')) end
    end
    for _, f in ipairs(placed) do
        original(f.lba)
        at(f.lba, string.format('F%06d', f.lba), f.file or build.bufferOf(f.data))
        from = f.lba + f.size
    end
    original(binEnd)
    step(1)
    -- With more than one thread the builder holds the whole image in memory.
    local err = builder:close(1)
    if builder:failed() or (err and err ~= '') then return nil, err or 'build failed' end
    -- Landing zone past the end of the volume for the drive's seeks.
    local blank = string.rep('\0', SECTOR)
    for _ = 1, TAIL_PAD do builder:writeSector(blank) end
    return true, roomCount, summary, length
end

-- Writes path (a .bin) and a .cue beside it. Returns a line saying what was
-- written, or nil and an error.
function build.write(iso, db, path, report, options)
    local out = Support.File.open(path, 'TRUNCATE')
    if out:failed() then return nil, 'cannot write ' .. path end
    local okD, ok, n, summary, length = pcall(build.disc, iso, db, out, report, options)
    out:close()
    if not okD then ok, n = nil, ok end
    if not ok then return nil, 'build failed: ' .. tostring(n) end
    -- The builder doesn't say when the disk is full.
    local written = io.open(path, 'rb')
    local size = written and written:seek('end')
    if written then written:seek('set', (length - 1) * 2352) end
    local last = written and written:read(12)
    if written then written:close() end
    if size ~= length * 2352 or last ~= '\0' .. ('\255'):rep(10) .. '\0' then
        return nil, 'not all of the image could be written, is there room for it?'
    end
    local name = path:match('[^/\\]+$')
    local cuePath = path:gsub('%.[^./\\]*$', '') .. '.cue'
    local cue = io.open(cuePath, 'w')
    if not cue then return nil, 'cannot write ' .. cuePath end
    cue:write('FILE "' .. name .. '" BINARY\r\n  TRACK 01 MODE2/2352\r\n    INDEX 01 00:00:00\r\n')
    cue:close()
    return string.format('wrote %s and %s, %d room(s) rebuilt; %s', path, cuePath, n, summary), n
end
