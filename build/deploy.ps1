# Copies the mod into all three episodes and builds the release zip.
# Called by the "Deploy" build of VaderImmortal_bhaptics.vcxproj; can also be run by hand:
#   powershell -ExecutionPolicy Bypass -File build\deploy.ps1 -Library "G:\Oculus\Software"

param(
    [string]$Library = "G:\Oculus\Software",
    [string]$ZipName = "VaderImmortal_bhaptics.zip"
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

# -- 1) Deploy into the games -------------------------------------------------

foreach ($episode in "episode-1", "episode-ii", "episode-iii") {
    $dir = Join-Path $Library "ilmxlab-vader-immortal-$episode/WKND/Binaries/Win64"
    if (Test-Path (Join-Path $dir "WKND-Win64-Shipping.exe")) {
        Write-Host "${episode}: $dir"
        & (Join-Path $repo "install.ps1") -GameWin64 $dir
    } else {
        Write-Warning "$episode not found at $dir - skipped."
    }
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
