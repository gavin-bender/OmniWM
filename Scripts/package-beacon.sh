#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$1/Contents/Helpers/Beacon.app"
# A staged bundle may have been built on a different machine. Always apply
# host privacy descriptions and signatures even without the source checkout.
if [[ "${3:-}" != "--sign-staged" ]]; then
  exec python3 "$root/Scripts/build-beacon.py" "$1" "$2"
fi
# macOS may attribute a directly launched helper's permissions to its host.
# These descriptions belong only in Dev builds that include the island.
plist="$1/Contents/Info.plist"
plutil -replace NSCameraUsageDescription -string "Beacon shows your camera when you open the Dynamic Island camera preview." "$plist"
plutil -replace NSMicrophoneUsageDescription -string "OmniWM supports microphone input in Quake Terminal and in screen recordings when you enable it in Beacon." "$plist"
plutil -replace NSDownloadsFolderUsageDescription -string "Beacon shows download progress and recent files when you enable Downloads in the Dynamic Island." "$plist"
for location in DesktopFolder DocumentsFolder NetworkVolumes RemovableVolumes; do
  key="NS${location}UsageDescription"
  description=$(plutil -extract "$key" raw "$app/Contents/Info.plist")
  plutil -replace "$key" -string "$description" "$plist"
done
plutil -replace NSAppleEventsUsageDescription -string "OmniWM opens terminal sessions, applies terminal profiles and highlight colors, shows session confirmations, and lets Beacon open windows and control playback." "$plist"
codesign --force --sign "$2" "$app/Contents/Frameworks/libVorssaintNowPlaying.dylib"
codesign --force --sign "$2" "$app"
codesign --verify --deep --strict "$app"
