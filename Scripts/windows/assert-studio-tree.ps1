param(
    [string]$PackageRoot = "Apps/WindowsStudio",
    [switch]$NativeOnly
)

$ErrorActionPreference = "Stop"

if (-not [IO.Path]::IsPathRooted($PackageRoot)) {
    $PackageRoot = Join-Path (Get-Location) $PackageRoot
}
if (-not (Test-Path $PackageRoot)) {
    throw "Windows studio package missing: $PackageRoot"
}

$files = @(
    "CMakeLists.txt",
    "Sources/WindowsCapture/capture_common.cpp",
    "Sources/WindowsCapture/capture_common.h",
    "Sources/WindowsCapture/compose_export.cpp",
    "Sources/WindowsCapture/compose_export.h",
    "Sources/WindowsCapture/mf_player.cpp",
    "Sources/WindowsCapture/mf_player.h",
    "Sources/WindowsCapture/music_track.h",
    "Sources/WindowsCapture/desktop_muxer.h",
    "Sources/WindowsCapture/mf_rgb32.cpp",
    "Sources/WindowsCapture/mf_rgb32.h",
    "Sources/WindowsCapture/mf_sink.cpp",
    "Sources/WindowsCapture/mf_sink.h",
    "Sources/WindowsCapture/monitor_list.cpp",
    "Sources/WindowsCapture/monitor_list.h",
    "Sources/WindowsCapture/windows_capture.cpp",
    "Sources/WindowsCapture/fixture_main.cpp",
    "Sources/WindowsCapture/include/windows_capture.h"
)
if (-not $NativeOnly) {
    $files += @(
        "BlitzRecorder.ico",
        "app.rc",
        "BlitzRecorderWindows.exe.manifest",
        "embed_pe_resources.cpp",
        "br_link_wrap.cpp",
        "Package.swift",
        "Sources/BlitzRecorderWindows/main.swift",
        "Sources/WindowsCapture/capture_abi.cpp",
        "Sources/WindowsCapture/capture_session.cpp",
        "Sources/WindowsCapture/capture_session.h",
        "Sources/WindowsCapture/window_fit.h",
        "Sources/WindowsCapture/dxgi_duplicator.cpp",
        "Sources/WindowsCapture/dxgi_duplicator.h",
        "../Desktop/Native/camera_modes.h",
        "../Desktop/Native/camera_controls.h",
        "../Desktop/Native/voice_filter.h",
        "../Desktop/Native/voice_isolation.h",
        "../Desktop/Native/Voice/CMakeLists.txt",
        "../Desktop/Native/Voice/os_support.h",
        "../Desktop/Tools/package-voice.cmake",
        "../Desktop/Native/voice_enhancer.h",
        "../Desktop/Native/voice_cleanup.h",
        "../Desktop/Native/microphone_mixer.h",
        "Sources/WindowsCapture/mf_camera.cpp",
        "Sources/WindowsCapture/mf_camera.h",
        "Sources/WindowsCapture/camera_controls_win.h",
        "Sources/WindowsCapture/desktop_background.h",
        "Sources/WindowsCapture/desktop_color.h",
        "Sources/WindowsCapture/desktop_phone.h",
        "../Desktop/Tools/package-pairing.cmake",
        "../Desktop/Native/phone_monitor.h",
        "../Desktop/Tests/phone_peer.py",
        "Sources/WindowsCapture/desktop_portrait.h",
        "../Desktop/Tools/package-portrait.cmake",
        "../Desktop/Tools/Silero-VAD-LICENSE.txt",
        "../Desktop/Native/Portrait/Portrait.h",
        "../Desktop/Native/Portrait/Portrait.cpp",
        "../Desktop/Native/Portrait/Speaker.cpp",
        "../Desktop/Native/Portrait/SpeechFeatures.h",
        "Sources/WindowsCapture/desktop_speech.h",
        "Sources/WindowsCapture/voice_files.h",
        "Sources/WindowsCapture/wasapi_capture.cpp",
        "Sources/WindowsCapture/wasapi_capture.h",
        "Sources/WindowsCapture/wgc_capturer.cpp",
        "Sources/WindowsCapture/wgc_capturer.h",
        "Sources/WindowsCapture/studio_run.cpp",
        "Sources/WindowsCapture/studio_dialogs.cpp",
        "Sources/WindowsCapture/studio_dialogs.h",
        "Sources/WindowsCapture/webview2_shell.cpp",
        "Sources/WindowsCapture/webview2_shell.h",
        "Sources/WindowsCapture/win32_shell.cpp",
        "Sources/WindowsCapture/win32_shell.h",
        "Sources/WindowsCapture/winui_shell.cpp",
        "Sources/WindowsCapture/winui_shell.h",
        "Sources/WindowsCapture/winrt_interop.h",
        "Sources/WindowsCapture/winrt_compat.h",
        "../Desktop/ui/index.html",
        "../Desktop/ui/app.js",
        "../Desktop/ui/output-formats.js",
        "../Desktop/ui/capture.js",
        "../Desktop/ui/inputs.js",
        "../Desktop/ui/studio-toolbar.js",
        "../Desktop/ui/camera-settings.js",
        "../Desktop/ui/live-notes.js",
        "../Desktop/ui/call-panel.js",
        "../Desktop/ui/window-follow.js",
        "../Desktop/ui/recording-preview.js",
        "../Desktop/ui/recording-controls.js",
        "../Desktop/ui/region.js",
        "../Desktop/ui/controls.js",
        "../Desktop/ui/clip-timing.js",
        "../Desktop/ui/placed-timing.js",
        "../Desktop/ui/placed-items.js",
        "../Desktop/ui/clips.js",
        "../Desktop/ui/source-tracks.js",
        "../Desktop/ui/transcript-timing.js",
        "../Desktop/ui/transcript-strip.js",
        "../Desktop/ui/speech.js",
        "../Desktop/ui/voice-library.js",
        "../Desktop/ui/speech-models.js",
        "../Desktop/ui/timeline.js",
        "../Desktop/ui/placement.js",
        "../Desktop/ui/crop-geometry.js",
        "../Desktop/ui/source-crop.js",
        "../Desktop/ui/text-frame.js",
        "../Desktop/ui/text-canvas.js",
        "../Desktop/ui/privacy-geometry.js",
        "../Desktop/Tools/ocr/package.json",
        "../Desktop/Tools/ocr/package-lock.json",
        "../Desktop/Tools/ocr/classifier.js",
        "../Desktop/Tools/ocr/worker.js",
        "../Desktop/Tools/ocr/package.mjs",
        "../Desktop/Tools/ocr/Leptonica.txt",
        "../Desktop/ui/privacy-findings.js",
        "../Desktop/ui/privacy-scan.js",
        "../Desktop/ui/privacy.js",
        "../Desktop/ui/windows.js",
        "../Desktop/ui/inspector.js",
        "../Desktop/ui/color-library.js",
        "../Desktop/ui/color.js",
        "../Desktop/ui/backgrounds.js",
        "../Desktop/ui/smoke.js",
        "../Desktop/ui/folders.js",
        "../Desktop/ui/settings.js",
        "../Desktop/ui/library-locations.js",
        "../Desktop/ui/library.js",
        "../Desktop/ui/library-selection.js",
        "../Desktop/ui/sharing.js",
        "../Desktop/ui/reels.js",
        "../Desktop/ui/phone.js",
        "../Desktop/ui/phone-controls.js",
        "../Desktop/ui/phone-recording.js",
        "../Desktop/ui/agents.js",
        "../Desktop/ui/transport.js",
        "../Desktop/ui/export-options.js",
        "../Desktop/ui/export.js",
        "../Desktop/ui/text.js",
        "../Desktop/ui/captions.js",
        "../Desktop/ui/cleanup.js",
        "../Desktop/ui/audio.js",
        "../Desktop/ui/voice.js",
        "../Desktop/ui/zoom.js",
        "../Desktop/ui/app.css",
        "../Desktop/ui/gradients/5-0.jpg",
        "../Desktop/ui/gradients/40-2.jpg",
        "../Desktop/ui/gradients/44-2.jpg",
        "../Desktop/ui/gradients/140-2.jpg",
        "../Desktop/Sources/DesktopBridge/DesktopBridge.swift",
        "cmake/winui_probe.cpp"
    )
}

$missing = @()
foreach ($rel in $files) {
    if (-not (Test-Path (Join-Path $PackageRoot $rel))) {
        $missing += $rel
    }
}
$domainRoot = Join-Path $PackageRoot "..\..\Packages\BlitzRecorderDomain\Sources\BlitzRecorderDomain"
foreach ($rel in @(
    "TakeFolderLayout.swift",
    "MediaTime.swift",
    "TimelineCut.swift",
    "TimelineTimeMap.swift",
    "PortableSceneLayout.swift"
)) {
    $path = Join-Path $domainRoot $rel
    if (-not (Test-Path $path)) {
        $missing += "Packages/BlitzRecorderDomain/$rel"
    }
}
if (-not (Test-Path (Join-Path $PSScriptRoot "msvc-env.ps1"))) {
    $missing += "Scripts/windows/msvc-env.ps1"
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "assert-studio-launches.ps1"))) {
    $missing += "Scripts/windows/assert-studio-launches.ps1"
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "assert-installer-launches.ps1"))) {
    $missing += "Scripts/windows/assert-installer-launches.ps1"
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "sign-pe.ps1"))) {
    $missing += "Scripts/windows/sign-pe.ps1"
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "fetch-webview2.ps1"))) {
    $missing += "Scripts/windows/fetch-webview2.ps1"
}
if (-not $NativeOnly -and -not (Test-Path (Join-Path $PSScriptRoot "fetch-whisper.ps1"))) {
    $missing += "Scripts/windows/fetch-whisper.ps1"
}
$engineBridge = Join-Path $PackageRoot "..\..\Packages\BlitzRecorderEngine\Sources\BlitzRecorderEngine\StudioBridge.swift"
if (-not $NativeOnly -and -not (Test-Path $engineBridge)) {
    $missing += "Packages/BlitzRecorderEngine/Sources/BlitzRecorderEngine/StudioBridge.swift"
}
if ($missing.Count -gt 0) {
    throw "Windows studio tree missing (commit the untracked Apps/WindowsStudio + Domain files): $($missing -join ', ')"
}

if (-not $NativeOnly) {
    $ico = Get-Item (Join-Path $PackageRoot "BlitzRecorder.ico")
    if ($ico.Length -lt 1024) {
        throw "BlitzRecorder.ico is too small ($($ico.Length) bytes)"
    }
}

Write-Host "windows tree ok ($($files.Count) files) NativeOnly=$NativeOnly"
