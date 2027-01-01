-- The Japanese voices. Most spoken lines are a file of their own in the index, and
-- the Japanese discs have the same lines under other numbers. The voices of some
-- enemies, and of one scene, are members of the archives of these enemies and
-- rooms. VP.undub pairs them, for build.disc to put the Japanese ones in the image.
--
-- The pairs come from the original translation work, with the lines added that are
-- only on disc 2, the battle voices 1492 to 1499 and the ones in archives. Where a file has a
-- sound header, both of a pair have the same bytes 12 to 17 in it. Music and the
-- sound of the videos aren't in the list.

VP.undub = VP.undub or {}
local undub = VP.undub

-- First and last USA index, and what to add for the Japanese one.
undub.ranges = {
    { 9, 347, 0 }, { 348, 349, 16 }, { 350, 351, 32 }, { 352, 357, 44 }, { 358, 359, 62 }, { 360, 909, 66 },
    { 910, 911, 74 }, { 912, 922, 85 }, { 923, 968, 104 }, { 969, 969, 108 }, { 970, 970, 113 }, { 971, 971, 114 },
    { 972, 1020, 123 }, { 1492, 1499, 123 }, { 1526, 1637, 123 }, { 1662, 1687, 123 }, { 1705, 1805, 123 }, { 1811, 1823, 123 },
    { 1826, 1837, 123 }, { 1840, 1852, 123 }, { 1855, 1866, 123 }, { 1869, 1880, 123 }, { 1883, 1894, 123 },
    { 1897, 1908, 123 }, { 1911, 1923, 123 }, { 1926, 1938, 123 }, { 1941, 1953, 123 }, { 1956, 1967, 123 },
    { 1970, 1982, 123 }, { 1985, 1985, 123 }, { 2018, 2172, 123 }, { 2320, 3298, 123 },
}

-- The archives with voices in them, by USA index: what to add for the Japanese
-- one, and which members are voices, by the high bits of their tag.
undub.archives = {}
for _, i in ipairs({ 1101, 1104, 1105, 1110, 1111, 1112, 1114, 1115, 1116, 1351, 1352, 1353, 1354, 1386, 1387, 1388,
    1389, 1390, 1391, 1429, 1432, 1434, 1435 }) do
    undub.archives[i] = { add = 123, shift = 8, tag = 0x7018 }
end
for _, i in ipairs({ 4583, 4584 }) do undub.archives[i] = { add = 117, shift = 0, tag = 0x17 } end

-- The voices on the two Japanese discs, by USA index: { iso, lba, size }, and the
-- archives the same way; expected has the index of everything that should be there. A file that is on both discs is taken from the first.
-- Japanese v1.0, v1.1 and v1.2 have the same voices.
function undub.voices(discs)
    local entries, isos = VP.globals.index.entries, VP.globals.isos
    local ok, found = pcall(function()
        local found = { files = {}, archives = {}, expected = {} }
        for n = 2, 1, -1 do
            VP.globals.index.entries = {}
            VP.globals.isos = { US = { CD1 = { iso = discs[n] } }, JP = {} }
            readIndex()
            for _, r in ipairs(undub.ranges) do
                for i = r[1], r[2] do
                    found.expected[i] = true
                    local e = VP.globals.index.entries[i + r[3]]
                    if e and e.size > 0 then found.files[i] = { iso = discs[n], lba = e.lba, size = e.size } end
                end
            end
            for i, a in pairs(undub.archives) do
                found.expected[i] = true
                local e = VP.globals.index.entries[i + a.add]
                if e and e.size > 0 then found.archives[i] = { iso = discs[n], lba = e.lba, size = e.size } end
            end
        end
        return found
    end)
    VP.globals.index.entries, VP.globals.isos = entries, isos
    if not ok then error(found, 0) end
    return found
end

-- The members of an archive: u32 count, u32 tag, then (u32 tag, u32 size) for each,
-- then their bytes.
local function members(file)
    local function u32(at)
        local a, b, c, d = file:byte(at + 1, at + 4)
        return a + b * 256 + c * 65536 + d * 16777216
    end
    local list, n = {}, u32(0)
    local offset = 8 + 8 * n
    for i = 1, n do
        local size = u32(8 * i + 4)
        list[i] = { tag = u32(8 * i), head = file:sub(8 * i + 1, 8 * i + 4), data = file:sub(offset + 1, offset + size) }
        if #list[i].data ~= size then error('archive member ' .. i .. ' runs past the file') end
        offset = offset + size
    end
    return list
end
undub.members = members

-- Archive i (its bytes) with the voices of the Japanese one.
function undub.merge(i, file, japanese)
    local a = undub.archives[i]
    local ours, theirs = members(file), {}
    for _, m in ipairs(members(japanese)) do if m.tag >> a.shift == a.tag then theirs[#theirs + 1] = m end end
    local k, head, body = 0, { file:sub(1, 8) }, {}
    for n, m in ipairs(ours) do
        local data = m.data
        if m.tag >> a.shift == a.tag then
            k = k + 1
            if not theirs[k] or theirs[k].tag ~= m.tag then error('archive ' .. i .. ': the voices don\'t match') end
            data = theirs[k].data
        end
        local size = #data
        head[n + 1] = m.head .. string.char(size & 255, size >> 8 & 255, size >> 16 & 255, size >> 24)
        body[n] = data
    end
    if k ~= #theirs or k == 0 then error('archive ' .. i .. ': ' .. k .. ' voices, and ' .. #theirs .. ' Japanese ones') end
    return table.concat(head) .. table.concat(body)
end
