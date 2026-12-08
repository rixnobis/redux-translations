-- In-game preview of a simple script, end to end: the title menu's New Game
-- opens the difficulty screen, whose text is index 6's script (a .sarc). Three
-- strings are translated into a database, VP.preview is armed on the retail
-- disc, and the screen at frame 2200 must equal, pixel for pixel, the same
-- screen of a disc built by build-simple-test.lua with the same strings.
--
--   VP_EXPECT=<raw screenshot of the built disc at frame 2200> \
--   pcsx-redux -cli -testmode -no-ui -interpreter -debugger -bios <openbios.bin> \
--       -iso <USA disc 1.cue> -run -dofile valkyrie-profile/preview-simple-ingame-test.lua
--
-- VP_PREVIEW_INGAME_RED=1 runs without arming the preview: the screen is the
-- English one and the check must FAIL. VP_SHOT=<file> writes the raw 15-bit
-- screenshot taken.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')

local red = os.getenv('VP_PREVIEW_INGAME_RED') == '1'
local expectPath = assert(os.getenv('VP_EXPECT'), 'set VP_EXPECT to the built disc screenshot')
local EXACT = { Easy = 'Facile', Hard = 'Difficile' }
local SUBSTR = { { 'Degree of difficulty', 'Niveau de difficult\195\169' } }

local function fail(msg)
    print('FAIL: ' .. msg)
    PCSX.quit(1)
end

local iso = PCSX.getCurrentIso()
if not VP.vfs.identify(iso) then return fail('load USA disc 1 with -iso') end
local v
local function walk(node, depth)
    if v or depth > 4 then return end
    for _, c in ipairs(VP.vfs.expand(node)) do
        for _, w in ipairs(c.viewers) do
            if w.name == 'Script' and w.script and c.name:match('^0048') and node.name == '0006.sarc' then v = w end
        end
        if v then return end
        if c.isDir or c.name == '0006.sarc' then walk(c, depth + 1) end
    end
end
walk(VP.vfs.root(iso), 0)
if not v then return fail('no Script viewer in index 6') end
VP.vfs.ptrs(v)
local extra = v.extra
local lookup = resolveFont(extra.font)
local dbPath = os.tmpname()
local db = VP.tdb.open(dbPath)
local n = 0
for i = extra.first, #extra.tokens do
    local ed = VP.text.toEditable(extra.tokens[i], lookup, 'primary')
    local new = EXACT[ed]
    if not new then
        for _, s in ipairs(SUBSTR) do
            if ed:find(s[1], 1, true) then new = ed:gsub(s[1]:gsub('%p', '%%%0'), (s[2]:gsub('%%', '%%%%'))) end
        end
    end
    if new then
        n = n + 1
        local toks = assert(VP.text.fromEditable(new, 'primary'))
        assert(db:put({ key = extra.key, idx = i, tokens = toks, status = VP.tdb.status.draft, author = 'test',
                        srcHash = VP.text.fnv1a64(extra.raw[i]) }, 0))
    end
end
if not red then VP.preview.arm(db) end
print(string.format('script %s, %d strings, preview %s', extra.key, n, red and 'NOT armed (red arm)' or 'armed'))

local pad = PCSX.SIO0.slots[1].pads[1]
local B = PCSX.CONSTS.PAD.BUTTON
local frames = 0
VP.previewSimpleListener = PCSX.Events.createEventListener('GPU::Vsync', function()
    frames = frames + 1
    if frames == 1700 then pad.setOverride(B.CROSS) end
    if frames == 1706 then pad.clearOverride(B.CROSS) end
    if frames == 2200 then
        local sh = PCSX.GPU.takeScreenShot()
        local data = tostring(sh.data)
        if os.getenv('VP_SHOT') then
            local o = io.open(os.getenv('VP_SHOT'), 'wb')
            o:write(data)
            o:close()
        end
        for _, l in ipairs(VP.preview.log) do print('preview: ' .. l) end
        db:close()
        os.remove(dbPath)
        local f = assert(io.open(expectPath, 'rb'))
        local want = f:read('*a')
        f:close()
        -- The highlighted entry pulses: its box (x 290-360, y 40-60) is left out.
        local differ = #data == #want and 0 or -1
        if differ == 0 then
            for k = 0, #data / 2 - 1 do
                local x, y = k % sh.width, math.floor(k / sh.width)
                local inside = x >= 290 and x < 360 and y >= 40 and y < 60
                if not inside and data:sub(2 * k + 1, 2 * k + 2) ~= want:sub(2 * k + 1, 2 * k + 2) then differ = differ + 1 end
            end
        end
        print(string.format('screen %dx%d, %d bytes, expected %d bytes, %d pixels differ outside the highlight', sh.width,
                            sh.height, #data, #want, differ))
        print(differ == 0 and 'PASS' or 'FAIL')
        PCSX.quit(differ == 0 and 0 or 1)
    end
end)
