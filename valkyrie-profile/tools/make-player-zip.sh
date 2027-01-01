#!/bin/sh
# Assemble the players' zip: the disc files in, one translated image out.
#   make-player-zip.sh <translation.sqlite> <output.zip> [main-menu-dir]
# The database goes in with the current text of each line and nothing else: no
# history, no names, no notes. Give it a copy made with sqlite3's .backup, never
# the file a server has open. The game's font isn't in the zip: disc-font.lua
# reads it off the player's disc.
set -e
db=$1
out=$2
menu=$3
[ -f "$db" ] && [ -n "$out" ] || {
    echo "usage: $0 <translation.sqlite> <output.zip> [main-menu-dir]" >&2
    exit 1
}
here=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
for m in boot player base64 constants filemap font languages fontedit index text disasm scripts room arcgfx \
    carc cscript slz utils vfs tdb preview undub build disc-font glyph-places; do
    cp "$here/$m.lua" "$stage/"
done
cp "$here/player-autoexec.lua" "$stage/autoexec.lua"
mkdir "$stage/common"
cp "$here/../common/tdb.lua" "$stage/common/"
if [ -n "$menu" ]; then
    [ -f "$menu/00001.ips" ] && [ -f "$menu/00007.tim" ] || {
        echo "$menu needs 00001.ips and 00007.tim" >&2
        exit 1
    }
    mkdir "$stage/main-menu"
    cp "$menu/00001.ips" "$menu/00007.tim" "$stage/main-menu/"
fi
sqlite3 "$db" ".backup '$stage/translation.sqlite'"
sqlite3 "$stage/translation.sqlite" "PRAGMA journal_mode=DELETE; DELETE FROM history; DELETE FROM glyph_history;
    DELETE FROM strings WHERE deleted_at IS NOT NULL; DELETE FROM glyphs WHERE deleted_at IS NOT NULL;
    UPDATE strings SET author = NULL, note = NULL; UPDATE glyphs SET author = NULL, note = NULL; VACUUM;" >/dev/null
[ "$(sqlite3 "$stage/translation.sqlite" 'SELECT count(*) FROM strings')" -gt 0 ] || { echo "no text in $db" >&2; exit 1; }
mkdir -p "$(dirname "$out")"
out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out")
rm -f "$out"
(cd "$stage" && zip -q -X -9 -r -D "$out" .)
echo "wrote $out ($(find "$stage" -type f | wc -l) files, $(sqlite3 "$stage/translation.sqlite" 'SELECT count(*) FROM strings') lines of text)"
