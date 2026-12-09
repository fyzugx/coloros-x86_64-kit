# Notices

## This project

The scripts, tools and apps in this repository are licensed under the Apache License 2.0 (`LICENSE`), except:

- `scripts/pc/kernel/` (changes to the Linux kernel): GPL-2.0-only
- `scripts/pc/mesa/` (changes to Mesa): MIT, like Mesa

## Shipped in the releases (`prebuilt/` in `kit.tar`)

| Component | License | Source |
|---|---|---|
| Linux kernel and modules (Android Common Kernel android16-6.12 with this project's changes) | GPL-2.0-only | The complete source is attached to each release (`linux-*-source.tar.xz`); how it is configured and built: `scripts/80_build_pc_kernel.sh` |
| Mesa (Vulkan and OpenGL ES drivers) | MIT and others (Mesa's `docs/license.rst`) | https://archive.mesa3d.org/ with `scripts/pc/mesa/`; built by `scripts/85_build_pc_mesa.sh` |
| This project's Android tools, apps and Java helper | Apache-2.0 | `scripts/pc/`, `scripts/x86/`; built by `scripts/86_build_pc_tools.sh` with the Android NDK (libc++: Apache-2.0 WITH LLVM-exception) |

## Downloaded during the build (not distributed by this project)

The build downloads these from their official sources onto your PC. They end up in the ISO you build, under their own terms:

| Component | Source | Terms |
|---|---|---|
| Your ColorOS OTA zip | supplied by you | OPPO's terms |
| AOSP x86_64 Cuttlefish images, otatools | ci.android.com | Apache-2.0 and other open source licenses |
| Android emulator system images (ARM translation, Google apps) | dl.google.com | Android SDK License Agreement (you are asked to accept it) |
| The Linux part you choose: Debian packages | deb.debian.org | Debian's licenses (mostly GPL, LGPL, BSD, MIT) |
| … or Ubuntu packages, and Firefox from Mozilla's APT repository | archive.ubuntu.com, packages.mozilla.org | Ubuntu's licenses (mostly GPL, LGPL, BSD, MIT); MPL-2.0 and Mozilla's trademark policy |
| … or Arch Linux (bootstrap tarball and packages) | archive.archlinux.org, the Arch mirrors | the licenses of each package (mostly GPL, LGPL, BSD, MIT) |
| linux-firmware, wireless-regdb | kernel.org | the licenses listed in each package (`WHENCE`, `LICENSE`) |
| Sound Open Firmware binaries | github.com/thesofproject/sof-bin | BSD-3-Clause and others |
| GRUB, BusyBox, gdisk, efibootmgr, dosfstools, util-linux (installer) | Ubuntu packages | GPL / LGPL |
