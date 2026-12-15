#!/bin/bash
# remote.client's real transport against Redux's own web server, in one run.
#   common/remote-client-live.sh [pcsx-redux-tests binary]   (env: REMOTE_CLIENT_BREAK=method|auth, OUT)
#   LIVE_LUA=editor-live.lua common/remote-client-live.sh ... runs the editor-level suite (EDITOR_BREAK=queue|refresh)
# The tests binary only runs its built-in suites, and its LuaHttpRequest case
# does `require 'tests.lua.http-request'` with ./?.lua on the path, so a scratch
# directory supplies that module name (a symlink to remote-client-live.lua)
# next to links to the Redux sources it expects (src, third_party).
BIN=${1:-pcsx-redux-tests}
# The run happens from a scratch directory, so a relative binary path or OUT is
# made absolute first (a bare name is still looked up on PATH).
case "$BIN" in */*) BIN=$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN") ;; esac
REDUX=${REDUX_SRC:-$(cd "$(dirname "$BIN")" && pwd)}
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-${TMPDIR:-/tmp}/remote-client-live}
mkdir -p "$OUT" && OUT=$(cd "$OUT" && pwd)
rm -rf "$OUT"; mkdir -p "$OUT/work/a/b/tests/lua"
W=$OUT/work/a/b
ln -s "$REDUX/src" "$W/src"; ln -s "$REDUX/third_party" "$W/third_party"
ln -s "$HERE/${LIVE_LUA:-remote-client-live.lua}" "$W/tests/lua/http-request.lua"
cd "$W" || exit 2
TRANSLATIONS_COMMON=$HERE REMOTE_CLIENT_PORT=18197 REMOTE_CLIENT_BREAK=$REMOTE_CLIENT_BREAK EDITOR_BREAK=$EDITOR_BREAK \
    nice -n 19 "$BIN" --gtest_filter='LuaHttpRequest.*' >"$OUT/run.log" 2>&1
rc=$?
grep -E '^(PASS|FAIL)|^summary:' "$OUT/run.log"
echo "exit $rc (full log $OUT/run.log)"
exit $rc
