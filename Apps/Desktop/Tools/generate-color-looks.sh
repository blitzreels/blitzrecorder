#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../../.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
swiftc -O Sources/BlitzRecorderApp/CameraColorGrade.swift Apps/Desktop/Tools/ColorReference.swift -o "$temp/generate"
"$temp/generate"
