-- Checks the formats against a whole disc:
--   pcsx-redux -cli -testmode -iso <Xenogears disc .cue> -dofile xenogears/disc-test.lua
-- Every text has to come back byte for byte from the editor's form and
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
    local function check(name, script, bytes)
        strings = strings + #script
        assert(X.buildScript(script) == bytes, name .. ': buildScript differs')
        local view = X.toView(script)
        assert(X.buildScript(assert(X.fromView(view))) == bytes, name .. ': fromView differs')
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
    assert(rooms > 0, 'no room with text')
    print(string.format('disc %d: %d rooms with text, %d without, %d on the other disc; %d strings; %d bytes without a table entry',
        disc.cd, rooms, empty, absent, strings, raw))
    strings, raw = 0, 0
    local others = disc:otherTexts()
    for _, t in ipairs(others) do check(t.where, t.script, t.bytes) end
    print(string.format('%d other texts; %d strings; %d bytes without a table entry', #others, strings, raw))
end

local ok, err = xpcall(main, debug.traceback)
print(ok and 'PASS' or 'FAIL: ' .. tostring(err))
PCSX.quit(ok and 0 or 1)
