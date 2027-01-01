-- The disc half of the Xenogears example: reads the game's own file table and
-- the rooms it lists.
--
--   local disc = assert(require('xenogears-disc').open(PCSX.getCurrentIso()))
--   local text = disc:readText(1)          -- unpacked, for xenogears.lua
--
-- The ISO9660 directory names two files, SYSTEM.CNF and the executable. All
-- others are in a table at sector 24: seven bytes per entry, a 24-bit sector
-- and a signed 32-bit size in bytes. Sector 40 has the number of the first
-- entry of each directory, as 16-bit numbers counting from one. The executable
-- carries a copy of both, at 0x804 and 0x8804, and that is the one the game uses.
--
-- A negative size opens a subdirectory and is minus the number of its files.
-- Directory 4 is the field; its rooms are the 1460 files behind the entry with
-- size -1460, two per room: the room file, then its images.

local reader = require 'reader'
local X = require 'xenogears'

local D = {}

D.SLUS = { ['SLUS_006.64;1'] = 1, ['SLUS_006.69;1'] = 2 }
D.TABLE_SECTOR, D.TABLE_SECTORS, D.DIRECTORY_SECTOR = 24, 16, 40
D.FIELD_DIRECTORY, D.ROOM_COUNT = 4, 730

-- Flag bits lowest first, a set bit for a match. A match is the low byte of the
-- distance, then the length minus 3 in the high nibble over the rest of it.
local lzss = PCSX.Compression.schema {
    name = 'Xenogears',
    control = { unit = 1, perGroup = 8, lsbFirst = true, oneMeans = 'token' },
    window = { base = 'relative', maxDist = 0xfff },
    productions = {
        {
            bytes = 2,
            match = {
                len = { at = { 1, 0xf0, -4 }, bias = 3 },
                dist = { at = { { 0, 0xff, 0 }, { 1, 0x0f, 8 } } },
            },
        },
    },
}

local Disc = {}
Disc.__index = Disc

local function readSectors(iso, sector, size)
    local f = iso:open(sector, size, 'M2_FORM1')
    local s = tostring(f:read(size))
    f:close()
    return s
end

-- Entry `i` of the file table, counting from one as the game does.
function Disc:entry(i)
    local o = (i - 1) * 7
    return reader.u32(self.table, o) & 0xffffff, reader.s32(self.table, o + 3)
end

-- `iso` is a Redux Iso object, such as PCSX.getCurrentIso(). Returns a Disc,
-- or nil and a message when this is not a Xenogears (USA) disc.
function D.open(iso)
    if not iso or iso:failed() then return nil, 'no disc loaded' end
    local files = iso:createReader()
    local cd
    for name, n in pairs(D.SLUS) do
        local f = files:open(name)
        if not f:failed() then cd = n end
        f:close()
    end
    if not cd then return nil, 'not a Xenogears (USA) disc' end
    local self = setmetatable({ iso = iso, cd = cd, rooms = {} }, Disc)
    self.table = readSectors(iso, D.TABLE_SECTOR, D.TABLE_SECTORS * 2048)
    self.directories = readSectors(iso, D.DIRECTORY_SECTOR, 2048)
    local first = reader.s16(self.directories, D.FIELD_DIRECTORY * 2)
    for i = first, first + 1000 do
        local _, size = self:entry(i)
        if size == -2 * D.ROOM_COUNT then self.firstRoom = i + 1 break end
    end
    if not self.firstRoom then return nil, 'no room directory in the file table' end
    for i = 0, D.ROOM_COUNT - 1 do
        local entry = self.firstRoom + i * 2
        local sector, size = self:entry(entry)
        -- Each disc has a 24-byte placeholder for the rooms only the other has.
        self.rooms[i] = { entry = entry, sector = sector, size = size, present = size > X.HEADER }
    end
    return self
end

-- Part `i` (0..8) of a room, unpacked, and the bytes it takes packed.
function Disc:readPart(room, i)
    local r = self.rooms[room]
    if not r.present then return nil, 'this room is on the other disc' end
    local f = self.iso:open(r.sector, r.size, 'M2_FORM1')
    local offset, size = X.part(tostring(f:readAt(X.HEADER, 0)), i)
    local stop = r.size
    if i + 1 < X.PARTS then stop = X.part(tostring(f:readAt(X.HEADER, 0)), i + 1) end
    -- The word in front of the packed bytes is where the game's unpacker stops.
    -- It is up to seven bytes past the real size, which the header has.
    local packed = tostring(f:readAt(stop - offset, offset))
    f:close()
    if size == 0 then return '', #packed end
    return lzss:decode(packed:sub(5), size), #packed
end

function Disc:readText(room) return self:readPart(room, X.TEXT_PART) end

-- The files outside the rooms with text in the rooms' format, by directory and
-- file number. `packed` is the whole file, `parts` the entries of an archive.
-- Some have copies elsewhere, which a translation has to change as well.
D.OTHER_TEXTS = {
    { name = 'Names', directory = 1, file = 7, packed = true },
    { name = 'Names in battle', directory = 18, file = 4 },
    { name = 'Places', directory = 36, file = 44, packed = true, parts = { 6 } },
    { name = 'Menus', directory = 16, file = 1, parts = { 3 } },
    { name = 'Menus', directory = 16, file = 2 },
    { name = 'Effects', directory = 12, file = 3, parts = { 15, 37 } },
    { name = 'Abilities', directory = 33, file = 1, single = true },
    { name = 'Abilities', directory = 35, file = 2, single = true },
    { name = 'Abilities', directory = 35, file = 3, single = true },
    { name = 'Battle dialogue', directory = 32, file = 2 },
    { name = 'Battle arena', directory = 48, file = 3, packed = true, parts = { 0 } },
}

-- File `i` of a directory, counting from one.
function Disc:readFile(directory, i)
    local sector, size = self:entry(reader.s16(self.directories, directory * 2) + i - 1)
    return readSectors(self.iso, sector, size)
end

-- The enemies: every second file of directory 13, its text at the offset in byte
-- 48 and up to the end. The names are strings 1 to 8. Unlike everywhere else,
-- the box of a string is the one in front of its own; `script` has them together.
D.ENEMY_DIRECTORY, D.ENEMY_TEXT = 13, 48

-- An entry is packed if the number in front of it is where unpacking ends. The
-- unused flags at the end read on into what follows, so zeros follow here.
local function unpackEntry(s)
    if #s <= 8 then return nil end
    local stop = reader.u32(s, 0)
    if stop == 0 or stop > 0x100000 then return nil end
    local ok, plain = pcall(lzss.decode, lzss, s:sub(5) .. string.rep('\0', 8), stop)
    return ok and #plain == stop and plain or nil
end

-- The battling game of the arena is code with its text in it, in ASCII.
D.ARENA = { name = 'Battling', directory = 1, file = 13, from = 0xd8, stop = 0xb00 }

-- Pictures with words in them: TIMs, in an unpacked file or archive entry, `at`
-- its start. 16-1 is on the disc again as 36-38.
D.PICTURES = {
    { name = 'Menu words', directory = 16, file = 1, part = 1, at = 0x5498 },
    { name = 'Gear and Walk', directory = 16, file = 1, part = 1, at = 0x6180 },
    { name = 'Memory card', directory = 16, file = 1, part = 1, at = 0x9420 },
    { name = 'Menu letters', directory = 16, file = 1, part = 1, at = 0x2fd0 },
    { name = 'Battle letters', directory = 18, file = 2, part = 2, at = 0xe64 },
    { name = 'Battling letters', directory = 48, file = 5, at = 0x5198 },
    { name = 'Battling, analog mode', directory = 48, file = 5, at = 0x47d14 },
    { name = 'Opening credits', directory = 4, file = 172 },
    { name = 'The end', directory = 4, file = 2129 },
    { name = 'Project Noah', directory = 4, file = 2130 },
}

-- Every text of OTHER_TEXTS and the enemies: a name, where it is, its strings,
-- and its bytes. `shifted` texts go through X.shiftBoxes(script, -1) before
-- X.buildScript.
function Disc:otherTexts()
    local found = {}
    for _, t in ipairs(D.OTHER_TEXTS) do
        local data = self:readFile(t.directory, t.file)
        local where = string.format('%d-%d', t.directory, t.file)
        local function add(bytes, part)
            local script = X.isScript(bytes) and X.parseScript(bytes)
            if script then
                found[#found + 1] = { name = t.name, where = where .. (part and '-' .. part or ''), script = script, bytes = bytes }
            end
            return script
        end
        if t.packed then data = assert(unpackEntry(data), where .. ' does not unpack') end
        if t.single then
            add(data)
        else
            local entries = assert(X.entries(data), where .. ' is not an archive')
            local wanted = {}
            for _, part in ipairs(t.parts or {}) do wanted[part] = true end
            for i, e in ipairs(entries) do
                local bytes = data:sub(e.offset + 1, e.offset + e.size)
                if (not t.parts or wanted[i - 1]) and not add(bytes, i - 1) then
                    bytes = unpackEntry(bytes)
                    if bytes then add(bytes, i - 1) end
                end
            end
        end
    end
    local _, files = self:entry(reader.s16(self.directories, D.ENEMY_DIRECTORY * 2))
    for i = 2, -files, 2 do
        local data = self:readFile(D.ENEMY_DIRECTORY, i)
        local bytes = data:sub(reader.u16(data, D.ENEMY_TEXT) + 1)
        assert(X.isScript(bytes), 'enemy file ' .. i .. ' has no text')
        found[#found + 1] = {
            name = 'Enemies', where = string.format('%d-%d', D.ENEMY_DIRECTORY, i), shifted = true,
            script = X.shiftBoxes(X.parseScript(bytes)), bytes = bytes,
        }
    end
    return found
end

-- The unpacked arena code and its strings, for X.plainToView.
function Disc:arena()
    local a = D.ARENA
    local code = assert(unpackEntry(self:readFile(a.directory, a.file)), 'the arena does not unpack')
    return code, X.plainStrings(code, a.from, a.stop)
end

-- The PICTURES: a name, where it is, and the bytes from the TIM's start.
function Disc:pictures()
    local found = {}
    for i, p in ipairs(D.PICTURES) do
        local data = self:readFile(p.directory, p.file)
        local where = string.format('%d-%d', p.directory, p.file)
        if p.part then
            local e = assert(X.entries(data), where .. ' is not an archive')[p.part + 1]
            data = data:sub(e.offset + 1, e.offset + e.size)
            where = where .. '-' .. p.part
        end
        if p.at then
            data = assert(unpackEntry(data), where .. ' does not unpack')
            where = string.format('%s-%x', where, p.at)
        end
        data = data:sub((p.at or 0) + 1)
        -- Each of a TIM's two blocks, palette and pixels, starts with its size.
        assert(reader.u32(data, 0) == 0x10 and reader.u32(data, 4) & 8 ~= 0, where .. ' is not a TIM with a palette')
        local pixels = 8 + reader.u32(data, 8)
        found[i] = { name = p.name, where = where, bytes = data:sub(1, pixels + reader.u32(data, pixels)) }
    end
    return found
end

return D
