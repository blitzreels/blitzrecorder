#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --static-swift-stdlib
bin="$(swift build -c release --show-bin-path)"
bash ./package.sh "$bin/StudioBridgeCLI"
