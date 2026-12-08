# Read hook

Serves Valkyrie Profile's file loads from the host through PCDRV: `cdSeekFile`
and `cdReadFile` (indexes to LBA to bytes, `cdLoadFile` and the index read
included) are replaced by 516 bytes of MIPS that `PClseek` and `PCread` a
host image of the disc's data area. The drive is not used for those loads.

- `hook.S`, `cave.ld`, `build.sh`: the code, linked at 0x801fe000 (the top of
  the heap, below the stack: the game writes nothing there after boot).
  Not 0x8002d810: that is the game's gp-relative data.
- `mkimg.lua`: writes `VALKYRIE.IMG`, the data area as 2048-byte sectors from
  LBA 0 (the first 150 are zero). `VP_IMG=<out> VP_SECTORS=310565` with the
  USA disc 1 loaded.
- `install.lua`: installs it in Redux at gameBoot (`-interpreter -debugger
  -pcdrv -pcdrvbase=<dir with VALKYRIE.IMG>`), counts the hooked loads.

Measured in Redux (USA disc 1): the title menu and the prologue's first room
render through it, 16 hooked loads by frame 4000, the index read included.
Not covered: XA, STR and the opening movie (unmeasured past the title), and
real hardware.
