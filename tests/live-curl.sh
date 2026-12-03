#!/usr/bin/env bash
# ===========================================================================
#  live-curl.sh — horse-sse live transport gate
#  Builds SSEDemo.lpr against CrossSocket, starts it, asserts that curl
#  receives at least MIN_EVENTS SSE frames within a 2-second window.
#
#  A count ≥ MIN_EVENTS proves real-time streaming: if the transport were
#  buffering the full response, curl's 2 s timeout would expire before any
#  events arrive (the demo sends 10 events at 500 ms each = 5 s total).
#
#  Usage:
#    tests/live-curl.sh
#    HORSE_DIR=... DCS_DIR=... CS_PROVIDER_DIR=... tests/live-curl.sh
#
#  Environment (all optional):
#    FPC              compiler binary          default /usr/local/fpc-trunk/bin/fpc
#    HORSE_DIR        Horse checkout           default <repos>/horse
#    DCS_DIR          Delphi-Cross-Socket      default <repos>/Delphi-Cross-Socket
#    CS_PROVIDER_DIR  horse-provider-cs        default <repos>/horse-provider-crosssocket
#    LAZARUS_DIR      Lazarus source tree      used to find LazUtils/Masks
#    PORT             listen port              default 19099
#    MIN_EVENTS       min data: lines expected default 2
#    OUT              temp dir for build artefacts
#
#  Exit codes:
#    0  gate passed
#    1  gate failed (not enough events, build error, server crash)
#    2  skipped (prerequisite missing — not a failure)
#
#  Build requirements (from Delphi-Cross-Socket/BUILDING-FPC.md):
#    * FPC 3.3.1 trunk — zLib.inc uses {$MODESWITCH FUNCTIONREFERENCES} absent in 3.2.2
#    * LazUtils source for Utils.IOUtils' Masks dependency (no RTL equivalent)
#    * -Fi$DCS_DIR for zLib.inc (lives at DCS root, not beside Net/*.pas)
#    * -Sc for C-style assignment operators in lazutf8.pas
# ===========================================================================
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
REPOS=$(dirname "$REPO_ROOT")

# FPC trunk is mandatory — 3.2.2 cannot compile zLib.inc (MODESWITCH FUNCTIONREFERENCES)
FPC=${FPC:-/usr/local/fpc-trunk/bin/fpc}
HORSE_DIR=${HORSE_DIR:-$REPOS/horse}
DCS_DIR=${DCS_DIR:-$REPOS/Delphi-Cross-Socket}
CS_PROVIDER_DIR=${CS_PROVIDER_DIR:-$REPOS/horse-provider-crosssocket}
PORT=${PORT:-19099}
MIN_EVENTS=${MIN_EVENTS:-2}
OUT=${OUT:-$(mktemp -d /tmp/horse-sse-live.XXXXXX)}
PROGRAM="$HERE/SSEDemo.lpr"

# ── helpers ──────────────────────────────────────────────────────────────────
fail() { echo; echo " LIVE GATE FAILED — $1"; echo "(log: $OUT)"; exit 1; }
skip() { echo " SKIP — $1"; exit 2; }

# ── prerequisite checks ───────────────────────────────────────────────────────
[ -x "$FPC" ]                       || skip "no compiler at $FPC (set FPC= to trunk; 3.2.2 cannot compile DCS)"
[ -f "$HORSE_DIR/src/Horse.pas" ]   || skip "no Horse at $HORSE_DIR (set HORSE_DIR=)"
[ -d "$DCS_DIR/Net" ]               || skip "no CrossSocket at $DCS_DIR (set DCS_DIR=)"
[ -d "$CS_PROVIDER_DIR/src" ]       || skip "no CS provider at $CS_PROVIDER_DIR (set CS_PROVIDER_DIR=)"
[ -f "$PROGRAM" ]                   || fail "no demo program at $PROGRAM"
command -v curl >/dev/null 2>&1     || skip "curl not installed"

# ── derive RTL path ───────────────────────────────────────────────────────────
FPC_VER=$("$FPC" -iV)
FPC_TARGET="$("$FPC" -iTP)-$("$FPC" -iTO)"
FPC_UNITS=""
for c in \
  "$(dirname "$(dirname "$FPC")")/lib/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/local/fpc-trunk/lib/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/lib/x86_64-linux-gnu/fpc/$FPC_VER/units/$FPC_TARGET" \
  "/usr/lib/fpc/$FPC_VER/units/$FPC_TARGET"; do
  if [ -f "$c/rtl/system.ppu" ]; then FPC_UNITS="$c"; break; fi
done
[ -n "$FPC_UNITS" ] || skip "no RTL for fpc $FPC_VER ($FPC_TARGET) — set FPC_UNITS="

# ── LazUtils for DCS Utils.IOUtils (Masks dependency) ────────────────────────
# DCS Utils/Utils.IOUtils.pas uses the Masks unit. On Delphi it is System.Masks
# (in the RTL). On FPC there is no RTL Masks unit — it lives in Lazarus LazUtils.
# Without it the build fails with "Can't find unit Masks used by Utils.IOUtils".
MASKS_DIR=""

# 1. FPC trunk unit tree — cheapest; unlikely to have it but worth checking.
if [ -z "$MASKS_DIR" ]; then
  _m=$(find "$FPC_UNITS" -maxdepth 2 -name 'masks.ppu' -print -quit 2>/dev/null)
  [ -n "$_m" ] && MASKS_DIR=$(dirname "$_m")
fi

# 2. LazUtils source tree — from LAZARUS_DIR or common install locations.
if [ -z "$MASKS_DIR" ]; then
  for _c in \
    ${LAZARUS_DIR:+"$LAZARUS_DIR/components/lazutils"} \
    /usr/share/lazarus/*/components/lazutils \
    /usr/lib/lazarus/*/components/lazutils \
    /usr/local/share/lazarus/components/lazutils; do
    # shellcheck disable=SC2086
    for _d in $_c; do
      if [ -f "$_d/masks.pas" ]; then MASKS_DIR="$_d"; break 2; fi
    done
  done
fi

if [ -z "$MASKS_DIR" ]; then
  skip "no LazUtils (Masks) found — DCS Utils.IOUtils needs it; install lazarus or set LAZARUS_DIR="
fi

LIB_PATHS=()
for d in /usr/lib/x86_64-linux-gnu /lib/x86_64-linux-gnu; do
  [ -d "$d" ] && LIB_PATHS+=("-Fl$d")
done
mkdir -p "$OUT"

# ── build ─────────────────────────────────────────────────────────────────────
echo "=== horse-sse live gate ==="
echo "compiler:  $FPC  $FPC_VER ($FPC_TARGET)"
echo "horse:     $HORSE_DIR"
echo "dcs:       $DCS_DIR"
echo "cs-prov:   $CS_PROVIDER_DIR"
echo "masks:     $MASKS_DIR"
echo "port:      $PORT"
echo "out:       $OUT"
echo

echo "--- build ---"
"$FPC" -n -B -MDelphi -O2 -Sc \
  -dHORSE_PROVIDER_CROSSSOCKET \
  "-Fu$FPC_UNITS/*" \
  "-Fu$HORSE_DIR/src" \
  "-Fu$DCS_DIR/Net" \
  "-Fu$DCS_DIR/Utils" \
  "-Fu$DCS_DIR/DelphiToFPC" \
  "-Fu$CS_PROVIDER_DIR/src" \
  "-Fu$REPO_ROOT/src" \
  "-Fu$MASKS_DIR" \
  "-Fu$DCS_DIR/CnPack/Common" \
  "-Fu$DCS_DIR/CnPack/Crypto" \
  "-Fi$DCS_DIR" \
  "-Fi$DCS_DIR/CnPack/Common" \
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

EXE="$OUT/SSEDemo"
[ -x "$EXE" ] || fail "demo binary not found at $EXE"

# ── start server ──────────────────────────────────────────────────────────────
echo
echo "--- start server ---"
PORT=$PORT "$EXE" > "$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap "kill '$SERVER_PID' 2>/dev/null; wait '$SERVER_PID' 2>/dev/null" EXIT

# Wait until the port accepts connections (bash /dev/tcp, no nc required).
READY=0
for i in $(seq 1 30); do
  if (echo '' > /dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then
    READY=1; break
  fi
  sleep 0.2
done
if [ "$READY" -ne 1 ]; then
  echo "Server log:"
  cat "$OUT/server.log"
  fail "server did not open port $PORT within 6 s"
fi
echo "server ready (pid $SERVER_PID)"

# ── run curl ──────────────────────────────────────────────────────────────────
echo
echo "--- curl --max-time 2 GET /events ---"
# Exit status is non-zero when cut short by --max-time; that is expected.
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
  fail "$COUNT data: lines in 2 s — expected >= $MIN_EVENTS; events may be buffered or framing is broken"
fi

# Every data: line must have a space after the colon.
if grep -q '^data:[^ ]' "$OUT/curl.out" 2>/dev/null; then
  fail "malformed data: line (missing space after colon)"
fi

echo
echo "==========================================================================="
echo " LIVE GATE PASSED   ($COUNT data: lines in 2 s)"
echo "==========================================================================="
exit 0
