#!/bin/bash
# Shared helpers. Source this file.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Your own signing team and bundle-ID prefix live in Config/local.env (git-ignored; see Config/local.env.example).
if [ -f "$ROOT/Config/local.env" ]; then set -a; source "$ROOT/Config/local.env"; set +a; fi
if [ -z "${PADINPUT_TEAM:-}" ] || [ -z "${PADINPUT_BUNDLE_PREFIX:-}" ]; then
  echo "Set PADINPUT_TEAM and PADINPUT_BUNDLE_PREFIX: copy Config/local.env.example to Config/local.env and edit it." >&2
  return 1 2>/dev/null || exit 1
fi
export PADINPUT_TEAM PADINPUT_BUNDLE_PREFIX
BUILD="$ROOT/build"
MAC_INSTALL="$HOME/Applications/PadInput.app"
IPAD_BUNDLE_ID="${PADINPUT_BUNDLE_PREFIX}.PadInput"

generate() { (cd "$ROOT" && xcodegen generate --quiet); }

# Prints the UDID of the first connected physical iPad (override with IPAD_UDID).
ipad_udid() {
  if [ -n "${IPAD_UDID:-}" ]; then echo "$IPAD_UDID"; return; fi
  local j; j="$(mktemp)"
  xcrun devicectl list devices --json-output "$j" >/dev/null 2>&1
  python3 -I - "$j" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))["result"]["devices"]
for x in d:
    hw = x.get("hardwareProperties", {})
    if hw.get("reality") == "physical" and hw.get("deviceType") == "iPad" and x["connectionProperties"].get("tunnelState") != "unavailable":
        print(hw["udid"]); break
PY
  rm -f "$j"
}
