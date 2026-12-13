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
kv_name=kvazaar-2.3.2.tar.xz
kv_archive="$destination/$kv_name"
kv_hash=35e506a6d2be9ae343f17787eb80fa214492b276e9c88b6e93749050ae380070
if [[ -n "${KVAZAAR_SOURCE_ARCHIVE:-}" ]]; then
    cp "$KVAZAAR_SOURCE_ARCHIVE" "$kv_archive"
elif [[ ! -f "$kv_archive" ]]; then
    curl -fL --retry 3 "https://github.com/ultravideo/kvazaar/releases/download/v2.3.2/$kv_name" -o "$kv_archive"
fi
if command -v sha256sum >/dev/null; then
    printf '%s  %s\n' "$kv_hash" "$kv_archive" | sha256sum -c -
else
    printf '%s  %s\n' "$kv_hash" "$kv_archive" | shasum -a 256 -c -
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tar -xf "$archive" -C "$work" --strip-components=1
if [[ ! "$0" -ef "$destination/build-muxer.sh" ]]; then cp "$0" "$destination/build-muxer.sh"; fi
cd "$work"
cp COPYING.LGPLv2.1 LICENSE.md "$destination/"
options=(--disable-network)
kv_flags=(--disable-shared --enable-static --disable-dependency-tracking --prefix="$work/sdk")
binary=ffmpeg
case "$target" in
    windows-x64)
        kv_flags+=(--host=x86_64-w64-mingw32)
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
mkdir -p kv
tar -xf "$kv_archive" -C kv --strip-components=1
cp kv/LICENSE "$destination/Kvazaar-LICENSE.txt"
(
    cd kv
    ./configure "${kv_flags[@]}"
    make -j"${JOBS:-3}" -C src libkvazaar.la
    mkdir -p ../sdk/include ../sdk/lib/pkgconfig
    cp src/.libs/libkvazaar.a ../sdk/lib/
    cp src/kvazaar.h ../sdk/include/
    cp src/kvazaar.pc ../sdk/lib/pkgconfig/
)
export PKG_CONFIG_PATH="$work/sdk/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
options+=(--enable-libkvazaar --pkg-config=pkg-config --pkg-config-flags=--static --extra-cflags=-DKVZ_STATIC_LIB)
if [[ "$binary" == ffmpeg.exe ]]; then options+=(--extra-libs=-lpthread); fi
./configure --disable-everything --disable-doc --disable-debug --disable-asm --disable-autodetect \
  --disable-ffprobe --disable-ffplay --disable-avdevice --disable-gpl --disable-nonfree \
  --enable-small --enable-protocol=file,pipe --enable-demuxer=mov,wav,caf,pcm_s16le,h264,rawvideo \
  --enable-muxer=mov,mp4,ipod,image2pipe,null,pcm_s16le --enable-parser=h264,hevc,aac --enable-decoder=pcm_s16le,pcm_s24le,pcm_f32le,pcm_s32le,h264,hevc,prores,mjpeg,aac,rawvideo \
  --enable-encoder=pcm_s16le,aac,mjpeg,wrapped_avframe,prores_ks,libkvazaar --enable-filter=atempo,apad,atrim,asetpts,aresample,anull,aformat,scale,format,fps,transpose,hflip,vflip,trim,setpts,tpad,concat,pad,setsar,select "${options[@]}"
grep -F '#define FFMPEG_LICENSE "LGPL version 2.1 or later"' config.h >/dev/null
if [[ "$binary" == ffmpeg.exe ]]; then
    grep -F '#define CONFIG_H264_MF_ENCODER 1' config_components.h >/dev/null
fi
for component in PCM_S16LE_ENCODER PCM_S16LE_MUXER ARESAMPLE_FILTER TPAD_FILTER LIBKVAZAAR_ENCODER PRORES_KS_ENCODER RAWVIDEO_DEMUXER ATEMPO_FILTER CAF_DEMUXER PCM_F32LE_DECODER; do
    grep -F "#define CONFIG_$component 1" config_components.h >/dev/null
done
make -j"${JOBS:-3}" "$binary"
cp "$binary" "$destination/"
