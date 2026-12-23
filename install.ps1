# Installs the mod into every episode of Vader Immortal that it finds. Called by Install.bat.
# With -GameWin64, only into that folder (used by build\deploy.ps1).
param([string]$GameWin64 = "")

$ErrorActionPreference = "Stop"
$modName  = "VaderImmortal_bhaptics"
$gameExe  = "WKND-Win64-Shipping.exe"
$episodes = "episode-1", "episode-ii", "episode-iii"
$ue4ssUrl = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip"

function Install-Mod([string]$dir) {
    if (-not (Test-Path -LiteralPath (Join-Path $dir "dwmapi.dll")) -or -not (Test-Path -LiteralPath (Join-Path $dir "UE4SS-settings.ini"))) {
        Write-Warning "UE4SS v3.0.1 is not installed there, skipped. Unzip this file into the folder and run the installer again:"
        Write-Host "  $ue4ssUrl"
        return $false
    }
    $target = Join-Path (Join-Path (Join-Path $dir "Mods") $modName) "Scripts"
    New-Item -ItemType Directory -Force $target | Out-Null
    foreach ($file in "scripts/main.lua", "lib/bhaptics_library.dll", "lib/bhaptics_wrapper.dll", "lib/game_thread.dll") {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $target -Force
    }
    & (Join-Path $PSScriptRoot "ue4ss/configure_ue4ss.ps1") -GameWin64 $dir | Out-Null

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
    Write-Host "  Installed."
    return $true
}

if ($GameWin64) {
    if (-not (Install-Mod $GameWin64)) { exit 1 }
    exit 0
}

# Libraries of the Meta Horizon Link (Oculus) app, as listed in the registry, and the usual places
$libraries = @(Get-ItemProperty 'HKCU:\Software\Oculus VR, LLC\Oculus\Libraries\*' -ErrorAction SilentlyContinue | ForEach-Object { $_.OriginalPath })
$libraries += "C:\Program Files\Oculus\Software"
foreach ($drive in "C", "D", "E", "F", "G", "H", "I", "J", "K") {
    foreach ($folder in "Oculus", "Games\Oculus", "OculusLibrary", "Oculus Library") { $libraries += "${drive}:\$folder" }
}

$installed = 0
foreach ($episode in $episodes) {
    $dir = $libraries | Where-Object { $_ } | ForEach-Object { "$_\Software\ilmxlab-vader-immortal-$episode\WKND\Binaries\Win64" } |
        Where-Object { Test-Path -LiteralPath "$_\$gameExe" } | Select-Object -First 1
    if (-not $dir) { Write-Host "${episode}: not found"; continue }
    Write-Host "${episode}: $dir"
    if (Install-Mod $dir) { $installed++ }
}

if ($installed -eq 0) {
    Write-Host ""
    Write-Host "Nothing was installed. If the game is somewhere else, enter the full path of an episode's Win64 folder,"
    Write-Host "for example D:\Oculus\Software\ilmxlab-vader-immortal-episode-1\WKND\Binaries\Win64"
    $dir = "$(Read-Host 'Path (or just Enter to stop)')".Trim('" ')
    if (-not $dir) { exit 1 }
    if (-not (Test-Path -LiteralPath (Join-Path $dir $gameExe))) { Write-Warning "$gameExe not found there."; exit 1 }
    if (-not (Install-Mod $dir)) { exit 1 }
    $installed = 1
}
Write-Host ""
Write-Host "Done, installed for $installed episode(s)."
Write-Host "Start the bHaptics Player, then launch the game normally and wait for the heartbeat."
