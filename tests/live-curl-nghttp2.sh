#!/usr/bin/env bash
# ===========================================================================
#  live-curl-nghttp2.sh — horse-sse live transport gate over h2c (nghttp2)
#  Builds SSEDemoNghttp2.lpr against horse-provider-nghttp2, starts it,
#  asserts that curl receives at least MIN_EVENTS SSE frames within a 2 s
#  window via HTTP/2 clear-text (h2c, --http2-prior-knowledge).
#
#  A count >= MIN_EVENTS proves real-time streaming over h2c: if the
#  transport were buffering, curl's 2 s timeout would expire before any
#  events arrive (the demo sends 10 events at 500 ms each = 5 s total).
#
#  Usage:
#    tests/live-curl-nghttp2.sh
#    HORSE_DIR=... DNG_DIR=... NGHTTP2_PROVIDER_DIR=... tests/live-curl-nghttp2.sh
#
#  Environment (all optional):
#    FPC                    compiler binary       default: trunk, then /usr/bin/fpc
#    HORSE_DIR              Horse checkout        default <repos>/horse
#    DNG_DIR                Delphi-nghttp2        default <repos>/Delphi-nghttp2
#    NGHTTP2_PROVIDER_DIR   horse-provider-nghttp2 default <repos>/horse-provider-nghttp2
#    PORT                   listen port           default 19100
#    MIN_EVENTS             min data: lines       default 2
#    OUT                    temp dir for artefacts
#
#  Exit codes:
#    0  gate passed
#    1  gate failed (not enough events, build error, server crash)
#    2  skipped (prerequisite missing — not a failure)
#
#  Build requirements:
#    * FPC 3.2.2 or later — no MODESWITCH FUNCTIONREFERENCES dependency
#    * horse-provider-nghttp2/src and Delphi-nghttp2/src in search path
#    * libnghttp2.so.14 (or similar) on the system path at runtime
#    * -dNGHTTP2_GRPC_NO_FFI to drop libffi dependency
#    * -dHORSE_NGHTTP2_NO_GRPC on FPC < 3.3.1 (gRPC generics need trunk)
# ===========================================================================
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
REPOS=$(dirname "$REPO_ROOT")

PORT=${PORT:-19100}
MIN_EVENTS=${MIN_EVENTS:-2}
OUT=${OUT:-$(mktemp -d /tmp/horse-sse-nghttp2.XXXXXX)}
PROGRAM="$HERE/SSEDemoNghttp2.lpr"

HORSE_DIR=${HORSE_DIR:-$REPOS/horse}
DNG_DIR=${DNG_DIR:-$REPOS/Delphi-nghttp2}
NGHTTP2_PROVIDER_DIR=${NGHTTP2_PROVIDER_DIR:-$REPOS/horse-provider-nghttp2}

# ── helpers ──────────────────────────────────────────────────────────────────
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
[ -x "$FPC" ]                                        || skip "no compiler at $FPC (set FPC=)"
[ -f "$HORSE_DIR/src/Horse.pas" ]                    || skip "no Horse at $HORSE_DIR (set HORSE_DIR=)"
[ -f "$DNG_DIR/src/Nghttp2.Server.pas" ]              || skip "no Delphi-nghttp2 at $DNG_DIR (set DNG_DIR=)"
[ -d "$NGHTTP2_PROVIDER_DIR/src" ]                   || skip "no nghttp2 provider at $NGHTTP2_PROVIDER_DIR (set NGHTTP2_PROVIDER_DIR=)"
[ -f "$PROGRAM" ]                                    || fail "no demo program at $PROGRAM"
command -v curl >/dev/null 2>&1                      || skip "curl not installed"

# ── check libnghttp2 at runtime ───────────────────────────────────────────────
NGHTTP2_LIB=""
if command -v ldconfig >/dev/null 2>&1; then
  NGHTTP2_LIB=$(ldconfig -p 2>/dev/null | grep 'libnghttp2\.so' | head -1)
fi
[ -n "$NGHTTP2_LIB" ] || NGHTTP2_LIB=$(find /usr/lib /lib -maxdepth 4 -name 'libnghttp2.so*' -print -quit 2>/dev/null)
[ -n "$NGHTTP2_LIB" ] || skip "libnghttp2 not found (install libnghttp2-dev or set LD_LIBRARY_PATH)"

# ── derive RTL path ───────────────────────────────────────────────────────────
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

# ── auto-detect gRPC define ───────────────────────────────────────────────────
# FPC < 3.3.1: gRPC generic code doesn't compile; drop it for the gate.
FPC_FULLVERSION=$(echo "$FPC_VER" | awk -F. '{printf "%d%02d%02d", $1, $2, $3+0}')
GRPC_DEFINE=""
if [ "${FPC_FULLVERSION:-0}" -lt 030301 ]; then
  GRPC_DEFINE="-dHORSE_NGHTTP2_NO_GRPC"
fi

LIB_PATHS=()
for _d in /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu; do
  [ -d "$_d" ] && LIB_PATHS+=("-Fl$_d")
done
mkdir -p "$OUT"

# ── build ─────────────────────────────────────────────────────────────────────
echo "=== horse-sse nghttp2 live gate ==="
echo "compiler:    $FPC  $FPC_VER ($FPC_TARGET)"
echo "horse:       $HORSE_DIR"
echo "dng:         $DNG_DIR"
echo "ng-provider: $NGHTTP2_PROVIDER_DIR"
echo "libnghttp2:  $NGHTTP2_LIB"
echo "port:        $PORT"
echo "out:         $OUT"
[ -n "$GRPC_DEFINE" ] && echo "grpc define: $GRPC_DEFINE (FPC < 3.3.1)"
echo

echo "--- build ---"
"$FPC" -n -B -MDelphi -O2 \
  -dHORSE_PROVIDER_NGHTTP2 \
  -dNGHTTP2_GRPC_NO_FFI \
  ${GRPC_DEFINE:+"$GRPC_DEFINE"} \
  "-Fu$FPC_UNITS/*" \
  "-Fu$HORSE_DIR/src" \
  "-Fu$DNG_DIR/src" \
  "-Fu$NGHTTP2_PROVIDER_DIR/src" \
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

EXE="$OUT/SSEDemoNghttp2"
[ -x "$EXE" ] || fail "demo binary not found at $EXE"

# ── start server ──────────────────────────────────────────────────────────────
echo
echo "--- start server ---"
PORT=$PORT "$EXE" > "$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap "kill '$SERVER_PID' 2>/dev/null; wait '$SERVER_PID' 2>/dev/null" EXIT

# Wait for /ping to answer via h2c (proves the HTTP/2 stack is fully ready,
# not just the TCP listener).
READY=0
for _i in $(seq 1 40); do
  RESP=$(curl -s --http2-prior-knowledge --max-time 1 \
    "http://127.0.0.1:${PORT}/ping" 2>/dev/null)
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
echo "--- curl --http2-prior-knowledge --max-time 2 GET /events ---"
curl -sN --http2-prior-knowledge --max-time 2 \
  "http://127.0.0.1:${PORT}/events" > "$OUT/curl.out" 2>&1 || true

# ── assert ────────────────────────────────────────────────────────────────────
echo
echo "--- captured frames ---"
cat "$OUT/curl.out"
echo

COUNT=$(grep -c '^data:' "$OUT/curl.out" 2>/dev/null) || COUNT=0
echo "data: lines received in 2 s: $COUNT  (need >= $MIN_EVENTS)"

echo "--- server log ---"
cat "$OUT/server.log"

if [ "$COUNT" -lt "$MIN_EVENTS" ]; then
  fail "$COUNT data: lines in 2 s — expected >= $MIN_EVENTS; events may be buffered or h2c framing broken"
fi

if grep -q '^data:[^ ]' "$OUT/curl.out" 2>/dev/null; then
  fail "malformed data: line (missing space after colon)"
fi

echo
echo "==========================================================================="
echo " LIVE GATE PASSED   ($COUNT data: lines in 2 s, h2c)"
echo "==========================================================================="
exit 0
