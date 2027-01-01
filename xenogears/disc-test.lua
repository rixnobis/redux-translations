-- Checks the formats against a whole disc:
--   pcsx-redux -cli -testmode -iso <Xenogears disc .cue> -dofile xenogears/disc-test.lua
-- Every room's text has to come back byte for byte from the editor's form and
-- from the text the table gives. XENOGEARS_EXPORT=<dir> also writes the text.

local here = debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './'
package.path = here .. '?.lua;' .. here .. '../common/?.lua;' .. package.path

local X = require 'xenogears'
local XDisc = require 'xenogears-disc'

local function main()
    local f = assert(io.open(here .. 'xenogears.tbl', 'rb'))
    local tbl = assert(PCSX.TextTable.parse(f:read('*a')))
    f:close()
    local disc = assert(XDisc.open(PCSX.getCurrentIso()))
    local dir = os.getenv('XENOGEARS_EXPORT')
    local rooms, empty, absent, strings, raw = 0, 0, 0, 0, 0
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
                rooms, strings = rooms + 1, strings + #script
                assert(X.buildScript(script) == bytes, 'room ' .. i .. ': buildScript differs')
                local view = X.toView(script)
                assert(X.buildScript(assert(X.fromView(view))) == bytes, 'room ' .. i .. ': fromView differs')
                local text = tbl:decode(view)
                assert(assert(tbl:encode(text)) == view, 'room ' .. i .. ': the text does not encode back')
                raw = raw + select(2, text:gsub('<%$%x%x>', ''))
                if dir then
                    local out = assert(io.open(string.format('%s/%03d.txt', dir, i), 'wb'))
                    out:write(text)
                    out:close()
                end
            end
        end
    end
    assert(rooms > 0, 'no room with text')
    print(string.format('disc %d: %d rooms with text, %d without, %d on the other disc; %d strings; %d bytes without a table entry',
        disc.cd, rooms, empty, absent, strings, raw))
end

local ok, err = xpcall(main, debug.traceback)
print(ok and 'PASS' or 'FAIL: ' .. tostring(err))
PCSX.quit(ok and 0 or 1)
