-- Checks the formats against a whole disc:
--   pcsx-redux -cli -testmode -iso <Xenogears disc .cue> -dofile xenogears/disc-test.lua
-- Every text has to come back byte for byte from the editor's form and
-- from the text the table gives. XENOGEARS_EXPORT=<dir> also writes the text.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. here .. '../common/?.lua;' .. package.path

local X = require 'xenogears'
local XDisc = require 'xenogears-disc'

-- What each disc has, so a text that is no longer found fails as well.
local EXPECTED = {
    { rooms = 643, roomStrings = 18182, fits = 17287, others = 248, otherStrings = 15056, arenaStrings = 134, pictures = 10 },
    { rooms = 180, roomStrings = 6154, fits = 5856, others = 248, otherStrings = 15056, arenaStrings = 134, pictures = 10 },
}

local function main()
    local f = assert(io.open(here .. 'xenogears.tbl', 'rb'))
    local tbl = assert(PCSX.TextTable.parse(f:read('*a')))
    f:close()
    local disc = assert(XDisc.open(PCSX.getCurrentIso()))
    local dir = os.getenv('XENOGEARS_EXPORT')
    local rooms, empty, absent, strings, raw = 0, 0, 0, 0, 0
    local boxes, fits = 0, 0
    local function check(name, script, bytes, shifted)
        local function build(s) return X.buildScript(shifted and X.shiftBoxes(s, -1) or s) end
        strings = strings + #script
        assert(build(script) == bytes, name .. ': buildScript differs')
        local view = X.toView(script)
        assert(build(assert(X.fromView(view))) == bytes, name .. ': fromView differs')
        local text = tbl:decode(view)
        assert(assert(tbl:encode(text)) == view, name .. ': the text does not encode back')
        raw = raw + select(2, text:gsub('<%$%x%x>', ''))
        if dir then
            local out = assert(io.open(dir .. '/' .. name .. '.txt', 'wb'))
            out:write(text)
            out:close()
        end
    end
    for i = 0, XDisc.ROOM_COUNT - 1 do
        if not disc.rooms[i].present then
            absent = absent + 1
        else
            local bytes = disc:readText(i)
            local script, err = X.parseScript(bytes)
            assert(not err, err)
            if not script then
                empty = empty + 1
            else
                rooms = rooms + 1
                check(string.format('%03d', i), script, bytes)
                for _, line in ipairs(script) do
                    if #line.bytes > 0 and line.bytes:byte() ~= 0 then
                        local width, lines = X.boxSize(line.bytes)
                        boxes = boxes + 1
                        if width == line.width and lines == line.lines then fits = fits + 1 end
                    end
                end
            end
        end
    end
    local function expect(what, got)
        local want = EXPECTED[disc.cd][what]
        assert(got == want, string.format('%s: %d, disc %d has %d', what, got, disc.cd, want))
    end
    print(string.format('disc %d: %d rooms with text, %d without, %d on the other disc; %d strings; %d bytes without a table entry',
        disc.cd, rooms, empty, absent, strings, raw))
    expect('rooms', rooms)
    expect('roomStrings', strings)
    strings, raw = 0, 0
    local others = disc:otherTexts()
    for _, t in ipairs(others) do check(t.where, t.script, t.bytes, t.shifted) end
    print(string.format('%d other texts; %d strings; %d bytes without a table entry', #others, strings, raw))
    expect('others', #others)
    expect('otherStrings', strings)
    print(string.format('%d of %d boxes in the rooms fit their text', fits, boxes))
    expect('fits', fits)
    local function resized(width)
        local was = { { width = 8, lines = 1, bytes = '\x3d\x3e\x3f\x40\0' } }
        local edited = { { width = width, lines = 1, bytes = '\x3d\x3e\x3f\x40\x41\1\x3d\0' } }
        return X.fitBoxes(edited, was), edited[1].width, edited[1].lines
    end
    local count, width, lines = resized(8)
    assert(count == 1 and width == 10 and lines == 2, 'an edited string got no box that fits')
    count, width, lines = resized(20)
    assert(count == 0 and width == 20 and lines == 1, 'a box edited by hand was changed')
    local code, plain = disc:arena()
    local view = X.plainToView(plain)
    assert(assert(X.plainFromView(code, plain, view)) == code, 'arena: plainFromView differs')
    -- A longer string fits up to its room, and nothing behind it moves.
    local first = plain[1]
    local function edited(text) return (view:gsub(' ' .. first.text .. '\n', ' ' .. text .. '\n', 1)) end
    local full = string.rep('A', first.room)
    local changed = assert(X.plainFromView(code, plain, edited(full)))
    assert(changed:sub(first.at + 1, first.at + first.room + 1) == full .. '\0', 'arena: the edit is not in the code')
    assert(#changed == #code and changed:sub(first.at + first.room + 2) == code:sub(first.at + first.room + 2), 'arena: a full string moves others')
    assert(not X.plainFromView(code, plain, edited(string.rep('A', first.room + 1))), 'arena: a string past its room was taken')
    assert(X.plainFromView(code, plain, view:sub(1, -2)) == code, 'arena: the last line needs a line end')
    assert(not X.plainFromView(code, plain, view .. 'more'), 'arena: a line too many was taken')
    local pictures = disc:pictures()
    print(string.format('arena: %d strings; %d pictures', #plain, #pictures))
    expect('arenaStrings', #plain)
    expect('pictures', #pictures)
end

local ok, err = xpcall(main, debug.traceback)
print(ok and 'PASS' or 'FAIL: ' .. tostring(err))
PCSX.quit(ok and 0 or 1)
