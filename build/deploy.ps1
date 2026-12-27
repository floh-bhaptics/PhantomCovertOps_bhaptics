# Copies the mod into the game folder and builds the release zip.
# Called by the "Deploy" build of PhantomCovertOps_bhaptics.vcxproj; can also be run by hand:
#   powershell -ExecutionPolicy Bypass -File build\deploy.ps1 -GameWin64 "<...>\Phantom\Binaries\Win64"

param(
    [string]$GameWin64 = "G:\Oculus\Software\ndreams-phantom-rift\Phantom\Binaries\Win64",
    [string]$ZipName   = "PhantomCovertOps_bhaptics.zip"
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

# -- 1) Deploy into the game --------------------------------------------------

if (Test-Path (Join-Path $GameWin64 "Phantom-Win64-Shipping.exe")) {
    & (Join-Path $repo "install.ps1") -GameWin64 $GameWin64
    if ($LASTEXITCODE -ne 0) { exit 1 }
} else {
    Write-Warning "Game not found at $GameWin64 - skipping deploy, building zip only."
}

# -- 2) Release zip -----------------------------------------------------------

$release = Join-Path $repo "release"
$stage   = Join-Path $release "stage"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null
foreach ($item in "scripts", "lib", "ue4ss", "Install.bat", "install.ps1", "README.md") {
    Copy-Item (Join-Path $repo $item) $stage -Recurse
}
Get-ChildItem $stage -Recurse -Filter *.lib | Remove-Item

$zip = Join-Path $release $ZipName
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip
Remove-Item $stage -Recurse -Force
Write-Host "Release zip: $zip"
exit 0
