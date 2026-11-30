#!/bin/bash
# Builds, installs and launches the iPad app on the connected iPad (unlock the iPad first).
set -euo pipefail
source "$(dirname "$0")/lib.sh"
UDID="$(ipad_udid)"; [ -n "$UDID" ] || { echo "No connected iPad found"; exit 1; }
"$ROOT/Scripts/build.sh" ipad
APP="$BUILD/Build/Products/Debug-iphoneos/PadInput.app"
xcrun devicectl device install app --device "$UDID" "$APP"
xcrun devicectl device process launch --device "$UDID" --terminate-existing "$IPAD_BUNDLE_ID"
