ColorOS x86_64 Kit (unofficial) - build a PC installer for ColorOS 16 from your own OTA zip
@KIT@

UNOFFICIAL. Not affiliated with, endorsed by or supported by OPPO or Google. ColorOS is a trademark of OPPO.
This kit contains no OPPO or Google software. You supply the OTA zip yourself; the build downloads the rest
from official sources. The ISO you build contains OPPO's and Google's software: keep it for your own use, do not share it.

MADE WITH AI. Most of the scripts and code in this kit were written with Claude (Anthropic's AI model). The author
directed the work and tested the results in virtual machines and on a real laptop.

WHAT YOU NEED
  - One of:
      Windows 10 (2004 or later) or Windows 11, 64-bit, on an Intel/AMD PC, with virtualization turned on
      Linux on x86-64 with sudo (ARM64 works too, through x86-64 emulation, but much slower)
      macOS 13 or later (Apple silicon or Intel) with Homebrew - not tested yet
  - About 100 GB of free disk space, 16 GB of memory recommended, an internet connection (about 6 to 7 GB is downloaded)
  - A full OTA zip of ColorOS 16 (Android 16). Tested (see windows\supported.txt):
      CPH2841_16.0.10.500_EX01.zip  (OPPO Find X9 Ultra, ColorOS 16.0.10.500 EX01, full OTA)
      CPH2797_16.0.10.600_EX01.zip  (OPPO Find X9, ColorOS 16.0.10.600 EX01, full OTA)
    Other ColorOS 16 full OTAs (other phones, other versions) can be tried, but have not been tested: the build or
    the first start may fail. Other Android versions and incremental OTAs are refused.
  - A USB stick of 16 GB or more (everything on it is erased)

BUILD THE ISO - WINDOWS
  1. Unpack this zip to a folder on a local drive.
  2. Double-click Start.cmd. In the window: select the OTA zip (or drop it on the window), choose the Linux
     distribution that runs inside ColorOS (the "Linux" app: Linux desktop apps in their own windows, and a full XFCE
     desktop): Debian 13 (default), Ubuntu 24.04 LTS, Arch Linux, or Android only (no extra distribution); accept
     the Android SDK License Agreement; click Build the ISO.
     WSL is installed if needed (one restart). The build runs in its own WSL distribution "coloros-x86-build";
     your other WSL distributions are not touched. It takes 30 to 60 minutes plus the downloads.
     If it stops halfway, click Continue the build (or open Start.cmd again): it continues where it stopped.
  3. Plug in a USB stick (16 GB or larger): it appears in the window by itself. Click Write to USB and type YES.
     (Write-USB.cmd, or Rufus in "DD image" mode, work too.)
  "Start.cmd /console" does the same in a console window.

BUILD THE ISO - LINUX AND MACOS
  1. Unpack this zip (unzip, or Archive Utility on a Mac) and open a terminal in the unpacked folder.
  2. Run:  bash start.sh        (on a Mac you can double-click Start.command instead; options: bash start.sh --help)
     The same questions as on Windows. If it stops halfway, start it again: it continues where it stopped.
     Linux: the build runs as root (sudo asks for your password) in its own Ubuntu 24.04 folder,
            /var/lib/coloros-x86-build (--env-dir <folder> to use another disk). Nothing is installed on your Linux.
            The ISO is written next to the OTA zip (or --out-dir <folder>).
     macOS: the build runs in a Linux virtual machine "coloros-x86-build" made with Lima (https://lima-vm.io; it offers
            to install Lima with Homebrew). The ISO is written next to the OTA zip. About 1 to 2 hours.
            If macOS refuses to open Start.command, run "bash start.sh" in Terminal instead.
     What it prints is also saved in the logs folder here (after a failure, with the build's own logs).
  3. At the end it offers to write the ISO to a USB stick (or later:  bash write-usb.sh).

INSTALL
  Turn off Secure Boot, boot the target PC from the USB stick and follow the installer. It can take a whole disk,
  or the free (unallocated) space next to Windows (shrink the Windows volume first in Disk Management).
  Nothing is written before you type YES.
  ColorOS starts in the language of the firmware's region: Japanese with the tested Find X9 Ultra OTA (Japanese-market
  build), Traditional Chinese with the tested Find X9 OTA. To change it, open Settings and search for "language"
  (言語 in Japanese, 語言 in Chinese).

BY HAND (LINUX)
  tar -xf kit.tar -C <folder>  and, as root:  CX_LINUX=debian bash <folder>/assemble.sh <OTA zip> [ISO path]
  (CX_LINUX: debian, ubuntu, arch, or none = Android only; it installs packages with apt and works in /root/coloros)

Source, documentation, issues: see the project page.
