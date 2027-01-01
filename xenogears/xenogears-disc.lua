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
-- carries a copy of both, at 0x804 and 0x8804.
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

return D
