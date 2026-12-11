param(
    [Parameter(Mandatory = $true)][string]$StageDir,
    [int]$TimeoutMs = 20000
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

foreach ($asset in @("ui\studio.html", "WebView2Loader.dll")) {
    if (-not (Test-Path (Join-Path $StageDir $asset))) { throw "Missing $asset" }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ("Studio Smoke " + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
$previousSmoke = $env:BR_STUDIO_SMOKE
$previousProfile = $env:WEBVIEW2_USER_DATA_FOLDER
try {
    $env:BR_STUDIO_SMOKE = "1"
    $env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $root "profile"
    $p = Start-Process -FilePath $exe -WorkingDirectory $StageDir -ArgumentList @("--output", "`"$root`"") -PassThru
    if (-not $p.WaitForExit(60000)) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        throw "Studio did not complete the WebView2 and Swift bridge handshake"
    }
    if ($p.ExitCode -ne 0 -or -not (Test-Path (Join-Path $root "studio-ready.txt"))) {
        throw "Studio did not confirm WebView2 startup (exit $($p.ExitCode))"
    }
    Write-Host "WebView2 loaded Studio and completed a Swift timeline request"
} finally {
    $env:BR_STUDIO_SMOKE = $previousSmoke
    $env:WEBVIEW2_USER_DATA_FOLDER = $previousProfile
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
}
