# Reconnecte l'ADB sans fil de la console Odin, en la decouvrant via mDNS si besoin.
# Usage : .\odin-adb-wifi.ps1 [-Quiet]
param([switch]$Quiet)

$ErrorActionPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
$adb = Join-Path $root '.tools\platform-tools\adb.exe'

function Say($m) { if (-not $Quiet) { Write-Output $m } }

# 1) deja connecte ?
$devices = & $adb devices 2>$null
$tcp = $devices | Where-Object { $_ -match '^(\d+\.\d+\.\d+\.\d+:\d+)\s+device' }
if ($tcp) {
    Say "deja connecte : $($Matches[1])"
    exit 0
}

# 2) decouverte mDNS (_adb._tcp)
$target = $null
foreach ($line in (& $adb mdns services 2>$null)) {
    if ($line -match '_adb\._tcp\s+(\d+\.\d+\.\d+\.\d+:\d+)') { $target = $Matches[1]; break }
}

# 3) repli : derniere IP connue
if (-not $target) {
    $cache = Join-Path $PSScriptRoot 'odin-adb-last.txt'
    if (Test-Path $cache) { $target = (Get-Content $cache -Raw).Trim() }
}

if (-not $target) { Say "console introuvable (mDNS muet, pas de cache)"; exit 1 }

$out = & $adb connect $target 2>&1
Say "connect $target -> $out"
$target | Out-File -FilePath (Join-Path $PSScriptRoot 'odin-adb-last.txt') -Encoding ascii -NoNewline

$ok = (& $adb devices 2>$null) -match [regex]::Escape($target) + '\s+device'
if ($ok) { exit 0 } else { exit 1 }
