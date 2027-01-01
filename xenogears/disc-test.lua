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
    { rooms = 643, roomStrings = 18182, others = 248, otherStrings = 15056 },
    { rooms = 180, roomStrings = 6154, others = 248, otherStrings = 15056 },
}

local function main()
    local f = assert(io.open(here .. 'xenogears.tbl', 'rb'))
    local tbl = assert(PCSX.TextTable.parse(f:read('*a')))
    f:close()
    local disc = assert(XDisc.open(PCSX.getCurrentIso()))
    local dir = os.getenv('XENOGEARS_EXPORT')
    local rooms, empty, absent, strings, raw = 0, 0, 0, 0, 0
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
end

local ok, err = xpcall(main, debug.traceback)
print(ok and 'PASS' or 'FAIL: ' .. tostring(err))
PCSX.quit(ok and 0 or 1)
