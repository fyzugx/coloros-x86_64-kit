# ColorOS x86_64 Kit (unofficial) — ColorOS 16 on ordinary x86-64 PCs

Turn **your own copy** of a ColorOS 16 OTA zip (tested with the OPPO Find X9 Ultra and Find X9) into an installer for a normal Intel/AMD PC.
On Windows it is one double-click (on Linux and macOS, one command): pick the OTA zip, wait, and let it write the ISO to
a USB stick.

> **Unofficial hobby project.** Not affiliated with, endorsed by or supported by OPPO or Google.
> This repository and its releases contain **no OPPO or Google software**. You supply the OTA zip yourself, and the
> build downloads the remaining parts from their official sources. The ISO you build contains OPPO's and Google's
> software: keep it for your own use and **do not share it**.

> **Made with AI.** Most of the scripts and code in this repository, and much of this README, were written with
> Claude (Anthropic's AI model). The author directed the work and tested the results in virtual machines and on a real laptop.

## What you get

- ColorOS 16 running natively on x86-64 (not an emulator): an AOSP x86_64 base with the ColorOS system, apps and UI on top
- An installer that takes a whole disk, or the free space next to Windows (dual boot from a menu); updates keep apps and data
- Mouse and keyboard, GPU rendering with Mesa (Intel, AMD, VMware), and the Linux drivers for Wi-Fi, Bluetooth, audio, network
- ARM-only apps through Google's ARM translation layer; Google Play from Google's x86_64 emulator image
- A "Linux" app with the distribution you choose — Debian 13, Ubuntu 24.04 LTS or Arch Linux (or Android only, without one): Linux apps in
  ColorOS windows, Chromebook style, and a full XFCE desktop. It follows the Android language and time zone

## Status

Tested in QEMU/KVM, VMware Workstation and on a real laptop. Known limits:

- Touchscreen input is slightly off on some laptops (being looked at)
- No camera, sensors, fingerprint reader or telephony (no Android HALs for PC hardware yet)
- Recent-apps thumbnails are black; no sleep (suspend); Secure Boot must be off
- The arm64 Chrome that ships with ColorOS cannot draw pages (update it to the x86_64 build from Play)
- The PC-specific apps (Linux, Display size) are in English and Japanese only (other languages show English)
- Two firmware have been tested so far (below); other ColorOS 16 firmware may fail to build or to start

## Firmware

The kit takes a **full OTA zip of ColorOS 16 (Android 16)**. Tested so far:

| Device | Version | File | Size (bytes) |
|---|---|---|---|
| OPPO Find X9 Ultra (CPH2841) | ColorOS 16.0.10.500 (EX01), full OTA | `CPH2841_16.0.10.500_EX01.zip` | 10,095,919,994 |
| OPPO Find X9 (CPH2797) | ColorOS 16.0.10.600 (EX01), full OTA | `CPH2797_16.0.10.600_EX01.zip` | 9,297,486,020 |

SHA-256: `deab04e9c7daecc464bd940ea4309f80ecd007b4e6cc25cd1030419b43c6e6e1` (Find X9 Ultra),
`af759cd2b1573197428e2ccb6e6ac1850f36f6d27148b4ec5da125585988e689` (Find X9). For these files the build also checks the
SHA-256 of every image it takes from them. The Find X9 Ultra has a Qualcomm chip and the Find X9 a MediaTek one: the kit
works with the firmware of both.

**Other phones and versions can be tried** (since the 2026-12-04 kit): any full OTA of ColorOS 16 for a phone with A/B
updates, for example another OPPO phone. The kit reads what it needs (partitions, region) from the firmware itself, but
it has not been tested with them, so the build or the first start may fail. Reports are welcome (say which file you used).
Refused: other Android versions (ColorOS 15, ColorOS 17), and incremental OTAs (updates from an earlier version).

Get the OTA zip from OPPO's official update servers. This project does not host or link to firmware.

ColorOS starts in the language of the firmware's region: Japanese with the Find X9 Ultra firmware above (the
Japanese-market build), Traditional Chinese with the Find X9 firmware above. To switch to English, open Settings and
search for "language" (言語 in Japanese, 語言 in Chinese); the PC-specific apps and the Linux part follow the new language.

## Requirements

**To build the ISO:** about 100 GB free disk space, 16 GB of memory recommended, an internet connection (about 6 to
7 GB is downloaded), and one of:

- Windows 10 (2004+) or 11, 64-bit, on an Intel/AMD PC with virtualization turned on
- Linux on x86-64 with sudo (ARM64 works too, through x86-64 emulation, but much slower)
- macOS 13 or later on Apple silicon or Intel, with [Homebrew](https://brew.sh) (not tested yet; see below)

**To run it:** an x86-64 PC with UEFI, 4 or more CPU cores, 8 GB of memory, 23 GB of disk space for ColorOS,
an Intel or AMD GPU recommended (other GPUs fall back to slower CPU rendering). A USB stick of 16 GB or more.

## Quick start (Windows)

1. Download the latest `coloros-x86_64-kit-*.zip` from [Releases](../../releases) and unpack it to a local drive.
2. Double-click **`Start.cmd`**. A window opens:
   1. **OTA zip** — click Browse (or drop the zip on the window). It reads at once what the OTA is (phone, version,
      Android) and says whether it is a tested firmware, another ColorOS 16 one that can be tried, or one it cannot use.
      The ISO goes next to it (Change... picks another folder).
   2. **Linux distribution** for the "Linux" app: **Debian 13** (default), **Ubuntu 24.04 LTS**, **Arch Linux**, or
      **Android only** (no extra distribution and no "Linux" app; a smaller ISO). It is built from the distribution's official mirrors and takes about 0.8 GB
      (Debian), 0.7 GB (Ubuntu) or 1.1 GB (Arch) of the ISO.
   3. Tick the box to accept the Android SDK License Agreement (under which Google's emulator images are distributed)
      and click **Build the ISO**. A progress bar shows the step (1 to 13) and the time; "Show details" shows
      everything the build prints (it is also saved in `logs\`).
      - If WSL is not installed, it offers to install it (one restart of Windows).
      - The build runs in its own WSL distribution named `coloros-x86-build`. Your other WSL distributions are not
        touched.
      - 30 to 60 minutes plus the downloads. If it stops (or you click Stop), click **Continue the build**: it goes on
        where it stopped.
   4. **USB stick** — plug one in (16 GB or larger): it appears in the list by itself. Only USB disks are listed,
      never the disk Windows runs from. Click **Write to USB**, type `YES`, and allow the administrator prompt; it
      writes the ISO and reads the stick back to check it. ("Write another ISO file..." writes an ISO built earlier;
      Rufus in "DD image" mode works too.)
   - The line at the bottom shows the size of the build environment, with a link to remove it (or keep it: the
     next build reuses the downloads).
   - `Start.cmd /console` does the same in a console window, with questions instead of the window.

## Quick start (Linux and macOS)

1. Download the same `coloros-x86_64-kit-*.zip` and unpack it (`unzip`, or Archive Utility on a Mac).
2. In a terminal, in the unpacked folder, run **`bash start.sh`** (on a Mac you can double-click **`Start.command`**
   instead). It asks the same questions as on Windows: the OTA zip (a file dialog where there is one, or drag the
   file into the terminal), the Linux for the "Linux" app, and the Android SDK License Agreement.
   `bash start.sh --help` lists the options (for example `--ota <zip> --linux none` to ask nothing).
   - **Linux:** the build runs as root (sudo asks for your password) in its own Ubuntu 24.04 folder,
     `/var/lib/coloros-x86-build` (`--env-dir` puts it on another disk). Nothing is installed on your Linux, and the
     mounts the build needs exist only in a private mount namespace that disappears with it. The kernel must support
     erofs and loop devices (any current distribution does). The ISO goes next to the OTA zip (or `--out-dir`).
     Tested on Ubuntu 24.04.
   - **macOS:** the build runs in a Linux virtual machine named `coloros-x86-build`, made with
     [Lima](https://lima-vm.io) (it offers to install Lima with Homebrew). On Apple silicon, Apple's Rosetta runs the
     x86-64 build programs. The virtual machine sees only the folder of the OTA zip (read-only); the ISO is copied
     out of it at the end, next to the OTA zip (or `--out-dir`). If macOS asks whether Terminal or Lima may access
     that folder, allow it. **Not tested yet** — reports are welcome.
     If macOS refuses to open `Start.command` (unidentified developer), run `bash start.sh` in Terminal instead.
   - 30 to 60 minutes plus the downloads (on a Mac, about 1 to 2 hours). If it stops halfway, start it again: it
     continues where it stopped.
   - Everything it prints is also saved in `logs/` in the unpacked folder, and after a failure the build's own logs
     go there too. Attach them to a bug report (look through them first: they show your folder names).
3. When the ISO is ready, it offers to write it to a USB stick (later: `bash write-usb.sh`). It lists only USB disks,
   never the disk your system runs from, asks you to type `YES`, writes with sudo and reads the stick back to check it.
4. At the end you can remove the build environment (later: `sudo bash unix/linux-build.sh remove` on Linux,
   `limactl delete -f coloros-x86-build` on a Mac).

## Install

1. In the target PC's firmware settings, turn off **Secure Boot**, then boot from the USB stick.
2. The installer lists the disks. Pick one, and it shows what is on it:
   - **F** — install into the free (unallocated) space and keep Windows. Make room first in Windows:
     Disk Management → right-click C: → Shrink Volume (23 GB or more). If BitLocker is on, have the recovery key ready
     (or suspend protection first): turning off Secure Boot makes Windows ask for it once.
   - **E** — erase the whole disk.
   - **U** — update an existing installation (apps and data are kept); **R** — reinstall next to Windows.
   - Nothing is written before you type `YES`. All installer files are checked (SHA-256) before anything is written.
3. Remove the stick and restart. The first start takes a few minutes and ends in ColorOS's own setup screens
   (language, Wi-Fi, accounts). Every account step can be skipped. If the setup screens get stuck, choose
   "skip the setup screens" in the boot menu (hotkey N) to go straight to the home screen. With Windows on the same
   disk, the boot menu has a "Windows" entry.

## By hand (Linux)

To run the build directly on a Linux system instead (it installs the packages it needs with apt and works in
`/root/coloros`):

```sh
mkdir ~/coloros-x86_64-kit && tar -xf kit.tar -C ~/coloros-x86_64-kit     # kit.tar from the release zip
sudo CX_LINUX=debian bash ~/coloros-x86_64-kit/assemble.sh /path/to/CPH2841_16.0.10.500_EX01.zip /path/to/output.iso
```

`CX_LINUX` is `debian` (default), `ubuntu`, `arch` or `none` (Android only). Tested on Ubuntu 24.04; `start.sh` above is the safer way.

## How it works

`assemble.sh` (= `scripts/90_assemble.sh`) runs these steps; every download is checked against `scripts/pc/kit/inputs.txt`:

1. Extract the ColorOS partitions from the OTA zip (AOSP's `ota_extractor`)
2. Download the AOSP x86_64 base (Cuttlefish build from ci.android.com) and AOSP's otatools
3. Download two of Google's Android emulator images: the ARM translation layer and the x86_64 Google apps
4. Build a small compatibility library from tables made from your firmware (`scripts/52`, `53`, `71`, `72`)
5. Merge the ColorOS system onto the AOSP x86_64 base (`scripts/70`)
6. Build the Linux part you chose from its official mirrors (`scripts/87`: debootstrap for Debian and Ubuntu, the
   official bootstrap tarball and pacman for Arch Linux)
7. Add PC parts: the kernel, Mesa, hardware firmware (linux-firmware, SOF), the Linux part, own HALs and tools (`scripts/81`)
8. Make the ISO with GRUB and a small installer (`scripts/82`)

Only the parts that need heavy toolchains are prebuilt and shipped in the release (`prebuilt/` in `kit.tar`): the kernel,
Mesa and this project's own Android tools and apps. The scripts that build them are here (`scripts/80`, `85`, `86`).
Code comments are mostly in Japanese.

## License

This project's own code is licensed under the Apache License 2.0 (see `LICENSE`). The kernel changes are GPL-2.0.
Third-party components and their licenses are listed in `NOTICE.md`. Each release includes the complete source of the
prebuilt kernel.

ColorOS and OPPO are trademarks of Guangdong OPPO Mobile Telecommunications Corp., Ltd. Android and Google Play are
trademarks of Google LLC. They are used here only to say what this project works with.
You are responsible for following the terms of the firmware and of the Android SDK License Agreement.
