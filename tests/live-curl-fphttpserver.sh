#!/usr/bin/env bash
# ===========================================================================
#  live-curl-fphttpserver.sh — horse-sse live transport gate (fphttpserver)
#  Builds SSEDemoFPH.lpr against Horse's default FPC provider (fphttpserver),
#  starts it, asserts that curl receives at least MIN_EVENTS SSE frames
#  within a 2-second window via plain HTTP/1.1.
#
#  A count >= MIN_EVENTS proves real-time streaming: if the transport were
#  buffering the full response, curl's 2 s timeout would expire before any
#  events arrive (the demo sends 10 events at 500 ms each = 5 s total).
#
#  Unlike the CrossSocket gate, NO extra libraries are needed: fphttpserver
#  is part of FPC's standard fcl-web package. Accepts both FPC trunk and
#  FPC 3.2.2 (no MODESWITCH FUNCTIONREFERENCES in this build path).
#
#  Usage:
#    tests/live-curl-fphttpserver.sh
#    HORSE_DIR=... tests/live-curl-fphttpserver.sh
#
#  Environment (all optional):
#    FPC              compiler binary          default: trunk then /usr/bin/fpc
#    HORSE_DIR        Horse checkout           default: <repos>/horse
#    PORT             listen port              default: 19102
#    MIN_EVENTS       min data: lines expected default: 2
#    OUT              temp dir for build artefacts
#
#  Exit codes:
#    0  gate passed
#    1  gate failed (not enough events, build error, server crash)
#    2  skipped (prerequisite missing -- not a failure)
# ===========================================================================
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
REPOS=$(dirname "$REPO_ROOT")

PORT=${PORT:-19102}
MIN_EVENTS=${MIN_EVENTS:-2}
OUT=${OUT:-$(mktemp -d /tmp/horse-sse-fph.XXXXXX)}
PROGRAM="$HERE/SSEDemoFPH.lpr"

HORSE_DIR=${HORSE_DIR:-$REPOS/horse}

# ── helpers ───────────────────────────────────────────────────────────────────
fail() { echo; echo " LIVE GATE FAILED — $1"; echo "(log: $OUT)"; exit 1; }
skip() { echo " SKIP — $1"; exit 2; }

# ── auto-detect FPC ───────────────────────────────────────────────────────────
if [ -z "${FPC:-}" ]; then
  FPC=""
  for _c in /usr/local/fpc-trunk/bin/fpc /usr/bin/fpc; do
    [ -x "$_c" ] && FPC="$_c" && break
  done
fi
[ -n "${FPC:-}" ] || skip "no FPC compiler found (tried trunk + /usr/bin/fpc; set FPC=)"

# ── prerequisite checks ───────────────────────────────────────────────────────
[ -x "$FPC" ]                       || skip "no compiler at $FPC (set FPC=)"
[ -f "$HORSE_DIR/src/Horse.pas" ]   || skip "no Horse at $HORSE_DIR (set HORSE_DIR=)"
[ -f "$PROGRAM" ]                   || fail "no demo program at $PROGRAM"
command -v curl >/dev/null 2>&1     || skip "curl not installed"

# ── derive RTL + package unit path ────────────────────────────────────────────
FPC_VER=$("$FPC" -iV 2>/dev/null)
FPC_TARGET="$("$FPC" -iTP)-$("$FPC" -iTO)"
FPC_UNITS=""
for _c in \
  "$(dirname "$(dirname "$FPC")")/lib/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/local/fpc-trunk/lib/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/lib/x86_64-linux-gnu/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/lib/fpc/$FPC_VER/units/$FPC_TARGET"; do
  if [ -f "$_c/rtl/system.ppu" ]; then FPC_UNITS="$_c"; break; fi
done
[ -n "$FPC_UNITS" ] || skip "no RTL for fpc $FPC_VER ($FPC_TARGET) — set FPC_UNITS="

# fphttpserver lives in fcl-web; confirm it is present under the unit tree.
if [ ! -f "$FPC_UNITS/fcl-web/fphttpserver.ppu" ]; then
  skip "fphttpserver.ppu not found under $FPC_UNITS/fcl-web — fcl-web package not installed"
fi

LIB_PATHS=()
for _d in /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu; do
  [ -d "$_d" ] && LIB_PATHS+=("-Fl$_d")
done
mkdir -p "$OUT"

# ── build ─────────────────────────────────────────────────────────────────────
echo "=== horse-sse fphttpserver live gate ==="
echo "compiler:  $FPC  $FPC_VER ($FPC_TARGET)"
echo "horse:     $HORSE_DIR"
echo "horse-sse: $REPO_ROOT"
echo "fcl-web:   $FPC_UNITS/fcl-web"
echo "port:      $PORT"
echo "out:       $OUT"
echo

echo "--- build ---"
"$FPC" -n -B -MDelphi -O2 \
  "-Fu$FPC_UNITS/*" \
  "-Fu$HORSE_DIR/src" \
  "-Fu$REPO_ROOT/src" \
  "${LIB_PATHS[@]}" \
  "-FU$OUT" "-FE$OUT" \
  "$PROGRAM" > "$OUT/build.log" 2>&1
BUILD_RC=$?
if [ "$BUILD_RC" -ne 0 ]; then
  echo "Build FAILED (fpc exit $BUILD_RC):"
  tail -30 "$OUT/build.log"
  fail "build failed — see $OUT/build.log"
fi
echo "build ok"

EXE="$OUT/SSEDemoFPH"
[ -x "$EXE" ] || fail "demo binary not found at $EXE"

# ── start server ──────────────────────────────────────────────────────────────
echo
echo "--- start server ---"
PORT=$PORT "$EXE" > "$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap "kill '$SERVER_PID' 2>/dev/null; wait '$SERVER_PID' 2>/dev/null" EXIT

# Wait for /ping to answer (proves fphttpserver is fully ready, not just the port).
READY=0
for _i in $(seq 1 40); do
  RESP=$(curl -s --max-time 1 "http://127.0.0.1:${PORT}/ping" 2>/dev/null)
  if [ "$RESP" = "pong" ]; then READY=1; break; fi
  sleep 0.3
done
if [ "$READY" -ne 1 ]; then
  echo "Server log:"
  cat "$OUT/server.log"
  fail "server did not answer GET /ping within 12 s"
fi
echo "server ready (pid $SERVER_PID)"

# ── run curl ──────────────────────────────────────────────────────────────────
echo
echo "--- curl --max-time 2 GET /events ---"
# fphttpserver is single-threaded: /events blocks the server for the duration
# of the SSE session. Exit status is non-zero when cut short by --max-time;
# that is expected.
curl -sN --max-time 2 "http://127.0.0.1:${PORT}/events" > "$OUT/curl.out" 2>&1 || true

# ── assert ────────────────────────────────────────────────────────────────────
echo
echo "--- captured frames ---"
cat "$OUT/curl.out"
echo

# grep -c exits 1 on no matches; capture count then reset to 0 on non-zero exit.
COUNT=$(grep -c '^data:' "$OUT/curl.out" 2>/dev/null) || COUNT=0
echo "data: lines received in 2 s: $COUNT  (need >= $MIN_EVENTS)"

echo "--- server log ---"
cat "$OUT/server.log"

if [ "$COUNT" -lt "$MIN_EVENTS" ]; then
  fail "$COUNT data: lines in 2 s — expected >= $MIN_EVENTS; fphttpserver may be buffering the response or not flushing in real time"
fi

# Every data: line must have a space after the colon.
if grep -q '^data:[^ ]' "$OUT/curl.out" 2>/dev/null; then
  fail "malformed data: line (missing space after colon)"
fi

echo
echo "==========================================================================="
echo " LIVE GATE PASSED   ($COUNT data: lines in 2 s, HTTP/1.1 / fphttpserver)"
echo "==========================================================================="
exit 0
