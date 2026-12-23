#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
target="${1:-$root/build/BlitzRecorderMicrophone.pkg}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/blitz-microphone.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
source_dir="$root/Drivers/BlitzRecorderMicrophone"
driver="$stage/payload/BlitzRecorderMicrophone.driver"
mkdir -p "$driver/Contents/MacOS" "$(dirname "$target")"
cp "$source_dir/Info.plist" "$driver/Contents/Info.plist"
plutil -lint "$driver/Contents/Info.plist" >/dev/null
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 -std=c11 -O2 -Wall -Werror \
    -bundle -framework CoreFoundation -framework CoreAudio "$source_dir/Microphone.c" \
    -o "$driver/Contents/MacOS/BlitzRecorderMicrophone"

signature=(--sign "${SIGN_IDENTITY:--}" --options runtime)
if [[ "${SIGN_IDENTITY:-}" == "Developer ID Application:"* ]]; then
    signature+=(--timestamp)
fi
codesign --force "${signature[@]}" "$driver"
codesign --verify --strict "$driver"
package_args=()
if [[ -n "${MICROPHONE_INSTALLER_IDENTITY:-}" ]]; then
    package_args+=(--sign "$MICROPHONE_INSTALLER_IDENTITY")
fi
pkgbuild --root "$stage/payload" --install-location /Library/Audio/Plug-Ins/HAL --ownership recommended \
    --identifier dev.blitzreels.blitzrecorder.microphone.pkg --version 1.1.0 \
    ${package_args[@]+"${package_args[@]}"} "$target"
