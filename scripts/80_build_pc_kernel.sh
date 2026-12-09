#!/usr/bin/env bash
# 実機の PC 用カーネルを作る (Android 16 の共通カーネル android16-6.12 + PC の部品)。
#   ソース : /root/coloros/pc/kernel (android.googlesource.com/kernel/common の android16-6.12)
#   設定   : gki_defconfig + Debian の設定のドライバーの分 (pc/kernel/distcfg.py) + scripts/pc/kernel/coloros_pc.config
#   修正   : scripts/pc/kernel/patch_kernel.py (ファームウェアの画面に Android の画面を出すための 2 か所・vmwgfx・
#            VMware のハイパーコールのレジスタ (QEMU で電源オフが panic の再起動になっていた。2026-11-29))
#   出力   : /root/coloros/pc/kernel_out/{bzImage,config,System.map,modules/lib/modules/<版>/...}
# 使い方 (WSL 内): bash /root/coloros/build_pc_kernel.sh      (JOBS=8 などで並列数を変えられる)
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
K=/root/coloros/pc/kernel
O=/root/coloros/pc/kbuild
OUT=/root/coloros/pc/kernel_out
COMMIT=ea915f171d487a49941fdd2526936841c36dd568   # 2026-11-26 の android16-6.12 (6.12.97)
JOBS="${JOBS:-$(nproc)}"
# Rust: Android 16 のカーネルの ashmem (共有メモリ。system_server が使う) は Rust で書かれている。
# ACK の指定 (build.config.constants の RUSTC_VERSION) と同じ 1.82.0 を rustup で入れておく (rust-src も)。bindgen は cargo install bindgen-cli --version 0.69.5 (Ubuntu の 0.66 は clang 18 で落ちる)
export PATH=/root/.cargo/bin:$PATH
rustup override set 1.82.0 --path "$K" > /dev/null 2>&1 || true
# ビルドした人とホストの名前は、カーネルの版の文字列 (uname -v・bzImage の先頭) に入る。この PC の名前を配らないように固定する
MK=(make -C "$K" O="$O" LLVM=1 LLVM_IAS=1 -j"$JOBS" KBUILD_BUILD_USER=builder KBUILD_BUILD_HOST=coloros-x86)
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }

if [ ! -d "$K/.git" ]; then
  step "ソースの取得"
  mkdir -p "$K"; git -C "$K" init -q
  git -C "$K" remote add origin https://android.googlesource.com/kernel/common
  git -C "$K" -c http.version=HTTP/1.1 fetch --depth 1 origin android16-6.12
fi
if [ "$(git -C "$K" rev-parse HEAD 2>/dev/null)" != "$COMMIT" ]; then
  git -C "$K" cat-file -e "$COMMIT" 2>/dev/null || git -C "$K" -c http.version=HTTP/1.1 fetch --depth 1 origin "$COMMIT"
  git -C "$K" checkout -q -f "$COMMIT"
fi
git -C "$K" checkout -q -f -- drivers/gpu/drm arch/x86/include/asm/vmware.h   # 修正は毎回、元のソースにかけ直す
step "修正"
python3 -I <(tr -d '\r' < "$S/pc/kernel/patch_kernel.py") "$K"

step "設定"
mkdir -p "$O"
"${MK[@]}" gki_defconfig >/dev/null
# 一般の Linux と同じくらいのドライバー (2026-11-28): Debian の同じ 6.12 のカーネル設定からドライバーの分だけを写す
# (scripts/pc/kernel/distcfg.py)。そのあと coloros_pc.config を重ねる (こちらが優先)
DEB=linux-config-6.12_6.12.117-1_amd64.deb
DC=/root/coloros/pc/distcfg
if [ ! -f "$DC/debian.config" ]; then
  mkdir -p "$DC"
  curl -sSfL -o "$DC/$DEB" "https://deb.debian.org/debian/pool/main/l/linux/$DEB"
  rm -rf "$DC/x"; dpkg-deb -x "$DC/$DEB" "$DC/x"
  xz -dc "$DC/x/usr/src/linux-config-6.12/config.amd64_none_amd64.xz" > "$DC/debian.config"
fi
python3 -I <(tr -d '\r' < "$S/pc/kernel/distcfg.py") "$K" "$O/.config" "$DC/debian.config" "$O/distro.config"
tr -d '\r' < "$S/pc/kernel/coloros_pc.config" > "$O/coloros_pc.config"
"$K/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$O/distro.config" "$O/coloros_pc.config" >/dev/null
"${MK[@]}" olddefconfig >/dev/null
# 起動に欠かせないものが組み込まれたかを確かめる (依存関係で外れていないか)
miss=0
for c in VT FRAMEBUFFER_CONSOLE DRM_SIMPLEDRM SYSFB_SIMPLEFB SATA_AHCI BLK_DEV_NVME VMD USB_XHCI_PCI USB_STORAGE \
         USB_HID HID_GENERIC I2C_HID_ACPI SERIO_I8042 KEYBOARD_ATKBD MOUSE_PS2 ISO9660_FS VFAT_FS EFI_STUB \
         DM_DEFAULT_KEY ANDROID_BINDER_IPC EROFS_FS F2FS_FS ZRAM BLK_DEV_LOOP PINCTRL_TIGERLAKE E1000E RUST ASHMEM DEVTMPFS DMABUF_HEAPS_SYSTEM \
         E1000 PCNET32 VMXNET3 8139CP E100 X86_PM_TIMER; do
  grep -q "^CONFIG_$c=y" "$O/.config" || { echo "  組み込まれていない: CONFIG_$c ($(grep "CONFIG_$c[= ]" "$O/.config" || echo 未定義))"; miss=1; }
done
# モジュールにするもの (依存関係で外れていないか。GPU・Wi-Fi・LAN の代表)
for c in DRM_AMDGPU DRM_I915 DRM_VMWGFX IWLMVM ATH11K_PCI ATH12K MT7921E RTW89_8852BE RTW88_8822CU RT2800USB BRCMFMAC R8169 AQTION USB_NET_RNDIS_HOST \
         BT_HCIBTUSB SND_SOC_SOF_TIGERLAKE SND_SOC_AMD_ACP6x HID_MULTITOUCH USB_VIDEO_CLASS IDEAPAD_LAPTOP THINKPAD_ACPI \
         ASUS_WMI HP_WMI HYPERV_STORAGE HYPERV_NET VBOXGUEST; do
  grep -qE "^CONFIG_$c=(m|y)" "$O/.config" || { echo "  入っていない: CONFIG_$c ($(grep "CONFIG_$c[= ]" "$O/.config" || echo 未定義))"; miss=1; }
done
[ "$miss" = 0 ] || exit 1
echo "  モジュール $(grep -c '=m$' "$O/.config") 個・組み込み $(grep -c '=y$' "$O/.config") 項目"
[ -z "${CONFIG_ONLY:-}" ] || exit 0   # CONFIG_ONLY=1: 設定を作って確かめるだけ

step "ビルド (並列 $JOBS)"
"${MK[@]}" bzImage modules > "$O/build.log" 2>&1 || { tail -40 "$O/build.log"; exit 1; }
KREL=$(cat "$O/include/config/kernel.release")
step "カーネル $KREL"
rm -rf "$OUT"; mkdir -p "$OUT/modules"
"${MK[@]}" INSTALL_MOD_PATH="$OUT/modules" INSTALL_MOD_STRIP=1 modules_install > "$O/modules_install.log" 2>&1
cp "$O/arch/x86/boot/bzImage" "$OUT/bzImage"
cp "$O/.config" "$OUT/config"
cp "$O/System.map" "$OUT/System.map"
echo "$KREL" > "$OUT/kernel.release"
step "OK: $OUT/bzImage ($(( $(stat -c %s "$OUT/bzImage") / 1048576 )) MiB), モジュール $(find "$OUT/modules" -name '*.ko' | wc -l) 個"
