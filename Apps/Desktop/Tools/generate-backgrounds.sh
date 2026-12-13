#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../../.."
source_dir=Sources/BlitzRecorderApp
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for file in CanvasBackgroundStyle.swift CanvasBackgroundStyle+Descriptor.swift; do
    git show "HEAD:$source_dir/$file" > "$tmp/$file"
done
git show "HEAD:$source_dir/CanvasBackgroundRendering.swift" |
    sed -e '/^extension CanvasBackgroundStyle {/,$d' \
        -e '/if let wallpaper = style.systemWallpaperImage/,/^[[:space:]]*}/d' \
        -e 's/if descriptor.grain > 0, let tile/if false, let tile/' > "$tmp/CanvasBackgroundRendering.swift"
if git cat-file -e "HEAD:$source_dir/CanvasLook.swift" 2>/dev/null; then
    {
        echo 'import AppKit'
        git show "HEAD:$source_dir/CanvasLook.swift" | sed -n '/^extension CanvasBackgroundStyle {/,$p'
    } > "$tmp/Folds.swift"
fi
cp Apps/Desktop/Tools/BackgroundGenerator.swift "$tmp/main.swift"
swiftc -O "$tmp/"*.swift -o "$tmp/generator"
mkdir -p Apps/Desktop/ui/gradients
"$tmp/generator" > "$tmp/BackgroundCatalog.swift"
cp "$tmp/BackgroundCatalog.swift" Apps/Desktop/Sources/DesktopBridge/BackgroundCatalog.swift
