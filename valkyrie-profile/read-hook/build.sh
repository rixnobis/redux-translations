#!/bin/sh
# Assembles hook.S into hook.bin, linked at 0x801fe000.
#   build.sh [out-dir]
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here}
mipsel-none-elf-gcc -c -x assembler-with-cpp -march=r3000 -mabi=32 -o "$out/hook.o" "$here/hook.S"
mipsel-none-elf-ld -T "$here/cave.ld" -o "$out/hook.elf" "$out/hook.o"
rm -f "$out/hook.bin"
mipsel-none-elf-objcopy -O binary "$out/hook.elf" "$out/hook.bin"
echo "wrote $out/hook.bin ($(wc -c < "$out/hook.bin") bytes); seek/read at:"
mipsel-none-elf-nm "$out/hook.elf" | grep -E ' (seek|read)$'
