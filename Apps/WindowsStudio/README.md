# BlitzRecorder for Windows

Windows and Linux use the same recording library, capture controls and editor in `Apps/Desktop/ui`.
The Windows build requires Microsoft Edge WebView2 Runtime.
If WebView2 fails, the app explains how to restore the editor.
The headless recorder remains available with `--headless`.

See the [desktop guide](../Desktop/README.md) for profiles, editing, export, sharing and moving projects.

## Media support

- Windows Graphics Capture for displays and windows, with DXGI Desktop Duplication fallback for displays.
- Area selection crops the chosen source before it goes to the video file.
- WASAPI loopback and microphone capture. Multiple microphones keep isolated files and a mix.
- Media Foundation captures camera angles. Camera settings show the controls exposed by the driver.
- D3D11 composition with WARP fallback. Media Foundation captures H.264 video and AAC audio.
- The bundled encoder adds HEVC and ProRes 422 export. Export can save several aspect ratios at once.
- Import videos aligns the sound from multiple camera files. Unmatched clips stay separate.
- The package includes whisper.cpp and the multilingual base model for local transcription.

Requires **Windows 10 version 2004** (build 19041) for WGC free-threaded capture; 1903 still runs via DXGI fallback.

## Build

Install the [Swift toolchain for Windows](https://www.swift.org/install/windows/) (6.3+) **and** Visual Studio 2022 C++ (MSVC + Windows 10/11 SDK). The capture and WebView2 adapters are compiled with **MSVC via CMake**, then linked by Swift. SPM clang-cl does not compile those WinRT headers.

Staging the app requires Node.js and npm for the on-device text recognition engine.
Use Developer PowerShell at the repo root.

```powershell
.\Scripts\windows\build-studio.ps1 -Configuration release
```

That writes `Apps\WindowsStudio\build-native\lib\WindowsCaptureNative.lib` and the Swift exe under `Apps\WindowsStudio\.build\`. `build-studio.ps1` then embeds `BlitzRecorderWindows.exe.manifest` (`maxversiontested`) into the exe with `mt.exe` — a sidecar is ignored if Swift already stamped an embedded manifest, so the script updates the embedded copy.

Stage the executable, manifest, WebView2 loader, editor assets and runtime libraries together.

```powershell
.\Scripts\windows\stage-studio.ps1 -PackageRoot Apps\WindowsStudio -StageDir build\windows-stage
```

On macOS, `swift build --package-path Apps/WindowsStudio` links C ABI stubs only. Capture, composition, WebView2 and playback only run on Windows.

## Run

```powershell
build\windows-stage\BlitzRecorderWindows.exe
build\windows-stage\BlitzRecorderWindows.exe --output $env:USERPROFILE\Videos\BlitzRecorder --monitor 0
build\windows-stage\BlitzRecorderWindows.exe --headless
build\windows-stage\BlitzRecorderWindows.exe --export-fixture $env:TEMP\blitz-fixture
build\windows-stage\BlitzRecorderWindows.exe --play $env:TEMP\blitz-fixture
```

New recordings default to the system Videos folder under `BlitzRecorder`.
Settings shows the current save location. Select the inputs in Studio before recording.
In headless mode, `--no-mic` and `--no-system-audio` disable audio sources and `--camera` enables the camera.

## First recording

1. Open a test screen without private information. Choose that display or window in Studio.
2. Enable the microphone. Record for 15 seconds, speak and move the pointer, then stop.
3. Press Space to play in the editor. Mark two points with I and O and press X to cut between them.
4. Reopen the recording, check the cut and choose Export. Select Show in folder to play the result separately.
5. Try a second export. Both versions should appear in the recording's Exports tab in Library.
6. Repeat with camera and system audio enabled. Use headphones to check sync and avoid echo.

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
| `camera-2.mp4` … | Additional camera angles, when selected |
| `audio.m4a` | AAC microphone mix, if enabled |
| `microphone-1.m4a` … | Isolated tracks when using multiple microphones |
| `cursor-track.json` | Pointer motion and clicks when available |
| `system-audio.m4a` | AAC WASAPI loopback, if enabled |

## Automated checks

`--export-fixture DIR` generates three seconds of color bars, camera video and a tone.
Use an empty test directory.
The Windows ARM job encodes and decodes the parallel tracks.
Windows x64 runs the editor twice, first from the staged folder and then from a clean per-user installation.
Both checks require a decoded preview, seek, saved cut, restored frame rate and successful MP4, MOV and M4V exports.
Ubuntu decodes the edited files to check camera placement, motion, audio, privacy masks, captions and titles.
The Linux app edits a copy of the Windows ARM recording.
CI also opens both sets of saved projects with the native Mac project loader and renderer.

Use `--export TAKE_DIR` for the basic command-line composition path.
It writes `export.mp4` in that folder. Use the editor for versioned exports and the full set of effects.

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

CI produces unsigned test artifacts.
Windows may display a publisher warning.
Verify the origin and checksum before running a test build.

- `windows-studio-installer-unsigned` contains the per-user installer `BlitzRecorder-Windows-ci-check.exe`.
- `windows-studio-portable` contains a complete folder. Extract it before running `BlitzRecorderWindows.exe`.
- `windows-studio-x64` contains `BlitzRecorder-Windows-ci.zip` with the complete staged app.

Tagged builds sign with **either**:

1. Azure Artifact Signing (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_SIGNING_ENDPOINT`, `AZURE_SIGNING_ACCOUNT`, `AZURE_SIGNING_PROFILE`). The workflow identity needs the Artifact Signing Certificate Profile Signer role. ~$10/mo, paid Azure sub, identity verification.
2. An OV Authenticode PFX (`WINDOWS_PFX_BASE64` + `WINDOWS_PFX_PASSWORD`). `signtool` + DigiCert timestamp. No Azure. USB EV tokens are not used.

A self-signed PFX is not enough — tag verify requires Authenticode `Valid`.

## Building the Windows package

Staging uses an MSYS2 installation in `C:\msys64` or `MSYS2_ROOT` with UCRT64 GCC, make, tar, xz, curl and diffutils.
CI builds the same small FFmpeg tool with the MinGW cross compiler on Ubuntu and passes `-MuxerDir` to staging.
To reproduce that build, run `bash Apps/Desktop/Tools/build-muxer.sh windows-x64 build/muxer`.
The package includes the matching FFmpeg source archive, build script and license under `muxer`.

## Permissions and session

- Choose screen and microphone permissions when Windows prompts on the first recording.
- A selected camera or microphone must start successfully. Check the device or deselect it before retrying.
- System audio uses WASAPI loopback. Apps using exclusive mode can be missing from the mix.
- Windows Graphics Capture needs an interactive desktop. The system can show a capture border on first use.
  DXGI Desktop Duplication also requires an unlocked desktop.
- Live screen capture, device permissions and hardware performance require testing on an interactive PC.
- Windows **N / KN** needs the [Media Feature Pack](https://support.microsoft.com/windows/media-feature-pack-for-windows-n).
