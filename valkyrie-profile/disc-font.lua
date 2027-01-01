-- The game's font, read off the player's own disc: glyph-places.lua says in
-- which files' fonts each character is, and VP.discFont.read collects them
-- into what font-database.lua holds. The players' zip has no other copy of it.

VP.discFont = VP.discFont or {}
local discFont = VP.discFont

local function u32(s, at)
    local a, b, c, d = s:byte(at + 1, at + 4)
    return a + 256 * b + 65536 * c + 16777216 * d
end

local function chunk(data, i)
    local c = VP.slz.chunks(VP.build.bufferOf(data))[i]
    return c and VP.slz.decode(c)
end

-- The fonts in one of the game's text files, as strings, in the order they
-- have there. ext is the file's in the file map.
function discFont.fontsIn(file, ext)
    local fonts = {}
    local function add(font) if font then fonts[#fonts + 1] = font end end
    if ext == 'arm' or ext == 'sarc' then
        for _, m in ipairs(VP.build.parseArchive(file)) do
            if m.tag == 4 then add(chunk(m.data, 2)) elseif m.tag == 7 and ext == 'sarc' then add(chunk(m.data, 1)) end
        end
    elseif ext == 'agx' then
        local n = u32(file, 0)
        local offset = 8 + 8 * n
        for i = 1, n do
            local tag, size = u32(file, 8 * i), u32(file, 8 * i + 4)
            if tag & 0xffffff00 == 0x00300800 then add(chunk(file:sub(offset + 1, offset + size), 1)) end
            offset = offset + size
        end
    elseif ext == 'carc' then
        local n = u32(file, 0)
        for i = 1, n do
            local packed = u32(file, 4 * i)
            local after = i < n and u32(file, 4 * i + 4) & 0xffffff or #file
            if packed >> 24 == 1 then add(chunk(file:sub((packed & 0xffffff) + 1, after), 1)) end
        end
    elseif ext == 'script' then
        add(chunk(file, 2))
    end
    return fonts
end

-- File i of the disc given to discFont.open.
function discFont.file(iso, i)
    local entry = VP.globals.index.entries[i]
    return tostring(iso:open(entry.lba, entry.size * 2048, 'M2_FORM1'):read(entry.size * 2048))
end

-- Makes USA disc 1 the disc whose index is used.
function discFont.open(iso)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = iso } }, JP = {} }
    readIndex()
end

-- The font: { [character] = { width, height, data (base64) } }.
function discFont.read(iso, places)
    discFont.open(iso)
    local font = {}
    for _, place in ipairs(places) do
        local fonts = discFont.fontsIn(discFont.file(iso, place.file), VP.globals.filemap[place.file].ext)
        local f = VP.preview.parseFont(fonts[place.font])
        for ch, g in pairs(place.glyphs) do
            font[ch] = { width = f.widths[g], height = f.height, data = base64.encode(f.bitmaps[g]) }
        end
    end
    return font
end
