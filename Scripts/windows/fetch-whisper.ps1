param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA "BlitzRecorder"),
    [string]$WhisperVersion = "v1.7.4",
    [string]$ModelName = "ggml-base.en.bin"
)

$ErrorActionPreference = "Stop"

$whisperDir = Join-Path $InstallRoot "whisper"
$modelsDir = Join-Path $InstallRoot "models"
New-Item -ItemType Directory -Force -Path $whisperDir, $modelsDir | Out-Null

$exePath = Join-Path $whisperDir "whisper-cli.exe"
if (-not (Test-Path $exePath)) {
    $zipUrl = "https://github.com/ggml-org/whisper.cpp/releases/download/$WhisperVersion/whisper-bin-x64.zip"
    $tmpZip = Join-Path $env:TEMP "whisper-bin-x64.zip"
    Write-Host "Downloading whisper.cpp ($WhisperVersion) from $zipUrl..."
    Invoke-WebRequest -Uri $zipUrl -OutFile $tmpZip -UseBasicParsing
    $extractDir = Join-Path $env:TEMP "whisper-bin-extract"
    if (Test-Path $extractDir) { Remove-Item -Recurse -Force $extractDir }
    Expand-Archive -Path $tmpZip -DestinationPath $extractDir -Force
    Get-ChildItem -Path $extractDir -Recurse -Include "whisper-cli.exe", "*.dll" | ForEach-Object {
        Copy-Item $_.FullName -Destination $whisperDir -Force
    }
    Remove-Item -Force $tmpZip
    Remove-Item -Recurse -Force $extractDir
    Write-Host "Installed whisper-cli.exe to $whisperDir"
} else {
    Write-Host "whisper-cli.exe already present at $exePath"
}

$modelPath = Join-Path $modelsDir $ModelName
if (-not (Test-Path $modelPath)) {
    $modelUrl = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$ModelName"
    Write-Host "Downloading Whisper model ($ModelName) to $modelPath..."
    Invoke-WebRequest -Uri $modelUrl -OutFile $modelPath -UseBasicParsing
    Write-Host "Installed model to $modelPath"
} else {
    Write-Host "Whisper model already present at $modelPath"
}

Write-Host "Local Windows transcription ready."
