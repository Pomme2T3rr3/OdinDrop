# Odin ROM Manager - interface graphique pour choisir et envoyer des ROMs
# depuis le PC vers l'Odin 2 Portal (Wi-Fi ou USB).
#
#   .\odin-rom-manager.ps1                 (ou double-clic sur OdinRomManager.cmd)
#   .\odin-rom-manager.ps1 -ListOnly       (console : liste les ROMs detectees, sans interface)
#
# Principe : pour chaque jeu coche, on fabrique UNE archive tar, on la pousse en un
# seul flux adb, on l'extrait sur la console, on verifie le nombre de fichiers.
# Les milliers de petits fichiers (romfs/exefs) ne sont jamais envoyes un par un.

param(
    [string]$Dest = '/storage/EFDF-69C9/Roms',
    [string[]]$Roots = @(),
    [string]$Device,
    [string]$StartPage = 'library',
    [switch]$ListOnly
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
    if (-not (Test-Path -LiteralPath $adb)) { $script:adbMissing = $true }
}
$pushScript = Join-Path $PSScriptRoot 'odin-push-rom.ps1'
$configFile = Join-Path $PSScriptRoot 'rom-roots.txt'
$cacheFile = Join-Path $PSScriptRoot 'rom-cache.json'
$script:adbExit = 0

if ($Roots.Count -eq 0) {
    if (Test-Path -LiteralPath $configFile) {
        $Roots = @(Get-Content -LiteralPath $configFile | Where-Object { $_.Trim() -ne '' -and -not $_.StartsWith('#') })
    }
    if ($Roots.Count -eq 0) {
        $Roots = @('E:\Extracted ROMs', 'E:\ROM Yuzu', 'E:\ROM MAJ')
    }
}
$script:Roots = @($Roots)

# ---------------------------------------------------------------- adb / device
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

function Resolve-Device {
    param([string]$Forced)
    if ($Forced) { return $Forced }
    $found = @()
    foreach ($line in (Invoke-Adb @('devices'))) {
        if ($line -match '^(\S+)\s+device') { $found += $Matches[1] }
    }
    if ($found.Count -gt 0) {
        $usb = @($found | Where-Object { $_ -notmatch ':' })
        if ($usb.Count -gt 0) { return $usb[0] }
        return $found[0]
    }
    foreach ($ip in @('192.168.0.188:5555', '192.168.1.144:5555')) {
        Invoke-Adb @('connect', $ip) | Out-Null
        Start-Sleep -Milliseconds 500
        foreach ($line in (Invoke-Adb @('devices'))) {
            if ($line -match ('^' + [regex]::Escape($ip) + '\s+device')) { return $ip }
        }
    }
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'odin-adb-wifi.ps1') -Quiet 2>$null | Out-Null
    foreach ($line in (Invoke-Adb @('devices'))) {
        if ($line -match '^(\S+)\s+device') { return $Matches[1] }
    }
    return $null
}

function Get-LinkLabel {
    param([string]$Dev)
    if (-not $Dev) { return 'aucune console' }
    if ($Dev -match ':') { return "Wi-Fi ($Dev)" }
    return "USB ($Dev)"
}

# ---------------------------------------------------------------- cache de scan
function Load-Cache {
    $h = @{}
    if (Test-Path -LiteralPath $cacheFile) {
        try {
            $obj = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json
            foreach ($prop in $obj.PSObject.Properties) { $h[$prop.Name] = $prop.Value }
        }
        catch { }
    }
    return $h
}

function Save-Cache {
    param($Table)
    try { $Table | ConvertTo-Json -Depth 3 -Compress | Set-Content -LiteralPath $cacheFile -Encoding UTF8 } catch { }
}

$script:cache = Load-Cache

# ---------------------------------------------------------------- scan
function Measure-Dir {
    param([string]$Dir)
    $count = 0
    [int64]$bytes = 0
    try {
        foreach ($f in [System.IO.Directory]::EnumerateFiles($Dir, '*', [System.IO.SearchOption]::AllDirectories)) {
            try {
                $count++
                $bytes += (New-Object System.IO.FileInfo $f).Length
            }
            catch { }
        }
    }
    catch { }
    [pscustomobject]@{ Count = $count; Bytes = $bytes }
}

function Test-GameDir {
    param([string]$Dir)
    return (Test-Path -LiteralPath (Join-Path $Dir 'romfs')) -or
           (Test-Path -LiteralPath (Join-Path $Dir 'exefs')) -or
           (Test-Path -LiteralPath (Join-Path $Dir 'control'))
}

# Extensions de ROM reconnues (fichiers uniquement). Les dossiers "jeu" (romfs/exefs) n'ont pas d'extension.
$script:RomExt = '^\.(nsp|xci|iso|wbfs|rvz|gcm|gcz|wad|cso|chd|nds|n64|z64|v64|gba|gbc|gb|nes|sfc|smc|psp|pbp|nup|zip|7z|rar)$'

function Get-RomKind {
    param([string]$Path, [bool]$IsDir)
    if ($IsDir) { return 'romfs' }
    $ext = [System.IO.Path]::GetExtension($Path).TrimStart('.')
    if (-not $ext) { return 'rom' }
    return $ext.ToLowerInvariant()
}

function New-Candidate {
    param([string]$Path, [bool]$IsDir)
    $kind = Get-RomKind -Path $Path -IsDir $IsDir
    if (-not $IsDir) {
        $fi = Get-Item -LiteralPath $Path
        return [pscustomobject]@{ Path = $Path ; Name = $fi.Name ; IsDir = $false ; Count = 1 ; Bytes = $fi.Length ; Kind = $kind }
    }
    $stamp = (Get-Item -LiteralPath $Path).LastWriteTimeUtc.Ticks
    $cached = $script:cache[$Path]
    if ($cached -and $cached.Stamp -eq $stamp) {
        return [pscustomobject]@{ Path = $Path ; Name = (Split-Path -Leaf $Path) ; IsDir = $true ; Count = [int]$cached.Count ; Bytes = [int64]$cached.Bytes ; Kind = $kind }
    }
    $stats = Measure-Dir -Dir $Path
    $script:cache[$Path] = [pscustomobject]@{ Stamp = $stamp ; Count = $stats.Count ; Bytes = $stats.Bytes }
    return [pscustomobject]@{ Path = $Path ; Name = (Split-Path -Leaf $Path) ; IsDir = $true ; Count = $stats.Count ; Bytes = $stats.Bytes ; Kind = $kind }
}

# Parcours recursif : un dossier = soit une ROM (fichier a extension reconnue), soit un jeu
# decompresse (dossier avec romfs/exefs/control). Les autres dossiers (roms, wii, psp, N64,
# emulateurs...) sont explores, mais n'apparaissent jamais dans la liste.
function Get-RomItems {
    param([string[]]$SearchRoots, [scriptblock]$Status)
    $items = New-Object System.Collections.ArrayList
    $seen = @{}
    $extRx = $script:RomExt
    foreach ($r in $SearchRoots) {
        if (-not (Test-Path -LiteralPath $r -PathType Container)) { continue }
        if ($Status) { & $Status "Analyse de $r ..." }
        $visited = @{}
        # pile de dossiers a visiter : la racine n'est jamais elle-meme une ROM, on descend dedans
        $stack = New-Object System.Collections.Stack
        $stack.Push($r)
        while ($stack.Count -gt 0) {
            $dirPath = [string]$stack.Pop()
            if (-not $dirPath -or $dirPath.Length -gt 240) { continue }
            if ($visited.ContainsKey($dirPath)) { continue }
            $visited[$dirPath] = $true
            # 1) les sous-dossiers : dossier-jeu = un element, sinon on descend
            foreach ($sd in @(Get-ChildItem -LiteralPath $dirPath -Directory -ErrorAction SilentlyContinue)) {
                if ($seen.ContainsKey($sd.FullName)) { continue }
                if (Test-GameDir $sd.FullName) {
                    $seen[$sd.FullName] = $true
                    if ($Status) { & $Status ("Mesure de " + $sd.Name + " ...") }
                    $items.Add((New-Candidate -Path $sd.FullName -IsDir $true)) | Out-Null
                }
                else {
                    if (-not $visited.ContainsKey($sd.FullName)) { $stack.Push($sd.FullName) }
                }
            }
            # 2) les ROMs fichiers de ce dossier (.z01/.z02... ne matchent pas : seule l'extension finale compte)
            foreach ($f in @(Get-ChildItem -LiteralPath $dirPath -File -ErrorAction SilentlyContinue)) {
                if ($f.Extension -notmatch $extRx) { continue }
                if ($seen.ContainsKey($f.FullName)) { continue }
                $seen[$f.FullName] = $true
                $items.Add((New-Candidate -Path $f.FullName -IsDir $false)) | Out-Null
            }
        }
    }
    return $items
}

# ---------------------------------------------------------------- mode console
$dev = Resolve-Device -Forced $Device
if ($ListOnly) {
    Write-Output ("Console : {0}" -f (Get-LinkLabel $dev))
    $items = Get-RomItems -SearchRoots $Roots -Status { param($m) }
    $i = 0
    foreach ($it in $items) {
        $i++
        Write-Output ("{0,2}. {1,-58} {2,8:N1} Go {3,8} fichiers  {4}" -f $i, $it.Name, ($it.Bytes / 1GB), $it.Count, $(if ($it.Kind) { $it.Kind } else { if ($it.IsDir) { 'romfs' } else { 'rom' } }))
    }
    Save-Cache $script:cache
    exit 0
}

# ---------------------------------------------------------------- interface (WPF)
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
try { [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('fr-FR') } catch { }
[System.Windows.Forms.Application]::EnableVisualStyles() | Out-Null

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class OdinNative {
    [StructLayout(LayoutKind.Sequential)] public struct MARGINS { public int Left, Top, Right, Bottom; }
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref MARGINS m);

    static void Attr(IntPtr h, int attr, int value) {
        try { int v = value; DwmSetWindowAttribute(h, attr, ref v, 4); } catch { }
    }
    public static void DarkMode(IntPtr h) { Attr(h, 20, 1); Attr(h, 19, 1); }
    public static void Rounded(IntPtr h) { Attr(h, 33, 2); }
    public static void Backdrop(IntPtr h, int type) {
        // 1 = aucun, 2 = Mica, 3 = acrylique (fenetre transitoire)
        var m = new MARGINS { Left = -1, Top = -1, Right = -1, Bottom = -1 };
        try { DwmExtendFrameIntoClientArea(h, ref m); } catch { }
        Attr(h, 38, type);
    }
}
"@ -ErrorAction SilentlyContinue



$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Odin ROM Manager" Height="800" Width="1200" MinHeight="640" MinWidth="1000"
        WindowStartupLocation="CenterScreen" Background="Transparent"
        WindowStyle="None" ResizeMode="CanResize"
        FontFamily="Segoe UI" Foreground="#F1EEF7" UseLayoutRounding="True"
        SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="0" CornerRadius="0" GlassFrameThickness="-1" ResizeBorderThickness="6" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>
  <Window.Resources>
    <SolidColorBrush x:Key="Bg" Color="#2B2734"/>
    <SolidColorBrush x:Key="Sidebar" Color="#E3211D2A"/>
    <SolidColorBrush x:Key="Panel" Color="#CC262230"/>
    <SolidColorBrush x:Key="CardBg" Color="#D9312C3C"/>
    <SolidColorBrush x:Key="CardHover" Color="#E63A3447"/>
    <SolidColorBrush x:Key="CardBorder" Color="#4A435A"/>
    <SolidColorBrush x:Key="Accent" Color="#BBA8EA"/>
    <SolidColorBrush x:Key="AccentSoft" Color="#8F7FC4"/>
    <SolidColorBrush x:Key="TextPrimary" Color="#F1EEF7"/>
    <SolidColorBrush x:Key="TextSecondary" Color="#A9A1BC"/>
    <SolidColorBrush x:Key="TextMuted" Color="#7C7590"/>
    <SolidColorBrush x:Key="ChipBg" Color="#38324A"/>
    <SolidColorBrush x:Key="IconBg" Color="#39334A"/>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource CardBg}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource CardBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="14"/>
      <Setter Property="Padding" Value="15"/>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="{DynamicResource CardHover}"/>
          <Setter Property="BorderBrush" Value="#4C4560"/>
        </Trigger>
      </Style.Triggers>
    </Style>

    <Style x:Key="CardCheck" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Width="22" Height="22">
              <Border x:Name="box" CornerRadius="7" BorderThickness="1.6" BorderBrush="#5B5372" Background="#2A2634"/>
              <TextBlock x:Name="mark" Text="&#x2713;" Foreground="#241F2E" FontSize="13" FontWeight="Bold"
                         HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter TargetName="box" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                <Setter TargetName="mark" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="SideBtn" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Padding" Value="10,8"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#332E3F"/>
                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="AccentBtn" TargetType="Button">
      <Setter Property="Background" Value="{DynamicResource Accent}"/>
      <Setter Property="Foreground" Value="#241F2E"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="10" Padding="20,12">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#CDBDF2"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Background" Value="#463F5A"/>
                <Setter Property="Foreground" Value="#8C85A0"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Input" TargetType="TextBox">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="CaretBrush" Value="{DynamicResource Accent}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource AccentSoft}"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>

    <Style x:Key="ThinProgress" TargetType="ProgressBar">
      <Setter Property="Height" Value="5"/>
      <Setter Property="Background" Value="#3A3448"/>
      <Setter Property="Foreground" Value="{DynamicResource Accent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border Background="{TemplateBinding Background}" CornerRadius="2.5"/>
              <Border x:Name="PART_Track" Background="Transparent"/>
              <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" CornerRadius="2.5" HorizontalAlignment="Left"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="ScrollThin" TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="Background" Value="Transparent"/>
    </Style>
    <Style x:Key="CaptionBtn" TargetType="Button">
      <Setter Property="Width" Value="46"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#C9C2DA"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="10"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="7" Margin="2,6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#3A3348"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CaptionBtnClose" TargetType="Button" BasedOn="{StaticResource CaptionBtn}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="7" Margin="2,6">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#C42B1C"/>
                <Setter Property="Foreground" Value="White"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="NavBtn" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Margin" Value="0,2"/>
      <Setter Property="Padding" Value="10,9"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="9" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#33FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="9.5"/>
      <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
      <Setter Property="Margin" Value="2,0,0,7"/>
    </Style>

    <Style x:Key="OptPill" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="bd" Background="#66000000" BorderBrush="#2EFFFFFF" BorderThickness="1"
                    CornerRadius="9" Padding="13,8">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#3A3348"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                <Setter Property="Foreground" Value="#241F2E"/>
                <Setter Property="FontWeight" Value="SemiBold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="DarkSlider" TargetType="Slider">
      <Setter Property="Height" Value="20"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid VerticalAlignment="Center" Background="Transparent">
              <Border Height="5" CornerRadius="2.5" Background="#3A3448"/>
              <Track x:Name="PART_Track" VerticalAlignment="Center">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="Slider.DecreaseLarge" Opacity="0" Focusable="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="Slider.IncreaseLarge" Opacity="0" Focusable="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="16" Height="16">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Ellipse Fill="{DynamicResource Accent}" Stroke="#221F2A" StrokeThickness="2"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

  </Window.Resources>

  <Grid>
    <Grid.RowDefinitions>
      <RowDefinition Height="46"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <!-- barre de titre : fondue dans la fenetre, deplacable, boutons style Windows -->
    <Grid x:Name="TitleBar" Grid.Row="0" Background="Transparent">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Orientation="Horizontal" Margin="16,0,0,0" VerticalAlignment="Center">
        <Border Width="20" Height="20" CornerRadius="6" Background="{DynamicResource Accent}">
          <TextBlock Text="&#xE7F8;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="#241F2E"
                     HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <TextBlock Text="Odin ROM Manager" FontSize="12" Foreground="#C9C2DA" Margin="10,0,0,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="TitleHint" Text="· prêt" FontSize="11" Foreground="{DynamicResource TextMuted}"
                   Margin="8,0,0,0" VerticalAlignment="Center"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Orientation="Horizontal">
        <Button x:Name="MinBtn" Style="{StaticResource CaptionBtn}" Content="&#xE921;" ToolTip="Réduire"/>
        <Button x:Name="MaxBtn" Style="{StaticResource CaptionBtn}" Content="&#xE922;" ToolTip="Agrandir"/>
        <Button x:Name="CloseBtn" Style="{StaticResource CaptionBtnClose}" Content="&#xE8BB;" ToolTip="Fermer"/>
      </StackPanel>
    </Grid>

    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="248"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

    <Border x:Name="SidebarBorder" Grid.Column="0" Background="{DynamicResource Sidebar}">
      <Grid Margin="14,18,14,14">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0">
          <StackPanel Orientation="Horizontal" Margin="4,0,0,20">
            <Border Width="36" Height="36" CornerRadius="10" Background="{DynamicResource Accent}">
              <TextBlock Text="&#xE7F8;" FontFamily="Segoe MDL2 Assets" FontSize="17" Foreground="#241F2E"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <StackPanel Margin="11,0,0,0" VerticalAlignment="Center">
              <TextBlock Text="Odin ROM Manager" FontSize="13.5" FontWeight="SemiBold"/>
              <TextBlock Text="PC vers Odin 2 Portal" FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,2,0,0"/>
            </StackPanel>
          </StackPanel>

          <Button x:Name="NavLibrary" Style="{StaticResource NavBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE8B7;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Bibliothèque" FontSize="12.5" VerticalAlignment="Center"/>
            </StackPanel>
          </Button>
          <Button x:Name="NavSettings" Style="{StaticResource NavBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE713;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Paramètres" FontSize="12.5" VerticalAlignment="Center"/>
            </StackPanel>
          </Button>
          <Border Height="1" Background="#1FFFFFFF" Margin="6,12,6,14"/>
        </StackPanel>

        <TextBlock Grid.Row="1" Text="CONNEXION" FontSize="9.5" Foreground="{DynamicResource TextMuted}" Margin="8,0,0,8"/>
        <Border x:Name="DeviceCard" Grid.Row="2" Background="{DynamicResource Panel}" CornerRadius="11" Padding="13,11" Margin="0,0,0,22">
          <StackPanel>
            <StackPanel Orientation="Horizontal">
              <Ellipse x:Name="DeviceDot" Width="8" Height="8" Fill="#7BD88F" VerticalAlignment="Center" Margin="0,0,9,0"/>
              <TextBlock x:Name="DeviceTitle" Text="Recherche..." FontSize="12.5" FontWeight="SemiBold"/>
            </StackPanel>
            <TextBlock x:Name="DeviceSub" Text="-" FontSize="10.5" Foreground="{DynamicResource TextMuted}"
                       Margin="17,4,0,0" TextWrapping="Wrap"/>
            <Button x:Name="ReconnectBtn" Style="{StaticResource SideBtn}" Padding="0,8,0,0" Margin="0,2,0,0"
                    Foreground="{DynamicResource Accent}" Content="Reconnecter" FontSize="11" HorizontalAlignment="Left"/>
          </StackPanel>
        </Border>

        <TextBlock Grid.Row="3" Text="DOSSIERS SURVEILLES" FontSize="9.5" Foreground="{DynamicResource TextMuted}" Margin="8,0,0,6"/>
        <StackPanel Grid.Row="4" x:Name="RootsPanel"/>

        <StackPanel Grid.Row="6" Margin="0,0,0,10">
          <TextBlock Text="ACTIONS" FontSize="9.5" Foreground="{DynamicResource TextMuted}" Margin="8,0,0,6"/>
          <Button x:Name="RefreshBtn" Style="{StaticResource SideBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" FontSize="13" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Actualiser" FontSize="12.5"/>
            </StackPanel>
          </Button>
          <Button x:Name="CheckAllBtn" Style="{StaticResource SideBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="13" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Tout cocher" FontSize="12.5"/>
            </StackPanel>
          </Button>
          <Button x:Name="ClearBtn" Style="{StaticResource SideBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="13" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Tout décocher" FontSize="12.5"/>
            </StackPanel>
          </Button>
          <Button x:Name="AddRootBtn" Style="{StaticResource SideBtn}">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="&#xE710;" FontFamily="Segoe MDL2 Assets" FontSize="13" Margin="2,0,11,0" VerticalAlignment="Center"/>
              <TextBlock Text="Ajouter un dossier" FontSize="12.5"/>
            </StackPanel>
          </Button>
        </StackPanel>

        <TextBlock Grid.Row="7" Text="HTTP 60 Mo/s  ·  archive unique" FontSize="9.5"
                   Foreground="{DynamicResource TextMuted}" Margin="8,0,0,0"/>
      </Grid>
    </Border>

    <Grid x:Name="LibraryPage" Grid.Column="1" Margin="24,16,24,16">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <StackPanel Grid.Row="0" Margin="0,0,0,16">
        <TextBlock Text="Bibliothèque" FontSize="22" FontWeight="SemiBold"/>
        <TextBlock x:Name="SummaryText" Text="Analyse des dossiers..." FontSize="11.5"
                   Foreground="{DynamicResource TextMuted}" Margin="0,4,0,0"/>
      </StackPanel>

      <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,4,0">
        <WrapPanel x:Name="CardsPanel"/>
      </ScrollViewer>

      <StackPanel Grid.Row="2" Margin="0,14,0,0">
        <ProgressBar x:Name="Progress" Style="{StaticResource ThinProgress}" Minimum="0" Maximum="100" Value="0"/>
        <TextBlock x:Name="StatusText" Text="Pret." FontSize="11.5" Foreground="{DynamicResource TextSecondary}" Margin="0,8,0,0"/>
      </StackPanel>

      <Border Grid.Row="3" Background="{DynamicResource Panel}" CornerRadius="11" Margin="0,14,0,0" Padding="13,9">
        <Grid>
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <StackPanel Grid.Row="0" Orientation="Horizontal">
            <TextBlock Text="JOURNAL" FontSize="9.5" Foreground="{DynamicResource TextMuted}"/>
            <TextBlock x:Name="LogToggle" Text="masquer" FontSize="9.5" Foreground="{DynamicResource Accent}"
                       Margin="10,0,0,0" Cursor="Hand"/>
          </StackPanel>
          <TextBox x:Name="LogBox" Grid.Row="1" Height="70" Margin="0,6,0,0" Background="Transparent"
                   Foreground="#A9C4A2" BorderThickness="0" IsReadOnly="True" AcceptsReturn="True"
                   FontFamily="Consolas" FontSize="10.5" VerticalScrollBarVisibility="Auto"
                   HorizontalScrollBarVisibility="Disabled" TextWrapping="NoWrap"/>
        </Grid>
      </Border>

      <Grid Grid.Row="4" Margin="0,14,0,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Border Grid.Column="0" Background="{DynamicResource Panel}" CornerRadius="11" Padding="15,10" Margin="0,0,12,0">
          <StackPanel>
            <TextBlock Text="DESTINATION SUR LA CONSOLE" FontSize="9.5" Foreground="{DynamicResource TextMuted}"/>
            <TextBox x:Name="DestBox" Style="{StaticResource Input}" Margin="0,4,0,0" Text="/storage/EFDF-69C9/Roms"/>
          </StackPanel>
        </Border>
        <Button x:Name="TransferBtn" Grid.Column="1" Style="{StaticResource AccentBtn}" MinWidth="210" VerticalAlignment="Stretch">
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="&#xE898;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,10,0" VerticalAlignment="Center"/>
            <TextBlock Text="Transférer la sélection" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </StackPanel>
        </Button>
      </Grid>
    </Grid>

    <!-- ============================ PAGE PARAMETRES ============================ -->
    <Grid x:Name="SettingsPage" Grid.Column="1" Margin="24,16,24,16" Visibility="Collapsed">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>

      <StackPanel Grid.Row="0" Margin="0,0,0,16">
        <TextBlock Text="Paramètres" FontSize="22" FontWeight="SemiBold"/>
        <TextBlock Text="Apparence, protocole de transfert et mesure de vitesse."
                   FontSize="11.5" Foreground="{DynamicResource TextMuted}" Margin="0,4,0,0"/>
      </StackPanel>

      <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,6,0">
        <StackPanel>

          <TextBlock Text="APPARENCE" Style="{StaticResource Section}"/>
          <Border Background="{DynamicResource Panel}" CornerRadius="12" Padding="18,16" Margin="0,0,0,18">
            <StackPanel>
              <TextBlock Text="Fond de fenêtre" FontSize="12.5" FontWeight="SemiBold"/>
              <TextBlock Text="Le flou reprend le papier peint de Windows (Mica ou acrylique)."
                         FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,3,0,10"/>
              <StackPanel Orientation="Horizontal">
                <RadioButton x:Name="BackdropMica" GroupName="Backdrop" Style="{StaticResource OptPill}" Content="Mica" Tag="mica"/>
                <RadioButton x:Name="BackdropAcrylic" GroupName="Backdrop" Style="{StaticResource OptPill}" Content="Acrylique" Tag="acrylic"/>
                <RadioButton x:Name="BackdropSolid" GroupName="Backdrop" Style="{StaticResource OptPill}" Content="Solide" Tag="solid"/>
              </StackPanel>

              <Grid Margin="0,18,0,0">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Margin="0,0,16,0">
                  <TextBlock Text="Opacité des panneaux" FontSize="12" Foreground="{DynamicResource TextSecondary}"/>
                  <Slider x:Name="OpacitySlider" Style="{StaticResource DarkSlider}" Minimum="20" Maximum="100"
                          Value="72" Margin="0,6,0,0"/>
                </StackPanel>
                <TextBlock x:Name="OpacityValue" Grid.Column="1" Text="72 %" FontSize="13" FontWeight="SemiBold"
                           VerticalAlignment="Center" MinWidth="46" TextAlignment="Right"/>
              </Grid>

              <Border Height="1" Background="#1FFFFFFF" Margin="0,16,0,14"/>

              <TextBlock Text="Couleur d'accent" FontSize="12.5" FontWeight="SemiBold"/>
              <TextBlock Text="S'applique aux cases, boutons et étiquettes."
                         FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,3,0,10"/>
              <StackPanel x:Name="AccentRow" Orientation="Horizontal"/>
            </StackPanel>
          </Border>

          <TextBlock Text="TRANSFERT" Style="{StaticResource Section}"/>
          <Border Background="{DynamicResource Panel}" CornerRadius="12" Padding="18,16" Margin="0,0,0,18">
            <StackPanel>
              <TextBlock Text="Protocole" FontSize="12.5" FontWeight="SemiBold"/>
              <TextBlock Text="HTTP est le plus rapide vers la console. adb push sert de repli (USB ou Wi-Fi)."
                         FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,3,0,10" TextWrapping="Wrap"/>
              <StackPanel Orientation="Horizontal">
                <RadioButton x:Name="ProtoHttp" GroupName="Proto" Style="{StaticResource OptPill}" Content="HTTP (recommandé)" Tag="http"/>
                <RadioButton x:Name="ProtoAdb" GroupName="Proto" Style="{StaticResource OptPill}" Content="adb push" Tag="adb"/>
                <RadioButton x:Name="ProtoAuto" GroupName="Proto" Style="{StaticResource OptPill}" Content="Automatique" Tag="auto"/>
              </StackPanel>

              <Border Height="1" Background="#1FFFFFFF" Margin="0,16,0,14"/>

              <TextBlock Text="Destination sur la console" FontSize="12.5" FontWeight="SemiBold"/>
              <TextBlock Text="La carte microSD encaisse les gros fichiers, le stockage interne est ~4× plus rapide sur les milliers de petits fichiers."
                         FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,3,0,10" TextWrapping="Wrap"/>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" Background="#66000000" CornerRadius="9" Padding="12,8" BorderBrush="#33000000" BorderThickness="1">
                  <TextBox x:Name="SettingsDest" Style="{StaticResource Input}" Text="/storage/EFDF-69C9/Roms"/>
                </Border>
                <Button x:Name="UseSdBtn" Grid.Column="1" Style="{StaticResource SideBtn}" Content="Carte SD" Margin="8,0,0,0"/>
                <Button x:Name="UseInternalBtn" Grid.Column="2" Style="{StaticResource SideBtn}" Content="Interne" Margin="4,0,0,0"/>
              </Grid>
            </StackPanel>
          </Border>

          <TextBlock Text="VITESSE" Style="{StaticResource Section}"/>
          <Border Background="{DynamicResource Panel}" CornerRadius="12" Padding="18,16" Margin="0,0,0,18">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                  <TextBlock Text="Benchmark de transfert" FontSize="12.5" FontWeight="SemiBold"/>
                  <TextBlock Text="Mesure le débit réseau (HTTP), la création de petits fichiers sur la carte et sur l'interne, puis propose la meilleure destination."
                             FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,3,8,0" TextWrapping="Wrap"/>
                </StackPanel>
                <Button x:Name="BenchBtn" Grid.Column="1" Style="{StaticResource AccentBtn}" Padding="16,9" VerticalAlignment="Center">
                  <StackPanel Orientation="Horizontal">
                    <TextBlock Text="&#xE9D2;" FontFamily="Segoe MDL2 Assets" FontSize="13" Margin="0,0,8,0" VerticalAlignment="Center"/>
                    <TextBlock Text="Lancer" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                  </StackPanel>
                </Button>
              </Grid>
              <Border Background="#66000000" CornerRadius="9" Padding="12,10" Margin="0,12,0,0">
                <TextBox x:Name="BenchOut" Background="Transparent" Foreground="#B9D4AE" BorderThickness="0"
                         IsReadOnly="True" AcceptsReturn="True" FontFamily="Consolas" FontSize="11"
                         Height="120" VerticalScrollBarVisibility="Auto" TextWrapping="NoWrap"
                         Text="Aucun test lancé. Le benchmark prend environ une minute et écrit ~300 Mo temporaires sur la console."/>
              </Border>
              <TextBlock x:Name="BenchStatus" Text="" FontSize="10.5" Foreground="{DynamicResource Accent}" Margin="2,8,0,0"/>
            </StackPanel>
          </Border>

          <TextBlock Text="À PROPOS" Style="{StaticResource Section}"/>
          <Border Background="{DynamicResource Panel}" CornerRadius="12" Padding="18,14" Margin="0,0,0,8">
            <StackPanel>
              <TextBlock Text="Odin ROM Manager — interface PC pour envoyer des ROMs vers une console portable." FontSize="11.5"/>
              <TextBlock Text="Les réglages sont enregistrés dans scripts\odin-ui-settings.json et appliqués au prochain lancement."
                         FontSize="10.5" Foreground="{DynamicResource TextMuted}" Margin="0,4,0,0" TextWrapping="Wrap"/>
            </StackPanel>
          </Border>

        </StackPanel>
      </ScrollViewer>
    </Grid>
    </Grid>
  </Grid>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Parse($xaml)

function Ui([string]$Name) { $window.FindName($Name) }

$script:deviceDot = Ui 'DeviceDot'
$script:deviceTitle = Ui 'DeviceTitle'
$script:deviceSub = Ui 'DeviceSub'
$script:rootsPanel = Ui 'RootsPanel'
$script:cardsPanel = Ui 'CardsPanel'
$script:summaryText = Ui 'SummaryText'
$script:statusText = Ui 'StatusText'
$script:progress = Ui 'Progress'
$script:logBox = Ui 'LogBox'
$script:destBox = Ui 'DestBox'

# ---------------------------------------------------------------- reglages persists
$settingsFile = Join-Path $PSScriptRoot 'odin-ui-settings.json'
$script:settings = [ordered]@{
    accent   = '#BBA8EA'
    backdrop = 'acrylic'
    opacity  = '72'
    protocol = 'http'
    dest     = '/storage/EFDF-69C9/Roms'
}
if (Test-Path -LiteralPath $settingsFile) {
    try {
        $loaded = Get-Content -Raw -LiteralPath $settingsFile | ConvertFrom-Json
        foreach ($k in @($script:settings.Keys)) {
            $v = $loaded.$k
            if ($null -ne $v -and "$v".Trim()) { $script:settings[$k] = "$v".Trim() }
        }
    }
    catch { }
}

function Save-Settings {
    try { $script:settings | ConvertTo-Json | Set-Content -LiteralPath $settingsFile -Encoding UTF8 } catch { }
}

$script:accents = @(
    @{ Name = 'Lavande'; Hex = '#BBA8EA' },
    @{ Name = 'Rose'; Hex = '#F0A8C8' },
    @{ Name = 'Menthe'; Hex = '#9FE3C6' },
    @{ Name = 'Ciel'; Hex = '#9CC8F5' },
    @{ Name = 'Ambre'; Hex = '#F2C98A' },
    @{ Name = 'Corail'; Hex = '#F5A98F' }
)

$script:glass = $true

# Les surfaces (Sidebar, Panel, CardBg, CardHover) sont peintes par code : pas de
# DynamicResource possible sur une propriete affectee localement. On memorise les
# elements pour pouvoir changer l'opacite a chaud.
$script:surfaces = @{ Sidebar = @() ; Panel = @() ; CardBg = @() ; CardHover = @() ; CardSelected = @() }

function Set-Brush {
    param([string]$Key, [System.Windows.Media.Color]$Color)
    $b = [System.Windows.Media.SolidColorBrush]::new($Color)
    $window.Resources[$Key] = $b
    foreach ($el in @($script:surfaces[$Key])) {
        if ($el -ne $null) { try { $el.Background = $b } catch { } }
    }
}

function Register-Surface {
    param([string]$Key, $Element, [System.Windows.Media.Color]$Color)
    $b = $window.Resources[$Key]
    if ($b -eq $null) { $b = [System.Windows.Media.SolidColorBrush]::new($Color) ; $window.Resources[$Key] = $b }
    $Element.Background = $b
    $script:surfaces[$Key] = @($script:surfaces[$Key]) + $Element
}

function Set-Surfaces {
    param([bool]$Solid)
    $script:glass = -not $Solid
    if ($Solid) {
        Set-Brush 'Sidebar' ([System.Windows.Media.Color]::FromRgb(33, 29, 42))
        Set-Brush 'Panel' ([System.Windows.Media.Color]::FromRgb(38, 34, 48))
        Set-Brush 'CardBg' ([System.Windows.Media.Color]::FromRgb(49, 44, 60))
        Set-Brush 'CardHover' ([System.Windows.Media.Color]::FromRgb(58, 52, 71))
        return
    }
    $pct = 72
    try { $pct = [double]$script:settings.opacity } catch { }
    if ($pct -lt 20) { $pct = 20 }
    if ($pct -gt 100) { $pct = 100 }
    # 0 = totalement transparent (le flou DWM se voit), 100 = opaque.
    $p = $pct / 100.0
    $q = [Math]::Pow($p, 2.2)
    $aSide = [int]([Math]::Round(16 + 239 * $q))
    $aPanel = [int]([Math]::Round(10 + 245 * $q))
    $aCard = [int]([Math]::Round(14 + 241 * $q))
    $aHover = [int]([Math]::Round(28 + 227 * $q))
    Set-Brush 'Sidebar' ([System.Windows.Media.Color]::FromArgb($aSide, 33, 29, 42))
    Set-Brush 'Panel' ([System.Windows.Media.Color]::FromArgb($aPanel, 38, 34, 48))
    Set-Brush 'CardBg' ([System.Windows.Media.Color]::FromArgb($aCard, 49, 44, 60))
    Set-Brush 'CardHover' ([System.Windows.Media.Color]::FromArgb($aHover, 58, 52, 71))
    Set-Brush 'RowHover' ([System.Windows.Media.Color]::FromArgb([int](40 + 190 * $q), 51, 46, 63))
    Set-Brush 'CardSelected' ([System.Windows.Media.Color]::FromArgb([int](60 + 195 * $q), 56, 49, 72))
}

# S'execute a la fin du script une fenetre construite : enregistre les grosses surfaces.
function Init-Surfaces {
    $sb = $window.FindName('SidebarBorder')
    if ($sb -ne $null) { $sb.Background = $window.Resources['Sidebar'] }
    $dc = $window.FindName('DeviceCard')
    if ($dc -ne $null) { $dc.Background = $window.Resources['Panel'] }
}

function ConvertTo-HexColor {
    param([string]$Hex)
    if ($Hex -is [System.Windows.Media.Color]) { return $Hex }
    $s = "$Hex".Trim()
    if ($s -match '^#([0-9A-Fa-f]{6})$') {
        $n = [Convert]::ToInt32($Matches[1], 16)
        return [System.Windows.Media.Color]::FromRgb(($n -shr 16) -band 0xFF, ($n -shr 8) -band 0xFF, $n -band 0xFF)
    }
    if ($s -match '^#([0-9A-Fa-f]{8})$') {
        $n = [Convert]::ToUInt32($Matches[1], 16)
        return [System.Windows.Media.Color]::FromArgb(($n -shr 24) -band 0xFF, ($n -shr 16) -band 0xFF, ($n -shr 8) -band 0xFF, $n -band 0xFF)
    }
    return [System.Windows.Media.Color]::FromRgb(187, 168, 234)
}

function Set-Accent {
    param([string]$Hex)
    $col = ConvertTo-HexColor $Hex
    $soft = [System.Windows.Media.Color]::FromArgb(255,
        [Math]::Round($col.R * 0.78), [Math]::Round($col.G * 0.75), [Math]::Round($col.B * 0.92))
    Set-Brush 'Accent' ([System.Windows.Media.Color]::FromRgb($col.R, $col.G, $col.B))
    Set-Brush 'AccentSoft' $soft
    foreach ($it in $script:ui) {
        if ($it.Chip) {
            if ($it.Chip.Child.Text -eq 'à envoyer') { $it.Chip.Child.Foreground = $window.Resources['Accent'] }
        }
    }
}

function Apply-Backdrop {
    param([string]$Mode)
    $helper = [System.Windows.Interop.WindowInteropHelper]::new($window)
    $h = $helper.Handle
    if ($h -eq [IntPtr]::Zero) { return }
    [OdinNative]::DarkMode($h)
    [OdinNative]::Rounded($h)
    switch ($Mode) {
        'solid' {
            [OdinNative]::Backdrop($h, 1)
            $window.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(43, 39, 52))
            Set-Surfaces -Solid $true
        }
        'acrylic' {
            $window.Background = [System.Windows.Media.Brushes]::Transparent
            [OdinNative]::Backdrop($h, 3)
            Set-Surfaces -Solid $false
        }
        default {
            $window.Background = [System.Windows.Media.Brushes]::Transparent
            [OdinNative]::Backdrop($h, 2)
            Set-Surfaces -Solid $false
        }
    }
}

$script:accentButtons = @()

function New-AccentSwatch {
    param([string]$Hex, [string]$Name)
    # Bouton WPF (pas Border) : clavier, UI Automation et clic souris fonctionnent.
    $btn = New-Object System.Windows.Controls.Button
    $btn.Tag = $Hex
    $btn.ToolTip = $Name
    $btn.Width = 34; $btn.Height = 34
    $btn.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $btn.Cursor = 'Hand'
    $btn.Focusable = $false
    $tpl = New-Object System.Windows.Controls.ControlTemplate([System.Windows.Controls.Button])
    $tpl.TargetType = [System.Windows.Controls.Button]
    $parts = [System.Windows.Markup.XamlReader]::Parse(@'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                 xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                 TargetType="Button">
  <Grid Background="Transparent">
    <Border x:Name="ring" CornerRadius="17" Background="Transparent" BorderThickness="2" BorderBrush="Transparent"/>
    <Border x:Name="dot" Width="24" Height="24" CornerRadius="12" Background="{TemplateBinding Background}"/>
  </Grid>
</ControlTemplate>
'@)
    $btn.Template = $parts
    $btn.Background = [System.Windows.Media.SolidColorBrush]::new((ConvertTo-HexColor $Hex))
    $onClick = {
        param($s, $e)
        try {
            $Hex = [string]$s.Tag
            $script:settings.accent = $Hex
            Set-Accent $Hex
            Select-AccentRing $s
            Save-Settings
        }
        catch {
            try { Add-Log ('Accent : ' + $_.Exception.Message) } catch { }
        }
    }
    $btn.Tag = $Hex
    $btn.Add_Click($onClick)
    return $btn
}

function Select-AccentRing {
    param($Keep)
    foreach ($other in @($script:accentButtons)) {
        if ($null -eq $other) { continue }
        $ring = $null
        try { $ring = $other.Template.FindName('ring', $other) } catch { }
        if ($null -eq $ring) { continue }
        if ($other -eq $Keep) { $ring.BorderBrush = $window.Resources['TextPrimary'] }
        else { $ring.BorderBrush = [System.Windows.Media.Brushes]::Transparent }
    }
}

$script:ui = @()
$script:currentDevice = $dev


function Add-Log {
    param([string]$Message)
    $script:logBox.AppendText(('[{0}] {1}{2}' -f (Get-Date -Format 'HH:mm:ss'), $Message, "`r`n"))
    $script:logBox.ScrollToEnd()
}

function Set-Status {
    param([string]$Message)
    $script:statusText.Text = $Message
    $window.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::Render)
}

function New-Glyph {
    param([int]$Code, [double]$Size = 14)
    $t = New-Object System.Windows.Controls.TextBlock
    $t.FontFamily = [System.Windows.Media.FontFamily]::new('Segoe MDL2 Assets')
    $t.Text = [string][char]$Code
    $t.FontSize = $Size
    $t.VerticalAlignment = 'Center'
    return $t
}

function New-Chip {
    param([string]$Text, [bool]$Accent)
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = 7
    $b.Padding = [System.Windows.Thickness]::new(9, 3, 9, 4)
    $b.VerticalAlignment = 'Center'
    $b.HorizontalAlignment = 'Right'
    if ($Accent) {
        $b.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(58, 50, 78))
        $b.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(93, 82, 128))
        $b.BorderThickness = [System.Windows.Thickness]::new(1)
    }
    else {
        $b.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(48, 44, 60))
    }
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text
    $t.FontSize = 10
    $t.Foreground = if ($Accent) { $window.Resources['Accent'] } else { $window.Resources['TextMuted'] }
    $b.Child = $t
    return $b
}

function Set-CardSelected {
    param($Card, $Check)
    if ($Check.IsChecked) {
        $sel = $window.Resources['CardSelected']
        if ($sel -eq $null -or $sel.IsFrozen) {
            $sel = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.Color]::FromArgb(235, 56, 49, 72))
            $window.Resources['CardSelected'] = $sel
        }
        $Card.Background = $sel
        $Card.BorderBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(120, 105, 170))
    }
    else {
        $Card.Background = $window.Resources['CardBg']
        $Card.BorderBrush = $window.Resources['CardBorder']
    }
}

function New-GameCard {
    param($Item)

    $card = New-Object System.Windows.Controls.Border
    $card.Style = $window.Resources['Card']
    $card.Width = 400
    $card.Height = 96
    $card.Margin = [System.Windows.Thickness]::new(0, 0, 14, 14)
    $card.Add_MouseEnter({ param($s, $e) if (-not $s.Tag.IsChecked) { $s.Background = $window.Resources['CardHover'] } })
    $card.Add_MouseLeave({ param($s, $e) if (-not $s.Tag.IsChecked) { $s.Background = $window.Resources['CardBg'] } })

    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2); $grid.ColumnDefinitions.Add($c3)
    $r0 = New-Object System.Windows.Controls.RowDefinition; $r0.Height = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
    $grid.RowDefinitions.Add($r0); $grid.RowDefinitions.Add($r1)

    $chk = New-Object System.Windows.Controls.CheckBox
    $chk.Style = $window.Resources['CardCheck']
    $chk.Margin = [System.Windows.Thickness]::new(0, 0, 13, 0)
    $chk.IsChecked = $false
    $card.Tag = $chk
    [System.Windows.Controls.Grid]::SetColumn($chk, 0)
    [System.Windows.Controls.Grid]::SetRowSpan($chk, 2)
    $grid.Children.Add($chk) | Out-Null

    $iconBox = New-Object System.Windows.Controls.Border
    $iconBox.Width = 36; $iconBox.Height = 36
    $iconBox.CornerRadius = [System.Windows.CornerRadius]::new(10)
    $iconBox.Background = $window.Resources['IconBg']

    $iconBox.VerticalAlignment = 'Center'
    $iconBox.Margin = [System.Windows.Thickness]::new(0, 0, 13, 0)
    $glyph = New-Glyph -Code $(if ($Item.IsDir) { 0xE8B7 } else { 0xE7C3 }) -Size 16
    $glyph.Foreground = $window.Resources['Accent']
    $glyph.HorizontalAlignment = 'Center'
    $iconBox.Child = $glyph
    [System.Windows.Controls.Grid]::SetColumn($iconBox, 1)
    [System.Windows.Controls.Grid]::SetRowSpan($iconBox, 2)
    $grid.Children.Add($iconBox) | Out-Null

    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $Item.Name
    $name.FontSize = 12.5
    $name.FontWeight = [System.Windows.FontWeights]::SemiBold
    $name.Foreground = $window.Resources['TextPrimary']
    $name.TextTrimming = 'CharacterEllipsis'
    $name.VerticalAlignment = 'Center'
    $name.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
    [System.Windows.Controls.Grid]::SetColumn($name, 2)
    [System.Windows.Controls.Grid]::SetRow($name, 0)
    $grid.Children.Add($name) | Out-Null

    $meta = New-Object System.Windows.Controls.TextBlock
    $kind = if ($Item.PSObject.Properties['Kind'] -and $Item.Kind) { $Item.Kind } else { if ($Item.IsDir) { 'romfs' } else { 'rom' } }
    $meta.Text = ('{0:N2} Go  ·  {1:N0} fichiers  ·  {2}' -f ($Item.Bytes / 1GB), $Item.Count, $kind)
    $meta.FontSize = 10.5
    $meta.Foreground = $window.Resources['TextMuted']
    $meta.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    $meta.TextTrimming = 'CharacterEllipsis'
    [System.Windows.Controls.Grid]::SetColumn($meta, 2)
    [System.Windows.Controls.Grid]::SetColumnSpan($meta, 2)
    [System.Windows.Controls.Grid]::SetRow($meta, 1)
    $grid.Children.Add($meta) | Out-Null

    $chip = New-Chip -Text '...' -Accent $false
    [System.Windows.Controls.Grid]::SetColumn($chip, 3)
    [System.Windows.Controls.Grid]::SetRow($chip, 0)
    $chip.VerticalAlignment = 'Top'
    $grid.Children.Add($chip) | Out-Null

    $card.Child = $grid

    $chk.Tag = $card
    $chk.Add_Checked({ param($s, $e) Set-CardSelected -Card $s.Tag -Check $s ; Update-Summary })
    $chk.Add_Unchecked({ param($s, $e) Set-CardSelected -Card $s.Tag -Check $s ; Update-Summary })
    $card.Add_MouseLeftButtonUp({
            param($s, $e)
            $el = $e.OriginalSource
            $inCheck = $false
            while ($el) {
                if ($el -is [System.Windows.Controls.CheckBox]) { $inCheck = $true ; break }
                try { $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el) } catch { break }
            }
            if (-not $inCheck) { $s.Tag.IsChecked = -not $s.Tag.IsChecked }
        })

    $script:surfaces.CardBg = @($script:surfaces.CardBg) + $card
    $script:ui += [pscustomobject]@{ Item = $Item ; Card = $card ; Check = $chk ; Chip = $chip }
    return $card
}

function Update-Summary {
    $sel = @($script:ui | Where-Object { $_.Check.IsChecked })
    $selBytes = ($sel | ForEach-Object { $_.Item.Bytes } | Measure-Object -Sum).Sum
    if (-not $selBytes) { $selBytes = 0 }
    $totalBytes = ($script:ui | ForEach-Object { $_.Item.Bytes } | Measure-Object -Sum).Sum
    if (-not $totalBytes) { $totalBytes = 0 }
    $script:summaryText.Text = ('{0} jeux  ·  {1:N1} Go au total  —  {2} sélectionné(s) : {3:N1} Go' -f $script:ui.Count, ($totalBytes / 1GB), $sel.Count, ($selBytes / 1GB))
}

function Get-CheckedItems {
    return @($script:ui | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Item })
}

function Refresh-List {
    $script:cardsPanel.Children.Clear()
    $script:ui = @()
    $script:currentDevice = Resolve-Device -Forced $Device

    if ($script:currentDevice) {
        $isWifi = $script:currentDevice -match ':'
        $script:deviceDot.Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(123, 216, 143))
        $script:deviceTitle.Text = 'Connectee'
        $script:deviceSub.Text = $(if ($isWifi) { 'Wi-Fi  ·  ' + $script:currentDevice } else { 'USB  ·  ' + $script:currentDevice })
    }
    else {
        $script:deviceDot.Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(232, 106, 106))
        $script:deviceTitle.Text = 'Console absente'
        $script:deviceSub.Text = 'Allume la console ou verifie le Wi-Fi'
    }

    $script:rootsPanel.Children.Clear()
    foreach ($r in @($script:Roots)) {
        $row = New-Object System.Windows.Controls.Border
        $row.CornerRadius = [System.Windows.CornerRadius]::new(8)
        $row.Padding = [System.Windows.Thickness]::new(10, 6, 6, 6)
        $row.Background = [System.Windows.Media.Brushes]::Transparent
        $row.Tag = $false
        $grid = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(0, [System.Windows.GridUnitType]::Auto)
        $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1)

        $sp = New-Object System.Windows.Controls.StackPanel
        $sp.Orientation = 'Horizontal'
        $g = New-Glyph -Code 0xE8B7 -Size 12
        $g.Foreground = $window.Resources['TextMuted']
        $g.Margin = [System.Windows.Thickness]::new(2, 0, 10, 0)
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = $r
        $tb.FontSize = 10.5
        $tb.Foreground = $window.Resources['TextSecondary']
        $tb.TextTrimming = 'CharacterEllipsis'
        $tb.ToolTip = $r
        $sp.Children.Add($g) | Out-Null
        $sp.Children.Add($tb) | Out-Null
        [System.Windows.Controls.Grid]::SetColumn($sp, 0)
        $grid.Children.Add($sp) | Out-Null

        $del = New-Object System.Windows.Controls.Button
        $del.Style = $window.Resources['CaptionBtn']
        $del.Width = 24; $del.Height = 24
        $del.FontSize = 9
        $del.Content = [string][char]0xE711
        $del.ToolTip = 'Retirer ce dossier'
        $del.Tag = $r
        $del.Add_Click({
                param($s, $e)
                $script:Roots = @($script:Roots | Where-Object { $_ -ne $s.Tag })
                Set-Content -LiteralPath $configFile -Value @($script:Roots) -Encoding UTF8
                Add-Log ("Dossier retire : " + $s.Tag)
                Refresh-List
            })
        [System.Windows.Controls.Grid]::SetColumn($del, 1)
        $grid.Children.Add($del) | Out-Null

        $row.Child = $grid
        $row.Add_MouseEnter({ param($s, $e) $s.Tag = $true ; $s.Background = $window.Resources['RowHover'] })
        $row.Add_MouseLeave({ param($s, $e) $s.Tag = $false ; $s.Background = [System.Windows.Media.Brushes]::Transparent })
        $script:rootsPanel.Children.Add($row) | Out-Null
    }

    Set-Status 'Analyse des dossiers...'
    $script:items = @(Get-RomItems -SearchRoots $script:Roots -Status { param($m) Set-Status $m })
    Save-Cache $script:cache

    foreach ($it in $script:items) {
        $card = New-GameCard -Item $it
        $script:cardsPanel.Children.Add($card) | Out-Null
    }

    if ($script:currentDevice) {
        Set-Status 'Vérification de ce qui est déjà sur la console...'
        foreach ($entry in $script:ui) {
            $it = $entry.Item
            $remote = $script:destBox.Text.TrimEnd('/') + '/' + $it.Name
            $exists = (Invoke-Adb @('-s', $script:currentDevice, 'shell', "[ -e '$remote' ] && echo yes || echo no") | Out-String).Trim()
            $entry.Chip.Child.Text = $(if ($exists -eq 'yes') { 'déjà présent' } else { 'à envoyer' })
            if ($exists -eq 'yes') {
                $entry.Chip.Child.Foreground = $window.Resources['TextMuted']
            }
            else {
                $entry.Chip.Child.Foreground = $window.Resources['Accent']
            }
        }
    }

    Update-Summary
    Set-Status 'Coche les jeux à envoyer, puis clique Transférer.'
}

# ---------------------------------------------------------------- transfert
$script:transferPs = $null
$script:transferHandle = $null
$script:queue = $null
$script:transferring = $false

$transferBody = {
    param($Jobs, $Dest, $Dev, $Script, $Queue, $Method)
    function Say([string]$m) { $Queue.Enqueue($m) }
    $idx = 0
    $total = $Jobs.Count
    $ok = 0
    $fail = 0
    foreach ($job in $Jobs) {
        $idx++
        Say ("STAT|{0:N0}|{1}/{2}  {3}" -f ((($idx - 1) / [Math]::Max($total, 1)) * 100), $idx, $total, $job.Name)
        $args = @('-Path', $job.Path, '-Dest', $Dest, '-Device', $Dev)
        if ($Method -in @('http', 'adb')) { $args += @('-Method', $Method) }
        $lines = & powershell -NoProfile -ExecutionPolicy Bypass -File $Script @args 2>&1
        $code = $LASTEXITCODE
        foreach ($l in $lines) { Say ("LOG|" + $l.ToString()) }
        if ($code -eq 0) { $ok++ } else { $fail++ }
    }
    Say ("STAT|100|Termine")
    Say ("DONE|{0}|{1}" -f $ok, $fail)
}

$benchBody = {
    param($Script, $Queue, $Dev, $Dest)
    function Say([string]$m) { $Queue.Enqueue($m) }
    Say 'BENCH|=== Benchmark de transfert ==='
    & powershell -NoProfile -ExecutionPolicy Bypass -File $Script -Device $Dev -Dest $Dest 2>&1 | ForEach-Object { Say ('BENCH|' + $_.ToString()) }
    Say ('BENCH|__CODE__|' + $LASTEXITCODE)
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(250)
$timer.Add_Tick({
        if (-not $script:queue) { return }
        $line = $null
        while ($script:queue.TryDequeue([ref]$line)) {
            if (-not $line) { continue }
            $parts = $line -split '\|', 3
            switch ($parts[0]) {
                'LOG' { Add-Log $parts[1] }
                'STAT' {
                    if ($parts[1] -match '^\d+$') { $script:progress.Value = [double]$parts[1] }
                    $script:statusText.Text = $parts[2]
                }
                'DONE' {
                    $script:progress.Value = 100
                    $script:transferring = $false
                    (Ui 'TransferBtn').IsEnabled = $true
                    (Ui 'RefreshBtn').IsEnabled = $true
                    if ($parts[2] -eq '0') { Add-Log ("=== TERMINE : {0} jeu(x) transfere(s), 0 erreur ===" -f $parts[1]) }
                    else { Add-Log ("=== TERMINE : {0} OK, {1} en erreur ===" -f $parts[1], $parts[2]) }
                    $script:statusText.Text = 'Terminé.'
                    $script:queue = $null
                }
                'BENCH' {
                    if ($parts[1] -eq '__CODE__') {
                        $script:benchBusy = $false
                        (Ui 'BenchBtn').IsEnabled = $true
                        if ($parts[2] -eq '0') { (Ui 'BenchStatus').Text = 'Benchmark terminé : réglages suggérés appliqués.' ; (Ui 'BenchStatus').Foreground = $window.Resources['Accent'] }
                        else { (Ui 'BenchStatus').Text = 'Benchmark terminé avec des erreurs (voir le rapport).' }
                        $script:queue = $null
                    }
                    else {
                        (Ui 'BenchOut').AppendText($parts[1] + "`r`n")
                        (Ui 'BenchOut').ScrollToEnd()
                    }
                }
                default { Add-Log $line }
            }
        }
        if ($script:transferHandle -and $script:transferHandle.IsCompleted) {
            try { $null = $script:transferPs.EndInvoke($script:transferHandle) } catch { }
            $script:transferHandle = $null
            if ($script:transferring) {
                $script:transferring = $false
                (Ui 'TransferBtn').IsEnabled = $true
                (Ui 'RefreshBtn').IsEnabled = $true
            }
        }
    })
$timer.Start()

(Ui 'TransferBtn').Add_Click({
        if ($script:transferring) { return }
        $jobs = Get-CheckedItems
        if ($jobs.Count -eq 0) { Add-Log 'Aucun jeu coché.' ; return }
        $devNow = Resolve-Device -Forced $Device
        if (-not $devNow) { Add-Log "Console introuvable : branche l'USB ou vérifie le Wi-Fi." ; return }
        $destNow = $script:destBox.Text.Trim()
        if (-not $destNow) { Add-Log 'Destination vide.' ; return }

        $need = ($jobs | Measure-Object -Property Bytes -Sum).Sum
        Add-Log ("=== Envoi de {0} jeu(x), {1:N1} Go vers {2} ({3}) ===" -f $jobs.Count, ($need / 1GB), $destNow, (Get-LinkLabel $devNow))
        $script:progress.Value = 0
        $script:transferring = $true
        (Ui 'TransferBtn').IsEnabled = $false
        (Ui 'RefreshBtn').IsEnabled = $false

        $script:queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $rs = [runspacefactory]::CreateRunspace()
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $proto = $script:settings.protocol
        if ($proto -notin @('http', 'adb', 'auto')) { $proto = 'http' }
        $null = $ps.AddScript($transferBody.ToString()).AddArgument($jobs).AddArgument($destNow).AddArgument($devNow).AddArgument($pushScript).AddArgument($script:queue).AddArgument($proto)
        $script:transferPs = $ps
        $script:transferHandle = $ps.BeginInvoke()
    })

(Ui 'RefreshBtn').Add_Click({ try { Refresh-List } catch { Add-Log ('Erreur : ' + $_.Exception.Message) } })
(Ui 'ReconnectBtn').Add_Click({
    Invoke-Adb @('kill-server') | Out-Null
    Refresh-List
})
(Ui 'CheckAllBtn').Add_Click({
    foreach ($e in $script:ui) { $e.Check.IsChecked = $true }
})
(Ui 'ClearBtn').Add_Click({
    foreach ($e in $script:ui) { $e.Check.IsChecked = $false }
})
function Add-RootPaths {
    param([string[]]$Paths)
    $added = 0
    foreach ($p in @($Paths)) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        $clean = $p.TrimEnd('\')
        if (@($script:Roots) -notcontains $clean) {
            $script:Roots = @(@($script:Roots) + $clean)
            Add-Log ("Dossier ajoute : " + $clean)
            $added++
        }
        else {
            Add-Log ("Deja dans la liste : " + $clean)
        }
    }
    if ($added -gt 0) {
        Set-Content -LiteralPath $configFile -Value @($script:Roots) -Encoding UTF8
        Add-Log ("{0} dossier(s) surveille(s) au total" -f @($script:Roots).Count)
    }
    Refresh-List
}

(Ui 'AddRootBtn').Add_Click({
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Choisis un dossier contenant des ROMs'
        $dlg.ShowNewFolderButton = $true
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            Add-RootPaths -Paths @($dlg.SelectedPath)
        }
    })
(Ui 'LogToggle').Add_MouseLeftButtonUp({
        $box = $script:logBox
        if ($box.Visibility -eq 'Visible') {
            $box.Visibility = 'Collapsed'
            (Ui 'LogToggle').Text = 'afficher'
        }
        else {
            $box.Visibility = 'Visible'
            (Ui 'LogToggle').Text = 'masquer'
        }
    })

# ---------------------------------------------------------------- fenetre sans barre noire
$titleBar = Ui 'TitleBar'
$titleBar.Add_MouseLeftButtonDown({
        param($s, $e)
        $el = $e.OriginalSource
        $inBtn = $false
        while ($el) {
            if ($el -is [System.Windows.Controls.Button]) { $inBtn = $true; break }
            try { $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el) } catch { break }
        }
        if ($inBtn) { return }
        if ($e.ClickCount -eq 2) {
            $window.WindowState = if ($window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
        }
        else {
            if ($window.WindowState -eq 'Maximized') { return }
            try { $window.DragMove() } catch { }
        }
    })
(Ui 'MinBtn').Add_Click({ $window.WindowState = 'Minimized' })
(Ui 'MaxBtn').Add_Click({
        $window.WindowState = if ($window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
    })
(Ui 'CloseBtn').Add_Click({ $window.Close() })

# ---------------------------------------------------------------- navigation
function Show-Page {
    param([string]$Name)
    $script:page = $Name
    $lib = (Ui 'LibraryPage')
    $set = (Ui 'SettingsPage')
    $navL = (Ui 'NavLibrary')
    $navS = (Ui 'NavSettings')
    if ($Name -eq 'settings') {
        $lib.Visibility = 'Collapsed'
        $set.Visibility = 'Visible'
        $navS.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(60, 255, 255, 255))
        $navS.Foreground = $window.Resources['TextPrimary']
        $navL.Background = [System.Windows.Media.Brushes]::Transparent
        $navL.Foreground = $window.Resources['TextSecondary']
        (Ui 'TitleHint').Text = '· paramètres'
    }
    else {
        $lib.Visibility = 'Visible'
        $set.Visibility = 'Collapsed'
        $navL.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(60, 255, 255, 255))
        $navL.Foreground = $window.Resources['TextPrimary']
        $navS.Background = [System.Windows.Media.Brushes]::Transparent
        $navS.Foreground = $window.Resources['TextSecondary']
        (Ui 'TitleHint').Text = '· prêt'
    }
}
(Ui 'NavLibrary').Add_Click({ Show-Page 'library' })
(Ui 'NavSettings').Add_Click({ Show-Page 'settings' })

# ---------------------------------------------------------------- reglages appliques
foreach ($a in $script:accents) {
    $sw = New-AccentSwatch -Hex $a.Hex -Name $a.Name
    (Ui 'AccentRow').Children.Add($sw) | Out-Null
    $script:accentButtons += $sw
}
foreach ($b in $script:accentButtons) {
    if ($b.Tag -eq $script:settings.accent) { Select-AccentRing $b }
}

function Set-BackdropChoice {
    param([string]$Mode)
    $script:settings.backdrop = $Mode
    (Ui 'BackdropMica').IsChecked = ($Mode -eq 'mica')
    (Ui 'BackdropAcrylic').IsChecked = ($Mode -eq 'acrylic')
    (Ui 'BackdropSolid').IsChecked = ($Mode -eq 'solid')
    Apply-Backdrop -Mode $Mode
    Save-Settings
}
foreach ($rb in @((Ui 'BackdropMica'), (Ui 'BackdropAcrylic'), (Ui 'BackdropSolid'))) {
    $rb.Add_Click({
            param($s, $e)
            Set-BackdropChoice $s.Tag
        })
}

# opacite des panneaux
$opInit = 72
try { $opInit = [double]$script:settings.opacity } catch { }
if ($opInit -lt 20 -or $opInit -gt 100) { $opInit = 72 }
(Ui 'OpacitySlider').Value = $opInit
(Ui 'OpacityValue').Text = ('{0} %' -f [int][Math]::Round($opInit))
$opTimer = New-Object System.Windows.Threading.DispatcherTimer
$opTimer.Interval = [TimeSpan]::FromMilliseconds(120)
$opTimer.Add_Tick({
        $opTimer.Stop()
        Save-Settings
    })
$script:opReady = $false
(Ui 'OpacitySlider').Add_ValueChanged({
        param($s, $e)
        if (-not $script:opReady) { return }
        $v = [int][Math]::Round($s.Value)
        (Ui 'OpacityValue').Text = ('{0} %' -f $v)
        $script:settings.opacity = "$v"
        if ($script:settings.backdrop -ne 'solid') { Set-Surfaces -Solid $false }
        $opTimer.Stop()
        $opTimer.Start()
    })
$script:opReady = $true

function Set-ProtocolChoice {
    param([string]$Proto)
    if ($Proto -notin @('http', 'adb', 'auto')) { $Proto = 'http' }
    $script:settings.protocol = $Proto
    (Ui 'ProtoHttp').IsChecked = ($Proto -eq 'http')
    (Ui 'ProtoAdb').IsChecked = ($Proto -eq 'adb')
    (Ui 'ProtoAuto').IsChecked = ($Proto -eq 'auto')
    Save-Settings
}
foreach ($rb in @((Ui 'ProtoHttp'), (Ui 'ProtoAdb'), (Ui 'ProtoAuto'))) {
    $rb.Add_Click({
            param($s, $e)
            Set-ProtocolChoice $s.Tag
        })
}

function Sync-Dest {
    param([string]$Value)
    $script:settings.dest = $Value
    (Ui 'SettingsDest').Text = $Value
    $script:destBox.Text = $Value
    Save-Settings
}
(Ui 'SettingsDest').Add_LostFocus({ Sync-Dest (Ui 'SettingsDest').Text.Trim() })
(Ui 'SettingsDest').Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq 'Return') { Sync-Dest $s.Text.Trim() }
    })
(Ui 'UseSdBtn').Add_Click({ Sync-Dest '/storage/EFDF-69C9/Roms' })
(Ui 'UseInternalBtn').Add_Click({ Sync-Dest '/sdcard/Roms' })

# ---------------------------------------------------------------- benchmark
$script:benchBusy = $false
(Ui 'BenchBtn').Add_Click({
        if ($script:benchBusy) { return }
        $devNow = Resolve-Device -Forced $Device
        if (-not $devNow) { (Ui 'BenchStatus').Text = 'Console introuvable.' ; return }
        $script:benchBusy = $true
        (Ui 'BenchBtn').IsEnabled = $false
        (Ui 'BenchOut').Text = ''
        (Ui 'BenchStatus').Text = 'Mesure en cours...'
        $script:queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $rs = [runspacefactory]::CreateRunspace()
        $rs.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $benchScript = Join-Path $PSScriptRoot 'odin-bench.ps1'
        $null = $ps.AddScript($benchBody.ToString()).AddArgument($benchScript).AddArgument($script:queue).AddArgument($devNow).AddArgument((Ui 'SettingsDest').Text.Trim())
        $script:transferPs = $ps
        $script:transferHandle = $ps.BeginInvoke()
    })

$window.Add_SourceInitialized({
        Apply-Backdrop -Mode $script:settings.backdrop
    })

$window.Add_StateChanged({
        if ($window.WindowState -eq 'Maximized') {
            $window.BorderThickness = [System.Windows.Thickness]::new(7)
        }
        else {
            $window.BorderThickness = [System.Windows.Thickness]::new(0)
        }
    })

$window.Add_Closed({
        $timer.Stop()
        if ($script:transferPs) { try { $script:transferPs.Stop() } catch { } }
    })

# ---------------------------------------------------------------- demarrage
Init-Surfaces
Set-Accent $script:settings.accent
Set-ProtocolChoice $script:settings.protocol
$script:destBox.Text = $script:settings.dest
(Ui 'SettingsDest').Text = $script:settings.dest
Show-Page $StartPage

Add-Log ("Dossiers surveilles : " + ($Roots -join ' | '))
$window.Dispatcher.InvokeAsync({ try { Refresh-List } catch { Add-Log ('Erreur : ' + $_.Exception.Message) } }) | Out-Null
$null = $window.ShowDialog()
