# Installs the mod into Phantom: Covert Ops. Called by Install.bat.
# With -GameWin64, into that folder without searching (used by build\deploy.ps1).
param([string]$GameWin64 = "")

$ErrorActionPreference = "Stop"
$modName  = "PhantomCovertOps_bhaptics"
$gameExe  = "Phantom-Win64-Shipping.exe"
$subDir   = "Software\ndreams-phantom-rift\Phantom\Binaries\Win64"
$ue4ssUrl = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip"

$dir = $GameWin64
if (-not $dir) {
    # Libraries of the Meta Horizon Link (Oculus) app, as listed in the registry, and the usual places
    $libraries = @(Get-ItemProperty 'HKCU:\Software\Oculus VR, LLC\Oculus\Libraries\*' -ErrorAction SilentlyContinue | ForEach-Object { $_.OriginalPath })
    $libraries += "C:\Program Files\Oculus\Software"
    foreach ($drive in "C", "D", "E", "F", "G", "H", "I", "J", "K") {
        foreach ($folder in "Oculus", "Games\Oculus", "OculusLibrary", "Oculus Library") { $libraries += "${drive}:\$folder" }
    }
    $dir = $libraries | Where-Object { $_ } | ForEach-Object { "$_\$subDir" } |
        Where-Object { Test-Path -LiteralPath "$_\$gameExe" } | Select-Object -First 1
    if (-not $dir) {
        Write-Host "Could not find the game. Please enter the full path of its Win64 folder,"
        Write-Host "for example D:\Oculus\$subDir"
        $dir = "$(Read-Host 'Path (or just Enter to stop)')".Trim('" ')
        if (-not $dir) { exit 1 }
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $dir $gameExe))) { Write-Warning "$gameExe not found in $dir"; exit 1 }
Write-Host "Game: $dir"

if (-not (Test-Path -LiteralPath (Join-Path $dir "dwmapi.dll")) -or -not (Test-Path -LiteralPath (Join-Path $dir "UE4SS-settings.ini"))) {
    Write-Warning "UE4SS v3.0.1 is not installed there. Unzip this file into the folder and run the installer again:"
    Write-Host "  $ue4ssUrl"
    exit 1
}

$target = Join-Path (Join-Path (Join-Path $dir "Mods") $modName) "Scripts"
New-Item -ItemType Directory -Force $target | Out-Null
foreach ($file in "scripts/main.lua", "lib/bhaptics_library.dll", "lib/bhaptics_wrapper.dll", "lib/game_thread.dll") {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $target -Force
}
& (Join-Path $PSScriptRoot "ue4ss/configure_ue4ss.ps1") -GameWin64 $dir

# Add the mod to mods.txt, before the Keybinds block, which UE4SS wants to stay last
$modsTxt = Join-Path (Join-Path $dir "Mods") "mods.txt"
$lines = @()
if (Test-Path -LiteralPath $modsTxt) { $lines = @(Get-Content -LiteralPath $modsTxt) }
if (-not ($lines -match "^\s*$modName\s*:")) {
    $before = @(); $after = @()
    foreach ($line in $lines) {
        if ($after.Count -gt 0 -or $line -match "Built-in keybinds") { $after += $line } else { $before += $line }
    }
    Set-Content -LiteralPath $modsTxt -Value ($before + "$modName : 1" + $after) -Encoding ASCII
}
Write-Host ""
Write-Host "Installed. Start the bHaptics Player, then launch the game normally and wait for the heartbeat."
exit 0
