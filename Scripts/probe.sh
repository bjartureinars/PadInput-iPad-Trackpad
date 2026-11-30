#!/bin/bash
# USB round-trip benchmark. Quit the Mac app first (the iPad accepts one connection at a time).
set -euo pipefail
source "$(dirname "$0")/lib.sh"
cd "$ROOT/Packages/PadInputKit" && swift build -c release --product padprobe 2>&1 | tail -1
.build/release/padprobe "$@"
