#!/bin/bash
# Builds the Mac app and installs it to ONE fixed path (~/Applications/PadInput.app) so the
# Accessibility grant (tied to path + signing identity) survives rebuilds. Then (re)launches it.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
"$ROOT/Scripts/build.sh" mac
pkill -x PadInput 2>/dev/null || true
sleep 0.3
mkdir -p "$HOME/Applications"
rsync -a --delete "$BUILD/Build/Products/Debug/PadInput.app/" "$MAC_INSTALL/"
codesign -dv "$MAC_INSTALL" 2>&1 | grep -E "Identifier|Authority=Apple Development|TeamIdentifier" || true
open "$MAC_INSTALL"
echo "Installed and launched $MAC_INSTALL"
