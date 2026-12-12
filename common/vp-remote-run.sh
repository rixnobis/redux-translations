#!/bin/bash
# Real-GUI run of the Valkyrie Profile Translate tab over the remote backend
# (vp-remote-run.lua), on a real room script of the USA disc.
#   VP_DISC1=<disc1.cue> common/vp-remote-run.sh <pcsx-redux GUI binary> <outdir> [token]
# token defaults to tok-marie; tok-wrong is the negative control (runs only the
# open and save steps). Needs valkyrie-profile/font-database.lua (game data from
# the release zip, never in the repository) and Xvfb plus ImageMagick `import`.
# Optional: VP_DISC_JP=<JP disc 1 .cue> fills the Japanese original column,
# VPRUN_ROOM=<path substring> picks the room, VPRUN_PORT / VPRUN_DISPLAY.
# Starts Xvfb, one server Redux (-cli -no-ui -webserver) and one GUI client
# Redux on the disc, takes an `import -window root` screenshot at every
# ready-<step> the client writes, then stops its own processes by pid.
BIN=$1; OUT=$2; TOK=${3:-tok-marie}
: "${VP_DISC1:?set VP_DISC1 to the USA disc 1 .cue}"
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${VPRUN_PORT:-18952}; DISP=${VPRUN_DISPLAY:-:98}
[ "$TOK" = tok-wrong ] && export VPRUN_STEPS=negative
mkdir -p "$OUT"; rm -f "$OUT"/ready-* "$OUT"/ack-* "$OUT"/server.tdb* "$OUT"/*-steps.log "$OUT"/*.png
export TRANSLATIONS_COMMON=$HERE VPRUN_VP=$HERE/../valkyrie-profile VPRUN_OUT=$OUT VPRUN_PORT=$PORT
[ -e "$VPRUN_VP/font-database.lua" ] || { echo "missing $VPRUN_VP/font-database.lua"; exit 2; }
for _ in $(seq 1 20); do ss -lnt | grep -q ":$PORT " || break; sleep 1; done
ss -lnt | grep -q ":$PORT " && { echo "port $PORT busy"; exit 2; }
Xvfb $DISP -screen 0 1600x1000x24 >"$OUT/xvfb.log" 2>&1 & XPID=$!
sleep 2
VPRUN_ROLE=server nice -n 19 "$BIN" -cli -no-ui -webserver -webserver-port $PORT -dofile "$HERE/vp-remote-run.lua" >"$OUT/server.log" 2>&1 & SPID=$!
# The server instance takes a while to load under load: wait for it to say so.
for _ in $(seq 1 120); do grep -qs 'server up' "$OUT/server-steps.log" && break; sleep 1; done
grep -qs 'server up' "$OUT/server-steps.log" || { echo "server did not come up"; kill $SPID $XPID; exit 3; }
DISPLAY=$DISP VPRUN_ROLE=client VP_TDB_URL=http://127.0.0.1:$PORT/api/v1/lua/tdb VP_TDB_TOKEN=$TOK \
    nice -n 19 "$BIN" -stdout -iso "$VP_DISC1" -dofile "$HERE/vp-remote-run.lua" >"$OUT/client.log" 2>&1 & CPID=$!
for _ in $(seq 1 ${VPRUN_TICKS:-1800}); do
    for r in "$OUT"/ready-*; do
        [ -e "$r" ] || continue
        n=${r##*/ready-}
        [ -e "$OUT/ack-$n" ] && continue
        sleep 0.5
        DISPLAY=$DISP import -window root "$OUT/$n.png"
        touch "$OUT/ack-$n"
    done
    kill -0 $CPID 2>/dev/null || break
    sleep 0.5
done
SRV=$(for p in $(pgrep -u $(id -u) -x pcsx-redux); do tr "\0" "\n" <"/proc/$p/environ" 2>/dev/null | grep -qxF "VPRUN_OUT=$OUT" && echo $p; done)
kill $CPID $SPID $SRV $XPID 2>/dev/null; sleep 2; kill -9 $CPID $SPID $SRV $XPID 2>/dev/null; wait 2>/dev/null
sha256sum "$OUT"/*.png
