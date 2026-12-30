-- Builds one image from both USA discs through VP.build.disc and reads it
-- back: every file of either disc is in its index with its own contents, and
-- the executable no longer waits for a disc change.
--
--   VP_OUT=<dir> VP_DISC_US2=<USA disc 2.cue> pcsx-redux -cli -iso <USA disc 1.cue> \
--       -dofile valkyrie-profile/build-discs-test.lua
--
-- VP_BUILD_RED=1 builds from disc 1 alone, and the test must FAIL.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local red = os.getenv('VP_BUILD_RED') == '1'
local pass, fail = 0, 0
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    if cond then pass = pass + 1 else fail = fail + 1 end
end

local iso1 = PCSX.getCurrentIso()
local iso2 = PCSX.openIso(assert(os.getenv('VP_DISC_US2'), 'set VP_DISC_US2 to USA disc 2'))

local function indexOf(iso)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = iso } }, JP = {} }
    readIndex()
    return VP.globals.index.entries
end
local one, two = indexOf(iso1), indexOf(iso2)

local dbPath = os.tmpname()
local db = VP.tdb.open(dbPath)
local lines = {}
local msg, err = VP.build.write(iso1, db, outDir .. '/discs.bin', function(l) lines[#lines + 1] = l print('  ' .. l) end,
    { menu = false, disc2 = not red and iso2 or nil })
db:close()
os.remove(dbPath)
check(msg ~= nil, 'build succeeded (' .. tostring(msg or err) .. ')')

local wrong = VP.build.write(iso1, nil, outDir .. '/wrong.bin', nil, { menu = false, disc2 = iso1 })
os.remove(outDir .. '/wrong.bin')
check(wrong == nil, 'disc 1 is refused as the second disc')

-- Whole sectors, subheaders included: a file moved to another place on the
-- disc only changes the time in its sector headers.
local function sector(iso, lba) return tostring(iso:open(lba, 2352, 'RAW'):read(2352)):sub(17) end
local built = PCSX.openIso(outDir .. '/discs.cue')
local all = indexOf(built)
local kept, added, missing, differ = 0, 0, 0, 0
for i = 1, VP.constants.indexCount - 1 do
    local a, b = one[i], two[i]
    local from = a and a.size > 0 and { iso1, a } or b and b.size > 0 and { iso2, b }
    if from then
        local e, o = all[i], from[2]
        if not e or e.size ~= o.size then
            missing = missing + 1
        else
            if from[1] == iso1 then
                kept = kept + (e.lba == o.lba and 1 or 0)
            else
                added = added + 1
            end
            for _, n in ipairs(from[1] == iso1 and { 0, o.size - 1 } or { 0, math.floor(o.size / 2), o.size - 1 }) do
                if sector(built, e.lba + n) ~= sector(from[1], o.lba + n) then differ = differ + 1 end
            end
        end
    end
end
print(string.format('  %d files kept in place, %d added, %d missing, %d sectors differ', kept, added, missing, differ))
check(missing == 0, 'no file of either disc is missing')
check(kept > 4000 and added > 300, 'disc 1 keeps its layout and disc 2 adds its files')
check(differ == 0, 'the sectors read back are the originals')

local function exe(iso)
    local f = iso:createReader():open('SLUS_011.56;1')
    return tostring(f:read(f:size()))
end
local retail, patched = exe(iso1), exe(built)
local changed = {}
for w = 0, #retail / 4 - 1 do
    if retail:sub(4 * w + 1, 4 * w + 4) ~= patched:sub(4 * w + 1, 4 * w + 4) then changed[#changed + 1] = string.format('%08x', 0x80010000 + 4 * w - 0x800) end
end
check(table.concat(changed, ' ') == '80011f8c 80011fa0 80011fb4 80012020', 'four words of the executable changed: ' .. table.concat(changed, ' '))

print(string.format('%s: %d ok, %d failed', fail == 0 and 'PASS' or 'FAIL', pass, fail))
PCSX.quit(fail == 0 and 0 or 1)
