#!/bin/sh
# Assemble vp-translate.zip, the Valkyrie Profile editor as a PCSX-Redux archive.
#   make-zip.sh <font-database.lua> <output.zip> [main-menu-dir]
# font-database.lua is the game's font with a character per glyph; it is game
# data, so it is an input here and never part of the repository. So is the
# optional main-menu-dir, which holds 00001.ips and 00007.tim.
set -e
font=$1
out=$2
menu=$3
[ -f "$font" ] && [ -n "$out" ] || {
    echo "usage: $0 <font-database.lua> <output.zip>" >&2
    exit 1
}
here=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
(cd "$here" && ls *.lua | grep -v -e '-test\.lua$' -e '-gen\.lua$' -e '^main\.lua$' -e '^player' -e '^font-database\.lua$') |
    while read -r f; do cp "$here/$f" "$stage/"; done
cp "$font" "$stage/font-database.lua"
if [ -n "$menu" ]; then
    [ -f "$menu/00001.ips" ] && [ -f "$menu/00007.tim" ] || {
        echo "$menu needs 00001.ips and 00007.tim" >&2
        exit 1
    }
    mkdir "$stage/main-menu"
    cp "$menu/00001.ips" "$menu/00007.tim" "$stage/main-menu/"
fi
mkdir "$stage/common"
for f in "$here"/../common/*.lua "$here"/../common/*.js; do
    case "$f" in *-test.lua) ;; *) cp "$f" "$stage/common/" ;; esac
done
mkdir -p "$(dirname "$out")"
out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out")
rm -f "$out"
(cd "$stage" && zip -q -X -9 -r -D "$out" .)
echo "wrote $out ($(find "$stage" -type f | wc -l) files)"
