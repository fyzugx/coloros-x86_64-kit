<#
  build-iso.ps1 - ColorOS x86_64 Kit (unofficial): build the installer ISO from your own OTA zip (and optionally write
  it to a USB stick).

  Everything runs inside a separate WSL distribution named "coloros-x86-build". Your other WSL distributions are not
  touched. Start it with Start.cmd (double-click), or:
    powershell -NoProfile -ExecutionPolicy Bypass -File windows\build-iso.ps1
        [-Ota <zip>] [-OutDir <folder>] [-Linux debian|ubuntu|arch|none] [-DistroDir <folder>] [-AcceptSdkLicense]
        [-NoUsb] [-KeepEnvironment]

  If it stops halfway (network error, window closed, PC restarted), start it again: finished steps are skipped.
  This file is ASCII only on purpose (Windows PowerShell 5.1 reads UTF-8 files without a BOM as the ANSI code page).
#>
[CmdletBinding()]
param(
    [string]$Ota,               # the OTA zip (a file dialog opens when this is empty)
    [string]$OutDir,            # where the ISO goes (default: the folder of the OTA zip)
    [ValidateSet('debian', 'ubuntu', 'arch', 'none')]
    [string]$Linux,             # the Linux distribution inside ColorOS, none = Android only (asked when this is empty)
    [string]$Distro = 'coloros-x86-build',
    [string]$DistroDir,         # where the WSL disk of the build environment goes (default: %LOCALAPPDATA%\<Distro>)
    [switch]$AcceptSdkLicense,  # accept the Android SDK License Agreement without asking
    [switch]$NoUsb,             # do not offer to write a USB stick at the end
    [switch]$KeepEnvironment    # do not offer to remove the build environment at the end
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$env:WSL_UTF8 = '1'            # wsl.exe prints UTF-8 instead of UTF-16

$Here = $PSScriptRoot
$Root = Split-Path -Parent $Here
$KitTar = Join-Path $Root 'kit.tar'
$IsoName = 'ColorOS16_x86_64_installer.iso'
$NeedDistroGB = 90              # the build peaks at about 75 GB in the WSL disk (plus Ubuntu itself)
$RootfsBase = 'https://cloud-images.ubuntu.com/wsl/releases/24.04/current/'
$RootfsFile = 'ubuntu-noble-wsl-amd64-24.04lts.rootfs.tar.gz'
$SdkTerms = 'https://developer.android.com/studio/terms'
$Curl = Join-Path $env:SystemRoot 'System32\curl.exe'

function Step($m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Note($m) { Write-Host "   $m" }
function Warn($m) { Write-Host "   $m" -ForegroundColor Yellow }
function Stop-Build($m) { Write-Host ''; Write-Host "STOPPED: $m" -ForegroundColor Red; exit 1 }
function Read-Answer($q) { $a = Read-Host $q; if ($null -eq $a) { return '' }; return $a.Trim() }
function Get-FreeGB($path) {
    $r = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($path))
    return [math]::Floor((New-Object IO.DriveInfo $r).AvailableFreeSpace / 1GB)
}
# runs a native command with ErrorActionPreference=Continue (in PowerShell 5.1 a redirected stderr line would
# otherwise stop the script) and returns its output lines; the exit code is in $LASTEXITCODE
function Invoke-Quiet([scriptblock]$Block) {
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { return @(& $Block 2>&1 | ForEach-Object { "$_".Trim([char]0, ' ') }) } finally { $ErrorActionPreference = $old }
}
Add-Type -Namespace Cx -Name Power -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
'@

Write-Host ''
Write-Host 'ColorOS x86_64 Kit (unofficial) - installer ISO builder. Not affiliated with OPPO or Google.' -ForegroundColor White
Write-Host 'The ISO you build contains OPPO''s and Google''s software. It is for your own use only: do not share it.'

# ------------------------------------------------------------------ checks that need nothing
if (-not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    Stop-Build 'this needs 64-bit Windows on an x86-64 (Intel or AMD) PC.'
}
if (-not (Test-Path -LiteralPath $KitTar)) { Stop-Build "kit.tar is missing (expected at $KitTar). Unpack the whole release zip and start Start.cmd from there." }
$supported = @(Get-Content -LiteralPath (Join-Path $Here 'supported.txt') | Where-Object { $_ -match '^\S+ \d+ [0-9a-f]{64}' } |
    ForEach-Object { $f = $_ -split ' ', 4; [pscustomobject]@{ File = $f[0]; Size = [int64]$f[1]; Sha = $f[2]; Text = $(if ($f.Count -gt 3) { $f[3] } else { '' }) } })
if ($supported.Count -eq 0) { Stop-Build 'windows\supported.txt is missing or empty.' }
$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
if ($ramGB -lt 12) { Warn "This PC has $ramGB GB of memory. 16 GB or more is recommended (WSL gets half of it)." }

# ------------------------------------------------------------------ 1. the OTA zip
Step '1. The OTA zip'
Note 'A full OTA of ColorOS 16 (Android 16). Tested with the kit:'
foreach ($s in $supported) { Note "  $($s.File)  $($s.Text)" }
Note 'Others can be tried, but have not been tested.'
if (-not $Ota) {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Select the OTA zip (ColorOS 16, full OTA)'
    $dlg.Filter = 'OTA zip (*.zip)|*.zip|All files (*.*)|*.*'
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { Stop-Build 'no file was selected.' }
    $Ota = $dlg.FileName
}
$Ota = [IO.Path]::GetFullPath($Ota)
if (-not (Test-Path -LiteralPath $Ota -PathType Leaf)) { Stop-Build "file not found: $Ota" }
if ($Ota.StartsWith('\\')) { Stop-Build 'the OTA zip must be on a local drive (C:, D:, ...), not on a network path. Copy it first.' }
$otaLen = (Get-Item -LiteralPath $Ota).Length
$match = @($supported | Where-Object { $_.Size -eq $otaLen })
if ($match.Count -gt 0) {
    Note "OK: $Ota (a firmware tested with the kit; its SHA-256 is checked during the build)"
} else {
    # another phone or version: what it is, from the OTA's metadata (the build checks it again)
    $meta = $null
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead($Ota)
        try {
            $e = $z.GetEntry('META-INF/com/android/metadata')
            if ($e -and $e.Length -le 65536) {
                $r = New-Object IO.StreamReader($e.Open()); try { $txt = $r.ReadToEnd() } finally { $r.Close() }
                $meta = @{}
                foreach ($l in ($txt -split "`n")) { if ($l -match '^([^=]+)=(.*)$') { $meta[$matches[1].Trim()] = $matches[2].Trim() } }
            }
        } finally { $z.Dispose() }
    } catch { $meta = $null }
    if (-not $meta -or -not $meta['version_name']) {
        Stop-Build "this file ($otaLen bytes) is not an OTA zip for a phone with A/B updates. Choose a full OTA of ColorOS 16."
    }
    $info = $meta['version_name']
    if ($info -match '^([A-Za-z0-9]+)_([0-9][0-9A-Za-z.]*)\(([A-Za-z0-9]+)\)$') { $info = "$($matches[1]), version $($matches[2]) ($($matches[3]))" }
    $android = $meta['android_version']; if (-not $android) { $android = '?' }
    $info += ", Android $android"
    if ($android -ne '16') { Stop-Build "this OTA is not supported: $info. The kit works only with full OTAs of ColorOS 16 (Android 16)." }
    if ($meta.ContainsKey('pre-build')) { Stop-Build "this is an incremental OTA ($info): it only updates a phone from an earlier version. Choose the full OTA." }
    Note "OK: $Ota ($info)"
    Warn "This firmware has not been tested with the kit (the tested ones are listed above), so the build or the first start may fail."
}

if (-not $OutDir) { $OutDir = Split-Path -Parent $Ota }
$OutDir = [IO.Path]::GetFullPath($OutDir)
if ($OutDir.StartsWith('\\')) { Stop-Build 'the output folder must be on a local drive.' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$IsoPath = Join-Path $OutDir $IsoName
if ((Get-FreeGB $OutDir) -lt 11) { Stop-Build "the ISO (about 10 GB) needs 11 GB free on the drive of $OutDir." }
if (Test-Path -LiteralPath $IsoPath) { Warn "$IsoPath exists and will be replaced." }
Note "The ISO will be written to: $IsoPath"

# ------------------------------------------------------------------ 2. the Linux distribution inside ColorOS (none = Android only)
$linuxChoices = @(
    [pscustomobject]@{ Id = 'debian'; Text = 'Debian 13 (default, about 0.8 GB)' },
    [pscustomobject]@{ Id = 'ubuntu'; Text = 'Ubuntu 24.04 LTS (about 0.7 GB)' },
    [pscustomobject]@{ Id = 'arch'; Text = 'Arch Linux (about 1.1 GB)' },
    [pscustomobject]@{ Id = 'none'; Text = 'Android only (no extra distribution and no "Linux" app; a smaller ISO and a shorter build)' }
)
Step '2. Linux distribution inside ColorOS (optional)'
Note 'The "Linux" app runs Linux desktop apps (Firefox, a terminal, anything you install with the package manager)'
Note 'in their own windows next to Android apps, and a full Linux desktop (XFCE).'
if (-not $Linux) {
    for ($i = 0; $i -lt $linuxChoices.Count; $i++) { Note ('  {0}  {1}' -f ($i + 1), $linuxChoices[$i].Text) }
    while (-not $Linux) {
        $a = Read-Answer "Choose 1-$($linuxChoices.Count) (Enter = 1)"
        if ($a -eq '') { $a = '1' }
        $n = 0
        if ([int]::TryParse($a, [ref]$n) -and $n -ge 1 -and $n -le $linuxChoices.Count) { $Linux = $linuxChoices[$n - 1].Id }
    }
}
Note ('Linux distribution: ' + ($linuxChoices | Where-Object { $_.Id -eq $Linux } | Select-Object -First 1).Text)

# ------------------------------------------------------------------ 3. WSL
Step '3. WSL (Windows Subsystem for Linux)'
if (-not (Test-Path (Join-Path $env:SystemRoot 'System32\wsl.exe'))) { Stop-Build 'this Windows has no WSL. Windows 10 version 2004 or later, or Windows 11, is needed.' }
$ver = Invoke-Quiet { & wsl.exe --version }
if ($LASTEXITCODE -ne 0) {
    $st = Invoke-Quiet { & wsl.exe --status }
    if ($LASTEXITCODE -ne 0) {
        Warn 'WSL is not installed yet. It needs administrator rights once, and then a restart of Windows.'
        $a = Read-Answer 'Install WSL now? (y/N)'
        if ($a -eq 'y') {
            $p = Start-Process -FilePath 'wsl.exe' -ArgumentList '--install', '--no-distribution' -Verb RunAs -Wait -PassThru
            Note "wsl --install finished (exit code $($p.ExitCode))."
            Stop-Build 'restart Windows, then start Start.cmd again.'
        }
        Stop-Build 'install WSL (in an administrator PowerShell: wsl --install --no-distribution), restart Windows, then start again.'
    }
    Stop-Build 'this WSL is too old. Update it (in PowerShell: wsl --update), then start again.'
}
Note ($ver | Select-Object -First 1)

$list = Invoke-Quiet { & wsl.exe --list --quiet }
$exists = @($list | Where-Object { $_ -eq $Distro }).Count -gt 0
if ($exists) {
    Note "The build environment '$Distro' exists already (from an earlier run); it is used again."
} else {
    if (-not $DistroDir) { $DistroDir = Join-Path $env:LOCALAPPDATA $Distro }
    $DistroDir = [IO.Path]::GetFullPath($DistroDir)
    $free = Get-FreeGB $DistroDir
    if ($free -lt $NeedDistroGB) {
        Stop-Build "the build needs about $NeedDistroGB GB free on the drive of $DistroDir (now $free GB). Free some space, or start with -DistroDir <folder on another drive>."
    }
    Note "Creating the build environment '$Distro' in $DistroDir ($free GB free there)"
    New-Item -ItemType Directory -Force -Path $DistroDir | Out-Null
    $tar = Join-Path $DistroDir $RootfsFile
    Note "Downloading Ubuntu 24.04 for WSL from cloud-images.ubuntu.com"
    $sums = Invoke-Quiet { & $Curl -fsSL ($RootfsBase + 'SHA256SUMS') }
    if ($LASTEXITCODE -ne 0) { Stop-Build "could not download $($RootfsBase)SHA256SUMS (no internet connection?)" }
    $want = ($sums | Where-Object { $_ -match (' \*?' + [regex]::Escape($RootfsFile) + '$') } | Select-Object -First 1)
    if (-not $want) { Stop-Build "$RootfsFile is not listed in SHA256SUMS" }
    $want = ($want -split '\s+')[0].ToUpper()
    & $Curl -fL --retry 5 --retry-delay 5 -C - -o $tar ($RootfsBase + $RootfsFile)
    if ($LASTEXITCODE -ne 0) { Stop-Build 'the Ubuntu download failed. Start again to continue it.' }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $tar).Hash -ne $want) { Remove-Item -LiteralPath $tar -Force; Stop-Build 'the Ubuntu download is damaged (SHA-256). Start again.' }
    Note 'Importing it into WSL'
    & wsl.exe --import $Distro $DistroDir $tar --version 2
    if ($LASTEXITCODE -ne 0) { Stop-Build 'wsl --import failed (see above).' }
    Remove-Item -LiteralPath $tar -Force
}
$t = Invoke-Quiet { & wsl.exe -d $Distro -u root -- uname -r }
if ($LASTEXITCODE -ne 0) {
    $t | ForEach-Object { Note $_ }
    Stop-Build ("the build environment does not start. If the message mentions virtualization, turn on virtualization " +
        "(Intel VT-x / AMD-V, often called SVM) in the PC's firmware settings and the Windows feature 'Virtual Machine Platform'.")
}
Note "OK (WSL kernel $($t | Select-Object -Last 1))"

# paths for the helper inside WSL: WSLENV /p translates C:\... to /mnt/c/...
$env:CX_KIT_TAR = $KitTar
$env:CX_OTA = $Ota
$env:CX_OUT = $IsoPath
$env:ACCEPT_ANDROID_SDK_LICENSE = '0'
$env:CX_LINUX = $Linux
$keep = @($env:WSLENV -split ':' | Where-Object { $_ -and $_ -notmatch '^(CX_KIT_TAR|CX_OTA|CX_OUT|ACCEPT_ANDROID_SDK_LICENSE|CX_LINUX)(/|$)' })
$env:WSLENV = (@('CX_KIT_TAR/p', 'CX_OTA/p', 'CX_OUT/p', 'ACCEPT_ANDROID_SDK_LICENSE', 'CX_LINUX') + $keep) -join ':'

Step '4. The kit'
& wsl.exe -d $Distro -u root --cd $Here -- bash ./wsl-run.sh kit
if ($LASTEXITCODE -ne 0) { Stop-Build 'could not unpack kit.tar into the build environment.' }

# ------------------------------------------------------------------ 5. terms
Step '5. Terms'
Note "The build downloads two of Google's Android emulator images (dl.google.com, about 3.7 GB): the ARM translation"
Note 'layer and the Google apps (Play services, Play Store, WebView, Chrome) are taken from them.'
Note "They are distributed under the Android SDK License Agreement: $SdkTerms"
if (-not $AcceptSdkLicense) {
    $a = Read-Answer 'If you have read and accept those terms, type yes'
    if ($a -ne 'yes') { Stop-Build 'the terms were not accepted.' }
}
$env:ACCEPT_ANDROID_SDK_LICENSE = '1'

# ------------------------------------------------------------------ 6. build
Step '6. Building the ISO (30 to 60 minutes, plus about 6 GB of downloads)'
Note 'Keep this window open. The PC will not go to sleep while it runs.'
Note "Logs: \\wsl.localhost\$Distro\root\coloros\logs"
[Cx.Power]::SetThreadExecutionState([uint32]'0x80000001') | Out-Null   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
try {
    & wsl.exe -d $Distro -u root --cd $Here -- bash ./wsl-run.sh build
    $rc = $LASTEXITCODE
} finally {
    [Cx.Power]::SetThreadExecutionState([uint32]'0x80000000') | Out-Null
}
if ($rc -ne 0) {
    Stop-Build ("the build stopped (exit code $rc). The reason is above; the full logs are in \\wsl.localhost\$Distro\root\coloros\logs. " +
        'Start Start.cmd again to continue from where it stopped.')
}
if (-not (Test-Path -LiteralPath $IsoPath)) { Stop-Build "the build finished, but $IsoPath is not there." }
Write-Host ''
Write-Host "ISO ready: $IsoPath ($([math]::Round((Get-Item -LiteralPath $IsoPath).Length / 1GB, 1)) GB)" -ForegroundColor Green

# ------------------------------------------------------------------ 7. USB stick
if (-not $NoUsb) {
    Step '7. USB stick'
    $a = Read-Answer 'Write the ISO to a USB stick now (16 GB or larger; everything on it is erased)? (y/N)'
    if ($a -eq 'y') { & (Join-Path $Here 'write-usb.ps1') -Iso $IsoPath }
    else { Note 'You can do it later with Write-USB.cmd (or Rufus in "DD image" mode).' }
}

# ------------------------------------------------------------------ 8. the build environment
if (-not $KeepEnvironment) {
    Step '8. The build environment'
    $gb = '?'
    try {
        $key = Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' | Where-Object { (Get-ItemProperty $_.PSPath).DistributionName -eq $Distro } | Select-Object -First 1
        $vhd = Join-Path (Get-ItemProperty $key.PSPath).BasePath 'ext4.vhdx'
        $gb = [math]::Round((Get-Item -LiteralPath $vhd).Length / 1GB)
    } catch { }
    Note "'$Distro' takes about $gb GB (it keeps the 6 GB of downloads for the next build)."
    $a = Read-Answer "Remove it now? The next build downloads everything again. (y/N)"
    if ($a -eq 'y') {
        & wsl.exe --unregister $Distro
        Note 'Removed.'
    } else {
        Note "Kept. To remove it later: wsl --unregister $Distro"
    }
}
Write-Host ''
Write-Host 'Next: boot the target PC from the USB stick (Secure Boot off). See README for the steps.' -ForegroundColor Green
exit 0
