# Genere Resources/app-icon.png (256x256) et Resources/odindrop.ico (multi-tailles)
# a partir du glyphe (cadre arrondi + disque + fleche) — aucun asset externe.
param([string]$OutDir = "$(Split-Path -Parent $MyInvocation.MyCommand.Path)\Resources")
Add-Type -AssemblyName System.Drawing
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function New-IconBitmap([int]$Size) {
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.Clear([System.Drawing.Color]::Transparent)
    $s = [single]$Size
    $pad = $s * 0.06
    $rad = $s * 0.24
    # cadre arrondi degrade violet
    $rect = New-Object System.Drawing.RectangleF($pad, $pad, ($s - 2 * $pad), ($s - 2 * $pad))
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $rad * 2
    $path.AddArc($rect.X, $rect.Y, $d, $d, 180, 90)
    $path.AddArc($rect.Right - $d, $rect.Y, $d, $d, 270, 90)
    $path.AddArc($rect.Right - $d, $rect.Bottom - $d, $d, $d, 0, 90)
    $path.AddArc($rect.X, $rect.Bottom - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $lg = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.PointF(0, 0)), (New-Object System.Drawing.PointF($s, $s)),
        [System.Drawing.Color]::FromArgb(255, 70, 58, 110), [System.Drawing.Color]::FromArgb(255, 34, 28, 52))
    $g.FillPath($lg, $path)

    # disque central (accent)
    $m = [single]($s * 0.20)
    $m2 = [single]($s - $m)
    $lg2 = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.PointF($m, $m)), (New-Object System.Drawing.PointF($m2, $m2)),
        [System.Drawing.Color]::FromArgb(255, 214, 200, 255), [System.Drawing.Color]::FromArgb(255, 160, 140, 235))
    $g.FillEllipse($lg2, $m, $m, [single]($s - 2 * $m), [single]($s - 2 * $m))

    # fleche vers le bas (transfert)
    $penW = [single]($s * 0.075)
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 34, 28, 52), $penW)
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $cx = $s / 2.0
    $top = $s * 0.30; $mid = $s * 0.50; $bot = $s * 0.70
    $g.DrawLine($pen, [single]$cx, [single]$top, [single]$cx, [single]$bot)
    $g.DrawLines($pen, @(
        (New-Object System.Drawing.PointF([single]($cx - $s * 0.13), [single]($mid + 0.02 * $s))),
        (New-Object System.Drawing.PointF([single]$cx, [single]$bot)),
        (New-Object System.Drawing.PointF([single]($cx + $s * 0.13), [single]($mid + 0.02 * $s)))
    ))

    $g.Dispose()
    return $bmp
}

$sizes = 16, 24, 32, 48, 64, 128, 256
$bmps = @{}
foreach ($sz in $sizes) { $bmps[$sz] = New-IconBitmap $sz }
$bmps[256].Save((Join-Path $OutDir 'app-icon.png'), [System.Drawing.Imaging.ImageFormat]::Png)

# ICO : entetes + donnees PNG par taille
$ms = New-Object System.IO.MemoryStream
$w = New-Object System.IO.BinaryWriter($ms)
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
$blobs = @()
foreach ($sz in $sizes) {
    $bmp = $bmps[$sz]
    $png = New-Object System.IO.MemoryStream
    $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
    $bytes = $png.ToArray()
    $blobs += ,$bytes
    $b = if ($sz -ge 256) { 0 } else { $sz }
    $w.Write([byte]$b); $w.Write([byte]$b); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$bytes.Length); $w.Write([uint32]$offset)
    $offset += $bytes.Length
}
foreach ($b in $blobs) { $w.Write($b) }
$w.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'odindrop.ico'), $ms.ToArray())
foreach ($b in $bmps.Values) { $b.Dispose() }
Write-Output ("icones generees dans {0}" -f $OutDir)
