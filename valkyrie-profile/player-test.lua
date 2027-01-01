-- The players' window without its window: which files it takes as the discs, and
-- the image it makes, compared with the one VP.build.write makes in one go.
--
--   VP_OUT=<dir> VP_TDB=<the database the zip was made from> VP_DISC_US1=<cue> VP_DISC_US2=<cue> VP_DISC_JP1=<cue> VP_DISC_JP2=<cue> \
--       pcsx-redux -cli -archive <players' zip> -dofile valkyrie-profile/player-test.lua
--
-- The zip is tools/make-player-zip.sh's.

local pass, fail = 0, 0
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    if cond then pass = pass + 1 else fail = fail + 1 end
end
local out = assert(os.getenv('VP_OUT'))
local function disc(name) return assert(os.getenv(name), 'set ' .. name) end
local us1, us2, jp1, jp2 = disc('VP_DISC_US1'), disc('VP_DISC_US2'), disc('VP_DISC_JP1'), disc('VP_DISC_JP2')
local player = VP.player

local function refused(paths, word, what)
    player.discs = {}
    player.take(paths)
    check(not player.discs[1] and not player.discs[2] and #player.errors == 1 and player.errors[1]:find(word, 1, true),
        what .. ': ' .. tostring(player.errors[1]))
end
local other = out .. '/other.bin'
local file = io.open(other, 'wb')
file:write(('not a disc '):rep(100000))
file:close()
refused({ other }, 'other.bin', 'another file is refused')

-- The first disc with one byte of its index changed, and one cut short.
local whole = 310565
local track = us1:gsub('%.cue$', '.bin')
local function copy(sectors, change)
    local from, to = io.open(track, 'rb'), io.open(other, 'wb')
    local head = from:read(400 * 2352)
    if change then head = head:sub(1, change) .. string.char((head:byte(change + 1) + 1) % 256) .. head:sub(change + 2) end
    to:write(head)
    for _ = 400, sectors - 1, 1000 do to:write(from:read(1000 * 2352) or '') end
    from:close()
    to:close()
end
copy(whole, 151 * 2352 + 24 + 10)
refused({ other }, 'mal copi', 'a changed disc is refused')
copy(whole)
local which = player.check(other)
check(which == 1, 'the same copy without the change is taken')
local size = io.open(other, 'rb'):seek('end')
player.make(other)
check(not player.work and player.errors[1] and io.open(other, 'rb'):seek('end') == size, 'and is not written over: ' .. tostring(player.errors[1]))
copy(200400)
refused({ other }, 'mal copi', 'a disc that was cut short is refused')
os.remove(other)

player.discs = {}
player.take({ us2, (us2:gsub('%.cue$', '.bin')), us1 })
check(player.discs[1] and player.discs[2] and #player.errors == 0, 'both discs are found, in any order')

check(not player.voices(), 'without the Japanese discs there are no Japanese voices')

player.make(out .. '/player')
local steps, states = 0, {}
while player.work do
    player.step()
    steps = steps + 1
    states[player.state or 'none'] = true
end
check(player.state == 'done', 'the image is made (' .. steps .. ' steps) ' .. table.concat(player.errors))
check(steps > 20 and states.text and states.write, 'in steps, and saying so')

local db = VP.tdb.open(assert(os.getenv('VP_TDB')))
print(VP.build.write(player.discs[1].iso, db, out .. '/whole.bin', nil, { disc2 = player.discs[2].iso }))
local function same()
    local a, b = io.open(out .. '/player.bin', 'rb'), io.open(out .. '/whole.bin', 'rb')
    local equal = a and b and b:seek('end') > 330000 * 2352
    if equal then b:seek('set') end
    while equal do
        local x, y = a:read(1 << 20), b:read(1 << 20)
        equal = x == y
        if not x then break end
    end
    if a then a:close() end
    if b then b:close() end
    return equal
end
check(same(), "it is the image of the translators' tool")

-- With the Japanese discs as well.
player.take({ jp1 })
check(player.discs[3] and not player.voices() and #player.errors == 0, 'one Japanese disc is not enough for the voices')
player.take({ jp2 })
check(player.voices() and player.discs[1] and player.discs[2] and true, 'both are')
player.english = true
check(not player.voices(), 'and they can be left out')
player.english = nil
player.make(out .. '/player')
while player.work do player.step() end
check(player.state == 'done', 'the image with the Japanese voices is made ' .. table.concat(player.errors))
check(not same(), 'it is another image')
print(VP.build.write(player.discs[1].iso, db, out .. '/whole.bin', nil,
    { disc2 = player.discs[2].iso, voices = { player.discs[3].iso, player.discs[4].iso } }))
db:close()
check(same(), "and the one of the translators' tool")
os.remove(out .. '/whole.bin')
print(string.format('player-test: %s, %d passed, %d failed', fail == 0 and 'PASS' or 'FAIL', pass, fail))
PCSX.quit(fail == 0 and 0 or 1)
