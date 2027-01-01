-- Writes glyph-places.lua: for each character of font-database.lua, a file of
-- USA disc 1 whose font has it, and its number there, from as few files as
-- possible. Run it again when font-database.lua changes.
--
--   VP_OUT=<glyph-places.lua> pcsx-redux -cli -iso <USA disc 1.cue> -dofile valkyrie-profile/glyph-places-gen.lua

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')
Support.extra.dofile(here .. 'disc-font.lua')

local iso = PCSX.getCurrentIso()
assert((VP.vfs.identify(iso) or {}).disc == 1, 'load USA disc 1 with -iso')
VP.discFont.open(iso)

local wanted, count = {}, 0
for ch, g in pairs(VP.constants.retailFont) do
    local key = g.width .. '-' .. base64.decode(g.data)
    -- Two characters can share a bitmap: each gets its place.
    wanted[key] = wanted[key] or {}
    table.insert(wanted[key], ch)
    count = count + 1
end

local have, lines, found = {}, {}, 0
local fonts = {}
for i = 1, VP.constants.indexCount - 1 do
    local info = VP.globals.filemap[i]
    if VP.globals.index.entries[i] and info and (info.ext == 'arm' or info.ext == 'sarc' or info.ext == 'agx' or info.ext == 'carc' or info.ext == 'script') then
        local okF, list = pcall(function() return VP.discFont.fontsIn(VP.discFont.file(iso, i), info.ext) end)
        if not okF then print(string.format('  file %d: %s', i, tostring(list))) end
        for k, data in ipairs(okF and list or {}) do
            local ok, f = pcall(VP.preview.parseFont, data)
            if ok then
                local glyphs = {}
                for g = 1, #f.widths do
                    for _, ch in ipairs(wanted[f.widths[g] .. '-' .. f.bitmaps[g]] or {}) do glyphs[ch] = glyphs[ch] or g end
                end
                fonts[#fonts + 1] = { file = i, font = k, glyphs = glyphs }
            end
        end
    end
end

while true do
    local best, most = nil, 0
    for _, f in ipairs(fonts) do
        local n = 0
        for ch in pairs(f.glyphs) do if not have[ch] then n = n + 1 end end
        if n > most then best, most = f, n end
    end
    if not best then break end
    local glyphs = {}
    for ch, g in pairs(best.glyphs) do
        if not have[ch] then
            have[ch], found = true, found + 1
            glyphs[#glyphs + 1] = { ch, g }
        end
    end
    table.sort(glyphs, function(a, b) return a[2] < b[2] or a[2] == b[2] and a[1] < b[1] end)
    for k, g in ipairs(glyphs) do glyphs[k] = string.format('[%q] = %d', g[1], g[2]) end
    lines[#lines + 1] = string.format('    { file = %d, font = %d, glyphs = { %s } },', best.file, best.font, table.concat(glyphs, ', '))
end
local missing = {}
for ch in pairs(VP.constants.retailFont) do if not have[ch] then missing[#missing + 1] = ch end end
table.sort(missing)
local out = assert(io.open(assert(os.getenv('VP_OUT'), 'set VP_OUT to the file to write'), 'w'))
out:write('-- Written by glyph-places-gen.lua. Where USA disc 1 has each character of the\n-- game\'s font, see disc-font.lua.\n')
if #missing > 0 then out:write('-- Not on it: ', table.concat(missing, ' '), '\n') end
out:write('return {\n', table.concat(lines, '\n'), '\n}\n')
out:close()
print(string.format('glyph-places: %d of %d characters, %d files', found, count, #lines))
PCSX.quit(0)
