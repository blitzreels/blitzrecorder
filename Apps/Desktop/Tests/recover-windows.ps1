param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$StageDir,
    [Parameter(Mandatory)][string]$Root
)
$ErrorActionPreference = 'Stop'
$oldCheck = $env:BR_RECOVERY_CHECK
$oldProfile = $env:WEBVIEW2_USER_DATA_FOLDER
$recovery = Join-Path $Root 'Interrupted recordings'
$source = Join-Path $recovery 'take-interrupted'
New-Item -ItemType Directory -Path $recovery | Out-Null
& (Join-Path $PSScriptRoot 'interrupt-windows.ps1') -OutputPath $source
$video = Join-Path $source 'screen.mp4'
$sound = Join-Path $source 'audio.m4a'
$stream = [IO.File]::OpenWrite($video)
try {
    $stream.Seek(0, [IO.SeekOrigin]::End) | Out-Null
    $stream.Write([byte[]](0, 0, 1, 0, 109, 111, 111, 102, 3), 0, 9)
} finally {
    $stream.Dispose()
}
$videoHash = (Get-FileHash -LiteralPath $video).Hash
$soundHash = (Get-FileHash -LiteralPath $sound).Hash
$log = Join-Path $source '.blitzrecorder-cursor.jsonl'
[IO.File]::WriteAllText($log, '{"time":1,"x":0.4,"y":0.6,"clicked":true,"visible":true,"rendered":false,"segment":0}' + "`n" + '{"time":2', [Text.Encoding]::ASCII)
try {
    $env:BR_RECOVERY_CHECK = '1'
    $env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $Root 'recovery-profile'
    $check = Start-Process -FilePath $Executable -WorkingDirectory $StageDir -ArgumentList @('--output', "`"$recovery`"") -PassThru
    if (-not $check.WaitForExit(90000)) {
        Stop-Process -Id $check.Id -Force -ErrorAction SilentlyContinue
        throw 'Timed out trying to reopen an interrupted recording'
    }
    $ready = Join-Path $recovery 'studio-ready.txt'
    if ($check.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $ready)) {
        throw "The recovery window exited unexpectedly with code $($check.ExitCode)"
    }
    $result = Get-Content -Raw -LiteralPath $ready
    if ($result -ne 'ready') { throw "Recovery check failed at $result" }
    $reopened = @(Get-ChildItem -LiteralPath $recovery -Directory -Filter 'take-*-recovered-*')
    if ($reopened.Count -ne 1) { throw 'Expected a single recovered project' }
    $original = (Get-FileHash -LiteralPath $video).Hash -eq $videoHash -and (Get-FileHash -LiteralPath $sound).Hash -eq $soundHash
    if (-not $original) { throw 'Recovery changed the original files' }
    $project = Get-Content -Raw -LiteralPath (Join-Path $reopened[0].FullName 'project.blitzrecorder.json') | ConvertFrom-Json
    if ($project.title -ne 'Recovered recording') { throw 'Recovered project is missing its title' }
    $cursor = Get-Content -Raw -LiteralPath (Join-Path $reopened[0].FullName 'cursor-track.json') | ConvertFrom-Json
    if ($cursor.samples.Count -ne 1 -or -not $cursor.samples[0].clicked) { throw 'The last complete pointer sample was lost' }
    Write-Host 'Recovered the interrupted take with audio and pointer data. Both original tracks are unchanged.'
} finally {
    $trace = Join-Path $recovery 'studio-check.txt'
    if (Test-Path -LiteralPath $trace) { Get-Content -Tail 18 -LiteralPath $trace }
    $env:BR_RECOVERY_CHECK = $oldCheck
    $env:WEBVIEW2_USER_DATA_FOLDER = $oldProfile
}
