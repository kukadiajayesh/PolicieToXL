# Build the Windows installer for the native (WPF) app.
#
#   powershell -ExecutionPolicy Bypass -File windows\build.ps1 [-Version 1.2.3] [-SkipTests]
#
# Needs the .NET 10 SDK and Inno Setup 6 (ISCC.exe). Produces
#   windows\publish\win-x64, windows\publish\win-x86   (self-contained app folders)
#   windows\installer\Output\InsurancePolicyExtractorSetup.exe
param(
    [string]$Version = "1.0.0",
    [switch]$SkipTests
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

if (-not $SkipTests) {
    dotnet test --project tests\PdfXl.Core.Tests -c Release
    if ($LASTEXITCODE) { throw "tests failed" }
}

foreach ($rid in "win-x64", "win-x86") {
    $out = "publish\$rid"
    if (Test-Path $out) { Remove-Item -Recurse -Force $out }
    dotnet publish src\PdfXl.App -c Release -r $rid --self-contained `
        -p:PublishReadyToRun=true -p:Version=$Version -o $out
    if ($LASTEXITCODE) { throw "publish $rid failed" }
}

$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\InnoSetup6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw "Inno Setup 6 not found - install it from https://jrsoftware.org/isdl.php" }

$env:APP_VERSION = $Version
& $iscc installer\installer.iss
if ($LASTEXITCODE) { throw "ISCC failed" }
Write-Host "Installer: $PSScriptRoot\installer\Output\InsurancePolicyExtractorSetup.exe"
