param(
    [Parameter(Mandatory = $true)][string]$StageDir,
    [int]$TimeoutMs = 20000,
    [string]$PythonPath = "python.exe"
)

$ErrorActionPreference = "Stop"

if (-not [IO.Path]::IsPathRooted($StageDir)) {
    $StageDir = Join-Path (Get-Location) $StageDir
}
$exe = Join-Path $StageDir "BlitzRecorderWindows.exe"
if (-not (Test-Path $exe)) {
    throw "missing $exe"
}

# GUI subsystem: a missing Swift/CRT DLL pops a blocking dialog. Time-box --help
# so CI fails instead of hanging until the job timeout.
$p = Start-Process `
    -FilePath $exe `
    -ArgumentList "--help" `
    -WorkingDirectory $StageDir `
    -PassThru `
    -WindowStyle Hidden
if (-not $p.WaitForExit($TimeoutMs)) {
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    throw "BlitzRecorderWindows.exe --help hung after ${TimeoutMs}ms (missing DLL or main ignored --help)"
}
if ($p.ExitCode -ne 0) {
    throw "BlitzRecorderWindows.exe --help exited $($p.ExitCode)"
}
Write-Host "studio --help ok ($($p.Id))"

foreach ($asset in @("ui\index.html", "WebView2Loader.dll", "whisper\whisper-cli.exe", "models\ggml-base.bin")) {
    if (-not (Test-Path (Join-Path $StageDir $asset))) { throw "Missing $asset" }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ("Studio Smoke " + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
$previousSmoke = $env:BR_STUDIO_SMOKE
$previousBackgrounds = $env:BR_TEST_BACKGROUND_FOLDER
$previousProfile = $env:WEBVIEW2_USER_DATA_FOLDER
$previousPID = $env:BR_CAPTURE_CHECK_PID
$testWindow = $null
try {
    $fixture = Join-Path $root "take-studio-smoke"
    $generator = Start-Process -FilePath $exe -WorkingDirectory $StageDir -ArgumentList @("--export-fixture", "`"$fixture`"") -PassThru
    if (-not $generator.WaitForExit(90000)) {
        Stop-Process -Id $generator.Id -Force -ErrorAction SilentlyContinue
        throw "Timed out generating the Studio test recording"
    }
    foreach ($asset in @("screen.mp4", "camera.mp4", "audio.m4a", "project.blitzrecorder.json", "export.mp4")) {
        if (-not (Test-Path (Join-Path $fixture $asset))) { throw "Missing fixture asset $asset" }
    }
    $export = Join-Path $fixture "export.mp4"
    Remove-Item $export
    if ($env:GITHUB_ACTIONS -eq "true") {
        $portrait = Join-Path $root "checks\portrait"
        $portraitCheck = Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\portrait-fixture.py"
        & $PythonPath $portraitCheck prepare $portrait $env:BR_CHECK_FFMPEG
        if ($LASTEXITCODE) { throw "Could not prepare camera background test" }
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\speaker-check.py") (Join-Path $StageDir "Portrait") (Join-Path $portrait "voices") $env:BR_CHECK_FFMPEG $exe
        if ($LASTEXITCODE) { throw "Local speaker analysis failed" }
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\live-check.py") $exe $env:BR_CHECK_FFMPEG
        if ($LASTEXITCODE) { throw "Live notes test failed" }
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\phone_peer.py") $exe $env:BR_CHECK_FFMPEG
        if ($LASTEXITCODE) { throw "iPhone recording transfer failed" }
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\phone_ui.py") $exe $fixture $env:BR_CHECK_FFMPEG
        if ($LASTEXITCODE) { throw "iPhone live camera test failed" }
        Copy-Item "$env:RUNNER_TEMP\system-audio.m4a" $fixture
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\prepare-camera-fixture.py") $fixture "$env:RUNNER_TEMP\second-camera.mp4"
        if ($LASTEXITCODE) { throw "Could not prepare Camera 2" }
        $script = (Resolve-Path (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\WindowSource.ps1")).Path
        $ready = Join-Path $root "capture-window.ready"
        $errors = Join-Path $root "capture-window.log"
        $testWindow = Start-Process -FilePath (Join-Path $PSHOME "pwsh.exe") -PassThru -RedirectStandardError $errors -ArgumentList @(
            "-NoProfile", "-STA", "-File", "`"$script`"", "-Ready", "`"$ready`""
        )
        $deadline = [DateTime]::UtcNow.AddSeconds(45)
        while (-not (Test-Path -LiteralPath $ready)) {
            if ($testWindow.HasExited -or [DateTime]::UtcNow -gt $deadline) {
                Get-Content -LiteralPath $errors -ErrorAction SilentlyContinue
                throw "The isolated test window did not appear (exit $($testWindow.ExitCode))."
            }
            Start-Sleep -Milliseconds 150
        }
        $env:BR_CAPTURE_CHECK_PID = [string]$testWindow.Id
    }
    $env:BR_STUDIO_SMOKE = "1"
    $env:BR_TEST_BACKGROUND_FOLDER = Join-Path $root "Backgrounds"
    $env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $root "profile"
    if ($env:GITHUB_ACTIONS -eq "true") {
        & (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\recover-windows.ps1") -Executable $exe -StageDir $StageDir -Root $root
    }
    $p = Start-Process -FilePath $exe -WorkingDirectory $StageDir -ArgumentList @("--output", "`"$root`"") -PassThru
    if (-not $p.WaitForExit(330000)) {
        Write-Host "Studio window $($p.MainWindowTitle) responding $($p.Responding)"
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        throw "Studio did not complete the WebView2 and Swift bridge handshake"
    }
    if ($p.ExitCode -ne 0 -or -not (Test-Path (Join-Path $root "studio-ready.txt"))) {
        throw "Studio did not confirm WebView2 startup (exit $($p.ExitCode))"
    }
    $result = Get-Content -Raw (Join-Path $root "studio-ready.txt")
    if ($result -ne "ready") { throw "Studio smoke failed at $result" }
    if ($env:GITHUB_ACTIONS -eq "true") {
        & $PythonPath $portraitCheck verify $portrait $env:BR_CHECK_FFMPEG
        if ($LASTEXITCODE) { throw "Camera background check failed" }
        if ($env:BR_TRANSFER_PATH) {
            New-Item -ItemType Directory -Force -Path $env:BR_TRANSFER_PATH | Out-Null
            Copy-Item -LiteralPath $portrait -Destination (Join-Path $env:BR_TRANSFER_PATH "Portrait") -Recurse
        }
    }
    if ((Get-Item $export).Length -lt 1000) { throw "Studio MP4 is empty" }
    if ($env:RUNNER_TEMP) {
        Copy-Item $export (Join-Path $env:RUNNER_TEMP "studio-edit.mp4") -Force
        Copy-Item (Join-Path $fixture "export-2.mp4") (Join-Path $env:RUNNER_TEMP "studio-effects.mp4") -Force
        Copy-Item (Join-Path $fixture "export.mov") (Join-Path $env:RUNNER_TEMP "studio-voice.mov") -Force
        Copy-Item (Join-Path $fixture "export.m4v") (Join-Path $env:RUNNER_TEMP "studio-apple.m4v") -Force
        Copy-Item (Join-Path $fixture "export-3.mp4") (Join-Path $env:RUNNER_TEMP "studio-music.mp4") -Force
        $images = Join-Path $env:RUNNER_TEMP "windows-interface"
        New-Item -ItemType Directory -Force -Path $images | Out-Null
        $screens = @("Recordings", "Editor", "Motion", "Export", "Capture", "Settings", "Shared", "Cleanup", "Layout", "Audio", "Angles", "Guides", "Voice", "Files", "Selection", "Timeline", "Transcript", "Transcription", "Text", "Formats", "Crop", "Color", "Privacy", "Background")
        if ($env:GITHUB_ACTIONS -eq "true") { $screens += @("Popout", "Cutout", "Speakers", "Advanced", "BlitzReels") }
        if ($env:BR_CAPTURE_CHECK_PID) { $screens += @("Recording", "Scenes", "LiveNotes", "CallNotes", "Returned", "Windows") }
        foreach ($name in $screens) {
            Copy-Item (Join-Path $root "$name.png") $images -Force
        }
    }
    if ($env:BR_TRANSFER_PATH) {
        Get-ChildItem -LiteralPath $root -Directory | ForEach-Object {
            if (Test-Path -LiteralPath (Join-Path $_.FullName "project.blitzrecorder.json")) {
                New-Item -ItemType Directory -Force -Path $env:BR_TRANSFER_PATH | Out-Null
                Copy-Item -LiteralPath $_.FullName -Destination $env:BR_TRANSFER_PATH -Recurse
            }
        }
    }
    if ($env:GITHUB_ACTIONS -eq "true") {
        & $PythonPath (Join-Path $PSScriptRoot "..\..\Apps\Desktop\Tests\agent-smoke.py") $exe $fixture
        if ($LASTEXITCODE -ne 0) { throw "Local MCP project and frame test failed" }
    }
    Write-Host "WebView2 opened the fixture, decoded a preview, saved and reopened a cut, and exported MP4"
} finally {
    if ($env:RUNNER_TEMP) {
        $diagnostics = Join-Path $env:RUNNER_TEMP "windows-interface"
        New-Item -ItemType Directory -Force -Path $diagnostics | Out-Null
        Get-ChildItem -Path $root -Filter "*.png" -File | Copy-Item -Destination $diagnostics -Force
    }
    $trace = Join-Path $root "studio-check.txt"
    if (Test-Path $trace) { Get-Content $trace | Write-Host }
    if ($testWindow -and !$testWindow.HasExited) { Stop-Process -Id $testWindow.Id -Force -ErrorAction SilentlyContinue }
    $env:BR_CAPTURE_CHECK_PID = $previousPID
    $env:BR_STUDIO_SMOKE = $previousSmoke
    $env:BR_TEST_BACKGROUND_FOLDER = $previousBackgrounds
    $env:WEBVIEW2_USER_DATA_FOLDER = $previousProfile
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
}
