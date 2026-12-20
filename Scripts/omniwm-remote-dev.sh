#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$1"
app_name="$2"
identity="$3"
host="${OMNIWM_REMOTE_HOST:-homelab}"
[[ "$host" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ ]] || { echo "Expected an SSH host or alias in OMNIWM_REMOTE_HOST" >&2; exit 1; }

# This is a disposable mirror, not the remote user's working checkout.
slot="$(printf '%s\n' "$root" | shasum -a 256 | cut -c 1-16)"
cache=".cache/omniwm-remote/$slot"
revision="$(git -C "$root" rev-parse --short HEAD)-remote"
ssh_host=(ssh -T -o BatchMode=yes "$host")
beacon="${OMNIWM_BEACON_SOURCE:-}"
beacon_revision=""
beacon_local=""
case "$beacon" in
  ''|off|upstream) ;;
  remote:/*) beacon="${beacon#remote:}" ;;
  *)
    if [[ ! -f "$beacon/build.sh" || ! -f "$beacon/Sources/Vorssaint/Services/CommandBar/BeaconWorkspaceLaunch.swift" ]]; then
      echo "OMNIWM_BEACON_SOURCE must point to a local Beacon checkout (use remote:/absolute/path for a checkout on $host)." >&2
      exit 1
    fi
    beacon_local="$(cd -- "$beacon" && pwd -P)"
    beacon_revision="$(git -C "$beacon_local" rev-parse HEAD 2>/dev/null || echo unknown)"
    beacon="../beacon-source"
    ;;
esac

if ! "${ssh_host[@]}" "mkdir -p '$cache/source' && mkdir '$cache/lock'"; then
  echo "Could not acquire the remote build lock at $host:~/$cache/lock (another build may be running)." >&2
  exit 1
fi
unlock() { "${ssh_host[@]}" "rmdir '$cache/lock'" || true; }
trap unlock EXIT

# A receiver-side protect rule keeps build products out of --delete-excluded.
# Mirror only build inputs; keep Git metadata and local app state out of it.
sync_inputs=(rsync -rl --safe-links -e 'ssh -T -o BatchMode=yes'
  --exclude=.git --exclude=.DS_Store --exclude=__pycache__)
echo "Syncing OmniWM build inputs to $host..."
"${sync_inputs[@]}" -t --delete-excluded \
  --filter='P /.build/' --filter='P /dist/' --filter='P /Frameworks/' \
  --include='/Sources/***' --include='/Resources/***' --include='/Scripts/***' --include='/styles/***' \
  --include='/Tests/***' \
  --include='/Package.swift' --include='/Package.resolved' --include='/Info.plist' \
  --include='/OmniWM.entitlements' --include='/.swift-version' --exclude='*' \
  "$root/" "$host:$cache/source/"

if [[ -n "$beacon_local" ]]; then
  echo "Syncing Beacon build inputs from $beacon_local to $host..."
  # Compare contents so same-size edits are sent; only changed files get a new
  # timestamp on the build host, where Swift uses them for incremental builds.
  "${sync_inputs[@]}" --delete --checksum --exclude='/build/' \
    --include='/Sources/***' --include='/Resources/***' --include='/Tools/***' \
    --include='/build.sh' --include='/LICENSE' --include='/CHANGELOG.md' --exclude='*' \
    "$beacon_local/" "$host:$cache/beacon-source/"
fi

# %q keeps caller-selected paths and names intact in the remote shell.
printf -v args ' %q' "$app_name" "$identity" "$revision" \
  "${OMNIWM_REMOTE_DEVELOPER_DIR:-}" "${OMNIWM_REMOTE_GHOSTTYKIT:-}" "$beacon" "$beacon_revision"
# Scope temporary files to this job on managed hosts. Keep the mirror and
# incremental cache for reuse and the signed archive for the download below.
"${ssh_host[@]}" "cd '$cache/source' && if test -x ~/.local/bin/homelab-build; then
  ~/.local/bin/homelab-build run /bin/bash Scripts/build-remote-dev.sh$args
else
  /bin/bash Scripts/build-remote-dev.sh$args
fi"
echo "Downloading OmniWM Dev from $host..."
scp -q -o BatchMode=yes "$host:$cache/source/dist/OmniWM-Remote-Dev.zip" "$out/OmniWM-Remote-Dev.zip"
ditto -x -k "$out/OmniWM-Remote-Dev.zip" "$out"
rm "$out/OmniWM-Remote-Dev.zip"
