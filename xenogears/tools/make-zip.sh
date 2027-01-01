#!/bin/sh
# Assemble the Xenogears archive for PCSX-Redux.
#   make-zip.sh <output.zip>
set -e
out=$1
[ -n "$out" ] || {
    echo "usage: $0 <output.zip>" >&2
    exit 1
}
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$(dirname "$out")"
out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out")
rm -f "$out"
zip -qj "$out" "$here"/autoexec.lua "$here"/xenogears.lua "$here"/xenogears-disc.lua \
    "$here"/xenogears.tbl "$here"/../common/reader.lua
echo "wrote $out"
