<#
  gui.ps1 - ColorOS x86_64 Kit (unofficial): the window that Start.cmd opens.
    1. choose the OTA zip (or drop it on the window)   2. choose the Linux distribution for the "Linux" app (or Android only)
    3. accept the Android SDK License Agreement and click Build: build-iso.ps1 runs without questions, and its
       progress is shown here (everything it prints is also saved in logs\ next to Start.cmd)
    4. write the ISO to a USB stick: sticks show up by themselves when plugged in; write-usb.ps1 does the writing
       with administrator rights and reads the stick back to check it
  "Start.cmd /console" runs build-iso.ps1 in a console window instead.
  The texts are English; on a Japanese Windows they come from lang-ja.txt (UTF-8).
  This file is ASCII only on purpose (Windows PowerShell 5.1 reads UTF-8 files without a BOM as the ANSI code page).
#>
[CmdletBinding()]
param(
    [switch]$Child,             # set by the script itself: the copy that runs without a console window
    [ValidateSet('', 'en', 'ja')]
    [string]$Lang = '',         # default: the language of Windows
    [string]$TestOta,           # testing: start with this OTA zip selected
    [switch]$TestAutoBuild,     # testing: accept the terms and click Build at once
    [string]$TestBuild,         # testing: run this script instead of build-iso.ps1 (and never touch WSL)
    [string]$TestUsb,           # testing: run this script (not elevated) instead of write-usb.ps1
    [switch]$TestAnyBus,        # testing: also list disks that are not on USB (never the Windows disk)
    [switch]$TestAutoWrite,     # testing, only with -TestUsb: "write" to the first listed disk at once, without asking
    [string]$Screenshot,        # testing: draw the window into this PNG file after -ScreenshotAfter seconds, then quit
    [double]$ScreenshotAfter = 1
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if (-not $Child -and -not $Screenshot) {
    # start again without a console window (the window of Start.cmd closes). Not with Start-Process -WindowStyle
    # Hidden: Windows would apply "hidden" to the first window the new process shows, which is ours
    $si = New-Object Diagnostics.ProcessStartInfo('powershell.exe',
        ("-NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`" -Child" + $(if ($Lang) { " -Lang $Lang" } else { '' })))
    $si.UseShellExecute = $false; $si.CreateNoWindow = $true
    [void][Diagnostics.Process]::Start($si)
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

# ------------------------------------------------------------------ texts
$T = @{
    title          = 'ColorOS x86_64 Kit (unofficial)'
    intro          = 'Builds the ColorOS installer ISO from your own OTA zip, then writes it to a USB stick. Not affiliated with OPPO or Google. The ISO contains OPPO''s and Google''s software: it is for your own use only, do not share it.'
    g1             = '1. OTA zip'
    ota_label      = 'OTA zip:'
    browse         = 'Browse...'
    ota_hint       = 'Choose a full OTA zip of ColorOS 16 (or drop it on this window). Tested with the kit: {0}'
    ota_ok         = 'OK: {0}, a firmware tested with the kit. Its SHA-256 is checked during the build.'
    ota_untested   = 'Can be tried: {0}. This firmware has not been tested with the kit, so the build or the first start may fail. (Tested: {1})'
    ota_bad        = 'This file ({0:N0} bytes) is not an OTA zip for a phone with A/B updates. Choose a full OTA of ColorOS 16 (tested: {1}).'
    ota_android    = 'This OTA is not supported: {0}. The kit works only with full OTAs of ColorOS 16 (Android 16).'
    ota_incremental = 'This is an incremental OTA ({0}): it only updates a phone from an earlier version. Choose the full OTA of this version.'
    ota_info       = '{0}, version {1} ({2})'
    ota_info_android = ', Android {0}'
    ota_missing    = 'File not found: {0}'
    ota_net        = 'The OTA zip must be on a local drive (C:, D:, ...), not on a network path. Copy it first.'
    ota_title      = 'Select the OTA zip (ColorOS 16, full OTA)'
    out_label      = 'ISO goes to:'
    change         = 'Change...'
    out_title      = 'Choose the folder for the ISO (about 10 GB)'
    out_net        = 'The ISO folder must be on a local drive.'
    iso_exists     = 'An ISO built on {0} is already in this folder. You can write it to a USB stick (4.), or build again to replace it.'
    g2             = '2. Linux distribution inside ColorOS'
    linux_text     = 'The "Linux" app runs Linux desktop apps (Firefox, a terminal, ...) in their own windows next to Android apps, and a full Linux desktop.'
    linux_debian   = 'Debian 13 (recommended, about 0.8 GB)'
    linux_ubuntu   = 'Ubuntu 24.04 LTS (about 0.7 GB)'
    linux_arch     = 'Arch Linux (about 1.1 GB)'
    linux_none     = 'Android only (no extra distribution and no "Linux" app; a smaller ISO and a shorter build)'
    g3             = '3. Build'
    terms_text     = 'The build downloads two of Google''s Android emulator images (about 3.7 GB): the ARM translation layer and the Google apps (Play Store, Play services, WebView, Chrome) come from them. They are distributed under the Android SDK License Agreement:'
    terms_check    = 'I have read and accept the Android SDK License Agreement'
    build          = 'Build the ISO'
    build_again    = 'Continue the build'
    stop           = 'Stop'
    build_note     = 'It takes 30 to 60 minutes plus about 7 GB of downloads. Keep this window open; the PC does not go to sleep meanwhile.'
    starting       = 'Starting...'
    prep           = 'Preparing: {0}'
    step           = 'Step {0} of {1}: {2}'
    minutes        = '{0} min'
    done           = 'ISO ready ({1} GB, {2} min): {0}. Next: write it to a USB stick (4.).'
    stopped        = 'Stopped: {0}'
    stopped_hint   = 'Click "Continue the build" to go on from where it stopped. The details are below.'
    stopped_rc     = 'the build ended with exit code {0}'
    cancelled      = 'Stopped. Click "Continue the build" to go on from where it stopped.'
    stopping       = 'Stopping...'
    stop_confirm   = 'Stop the build? You can continue it later from where it stopped.'
    close_confirm  = 'The build is still running. Stop it and close the window? You can continue it later from where it stopped.'
    dl_ubuntu      = 'downloading Ubuntu for the build environment ({0}%)'
    g4             = '4. USB stick'
    usb_none       = 'Plug in a USB stick (16 GB or larger). It appears here by itself.'
    usb_item       = 'Disk {0}: {1}, {2} GB {3}'
    usb_small      = '- too small'
    usb_large      = '- larger than {0} GB, not offered'
    write          = 'Write to USB'
    usb_choose_iso = 'Write another ISO file...'
    iso_title      = 'Select the installer ISO'
    usb_noiso      = 'Build the ISO first (or choose an ISO file below).'
    usb_iso        = 'ISO to write: {0}'
    confirm_title  = 'Erase the USB stick?'
    confirm_text   = "EVERYTHING ON THIS DISK WILL BE ERASED:`n`n{0}`n`nType YES (capital letters) to write the ISO to it."
    ok             = 'OK'
    cancel         = 'Cancel'
    uac            = 'Windows asks for administrator rights to write the stick...'
    uac_no         = 'Administrator rights were not given, so nothing was written.'
    usb_erase      = 'Removing the partitions on the stick...'
    usb_writing    = 'Writing: {0:N0} of {1:N0} MB ({2:N0} MB/s)'
    usb_checking   = 'Reading the stick back to check it: {0:N0} of {1:N0} MB'
    usb_done       = 'The USB stick is ready. If Windows offers to format it, click Cancel. Boot the target PC from it with Secure Boot turned off.'
    usb_cancelled  = 'Cancelled; nothing was written.'
    usb_failed     = 'Writing failed: {0}'
    usb_busy       = 'The USB stick is being written. Wait until it is finished.'
    env            = 'Build environment "{0}": about {1} GB (it keeps the downloads for the next build).'
    env_remove     = 'Remove'
    env_confirm    = 'Remove the build environment "{0}"? The next build downloads everything again (about 7 GB).'
    details        = 'Show details'
    log_saved      = 'The details are also saved in {0}'
    wsl_none       = 'This Windows has no WSL. Windows 10 version 2004 or later, or Windows 11, is needed.'
    wsl_missing    = 'WSL (Windows Subsystem for Linux) is not installed yet. It needs administrator rights once, and then a restart of Windows. Install it now?'
    wsl_restart    = 'When the installation has finished, restart Windows, then open Start.cmd again.'
    wsl_old        = 'This WSL is too old for the build. Update it now (administrator rights)?'
    space_ask      = 'The build environment needs about {0} GB, but the drive of your user folder has only {1} GB free. Choose a folder on another drive for it.'
    space_title    = 'Choose a folder for the build environment (about {0} GB)'
    space_bad      = 'That drive has only {0} GB free.'
    fatal          = "The window could not be opened:`n`n{0}`n`n""Start.cmd /console"" runs the same in a console window."
}
$ui = if ($Lang) { $Lang } else { (Get-UICulture).TwoLetterISOLanguageName }
if ($ui -eq 'ja') {
    $f = Join-Path $PSScriptRoot 'lang-ja.txt'
    if (Test-Path -LiteralPath $f) {
        foreach ($l in Get-Content -LiteralPath $f -Encoding UTF8) {
            if ($l -match '^([a-z0-9_]+)\s*=\s*(.*)$' -and $T.ContainsKey($Matches[1])) { $T[$Matches[1]] = $Matches[2].Replace('\n', "`n") }
        }
    }
}

try {
# ------------------------------------------------------------------ helpers (C#): child process output, USB disks
Add-Type -ReferencedAssemblies System.Management -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Management;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
namespace CxGui {
    public static class Native {
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] static extern bool PathCompactPathEx(StringBuilder o, string s, uint n, int f);
        public static string Compact(string path, int chars) {   // C:\Users\...\folder\file.iso
            StringBuilder sb = new StringBuilder(chars + 1);
            return PathCompactPathEx(sb, path, (uint)(chars + 1), 0) ? sb.ToString() : path;
        }
    }
    // a child process without a window; its output lines are collected on other threads (the window takes them with a timer)
    public class Proc {
        Process p;
        volatile bool exited;
        public readonly ConcurrentQueue<string> Lines = new ConcurrentQueue<string>();
        public int ExitCode = -1;
        public bool Exited { get { return exited; } }
        public void Start(string exe, string args, string dir) {
            ProcessStartInfo si = new ProcessStartInfo(exe, args);
            si.UseShellExecute = false; si.CreateNoWindow = true; si.WorkingDirectory = dir;
            si.RedirectStandardInput = true; si.RedirectStandardOutput = true; si.RedirectStandardError = true;
            si.StandardOutputEncoding = new UTF8Encoding(false); si.StandardErrorEncoding = new UTF8Encoding(false);
            p = new Process(); p.StartInfo = si;
            p.OutputDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) Lines.Enqueue(e.Data); };
            p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e) { if (e.Data != null) Lines.Enqueue(e.Data); };
            p.Start();
            p.StandardInput.Close();
            p.BeginOutputReadLine(); p.BeginErrorReadLine();
            Thread t = new Thread(delegate() { p.WaitForExit(); ExitCode = p.ExitCode; exited = true; });
            t.IsBackground = true; t.Start();
        }
        public void KillTree() {
            if (p == null || exited) return;
            try {
                ProcessStartInfo si = new ProcessStartInfo("taskkill.exe", "/T /F /PID " + p.Id);
                si.UseShellExecute = false; si.CreateNoWindow = true;
                Process k = Process.Start(si); k.WaitForExit(15000);
            } catch (Exception) { }
        }
    }
    public class Disk {
        public int Number; public string Name = ""; public long Size; public string Id = ""; public string Volumes = "";
    }
    // looks for USB disks every 2 seconds (never the disk Windows runs from); Version changes when the list changes
    public class UsbWatch {
        readonly object gate = new object();
        List<Disk> disks = new List<Disk>();
        public volatile int Version;
        public bool AnyBus;
        public void Start() { Thread t = new Thread(Loop); t.IsBackground = true; t.Start(); }
        public Disk[] Snapshot() { lock (gate) return disks.ToArray(); }
        void Loop() {
            string last = null;
            for (;;) {
                try {
                    List<Disk> list = Scan();
                    StringBuilder key = new StringBuilder();
                    foreach (Disk d in list) key.Append(d.Number).Append('|').Append(d.Id).Append('|').Append(d.Size).Append('|').Append(d.Volumes).Append('\n');
                    if (key.ToString() != last) { lock (gate) disks = list; last = key.ToString(); Version++; }
                } catch (Exception) { }
                Thread.Sleep(2000);
            }
        }
        List<Disk> Scan() {
            ManagementScope scope = new ManagementScope(@"root\Microsoft\Windows\Storage");
            List<Disk> list = new List<Disk>();
            using (ManagementObjectSearcher s = new ManagementObjectSearcher(scope, new ObjectQuery("SELECT Number, FriendlyName, Size, BusType, IsBoot, IsSystem, UniqueId FROM MSFT_Disk")))
            foreach (ManagementObject o in s.Get()) {
                if (Convert.ToInt32(o["BusType"]) != 7 && !AnyBus) continue;   // 7 = USB
                if (Convert.ToBoolean(o["IsBoot"]) || Convert.ToBoolean(o["IsSystem"])) continue;
                Disk d = new Disk();
                d.Number = Convert.ToInt32(o["Number"]);
                d.Name = Convert.ToString(o["FriendlyName"]).Trim();
                d.Size = Convert.ToInt64(o["Size"]);
                d.Id = Convert.ToString(o["UniqueId"]);
                list.Add(d);
            }
            if (list.Count > 0) {
                using (ManagementObjectSearcher s = new ManagementObjectSearcher(scope, new ObjectQuery("SELECT DiskNumber, DriveLetter FROM MSFT_Partition")))
                foreach (ManagementObject o in s.Get()) {
                    object v = o["DriveLetter"];
                    if (v == null) continue;
                    char c = Convert.ToChar(v);
                    if (!char.IsLetter(c)) continue;
                    int n = Convert.ToInt32(o["DiskNumber"]);
                    foreach (Disk d in list) {
                        if (d.Number != n) continue;
                        string label = "";
                        try { DriveInfo di = new DriveInfo(c + ":\\"); if (di.IsReady) label = di.VolumeLabel; } catch (Exception) { }
                        string t = c + ":" + (label.Length > 0 ? " " + label : "");
                        d.Volumes = d.Volumes.Length > 0 ? d.Volumes + ", " + t : t;
                    }
                }
            }
            list.Sort(delegate(Disk a, Disk b) { return a.Number.CompareTo(b.Number); });
            return list;
        }
    }
}
'@
[void][CxGui.Native]::SetProcessDPIAware()
[Windows.Forms.Application]::EnableVisualStyles()

# ------------------------------------------------------------------ settings
$Here = $PSScriptRoot
$Root = Split-Path -Parent $Here
$BuildScript = if ($TestBuild) { [IO.Path]::GetFullPath($TestBuild) } else { Join-Path $Here 'build-iso.ps1' }
$UsbScript = if ($TestUsb) { [IO.Path]::GetFullPath($TestUsb) } else { Join-Path $Here 'write-usb.ps1' }
$Distro = 'coloros-x86-build'
$IsoName = 'ColorOS16_x86_64_installer.iso'
$SdkTerms = 'https://developer.android.com/studio/terms'
$NeedDistroGB = 90
$MaxUsbGB = 256
$Steps = 13                     # the numbered steps of assemble.sh
$LinuxIds = @('debian', 'ubuntu', 'arch', 'none')
$supported = @(Get-Content -LiteralPath (Join-Path $Here 'supported.txt') | Where-Object { $_ -match '^\S+ \d+ [0-9a-f]{64}' } |
    ForEach-Object { $f = $_ -split ' ', 4; [pscustomobject]@{ File = $f[0]; Size = [int64]$f[1]; Text = $(if ($f.Count -gt 3) { $f[3] } else { $f[0] }) } })
if ($supported.Count -eq 0) { throw 'windows\supported.txt is missing or empty.' }
# all the tested firmware: in full for the hint, by file name in the notes (2026-12-04: Find X9 Ultra and Find X9)
$TestedText = ($supported | ForEach-Object { $_.Text }) -join '; '
$TestedFiles = ($supported | ForEach-Object { $_.File -replace '\.zip$', '' }) -join ', '

$g = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $K = $g.DpiX / 96.0; $g.Dispose()
function Px([double]$v) { return [int][math]::Round($v * $K) }
$W = Px 820                     # width of the content
$WrapW = $W - (Px 30)           # width of wrapped texts inside a group
$font = New-Object Drawing.Font('Segoe UI', 9)
$bold = New-Object Drawing.Font('Segoe UI', 9, [Drawing.FontStyle]::Bold)
$big = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
$mono = New-Object Drawing.Font('Consolas', 8.5)
$green = [Drawing.Color]::FromArgb(0, 115, 0)
$red = [Drawing.Color]::FromArgb(190, 0, 0)
$amber = [Drawing.Color]::FromArgb(150, 90, 0)

# ------------------------------------------------------------------ controls
function New-Pad([int]$l, [int]$t, [int]$r, [int]$b) { return New-Object Windows.Forms.Padding((Px $l), (Px $t), (Px $r), (Px $b)) }
function New-Label([string]$text, [int]$wrap = 0) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $text; $l.AutoSize = $true; $l.Margin = New-Pad 3 4 3 4
    if ($wrap -gt 0) { $l.MaximumSize = New-Object Drawing.Size($wrap, 0) }
    return $l
}
function New-Button([string]$text) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text; $b.AutoSize = $true; $b.AutoSizeMode = 'GrowAndShrink'; $b.Padding = New-Pad 10 3 10 3
    $b.Anchor = 'Left'
    return $b
}
function New-Table([int]$cols) {
    $t = New-Object Windows.Forms.TableLayoutPanel
    $t.ColumnCount = $cols; $t.AutoSize = $true; $t.AutoSizeMode = 'GrowAndShrink'; $t.Dock = 'Fill'
    return $t
}
function Add-Col($t, [string]$type, [single]$v = 0) {
    [void]$t.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]$type, $v)))
}
function New-Group([string]$text, $inner) {
    $gb = New-Object Windows.Forms.GroupBox
    $gb.Text = $text; $gb.Font = $bold; $gb.AutoSize = $true; $gb.AutoSizeMode = 'GrowAndShrink'; $gb.Dock = 'Fill'
    $gb.Padding = New-Pad 8 6 8 6; $gb.Margin = New-Pad 0 4 0 4
    $inner.Font = $font
    $gb.Controls.Add($inner)
    return $gb
}

$form = New-Object Windows.Forms.Form
$form.Text = $T.title
$form.Font = $font
$form.AutoScaleMode = 'None'
$form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
$form.AutoSize = $true; $form.AutoSizeMode = 'GrowAndShrink'
$form.StartPosition = 'CenterScreen'
$form.Padding = New-Pad 10 8 10 8

$main = New-Table 1
Add-Col $main 'Absolute' $W
$form.Controls.Add($main)
function Add-Row($c) { $main.Controls.Add($c, 0, $main.Controls.Count) }

$lblIntro = New-Label $T.intro ($W - (Px 6))
Add-Row $lblIntro

# 1. OTA zip
$t1 = New-Table 3
Add-Col $t1 'AutoSize'; Add-Col $t1 'Percent' 100; Add-Col $t1 'AutoSize'
$lblOta = New-Label $T.ota_label; $lblOta.Anchor = 'Left'
$txtOta = New-Object Windows.Forms.TextBox; $txtOta.ReadOnly = $true; $txtOta.TabStop = $false; $txtOta.Anchor = 'Left,Right'
$btnOta = New-Button $T.browse
$t1.Controls.Add($lblOta, 0, 0); $t1.Controls.Add($txtOta, 1, 0); $t1.Controls.Add($btnOta, 2, 0)
$lblOtaState = New-Label ($T.ota_hint -f $TestedText) $WrapW
$t1.Controls.Add($lblOtaState, 0, 1); $t1.SetColumnSpan($lblOtaState, 3)
$lblOut = New-Label $T.out_label; $lblOut.Anchor = 'Left'
$txtOut = New-Object Windows.Forms.TextBox; $txtOut.ReadOnly = $true; $txtOut.TabStop = $false; $txtOut.Anchor = 'Left,Right'
$btnOut = New-Button $T.change
$t1.Controls.Add($lblOut, 0, 2); $t1.Controls.Add($txtOut, 1, 2); $t1.Controls.Add($btnOut, 2, 2)
$lblIsoState = New-Label '' $WrapW; $lblIsoState.Visible = $false
$t1.Controls.Add($lblIsoState, 0, 3); $t1.SetColumnSpan($lblIsoState, 3)
Add-Row (New-Group $T.g1 $t1)

# 2. Linux
$t2 = New-Table 2
Add-Col $t2 'AutoSize'; Add-Col $t2 'Percent' 100
$cmbLinux = New-Object Windows.Forms.ComboBox
$cmbLinux.DropDownStyle = 'DropDownList'; $cmbLinux.Width = Px 370; $cmbLinux.Anchor = 'Left'; $cmbLinux.Margin = New-Pad 3 2 8 2
foreach ($id in $LinuxIds) { [void]$cmbLinux.Items.Add($T["linux_$id"]) }
# the open list is as wide as its longest entry ("Android only (...)" is longer than the box)
$cmbLinux.DropDownWidth = [math]::Max($cmbLinux.Width, (($LinuxIds | ForEach-Object { [Windows.Forms.TextRenderer]::MeasureText($T["linux_$_"], $font).Width } | Measure-Object -Maximum).Maximum + (Px 24)))
$cmbLinux.SelectedIndex = 0
$lblLinux = New-Label $T.linux_text ($W - (Px 420)); $lblLinux.Anchor = 'Left'; $lblLinux.ForeColor = [Drawing.SystemColors]::GrayText
$t2.Controls.Add($cmbLinux, 0, 0); $t2.Controls.Add($lblLinux, 1, 0)
Add-Row (New-Group $T.g2 $t2)

# 3. build
$t3 = New-Table 1
$lnkTerms = New-Object Windows.Forms.LinkLabel   # the text, with the address of the terms at its end as the link
$lnkTerms.Text = $T.terms_text + ' ' + $SdkTerms; $lnkTerms.AutoSize = $true; $lnkTerms.MaximumSize = New-Object Drawing.Size($WrapW, 0)
$lnkTerms.LinkArea = New-Object Windows.Forms.LinkArea(($T.terms_text.Length + 1), $SdkTerms.Length)
$lnkTerms.Margin = New-Pad 3 4 3 2
$t3.Controls.Add($lnkTerms, 0, 0)
$chkTerms = New-Object Windows.Forms.CheckBox
$chkTerms.Text = $T.terms_check; $chkTerms.AutoSize = $true; $chkTerms.Margin = New-Pad 3 2 3 6
$t3.Controls.Add($chkTerms, 0, 1)
$flow = New-Object Windows.Forms.FlowLayoutPanel
$flow.AutoSize = $true; $flow.AutoSizeMode = 'GrowAndShrink'; $flow.WrapContents = $false; $flow.Margin = New-Pad 0 0 0 0
$btnBuild = New-Button $T.build; $btnBuild.Font = $big; $btnBuild.Padding = New-Pad 16 4 16 4
$btnStop = New-Button $T.stop; $btnStop.Visible = $false
$lblNote = New-Label $T.build_note ($W - (Px 260)); $lblNote.Anchor = 'Left'; $lblNote.ForeColor = [Drawing.SystemColors]::GrayText
$flow.Controls.AddRange(@($btnBuild, $btnStop, $lblNote))
$t3.Controls.Add($flow, 0, 2)
$bar = New-Object Windows.Forms.ProgressBar
$bar.Maximum = 1000; $bar.Height = Px 16; $bar.Anchor = 'Left,Right'; $bar.Margin = New-Pad 3 8 3 2; $bar.Visible = $false
$t3.Controls.Add($bar, 0, 3)
$lblStatus = New-Label '' $WrapW; $lblStatus.Visible = $false
$t3.Controls.Add($lblStatus, 0, 4)
Add-Row (New-Group $T.g3 $t3)

# 4. USB stick
$t4 = New-Table 2
Add-Col $t4 'Percent' 100; Add-Col $t4 'AutoSize'
$cmbUsb = New-Object Windows.Forms.ComboBox
$cmbUsb.DropDownStyle = 'DropDownList'; $cmbUsb.Anchor = 'Left,Right'
$btnWrite = New-Button $T.write
$t4.Controls.Add($cmbUsb, 0, 0); $t4.Controls.Add($btnWrite, 1, 0)
$lblUsb = New-Label $T.usb_none $WrapW
$t4.Controls.Add($lblUsb, 0, 1); $t4.SetColumnSpan($lblUsb, 2)
$barUsb = New-Object Windows.Forms.ProgressBar
$barUsb.Maximum = 1000; $barUsb.Height = Px 16; $barUsb.Anchor = 'Left,Right'; $barUsb.Margin = New-Pad 3 4 3 2; $barUsb.Visible = $false
$t4.Controls.Add($barUsb, 0, 2); $t4.SetColumnSpan($barUsb, 2)
$lblIso = New-Label '' $WrapW; $lblIso.ForeColor = [Drawing.SystemColors]::GrayText
$t4.Controls.Add($lblIso, 0, 3); $t4.SetColumnSpan($lblIso, 2)
$lnkIso = New-Object Windows.Forms.LinkLabel
$lnkIso.Text = $T.usb_choose_iso; $lnkIso.AutoSize = $true; $lnkIso.Margin = New-Pad 3 0 3 2
$t4.Controls.Add($lnkIso, 0, 4); $t4.SetColumnSpan($lnkIso, 2)
Add-Row (New-Group $T.g4 $t4)

# the build environment, details
$flowEnv = New-Object Windows.Forms.FlowLayoutPanel
$flowEnv.AutoSize = $true; $flowEnv.AutoSizeMode = 'GrowAndShrink'; $flowEnv.WrapContents = $false; $flowEnv.Margin = New-Pad 0 2 0 0
$lblEnv = New-Label ''; $lblEnv.ForeColor = [Drawing.SystemColors]::GrayText
$lnkEnv = New-Object Windows.Forms.LinkLabel; $lnkEnv.Text = $T.env_remove; $lnkEnv.AutoSize = $true; $lnkEnv.Margin = New-Pad 3 4 3 4
$flowEnv.Controls.AddRange(@($lblEnv, $lnkEnv))
Add-Row $flowEnv
$chkLog = New-Object Windows.Forms.CheckBox
$chkLog.Text = $T.details; $chkLog.AutoSize = $true; $chkLog.Margin = New-Pad 3 2 3 2
Add-Row $chkLog
$txtLog = New-Object Windows.Forms.TextBox
$txtLog.Multiline = $true; $txtLog.ReadOnly = $true; $txtLog.ScrollBars = 'Both'; $txtLog.WordWrap = $false
$txtLog.Font = $mono; $txtLog.Width = $W - (Px 6); $txtLog.Height = Px 220; $txtLog.Visible = $false
$txtLog.BackColor = [Drawing.SystemColors]::Window
Add-Row $txtLog

# ------------------------------------------------------------------ state
$script:ota = $null; $script:otaOk = $false; $script:outDir = $null; $script:outChosen = $false; $script:iso = $null
$script:proc = $null; $script:building = $false; $script:cancelled = $false; $script:t0 = Get-Date
$script:step = 0; $script:stepText = ''; $script:sub = ''; $script:prep = ''; $script:stopMsg = $null; $script:log = $null; $script:logPath = $null
$script:usbProc = $null; $script:usbStatus = $null; $script:usbVersion = -1; $script:usbDisks = @()

function Set-Text($label, [string]$text, [string]$kind = '') {
    $label.Text = $text
    $label.Visible = $text -ne ''
    $label.ForeColor = switch ($kind) { 'ok' { $green } 'bad' { $red } 'warn' { $amber } default { [Drawing.SystemColors]::ControlText } }
}
function Show-Message([string]$text, [string]$icon = 'Information') {
    [void][Windows.Forms.MessageBox]::Show($form, $text, $T.title, 'OK', $icon)
}
function Ask([string]$text) {
    return [Windows.Forms.MessageBox]::Show($form, $text, $T.title, 'YesNo', 'Question', 'Button2') -eq 'Yes'
}
function Get-FreeGB([string]$path) {
    $r = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($path))
    return [math]::Floor((New-Object IO.DriveInfo $r).AvailableFreeSpace / 1GB)
}
function Invoke-Hidden([string]$exe, [string]$arguments) {
    try { return (Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -Wait -PassThru).ExitCode } catch { return -1 }
}
function Get-ArgPath([string]$p) {   # a path as one command line argument (a trailing \ would escape the closing quote)
    if ($p.EndsWith('\')) { $p += '.' }
    return '"' + $p + '"'
}
function Add-Log([string]$line) {
    if ($txtLog.TextLength -gt 3000000) { $txtLog.Text = $txtLog.Text.Substring(1000000) }
    $txtLog.AppendText($line + "`r`n")
}

function Update-Ui {
    $idle = -not $script:building -and -not $script:usbProc
    $btnOta.Enabled = $idle; $btnOut.Enabled = $idle -and $script:otaOk
    $cmbLinux.Enabled = $idle; $chkTerms.Enabled = $idle
    $btnBuild.Enabled = $idle -and $script:otaOk -and $chkTerms.Checked
    $btnStop.Visible = $script:building; $lblNote.Visible = -not $script:building
    $haveIso = $script:iso -and (Test-Path -LiteralPath $script:iso)
    $disk = Get-SelectedDisk
    $btnWrite.Enabled = $idle -and $haveIso -and $disk -and (Test-DiskOk $disk)
    $cmbUsb.Enabled = $idle; $lnkIso.Enabled = $idle; $lnkEnv.Enabled = $idle
    if ($haveIso) { Set-Text $lblIso ($T.usb_iso -f [CxGui.Native]::Compact($script:iso, 110)) } else { Set-Text $lblIso $T.usb_noiso }
    $lblIso.ForeColor = [Drawing.SystemColors]::GrayText
}

# ------------------------------------------------------------------ 1. OTA zip and the ISO folder
function Show-Path($box, [string]$path) {   # the end of a long path (the file name) stays visible
    $box.Text = $path; $box.SelectionStart = $box.TextLength; $box.SelectionLength = 0; $box.ScrollToCaret()
}
function Get-OtaInfo([string]$path) {   # what an OTA zip is, from its metadata: Text (model, version, Android), Android,
                                        # Incremental; $null if it has none (not a phone OTA)
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            $e = $z.GetEntry('META-INF/com/android/metadata')
            if (-not $e -or $e.Length -gt 65536) { return $null }
            $r = New-Object IO.StreamReader($e.Open())
            try { $txt = $r.ReadToEnd() } finally { $r.Close() }
        } finally { $z.Dispose() }
        $p = @{}
        foreach ($l in ($txt -split "`n")) { if ($l -match '^([^=]+)=(.*)$') { $p[$matches[1].Trim()] = $matches[2].Trim() } }
        if (-not $p['version_name']) { return $null }
        $v = $p['version_name']   # for example CPH2841_16.0.10.500(EX01)
        if ($v -match '^([A-Za-z0-9]+)_([0-9][0-9A-Za-z.]*)\(([A-Za-z0-9]+)\)$') { $v = $T.ota_info -f $matches[1], $matches[2], $matches[3] }
        $a = $p['android_version']; if (-not $a) { $a = '?' }
        return @{ Text = $v + ($T.ota_info_android -f $a); Android = $a; Incremental = $p.ContainsKey('pre-build') }
    } catch { return $null }
}
function Select-Ota([string]$path) {
    $script:otaOk = $false; $script:ota = $null
    Show-Path $txtOta $path
    try { $path = [IO.Path]::GetFullPath($path) } catch { }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Set-Text $lblOtaState ($T.ota_missing -f $path) 'bad' }
    elseif ($path.StartsWith('\\')) { Set-Text $lblOtaState $T.ota_net 'bad' }
    else {
        $len = (Get-Item -LiteralPath $path).Length
        $m = @($supported | Where-Object { $_.Size -eq $len })
        if ($m.Count -gt 0) {   # a tested firmware (the build checks its SHA-256)
            $script:ota = $path; $script:otaOk = $true
            Set-Text $lblOtaState ($T.ota_ok -f $m[0].Text) 'ok'
        } else {   # another phone or version: what it is, from its metadata (the build checks it again)
            $info = Get-OtaInfo $path
            if (-not $info) { Set-Text $lblOtaState ($T.ota_bad -f $len, $TestedFiles) 'bad' }
            elseif ($info.Android -ne '16') { Set-Text $lblOtaState ($T.ota_android -f $info.Text) 'bad' }
            elseif ($info.Incremental) { Set-Text $lblOtaState ($T.ota_incremental -f $info.Text) 'bad' }
            else {
                $script:ota = $path; $script:otaOk = $true
                Set-Text $lblOtaState ($T.ota_untested -f $info.Text, $TestedFiles) 'warn'
            }
        }
        if ($script:otaOk -and -not $script:outChosen) { Set-OutDir (Split-Path -Parent $path) }
    }
    Update-Ui
}
function Set-OutDir([string]$dir) {
    $script:outDir = $dir; Show-Path $txtOut $dir
    $iso = Join-Path $dir $IsoName
    if (Test-Path -LiteralPath $iso) {
        $script:iso = $iso
        Set-Text $lblIsoState ($T.iso_exists -f (Get-Item -LiteralPath $iso).LastWriteTime.ToString('yyyy-MM-dd HH:mm')) 'warn'
    } else {
        Set-Text $lblIsoState ''
    }
    Update-Usb
}
$btnOta.Add_Click({
    $d = New-Object Windows.Forms.OpenFileDialog
    $d.Title = $T.ota_title
    $d.Filter = 'OTA zip (*.zip)|*.zip|All files (*.*)|*.*'
    if ($script:ota) { $d.InitialDirectory = Split-Path -Parent $script:ota }
    if ($d.ShowDialog($form) -eq 'OK') { Select-Ota $d.FileName }
})
$btnOut.Add_Click({
    $d = New-Object Windows.Forms.FolderBrowserDialog
    $d.Description = $T.out_title; $d.SelectedPath = $script:outDir
    if ($d.ShowDialog($form) -eq 'OK') {
        if ($d.SelectedPath.StartsWith('\\')) { Show-Message $T.out_net 'Warning'; return }
        $script:outChosen = $true; Set-OutDir $d.SelectedPath
    }
})
$lnkTerms.Add_LinkClicked({ Start-Process $SdkTerms })
$chkTerms.Add_CheckedChanged({ Update-Ui })

# drop the OTA zip (or an ISO) anywhere on the window
$onDragEnter = { param($s, $e) if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' } }
$onDragDrop = {
    param($s, $e)
    $files = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
    if ($files.Count -eq 0 -or $script:building -or $script:usbProc) { return }
    if ($files[0] -like '*.iso') { $script:iso = $files[0]; Update-Usb } else { Select-Ota $files[0] }
}
function Enable-Drop($c) {
    $c.AllowDrop = $true; $c.Add_DragEnter($onDragEnter); $c.Add_DragDrop($onDragDrop)
    foreach ($x in $c.Controls) { Enable-Drop $x }
}
Enable-Drop $form

# ------------------------------------------------------------------ 3. build
function Get-WslState {   # ok, none (no wsl.exe), missing (not installed), old
    if ($TestBuild) { return 'ok' }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\wsl.exe'))) { return 'none' }
    if ((Invoke-Hidden 'wsl.exe' '--version') -eq 0) { return 'ok' }
    if ((Invoke-Hidden 'wsl.exe' '--status') -ne 0) { return 'missing' }
    return 'old'
}
function Get-DistroGB {   # $null when the build environment does not exist, else the size of its disk in GB
    try {
        foreach ($k in Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Stop) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath
            if (-not $p.PSObject.Properties['DistributionName'] -or $p.DistributionName -ne $Distro) { continue }
            $base = "$($p.BasePath)" -replace '^\\\\\?\\', ''
            $vhd = Join-Path $base 'ext4.vhdx'
            if (Test-Path -LiteralPath $vhd) { return [math]::Round((Get-Item -LiteralPath $vhd).Length / 1GB) }
            return 0
        }
    } catch { }
    return $null
}
function Update-Env {
    $gb = Get-DistroGB
    if ($null -eq $gb) { $flowEnv.Visible = $false; return }
    $lblEnv.Text = $T.env -f $Distro, $gb
    $flowEnv.Visible = $true
}

function Start-Build {
    switch (Get-WslState) {
        'none' { Show-Message $T.wsl_none 'Warning'; return }
        'missing' {
            if (Ask $T.wsl_missing) {
                try { Start-Process -FilePath 'wsl.exe' -ArgumentList '--install', '--no-distribution' -Verb RunAs -Wait; Show-Message $T.wsl_restart }
                catch { Show-Message $T.uac_no 'Warning' }
            }
            return
        }
        'old' {
            if (Ask $T.wsl_old) { try { Start-Process -FilePath 'wsl.exe' -ArgumentList '--update' -Verb RunAs -Wait } catch { } }
            if ((Get-WslState) -ne 'ok') { return }
        }
    }
    $distroDir = $null
    if ($null -eq (Get-DistroGB) -and -not $TestBuild) {
        $free = Get-FreeGB $env:LOCALAPPDATA
        if ($free -lt $NeedDistroGB) {
            Show-Message ($T.space_ask -f $NeedDistroGB, $free) 'Warning'
            $d = New-Object Windows.Forms.FolderBrowserDialog
            $d.Description = $T.space_title -f $NeedDistroGB
            if ($d.ShowDialog($form) -ne 'OK') { return }
            $free = Get-FreeGB $d.SelectedPath
            if ($free -lt $NeedDistroGB) { Show-Message ($T.space_bad -f $free) 'Warning'; return }
            $distroDir = Join-Path $d.SelectedPath $Distro
        }
    }
    $a = '-NoProfile -ExecutionPolicy Bypass -File ' + (Get-ArgPath $BuildScript) + ' -Ota ' + (Get-ArgPath $script:ota) +
         ' -OutDir ' + (Get-ArgPath $script:outDir) + ' -Linux ' + $LinuxIds[$cmbLinux.SelectedIndex] +
         ' -AcceptSdkLicense -NoUsb -KeepEnvironment'
    if ($distroDir) { $a += ' -DistroDir ' + (Get-ArgPath $distroDir) }
    # everything the build prints also goes to logs\ next to Start.cmd
    $script:log = $null
    try {
        $dir = Join-Path $Root 'logs'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $script:logPath = Join-Path $dir ('build-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
        $script:log = New-Object IO.StreamWriter($script:logPath, $false, (New-Object Text.UTF8Encoding($false)))
        $script:log.AutoFlush = $true
    } catch { $script:log = $null }
    $txtLog.Clear()
    $script:step = 0; $script:stepText = ''; $script:sub = ''; $script:prep = ''; $script:stopMsg = $null; $script:cancelled = $false
    $script:t0 = Get-Date
    $script:proc = New-Object CxGui.Proc
    $script:proc.Start('powershell.exe', $a, $Here)
    $script:building = $true
    $bar.Value = 0; $bar.Visible = $true
    Set-Text $lblStatus $T.starting
    Update-Ui
}
function Stop-Build {
    if (-not $script:building) { return }
    $script:cancelled = $true
    Set-Text $lblStatus $T.stopping 'warn'
    $form.Refresh()
    $script:proc.KillTree()
    # the build itself runs inside WSL: stop the build environment too (it continues from there next time)
    if (-not $TestBuild) { [void](Invoke-Hidden 'wsl.exe' "--terminate $Distro") }
}
function Read-BuildLine([string]$l) {
    $l = $l.Replace([string][char]0xFEFF, '').TrimEnd()
    if ($l -match '^\s+% Total|^\s+Dload\s+Upload') { return }                       # curl's progress meter (header)
    if ($l -match '^\s*(\d{1,3})\s+[\d.]+[kMGT]?\s+\d{1,3}\s+[\d.]+[kMGT]?\s+\d') {  # curl's progress meter
        $script:sub = $T.dl_ubuntu -f $Matches[1]; return
    }
    if ($script:log) { try { $script:log.WriteLine($l) } catch { } }
    Add-Log $l
    if ($l -match '^\[\d\d:\d\d:\d\d\s+\d+m\] (\d+)\. (.+)$') {
        $script:step = [int]$Matches[1]; $script:stepText = $Matches[2]; $script:sub = ''
        $bar.Value = [math]::Min(1000, [int](40 + 960 * ($script:step - 1) / $Steps))
    } elseif ($l -match '^\[\d\d:\d\d:\d\d\s+\d+m\]\s{2,}(.+)$') {
        $script:sub = $Matches[1].Trim()
    } elseif ($l -match '^== (\d+)\. (.+)$') {
        $script:prep = $Matches[2]; $script:sub = ''
        $bar.Value = [math]::Min(40, 6 * [int]$Matches[1])
    } elseif ($l -match '^STOPPED: (.+)$') {
        if (-not $script:stopMsg) { $script:stopMsg = $Matches[1] }   # the first one is the most precise
    } elseif ($l -match '^\s{3}(Creating the build environment|Downloading Ubuntu|Importing it|The build environment)') {
        $script:sub = $l.Trim()
    }
}
function Show-BuildStatus {
    $min = [int][math]::Floor(((Get-Date) - $script:t0).TotalMinutes)
    if ($script:step -gt 0) { $s = $T.step -f $script:step, $Steps, $script:stepText }
    elseif ($script:prep) { $s = $T.prep -f $script:prep }
    else { $s = $T.starting }
    $s += '   (' + ($T.minutes -f $min) + ')'
    if ($script:sub) { $s += "`n" + $script:sub }
    if ($lblStatus.Text -ne $s) { Set-Text $lblStatus $s }
}
function Complete-Build {
    $rc = $script:proc.ExitCode
    $script:proc = $null; $script:building = $false
    if ($script:log) { try { $script:log.Dispose() } catch { }; $script:log = $null }
    $min = [int][math]::Floor(((Get-Date) - $script:t0).TotalMinutes)
    $iso = Join-Path $script:outDir $IsoName
    if ($rc -eq 0 -and (Test-Path -LiteralPath $iso) -and -not $script:cancelled) {
        $bar.Value = 1000
        Set-Text $lblStatus ($T.done -f [CxGui.Native]::Compact($iso, 90), [math]::Round((Get-Item -LiteralPath $iso).Length / 1GB, 1), $min) 'ok'
        $btnBuild.Text = $T.build
        Set-OutDir $script:outDir
        Set-Text $lblIsoState ''
        $script:iso = $iso
        if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
        $form.Activate()
    } elseif ($script:cancelled) {
        Set-Text $lblStatus $T.cancelled 'warn'
        $btnBuild.Text = $T.build_again
    } else {
        $m = if ($script:stopMsg) { $script:stopMsg } else { $T.stopped_rc -f $rc }
        $s = ($T.stopped -f $m) + "`n" + $T.stopped_hint
        if ($script:step -gt 0) { $s = ($T.step -f $script:step, $Steps, $script:stepText) + "`n" + $s }
        if ($script:logPath) { $s += "`n" + ($T.log_saved -f $script:logPath) }
        Set-Text $lblStatus $s 'bad'
        $btnBuild.Text = $T.build_again
        $chkLog.Checked = $true
    }
    Update-Env
    Update-Usb
}
$btnBuild.Add_Click({ Start-Build })
$btnStop.Add_Click({ if (Ask $T.stop_confirm) { Stop-Build } })

# ------------------------------------------------------------------ 4. USB stick
$watch = New-Object CxGui.UsbWatch
$watch.AnyBus = [bool]$TestAnyBus
$watch.Start()
function Get-IsoLength {
    if ($script:iso -and (Test-Path -LiteralPath $script:iso)) { return (Get-Item -LiteralPath $script:iso).Length }
    return 10500000000            # about the size of the ISO, before it is built
}
function Test-DiskOk($d) { return $d.Size -ge (Get-IsoLength) -and $d.Size / 1GB -le $MaxUsbGB }
function Get-SelectedDisk {
    $i = $cmbUsb.SelectedIndex
    if ($i -lt 0 -or $i -ge $script:usbDisks.Count) { return $null }
    return $script:usbDisks[$i]
}
function Update-Usb {
    $before = Get-SelectedDisk
    $script:usbDisks = @($watch.Snapshot())
    $cmbUsb.BeginUpdate()
    $cmbUsb.Items.Clear()
    $pick = -1
    for ($i = 0; $i -lt $script:usbDisks.Count; $i++) {
        $d = $script:usbDisks[$i]
        $gb = [math]::Round($d.Size / 1GB, 1)
        $s = $T.usb_item -f $d.Number, $d.Name, $gb, $(if ($d.Volumes) { "($($d.Volumes))" } else { '' })
        if ($d.Size -lt (Get-IsoLength)) { $s += '  ' + $T.usb_small }
        elseif ($gb -gt $MaxUsbGB) { $s += '  ' + ($T.usb_large -f $MaxUsbGB) }
        [void]$cmbUsb.Items.Add($s.Trim())
        if ($before -and $d.Id -eq $before.Id) { $pick = $i }
        elseif ($pick -lt 0 -and -not $before -and (Test-DiskOk $d)) { $pick = $i }
    }
    if ($pick -lt 0 -and $script:usbDisks.Count -gt 0) { $pick = 0 }
    $cmbUsb.SelectedIndex = $pick
    $cmbUsb.EndUpdate()
    if (-not $script:usbProc) {
        if ($script:usbDisks.Count -eq 0) { Set-Text $lblUsb $T.usb_none } elseif ($lblUsb.Text -eq $T.usb_none) { Set-Text $lblUsb '' }
    }
    Update-Ui
}
$cmbUsb.Add_SelectedIndexChanged({ Update-Ui })
$lnkIso.Add_LinkClicked({
    $d = New-Object Windows.Forms.OpenFileDialog
    $d.Title = $T.iso_title; $d.Filter = 'ISO image (*.iso)|*.iso'
    if ($d.ShowDialog($form) -eq 'OK') { $script:iso = $d.FileName; Update-Usb }
})

function Confirm-Erase([string]$what) {   # the same rule as write-usb.ps1: type YES
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = $T.confirm_title; $dlg.Font = $font; $dlg.AutoScaleMode = 'None'
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MinimizeBox = $false; $dlg.MaximizeBox = $false; $dlg.ShowInTaskbar = $false
    $dlg.AutoSize = $true; $dlg.AutoSizeMode = 'GrowAndShrink'; $dlg.StartPosition = 'CenterParent'; $dlg.Padding = New-Pad 12 10 12 10
    $tt = New-Table 1
    $l = New-Label ($T.confirm_text -f $what) (Px 440); $l.ForeColor = $red
    $tb = New-Object Windows.Forms.TextBox; $tb.Width = Px 160; $tb.Margin = New-Pad 3 6 3 8
    $fl = New-Object Windows.Forms.FlowLayoutPanel
    $fl.AutoSize = $true; $fl.AutoSizeMode = 'GrowAndShrink'; $fl.Anchor = 'Right'
    $ok = New-Button $T.ok; $ok.Enabled = $false; $ok.DialogResult = 'OK'
    $no = New-Button $T.cancel; $no.DialogResult = 'Cancel'
    $fl.Controls.AddRange(@($ok, $no))
    $tt.Controls.Add($l, 0, 0); $tt.Controls.Add($tb, 0, 1); $tt.Controls.Add($fl, 0, 2)
    $dlg.Controls.Add($tt)
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $no
    $tb.Add_TextChanged({ $ok.Enabled = $tb.Text -ceq 'YES' }.GetNewClosure())
    $r = $dlg.ShowDialog($form)
    $yes = $r -eq 'OK' -and $tb.Text -ceq 'YES'
    $dlg.Dispose()
    return $yes
}
function Start-Write {
    $d = Get-SelectedDisk
    $auto = $TestAutoWrite -and $TestUsb    # the stand-in writer of the tests touches no disk
    if (-not $d -or -not $script:iso -or (-not $auto -and -not (Test-DiskOk $d))) { return }
    $what = $T.usb_item -f $d.Number, $d.Name, [math]::Round($d.Size / 1GB, 1), $(if ($d.Volumes) { "($($d.Volumes))" } else { '' })
    if (-not $auto -and -not (Confirm-Erase $what.Trim())) { return }
    $script:usbStatus = Join-Path $env:TEMP ('cx-usb-' + [guid]::NewGuid().ToString('N') + '.txt')
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Get-ArgPath $UsbScript), '-Iso', (Get-ArgPath $script:iso),
           '-DiskNumber', $d.Number, '-DiskId', ('"' + $d.Id + '"'), '-Elevated', '-StatusFile', (Get-ArgPath $script:usbStatus))
    if ($TestAnyBus) { $a += '-AllowAnyBus' }
    Set-Text $lblUsb $T.uac 'warn'
    $form.Refresh()
    try {
        if ($TestUsb) { $script:usbProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $a -WindowStyle Hidden -PassThru }
        else { $script:usbProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $a -Verb RunAs -WindowStyle Hidden -PassThru }
    } catch {
        $script:usbProc = $null
        Set-Text $lblUsb $T.uac_no 'warn'
        return
    }
    $barUsb.Value = 0; $barUsb.Visible = $true
    Update-Ui
}
function Update-Write {
    $s = ''
    try { $s = [IO.File]::ReadAllText($script:usbStatus).Trim() } catch { }
    if ($s -match '^progress (\w+) (\d+) (\d+) ([\d.]+)') {
        $done = [double]$Matches[2] / 1MB; $total = [math]::Max(1, [double]$Matches[3] / 1MB)
        $barUsb.Value = [math]::Min(1000, [int](1000 * $done / $total))
        if ($Matches[1] -eq 'written') { $txt = $T.usb_writing -f $done, $total, [double]$Matches[4] }
        else { $txt = $T.usb_checking -f $done, $total }
        Set-Text $lblUsb $txt
    } elseif ($s -match '^step erase') {
        Set-Text $lblUsb $T.usb_erase
    }
    if (-not $script:usbProc.HasExited) { return }
    $code = $script:usbProc.ExitCode
    $script:usbProc = $null
    $barUsb.Visible = $false
    if ($code -eq 0) { Set-Text $lblUsb $T.usb_done 'ok' }
    elseif ($code -eq 2) { Set-Text $lblUsb $T.usb_cancelled 'warn' }
    else {
        $m = if ($s -match '^error (.+)$') { $Matches[1] } else { "exit code $code" }
        Set-Text $lblUsb ($T.usb_failed -f $m) 'bad'
    }
    try { Remove-Item -LiteralPath $script:usbStatus -Force -ErrorAction SilentlyContinue } catch { }
    Update-Usb
}
$btnWrite.Add_Click({ Start-Write })

# ------------------------------------------------------------------ the build environment, details, closing
$lnkEnv.Add_LinkClicked({
    if (Ask ($T.env_confirm -f $Distro)) {
        $form.Cursor = 'WaitCursor'
        [void](Invoke-Hidden 'wsl.exe' "--unregister $Distro")
        $form.Cursor = 'Default'
        Update-Env
    }
})
function Set-FitScreen {   # keep the whole window on the screen (the details make it taller)
    $form.PerformLayout()
    $area = [Windows.Forms.Screen]::FromControl($form).WorkingArea
    if ($form.Height -gt $area.Height -and $txtLog.Visible) {
        $txtLog.Height = [math]::Max((Px 80), $txtLog.Height - ($form.Height - $area.Height))
        $form.PerformLayout()
    }
    if ($form.Bottom -gt $area.Bottom) { $form.Top = [math]::Max($area.Top, $area.Bottom - $form.Height) }
}
$chkLog.Add_CheckedChanged({
    $txtLog.Height = Px 240
    $txtLog.Visible = $chkLog.Checked
    if ($chkLog.Checked -and -not $Screenshot) { Set-FitScreen }
})
$form.Add_Shown({ if (-not $Screenshot) { Set-FitScreen } })
$form.Add_FormClosing({
    param($s, $e)
    if ($Screenshot) { return }
    if ($script:usbProc) { Show-Message $T.usb_busy 'Warning'; $e.Cancel = $true; return }
    if ($script:building) {
        if (Ask $T.close_confirm) { Stop-Build } else { $e.Cancel = $true }
    }
})

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 250
$timer.Add_Tick({
    try {
        if ($script:proc) {
            $line = $null; $n = 0
            while ($n -lt 400 -and $script:proc.Lines.TryDequeue([ref]$line)) { Read-BuildLine $line; $n++ }
            if ($script:proc.Exited -and $script:proc.Lines.IsEmpty) { Complete-Build }
            elseif ($script:building -and -not $script:cancelled) { Show-BuildStatus }
        }
        if ($watch.Version -ne $script:usbVersion) { $script:usbVersion = $watch.Version; Update-Usb }
        if ($script:usbProc) { Update-Write }
    } catch {
        Add-Log ('(window) ' + $_.Exception.Message)
    }
})
$timer.Start()

Update-Env
Update-Ui
if ($TestOta) { Select-Ota $TestOta }
if ($TestAutoBuild) { $chkTerms.Checked = $true; $form.Add_Shown({ Start-Build }) }
if ($TestAutoWrite -and $TestUsb) {
    $later = New-Object Windows.Forms.Timer
    $later.Interval = 3000      # the first look for disks takes a moment
    $later.Add_Tick({ $later.Stop(); Start-Write })
    $later.Start()
}
if ($Screenshot) {
    $form.StartPosition = 'Manual'; $form.Location = New-Object Drawing.Point(-4000, -4000); $form.ShowInTaskbar = $false
    $shot = New-Object Windows.Forms.Timer
    $shot.Interval = [int]([math]::Max(0.3, $ScreenshotAfter) * 1000)
    $shot.Add_Tick({
        $shot.Stop()
        $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bmp.Save($Screenshot, [Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        if ($script:building) { $script:proc.KillTree(); $script:building = $false }
        $form.Close()
    })
    $shot.Start()
}
[void]$form.ShowDialog()
$timer.Stop()
} catch {
    [void][Windows.Forms.MessageBox]::Show(($T.fatal -f $_.Exception.Message), $T.title, 'OK', 'Error')
    exit 1
}
exit 0
