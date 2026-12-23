#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIGURATION:-release}"
PRODUCT_NAME="BlitzRecorder"
APP_BUNDLE_NAME="${APP_BUNDLE_NAME:-$PRODUCT_NAME}"
APP_DISPLAY_NAME="${APP_DISPLAY_NAME:-$PRODUCT_NAME}"
MACOS_TRIPLE_VERSION="${MACOS_TRIPLE_VERSION:-15.0}"
DIRECT_DISTRIBUTION="${DIRECT_DISTRIBUTION:-1}"
export DIRECT_DISTRIBUTION

cd "$ROOT"

SIGN_IDENTITY="${SIGN_IDENTITY:-$(
  security find-identity -v -p codesigning 2>/dev/null \
    | awk -F '"' '/Developer ID Application/ { print $2; found=1; exit } /Apple Distribution/ && !dist { dist=$2 } /3rd Party Mac Developer Application/ && !third { third=$2 } /Apple Development/ && !dev { dev=$2 } END { if (!found && dist) print dist; else if (!found && third) print third; else if (!found && dev) print dev }'
)}"

SWIFT_BUILD_ARGS=(-c "$CONFIG")
if [[ "$CONFIG" == "release" && "${APP_INTEGRITY_CHECKS:-1}" == "1" && -n "$SIGN_IDENTITY" ]]; then
  SWIFT_BUILD_ARGS+=(-Xswiftc -D -Xswiftc RELEASE_APP_INTEGRITY_CHECKS)
fi

APP_OUTPUT_DIRECTORY="${APP_OUTPUT_DIRECTORY:-$ROOT/build}"
mkdir -p "$APP_OUTPUT_DIRECTORY"
APP="$APP_OUTPUT_DIRECTORY/${APP_BUNDLE_NAME}.app"
APP_BINARY="$APP/Contents/MacOS/BlitzRecorder"

APP_ARCHS="${APP_ARCHS:-}"
if [[ -z "$APP_ARCHS" && "$CONFIG" == "release" ]]; then
  APP_ARCHS="arm64 x86_64"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

ARCH_BUILD_DIRECTORY="$(mktemp -d /tmp/blitzrecorder-arch-builds.XXXXXX)"

# Builds one product for one architecture and copies it out, because newer SwiftPM
# writes every architecture to the same products folder (ask it with --show-bin-path).
build_arch_binary() {
  local product="$1" arch="$2" triple="${2}-apple-macosx${MACOS_TRIPLE_VERSION}"
  shift 2
  echo "Building $product for $arch..." >&2
  swift build "$@" --product "$product" --triple "$triple" >&2
  local binary
  binary="$(swift build "$@" --product "$product" --triple "$triple" --show-bin-path)/$product"
  if [[ ! -f "$binary" ]]; then
    echo "error: expected $arch binary at $binary" >&2
    exit 1
  fi
  cp "$binary" "$ARCH_BUILD_DIRECTORY/$product-$arch"
  echo "$ARCH_BUILD_DIRECTORY/$product-$arch"
}

if [[ -n "$APP_ARCHS" && "$APP_ARCHS" != "native" ]]; then
  ARCH_BINARIES=()
  for ARCH in $APP_ARCHS; do
    ARCH_BINARIES+=("$(build_arch_binary "$PRODUCT_NAME" "$ARCH" "${SWIFT_BUILD_ARGS[@]}")")
  done

  if [[ "${#ARCH_BINARIES[@]}" -eq 1 ]]; then
    cp "${ARCH_BINARIES[0]}" "$APP_BINARY"
  else
    lipo -create "${ARCH_BINARIES[@]}" -output "$APP_BINARY"
  fi
else
  echo "Building $PRODUCT_NAME for native host architecture..." >&2
  swift build "${SWIFT_BUILD_ARGS[@]}" --product "$PRODUCT_NAME" >&2
  BINARY="$ROOT/.build/$CONFIG/$PRODUCT_NAME"
  if [[ ! -f "$BINARY" ]]; then
    echo "error: expected native binary at $BINARY" >&2
    exit 1
  fi
  cp "$BINARY" "$APP_BINARY"
fi

chmod +x "$APP_BINARY"

if [[ "$DIRECT_DISTRIBUTION" == "1" ]] &&
   ! otool -l "$APP_BINARY" | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BINARY"
fi

source "$ROOT/Scripts/project-versions.sh"
MARKETING_VERSION="$(mac_marketing_version)"
CURRENT_PROJECT_VERSION="$(mac_build_number)"
PRODUCT_BUNDLE_IDENTIFIER="${PRODUCT_BUNDLE_IDENTIFIER:-dev.blitzreels.blitzrecorder}"
if [[ "$CONFIG" == "debug" || "$PRODUCT_BUNDLE_IDENTIFIER" == *.debug ]]; then
  APP_ICON_FILE="${APP_ICON_FILE:-BlitzRecorderDev}"
else
  APP_ICON_FILE="${APP_ICON_FILE:-BlitzRecorder}"
fi

sed \
  -e "s/\$(MARKETING_VERSION)/$MARKETING_VERSION/g" \
  -e "s/\$(CURRENT_PROJECT_VERSION)/$CURRENT_PROJECT_VERSION/g" \
  -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$PRODUCT_BUNDLE_IDENTIFIER/g" \
  -e "s/\$(APP_DISPLAY_NAME)/$APP_DISPLAY_NAME/g" \
  -e "s/\$(EXECUTABLE_NAME)/$PRODUCT_NAME/g" \
  -e "s/\$(APP_ICON_FILE)/$APP_ICON_FILE/g" \
  "$ROOT/Info.plist" >"$APP/Contents/Info.plist"

plist_set_string() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$APP/Contents/Info.plist"
}

plist_set_bool() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 bool $2" "$APP/Contents/Info.plist"
}

plist_set_integer() {
  /usr/libexec/PlistBuddy -c "Delete :$1" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :$1 integer $2" "$APP/Contents/Info.plist"
}

copy_sparkle_framework() {
  local sparkle_framework
  sparkle_framework="$(
    find "$ROOT/.build/artifacts" "$ROOT/.build/checkouts" \
      -path '*/Sparkle.framework' \
      -type d \
      -print \
      -quit 2>/dev/null || true
  )"

  if [[ -z "$sparkle_framework" ]]; then
    sparkle_framework="$(
      find "$ROOT/.build" \
        -path "*/$CONFIG/Sparkle.framework" \
        -type d \
        -print \
        -quit 2>/dev/null || true
    )"
  fi

  if [[ -z "$sparkle_framework" || ! -d "$sparkle_framework" ]]; then
    echo "error: Sparkle.framework was not found after swift build." >&2
    exit 1
  fi

  ditto "$sparkle_framework" "$APP/Contents/Frameworks/Sparkle.framework"
}

if [[ "$DIRECT_DISTRIBUTION" == "1" ]]; then
  copy_sparkle_framework

  if [[ "${ENABLE_SPARKLE_UPDATES:-1}" == "1" ]]; then
    SPARKLE_APPCAST_URL="${SPARKLE_APPCAST_URL:-https://blitzrecorder.com/appcast.xml}"
    if [[ -n "${SPARKLE_PUBLIC_ED_KEY:-}" ]]; then
      plist_set_string "SUFeedURL" "$SPARKLE_APPCAST_URL"
      plist_set_string "SUPublicEDKey" "$SPARKLE_PUBLIC_ED_KEY"
      plist_set_bool "SUEnableAutomaticChecks" "true"
      plist_set_bool "SUAutomaticallyUpdate" "true"
      plist_set_bool "SUAllowsAutomaticUpdates" "true"
      plist_set_bool "SUVerifyUpdateBeforeExtraction" "true"
      plist_set_integer "SUScheduledCheckInterval" "86400"
    else
      echo "warning: SPARKLE_PUBLIC_ED_KEY is not set; embedded Sparkle updater will stay disabled." >&2
    fi
  fi
fi

cp "$ROOT/Sources/BlitzRecorderApp/PrivacyInfo.xcprivacy" "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
cp "$ROOT/Sources/BlitzRecorderApp/Resources/WebMCPWorkspace.html" "$APP/Contents/Resources/WebMCPWorkspace.html"
cp -R "$ROOT/Sources/BlitzRecorderApp/Resources/BlitzRecorderMCPBridge" "$APP/Contents/Resources/BlitzRecorderMCPBridge"
cp -R "$ROOT/Resources/ColorLooks" "$APP/Contents/Resources/ColorLooks"
cp "$ROOT/Resources/CompanionAppIcon.png" "$APP/Contents/Resources/CompanionAppIcon.png"
for brand_image in BlitzReelsWordmarkWhite BlitzReelsWordmarkDark BlitzReelsMark; do
  cp "$ROOT/Resources/$brand_image.png" "$APP/Contents/Resources/$brand_image.png"
done
for family_icon in BlitzCleanAppIcon BlitzReelsAppIcon; do
  cp "$ROOT/Resources/$family_icon.png" "$APP/Contents/Resources/$family_icon.png"
done
for integration_icon in IntegrationClaude IntegrationCodex; do
  cp "$ROOT/Resources/$integration_icon.png" "$APP/Contents/Resources/$integration_icon.png"
done
cp "$ROOT/Resources/AppIcon.png" "$APP/Contents/Resources/AppIcon.png"
copy_app_icon() {
  local icon_name="$1"
  local generate_dev="${2:-0}"
  local icns="$ROOT/Resources/${icon_name}.icns"
  if [[ -f "$icns" ]]; then
    cp "$icns" "$APP/Contents/Resources/${icon_name}.icns"
    return
  fi
  local iconset="$APP/Contents/Resources/${icon_name}.iconset"
  if [[ "$generate_dev" == "1" ]]; then
    swift "$ROOT/Scripts/make-icon.swift" --dev "$iconset"
  else
    swift "$ROOT/Scripts/make-icon.swift" "$iconset"
  fi
  iconutil -c icns "$iconset" -o "$APP/Contents/Resources/${icon_name}.icns"
  rm -rf "$iconset"
}
if [[ "$APP_ICON_FILE" == "BlitzRecorderDev" ]]; then
  copy_app_icon "BlitzRecorderDev" 1
else
  copy_app_icon "BlitzRecorder" 0
fi

if [[ -n "${ENTITLEMENTS_PATH:-}" ]]; then
  ENTITLEMENTS="$ENTITLEMENTS_PATH"
elif [[ "$DIRECT_DISTRIBUTION" == "1" ]]; then
  ENTITLEMENTS="$ROOT/BlitzRecorder.local.entitlements"
else
  ENTITLEMENTS="$ROOT/BlitzRecorder.entitlements"
fi

# --- BlitzRecorder Camera ------------------------------------------------------
# The virtual camera is a Core Media IO system extension. Installing it needs the
# app to carry com.apple.developer.system-extension.install, which only a
# provisioning profile can grant, so the camera ships only when the profile for
# this bundle id is in .local/signing (or CAMERA_EXTENSION_PROFILE points to it).
# Bump CAMERA_EXTENSION_VERSION only when the extension's own code changes: macOS
# replaces an installed extension only when its version changes, a new version
# must be notarized first, and the camera stays off until the Mac restarts
# (the old version is "waiting to uninstall on reboot"). App-only changes keep the
# version and need neither.
CAMERA_EXTENSION_VERSION="${CAMERA_EXTENSION_VERSION:-4}"
if [[ "$PRODUCT_BUNDLE_IDENTIFIER" == *.debug ]]; then
  CAMERA_EXTENSION_PROFILE="${CAMERA_EXTENSION_PROFILE:-$ROOT/.local/signing/BlitzRecorderDev.provisionprofile}"
  CAMERA_DEVICE_ID="B45DEF61-64D7-466B-8303-B1EED7A6E327"
  CAMERA_SOURCE_STREAM_ID="9E4ADCC2-479A-457B-A0A4-8363C0A276CF"
  CAMERA_SINK_STREAM_ID="552E84C6-6AD6-4D0C-B527-125148DA13DF"
  VERTICAL_CAMERA_DEVICE_ID="C8A3F210-9B4E-4D17-A625-3F7E19C4B802"
  VERTICAL_CAMERA_SOURCE_STREAM_ID="D41B7E93-2C68-4F0A-8E51-7A9C30E5D114"
  VERTICAL_CAMERA_SINK_STREAM_ID="E75C4A29-8D13-4B62-9F04-2B8E61A7C326"
else
  CAMERA_EXTENSION_PROFILE="${CAMERA_EXTENSION_PROFILE:-$ROOT/.local/signing/BlitzRecorder.provisionprofile}"
  CAMERA_DEVICE_ID="454B71A5-945E-4754-936C-EF1D97D88323"
  CAMERA_SOURCE_STREAM_ID="2BB6F65F-F240-403C-AD52-56259F9186F5"
  CAMERA_SINK_STREAM_ID="859E5E71-F197-445D-A058-F9CF7585BDEC"
  VERTICAL_CAMERA_DEVICE_ID="7A2E91C4-5D83-4B1F-90E6-4C1A82F5D938"
  VERTICAL_CAMERA_SOURCE_STREAM_ID="8B3F02D5-6E94-4C20-A1F7-5D2B9306E049"
  VERTICAL_CAMERA_SINK_STREAM_ID="9C4013E6-7FA5-4D31-B208-6E3CA417F15A"
fi
CAMERA_EXTENSION=""
if [[ -n "$SIGN_IDENTITY" && -f "$CAMERA_EXTENSION_PROFILE" ]]; then
  CAMERA_EXTENSION_ID="$PRODUCT_BUNDLE_IDENTIFIER.CameraExtension"
  CAMERA_EXTENSION="$APP/Contents/Library/SystemExtensions/$CAMERA_EXTENSION_ID.systemextension"
  TEAM_ID="$(security cms -D -i "$CAMERA_EXTENSION_PROFILE" | plutil -extract TeamIdentifier.0 raw -)"
  echo "Building BlitzRecorder Camera ($CAMERA_EXTENSION_ID)..." >&2
  mkdir -p "$CAMERA_EXTENSION/Contents/MacOS"
  if [[ -n "$APP_ARCHS" && "$APP_ARCHS" != "native" ]]; then
    EXTENSION_BINARIES=()
    for ARCH in $APP_ARCHS; do
      EXTENSION_BINARIES+=("$(build_arch_binary BlitzRecorderCameraExtension "$ARCH" -c "$CONFIG")")
    done
    lipo -create "${EXTENSION_BINARIES[@]}" -output "$CAMERA_EXTENSION/Contents/MacOS/$CAMERA_EXTENSION_ID"
  else
    swift build -c "$CONFIG" --product BlitzRecorderCameraExtension >&2
    cp "$ROOT/.build/$CONFIG/BlitzRecorderCameraExtension" "$CAMERA_EXTENSION/Contents/MacOS/$CAMERA_EXTENSION_ID"
  fi
  cat >"$CAMERA_EXTENSION/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>BlitzRecorder Camera</string>
  <key>CFBundleExecutable</key><string>$CAMERA_EXTENSION_ID</string>
  <key>CFBundleIdentifier</key><string>$CAMERA_EXTENSION_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$CAMERA_EXTENSION_ID</string>
  <key>CFBundlePackageType</key><string>SYSX</string>
  <key>CFBundleShortVersionString</key><string>$MARKETING_VERSION</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>CFBundleVersion</key><string>$CAMERA_EXTENSION_VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>CMIOExtension</key>
  <dict>
    <key>CMIOExtensionMachServiceName</key><string>$TEAM_ID.$CAMERA_EXTENSION_ID</string>
  </dict>
  <key>NSSystemExtensionUsageDescription</key>
  <string>BlitzRecorder Camera shows your BlitzRecorder scene in LIVE Studio, OBS, Zoom and other camera apps.</string>
  <key>BlitzRecorderCameraName</key><string>BlitzRecorder Camera (16:9)</string>
  <key>BlitzRecorderCameraDeviceID</key><string>$CAMERA_DEVICE_ID</string>
  <key>BlitzRecorderCameraSourceStreamID</key><string>$CAMERA_SOURCE_STREAM_ID</string>
  <key>BlitzRecorderCameraSinkStreamID</key><string>$CAMERA_SINK_STREAM_ID</string>
  <key>BlitzRecorderVerticalCameraName</key><string>BlitzRecorder Camera (9:16)</string>
  <key>BlitzRecorderVerticalCameraDeviceID</key><string>$VERTICAL_CAMERA_DEVICE_ID</string>
  <key>BlitzRecorderVerticalCameraSourceStreamID</key><string>$VERTICAL_CAMERA_SOURCE_STREAM_ID</string>
  <key>BlitzRecorderVerticalCameraSinkStreamID</key><string>$VERTICAL_CAMERA_SINK_STREAM_ID</string>
</dict>
</plist>
PLIST
  CAMERA_ENTITLEMENTS="$(mktemp /tmp/blitzrecorder-camera-entitlements.XXXXXX)"
  cat >"$CAMERA_ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.application-groups</key>
  <array><string>$TEAM_ID.$PRODUCT_BUNDLE_IDENTIFIER</string></array>
</dict>
</plist>
PLIST
  cp "$CAMERA_EXTENSION_PROFILE" "$APP/Contents/embedded.provisionprofile"
  APP_ENTITLEMENTS="$(mktemp /tmp/blitzrecorder-app-entitlements.XXXXXX)"
  cp "$ENTITLEMENTS" "$APP_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.system-extension.install bool true" "$APP_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $TEAM_ID.$PRODUCT_BUNDLE_IDENTIFIER" "$APP_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$APP_ENTITLEMENTS"
  ENTITLEMENTS="$APP_ENTITLEMENTS"
elif [[ -n "$SIGN_IDENTITY" ]]; then
  echo "note: no provisioning profile at $CAMERA_EXTENSION_PROFILE; building without BlitzRecorder Camera." >&2
fi

if [[ -z "$SIGN_IDENTITY" && "$CONFIG" == "release" && "${ALLOW_AD_HOC_RELEASE_SIGNING:-0}" != "1" ]]; then
  echo "Release packaging requires a valid Apple code-signing identity. Set ALLOW_AD_HOC_RELEASE_SIGNING=1 only for local throwaway builds." >&2
  exit 2
fi

CODESIGN_ARGS=(--force --sign "${SIGN_IDENTITY:--}")
if [[ -n "$SIGN_IDENTITY" ]]; then
  CODESIGN_ARGS+=(--options runtime)
fi
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
  CODESIGN_ARGS+=(--timestamp)
fi

if [[ "$DIRECT_DISTRIBUTION" == "1" ]]; then
  if [[ ( "$CONFIG" == "debug" && "${SKIP_UNSIGNED_MICROPHONE_PKG:-0}" != "1" ) || -n "${MICROPHONE_INSTALLER_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$SIGN_IDENTITY" "$ROOT/Scripts/package-virtual-microphone.sh" \
      "$APP/Contents/Resources/BlitzRecorderMicrophone.pkg" >&2
  fi
  FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
  SPARKLE="$FRAMEWORK/Versions/Current"
  for service in "$SPARKLE"/XPCServices/*.xpc; do
    codesign "${CODESIGN_ARGS[@]}" --preserve-metadata=entitlements "$service"
  done
  codesign "${CODESIGN_ARGS[@]}" "$SPARKLE/Autoupdate"
  codesign "${CODESIGN_ARGS[@]}" "$SPARKLE/Updater.app"
  codesign "${CODESIGN_ARGS[@]}" "$FRAMEWORK"
fi

if [[ -n "$CAMERA_EXTENSION" ]]; then
  codesign "${CODESIGN_ARGS[@]}" --entitlements "$CAMERA_ENTITLEMENTS" "$CAMERA_EXTENSION"
fi
codesign "${CODESIGN_ARGS[@]}" --entitlements "$ENTITLEMENTS" "$APP"
if [[ -n "$CAMERA_EXTENSION" ]]; then
  rm -f "$CAMERA_ENTITLEMENTS" "$APP_ENTITLEMENTS"
fi

# --- Branded DMG ----------------------------------------------------------
# Wrap the signed app in a drag-to-install disk image. Finder layout comes from
# the Dmgly native export in Resources/dmg/dmgly.json. Arrow and wordmark are
# baked into background.png.
# Set SKIP_DMG=1 to skip. NOTE: create-dmg drives Finder via AppleScript, so
# the first run on a machine prompts for Automation permission.
if [[ "${SKIP_DMG:-0}" != "1" ]]; then
  if command -v create-dmg >/dev/null 2>&1; then
    DMG="$ROOT/build/${APP_BUNDLE_NAME}-${MARKETING_VERSION}.dmg"
    STAGE="$(mktemp -d)"
    cp -R "$APP" "$STAGE/${APP_BUNDLE_NAME}.app"
    rm -f "$DMG"
    echo "Building DMG..." >&2
    if create-dmg \
        --volname "$APP_DISPLAY_NAME" \
        --volicon "$ROOT/Resources/BlitzRecorder.icns" \
        --background "$ROOT/Resources/dmg/background.png" \
        --window-pos 200 120 \
        --window-size 760 480 \
        --icon-size 128 \
        --icon "${APP_BUNDLE_NAME}.app" 210 228 \
        --hide-extension "${APP_BUNDLE_NAME}.app" \
        --app-drop-link 550 228 \
        "$DMG" "$STAGE" >&2; then
      "$ROOT/Scripts/dmg/hide-support-files.sh" "$DMG"
      if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
        codesign --force --sign "$SIGN_IDENTITY" "$DMG" >/dev/null 2>&1 || true
      fi
      echo "Created DMG: $DMG" >&2
    else
      echo "warning: create-dmg failed; the signed .app is still at $APP" >&2
    fi
    rm -rf "$STAGE"
  else
    echo "note: create-dmg not installed (run: brew install create-dmg) — skipping DMG." >&2
  fi
fi

echo "$APP"
