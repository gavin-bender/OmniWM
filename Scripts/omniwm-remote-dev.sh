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

if ! "${ssh_host[@]}" "mkdir -p '$cache/source' && mkdir '$cache/lock'"; then
  echo "Could not acquire the remote build lock at $host:~/$cache/lock (another build may be running)." >&2
  exit 1
fi
unlock() { "${ssh_host[@]}" "rmdir '$cache/lock'" || true; }
trap unlock EXIT

# A receiver-side protect rule keeps build products out of --delete-excluded.
# Mirror only build inputs; keep Git metadata and local app state out of it.
echo "Syncing OmniWM build inputs to $host..."
rsync -rlt --safe-links --delete-excluded -e 'ssh -T -o BatchMode=yes' \
  --filter='P /.build/' --filter='P /dist/' --filter='P /Frameworks/' \
  --exclude=.git --exclude=.DS_Store --exclude=__pycache__ \
  --include='/Sources/***' --include='/Resources/***' --include='/Scripts/***' --include='/styles/***' \
  --include='/Tests/***' \
  --include='/Package.swift' --include='/Package.resolved' --include='/Info.plist' \
  --include='/OmniWM.entitlements' --include='/.swift-version' --exclude='*' \
  "$root/" "$host:$cache/source/"

# %q keeps caller-selected paths and names intact in the remote shell.
printf -v args ' %q' "$app_name" "$identity" "$revision" \
  "${OMNIWM_REMOTE_DEVELOPER_DIR:-}" "${OMNIWM_REMOTE_GHOSTTYKIT:-}" "${OMNIWM_BEACON_SOURCE:-}"
"${ssh_host[@]}" "cd '$cache/source' && /bin/bash Scripts/build-remote-dev.sh$args"
echo "Downloading OmniWM Dev from $host..."
scp -q -o BatchMode=yes "$host:$cache/source/dist/OmniWM-Remote-Dev.zip" "$out/OmniWM-Remote-Dev.zip"
ditto -x -k "$out/OmniWM-Remote-Dev.zip" "$out"
rm "$out/OmniWM-Remote-Dev.zip"
