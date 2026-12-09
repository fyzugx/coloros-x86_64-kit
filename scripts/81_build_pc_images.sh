#!/usr/bin/env bash
# 実機の PC 用のイメージ一式を作る。ColorOS x86 のイメージ (70_build_coloros_x86.sh) のうち、
# system / system_ext / product / my_* はそのまま使い、PC で違うところだけ作り直す。
#   kernel             : 80_build_pc_kernel.sh のカーネル
#   vendor             : 仮想端末の外 (ホスト) が要る HAL の APEX を除いたもの (ライト・oemlock・UWB・Thread・Bluetooth)。
#                        GPU 用に Mesa の Vulkan ドライバー (85_build_pc_mesa.sh) を足し、画面のメモリを確保する部品
#                        (minigbm。vendor の lib64 と gralloc の APEX) に実機の GPU のドライバー名を教える (pc/patch_minigbm.py)
#   vendor_ramdisk.img : 1 段目の ramdisk (仮想端末のカーネルのモジュールを除く。PC のカーネルは必要な部品を組み込み済み)
#   ramdisk.img        : 共通の ramdisk (init_boot のまま)
#   vendor_dlkm        : PC のカーネルのモジュール (Wi-Fi・音など)。起動時に vendor の dlkm_loader が読み込む
#                        (GPU のドライバーは除く。画面を出している GPU の分だけを coloros_x86_gpu.sh が読み込む)
#   odm                : PC 用の設定 (pc_build.prop・coloros_x86_pc.rc)・ファームウェア (Wi-Fi・GPU)・USB メモリの自動認識・
#                        cxtool・GPU を選ぶスクリプト (coloros_x86_gpu.sh) と確かめるプログラム (cxvkprobe)・
#                        画面の大きさ (拡大/縮小と描画の解像度。cxdisplay とアプリ「画面の大きさ」。86_build_pc_tools.sh)
#   super.img          : 上をまとめたもの (sparse)
#   bootconfig.txt     : 起動設定のひな形 (画面の大きさなどはインストーラーが埋める)
# 使い方 (WSL 内): bash /root/coloros/build_pc_images.sh
#
# ビルド済みの部品 (カーネル・Mesa・NDK で作る道具とアプリ) は、組み立てのキット (pc/kit/make_kit.sh) ならスクリプトの隣の
# prebuilt/ から、無ければこの PC でビルドした出力 (80・85・86) から読む。ここでは NDK・Rust・カーネルのソースを使わない
# (gcc で作る自作の小さな道具 (cxtool・cxbt) は、静的リンクの glibc を配らないように、ここで作る)
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
PRE=${PRE:-$( [ -d "$S/../prebuilt" ] && cd "$S/../prebuilt" && pwd || true )}
OT=/root/coloros/otatools/bin
XP=/root/coloros/cf/x86parts
IMG=/root/coloros/images
M=/root/coloros/mnt
B=/root/coloros/build_x86
XO=$B/out
KO=${PRE:+$PRE/kernel}; KO=${KO:-/root/coloros/pc/kernel_out}   # 80_build_pc_kernel.sh
FW_VER=20261124                                # kernel.org の linux-firmware の版
FWD=/root/coloros/pc/fw
FWZ=$FWD/lf-$FW_VER-zst                        # それを copy-firmware.sh --zstd で展開した木
REGDB_VER=2026.05.30                           # kernel.org の wireless-regdb の版
SOF_VER=2026.09.2                              # Intel の音の DSP のファームウェア (SOF) の版
GO=${PRE:+$PRE/mesa}; GO=${GO:-/root/coloros/gpu/out}           # 85_build_pc_mesa.sh
TO=${PRE:+$PRE/tools}; TO=${TO:-/root/coloros/pc/tools_out}     # 86_build_pc_tools.sh
KEYS=/root/coloros/pc/keys
P=/root/coloros/pc/build
OUT=/root/coloros/pc/out
# the my_* partitions of this firmware (the same as in 70_build_coloros_x86.sh)
MY_PARTS=()
for p in my_product my_engineering my_stock my_heytap my_carrier my_region my_bigball my_manifest; do
  if [ -f "$IMG/$p.img" ]; then MY_PARTS+=("$p"); fi
done
RS=(rsync -aH)
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }
# linux-firmware を取ってきて展開する (版ごとに 1 回だけ。約 650 MB をダウンロードし、zstd の木は約 1 GB)
fw_tree() {
  [ -f "$FWZ/.done" ] && return 0
  local tarball=$FWD/dl/linux-firmware-$FW_VER.tar.xz
  mkdir -p "$FWD/dl"
  if [ ! -f "$tarball" ]; then
    curl -sSfL -o "$tarball.part" "https://cdn.kernel.org/pub/linux/kernel/firmware/linux-firmware-$FW_VER.tar.xz"
    mv "$tarball.part" "$tarball"
  fi
  rm -rf "$FWD/src-$FW_VER" "$FWZ"; mkdir -p "$FWD/src-$FW_VER"
  tar -xf "$tarball" -C "$FWD/src-$FW_VER" --strip-components=1
  ( cd "$FWD/src-$FW_VER" && ./copy-firmware.sh --zstd "$FWZ" ) > "$FWD/copy-$FW_VER-zst.log" 2>&1
  touch "$FWZ/.done"
}

[ -f "$KO/bzImage" ] || { echo "先に build_pc_kernel.sh を実行してください"; exit 1; }
[ -f "$XO/super.img" ] && [ -d "$B/odm/src" ] || { echo "先に build_coloros_x86.sh を実行してください"; exit 1; }
for f in vulkan.radeon.so vulkan.intel.so cxvkprobe cxeglprobe svga/libEGL_mesa.so svga/libGLESv1_CM_mesa.so \
         svga/libGLESv2_mesa.so svga/libgallium_dri.so; do
  [ -f "$GO/$f" ] || { echo "先に build_pc_mesa.sh を実行してください ($GO/$f が無い)"; exit 1; }
done
for f in cxdisplay CxDisplay.apk cxlinux CxLinux.apk cxlights cxmouse; do
  [ -f "$TO/$f" ] || { echo "先に build_pc_tools.sh を実行してください ($TO/$f が無い)"; exit 1; }
done
# Linux の部分 (87_build_pc_linux.sh)。CX_LINUX=debian (既定)・ubuntu・arch・none (入れない)。2026-12-03 から選べる
LINUX=${CX_LINUX:-debian}
LX=/root/coloros/pc/linux_out
case $LINUX in
none) ;;
debian|ubuntu|arch)
  [ -f "$LX/linux-$LINUX.erofs" ] && [ -f "$LX/linux-$LINUX.txt" ] \
    || { echo "先に CX_LINUX=$LINUX bash 87_build_pc_linux.sh を実行してください ($LX/linux-$LINUX.erofs が無い)"; exit 1; } ;;
*) echo "CX_LINUX=$LINUX は使えない (debian・ubuntu・arch・none)"; exit 1 ;;
esac
KREL=$(cat "$KO/kernel.release")
mountpoint -q "$M/x86_vendor" || mount -t erofs -o loop,ro "$XP/vendor_a.img" "$M/x86_vendor"
rm -rf "$P" "$OUT"; mkdir -p "$P" "$OUT"
step "ビルド済みの部品: ${PRE:-この PC のビルドの出力 (80・85・86)}"

# ================================================================ カーネルと ramdisk
step "kernel $KREL"
cp "$KO/bzImage" "$OUT/kernel"
step "vendor_ramdisk (仮想端末のモジュールを除く)"
mkdir -p "$P/vb/rd"
"$OT/unpack_bootimg" --boot_img "$XO/vendor_boot.img" --out "$P/vb" --format mkbootimg > "$P/vb/args.txt"
lz4 -dc "$P/vb/vendor_ramdisk00" | ( cd "$P/vb/rd" && cpio -idm --quiet )
[ -d "$P/vb/rd/first_stage_ramdisk" ] || { echo "vendor ramdisk の形が想定と違う"; exit 1; }
rm -rf "$P/vb/rd/lib/modules"
find "$P/vb/rd" -exec touch -h -d @1230768000 {} +   # 日時を固定 (作り直しても同じ中身になるように)
( cd "$P/vb/rd" && find . -mindepth 1 | LC_ALL=C sort | cpio -o -H newc -R root:root --reproducible --quiet ) | lz4 -l -12 --favor-decSpeed -q > "$OUT/vendor_ramdisk.img"
step "ramdisk (init_boot)"
"$OT/unpack_bootimg" --boot_img "$XO/init_boot.img" --out "$P/ib" > /dev/null
cp "$P/ib/ramdisk" "$OUT/ramdisk.img"

# ================================================================ vendor_dlkm (PC のカーネルのモジュール)
step "vendor_dlkm"
T=$P/vendor_dlkm; D=$P/depmod
mkdir -p "$T/lib/modules" "$D/lib/modules/$KREL"
VM=/root/coloros/pc/mnt_vendor_dlkm; mkdir -p "$VM"
mountpoint -q "$VM" || mount -t erofs -o loop,ro "$XP/vendor_dlkm_a.img" "$VM"
"${RS[@]}" "$VM/etc/" "$T/etc/"
umount "$VM"
# 1 つのディレクトリに平らに並べる (Android の modprobe は /vendor/lib/modules/<名前>.ko を探す)
find "$KO/modules/lib/modules/$KREL" -name '*.ko' -exec cp {} "$D/lib/modules/$KREL/" \;
depmod -b "$D" "$KREL"
cp "$D/lib/modules/$KREL"/*.ko "$T/lib/modules/"
sed -e 's|^\([^:]*\.ko\):|/vendor/lib/modules/\1:|' -e 's| \([^ ]*\.ko\)| /vendor/lib/modules/\1|g' \
  "$D/lib/modules/$KREL/modules.dep" > "$T/lib/modules/modules.dep"
cp "$D/lib/modules/$KREL/modules.softdep" "$T/lib/modules/modules.softdep"
# HD Audio: 制御部のドライバー (snd_hda_intel) はコーデックを見つけた時点でコーデックのドライバーが要り、無ければ
# 「Cannot probe codecs, giving up」で諦める。HD Audio の土台 (snd-hda-codec) は Android の共通カーネルでは組み込みで、
# 組み込みの土台はコーデックのドライバーをカーネルから読み込まない (hda_bind.c の request_codec_module は #ifdef MODULE)。
# 機器が見つかった順に読み込むと制御部が先になるので、制御部の前にコーデックのドライバーを全部読み込む
# (これまでは起動時に全部読み込んでいたのと同じ。SOF は自分でコーデックを読み込む (cxmodprobe))
echo "softdep snd_hda_intel pre: $( cd "$T/lib/modules" && ls snd-hda-codec-*.ko | sed 's/\.ko$//' | tr '\n' ' ')" \
  >> "$T/lib/modules/modules.softdep"
: > "$T/lib/modules/modules.blocklist"
# 2026-11-28 から、ドライバーは一般の Linux (Debian) と同じくらい入れる (約 2,800 個。80_build_pc_kernel.sh)。
# 全部を起動時に読み込むのはやめ、見つかった機器の分だけを読み込む:
#   - ueventd の modalias_handling (odm/etc/ueventd.rc): 機器が見つかると (起動時の一斉の確認も含めて)、その機器の
#     modalias に合うドライバーを /vendor/lib/modules の modules.alias から探して読み込む (一般の Linux の udev と同じ)
#   - vendor の dlkm_loader (modules.load): これまで起動時に全部読み込んでいた約 220 個 (pc/modules_core.txt) は、
#     念のため今までどおり起動時にも読み込む (確かめ済みの並び。1 つ失敗すると残りを読み込まないので、失敗しうるものは入れない)
# 自動では読み込ませないもの (modules.alias から消す):
#   - GPU (amdgpu・i915・xe・nouveau・vmwgfx): 読み込むとファームウェアの画面 (simpledrm) を引き取るので、画面を出している
#     GPU の分だけを、使えるかを確かめながら coloros_x86_gpu.sh が読み込む (名前で読むので alias は要らない)
#   - ウォッチドッグ (drivers/watchdog): 何かが開いたまま止まると PC が再起動する
#   - 一般の Linux でも読み込ませないもの: ビープ音 (pcspkr・snd_pcsp)・入力の記録 (evbug)・簡易版の USB キーボード/マウス
#     (usbhid と取り合う)・フロッピー (仮想マシンで探しに行って待たされる)・モデムの音
NOAUTO="amdgpu i915 xe nouveau vmwgfx pcspkr snd_pcsp evbug usbkbd usbmouse floppy snd_intel8x0m snd_aw2 garmin_gps"
NOAUTO="$NOAUTO $(find "$KO/modules/lib/modules/$KREL/kernel/drivers/watchdog" -name '*.ko' -printf '%f\n' 2>/dev/null | sed 's/\.ko$//; s/-/_/g' | tr '\n' ' ')"
awk -v drop="$NOAUTO" 'BEGIN { n = split(drop, a, " "); for (i = 1; i <= n; i++) skip[a[i]] = 1 }
  $1 == "alias" && ($3 in skip) { next } { print }' "$D/lib/modules/$KREL/modules.alias" > "$T/lib/modules/modules.alias"
( cd "$T/lib/modules" && ls *.ko ) | grep -v -E 'kunit|test|^dummy|kheaders|^zram|^ptp_kvm|^rust_binder|^(amdgpu|i915|xe|nouveau|vmwgfx)\.ko$' > "$P/modules.all"
tr -d '\r' < "$S/pc/modules_core.txt" | sed 's/$/.ko/' | grep -x -F -f - "$P/modules.all" > "$P/modules.core" || true
FIRST='^(snd|soundcore|ac97|cfg80211|mac80211|rfkill|libarc4|iwl|rtw|rtl|mt7|mt76|ath|brcm|bcma|rt2|mwifiex|mhi|qrtr|qmi|r8169|tg3|alx|atl1|atlantic|sky2|forcedeth|jme|ixgbe|usbnet|r815|cdc_|ax88|asix|aqc|rndis|ipheth|lan78xx|smsc|mii|mdio)'
{ grep -E "$FIRST" "$P/modules.core" || true
  grep -v -E "$FIRST" "$P/modules.core" || true
} > "$T/lib/modules/modules.load"
step "  モジュール $(ls "$T"/lib/modules/*.ko | wc -l) 個 (起動時に読み込む $(wc -l < "$T/lib/modules/modules.load") 個・ほかは機器が見つかったら。自動で読まないもの $(echo $NOAUTO | wc -w) 個)"

# ================================================================ odm (PC 用の設定とファームウェア)
step "odm"
T=$P/odm
"${RS[@]}" "$B/odm/src/" "$T/"
tr -d '\r' < "$S/pc/odm/pc_build.prop" >> "$T/etc/build.prop"
install -d "$T/etc/init" "$T/bin"
install -m 0644 <(tr -d '\r' < "$S/pc/odm/etc/init/coloros_x86_pc.rc") "$T/etc/init/coloros_x86_pc.rc"
# 機器が見つかったらドライバーを読み込む (上の vendor_dlkm の説明。/system/etc/ueventd.rc が /odm/etc/ueventd.rc を読む)
install -m 0644 <(tr -d '\r' < "$S/pc/odm/etc/ueventd.rc") "$T/etc/ueventd.rc"
tr -d '\r' < "$S/pc/cxtool.c" > "$P/cxtool.c"
gcc -O2 -static -Wall -Wextra -o "$P/cxtool" "$P/cxtool.c" 2>&1 | grep -v "statically linked" || true
strip "$P/cxtool"; install -m 0755 "$P/cxtool" "$T/bin/cxtool"; cp "$P/cxtool" "$OUT/cxtool"
# Bluetooth の橋渡し (PC の hci0 <-> Bluetooth HAL のシリアル。2026-11-28)
tr -d '\r' < "$S/pc/cxbt.c" > "$P/cxbt.c"
gcc -O2 -static -Wall -Wextra -o "$P/cxbt" "$P/cxbt.c" 2>&1 | grep -v "statically linked" || true
strip "$P/cxbt"; install -m 0755 "$P/cxbt" "$T/bin/cxbt"
# 画面の明るさ (ライトの HAL。PC の /sys/class/backlight に伝える。2026-11-28)。86_build_pc_tools.sh が NDK で作る
install -m 0755 "$TO/cxlights" "$T/bin/cxlights"
install -d "$T/etc/vintf/manifest"
install -m 0644 <(tr -d '\r' < "$S/pc/odm/etc/vintf/cxlights.xml") "$T/etc/vintf/manifest/cxlights.xml"
# GPU を選ぶスクリプトと、Vulkan ドライバーが使えるかを確かめるプログラム (85_build_pc_mesa.sh が NDK で作る)
install -m 0755 <(tr -d '\r' < "$S/pc/odm/bin/coloros_x86_gpu.sh") "$T/bin/coloros_x86_gpu.sh"
# カーネルがドライバーを必要としたときの modprobe (カーネルの CONFIG_MODPROBE_PATH。2026-11-28)
install -m 0755 <(tr -d '\r' < "$S/pc/odm/bin/cxmodprobe") "$T/bin/cxmodprobe"
# ColorOS のスマートサイドバーの取っ手の位置を直す (初回起動。coloros_x86_pc.rc の cx_sidebar)
install -m 0755 <(tr -d '\r' < "$S/pc/odm/bin/cxsidebar.sh") "$T/bin/cxsidebar.sh"
# 設定の「デバイス情報」のプロセッサーに PC の CPU の名前と数を出す (起動のたび。coloros_x86_pc.rc の post-fs-data。2026-11-29)
install -m 0755 <(tr -d '\r' < "$S/pc/odm/bin/cxcpuname.sh") "$T/bin/cxcpuname.sh"
# 仮想マシンの絶対位置のマウス (VMware の VMMouse・USB タブレット) を、Android がマウスとして扱える入力に直す
# (2026-11-28。coloros_x86_pc.rc の cx_mouse。86_build_pc_tools.sh が NDK で作る) と、その入力の設定 (IDC)
install -m 0755 "$TO/cxmouse" "$T/bin/cxmouse"
install -d "$T/usr/idc"
install -m 0644 <(tr -d '\r' < "$S/pc/odm/usr/idc/ColorOS_x86_Pointer.idc") "$T/usr/idc/ColorOS_x86_Pointer.idc"
install -m 0755 "$GO/cxvkprobe" "$T/bin/cxvkprobe"
install -m 0755 "$GO/cxeglprobe" "$T/bin/cxeglprobe"
# 画面の大きさ: 拡大/縮小と描画の解像度 (起動時の計算と常駐) と、その設定アプリ (odm のアプリはシステムのアプリになる)
install -m 0755 "$TO/cxdisplay" "$T/bin/cxdisplay"
install -d "$T/app/CxDisplay"
install -m 0644 "$TO/CxDisplay.apk" "$T/app/CxDisplay/CxDisplay.apk"
# Linux (chroot。2026-11-28): 中身 (87_build_pc_linux.sh)・始める/止める常駐プログラムとスクリプト・画面を映すアプリ。
# CX_LINUX=none のときは何も入れず、coloros_x86_pc.rc から常駐プログラム cx_linux を除く (2026-12-03)
if [ "$LINUX" = none ]; then
  step "  Linux: 入れない (CX_LINUX=none)"
  sed -i '/^ *start cx_linux$/d; /^# Linux (chroot) を始める・止める常駐プログラム/,/^$/d; /^service cx_linux /,/^$/d' \
    "$T/etc/init/coloros_x86_pc.rc"
  if grep -v '^ *#' "$T/etc/init/coloros_x86_pc.rc" | grep -q cx_linux; then
    echo "coloros_x86_pc.rc から cx_linux を除けなかった"; exit 1
  fi
else
  step "  Linux ($(sed -n 's/^name=//p' "$LX/linux-$LINUX.txt"))"
  install -m 0755 "$TO/cxlinux" "$T/bin/cxlinux"
  install -m 0755 <(tr -d '\r' < "$S/pc/odm/bin/cxlinux.sh") "$T/bin/cxlinux.sh"
  install -d "$T/app/CxLinux" "$T/linux" "$T/etc/default-permissions"
  install -m 0644 "$TO/CxLinux.apk" "$T/app/CxLinux/CxLinux.apk"
  # 通知の許可 (Linux の窓が開いている間の前面のサービスの通知)
  install -m 0644 <(tr -d '\r' < "$S/pc/odm/etc/default-permissions/cxlinux.xml") "$T/etc/default-permissions/cxlinux.xml"
  install -m 0644 "$LX/linux-$LINUX.erofs" "$T/linux/rootfs.erofs"
  install -m 0644 "$LX/linux-$LINUX.txt" "$T/linux/distro.txt"
fi
# USB メモリ・SD カードを Android の外部ストレージとして扱う (2 段目の fstab に足す)
for f in "$T"/etc/fstab.cf.*; do
  cat >> "$f" <<'FSTAB'
# --- ColorOS x86 PC: USB メモリと SD カード
/devices/*/usb*/*  auto  auto  defaults  voldmanaged=usb:auto
/devices/*/mmc*/*  auto  auto  defaults  voldmanaged=sdcard1:auto
FSTAB
done
# ファームウェア (Wi-Fi・有線 LAN・GPU)。2026-11-28 から kernel.org の linux-firmware の最新版を使う (それまでは
# Ubuntu 24.04 の 2024-03 版で、新しい Wi-Fi・GPU の分が無かった)。copy-firmware.sh で zstd に圧縮して展開した木から、
# 要る分だけを圧縮したまま (.zst) /odm/firmware に置く。カーネルが圧縮を戻しながら直接読む (GRUB の firmware_class.path)。
# 2026-11-28 から、入れたドライバーが名乗るファームウェア (modinfo の firmware) はすべて入れる (一般の Linux と同じ)。
# そのうえで、名乗らないことが多いもの (Bluetooth・音の DSP・ノートパソコンのスピーカーのアンプ・カメラ・センサー) を
# 型で足し、使わない大きなもの (NVIDIA の GPU (nouveau は読み込まない)・サーバー用の LAN・ARM の SoC) は除く
step "  ファームウェア (linux-firmware $FW_VER)"
fw_tree
FWT=$T/firmware; mkdir -p "$FWT"
tr -d '\r' < "$S/pc/fwselect.py" > "$P/fwselect.py"
ls "$D/lib/modules/$KREL"/*.ko | xargs modinfo -F firmware 2> /dev/null | sort -u > "$P/fw_wanted.txt"
FW_PATTERNS=(
  "@$P/fw_wanted.txt"
  # Bluetooth: Intel / Qualcomm / Realtek / MediaTek / Broadcom / Atheros の古いもの
  'intel/ibt-*' 'qca' 'rtl_bt' 'mediatek/BT_RAM_CODE_*' 'brcm/BCM*.hcd*' 'ar3k' 'ath3k-*'
  # 音: Intel の SOF・AVS (2019 年ごろからのノートパソコンの内蔵マイク・スピーカー)・AMD の SOF・スピーカーのアンプ
  # (Cirrus CS35L41 など・TI TAS2781)
  'intel/avs' 'intel/dsp_fw*' 'amd/sof*' 'cirrus' 'ti/audio' 'TAS2XXX*' 'tas2*'
  # カメラ (Intel IPU6・カメラのランプの制御 VSC)・センサーハブ (ISH)
  'intel/ipu' 'intel/vsc' 'intel/ish'
  # 除くもの
  '!nvidia' '!netronome' '!qed' '!liquidio' '!mellanox' '!cxgb4' '!bnx2x' '!ql2*' '!qcom' '!mrvl/prestera'
  '!dpaa2' '!intel/ice' '!qat_*' '!ti-connectivity'
  # Wi-Fi: Intel / Realtek / MediaTek / Broadcom (Cypress) / Qualcomm (Atheros) / Ralink / Marvell
  'iwlwifi-*' 'intel/iwlwifi'
  'rtw88' 'rtw89' 'rtlwifi'
  'mediatek/WIFI_*' 'mediatek/mt7*' 'mt7601u.bin*'
  'brcm/brcmfmac*' 'brcm/bcm43xx*' 'cypress'
  'ath10k' 'ath11k' 'ath12k' 'ath9k_htc' 'htc_*'
  'rt2*' 'rt3*' 'rt73.bin*'
  'mrvl/pcie*' 'mrvl/usb*'
  # 有線 LAN: Realtek・Broadcom (tg3)・Intel PRO/100
  'rtl_nic' 'tigon' 'e100'
  # GPU: AMD (amdgpu。古い世代の分は radeon/ にある)・Intel (i915・xe)
  'amdgpu' 'radeon' 'i915' 'xe'
)
python3 -I "$P/fwselect.py" "$FWZ" "$FWT" "${FW_PATTERNS[@]}"
# 無線の国ごとの決まり (wireless-regdb。linux-firmware には無いので、kernel.org の配布から圧縮せずに入れる。
# 2026-11-30 までは Ubuntu のパッケージ (同じ版) から写していた。regulatory.db と .p7s の中身は同じ)
if [ ! -f "$FWD/regdb-$REGDB_VER/.done" ]; then
  mkdir -p "$FWD/dl"
  if [ ! -f "$FWD/dl/wireless-regdb-$REGDB_VER.tar.xz" ]; then
    curl -sSfL -o "$FWD/dl/wireless-regdb-$REGDB_VER.tar.xz.part" \
      "https://mirrors.edge.kernel.org/pub/software/network/wireless-regdb/wireless-regdb-$REGDB_VER.tar.xz"
    mv "$FWD/dl/wireless-regdb-$REGDB_VER.tar.xz.part" "$FWD/dl/wireless-regdb-$REGDB_VER.tar.xz"
  fi
  rm -rf "$FWD/regdb-$REGDB_VER"; mkdir -p "$FWD/regdb-$REGDB_VER"
  tar -xJf "$FWD/dl/wireless-regdb-$REGDB_VER.tar.xz" -C "$FWD/regdb-$REGDB_VER" --strip-components=1
  touch "$FWD/regdb-$REGDB_VER/.done"
fi
install -m 0644 "$FWD/regdb-$REGDB_VER/regulatory.db" "$FWD/regdb-$REGDB_VER/regulatory.db.p7s" "$FWT/"
# Intel の音の DSP (SOF。2019 年ごろからのノートパソコンの内蔵マイク・スピーカー) のファームウェアは linux-firmware に無いので、
# SOF の公式の配布 (github.com/thesofproject/sof-bin) から入れる (install.sh と同じく sof* を intel/ に。2026-11-28)
if [ ! -f "$FWD/sof-$SOF_VER/.done" ]; then
  if [ ! -f "$FWD/dl/sof-bin-$SOF_VER.tar.gz" ]; then
    curl -sSfL -o "$FWD/dl/sof-bin-$SOF_VER.tar.gz.part" \
      "https://github.com/thesofproject/sof-bin/releases/download/v$SOF_VER/sof-bin-$SOF_VER.tar.gz"
    mv "$FWD/dl/sof-bin-$SOF_VER.tar.gz.part" "$FWD/dl/sof-bin-$SOF_VER.tar.gz"
  fi
  rm -rf "$FWD/sof-$SOF_VER"; mkdir -p "$FWD/sof-$SOF_VER"
  tar -xzf "$FWD/dl/sof-bin-$SOF_VER.tar.gz" -C "$FWD/sof-$SOF_VER" --strip-components=1
  touch "$FWD/sof-$SOF_VER/.done"
fi
mkdir -p "$FWT/intel"
cp -a "$FWD/sof-$SOF_VER"/sof "$FWD/sof-$SOF_VER"/sof-* "$FWT/intel/"
step "  ファームウェア $(du -sh "$FWT" | cut -f1) (GPU $(cd "$FWT" && du -shc amdgpu radeon i915 xe 2>/dev/null | tail -n 1 | cut -f1))"
# Google の部品 (x86_64。2026-11-28)。88_prepare_pc_gapps.sh が Google のエミュレーター用のイメージから取り出したもの。
# ColorOS の Google の部品 (my_product の arm64 版) は ARM 翻訳層の中で落ち、WebView は選ばれず、ログインの画面が開かなかった。
# /product の app・priv-app・etc/permissions は ColorOS の overlayfs (my_* を重ねる) なので、そのいちばん上の層に /odm/cxgapps を
# 足し、x86_64 版を見せる。ColorOS の arm64 版は、同じ名前の「消した印」(whiteout。overlayfs の 0:0 の文字デバイス) で隠す
step "  Google の部品 (x86_64)"
GA=/root/coloros/pc/gapps/out
[ -f "$GA/.done" ] || { echo "先に prepare_pc_gapps.sh を実行してください"; exit 1; }
install -d "$T/cxgapps"
cp -a "$GA/priv-app" "$GA/app" "$GA/permissions" "$T/cxgapps/"
for d in priv-app/GmsCore priv-app/Phonesky app/WebViewGoogle64 app/TrichromeLibrary64 app/Chrome64; do
  mknod "$T/cxgapps/$d" c 0 0
done
# WebView の候補の一覧を Google の WebView にする上書き (Google のエミュレーターのもの。odm の RRO として)
install -d "$T/overlay"
install -m 0644 "$GA/overlay/GoogleWebViewOverlay.apk" "$T/overlay/GoogleWebViewOverlay.apk"
python3 -I - "$T"/etc/fstab.cf.* <<'EOF'
import sys
ADD = {"/product/app": "/odm/cxgapps/app", "/product/priv-app": "/odm/cxgapps/priv-app",
       "/product/etc/permissions": "/odm/cxgapps/permissions"}
for path in sys.argv[1:]:
    out, n = [], 0
    for line in open(path):
        f = line.split()
        if len(f) >= 4 and f[0] == "overlay-overlay" and f[1] in ADD and ADD[f[1]] not in line:
            line = line.replace("lowerdir=", "lowerdir=" + ADD[f[1]] + ":", 1)
            n += 1
        out.append(line)
    if n != len(ADD):
        sys.exit(f"{path}: changed {n} overlay lines (expected {len(ADD)})")
    open(path, "w").write("".join(out))
print("  fstab: /product の app・priv-app・etc/permissions のいちばん上に /odm/cxgapps を重ねた")
EOF

# ================================================================ vendor (PC 用)
# 仮想端末の外 (ホスト) とつながないと動かない HAL を、APEX ごと外す。宣言 (VINTF) があるのに動かない HAL は、
# 落ちては起動し直すうえ、system_server がその HAL を待ち続けて起動が進まなくなる (ライトなど)
#   light (ホストに状態を送る) / oemlock (/dev/hvc10) / uwb (/dev/hvc9) / threadnetwork (ホストの仮想ネットワーク) /
#   (bt (ホストの仮想 Bluetooth にシリアルでつなぐ) は 2026-11-28 から残す。シリアルの代わりに cxbt が PC の hci0 につなぐ)
step "vendor (ホスト前提の HAL を外す)"
T=$P/vendor
# vendor にファイルケーパビリティは無いので xattr は写さない
"$OT/fsck.erofs" --extract="$T" --preserve "$XP/vendor_a.img" > /dev/null
for a in com.google.cf.light com.google.cf.oemlock com.android.hardware.uwb com.android.hardware.threadnetwork; do
  [ -f "$T/apex/$a.apex" ] || { echo "  vendor に $a.apex が無い"; exit 1; }
  rm -f "$T/apex/$a.apex"
done
# GPU: Mesa の Vulkan ドライバー (AMD: radeon・Intel: intel)。Android の Vulkan の読み込み部分は ro.hardware.vulkan の
# 名前を、仮想端末の Vulkan の APEX に無ければ /vendor/lib64/hw から読む (coloros_x86_gpu.sh が名前を決める)
step "  GPU (Mesa の Vulkan ドライバー・VMware 用の OpenGL ES・minigbm に GPU の名前を教える)"
install -m 0644 "$GO/vulkan.radeon.so" "$GO/vulkan.intel.so" "$T/lib64/hw/"
# VMware・VirtualBox の仮想 GPU: Mesa の EGL と OpenGL ES (svga)。ro.hardware.egl=mesa のとき Android の GL になる
install -d "$T/lib64/egl"
install -m 0644 "$GO/svga/libEGL_mesa.so" "$GO/svga/libGLESv1_CM_mesa.so" "$GO/svga/libGLESv2_mesa.so" "$T/lib64/egl/"
install -m 0644 "$GO/svga/libgallium_dri.so" "$T/lib64/"
tr -d '\r' < "$S/pc/patch_minigbm.py" > "$P/patch_minigbm.py"
python3 -I "$P/patch_minigbm.py" lib "$T/lib64/libminigbm_gralloc.so"
# gralloc の APEX は中身を書き換えるので署名し直す。鍵はこの実験用に作ったもの (WSL の中だけに置く)
if [ ! -f "$KEYS/apex.pk8" ]; then
  mkdir -p "$KEYS"
  openssl req -x509 -newkey rsa:4096 -nodes -days 36500 -subj "/CN=ColorOS x86 PC test key" \
    -keyout "$KEYS/apex.pem" -out "$KEYS/apex.x509.pem" 2> /dev/null
  openssl pkcs8 -topk8 -inform PEM -outform DER -nocrypt -in "$KEYS/apex.pem" -out "$KEYS/apex.pk8"
fi
A=$T/apex/com.google.cf.gralloc.apex
python3 -I "$P/patch_minigbm.py" apex "$A" "$P/gralloc.apex" "$P/gralloc_apex" "$OT/avbtool" \
  "$KEYS/apex.pem" "$KEYS/apex.x509.pem" "$KEYS/apex.pk8" /root/coloros/otatools/framework/signapk.jar /root/coloros/otatools/lib64
install -m 0644 "$P/gralloc.apex" "$A"
# 電池: ノートパソコンでは本物の電池 (/sys/class/power_supply) を使い、電池の無い PC では仮想の電池を満充電にする
# (仮想端末の電池の HAL は「充電中の 85%」に固定している。pc/patch_health.py。2026-11-28)
tr -d '\r' < "$S/pc/patch_health.py" > "$P/patch_health.py"
A=$T/apex/com.google.cf.health.apex
python3 -I "$P/patch_health.py" "$A" "$P/health.apex" "$P/health_apex" "$OT/avbtool" \
  "$KEYS/apex.pem" "$KEYS/apex.x509.pem" "$KEYS/apex.pk8" /root/coloros/otatools/framework/signapk.jar /root/coloros/otatools/lib64
install -m 0644 "$P/health.apex" "$A"
# Vulkan ドライバーは各アプリのプロセスに読み込まれる (SELinux の種類を、ほかの同じ種類の部品に合わせる)
printf '%s\n' '/vendor/lib64/hw/vulkan\.radeon\.so  u:object_r:same_process_hal_file:s0' \
  '/vendor/lib64/hw/vulkan\.intel\.so  u:object_r:same_process_hal_file:s0' \
  '/vendor/lib64/egl/lib(EGL|GLESv1_CM|GLESv2)_mesa\.so  u:object_r:same_process_hal_file:s0' \
  '/vendor/lib64/libgallium_dri\.so  u:object_r:same_process_hal_file:s0' > "$P/fc_vendor_gpu.txt"

# ================================================================ ファイルシステムイメージ
FC=$M/system/system/etc/selinux/plat_file_contexts
mkimg() {  # 名前 マウント先 元ツリー file_contexts...
  local name=$1 mp=$2 src=$3 f; shift 3
  : > "$P/fc_$name.txt"
  for f in "$@"; do [ -f "$f" ] && cat "$f" >> "$P/fc_$name.txt"; done
  "$OT/mkfs.erofs" -zlz4 --mount-point="$mp" --file-contexts="$P/fc_$name.txt" -T 1230768000 \
    "$P/$name.img" "$src" > "$P/mkfs_$name.log" 2>&1 || { tail -20 "$P/mkfs_$name.log"; exit 1; }
  step "  $name.img $(( $(stat -c %s "$P/$name.img") / 1048576 )) MiB"
}
mkimg odm /odm "$P/odm" "$FC" "$M/x86_vendor/etc/selinux/vendor_file_contexts" "$P/odm/etc/selinux/odm_file_contexts"
mkimg vendor_dlkm /vendor_dlkm "$P/vendor_dlkm" "$FC" "$M/x86_vendor/etc/selinux/vendor_file_contexts"
mkimg vendor /vendor "$P/vendor" "$FC" "$M/x86_vendor/etc/selinux/vendor_file_contexts" "$P/fc_vendor_gpu.txt"

# ================================================================ super (70_build_coloros_x86.sh と同じ並び)
step "super"
declare -A SRC=(
  [system]="$XO/system.img" [system_ext]="$XO/system_ext.img" [product]="$XO/product.img"
  [vendor]="$P/vendor.img" [odm]="$P/odm.img"
  [system_dlkm]="$XP/system_dlkm_a.img" [vendor_dlkm]="$P/vendor_dlkm.img" [odm_dlkm]="$XP/odm_dlkm_a.img"
)
for p in "${MY_PARTS[@]}"; do SRC[$p]="$IMG/$p.img"; done
total=0; part_args=()
for p in "${!SRC[@]}"; do
  sz=$(stat -c %s "${SRC[$p]}"); sz=$(( (sz + 4095) / 4096 * 4096 )); total=$((total + sz))
  part_args+=( --partition "${p}_a:readonly:${sz}:google_dynamic_partitions_a" --image "${p}_a=${SRC[$p]}" )
  part_args+=( --partition "${p}_b:readonly:0:google_dynamic_partitions_b" )
done
GROUP=$(( total + 256 * 1024 * 1024 ))
# super の大きさ (lpmake の --device。中身 + 256 MiB の余り + メタデータ分)。1 MiB 単位。
# インストーラーは新しく入れるときの super の領域をこれより 4 GiB 大きく取る (layout.txt の super_part)。アップデート
# (データを残して入れ替え) では、今のディスクの super の領域がこの大きさ以上なら入る。2026-11-29 昼までの ISO は
# 中身 + 768 MiB ちょうどの領域を作っていたので、そのディスクも、中身が 700 MiB ほど増えるまではアップデートできる
DEVICE=$(( (GROUP + 64 * 1024 * 1024 + 1048575) / 1048576 * 1048576 ))
"$OT/lpmake" --metadata-size 65536 --super-name super --metadata-slots 3 --virtual-ab \
  --device "super:${DEVICE}" --group "google_dynamic_partitions_a:${GROUP}" --group "google_dynamic_partitions_b:0" \
  "${part_args[@]}" --sparse --output "$OUT/super.img" > "$P/lpmake.log" 2>&1 || { tail -20 "$P/lpmake.log"; exit 1; }

# ================================================================ そのほか
for f in vbmeta.img vbmeta_system.img vbmeta_system_dlkm.img vbmeta_vendor_dlkm.img boot.img init_boot.img vendor_boot.img; do
  cp -f "$XO/$f" "$OUT/$f"
done
# 起動設定のひな形。boot_devices は PCI の 0 番のバスのすべての場所 (ディスクがどこにつながっていても
# /dev/block/by-name/super などが作られるように)
{
  tr -d '\r' < "$S/pc/bootconfig.txt"
  printf 'androidboot.boot_devices = '
  for d in $(seq 0 31); do for f in $(seq 0 7); do printf '"pci0000:00/0000:00:%02x.%x"' "$d" "$f"; [ "$d$f" = 317 ] || printf ', '; done; done
  echo
} > "$OUT/bootconfig.txt"
"$OUT/cxtool" bootconfig "$OUT/bootconfig.txt" "$P/bootconfig.check.img"   # 形の確認 (大きさの上限など)
cat > "$OUT/layout.txt" <<EOF
# ColorOS x86 PC のディスクの並び (インストーラーが読む。大きさは MiB)
# super: super.img の大きさ (アップデートには、ディスクの super の領域がこれ以上要る)
# super_part: 新しく入れるときに作る super の領域 (後のアップデートで中身が増えても入るように 4 GiB 多い)
super=$(( DEVICE / 1048576 ))
super_part=$(( DEVICE / 1048576 + 4096 ))
kernel='$KREL'
built='$(date '+%Y-%m-%d %H:%M')'
EOF
ls -la "$OUT"
step "BUILD OK -> $OUT"
