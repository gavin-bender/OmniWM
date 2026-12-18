#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
app="$1"
bundle_id="$2"
identity="$3"
shift 3
root="$(cd "$(dirname "$0")/.." && pwd)"
service="$bundle_id.PowerMode"
helper="$app/Contents/MacOS/OmniWMPowerHelper"
plist="$app/Contents/Library/LaunchDaemons/$service.plist"

compiler=(xcrun clang)
if [[ "${1:-}" == --stage-for ]]; then
    # Match the SDK to the selected Clang, not the Swift build's SDK override.
    compiler=(env -u SDKROOT xcrun --sdk macosx clang)
    # The remote host only needs the public certificate fingerprint. The
    # client must match both the bundle ID and the exact signing certificate.
    [[ "$2" =~ ^[0-9A-Fa-f]{40}$ && "$bundle_id" =~ ^[a-zA-Z0-9.-]+$ ]]
    requirement="identifier \"$bundle_id\" and certificate leaf = H\"$2\""
else
    requirement="$(codesign -d -r- "$app/Contents/MacOS/OmniWM" 2>&1 | sed -n 's/^designated => //p')"
    [[ -n "$requirement" && "$identity" != "-" ]]
fi
literal="$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$requirement")"
"${compiler[@]}" -arch arm64 -mmacosx-version-min=26.0 -Os -Wall -Wextra -Werror -fobjc-arc \
    "-DPOWER_CLIENT_REQUIREMENT=$literal" "-DPOWER_SERVICE_NAME=\"$service\"" \
    -I "$root/Sources/OmniWMPowerMode/include" "$root/Sources/OmniWMPowerHelper/main.m" \
    -framework Foundation -framework SystemConfiguration -o "$helper"
if [[ "${1:-}" != --stage-for ]]; then
    codesign --force --options runtime --identifier "$service" --sign "$identity" "$@" "$helper"
fi
mkdir -p "$(dirname "$plist")"
python3 - "$plist" "$service" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as stream:
    plistlib.dump({"Label": sys.argv[2], "BundleProgram": "Contents/MacOS/OmniWMPowerHelper",
                   "MachServices": {sys.argv[2]: True}}, stream)
PY
