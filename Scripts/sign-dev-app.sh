#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "$1" == identity ]]; then
  requested="$2"
  identity="$( { security find-identity -v -p codesigning || true; } | awk -v requested="$requested" '
    $1 ~ /^[0-9]+\)$/ {
      name = $0
      sub(/^[^"]*"/, "", name)
      sub(/".*$/, "", name)
      if (name == requested || tolower($2) == tolower(requested)) { print $2; exit }
    }
  ')"
  if [[ -z "$identity" ]]; then
    identity=-
    if [[ "$requested" != - ]]; then
      echo "No '$requested' certificate found; using ad-hoc signing. macOS may request permissions again after rebuilding." >&2
    fi
  fi
  printf '%s\n' "$identity"
  exit 0
fi

app="$1"
bundle_id="$2"
identity="$3"
mode="$4"
entitlements="$root/OmniWM.entitlements"
if [[ "$bundle_id" == com.barut.OmniWM.dev ]]; then
  if [[ "$mode" == local ]]; then
    bash "$root/Scripts/package-beacon.sh" "$app" "$identity"
  elif [[ -d "$app/Contents/Helpers/Beacon.app" ]]; then
    bash "$root/Scripts/package-beacon.sh" "$app" "$identity" --sign-staged
  fi
fi

echo "Signing $app for development (identity: $identity)..."
codesign --force --sign "$identity" "$app/Contents/Frameworks/libOmniWMNowPlaying.dylib"
codesign --force --sign "$identity" "$app/Contents/MacOS/omniwmctl"
codesign --force --identifier "$bundle_id" --entitlements "$entitlements" --sign "$identity" "$app/Contents/MacOS/OmniWM"
if [[ "$identity" != - ]]; then
  if [[ "$mode" == local ]]; then
    bash "$root/Scripts/package-power-helper.sh" "$app" "$bundle_id" "$identity"
  else
    codesign --verify --test-requirement="=identifier \"$bundle_id\" and certificate leaf = H\"$identity\"" \
      "$app/Contents/MacOS/OmniWM"
    codesign --force --options runtime --identifier "$bundle_id.PowerMode" --sign "$identity" \
      "$app/Contents/MacOS/OmniWMPowerHelper"
  fi
fi
codesign --force --entitlements "$entitlements" --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
if [[ "$mode" == staged ]]; then
  "$app/Contents/MacOS/OmniWM" --check-bundled-resources
fi
