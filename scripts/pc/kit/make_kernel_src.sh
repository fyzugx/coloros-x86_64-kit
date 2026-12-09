#!/usr/bin/env bash
# Makes the GPL source archive of the prebuilt kernel for a release: linux-<release>-source.tar.xz with
#   linux-<release>/            the kernel tree exactly as built (android16-6.12 at the commit in 80_build_pc_kernel.sh,
#                               with patch_kernel.py applied): every file git tracks, plus untracked files that are not ignored
#   linux-<release>/coloros-x86.config the configuration the prebuilt kernel was built with
#   linux-<release>/COLOROS-X86-SOURCE.txt where it came from and how it is built
# Usage (in WSL, on the PC that built the kernel): bash make_kernel_src.sh [output folder (default /root/cxrelease)]
set -euo pipefail
OUT=${1:-/root/cxrelease}
K=/root/coloros/pc/kernel
KO=/root/coloros/pc/kernel_out
S=$(cd "$(dirname "$0")/../.." && pwd)
KREL=$(cat "$KO/kernel.release")
COMMIT=$(sed -n 's/^COMMIT=\([0-9a-f]*\).*/\1/p' "$S/80_build_pc_kernel.sh")
[ "$(git -C "$K" rev-parse HEAD)" = "$COMMIT" ] || { echo "$K is not at $COMMIT"; exit 1; }
mkdir -p "$OUT"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp "$KO/config" "$T/coloros-x86.config"
cat > "$T/COLOROS-X86-SOURCE.txt" <<EOF
Complete source of the Linux kernel shipped as prebuilt/kernel in the ColorOS x86_64 Kit ($KREL).

Base:    Android Common Kernel, branch android16-6.12, commit $COMMIT
         https://android.googlesource.com/kernel/common
Changes: applied by scripts/pc/kernel/patch_kernel.py (already applied in this tree; "git diff" in a checkout of the
         commit above shows them)
Config:  coloros-x86.config (made from the GKI config with scripts/pc/kernel/coloros_pc.config and distcfg.py)
Build:   scripts/80_build_pc_kernel.sh in the ColorOS x86_64 Kit repository (Android's clang and the kernel's own make)
License: GPL-2.0-only (COPYING)
EOF
OUTF=$OUT/linux-$KREL-source.tar.xz
( cd "$K" && git ls-files -z --cached --others --exclude-standard ) |
  tar -C "$K" --null -T - --transform "s,^,linux-$KREL/," --sort=name --owner=0 --group=0 --numeric-owner -cf "$T/src.tar"
tar -C "$T" --transform "s,^,linux-$KREL/," --owner=0 --group=0 --numeric-owner -rf "$T/src.tar" coloros-x86.config COLOROS-X86-SOURCE.txt
xz -T0 -6 -c "$T/src.tar" > "$OUTF.tmp"
mv "$OUTF.tmp" "$OUTF"
echo "OK: $OUTF ($(( $(stat -c %s "$OUTF") / 1048576 )) MiB)"
