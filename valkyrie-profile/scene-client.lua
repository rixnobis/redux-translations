-- Plays the scene of a line in the game, on the translator's own emulator.
--
-- The translators' page (scene.lua) says which line; this asks it once a
-- second, starts the game if it has to, and sends it to the scene. It is
-- loaded by the autoexec.lua of vp-scene.zip, which scene.lua makes, and runs
-- in the browser build (PUC-Lua 5.4) as well as on the desktop (LuaJIT).
--
-- No save state is needed. The game is started from power on with New Game
-- pressed for the translator; once its first script runs, that moment is kept
-- in memory, and every scene starts from there.
--
-- A jump is a small script of the game's own opcodes, which sets the story
-- and changes rooms, run in place of the next opcode of the script that is
-- running. The saved translation of the room comes with the answer, already
-- rebuilt, and replaces the script and the font when the game loads them.
--
-- Breakpoints do both. They need the debugger, which is slow, so it is only on
-- from the jump, or from the door of a next room, until the room is loaded. In
-- the browser build a breakpoint also dies once Lua collects garbage, so
-- collection waits that long too.

local base = ...
-- Opened a second time: the one that runs goes on, with the address of this zip.
if VP_SCENE then
    VP_SCENE.base = base
    return
end
local ffi = require('ffi')

local FIELD_OP = 0x800715d8 -- the script interpreter reading an opcode, v0 = where from
local FIELD_WORD = 0x8c440000 -- that instruction, there only when the field executable is
local GLOBALS = 0x8007f1b0
local SETRM = 0x8006c270 -- a room is chosen, a0 = which; its file is read ahead
local CHANGE = 0x8006c9dc -- and entered, which can be a whole conversation later
local INDEX = 0x8007fd90
local VOICE = 0x8005a74c
local MALLOC, ALLOC_RETURN = 0x8001fd80, 0x800122b0
local SCRIPT_ALLOC, SCRIPT_DONE, SCRIPT_PTR = 0x8006bdc0, 0x8006bde0, 0x8007f1ac
local FONT_ALLOC, FONT_DONE, FONT_PTR = 0x8006bdf4, 0x8006be14, 0x8007f1d8
-- The top of the heap, below the stack: the game writes nothing there.
local JUMP, CAVE, ROOM_CAVE, CHANGE_CAVE = 0x801fe800, 0x801fe900, 0x801fe980, 0x801fe9a0
local ROOM, GATE = 0x801fe9f0, 0x801fe9f4
local NO_ROOM = 0xffffffff

-- When the script and the font are loaded some more frames pass before the
-- debugger goes off, and when nothing is loaded it goes off anyway.
local GIVE_UP = 900
-- How long the game waits at the door of a room for its text.
local GATE_LIMIT = 360
local BOOT_LIMIT = 60 * 240

local scene = { base = base, state = 'waiting', frame = 0, asked = 0, n = 0 }
-- For the console and for tests.
VP_SCENE = scene

local texts = {
    title = 'Valkyrie Profile: scenes',
    waiting = 'Ready. On the translation page, choose a line and press "Play this scene".',
    disc = 'Open USA disc 1 of Valkyrie Profile.',
    boot = 'Starting the game. This takes half a minute, the first time only.',
    jump = 'Going to the scene...',
    playing = 'Playing %s. X goes on when an arrow shows under the text.',
    zone = 'The scene starts when you walk: take a few steps.',
    char = 'The scene starts when you talk to the character beside you: X.',
    original = 'This room has no saved translation: the original text is shown.',
    stuck = 'The game did not start. Is this USA disc 1?',
    lost = 'No answer from the translation page: %s',
    failed = 'This did not work: %s',
}

local mem = ffi.cast('uint8_t*', PCSX.getMemPtr())
local registers = PCSX.getRegisters()
local gpr = registers.GPR.n

local function word(address) return ffi.cast('uint32_t*', mem + address % 0x200000) end
local function r32(address) return tonumber(word(address)[0]) end
local function reg(v) return tonumber(ffi.cast('uint32_t', v)) end
-- The instruction that jumps to an address.
local function j(address) return 0x08000000 + math.floor(address % 0x10000000 / 4) end
local function inField() return r32(FIELD_OP) == FIELD_WORD end

-- 32-bit FNV-1a in pieces a double holds, the same on both Luas.
local bxor = bit and bit.bxor or load('return function(a, b) return a ~ b end')()
local function hash(p, size)
    local h = 0x811c9dc5
    for i = 0, size - 1 do
        local low = h % 256
        h = h - low + bxor(low, tonumber(p[i]))
        h = (h * 0x193 + (h % 256) * 0x1000000) % 0x100000000
    end
    return h
end

-- A voice the disc does not have takes 0 sectors in the index, and the game
-- then loads it over its own heap. This goes in front of the loader and
-- returns when that is so: disc 2 has voices of scenes disc 1 can play.
local function guardVoices()
    local entry = r32(VOICE)
    if entry == j(CAVE) then return end
    local code = {
        0x3c088008, 0x8d08fd90, -- lui t0, 0x8008; lw t0, -0x270(t0)
        0x3089ffff, 0x01095021, -- andi t1, a0, 0xffff; addu t2, t0, t1
        0x914a5004, 0x00094880, -- lbu t2, 0x5004(t2); sll t1, t1, 2
        0x01284821, 0x8d290004, -- addu t1, t1, t0; lw t1, 4(t1)
        0x00000000, 0x00094e02, -- nop; srl t1, t1, 24
        0x012a4825, 0x15200003, -- or t1, t1, t2; bnez t1, +3
        0x00000000, 0x03e00008, -- nop; jr ra
        0x00000000, entry, r32(VOICE + 4), -- nop; the loader's first two
        j(VOICE + 8), 0x00000000, -- j; nop
    }
    for i, w in ipairs(code) do word(CAVE)[i - 1] = w end
    word(VOICE)[0] = j(CAVE)
    word(VOICE)[1] = 0
    PCSX.invalidateCache()
end

-- Puts code in front of a function, which then goes on with its own first two
-- instructions.
local function detour(entry, cave, code)
    code[#code + 1] = r32(entry)
    code[#code + 1] = r32(entry + 4)
    code[#code + 1] = j(entry + 8)
    code[#code + 1] = 0x00000000
    for i, w in ipairs(code) do word(cave)[i - 1] = w end
    word(entry)[0] = j(cave)
    word(entry)[1] = 0
end

-- No breakpoint while the scene plays. The number of each room the game
-- chooses is left in RAM, where it is read once a frame, and the game stops at
-- the door of the room until GATE is zero again.
local function watchRooms()
    if r32(SETRM) == j(ROOM_CAVE) then return end
    word(ROOM)[0], word(GATE)[0] = NO_ROOM, 0
    detour(SETRM, ROOM_CAVE, {
        0x3c088020, 0xad04e9f0, -- lui t0, 0x8020; sw a0, -0x1610(t0)
    })
    detour(CHANGE, CHANGE_CAVE, {
        0x3c088020, 0x24090001, -- lui t0, 0x8020; li t1, 1
        0xad09e9f4, 0x8d09e9f4, -- sw t1, -0x160c(t0); lw t1, -0x160c(t0)
        0x00000000, 0x1520fffd, -- nop; bnez t1, -3
        0x00000000, -- nop
    })
    PCSX.invalidateCache()
end

local function unhex(s)
    return (s:gsub('%x%x', function(h) return string.char(tonumber(h, 16)) end))
end

-- The answer is lines of "name value"; see scene.lua. For a room the scene
-- goes on to, it is the script and the font only.
local function parseRoom(body)
    local t = {}
    for name, value in body:gmatch('([%w]+) ([^\n]*)\n') do t[name] = value end
    for _, k in ipairs { 'script', 'font' } do
        if t[k] then
            local size, sum, hex = t[k]:match('^(%d+) (%d+) (%x+)$')
            t[k] = { size = tonumber(size), sum = tonumber(sum), bytes = unhex(hex) }
        end
    end
    return t
end

local function parse(body)
    local t = parseRoom(body)
    for _, k in ipairs { 'n', 'room', 'from', 'x', 'y', 'low', 'flag' } do t[k] = assert(tonumber(t[k]), k) end
    t.sets = {}
    for op, value in t.globals:gmatch('(%x+):(%d+)') do t.sets[#t.sets + 1] = { tonumber(op, 16), tonumber(value) } end
    return t
end

local points = {}

local function debugger(on)
    local settings = PCSX.settings.emulator.Debug
    if on then
        if scene.debug == nil then scene.debug = settings.Debug end
        settings.Debug = true
        collectgarbage('stop')
    elseif scene.debug ~= nil then
        for _, p in ipairs(points) do p:remove() end
        points = {}
        settings.Debug = scene.debug
        scene.debug = nil
        collectgarbage('restart')
    end
end

local function at(address, name, fn)
    points[#points + 1] = PCSX.addBreakpoint(address, 'Exec', 4, name, function()
        local ok, err = pcall(fn)
        if not ok then scene.error = tostring(err) end
        return true
    end)
end

local function writeJump(want)
    local s, i = word(JUMP), 1
    s[0] = 0x81000005 -- the player lets go: without it the room change expires
    for _, set in ipairs(want.sets) do
        s[i], s[i + 1] = set[1], set[2]
        i = i + 2
    end
    s[i], s[i + 1] = 0x9e000000 + want.room, want.from
    s[i + 2], s[i + 3], s[i + 4] = 0x9f000000 + want.low, want.y * 65536 + want.x, want.flag
    s[i + 5] = 0x17000000
end

local function overwrite(pointer, part)
    local buffer = mem + r32(pointer) % 0x200000
    if hash(buffer, part.size) ~= part.sum then return false end
    ffi.copy(buffer, part.bytes, #part.bytes)
    return true
end

-- follows: the game is on its way to the room by itself, and there is no jump.
local function watch(want, follows)
    local jumped, entered, script, fontNext = follows, follows, nil, nil
    scene.loaded = nil
    debugger(true)
    at(FIELD_OP, 'scene: jump', function()
        if jumped or not inField() then return end
        jumped = true
        writeJump(want)
        gpr.v0 = ffi.cast('int32_t', JUMP)
    end)
    at(SETRM, 'scene: room', function()
        if jumped and reg(gpr.a0) == want.room then entered = true end
    end)
    at(MALLOC, 'scene: size', function()
        if not entered or reg(gpr.ra) ~= ALLOC_RETURN then return end
        local caller, size = r32(reg(gpr.sp) + 24), r32(reg(gpr.a1) + 8)
        local part
        if caller == SCRIPT_ALLOC then
            script, fontNext = want.script and want.script.size == size, false
            part = script and want.script
        elseif caller == FONT_ALLOC then
            part = fontNext and want.font and want.font.size == size and want.font
            fontNext = part and true
        end
        if part then gpr.a0 = math.max(size, #part.bytes + (-#part.bytes) % 4) end
    end)
    at(SCRIPT_DONE, 'scene: script', function()
        if not entered then return end
        if script then fontNext = overwrite(SCRIPT_PTR, want.script) end
        if not follows then scene.translated = fontNext or false end
    end)
    at(FONT_DONE, 'scene: font', function()
        if not entered then return end
        if fontNext and want.font then overwrite(FONT_PTR, want.font) end
        scene.loaded = scene.frame
    end)
end

local function press(name, first)
    local button = PCSX.CONSTS.PAD.BUTTON[name]
    local pad = PCSX.SIO0.slots[1].pads[1]
    if scene.frame < first then return end
    if scene.frame % 100 == first % 100 then
        pad.setOverride(button)
    elseif scene.frame % 100 == (first + 8) % 100 then
        pad.clearOverride(button)
    end
end

local function letGo()
    local pad = PCSX.SIO0.slots[1].pads[1]
    pad.clearOverride(PCSX.CONSTS.PAD.BUTTON.CROSS)
    pad.clearOverride(PCSX.CONSTS.PAD.BUTTON.START)
end

local function become(state)
    scene.state, scene.frame = state, 0
end

local function begin(want)
    debugger(false)
    letGo()
    scene.want, scene.error, scene.loaded, scene.translated = want, nil, nil, nil
    scene.room, scene.asking, scene.text, scene.stopped = want.room, nil, nil, nil
    if not scene.start then
        become('boot')
        scene.opcodes = nil
        PCSX.hardResetEmulator()
    else
        become('load')
    end
    PCSX.resumeEmulator()
end

local steps = {}

-- From power on: CROSS through the title and New Game, START past the movie.
function steps.boot()
    if inField() and r32(GLOBALS) ~= 0 then
        if not scene.debug and #points == 0 then
            debugger(true)
            at(FIELD_OP, 'scene: first', function() if inField() then scene.opcodes = true end end)
        end
        if scene.opcodes then
            debugger(false)
            letGo()
            scene.start = PCSX.createSaveState()
            return become('load')
        end
    end
    press('CROSS', 1700)
    press('START', 1950)
    if scene.frame > BOOT_LIMIT then
        debugger(false)
        letGo()
        become('stuck')
    end
end

function steps.load()
    if scene.frame == 1 then
        PCSX.loadSaveState(scene.start)
    elseif scene.frame == 5 then
        guardVoices()
        watchRooms()
        watch(scene.want)
        become('jump')
    end
end

function steps.jump()
    if scene.error or scene.frame > GIVE_UP or scene.loaded and scene.frame > scene.loaded + 2 then
        debugger(false)
        scene.missed = not scene.loaded
        become(scene.missed and 'missed' or 'playing')
    end
end

-- The scene goes on to another room: its text is asked for at once.
local function follow(room)
    if room == scene.asking then return end
    scene.room, scene.asking, scene.text = room, nil, nil
    if room >= 0x800 then return end
    scene.asking = room
    local want = scene.want
    Support.File.httpRequest({ method = 'GET', url = scene.base .. '&p=scene-room&room=' .. room, timeout = 5000 },
        function(status, body, err)
            -- Another line or another room was chosen in the meantime.
            if scene.want ~= want or scene.asking ~= room then return end
            scene.asking = nil
            local ok, part = pcall(parseRoom, tostring(body or ''))
            if not err and status == 200 and ok and part.script then scene.text = part end
        end)
end

local function playing()
    return scene.state == 'playing' or scene.state == 'follow'
end

local function rooms()
    if not playing() or not inField() then return end
    -- The field executable comes back from the disc after a battle.
    if scene.frame % 30 == 0 then
        guardVoices()
        watchRooms()
    end
    local room = r32(ROOM)
    if r32(SETRM) ~= j(ROOM_CAVE) or room == NO_ROOM then return end
    word(ROOM)[0] = NO_ROOM
    follow(room)
end

-- The game is at the door of a room. It goes in when the text is here and the
-- breakpoints are set, a frame after them.
local function gate()
    if not inField() or r32(CHANGE) ~= j(CHANGE_CAVE) or r32(GATE) == 0 then return end
    scene.stopped = (scene.stopped or 0) + 1
    if playing() and scene.stopped <= GATE_LIMIT then
        if scene.asking then return end
        if scene.text then
            debugger(false)
            watch(scene.text, true)
            scene.text = nil
            scene.state, scene.followed = 'follow', scene.frame
            return
        end
    end
    scene.asking, scene.stopped = nil, nil
    word(GATE)[0] = 0
end

function steps.follow()
    if scene.error or scene.frame > scene.followed + GIVE_UP or scene.loaded and scene.frame > scene.loaded + 2 then
        debugger(false)
        scene.error, scene.state = nil, 'playing'
    end
end

scene.vsync = PCSX.Events.createEventListener('GPU::Vsync', function()
    scene.frame = scene.frame + 1
    local ok, err = pcall(function()
        rooms()
        local step = steps[scene.state]
        if step then step() end
        gate()
    end)
    if not ok then
        pcall(debugger, false)
        scene.error = tostring(err)
        become('missed')
    end
end)

-- The debugger's kernel checker stops at reads through a null pointer, which
-- this game makes in normal play. Only while the debugger is this script's.
scene.pause = PCSX.Events.createEventListener('ExecutionFlow::Pause', function()
    if scene.debug == nil then return end
    PCSX.nextTick(function() PCSX.resumeEmulator() end)
end)

-- One question at a time, about one a second.
local function ask()
    if scene.waiting then return end
    local now = os.time()
    if now == scene.asked then return end
    scene.asked, scene.waiting = now, true
    Support.File.httpRequest({ method = 'GET', url = scene.base .. '&p=scene&n=' .. scene.n .. '&s=' .. scene.state, timeout = 10000 },
        function(status, body, err)
            scene.waiting = nil
            if err or status ~= 200 then
                scene.lost = err and tostring(err) or 'HTTP ' .. tostring(status)
                return
            end
            scene.lost = nil
            body = tostring(body or '')
            if body == '' then return end
            local ok, want = pcall(parse, body)
            if not ok then
                scene.error = tostring(want)
                return
            end
            scene.n, scene.next = want.n, want
        end)
end

function scene.tick()
    ask()
    if scene.next and scene.disc() then
        local want = scene.next
        scene.next = nil
        begin(want)
    end
end

function scene.disc()
    local iso = PCSX.getCurrentIso()
    return iso and not iso:failed()
end

local function say(text)
    imgui.PushTextWrapPos(0)
    imgui.TextUnformatted(text)
    imgui.PopTextWrapPos()
end

function scene.lines()
    local out = {}
    if not scene.disc() then out[#out + 1] = texts.disc end
    local s = scene.state
    if s == 'load' then s = 'jump' end
    if s == 'follow' then s = 'playing' end
    if s == 'playing' then
        out[#out + 1] = texts.playing:format(scene.want.title)
        if texts[scene.want.kind] then out[#out + 1] = texts[scene.want.kind] end
        if not scene.translated then out[#out + 1] = texts.original end
    elseif s == 'missed' then
        out[#out + 1] = texts.failed:format(scene.error or 'the room did not load')
    else
        out[#out + 1] = texts[s]
    end
    if scene.lost then out[#out + 1] = texts.lost:format(scene.lost) end
    return out
end

if imgui then
    local previous = DrawImguiFrame
    function DrawImguiFrame()
        if previous then previous() end
        local ok, err = pcall(scene.tick)
        if not ok then scene.error = tostring(err) end
        -- Out of the way of the game's own texts.
        if (scene.state == 'playing' or scene.state == 'follow') and scene.frame > 300 and not scene.lost then return end
        imgui.SetNextWindowPos(40, 40, imgui.constant.Cond.FirstUseEver)
        imgui.SetNextWindowSize(460, 110, imgui.constant.Cond.FirstUseEver)
        if imgui.Begin(texts.title) then
            for _, text in ipairs(scene.lines()) do say(text) end
        end
        imgui.End()
    end
end
