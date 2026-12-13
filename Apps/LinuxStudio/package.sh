#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work="$(mktemp -d .build/package.XXXXXX)"
trap 'rm -rf "$work"' EXIT
stage="$work/BlitzRecorder-Linux"
mkdir -p "$stage/ui/gradients"
install -m 644 ../Desktop/ui/gradients/*.jpg "$stage/ui/gradients/"
mkdir -p "$stage/ui/looks"
install -m 644 ../Desktop/ui/looks/*.jpg "$stage/ui/looks/"
cc -O2 -Wall -Wextra -Werror preview.c -o "$stage/preview" -lXcomposite -lXrender -lXext -lX11
c++ -std=c++17 -O2 -Wall -Wextra -Werror test-camera-controls.cpp -o "$work/check-controls"
"$work/check-controls"
c++ -std=c++17 -O2 -Wall -Wextra -Werror camera-mode.cpp -o "$stage/camera-mode"
c++ -std=c++17 -O3 -Wall -Wextra -Werror voice.cpp -o "$stage/voice"
install -m 755 "$1" "$stage/StudioBridgeCLI"
install -m 755 studio.py BlitzRecorder "$stage/"
install -m 644 ../Desktop/README.md "$stage/Desktop.md"
sed 's|(../Desktop/README.md)|(Desktop.md)|g' README.md > "$stage/README.md"
install -m 644 media.py recording_journal.py recovery.py transitions.py audio_capture.py sources.py library.py portal.py cursor.py ../../Resources/AppIcon.png ../../Resources/CompanionAppIcon.png ../../Resources/BlitzReelsWordmarkWhite.png "$stage/"
install -m 644 ../Desktop/ui/*.html ../Desktop/ui/*.css ../Desktop/ui/*.js ../Desktop/ui/*.woff2 ../Desktop/ui/Inter-OFL.txt "$stage/ui/"
node ../Desktop/Tools/ocr/package.mjs "$PWD/$stage"
cmake "-DSTAGE=$PWD/$stage" -P ../Desktop/Tools/package-speech.cmake
cmake "-DSTAGE=$PWD/$stage" -P ../Desktop/Tools/package-notes.cmake
test -x "$stage/Notes/blitznotes"
cmake "-DSTAGE=$PWD/$stage" -P ../Desktop/Tools/package-color.cmake
cmake "-DSTAGE=$PWD/$stage" -P ../Desktop/Tools/package-portrait.cmake
cmake "-DSTAGE=$PWD/$stage" -P ../Desktop/Tools/package-voice.cmake
tar -C "$work" -czf .build/BlitzRecorder-Linux.tar.gz BlitzRecorder-Linux
mkdir -p .build/BlitzRecorder-Linux
cp -R "$stage/." .build/BlitzRecorder-Linux/

bundle="$work/deb"
mkdir -p "$bundle/DEBIAN" "$bundle/opt" "$bundle/usr/bin" "$bundle/usr/share/applications"
cp -R "$stage" "$bundle/opt/blitzrecorder"
ln -s /opt/blitzrecorder/BlitzRecorder "$bundle/usr/bin/blitzrecorder"
install -m 644 blitzrecorder.desktop "$bundle/usr/share/applications/"
cat > "$bundle/DEBIAN/control" <<CONTROL
Package: blitzrecorder
Version: 0~beta.$(date -u +%Y%m%d%H%M)
Architecture: $(dpkg --print-architecture)
Maintainer: BlitzRecorder <support@blitzreels.com>
Depends: ca-certificates, libstdc++6, libcurl4 | libcurl4t64, libssl3 | libssl3t64, libxml2, python3 (>= 3.10), python3-gi, gir1.2-gtk-3.0, gir1.2-webkit2-4.1, ffmpeg, pulseaudio-utils, xdg-utils, python3-xlib, x11-xserver-utils, libxcomposite1, libxrender1, libxext6, gstreamer1.0-tools, gstreamer1.0-plugins-good, gstreamer1.0-pipewire, xdg-desktop-portal
Recommends: fonts-inter, libsecret-tools
Description: BlitzRecorder screen and camera recorder and video editor
CONTROL
dpkg-deb --root-owner-group -Zgzip --build "$bundle" .build/BlitzRecorder-Linux.deb
