-- Puts the read hook into a running Valkyrie Profile (USA disc 1) at gameBoot:
-- the code at 0x801fe000, two jumps over cdSeekFile and cdReadFile. Needs
-- -interpreter -debugger for the execution breakpoint and -pcdrv with
-- -pcdrvbase on a directory holding VALKYRIE.IMG (mkimg.lua writes it).
--
--   VP_HOOK_BIN=<hook.bin> dofile('install.lua')
--
-- VP.readHook.calls counts the hooked loads.
VP = VP or {}
VP.readHook = { calls = { seek = 0, read = 0 } }
local ffi = require('ffi')
local CAVE, READ, GAME_BOOT = 0x801fe000, 0x801fe080, 0x80010650
local CD_SEEK_FILE, CD_READ_FILE = 0x8001175c, 0x8001190c
local f = assert(io.open(assert(os.getenv('VP_HOOK_BIN'), 'set VP_HOOK_BIN'), 'rb'))
local code = f:read('*a')
f:close()
local function jump(target) return 0x08000000 + bit.band(bit.rshift(target, 2), 0x3ffffff) end
local installed = false
PCSX.addBreakpoint(GAME_BOOT, 'Exec', 4, 'vp read hook install', function()
    if installed then return end
    installed = true
    local mem = PCSX.getMemPtr()
    ffi.copy(mem + bit.band(CAVE, 0x1fffff), code, #code)
    local function w32(addr, v) ffi.cast('uint32_t*', mem + bit.band(addr, 0x1fffff))[0] = v end
    w32(CD_SEEK_FILE, jump(CAVE)) w32(CD_SEEK_FILE + 4, 0)
    w32(CD_READ_FILE, jump(READ)) w32(CD_READ_FILE + 4, 0)
end, 'gameBoot')
PCSX.addBreakpoint(CAVE, 'Exec', 4, 'vp read hook seek', function() VP.readHook.calls.seek = VP.readHook.calls.seek + 1 end, 'hookSeek')
PCSX.addBreakpoint(READ, 'Exec', 4, 'vp read hook read', function() VP.readHook.calls.read = VP.readHook.calls.read + 1 end, 'hookRead')
