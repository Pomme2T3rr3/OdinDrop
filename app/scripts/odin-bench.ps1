# Odin bench - mesure le debit reseau et la vitesse d'ecriture sur la console.
#
#   .\scripts\odin-bench.ps1                      (console detectee automatiquement)
#   .\scripts\odin-bench.ps1 -Device 192.168.0.188:5555
#
# Mesures :
#   1. debit HTTP console <- PC (fichier de 256 Mo tire avec curl vers /data/local/tmp)
#   2. creation de petits fichiers sur la microSD (extraction d'une archive de 3000 fichiers)
#   3. creation des memes fichiers sur le stockage interne (/sdcard)
#   4. recommandation de destination
#
# Aucun root, aucun fichier laisse derriere : tout est supprime a la fin.

param(
    [string]$Device,
    [string]$Dest = '/storage/EFDF-69C9/Roms',
    [int]$NetMb = 256,
    [int]$Files = 3000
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

function Resolve-Dev {
    param([string]$Forced)
    if ($Forced) { return $Forced }
    $lines = & $adb devices 2>$null
    $wifi = $null
    $usb = $null
    foreach ($l in $lines) {
        if ($l -match '^(\S+)\s+device') {
            $id = $Matches[1]
            if ($id -match ':') { if (-not $wifi) { $wifi = $id } }
            elseif (-not $usb) { $usb = $id }
        }
    }
    if ($wifi) { return $wifi }
    return $usb
}

function Get-FreePort {
    $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $l.Start()
    $p = $l.LocalEndpoint.Port
    $l.Stop()
    return $p
}

function Get-PcIp {
    param([string]$Dev)
    try {
        $target = ($Dev -split ':')[0]
        if ($target -notmatch '^\d+\.\d+\.\d+\.\d+$') { return $null }
        $prefix = ($target -split '\.')[0..2] -join '.'
        $c = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -like "$prefix.*" -and $_.IPAddress -ne $target -and $_.PrefixOrigin -ne 'WellKnown' } |
            Select-Object -First 1
        if ($c) { return $c.IPAddress }
    }
    catch { }
    return $null
}

function Start-Server {
    param([string]$Dir, [string]$BindIp)
    $python = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $python) { throw 'python introuvable' }
    $port = Get-FreePort
    $p = Start-Process -FilePath $python -ArgumentList '-m', 'http.server', "$port", '--bind', '0.0.0.0', '--directory', $Dir -PassThru -WindowStyle Hidden
    $ok = $false
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 150
        try {
            $client = [System.Net.Sockets.TcpClient]::new()
            $client.Connect('127.0.0.1', $port)
            $client.Close()
            $ok = $true
            break
        }
        catch { }
    }
    if (-not $ok) { try { $p.Kill() } catch { } ; throw 'le serveur HTTP ne repond pas' }
    return [pscustomobject]@{ Process = $p; Port = $port; Ip = $(if ($BindIp) { $BindIp } else { '127.0.0.1' }) }
}

function Stop-Server {
    param($Server)
    if ($Server -and $Server.Process) { try { $Server.Process.Kill() } catch { } }
}

$dev = Resolve-Dev -Forced $Device
if (-not $dev) { Write-Output 'Aucune console detectee (adb devices vide).' ; exit 1 }

$label = if ($dev -match ':') { 'Wi-Fi' } else { 'USB' }
Write-Output ("Console   : {0} ({1})" -f $dev, $label)
$pcIp = Get-PcIp -Dev $dev
if ($dev -match ':' -and -not $pcIp) {
    Write-Output 'Adresse PC introuvable sur le meme sous-reseau : test reseau ignore.'
}

$tmp = Join-Path $env:TEMP 'odin-bench'
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$remoteTmp = '/data/local/tmp'
$sandbox = '/storage/EFDF-69C9/.odin-bench'
$sandboxInt = '/sdcard/.odin-bench'
$results = [ordered]@{}

try {
    # ---------------------------------------------------------- 1. debit reseau
    if ($pcIp) {
        Write-Output ''
        Write-Output '== 1/3 Debit reseau (HTTP, console <- PC) =='
        $blob = Join-Path $tmp 'payload.bin'
        $fs = [IO.File]::OpenWrite($blob)
        $buf = New-Object byte[] (4MB)
        $rnd = [System.Random]::new(1234)
        $written = 0
        $target = $NetMb * 1MB
        while ($written -lt $target) {
            $rnd.NextBytes($buf)
            $n = [Math]::Min($buf.Length, $target - $written)
            $fs.Write($buf, 0, $n)
            $written += $n
        }
        $fs.Close()

        $srv = Start-Server -Dir $tmp -BindIp $pcIp
        try {
            $url = 'http://{0}:{1}/payload.bin' -f $srv.Ip, $srv.Port
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $stats = (Invoke-Adb @('-s', $dev, 'shell', "curl -f -sS --retry 1 -o /data/local/tmp/.odin-bench.bin '$url' -w '%{size_download}|%{speed_download}|%{time_total}'") | Out-String).Trim()
            $sw.Stop()
            Write-Output ("curl      : {0}" -f $stats)
            $mbps = 0
            if ($stats -match '^\d+\|([\d\.]+)\|') { $mbps = [double]$Matches[1] / 1MB }
            if ($mbps -le 0) { $mbps = ($NetMb) / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001) }
            $results['reseau'] = $mbps
            Write-Output ("Reseau    : {0:N1} Mo/s  ({1:N0} Mo en {2:N1} s)" -f $mbps, $NetMb, $sw.Elapsed.TotalSeconds)
            Invoke-Adb @('-s', $dev, 'shell', 'rm -f /data/local/tmp/.odin-bench.bin') | Out-Null
        }
        finally { Stop-Server $srv }
        Remove-Item $blob -Force -ErrorAction SilentlyContinue
    }

    # ---------------------------------------------------------- 2. petits fichiers
    Write-Output ''
    Write-Output ("== 2/3 Creation de {0} petits fichiers (archive tar) ==" -f $Files)
    $srcDir = Join-Path $tmp 'tree'
    for ($d = 0; $d -lt 30; $d++) {
        $sub = Join-Path $srcDir ("d{0:D2}" -f $d)
        New-Item -ItemType Directory -Force -Path $sub | Out-Null
        for ($f = 0; $f -lt [Math]::Ceiling($Files / 30); $f++) {
            $name = Join-Path $sub ("f{0:D4}.bin" -f $f)
            $bytes = New-Object byte[] 2048
            [IO.File]::WriteAllBytes($name, $bytes)
        }
    }
    $countReal = @(Get-ChildItem -LiteralPath $srcDir -Recurse -File).Count
    $tarFile = Join-Path $tmp 'tree.tar'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & tar -cf $tarFile -C $srcDir .
    $sw.Stop()
    $tarMb = (Get-Item $tarFile).Length / 1MB
    Write-Output ("Archive   : {0:N0} fichiers, {1:N1} Mo en {2:N1} s" -f $countReal, $tarMb, $sw.Elapsed.TotalSeconds)

    $srv2 = Start-Server -Dir $tmp -BindIp $pcIp
    try {
        $url2 = 'http://{0}:{1}/tree.tar' -f $srv2.Ip, $srv2.Port

        foreach ($pair in @(@('microSD', $sandbox), @('interne', $sandboxInt))) {
            $place = $pair[0]
            $dir = $pair[1]
            Invoke-Adb @('-s', $dev, 'shell', "rm -rf '$dir'; mkdir -p '$dir'") | Out-Null
            $sw = [Diagnostics.Stopwatch]::StartNew()
            if ($pcIp) {
                Invoke-Adb @('-s', $dev, 'shell', "curl -f -sS '$url2' | tar -x -f - -C '$dir'") | Out-Null
            }
            else {
                Invoke-Adb @('-s', $dev, 'push', $tarFile, '/data/local/tmp/tree.tar') | Out-Null
                Invoke-Adb @('-s', $dev, 'shell', "tar -xf /data/local/tmp/tree.tar -C '$dir'") | Out-Null
                Invoke-Adb @('-s', $dev, 'shell', 'rm -f /data/local/tmp/tree.tar') | Out-Null
            }
            $sw.Stop()
            $got = (Invoke-Adb @('-s', $dev, 'shell', "find '$dir' -type f | wc -l") | Out-String).Trim()
            $rate = $countReal / [Math]::Max($sw.Elapsed.TotalSeconds, 0.001)
            $results[$place] = $rate
            Write-Output ("{0,-9} : {1,5:N0} fichiers/s  ({2:N1} s, {3} fichiers verifies)" -f $place, $rate, $sw.Elapsed.TotalSeconds, $got)
            Invoke-Adb @('-s', $dev, 'shell', "rm -rf '$dir'") | Out-Null
        }
    }
    finally { Stop-Server $srv2 }

    # ---------------------------------------------------------- 3. conseil
    Write-Output ''
    Write-Output '== 3/3 Recommandation =='
    if ($results.Contains('microSD') -and $results.Contains('interne')) {
        $sd = $results['microSD']; $int = $results['interne']
        Write-Output ("Carte SD  : {0:N0} fichiers/s" -f $sd)
        Write-Output ("Interne   : {0:N0} fichiers/s  (x{1:N1})" -f $int, ($int / [Math]::Max($sd, 1)))
        if ($int -gt $sd * 1.6) {
            Write-Output 'Conseil   : pour un jeu a milliers de petits fichiers, viser /sdcard/Roms.'
        }
        else {
            Write-Output 'Conseil   : la carte et l interne se valent, garder la carte pour la place.'
        }
    }
    if ($results.Contains('reseau')) {
        Write-Output ("Reseau    : {0:N1} Mo/s (HTTP)." -f $results['reseau'])
        if ($results['reseau'] -gt 35) { Write-Output 'Le reseau n est pas le goulot : c est l ecriture sur la console.' }
        else { Write-Output 'Reseau faible : verifier le Wi-Fi 5 GHz, le cable Ethernet et le pare-feu.' }
    }
    Write-Output ''
    Write-Output '== BENCHMARK TERMINE =='
    exit 0
}
finally {
    Invoke-Adb @('-s', $dev, 'shell', "rm -rf '$sandbox' '$sandboxInt' /data/local/tmp/.odin-bench.bin /data/local/tmp/tree.tar") | Out-Null
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
