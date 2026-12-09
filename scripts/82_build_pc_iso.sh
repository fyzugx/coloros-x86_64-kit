#!/usr/bin/env bash
# インストール用の ISO を作る (USB メモリに書いても、DVD や仮想マシンの CD として使っても起動する。UEFI 用)。
#   入力: /root/coloros/pc/out (81_build_pc_images.sh)
#   出力: /root/coloros/pc/ColorOS16_x86_64_installer.iso
#   中身: /boot/grub/grub.cfg (起動メニュー)、/coloros/kernel、/coloros/installer.img (インストーラー)、
#         /coloros/payload/* (ディスクに書くもの。super.img は 4 GB の上限に当たらないように 1 GiB ごとに分ける)
# 個人の実験用。ColorOS のファームウェアを含むので配布しない。
# 使い方 (WSL 内): bash /root/coloros/build_pc_iso.sh
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
OUT=/root/coloros/pc/out
W=/root/coloros/pc/isowork
I=$W/tree
R=$W/initrd
ISO=/root/coloros/pc/ColorOS16_x86_64_installer.iso
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }
crlf() { tr -d '\r' < "$1"; }

[ -f "$OUT/super.img" ] || { echo "先に build_pc_images.sh を実行してください"; exit 1; }
rm -rf "$W"; mkdir -p "$I/boot/grub" "$I/coloros/payload" "$R"

# ---------------------------------------------------------------- インストーラー (initrd)
step "インストーラー"
mkdir -p "$R"/{bin,sbin,etc,proc,sys,dev,tmp,mnt}
cp /bin/busybox "$R/bin/busybox"
file -L "$R/bin/busybox" | grep -q "statically linked" || { echo "busybox が静的リンクでない (busybox-static を入れる)"; exit 1; }
cp "$OUT/cxtool" "$R/bin/cxtool"
copy_dyn() {  # 動的リンクのプログラムを、使うライブラリと一緒に入れる
  install -D -m 0755 "$1" "$R/$2"
  ldd "$1" | grep -o '/[^ ]*' | while read -r lib; do
    [ -f "$R$lib" ] || install -D -m 0755 "$(readlink -f "$lib")" "$R$lib"
  done
}
copy_dyn /usr/sbin/sgdisk sbin/sgdisk
copy_dyn /usr/bin/efibootmgr sbin/efibootmgr
copy_dyn /usr/sbin/mkfs.fat sbin/mkfs.fat
copy_dyn /usr/sbin/blkid sbin/blkid   # ディスクの中の一覧で、ファイルシステムの種類 (ntfs・BitLocker など) とラベルを出す
ln -s mkfs.fat "$R/sbin/mkfs.vfat"
install -m 0755 <(crlf "$S/pc/installer/init") "$R/init"
( cd "$R" && find . -mindepth 1 | LC_ALL=C sort | cpio -o -H newc -R root:root --reproducible --quiet ) | lz4 -l -9 -q > "$I/coloros/installer.img"
step "  installer.img $(( $(stat -c %s "$I/coloros/installer.img") / 1024 )) KiB"

# ---------------------------------------------------------------- インストール先の起動プログラム (GRUB, UEFI)
step "GRUB"
crlf "$S/pc/grub/embedded.cfg" > "$W/embedded.cfg"
grub-mkstandalone -O x86_64-efi -o "$I/coloros/payload/BOOTX64.EFI" \
  --modules="part_gpt part_msdos fat iso9660 regexp search search_fs_file all_video efi_gop gfxterm font linux echo test configfile sleep loadenv chain" \
  --fonts=unicode --locales= --themes= "boot/grub/grub.cfg=$W/embedded.cfg"
crlf "$S/pc/grub/disk.cfg" > "$I/coloros/payload/grub.cfg"
crlf "$S/pc/grub/iso.cfg" > "$I/boot/grub/grub.cfg"

# ---------------------------------------------------------------- ディスクに書くもの
step "payload"
cp "$OUT/kernel" "$I/coloros/kernel"
for f in vendor_ramdisk.img ramdisk.img vbmeta.img vbmeta_system.img vbmeta_system_dlkm.img vbmeta_vendor_dlkm.img \
         boot.img init_boot.img vendor_boot.img bootconfig.txt layout.txt; do
  cp "$OUT/$f" "$I/coloros/payload/$f"
done
split -b 1G -d -a 3 "$OUT/super.img" "$I/coloros/payload/super.img."
echo "ColorOS 16 x86_64 for PC, built $(date '+%Y-%m-%d %H:%M')" > "$I/coloros/coloros_x86.id"
# インストーラーが書き込む前に確かめる (壊れた USB メモリで、壊れたシステムを入れないように)
( cd "$I/coloros" && sha256sum kernel payload/* > SHA256SUMS )

# ---------------------------------------------------------------- ISO (BIOS と UEFI の両方から起動できる形。インストールは UEFI だけ)
step "ISO"
grub-mkrescue -o "$ISO" "$I" -volid COLOROS_X86 > "$W/mkrescue.log" 2>&1 || { tail -20 "$W/mkrescue.log"; exit 1; }
step "OK: $ISO ($(( $(stat -c %s "$ISO") / 1048576 )) MiB)"
