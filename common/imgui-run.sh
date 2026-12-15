#!/bin/bash
# Real-GUI run of the Translate tab over the remote backend (imgui-run.lua).
#   common/imgui-run.sh <pcsx-redux GUI binary> <outdir> [token]
# token defaults to tok-marie; tok-wrong is the negative control.
# Starts Xvfb, one server Redux (-cli -no-ui -webserver) and one GUI client
# Redux, takes an `import -window root` screenshot at every ready-<step> the
# client writes, then stops its own processes by pid.
BIN=$1; OUT=$2; TOK=${3:-tok-marie}
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${IMGUI_PORT:-18951}; DISP=${IMGUI_DISPLAY:-:97}
mkdir -p "$OUT"; rm -f "$OUT"/ready-* "$OUT"/ack-* "$OUT"/server.tdb*
export TRANSLATIONS_COMMON=$HERE IMGUI_OUT=$OUT IMGUI_PORT=$PORT
ss -lnt | grep -q ":$PORT " && { echo "port $PORT busy"; exit 2; }
Xvfb $DISP -screen 0 1600x1000x24 >"$OUT/xvfb.log" 2>&1 & XPID=$!
sleep 2
IMGUI_ROLE=server nice -n 19 "$BIN" -cli -no-ui -webserver -webserver-port $PORT -dofile "$HERE/imgui-run.lua" >"$OUT/server.log" 2>&1 & SPID=$!
sleep 6
DISPLAY=$DISP IMGUI_ROLE=client VP_TDB_URL=http://127.0.0.1:$PORT/api/v1/lua/tdb VP_TDB_TOKEN=$TOK \
    nice -n 19 "$BIN" -dofile "$HERE/imgui-run.lua" >"$OUT/client.log" 2>&1 & CPID=$!
for _ in $(seq 1 600); do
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
SRV=$(for p in $(pgrep -u $(id -u) -x pcsx-redux); do tr "\0" "\n" <"/proc/$p/environ" 2>/dev/null | grep -qxF "IMGUI_OUT=$OUT" && echo $p; done)
kill $CPID $SPID $SRV $XPID 2>/dev/null; sleep 2; kill -9 $CPID $SPID $SRV $XPID 2>/dev/null; wait 2>/dev/null
sha256sum "$OUT"/*.png
