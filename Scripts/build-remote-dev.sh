#!/usr/bin/env bash
set -euo pipefail

app_name="$1"
identity="$2"
revision="$3"
developer_dir="$4"
ghostty="$5"
beacon="$6"
beacon_revision="${7:-}"

fail() { echo "omniwm-remote: $*" >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || fail "the build host must be an Apple silicon Mac"
export PATH="/opt/homebrew/bin:$PATH"
unset SDKROOT TOOLCHAINS DEVELOPER_DIR

pin="$(cat .swift-version)"
if [[ "$pin" =~ ^main-snapshot-([0-9-]+)$ ]]; then
  toolchain="$HOME/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-${BASH_REMATCH[1]}-a.xctoolchain/usr"
fi
if [[ -x "${toolchain:-/nonexistent}/bin/swift" ]]; then
  export PATH="$toolchain/bin:$PATH"
elif [[ -x "$HOME/.swiftly/bin/swift" ]]; then
  export PATH="$HOME/.swiftly/bin:$PATH"
else
  fail "install the .swift-version toolchain with Scripts/swift-toolchain.sh on the build host"
fi
swift --version

mkdir -p Frameworks
if [[ -n "$ghostty" || ! -e Frameworks/GhosttyKit.xcframework ]]; then
  ghostty="${ghostty:-$HOME/Code/Projects/OmniWM/Frameworks/GhosttyKit.xcframework}"
  [[ "$ghostty" == /* && -d "$ghostty" ]] || fail "set OMNIWM_REMOTE_GHOSTTYKIT to the pinned framework on the build host"
  if [[ -e Frameworks/GhosttyKit.xcframework && ! -L Frameworks/GhosttyKit.xcframework ]]; then
    fail "the cached GhosttyKit framework is not a symlink; move it aside before using an override"
  fi
  ln -sfn "$ghostty" Frameworks/GhosttyKit.xcframework
fi
LIBRARY_PATH="$(Scripts/ghostty-preflight.sh print-library-dir)"
export LIBRARY_PATH
build_args=(--arch arm64)

if [[ -z "$developer_dir" ]] && ! xcrun --find xcodebuild >/dev/null 2>&1; then
  developer_dir="$HOME/Library/Caches/OmniWMBuild/Xcode.app/Contents/Applications/Xcode.app/Contents/Developer"
fi
if [[ -n "$developer_dir" ]]; then
  [[ "$developer_dir" == /* ]] || fail "OMNIWM_REMOTE_DEVELOPER_DIR must be an absolute path on the build host"
  export DEVELOPER_DIR="$developer_dir"
fi

portable=false
if ! xcrun --find xcodebuild >/dev/null 2>&1 || ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
  # Homelab has extracted Xcode developer tools but not a launchable Xcode.app.
  # Use the native SwiftPM backend with the extracted SDK and tools.
  [[ -x "$developer_dir/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld" && -x "${toolchain:-/nonexistent}/bin/swiftc" ]] ||
    fail "select full Xcode or set OMNIWM_REMOTE_DEVELOPER_DIR to the extracted Xcode developer tools"
  portable=true
  unset DEVELOPER_DIR
  platform="$developer_dir/Platforms/MacOSX.platform/Developer"
  export SDKROOT="$platform/SDKs/MacOSX.sdk"
  xcodebin="$developer_dir/Toolchains/XcodeDefault.xctoolchain/usr/bin"
  export OMNIWM_SWIFT_COMPILER="$toolchain/bin/swiftc" OMNIWM_SWIFT_LINKER="$xcodebin/ld"
  mkdir -p .build
  cat > .build/omniwm-remote-swiftc <<'SHIM'
#!/bin/bash
exec "$OMNIWM_SWIFT_COMPILER" "-ld-path=$OMNIWM_SWIFT_LINKER" "$@"
SHIM
  chmod +x .build/omniwm-remote-swiftc
  export SWIFT_EXEC="$PWD/.build/omniwm-remote-swiftc"
  build_args+=(--build-system native -Xswiftc -external-plugin-path \
    -Xswiftc "$platform/usr/lib/swift/host/plugins#$xcodebin/swift-plugin-server"
    -Xswiftc -Xcc -Xswiftc "-fmodule-map-file=$LIBRARY_PATH/Headers/module.modulemap")
fi

swift build "${build_args[@]}"
products="$(swift build "${build_args[@]}" --show-bin-path)"
OMNIWM_APP_NAME="$app_name" OMNIWM_BUNDLE_ID=com.barut.OmniWM.dev OMNIWM_BUILD_REVISION="$revision" \
  OMNIWM_BEACON_SOURCE="$beacon" OMNIWM_BEACON_SOURCE_REVISION="$beacon_revision" \
  bash Scripts/package-app.sh debug remote-dev "$products" "$identity"
if [[ "$portable" == true ]]; then
  DYLD_LIBRARY_PATH="$toolchain/lib/swift/macosx${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
    "dist/$app_name.app/Contents/MacOS/OmniWM" --check-bundled-resources
else
  "dist/$app_name.app/Contents/MacOS/OmniWM" --check-bundled-resources
fi
rm -f dist/OmniWM-Remote-Dev.zip
ditto -c -k --keepParent "dist/$app_name.app" dist/OmniWM-Remote-Dev.zip
