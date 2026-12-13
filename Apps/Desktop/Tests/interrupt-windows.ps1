param([Parameter(Mandatory)][string]$OutputPath)
$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot '..\..\WindowsStudio\build-native'
$fixture = (Get-ChildItem -Path $directory -File -Recurse -Filter BlitzRecorderFixture.exe | Select-Object -First 1).FullName
if (-not $fixture) { throw 'Missing BlitzRecorderFixture.exe' }
if (Test-Path -LiteralPath $OutputPath) { throw 'The interruption check requires a fresh test directory' }
$process = Start-Process -FilePath $fixture -ArgumentList @("`"$OutputPath`"", '--interrupt') -NoNewWindow -PassThru
if (-not $process.WaitForExit(60000)) {
    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    throw 'The capture fixture did not finish in one minute'
}
if ($process.ExitCode -ne 23) { throw "Expected an interrupted recording, exit code was $($process.ExitCode)" }
foreach ($name in @("screen.mp4", "audio.m4a")) {
    $path = Join-Path $OutputPath $name
    $data = [System.IO.File]::ReadAllBytes($path)
    $text = [System.Text.Encoding]::ASCII.GetString($data)
    $count = [regex]::Matches($text, "moof").Count
    Write-Host "$name has $($data.Length) bytes and $count fragments after interruption"
    if (-not $text.Contains('moov') -or $count -lt 1) { throw "Missing $name recovery data" }
}
