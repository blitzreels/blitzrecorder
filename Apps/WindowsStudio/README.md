# BlitzRecorder for Windows

Windows and Linux use the same recording library, capture controls and editor in `Apps/Desktop/ui`.
The Windows build requires Microsoft Edge WebView2 Runtime.
If WebView2 fails, the app explains how to restore the editor.
The headless recorder remains available with `--headless`.

## Media support

- Screen: **Windows Graphics Capture** (`CreateForMonitor` + `CreateFreeThreaded`), DXGI Desktop Duplication fallback
- Audio: WASAPI loopback + microphone
- Camera: Media Foundation
- Export: D3D11 compose (WARP fallback) + Media Foundation H.264/AAC. Hardware encoder preference is NVENC → AMF → QSV → other MF hardware → Microsoft software
- Playback: parallel screen + camera PIP + mixed mic/system AAC
- Take JSON: `BlitzRecorderDomain` (`take.json`, `project.blitzrecorder.json`)

No Apple frameworks, no GPL encoders, no Continuity Camera / Liquid Glass / FluidAudio.

Requires **Windows 10 version 2004** (build 19041) for WGC free-threaded capture; 1903 still runs via DXGI fallback.

## Build

Install the [Swift toolchain for Windows](https://www.swift.org/install/windows/) (6.3+) **and** Visual Studio 2022 C++ (MSVC + Windows 10/11 SDK). Capture/WGC/WinUI are compiled with **MSVC via CMake**, then linked by Swift. SPM clang-cl does not compile those WinRT headers.

From Developer PowerShell at the repo root:

```powershell
.\Scripts\windows\build-studio.ps1 -Configuration release
```

That writes `Apps\WindowsStudio\build-native\lib\WindowsCaptureNative.lib` and the Swift exe under `Apps\WindowsStudio\.build\`. `build-studio.ps1` then embeds `BlitzRecorderWindows.exe.manifest` (`maxversiontested`) into the exe with `mt.exe` — a sidecar is ignored if Swift already stamped an embedded manifest, and XAML Islands will not start without it.

Stage the executable, manifest, WebView2 loader, editor assets and runtime libraries together.

```powershell
.\Scripts\windows\stage-studio.ps1 -PackageRoot Apps\WindowsStudio -StageDir build\windows-stage
```

On macOS, `swift build --package-path Apps/WindowsStudio` links C ABI stubs only. Capture, compose, WinUI, and playback only run on Windows.

## Run

```powershell
build\windows-stage\BlitzRecorderWindows.exe
build\windows-stage\BlitzRecorderWindows.exe --output $env:USERPROFILE\Videos\BlitzRecorder --monitor 0
build\windows-stage\BlitzRecorderWindows.exe --headless
build\windows-stage\BlitzRecorderWindows.exe --export-fixture $env:TEMP\blitz-fixture
build\windows-stage\BlitzRecorderWindows.exe --play $env:TEMP\blitz-fixture
```

Default output is the OS Movies/Videos folder (`Videos\BlitzRecorder` on most PCs; the Ready line shows the real path). Microphone and system audio are on unless `--no-mic` / `--no-system-audio`. Camera is off unless `--camera`.

## First recording

1. Open a test screen without private information.
2. Select the display, disable System and Camera, and leave Mic on.
3. Press the red record button, speak and move the pointer for 15 seconds, then press it again.
4. Select the new recording and press Space to play.
5. Seek to two points and use I, O and X to cut between them.
6. Reopen the recording, check the cut and choose **Export video**.
7. Click **Folder** and play `export.mp4` in a separate video player.
8. Repeat with Camera and System enabled, using headphones to check sync and avoid echo.

Use a disposable recording. Exporting again replaces the previous MP4 in that recording's folder.
Keep original recordings backed up while testing.
If something fails, report the Windows version, GPU, selected inputs, failing step and exact error.
Avoid sending private recordings.

Each Start creates `take-YYYYMMDD-HHMMSS\` containing:

| File | Contents |
| --- | --- |
| `take.json` | `{ "id", "createdAt" }` |
| `project.blitzrecorder.json` | version 1 sources, cuts, scene layout |
| `screen.mp4` | H.264 monitor capture |
| `camera.mp4` | H.264 webcam, if enabled |
| `audio.m4a` | AAC microphone, if enabled |
| `system-audio.m4a` | AAC WASAPI loopback, if enabled |

## Automated checks

`--export-fixture DIR` generates three seconds of color bars, camera video and a tone.
Use an empty test directory.
The Windows ARM job encodes and decodes the parallel tracks.
Windows x64 runs the editor twice, first from the staged folder and then from a clean per-user installation.
Both checks require a decoded preview, seek, saved cut, restored frame rate and successful MP4 export.
Ubuntu decodes the installed app's video to check frame count, camera placement, click zoom and audio.
Linux Studio also edits a copy of the Windows ARM recording.

`--export TAKE_DIR` composes `screen.mp4` + `camera.mp4` into `export.mp4` with D3D11 (WARP/CPU fallback), applies `project.blitzrecorder.json` cuts to video and muxed `audio.m4a` + `system-audio.m4a`, and uses the project scene layout.

The GUI lets testers pick **Screen** (full display; WGC + DXGI fallback), **Area** (drag-rect crop of that display), or **Window** (WGC `CreateForWindow`, no DXGI). Same DXGI monitor order as before. Live preview and Open take compose camera PiP with D3D11 (CPU fallback) using the same 0.68/0.68/0.28/0.28 rect Domain writes. Hardware encode binds the Sink Writer to NVIDIA → AMD → Intel DXGI adapters (`MF_SINK_WRITER_D3D_MANAGER`) before Microsoft software H.264.

## Installer and signing

`Scripts/windows/BlitzRecorder.iss` builds an Inno Setup installer from `build/windows-stage`: exe (`/SUBSYSTEM:WINDOWS` + `/ENTRY:mainCRTStartup` — Swift emits `main`, no console flash), Swift runtime DLLs, app-local VC++ CRT (`vcruntime140*.dll` / `msvcp140*.dll`), `d3dcompiler_47.dll` (D3D11 compose), and the application manifest. Install is per-user (`{localappdata}\Programs\BlitzRecorder`); testers do not need admin. No machine-wide VC++ redist required.

`.github/workflows/windows-release.yml` on `v*` tags:

1. Builds the Windows package
2. Stages exe + runtime
3. **Fails** if neither Azure Artifact Signing nor `WINDOWS_PFX_*` secrets are set
4. Signs PE files
5. Builds the installer and signs it
6. Attaches **only** `BlitzRecorder-Windows.exe` to the GitHub Release

workflow_dispatch builds `BlitzRecorder-Windows-unsigned.exe` as a CI artifact only. Until those secrets exist, testers use the unsigned Actions installer.
CI installs the unsigned package into a path with spaces, launches it without Swift or Visual Studio on `PATH`, then uninstalls it.

CI produces two unsigned test artifacts.
Windows may display a publisher warning.
Verify the origin and checksum before running a test build.

- `windows-studio-installer-unsigned` contains the per-user installer `BlitzRecorder-Windows-ci-check.exe`.
- `windows-studio-portable` contains a complete folder. Extract it before running `BlitzRecorderWindows.exe`.

Tagged builds sign with **either**:

1. Azure Artifact Signing (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_SIGNING_ENDPOINT`, `AZURE_SIGNING_ACCOUNT`, `AZURE_SIGNING_PROFILE`). The workflow identity needs the Artifact Signing Certificate Profile Signer role. ~$10/mo, paid Azure sub, identity verification.
2. An OV Authenticode PFX (`WINDOWS_PFX_BASE64` + `WINDOWS_PFX_PASSWORD`). `signtool` + DigiCert timestamp. No Azure. USB EV tokens are not used.

A self-signed PFX is not enough — tag verify requires Authenticode `Valid`.

## Permissions and session

- **Screen recording:** first Start primes WGC on the STA UI thread so the Allow dialog can appear; denied fails Start and opens Settings.
- **Microphone:** same STA prime (checkbox on by default); denied fails Start and opens Settings.
- **Camera:** off by default. If enabled and denied, Start continues without camera after a short wait.
- **System audio:** WASAPI loopback, no consent dialog. Exclusive-mode apps are missing from the mix.
- **Windows Graphics Capture** needs an interactive desktop. First use can show the capture border. DXGI Desktop Duplication is the fallback (not Session 0, not lock/UAC secure desktop, not WARP).
- Live screen capture, device permissions and hardware performance require testing on an interactive PC.
- Windows **N / KN** needs the [Media Feature Pack](https://support.microsoft.com/windows/media-feature-pack-for-windows-n).
