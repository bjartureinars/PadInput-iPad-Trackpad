#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
cd "$ROOT/Packages/PadInputKit" && swift test 2>&1 | grep -E "error:|Executed|failed" | tail -5
