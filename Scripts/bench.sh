#!/bin/bash
# Round-trip benchmark over whatever link the Mac app currently uses (USB or Wi-Fi). Usage: Scripts/bench.sh [pings] [interval-ms]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
mkdir -p "$BUILD"
swiftc -O "$ROOT/Scripts/debugctl.swift" -o "$BUILD/debugctl" 2>/dev/null
N="${1:-2000}"
rm -f "$TMPDIR/padinput-bench.txt"
"$BUILD/debugctl" bench "$N" "${2:-5}"
for _ in $(seq 1 120); do [ -s "$TMPDIR/padinput-bench.txt" ] && break; sleep 0.5; done
cat "$TMPDIR/padinput-bench.txt"; echo
