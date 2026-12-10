param(
    [string]$OutputDir = "Apps\WindowsStudio\build-native\webview2",
    [string]$Version = "1.0.2903.40"
)

$ErrorActionPreference = "Stop"

if (-not [IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path (Get-Location) $OutputDir
}

$header = Join-Path $OutputDir "include\WebView2.h"
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
$dll = Join-Path $OutputDir "bin\$arch\WebView2Loader.dll"

if ((Test-Path $header) -and (Test-Path $dll)) {
    Write-Host "WebView2 SDK already present at $OutputDir ($arch)"
    exit 0
}

$url = "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$Version"
$zipPath = Join-Path $env:TEMP "Microsoft.Web.WebView2.$Version.zip"
$extractPath = Join-Path $env:TEMP "Microsoft.Web.WebView2.$Version"

Write-Host "Fetching Microsoft.Web.WebView2 $Version ($arch)..."
Invoke-WebRequest -Uri $url -OutFile $zipPath

if (Test-Path $extractPath) {
    Remove-Item -Recurse -Force $extractPath
}
Expand-Archive -LiteralPath $zipPath -DestinationPath $extractPath

New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "include") | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir "bin\$arch") | Out-Null

Copy-Item -Force (Join-Path $extractPath "build\native\include\WebView2.h") (Join-Path $OutputDir "include\WebView2.h")
Copy-Item -Force (Join-Path $extractPath "build\native\include\WebView2EnvironmentOptions.h") (Join-Path $OutputDir "include\WebView2EnvironmentOptions.h")
Copy-Item -Force (Join-Path $extractPath "runtimes\win-$arch\native\WebView2Loader.dll") $dll

Remove-Item -Force $zipPath
Remove-Item -Recurse -Force $extractPath

Write-Host "WebView2 SDK staged at $OutputDir"
