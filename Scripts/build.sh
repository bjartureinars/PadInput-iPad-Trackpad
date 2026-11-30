#!/bin/bash
# Usage: Scripts/build.sh [mac|ipad|all]   (default: all)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
what="${1:-all}"
generate
if [ "$what" = mac ] || [ "$what" = all ]; then
  xcodebuild -project "$ROOT/PadInput.xcodeproj" -scheme PadInput-Mac -configuration Debug \
    -derivedDataPath "$BUILD" -destination 'platform=macOS' build 2>&1 | tail -n 3
fi
if [ "$what" = ipad ] || [ "$what" = all ]; then
  xcodebuild -project "$ROOT/PadInput.xcodeproj" -scheme PadInput-iPad -configuration Debug \
    -derivedDataPath "$BUILD" -destination 'generic/platform=iOS' -allowProvisioningUpdates build 2>&1 | tail -n 3
fi
