-- Builds one image from both USA discs with the Japanese voices, through
-- VP.build.write, and reads it back: every voice is the Japanese disc's, and
-- every other file is the one of the USA discs, each whole and on its own
-- sectors. The image fits on an 80-minute disc.
--
--   VP_OUT=<dir> VP_DISC_US2=<USA disc 2.cue> VP_DISC_JP1=<Japan disc 1.cue> VP_DISC_JP2=<Japan disc 2.cue> \
--       pcsx-redux -cli -iso <USA disc 1.cue> -dofile valkyrie-profile/build-undub-test.lua
--
-- VP_BUILD_RED=1 pairs every voice with its neighbour's, and the test must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local pass, fail = 0, 0
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    if cond then pass = pass + 1 else fail = fail + 1 end
end

local function disc(name) return PCSX.openIso(assert(os.getenv(name), 'set ' .. name)) end
local us = { PCSX.getCurrentIso(), disc('VP_DISC_US2') }
local jp = { disc('VP_DISC_JP1'), disc('VP_DISC_JP2') }

local function indexOf(iso)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = iso } }, JP = {} }
    readIndex()
    return VP.globals.index.entries
end
local usIndex, jpIndex = { indexOf(us[1]), indexOf(us[2]) }, { indexOf(jp[1]), indexOf(jp[2]) }

-- Bytes 12 to 17 of a sound header, nil for a file without one.
local function kind(iso, e)
    local head = tostring(iso:open(e.lba, 2048, 'M2_FORM1'):read(18))
    return head:sub(5, 8) == '\4\0\0\128' and head:sub(13, 18) or nil
end
local japanese, sounds, wrong, neighbour = {}, 0, 0, 0
for _, r in ipairs(VP.undub.ranges) do
    for i = r[1], r[2] do
        for n = 1, 2 do
            local u, j, next = usIndex[n][i], jpIndex[n][i + r[3]], jpIndex[n][i + r[3] + 1]
            if u and u.size > 0 then
                japanese[i] = i + r[3]
                local is = j and j.size > 0
                if not is then wrong = wrong + 1 end
                local k = is and kind(us[n], u)
                if k then
                    sounds = sounds + 1
                    if kind(jp[n], j) ~= k then wrong = wrong + 1 end
                    if next and next.size > 0 and kind(jp[n], next) == k then neighbour = neighbour + 1 end
                end
            end
        end
    end
end
check(wrong == 0 and sounds > 2000, string.format('%d pairs of sound headers agree, %d don\'t; with the next file it would be %d', sounds, wrong, neighbour))

if os.getenv('VP_BUILD_RED') == '1' then for _, r in ipairs(VP.undub.ranges) do r[3] = r[3] + 1 end end
local dbPath = os.tmpname()
local db = VP.tdb.open(dbPath)
local refused = VP.build.write(us[1], db, outDir .. '/undub.bin', nil, { menu = false, disc2 = us[2], voices = { jp[2], jp[1] } })
check(refused == nil, 'the Japanese discs in the wrong order are refused')
local add = VP.undub.ranges[1][3]
VP.undub.ranges[1][3] = 10000
local _, lacking = VP.build.write(us[1], db, outDir .. '/undub.bin', nil, { menu = false, disc2 = us[2], voices = jp })
VP.undub.ranges[1][3] = add
check(tostring(lacking):find('no voice for file'), 'a voice that is missing is an error: ' .. tostring(lacking))
local _, long = VP.build.write(us[1], db, outDir .. '/undub.bin', nil, { menu = false, disc2 = us[2], voices = jp, limit = 350000 })
check(tostring(long):find('a disc has 350000'), 'and so is an image over the limit: ' .. tostring(long))
local msg, err = VP.build.write(us[1], db, outDir .. '/undub.bin', print, { menu = false, disc2 = us[2], voices = jp })
db:close()
os.remove(dbPath)
check(msg ~= nil, 'build succeeded (' .. tostring(msg or err) .. ')')

local built = PCSX.openIso(outDir .. '/undub.cue')
local all = indexOf(built)
local function content(iso, e) return tostring(iso:open(e.lba, e.size * 2048, 'M2_FORM1'):read(e.size * 2048)) end
local voices, others, archives, members, bad, spans, last = 0, 0, 0, 0, {}, {}, 0
for i = 1, VP.constants.indexCount - 1 do
    local n = usIndex[1][i] and usIndex[1][i].size > 0 and 1 or usIndex[2][i] and usIndex[2][i].size > 0 and 2
    if n then
        local iso, from = us[n], usIndex[n][i]
        if japanese[i] then iso, from, voices = jp[n], jpIndex[n][japanese[i]], voices + 1 else others = others + 1 end
        local e = all[i]
        local a = VP.undub.archives[i]
        if a and e then
            -- Member by member: a voice is the Japanese archive's, anything else is the American one's.
            archives, others = archives + 1, others - 1
            local is, american, other = VP.undub.members(content(built, e)), VP.undub.members(content(iso, from)),
                VP.undub.members(content(jp[n], jpIndex[n][i + a.add]))
            local ok, next = #is == #american, 1
            for k, m in ipairs(american) do
                local want = m
                if m.tag >> a.shift == a.tag then
                    while other[next] and other[next].tag >> a.shift ~= a.tag do next = next + 1 end
                    want, next, members = other[next], next + 1, members + 1
                end
                ok = ok and want and is[k].tag == m.tag and is[k].data == want.data
            end
            if not ok then bad[#bad + 1] = i end
        elseif not e or e.size ~= from.size or content(built, e) ~= content(iso, from) then
            bad[#bad + 1] = i
        end
        if e then
            spans[#spans + 1] = e
            last = math.max(last, e.lba + e.size)
        end
    end
    if i % 200 == 0 then collectgarbage() end
end
-- The numbers are there for a pair that gets lost from the lists in undub.lua.
check(#bad == 0 and voices == 2544 and archives == 25 and members == 119, string.format('%d voices and %d in %d archives are the Japanese ones, %d other files the American ones, %d wrong %s', voices, members, archives, others, #bad,
    table.concat(bad, ' ', 1, math.min(#bad, 10))))
table.sort(spans, function(a, b) return a.lba < b.lba end)
local overlaps = 0
for i = 2, #spans do if spans[i].lba < spans[i - 1].lba + spans[i - 1].size then overlaps = overlaps + 1 end end
check(overlaps == 0, 'no two files share a sector')
check(last + 150 <= 360000, 'the image ends at sector ' .. last + 150 .. ', on an 80-minute disc')

os.remove(outDir .. '/undub.bin')
os.remove(outDir .. '/undub.cue')
print(string.format('%d passed, %d failed', pass, fail))
print(fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(fail == 0 and 0 or 1)
