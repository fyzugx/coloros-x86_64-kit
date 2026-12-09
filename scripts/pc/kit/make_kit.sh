#!/usr/bin/env bash
# 組み立てのキットを作る (2026-11-30。KIT_PLAN.md の第 2 段階)。
#   キット = ビルド済みの部品 (prebuilt/) + 組み立てのスクリプト (scripts/) + 目録 (MANIFEST.sha256・BUILDINFO.txt)
#   prebuilt/ に入れるのは、重い道具 (カーネルのソースと LLVM・Rust、Mesa のビルド一式、Android NDK・SDK) が要るものだけ:
#     kernel/ : 80_build_pc_kernel.sh の出力 (bzImage・kernel.release・config・modules/)   GPL-2.0
#     mesa/   : 85_build_pc_mesa.sh の出力のうち 81 が使うもの                             MIT
#     tools/  : 86_build_pc_tools.sh の出力 (NDK の道具・アプリ・Java の補助)               自作
#   入れないもの (組み立てのときに、利用者の PC で作るか取ってくる):
#     - ファームから作るもの: libcolorosx86.so (OPPO 独自の native の名前の表を含む。72)、起動アニメーション (73) など
#     - Google から取るもの: ARM 翻訳層 (74)・Google の部品 (88)。AOSP (Cuttlefish) のイメージと otatools
#     - Ubuntu・Debian のパッケージから作るもの: インストーラー・GRUB (82)、Linux の部分 (87。Debian・Ubuntu・Arch Linux から選ぶ)、linux-firmware (81)。
#       gcc で作る自作の小さな道具 (cxtool・cxbt・coloros_x86_mouse) も (静的リンクの glibc を配らないように)
#   scripts/ の中の開発用の置き場所 (このスクリプトのある scripts/ の Windows 側のパス) は、キットの scripts/ に書き換える。
#   キットのスクリプトは隣の prebuilt/ を見つけて使う (70・81 の PRE)
#   キットの入口は assemble.sh (= scripts/90_assemble.sh。OTA の zip から ISO まで。取ってくるものは scripts/pc/kit/inputs.txt)
# 使い方 (WSL 内): bash make_kit.sh [キットの置き場所 (既定 /root/cxkit)]
#   先に 80・85・86 でビルドしておく。最後に audit.sh でキット全体を ColorOS・Google の部品と照らし合わせる (AUDIT=0 で飛ばす)
set -euo pipefail
KIT=${1:-/root/cxkit}
SRC=$(cd "$(dirname "$0")/../.." && pwd)                 # 開発用の scripts/
DEV=/root/cxkit/scripts             # スクリプトに書いてある開発用の置き場所 (キットでは書き換える)
KO=/root/coloros/pc/kernel_out
GO=/root/coloros/gpu/out
TO=/root/coloros/pc/tools_out
KEYS=/root/coloros/pc/keys
MESA_FILES=(vulkan.radeon.so vulkan.intel.so cxvkprobe cxeglprobe
            svga/libEGL_mesa.so svga/libGLESv1_CM_mesa.so svga/libGLESv2_mesa.so svga/libgallium_dri.so)
TOOL_FILES=(cxdisplay CxDisplay.apk cxlinux CxLinux.apk cxlights cxmouse coloros-x86-helper.jar)
# 組み立てに使うスクリプトと、ビルド済みの部品を作り直すためのスクリプト (GPL の部品の「ビルドのやり方」でもある)
TOP=(00_mount_images.sh 05_download_cuttlefish.sh 52_native_diff.py 53_aidl_diff.py 70_build_coloros_x86.sh 71_gen_jni_stub.py
     72_build_colorosx86.sh 73_convert_bootanim.py 74_extract_ndk_translation.sh 80_build_pc_kernel.sh 81_build_pc_images.sh
     82_build_pc_iso.sh 83_test_pc_vm.sh 84_update_pc_vm.sh 85_build_pc_mesa.sh 86_build_pc_tools.sh 87_build_pc_linux.sh
     88_prepare_pc_gapps.sh 90_assemble.sh)
# 持ち主の情報 (Windows の利用者名・家の中のネットワークのアドレス) が残っていたら止める (名前はここに書かず、上のパスから取る)
case $DEV in /mnt/c/Users/*) OWNER=$(echo "$DEV" | cut -d/ -f5) ;; *) OWNER= ;; esac
PRIVATE="192[.]168[.]${OWNER:+|$OWNER}"
# さらに調べる言葉 (メールアドレス・本名など)。キットに入らない場所に、1 行に 1 つの正規表現で書いておく (2026-12-03)
if [ -f "$HOME/.cx-private-words" ]; then
  while read -r w; do [ -n "$w" ] && PRIVATE="$PRIVATE|$w"; done < <(grep -v '^#' "$HOME/.cx-private-words")
fi
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }

# ---------------------------------------------------------------- 材料の確認
KREL=$(cat "$KO/kernel.release")
for f in bzImage config "modules/lib/modules/$KREL/modules.dep"; do
  [ -f "$KO/$f" ] || { echo "先に 80_build_pc_kernel.sh を実行してください ($KO/$f が無い)"; exit 1; }
done
for f in "${MESA_FILES[@]}"; do [ -f "$GO/$f" ] || { echo "先に 85_build_pc_mesa.sh を実行してください ($GO/$f が無い)"; exit 1; }; done
for f in "${TOOL_FILES[@]}"; do [ -f "$TO/$f" ] || { echo "先に 86_build_pc_tools.sh を実行してください ($TO/$f が無い)"; exit 1; }; done
for f in "${TOP[@]}"; do [ -f "$SRC/$f" ] || { echo "$SRC/$f が無い"; exit 1; }; done

T=$KIT.tmp
rm -rf "$T"; mkdir -p "$T/prebuilt/kernel" "$T/prebuilt/mesa/svga" "$T/prebuilt/tools" "$T/scripts"

# ---------------------------------------------------------------- prebuilt/
step "prebuilt/kernel ($KREL)"
cp "$KO/bzImage" "$KO/kernel.release" "$KO/config" "$T/prebuilt/kernel/"
rsync -a --exclude="/lib/modules/*/build" --exclude="/lib/modules/*/source" "$KO/modules/" "$T/prebuilt/kernel/modules/"
step "prebuilt/mesa"
for f in "${MESA_FILES[@]}"; do cp -p "$GO/$f" "$T/prebuilt/mesa/$f"; done
step "prebuilt/tools"
for f in "${TOOL_FILES[@]}"; do cp -p "$TO/$f" "$T/prebuilt/tools/$f"; done

# ---------------------------------------------------------------- scripts/
step "scripts/"
for f in "${TOP[@]}"; do cp "$SRC/$f" "$T/scripts/$f"; done
# pc/: PC 版の部品のソース・設定・インストーラー・カーネルと Mesa の修正。x86/: Android の中の自作の部品
# (除くもの: 開発の PC だけで使うもの (ISO の差し替え)・利用者の仮想マシンにつなぐ試験)
rsync -a --exclude=/pc/swap_iso.ps1 --exclude=/x86/test/ --exclude=__pycache__ "$SRC/pc" "$SRC/x86" "$T/scripts/"
find "$T/scripts" -type d -exec chmod 0755 {} +
find "$T/scripts" -type f -exec chmod 0644 {} +
printf '%s\n' '#!/usr/bin/env bash' \
  '# キットの入口: bash assemble.sh <OTA の zip> [ISO の置き場所]   (説明は scripts/90_assemble.sh の先頭)' \
  'exec bash "$(dirname "$(readlink -f "$0")")/scripts/90_assemble.sh" "$@"' > "$T/assemble.sh"
chmod 0755 "$T/assemble.sh"
grep -rlIF "$DEV" "$T/scripts" | xargs -r sed -i "s|$DEV|$KIT/scripts|g"
if grep -rnIiE "$PRIVATE" "$T"; then echo "持ち主の情報が残っている (上の行)"; exit 1; fi
# ビルド済みの部品 (バイナリ) に、この PC の名前・利用者名・Windows 側のパスが入っていないか
# (カーネルの版の文字列には、ビルドしたホストの名前が入る。80 は KBUILD_BUILD_HOST で固定している)
if grep -rlaiE "$(hostname)${OWNER:+|$OWNER}|/mnt/c/" "$T/prebuilt"; then
  echo "ビルド済みの部品に、この PC の名前などが入っている (上のファイル)"; exit 1
fi
# kheaders.ko はカーネルのヘッダー (ビルドしたホストの名前の入る compile.h を含む) を xz で圧縮して持つので、中も調べる
python3 -I - "$T/prebuilt/kernel/modules/lib/modules/$KREL/kernel/kernel/kheaders.ko" "$(hostname)" "$OWNER" <<'EOF'
import lzma, os, sys
path, words = sys.argv[1], [w.lower().encode() for w in sys.argv[2:] if w]
if os.path.exists(path):
    d = open(path, 'rb').read()
    data = lzma.LZMADecompressor().decompress(d[d.find(b'\xfd7zXZ\x00'):]).lower()
    bad = [w.decode() for w in words + [b'/mnt/c/'] if w in data]
    if bad:
        sys.exit(f'kheaders.ko の中に {bad} が入っている')
EOF

# ---------------------------------------------------------------- BUILDINFO.txt と MANIFEST.sha256
step "目録"
COMMIT=$(sed -n 's/^COMMIT=\([0-9a-f]*\).*/\1/p' "$SRC/80_build_pc_kernel.sh")
MESA_VER=$(sed -n 's/^MESA_VER=//p' "$SRC/85_build_pc_mesa.sh")
CERT=$(openssl x509 -in "$KEYS/app.x509.pem" -noout -fingerprint -sha256 | sed 's/.*=//')
cat > "$T/BUILDINFO.txt" <<EOF
ColorOS x86_64 Kit $(date '+%Y%m%d-%H%M')
Firmware: full OTA zips of ColorOS 16 (Android 16). Tested: CPH2841_16.0.10.500(EX01) (OPPO Find X9 Ultra)

Prebuilt parts (prebuilt/) and their sources
  kernel/  Linux $KREL   GPL-2.0-only
           Android Common Kernel android16-6.12 (https://android.googlesource.com/kernel/common) at $COMMIT
           with the changes in scripts/pc/kernel/ (patch_kernel.py) and the configuration (coloros_pc.config, distcfg.py).
           The configuration used is prebuilt/kernel/config. How it is built: scripts/80_build_pc_kernel.sh
  mesa/    Mesa $MESA_VER (https://archive.mesa3d.org/)   MIT and others (Mesa's docs/license.rst)
           with the changes in scripts/pc/mesa/. How it is built: scripts/85_build_pc_mesa.sh (Android NDK r28c)
  tools/   this project's own code (scripts/pc/*.c, scripts/pc/app, scripts/pc/linuxapp, scripts/x86/java)
           How it is built: scripts/86_build_pc_tools.sh (Android NDK r28c, Android SDK build-tools 36, D8 from R8 8.13.25)
           App signing certificate (SHA-256): $CERT

Usage (as root on WSL or another Linux): bash assemble.sh <OTA zip> [ISO path]
  The work folder is /root/coloros. See the top of scripts/90_assemble.sh. On Windows, use the release zip (Start.cmd)

Made or downloaded during the build (not in this kit; versions, sizes and SHA-256 of downloads: scripts/pc/kit/inputs.txt)
  supplied by you      : the ColorOS OTA zip (its images are read straight from the zip with AOSP's ota_extractor)
  made from the OTA    : libcolorosx86.so (72), the merged ColorOS + AOSP images (70), the boot animation (73)
  downloaded (Google)  : AOSP x86_64 Cuttlefish images and otatools (ci.android.com)
                         ARM translation (74) and Google apps (88) from Android emulator images (Android SDK License)
  downloaded (other)   : the Linux part (87: Debian, Ubuntu or Arch Linux from their mirrors, or none),
                         linux-firmware and wireless-regdb (81, kernel.org),
                         SOF (81, github.com), installer tools and GRUB (82, Ubuntu packages)
EOF
( cd "$T" && find . -type f ! -name MANIFEST.sha256 -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum ) > "$T/MANIFEST.sha256"
step "  $(wc -l < "$T/MANIFEST.sha256") ファイル、$(du -sh "$T" | cut -f1)"

# ---------------------------------------------------------------- 点検 (ColorOS・Google の部品と同じファイル・行が無いか)
if [ "${AUDIT:-1}" = 1 ]; then
  step "点検 (audit.sh)"
  bash "$SRC/pc/kit/audit.sh" "$T" || { echo "点検で一致が見つかった。キットは $T に残した"; exit 1; }
fi
rm -rf "$KIT"; mv "$T" "$KIT"
step "OK -> $KIT"
