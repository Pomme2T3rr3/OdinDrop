# Copie rapide d'un ou plusieurs dossiers/fichiers de ROM du PC vers la console.
#
#   .\odin-push-rom.ps1 -Path "E:\Extracted ROMs\Zelda BOTW"
#   .\odin-push-rom.ps1 -Path "E:\Extracted ROMs\Animal Crossing NH","E:\ROM Yuzu\Mon Jeu.xci"
#   .\odin-push-rom.ps1 -Path "E:\Extracted ROMs\Zelda BOTW" -Method adb   (ancien mode, 2x plus lent)
#
# Deux modes :
#   http (defaut) : le PC sert l'archive en HTTP, la console la tire avec curl -> ~52 Mo/s mesure
#   adb           : adb push classique -> ~26 Mo/s mesure
# Dans les deux cas, on envoie UNE seule archive tar (jamais les milliers de petits fichiers
# un par un), on l'extrait sur la console, on verifie le nombre de fichiers, on nettoie.
#
# Options : [-Dest /storage/EFDF-69C9/Roms] [-Compress] [-SkipExisting] [-KeepArchive] [-Device <serial>]
param(
    [Parameter(Mandatory = $true)][string[]]$Path,
    [string]$Dest = '/storage/EFDF-69C9/Roms',
    [ValidateSet('http', 'adb')][string]$Method = 'http',
    [switch]$Compress,
    [switch]$KeepArchive,
    [switch]$SkipExisting,
    [string]$Device
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$adb = Join-Path $root '.tools\platform-tools\adb.exe'
if (-not (Test-Path -LiteralPath $adb)) {
    $cand = @(
        (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'),
        (Join-Path $env:ProgramFiles 'platform-tools\adb.exe')
    )
    foreach ($p in $cand) { if (Test-Path -LiteralPath $p) { $adb = $p; break } }
    if (-not (Test-Path -LiteralPath $adb)) {
        $sysAdb = Get-Command adb -ErrorAction SilentlyContinue
        if ($sysAdb) { $adb = $sysAdb.Source }
    }
}
$python = (Get-Command python -ErrorAction SilentlyContinue).Source
$script:adbExit = 0

function Invoke-Adb {
    param([string[]]$AdbArgs)
    if (-not (Test-Path -LiteralPath $adb)) {
        $script:adbExit = 127
        return @('adb introuvable : installe platform-tools ou place-le dans .tools\platform-tools')
    }
    $ErrorActionPreference = 'Continue'
    $out = & $adb @AdbArgs 2>&1
    $script:adbExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    return $out
}

function Get-Device {
    param([string]$Forced)
    if ($Forced) { return $Forced }
    $devs = @()
    foreach ($line in (Invoke-Adb @('devices'))) {
        if ($line -match '^(\S+)\s+device') { $devs += $Matches[1] }
    }
    if ($devs.Count -eq 0) {
        foreach ($ip in @('192.168.0.188:5555', '192.168.1.144:5555')) {
            Invoke-Adb @('connect', $ip) | Out-Null
            Start-Sleep -Milliseconds 400
            foreach ($line in (Invoke-Adb @('devices'))) {
                if ($line -match ('^' + [regex]::Escape($ip) + '\s+device')) { return $ip }
            }
        }
    }
    if ($devs.Count -eq 0) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'odin-adb-wifi.ps1') -Quiet | Out-Null
        foreach ($line in (Invoke-Adb @('devices'))) {
            if ($line -match '^(\S+)\s+device') { $devs += $Matches[1] }
        }
    }
    if ($devs.Count -eq 0) { throw "Aucune console ADB joignable (allume-la / verifie le Wi-Fi)." }
    $usb = @($devs | Where-Object { $_ -notmatch ':' })
    if ($usb.Count -gt 0) { return $usb[0] }
    return $devs[0]
}

# IP Wi-Fi de la console (pour choisir la bonne carte reseau du PC)
function Get-ConsoleIp {
    param([string]$Dev)
    if ($Dev -match '^(\d{1,3}(?:\.\d{1,3}){3}):\d+$') { return $Matches[1] }
    $line = (Invoke-Adb @('-s', $Dev, 'shell', "ip -f inet addr show wlan0 2>/dev/null | grep inet") | Out-String)
    if ($line -match 'inet (\d{1,3}(?:\.\d{1,3}){3})') { return $Matches[1] }
    return $null
}

# IP du PC sur le meme /24 que la console
function Get-PcIpFor {
    param([string]$ConsoleIp)
    if (-not $ConsoleIp) { return $null }
    $prefix = ($ConsoleIp -replace '\.\d+$', '.')
    $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress.StartsWith($prefix) -and $_.IPAddress -notlike '169.254.*' } |
        Select-Object -First 1
    if ($ip) { return $ip.IPAddress }
    return $null
}

function Start-HttpServer {
    param([string]$Dir, [string]$BindIp)
    if (-not $python) { throw "python introuvable" }
    for ($try = 0; $try -lt 8; $try++) {
        $port = Get-Random -Minimum 8300 -Maximum 8999
        $proc = Start-Process -FilePath $python -ArgumentList @('-m', 'http.server', "$port", '--bind', '0.0.0.0', '--directory', "$Dir") -WindowStyle Hidden -PassThru
        $ready = $false
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Milliseconds 200
            try {
                $client = New-Object System.Net.Sockets.TcpClient
                $client.Connect('127.0.0.1', $port)
                $client.Close()
                $ready = $true
                break
            }
            catch { }
        }
        if ($ready) { return [pscustomobject]@{ Proc = $proc ; Port = $port ; Ip = $BindIp } }
        try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
    throw "impossible de demarrer le serveur HTTP"
}

function Stop-HttpServer {
    param($Ctx)
    if ($Ctx -and $Ctx.Proc) {
        try { Stop-Process -Id $Ctx.Proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
}

function Push-One {
    param([string]$Src, [string]$Dev, [string]$UseMethod)

    $Src = (Resolve-Path -LiteralPath $Src).Path
    $leaf = Split-Path -Leaf $Src
    $parent = Split-Path -Parent $Src

    Write-Output ""
    Write-Output "########## $leaf ##########"

    Invoke-Adb @('-s', $Dev, 'shell', "mkdir -p '$Dest'") | Out-Null

    # ---------- fichier seul ----------
    if (Test-Path -LiteralPath $Src -PathType Leaf) {
        $fileSize = (Get-Item -LiteralPath $Src).Length
        Write-Output ("Source    : {0} ({1:N2} Go)" -f $Src, ($fileSize / 1GB))
        if ($SkipExisting) {
            $exists = (Invoke-Adb @('-s', $Dev, 'shell', "[ -f '$Dest/$leaf' ] && echo yes || echo no") | Out-String).Trim()
            if ($exists -eq 'yes') { Write-Output "Deja present -> ignore (-SkipExisting)." ; $script:lastOk = $true ; return }
        }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $server = $null
        try {
            if ($UseMethod -eq 'http') {
                $server = Start-HttpServer -Dir $parent -BindIp $script:pcIp
                $encoded = [uri]::EscapeDataString($leaf)
                $url = 'http://{0}:{1}/{2}' -f $server.Ip, $server.Port, $encoded
                Write-Output ("URL       : {0}" -f $url)
                $stats = (Invoke-Adb @('-s', $Dev, 'shell', "curl -f -sS --retry 2 -o '$Dest/$leaf' '$url' -w '%{size_download}|%{speed_download}|%{time_total}'") | Out-String).Trim()
                Write-Output ("curl      : {0}" -f $stats)
            }
            else {
                Invoke-Adb @('-s', $Dev, 'push', $Src, "$Dest/$leaf") | Out-Null
            }
        }
        finally { Stop-HttpServer $server }
        $sw.Stop()
        if ($script:adbExit -ne 0) { throw "transfert a echoue" }
        Write-Output ("Transfert : {0:N2} Go en {1:N1} s -> {2:N1} Mo/s" -f ($fileSize / 1GB), $sw.Elapsed.TotalSeconds, (($fileSize / 1MB) / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001)))
        $remoteSize = (Invoke-Adb @('-s', $Dev, 'shell', "stat -c %s '$Dest/$leaf' 2>/dev/null") | Out-String).Trim()
        $ok = ($remoteSize -match '^\d+$') -and ([int64]$remoteSize -eq $fileSize)
        Write-Output ("Taille    : {0} sur la console / {1} sur le PC -> {2}" -f $remoteSize, $fileSize, $(if ($ok) { 'OK' } else { 'ECART A VERIFIER' }))
        $script:lastOk = $ok
    return
    }

    # ---------- dossier (romfs/exefs/...) ----------
    $files = @(Get-ChildItem -LiteralPath $Src -Recurse -File -Force -ErrorAction SilentlyContinue)
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum
    if (-not $bytes) { $bytes = 0 }
    Write-Output ("Source    : {0}" -f $Src)
    Write-Output ("Contenu   : {0} fichiers, {1:N2} Go" -f $files.Count, ($bytes / 1GB))

    if ($SkipExisting) {
        $exists = (Invoke-Adb @('-s', $Dev, 'shell', "[ -d '$Dest/$leaf' ] && echo yes || echo no") | Out-String).Trim()
        if ($exists -eq 'yes') { Write-Output "Deja present sur la console -> ignore (-SkipExisting)." ; $script:lastOk = $true ; return }
    }

    $suffix = if ($Compress) { '.tar.gz' } else { '.tar' }
    $tmpDir = Join-Path $env:TEMP 'odin-push-rom'
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    $safeLeaf = ($leaf -replace '[^\w\-\.]', '_')
    $archName = "odin-$safeLeaf-$(Get-Date -Format 'HHmmss')$suffix"
    $tarLocal = Join-Path $tmpDir $archName

    $swTotal = [Diagnostics.Stopwatch]::StartNew()

    Write-Output "== 1/4 Archive locale =="
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & tar.exe -C $parent $(if ($Compress) { '-czf' } else { '-cf' }) $tarLocal $leaf
    if ($LASTEXITCODE -ne 0) { throw "tar a echoue (code $LASTEXITCODE)" }
    $sw.Stop()
    $tarSize = (Get-Item -LiteralPath $tarLocal).Length
    $ratio = if ($Compress) { " - x{0:N2}" -f ($bytes / [Math]::Max($tarSize, 1)) } else { '' }
    Write-Output ("Archive   : {0:N0} Mo en {1:N1} s ({2:N0} Mo/s){3}" -f ($tarSize / 1MB), $sw.Elapsed.TotalSeconds, ($tarSize / 1MB / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001)), $ratio)

    # En HTTP on extrait A LA VOLEE (curl | tar) : l'archive ne touche jamais le stockage
    # de la console -> pas de 15 Go ecrits puis relus. En adb on depose l'archive puis on extrait.
    $remoteDir = '/data/local/tmp'
    $dfLine = (Invoke-Adb @('-s', $Dev, 'shell', "df -k $remoteDir 2>/dev/null | tail -1") | Out-String).Trim()
    $freeKb = 0
    if ($dfLine -match '\s(\d+)\s+\d+%') { $freeKb = [int64]$Matches[1] }
    if ($freeKb -gt 0 -and ($freeKb * 1KB) -lt ($tarSize + 1GB)) {
        $remoteDir = $Dest
        Write-Output "  (place insuffisante dans /data : archive posee sur la carte cible)"
    }
    $tarRemote = "$remoteDir/.odin-$safeLeaf-$suffix"

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $server = $null
    try {
        if ($UseMethod -eq 'http') {
            Write-Output "== 2/3 Transfert + extraction en flux (http) =="
            $server = Start-HttpServer -Dir $tmpDir -BindIp $script:pcIp
            $url = 'http://{0}:{1}/{2}' -f $server.Ip, $server.Port, [uri]::EscapeDataString($archName)
            Write-Output ("URL       : {0}" -f $url)
            $tarFlag = if ($Compress) { '-xz' } else { '-x' }
            Invoke-Adb @('-s', $Dev, 'shell', "curl -f -sS --retry 2 '$url' | tar $tarFlag -f - -C '$Dest'") | Out-Null
            $sw.Stop()
            if ($script:adbExit -ne 0) { throw "transfert a echoue" }
            Write-Output ("Transfert : {0:N0} Mo en {1:N1} s -> {2:N1} Mo/s (flux direct)" -f ($tarSize / 1MB), $sw.Elapsed.TotalSeconds, (($tarSize / 1MB) / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001)))
        }
        else {
            Write-Output "== 2/3 Transfert (adb push) =="
            Invoke-Adb @('-s', $Dev, 'push', $tarLocal, $tarRemote) | Out-Null
            $sw.Stop()
            if ($script:adbExit -ne 0) { throw "adb push a echoue" }
            Write-Output ("Transfert : {0:N0} Mo en {1:N1} s -> {2:N1} Mo/s" -f ($tarSize / 1MB), $sw.Elapsed.TotalSeconds, (($tarSize / 1MB) / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001)))

            Write-Output "== 2b/3 Extraction vers $Dest =="
            $sw2 = [Diagnostics.Stopwatch]::StartNew()
            if ($Compress) {
                Invoke-Adb @('-s', $Dev, 'shell', "tar -xzf '$tarRemote' -C '$Dest' 2>/dev/null || (gzip -dc '$tarRemote' | tar -xf - -C '$Dest')") | Out-Null
            }
            else {
                Invoke-Adb @('-s', $Dev, 'shell', "tar -xf '$tarRemote' -C '$Dest'") | Out-Null
            }
            $sw2.Stop()
            if ($script:adbExit -ne 0) { throw "extraction a echoue sur la console" }
            Write-Output ("Extraction: {0:N1} s" -f $sw2.Elapsed.TotalSeconds)
            Invoke-Adb @('-s', $Dev, 'shell', "rm -f '$tarRemote'") | Out-Null
        }
    }
    finally { Stop-HttpServer $server }

    Write-Output "== 3/3 Verification =="
    $remoteCount = (Invoke-Adb @('-s', $Dev, 'shell', "find '$Dest/$leaf' -type f 2>/dev/null | wc -l") | Out-String).Trim()
    $ok = ($remoteCount -match '^\d+$') -and ([int]$remoteCount -eq $files.Count)
    Write-Output ("Fichiers  : {0} sur la console / {1} sur le PC -> {2}" -f $remoteCount, $files.Count, $(if ($ok) { 'OK' } else { 'ECART A VERIFIER' }))

    Remove-Item -LiteralPath $tarLocal -Force -ErrorAction SilentlyContinue

    $swTotal.Stop()
    Write-Output ("== {0} : {1:N1} min -> {2}/{3} ==" -f $leaf, $swTotal.Elapsed.TotalMinutes, $Dest, $leaf)
    $script:lastOk = $ok
    return
}

# ---------------------------------------------------------------- main
$dev = Get-Device -Forced $Device
$link = if ($dev -match ':') { 'Wi-Fi' } else { 'USB' }
Write-Output ("Console   : {0} ({1})" -f $dev, $link)

$consoleIp = Get-ConsoleIp -Dev $dev
$script:pcIp = Get-PcIpFor -ConsoleIp $consoleIp
if ($Method -eq 'http' -and (-not $python -or -not $script:pcIp)) {
    Write-Output ("HTTP indisponible (python={0}, ip PC={1}) -> bascule en adb push." -f [bool]$python, $script:pcIp)
    $Method = 'adb'
}
if ($Method -eq 'http') {
    Write-Output ("Mode      : HTTP (console {0} <- PC {1})" -f $consoleIp, $script:pcIp)
}
else {
    Write-Output "Mode      : adb push"
}

$free = ((Invoke-Adb @('-s', $dev, 'shell', "df -k '$Dest' 2>/dev/null || df -k /storage/EFDF-69C9 2>/dev/null || df -k /sdcard") | Out-String).Trim() -split "`n" | Select-Object -Last 1)
Write-Output ("Espace    : {0}" -f $free)

$failed = @()
foreach ($p in $Path) {
    try {
        $script:lastOk = $false
        Push-One -Src $p -Dev $dev -UseMethod $Method
        if (-not $script:lastOk) { $failed += $p }
    }
    catch {
        Write-Output ("ERREUR sur {0} : {1}" -f $p, $_.Exception.Message)
        $failed += $p
    }
}

Write-Output ""
if ($failed.Count -eq 0) { Write-Output "== TOUT EST OK ==" ; exit 0 }
Write-Output ("== ECHECS : {0} ==" -f ($failed -join ' | '))
exit 1
