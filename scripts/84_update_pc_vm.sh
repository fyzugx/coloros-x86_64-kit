#!/usr/bin/env bash
# 試験用の仮想 PC (83_test_pc_vm.sh) にインストール済みのディスクを、作り直したイメージ (/root/coloros/pc/out) で
# 上書きする (ISO からのインストールをやり直さずに試すため)。仮想 PC を止めてから使う。
#   bash /root/coloros/update_pc_vm.sh            起動用のファイル (カーネル・ramdisk・起動設定・GRUB) と super を書き換える
#   SUPER=0 bash /root/coloros/update_pc_vm.sh    super は書き換えない (カーネル・ramdisk・起動設定だけのとき)
#   EXTRA='androidboot.x = "y"' ...               起動設定に足す行 (試しに変えたいとき)
set -euo pipefail
OUT=/root/coloros/pc/out
T=/root/coloros/pc/vm
GR=/root/coloros/pc/isowork/tree/coloros/payload
[ -f "$T/qemu.pid" ] && kill -0 "$(cat "$T/qemu.pid")" 2>/dev/null && { echo "先に仮想 PC を止めてください (test_pc_vm.sh stop)"; exit 1; }
L=$(losetup -P -f --show "$T/disk.raw")
trap 'umount /root/coloros/pc/mnt_esp 2>/dev/null || true; losetup -d "$L"' EXIT
sleep 1
[ -b "${L}p12" ] || { echo "インストール済みのディスクではない"; exit 1; }
if [ "${SUPER:-1}" = 1 ]; then
  echo "super を書き換え"; "$OUT/cxtool" unsparse "${L}p12" "$OUT/super.img"
fi
E=/root/coloros/pc/mnt_esp; mkdir -p "$E"; mount "${L}p1" "$E"
cp "$OUT/kernel" "$OUT/vendor_ramdisk.img" "$OUT/ramdisk.img" "$E/coloros/"
[ -f "$GR/grub.cfg" ] && cp "$GR/grub.cfg" "$E/coloros/grub.cfg"
# GRUB が起動時の画面の解像度を覚えるファイル (1024 バイト。インストーラーが作る。古いインストールには無い)
[ -f "$E/coloros/grubenv" ] || { printf '# GRUB Environment Block\n'; head -c 999 /dev/zero | tr '\0' '#'; } > "$E/coloros/grubenv"
[ -f "$GR/BOOTX64.EFI" ] && cp "$GR/BOOTX64.EFI" "$E/EFI/BOOT/BOOTX64.EFI"
# 起動設定: インストール時の値 (install.txt) で、新しいひな形を埋め直す
. <(tr ' ' '\n' < "$E/coloros/install.txt" | grep '=')
W=${screen%x*} H=${screen#*x}
PANEL=ORIENTATION_0 ROT=0; CHARS=nosdcard
[ "$ui" = tablet ] && CHARS=tablet && [ "$W" -gt "$H" ] && PANEL=ORIENTATION_270 ROT=1
sed -e "s/@SERIAL@/$serial/" -e "s/@UI@/$ui/" -e "s/@CHARS@/$CHARS/" -e "s/@PANEL@/$PANEL/" -e "s/@ROT@/$ROT/" \
    -e "s/@W@/$W/" -e "s/@H@/$H/" -e "s/@DPI@/$dpi/g" "$OUT/bootconfig.txt" > "$E/coloros/bootconfig.txt"
[ -n "${EXTRA:-}" ] && echo "$EXTRA" >> "$E/coloros/bootconfig.txt"
"$OUT/cxtool" bootconfig "$E/coloros/bootconfig.txt" "$E/coloros/bootconfig.img"
sed -e 's/^androidboot.coloros_x86.console = .*/androidboot.coloros_x86.console = "on"/' \
    -e '$a androidboot.console = "ttyS0"' "$E/coloros/bootconfig.txt" > "$E/coloros/bootconfig_debug.txt"
"$OUT/cxtool" bootconfig "$E/coloros/bootconfig_debug.txt" "$E/coloros/bootconfig_debug.img"
echo "updated: $(ls "$E/coloros" | tr '\n' ' ')"
