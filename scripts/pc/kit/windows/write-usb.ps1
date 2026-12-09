<#
  write-usb.ps1 - write the installer ISO to a USB stick, byte for byte (like Rufus "DD image" mode).
  EVERYTHING ON THE STICK IS ERASED. Only USB disks are offered; the Windows disk never is.

  Start it with Write-USB.cmd (or build-iso.ps1 offers it at the end), or:
    powershell -NoProfile -ExecutionPolicy Bypass -File windows\write-usb.ps1 [-Iso <file>]
  It asks for administrator rights (UAC) only for the write itself, and asks you to type YES before it erases anything.
  After writing, it reads the whole stick back and compares it with the ISO.
  The window of gui.ps1 runs only the elevated part, hidden, with -StatusFile (it has asked for YES itself); the file
  always holds one line: "step erase", "progress written|checked <bytes done> <bytes total> <MB/s>", "error <text>"
  or "done".
  This file is ASCII only on purpose (Windows PowerShell 5.1 reads UTF-8 files without a BOM as the ANSI code page).
#>
[CmdletBinding()]
param(
    [string]$Iso,
    [int]$DiskNumber = -1,      # set by the script itself for the elevated part
    [string]$DiskId,            # the disk's UniqueId, to be sure it is still the same disk
    [switch]$Elevated,
    [switch]$AllowLarge,        # also offer USB disks larger than 256 GB (external SSDs and hard disks)
    [switch]$AllowAnyBus,       # testing only: also offer disks that are not on USB (for example an attached VHD)
    [switch]$Yes,               # testing only (with -Elevated -DiskNumber): do not ask for YES
    [string]$StatusFile         # the window (gui.ps1): no questions; the progress goes into this file
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$MaxGB = 256
if ($StatusFile) { $Yes = [switch]$true }

function Set-Status($s) { if ($StatusFile) { try { [IO.File]::WriteAllText($StatusFile, $s) } catch { } } }
function Stop-Write($m, $code = 1) {
    Write-Host ''; Write-Host "STOPPED: $m" -ForegroundColor Red
    Set-Status "error $m"
    if ($Elevated -and -not $Yes) { [void](Read-Host 'Press Enter to close') }
    exit $code
}
function Read-Answer($q) { $a = Read-Host $q; if ($null -eq $a) { return '' }; return $a.Trim() }
function Get-Candidates {
    @(Get-Disk | Where-Object { ($_.BusType -eq 'USB' -or $AllowAnyBus) -and -not $_.IsBoot -and -not $_.IsSystem } | Sort-Object Number)
}
function Get-VolumeText($disk) {
    $v = @(Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue | ForEach-Object {
        $l = $_.DriveLetter; $vol = $_ | Get-Volume -ErrorAction SilentlyContinue
        $lab = if ($vol -and $vol.FileSystemLabel) { $vol.FileSystemLabel } else { '' }
        (('{0}{1}' -f $(if ($l -and $l -ne [char]0) { "$($l): " } else { '' }), $lab)).Trim()
    } | Where-Object { $_ })
    if ($v.Count) { return ($v -join ', ') } else { return '-' }
}

if (-not $Iso) {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Select the installer ISO'
    $dlg.Filter = 'ISO image (*.iso)|*.iso'
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { Stop-Write 'no file was selected.' 2 }
    $Iso = $dlg.FileName
}
$Iso = [IO.Path]::GetFullPath($Iso)
if (-not (Test-Path -LiteralPath $Iso -PathType Leaf)) { Stop-Write "file not found: $Iso" }
$isoLen = (Get-Item -LiteralPath $Iso).Length

# ================================================================== part 1: choose the stick (no admin rights)
if (-not $Elevated) {
    Write-Host ''
    Write-Host "ISO: $Iso ($([math]::Round($isoLen / 1GB, 1)) GB)"
    while ($true) {
        $c = Get-Candidates
        if ($c.Count -eq 0) {
            Write-Host ''
            Write-Host 'No USB drive found. Insert a USB stick (16 GB or larger) ... (press Q to quit)' -ForegroundColor Yellow
            while ((Get-Candidates).Count -eq 0) {
                Start-Sleep -Milliseconds 1500
                try { if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Q') { Stop-Write 'cancelled.' 2 } } catch { }
            }
            Start-Sleep -Seconds 2   # let Windows finish mounting it
            continue
        }
        Write-Host ''
        Write-Host '  Disk  Size      Model                          Volumes'
        foreach ($d in $c) {
            $gb = [math]::Round($d.Size / 1GB, 1)
            $note = ''
            if ($d.Size -lt $isoLen) { $note = '  (too small)' }
            elseif ($gb -gt $MaxGB -and -not $AllowLarge) { $note = "  (larger than $MaxGB GB: not offered; start with -AllowLarge if you really mean it)" }
            Write-Host ('  {0,4}  {1,6} GB  {2,-30} {3}{4}' -f $d.Number, $gb, $d.FriendlyName.Trim(), (Get-VolumeText $d), $note)
        }
        $ok = @($c | Where-Object { $_.Size -ge $isoLen -and ($AllowLarge -or $_.Size / 1GB -le $MaxGB) })
        Write-Host ''
        $a = Read-Answer 'Type the Disk number to write to (R = look again, Q = quit)'
        if ($a -eq 'q' -or $a -eq 'Q') { Stop-Write 'cancelled.' 2 }
        if ($a -eq 'r' -or $a -eq 'R' -or $a -eq '') { continue }
        $pick = @($ok | Where-Object { "$($_.Number)" -eq $a })
        if ($pick.Count -ne 1) { Write-Host "  $a is not one of the disks that can be used." -ForegroundColor Yellow; continue }
        $d = $pick[0]
        break
    }
    Write-Host ''
    Write-Host 'Windows now asks for administrator rights to write the stick (a new window opens).'
    $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Iso', "`"$Iso`"",
               '-DiskNumber', $d.Number, '-DiskId', "`"$($d.UniqueId)`"", '-Elevated')
    if ($AllowLarge) { $args2 += '-AllowLarge' }
    if ($AllowAnyBus) { $args2 += '-AllowAnyBus' }
    try { $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $args2 -Verb RunAs -Wait -PassThru }
    catch { Stop-Write 'administrator rights were not given, so nothing was written.' 2 }
    switch ($p.ExitCode) {
        0 { Write-Host 'The USB stick is ready.' -ForegroundColor Green; exit 0 }
        2 { Stop-Write 'cancelled; nothing was written.' 2 }
        default { Stop-Write "writing failed (exit code $($p.ExitCode)); see the other window's message." }
    }
}

# ================================================================== part 2: write (administrator)
$host.UI.RawUI.WindowTitle = 'Writing the USB stick'
$d = Get-Disk -Number $DiskNumber -ErrorAction SilentlyContinue
if (-not $d) { Stop-Write "disk $DiskNumber is not there any more." }
if ($DiskId -and $d.UniqueId -ne $DiskId) { Stop-Write "disk $DiskNumber is not the disk you chose any more (was it replaced?)." }
if ($d.IsBoot -or $d.IsSystem) { Stop-Write "disk $DiskNumber holds Windows." }
if ($d.BusType -ne 'USB' -and -not $AllowAnyBus) { Stop-Write "disk $DiskNumber is not a USB disk." }
if ($d.Size -lt $isoLen) { Stop-Write "disk $DiskNumber is smaller than the ISO." }
if ($d.Size / 1GB -gt $MaxGB -and -not $AllowLarge) { Stop-Write "disk $DiskNumber is larger than $MaxGB GB." }
$sector = [int]$d.LogicalSectorSize
if ($sector -lt 512) { $sector = 512 }

Write-Host ''
Write-Host ('  Disk {0}: {1}, {2} GB, {3}' -f $d.Number, $d.FriendlyName.Trim(), [math]::Round($d.Size / 1GB, 1), $d.BusType)
Write-Host "  Volumes now: $(Get-VolumeText $d)"
Write-Host "  ISO: $Iso"
Write-Host ''
Write-Host '  EVERYTHING ON THIS DISK WILL BE ERASED.' -ForegroundColor Red
if (-not $Yes) {
    $a = Read-Host '  Type YES (capital letters) to write the ISO to it'
    if ($a -cne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; Start-Sleep -Seconds 2; exit 2 }
}

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class CxRawDisk {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool WriteFile(SafeFileHandle h, IntPtr buf, uint n, out uint done, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool ReadFile(SafeFileHandle h, IntPtr buf, uint n, out uint done, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetFilePointerEx(SafeFileHandle h, long dist, out long pos, uint method);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool FlushFileBuffers(SafeFileHandle h);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inb, uint inl, IntPtr outb, uint outl, out uint ret, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr VirtualAlloc(IntPtr a, UIntPtr size, uint type, uint prot);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool VirtualFree(IntPtr a, UIntPtr size, uint type);
    public const int Chunk = 4 << 20;
    public static string StatusFile;   // see -StatusFile

    static SafeFileHandle OpenDisk(int disk, bool write) {
        // FILE_FLAG_NO_BUFFERING, and FILE_FLAG_WRITE_THROUGH for writing
        SafeFileHandle h = CreateFileW(@"\\.\PhysicalDrive" + disk, write ? 0xC0000000u : 0x80000000u, 3, IntPtr.Zero, 3,
                                       0x20000000u | (write ? 0x80000000u : 0u), IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "cannot open disk " + disk);
        return h;
    }
    static void Seek(SafeFileHandle h, long pos) {
        long now;
        if (!SetFilePointerEx(h, pos, out now, 0)) throw new Win32Exception(Marshal.GetLastWin32Error(), "seek to " + pos);
    }
    static int ReadFull(FileStream fs, byte[] arr, int want) {
        int got = 0;
        while (got < want) { int r = fs.Read(arr, got, want - got); if (r <= 0) break; got += r; }
        return got;
    }
    static DateTime last = DateTime.MinValue;
    static void Progress(string what, long done, long total, DateTime t0, bool final) {
        DateTime now = DateTime.Now;
        if (!final && (now - last).TotalMilliseconds < 1000) return;
        last = now;
        double s = (now - t0).TotalSeconds, mb = done / 1048576.0, rate = s > 0.5 ? mb / s : 0;
        Console.Write("\r  {0} {1,7:N0} of {2:N0} MB  ({3:N0} MB/s)    ", what, mb, total / 1048576.0, rate);
        if (final) Console.WriteLine();
        if (StatusFile != null) {
            try { File.WriteAllText(StatusFile, "progress " + what + " " + done + " " + total + " " +
                                                rate.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture)); }
            catch (IOException) { }
        }
    }

    // Writes the file to the disk. The first chunk (with the partition tables) is written last, so that Windows does not
    // find and mount the new partitions while the rest is still being written.
    public static void Write(string path, int disk, int sector) {
        IntPtr buf = VirtualAlloc(IntPtr.Zero, (UIntPtr)Chunk, 0x3000, 0x04);
        if (buf == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
            using (SafeFileHandle h = OpenDisk(disk, true)) {
                long total = fs.Length, done = 0;
                byte[] arr = new byte[Chunk];
                DateTime t0 = DateTime.Now;
                for (int pass = 0; pass < 2; pass++) {
                    long start = pass == 0 ? Math.Min(Chunk, total) : 0, end = pass == 0 ? total : Math.Min(Chunk, total);
                    fs.Position = start; Seek(h, start);
                    for (long pos = start; pos < end; ) {
                        int want = (int)Math.Min(Chunk, end - pos);
                        int got = ReadFull(fs, arr, want);
                        if (got != want) throw new IOException("the ISO could not be read at " + pos);
                        int n = (got + sector - 1) / sector * sector;
                        if (n > got) Array.Clear(arr, got, n - got);
                        Marshal.Copy(arr, 0, buf, n);
                        uint w;
                        if (!WriteFile(h, buf, (uint)n, out w, IntPtr.Zero) || w != n)
                            throw new Win32Exception(Marshal.GetLastWin32Error(), "write failed at byte " + pos);
                        pos += got; done += got;
                        Progress("written", done, total, t0, false);
                    }
                }
                if (!FlushFileBuffers(h)) throw new Win32Exception(Marshal.GetLastWin32Error(), "flush failed");
                Progress("written", done, total, t0, true);
            }
        } finally { VirtualFree(buf, UIntPtr.Zero, 0x8000); }
    }

    // Reads the disk back (not from any cache) and compares it with the file. Returns -1 if equal, else the first differing offset.
    public static long Verify(string path, int disk) {
        IntPtr buf = VirtualAlloc(IntPtr.Zero, (UIntPtr)Chunk, 0x3000, 0x04);
        if (buf == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
            using (SafeFileHandle h = OpenDisk(disk, false)) {
                long total = fs.Length, pos = 0;
                byte[] a = new byte[Chunk], b = new byte[Chunk];
                DateTime t0 = DateTime.Now;
                while (pos < total) {
                    int want = (int)Math.Min(Chunk, total - pos);
                    int got = ReadFull(fs, a, want);
                    if (got != want) throw new IOException("the ISO could not be read at " + pos);
                    uint r;
                    if (!ReadFile(h, buf, (uint)Chunk, out r, IntPtr.Zero) || r < want)
                        throw new Win32Exception(Marshal.GetLastWin32Error(), "read failed at byte " + pos);
                    Marshal.Copy(buf, b, 0, want);
                    for (int i = 0; i < want; i++) if (a[i] != b[i]) return pos + i;
                    pos += want;
                    Progress("checked", pos, total, t0, false);
                }
                Progress("checked", pos, total, t0, true);
                return -1;
            }
        } finally { VirtualFree(buf, UIntPtr.Zero, 0x8000); }
    }

    public static void Rescan(int disk) {
        using (SafeFileHandle h = OpenDisk(disk, false)) {
            uint r;
            DeviceIoControl(h, 0x00070140, IntPtr.Zero, 0, IntPtr.Zero, 0, out r, IntPtr.Zero);   // IOCTL_DISK_UPDATE_PROPERTIES
        }
    }
}
'@

if ($StatusFile) { [CxRawDisk]::StatusFile = $StatusFile }
try {
    Write-Host ''
    Write-Host '  Removing the partitions on the stick...'
    Set-Status 'step erase'
    if ($d.IsReadOnly) { Set-Disk -Number $DiskNumber -IsReadOnly $false }
    if ($d.PartitionStyle -ne 'RAW') { Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false }
    Write-Host '  Writing the ISO (a 10 GB ISO takes 3 to 20 minutes, depending on the stick)...'
    [CxRawDisk]::Write($Iso, $DiskNumber, $sector)
    Write-Host '  Reading the stick back to check it...'
    $bad = [CxRawDisk]::Verify($Iso, $DiskNumber)
    [CxRawDisk]::Rescan($DiskNumber)
    try { Update-Disk -Number $DiskNumber } catch { }
} catch {
    Stop-Write "$($_.Exception.Message)"
}
if ($bad -ge 0) {
    Stop-Write ("the stick returned different data at byte $bad. It may be faulty or fake (smaller than it claims). " +
        'Try another USB stick.')
}
Write-Host ''
Write-Host '  Done: the ISO was written and the stick reads back the same.' -ForegroundColor Green
Write-Host '  If Windows offers to format the stick, click Cancel. You can remove it now.'
Write-Host '  Boot the target PC from it with Secure Boot turned off.'
Set-Status 'done'
if (-not $Yes) { [void](Read-Host '  Press Enter to close') }
exit 0
