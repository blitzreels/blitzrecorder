#!/usr/bin/env bash
set -euo pipefail

target="${1:-native}"
destination="${2:?Pass a directory for the muxer and its sources.}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
name=ffmpeg-9.1.tar.xz
archive="$destination/$name"
hash=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
if [[ -n "${FFMPEG_SOURCE_ARCHIVE:-}" ]]; then
    cp "$FFMPEG_SOURCE_ARCHIVE" "$archive"
elif [[ ! -f "$archive" ]]; then
    curl -fL --retry 3 "https://ffmpeg.org/releases/$name" -o "$archive"
fi
if command -v sha256sum >/dev/null; then
    printf '%s  %s\n' "$hash" "$archive" | sha256sum -c -
else
    printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tar -xf "$archive" -C "$work" --strip-components=1
if [[ ! "$0" -ef "$destination/build-muxer.sh" ]]; then cp "$0" "$destination/build-muxer.sh"; fi
cd "$work"
cp COPYING.LGPLv2.1 LICENSE.md "$destination/"
options=(--disable-network)
binary=ffmpeg
case "$target" in
    windows-x64)
        options+=(--enable-mediafoundation --enable-encoder=h264_mf --enable-cross-compile --target-os=mingw32 --arch=x86_64 --cross-prefix=x86_64-w64-mingw32- --extra-ldflags=-static)
        binary=ffmpeg.exe
        ;;
    msys2)
        options+=(--enable-mediafoundation --enable-encoder=h264_mf --extra-ldflags=-static)
        binary=ffmpeg.exe
        ;;
    native) ;;
    *) exit 2 ;;
esac
./configure --disable-everything --disable-doc --disable-debug --disable-asm --disable-autodetect \
  --disable-ffprobe --disable-ffplay --disable-avdevice --disable-gpl --disable-nonfree \
  --enable-small --enable-protocol=file,pipe --enable-demuxer=mov,wav,pcm_s16le,h264 \
  --enable-muxer=mov,mp4,ipod,image2pipe,null --enable-parser=h264,hevc,aac --enable-decoder=pcm_s16le,h264,hevc,prores,mjpeg,aac \
  --enable-encoder=aac,mjpeg,wrapped_avframe --enable-filter=aresample,anull,aformat,scale,format,fps,transpose,hflip,vflip,trim,setpts,tpad,concat,pad,setsar,select "${options[@]}"
grep -F '#define FFMPEG_LICENSE "LGPL version 2.1 or later"' config.h >/dev/null
if [[ "$binary" == ffmpeg.exe ]]; then
    grep -F '#define CONFIG_H264_MF_ENCODER 1' config_components.h >/dev/null
fi
make -j"${JOBS:-3}" "$binary"
cp "$binary" "$destination/"
