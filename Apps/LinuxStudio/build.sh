#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --static-swift-stdlib
bin="$(swift build -c release --show-bin-path)"
stage="$PWD/.build/BlitzRecorder-Linux"
mkdir -p "$stage/ui"
install -m 755 "$bin/StudioBridgeCLI" studio.py "$stage/"
install -m 644 media.py README.md "$stage/"
install -m 644 ../WindowsStudio/ui/studio.html "$stage/ui/"
tar -C .build -czf .build/BlitzRecorder-Linux.tar.gz BlitzRecorder-Linux
