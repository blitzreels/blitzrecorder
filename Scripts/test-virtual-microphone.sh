#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/blitz-microphone-test.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
if [[ -n "${1:-}" ]]; then
    package="$1"
else
    package="$stage/test.pkg"
    "$root/Scripts/package-virtual-microphone.sh" "$package"
fi
pkgutil --expand-full "$package" "$stage/package"
bundle="$stage/package/Payload/BlitzRecorderMicrophone.driver"
codesign --verify --strict "$bundle"
architectures="$(xcrun lipo -archs "$bundle/Contents/MacOS/BlitzRecorderMicrophone")"
echo "$architectures"
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]]
xcrun clang -Wall -Werror -std=c11 -framework CoreFoundation -framework CoreAudio \
    "$root/Tests/VirtualMicrophone/DriverTests.c" -o "$stage/driver-tests"
"$stage/driver-tests" "$bundle"
