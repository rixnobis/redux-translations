-- The ISO9660 side of copying a disc file by file through PCSX.isoBuilder:
-- the directory records off an Iso, and the volume's license and identifiers.

local reader = require 'reader'
local u8, s8, u32 = reader.u8, reader.s8, reader.u32

local I = {}

local SECTOR = 2048

-- ISO9660 directory flags, and the XA attribute bits for Form 2 sectors.
I.FLAG_HIDDEN, I.FLAG_DIR = 0x01, 0x02
I.XA_FORM2, I.XA_INTERLEAVED = 0x1000, 0x2000

-- ISO9660 directory records off an Iso, with the XA attribute word.
function I.readDir(iso, lba, size)
    local data = tostring(iso:open(lba, size, 'M2_FORM1'):read(size))
    local entries, pos = {}, 0
    while pos < #data do
        local len = u8(data, pos)
        if len == 0 then
            -- Records never cross a sector: a zero length means skip to the next one.
            pos = pos - pos % SECTOR + SECTOR
        else
            local nameLen = u8(data, pos + 32)
            local name = data:sub(pos + 34, pos + 33 + nameLen)
            if name ~= '\0' and name ~= '\1' then
                -- The system use area follows the name, padded to an even offset.
                local su = pos + 33 + nameLen + ((nameLen + 1) & 1)
                local e = {
                    name = name:gsub(';1$', ''),
                    lba = u32(data, pos + 2),
                    size = u32(data, pos + 10),
                    -- Years since 1900, month, day, hour, minute, second, then the
                    -- signed GMT offset in 15-minute steps.
                    date = { u8(data, pos + 18), u8(data, pos + 19), u8(data, pos + 20), u8(data, pos + 21),
                             u8(data, pos + 22), u8(data, pos + 23), s8(data, pos + 24) },
                    flags = u8(data, pos + 25),
                }
                -- The XA extension: big-endian attributes, then the 'XA' signature.
                if su + 14 <= pos + len and data:sub(su + 7, su + 8) == 'XA' then
                    e.xa = u8(data, su + 4) << 8 | u8(data, su + 5)
                end
                e.isDir = (e.flags & I.FLAG_DIR) ~= 0
                entries[#entries + 1] = e
            end
            pos = pos + len
        end
    end
    return entries
end

local PVD_FIELDS = {
    { 'SystemIdent', 8, 32 }, { 'VolumeIdent', 40, 32 }, { 'VolSetIdent', 190, 128 },
    { 'PublisherIdent', 318, 128 }, { 'DataPreparerIdent', 446, 128 }, { 'ApplicationIdent', 574, 128 },
    { 'CopyrightFileIdent', 702, 37 }, { 'AbstractFileIdent', 739, 37 }, { 'BibliographicFileIdent', 776, 37 },
}

-- Give a fresh builder the Iso's license sectors and the identifiers of its
-- primary volume descriptor. Returns the root directory's LBA and size.
function I.copyVolumeHeader(builder, iso)
    builder:writeLicense(iso:open(0, 16 * 2352, 'RAW'))
    local pvd = tostring(iso:open(16, SECTOR, 'M2_FORM1'):read(SECTOR))
    for _, f in ipairs(PVD_FIELDS) do
        builder['set' .. f[1]](builder, (pvd:sub(f[2] + 1, f[2] + f[3]):gsub(' +$', '')))
    end
    return u32(pvd, 158), u32(pvd, 166)
end

return I
