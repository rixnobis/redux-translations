ENTRY(seek)
SECTIONS { .text 0x801fe000 : AT(0) { *(.text) *(.data) *(.rodata*) } /DISCARD/ : { *(.MIPS.abiflags) *(.reginfo) *(.gnu.attributes) } }
