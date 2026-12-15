#!/bin/bash
# Two translators against the remote backend over real HTTP through Redux.
#   common/remote-live.sh [pcsx-redux binary]   (env: PORT, TOKEN_MARIE, OUT)
BIN=${1:-pcsx-redux}
PORT=${PORT:-18941}
TOKEN_MARIE=${TOKEN_MARIE:-tok-marie}
OUT=${OUT:-${TMPDIR:-/tmp}/remote-live}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
PIDFILE=$OUT/redux.pid
URL=http://127.0.0.1:$PORT/api/v1/lua/tdb

if ss -ltn | grep -q ":$PORT "; then echo "FAIL port $PORT already in use"; exit 2; fi
rm -f "$OUT/dump.txt" "$OUT/server.log"
REMOTE_LIVE_DB=$OUT/live.sqlite REMOTE_LIVE_DUMP=$OUT/dump.txt rm -f "$OUT/live.sqlite"
REMOTE_LIVE_DB=$OUT/live.sqlite REMOTE_LIVE_DUMP=$OUT/dump.txt \
    nohup "$BIN" -cli -testmode -no-ui -webserver -webserver-port "$PORT" -dofile "$HERE/remote-live.lua" \
    >"$OUT/server.log" 2>&1 &
echo $! > "$PIDFILE"
cleanup() { kill "$(cat "$PIDFILE")" 2>/dev/null; }
trap cleanup EXIT

up=0
for i in $(seq 1 60); do
    if ss -ltn | grep -q ":$PORT "; then up=1; break; fi
    sleep 1
done
if [ $up = 0 ]; then echo "FAIL server never listened"; exit 2; fi

# The port listens well before the handler answers (first request can take ~25 s): probe until it does.
ready=0
for i in $(seq 1 40); do
    code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL")
    if [ "$code" != 000 ]; then ready=1; break; fi
done
if [ $ready = 0 ]; then echo "FAIL server never answered"; exit 2; fi

pass=0; fail=0
ok()  { echo "PASS $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }
# check NAME GOT WANT
chk() { if [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2' want '$3'"; fi; }
# contains NAME HAYSTACK NEEDLE
has() { case "$2" in *"$3"*) ok "$1";; *) bad "$1: '$3' not in body: $2";; esac; }

# Percent-escape like remote.lua's esc: everything but unreserved.
esc() { local s=$1 o= c i; for ((i=0;i<${#s};i++)); do c=${s:i:1}; case $c in [A-Za-z0-9._~-]) o+=$c;; *) o+=$(printf '%%%02X' "'$c");; esac; done; printf %s "$o"; }
# Record from sorted key/value pairs: enc k1 v1 k2 v2 ... (v already tagged)
enc() { local o= first=1; while [ $# -gt 0 ]; do [ $first = 1 ] || o+='&'; first=0; o+="$(esc "$1")=$(esc "$2")"; shift 2; done; printf %s "$o"; }

# call TOKEN op=... fields... ; sets STATUS and BODY
call() {
    local tok=$1; shift
    local args=() f
    for f in "$@"; do args+=(--data-urlencode "$f"); done
    local resp
    resp=$(curl -s -m 10 -w '\n%{http_code}' -X POST -H "Authorization: Bearer $tok" \
        -H 'Content-Type: application/x-www-form-urlencoded' "${args[@]}" "$URL")
    STATUS=${resp##*$'\n'}
    BODY=${resp%$'\n'*}
}

recA=$(enc idx n:3 key s:k1 srcHash s:h status n:1 tokens 's:{{ch="B"},{ch="o"}}')
recB=$(enc idx n:3 key s:k1 srcHash s:h status n:1 tokens 's:{{ch="X"}}')
recC=$(enc idx n:3 key s:k1 srcHash s:h status n:1 tokens 's:{{ch="Y"}}')

call "$TOKEN_MARIE" op=put "rec=$recA" expected=0 now=1
chk "marie first write status" "$STATUS" 200
has "marie write stamped author=marie" "$BODY" "author=s%3Amarie"
has "marie write is version 1" "$BODY" "version=n%3A1"

call tok-jean op=get key=k1 idx=3
chk "jean get status" "$STATUS" 200
has "jean sees marie's row" "$BODY" "author=s%3Amarie"

call tok-jean op=put "rec=$recB" expected=1 now=2
chk "jean write at expected=1 status" "$STATUS" 200
has "jean write is version 2" "$BODY" "version=n%3A2"
has "jean write authored by jean" "$BODY" "author=s%3Ajean"

call "$TOKEN_MARIE" op=put "rec=$recC" expected=1 now=3
chk "marie stale write status" "$STATUS" 409
has "409 body carries jean's row" "$BODY" "author=s%3Ajean"
has "409 body carries version 2" "$BODY" "version=n%3A2"

call tok-nobody op=get key=k1 idx=3
chk "unknown token status" "$STATUS" 401

call tok-jean op=history key=k1 idx=3
chk "history status" "$STATUS" 200
has "history has marie" "$BODY" "author=s%3Amarie"
has "history has jean" "$BODY" "author=s%3Ajean"
chk "history has two versions" "$(printf '%s\n' "$BODY" | grep -c .)" 2

echo "summary: $pass passed, $fail failed"
[ $fail = 0 ]
