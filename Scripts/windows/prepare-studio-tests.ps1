$ErrorActionPreference = "Stop"
$tools = Join-Path $env:RUNNER_TEMP speech-tools
python -m pip install --no-deps --only-binary=:all: --target "$tools" "imageio-ffmpeg==0.6.0"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$ffmpeg = (Get-ChildItem "$tools\imageio_ffmpeg\binaries\ffmpeg-win-*.exe" | Select-Object -First 1).FullName
if (-not $ffmpeg) { throw "Missing FFmpeg for the editor tests" }
"BR_CHECK_FFMPEG=$ffmpeg" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
. .\Scripts\windows\msvc-env.ps1
if (-not (Enter-MsvcDevCmd x64)) { throw "C++ compiler unavailable" }
$voice = Join-Path $env:RUNNER_TEMP "voice.exe"
& cl.exe /EHsc /std:c++17 /MT /O2 /DNOMINMAX "/Fe:$voice" Apps\LinuxStudio\voice.cpp
if ($LASTEXITCODE) { exit $LASTEXITCODE }
Copy-Item build\windows-stage\VoiceModels -Destination $env:RUNNER_TEMP -Recurse -Force
python Apps\Desktop\Tests\voice-isolation.py "$voice" Apps\Desktop\.build\speech\jfk.wav "$ffmpeg"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
& $ffmpeg -v error -y -i Apps\Desktop\.build\speech\jfk.wav -ss 4.4 -t 3 -ar 48000 -b:a 128k "$env:RUNNER_TEMP\system-audio.m4a"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
& $ffmpeg -v error -y -f lavfi -i "color=blue:s=192x108:r=30:d=3" -c:v libx264 "$env:RUNNER_TEMP\second-camera.mp4"
if ($LASTEXITCODE) { exit $LASTEXITCODE }
