#!/usr/bin/env bash
# キットに入れるもの (ビルド済みの部品・スクリプト) を、配れない物と照らし合わせる (audit.py)。
# 配れない物: ColorOS のイメージ (00_mount_images.sh でマウントしたもの)・Google のイメージから取り出した部品
# 配れる元  : AOSP (Cuttlefish) のイメージ。ここにもある一致は数えない
# 使い方 (WSL 内):
#   bash /root/cxkit/scripts/pc/kit/audit.sh            キットに入れる予定のもの (ビルドの出力・scripts/)
#   bash /root/cxkit/scripts/pc/kit/audit.sh <キット>   作ったキットの木を丸ごと (make_kit.sh が最後に動かす)
set -uo pipefail
C=/root/coloros; M=$C/mnt
S=$(cd "$(dirname "$0")/../.." && pwd)          # scripts/
bash <(tr -d '\r' < "$S/00_mount_images.sh") > /dev/null
args=()
for p in system system_ext product odm vendor my_product my_stock my_manifest my_region my_heytap my_carrier my_engineering my_bigball; do
  args+=("forbid:$M/$p")
done
args+=("forbid:$C/pc/gapps/out" "forbid:$C/x86build/ndk_translation")
for p in x86_system x86_system_ext x86_product x86_vendor x86_odm cf_system cf_system_ext cf_product cf_vendor cf_odm; do
  mountpoint -q "$M/$p" && args+=("allow:$M/$p")
done
D=
if [ $# -ge 1 ]; then
  args+=("check:$1" "text:$1")
else
  # the Linux parts built on this PC (87; one tree per distribution)
  D=
  for e in "$C"/pc/linux_out/linux-*.erofs; do
    [ -f "$e" ] || continue
    d=/tmp/cxkit_audit/$(basename "$e" .erofs); mkdir -p "$d"
    mountpoint -q "$d" || mount -t erofs -o loop,ro "$e" "$d"
    D="$D $d"; args+=("check:$d")
  done
  args+=("check:$C/pc/kernel_out" "check:$C/gpu/out" "check:$C/pc/tools_out" "check:$C/x86build/libs" "check:$S")
  args+=("text:$S")
fi
args+=("ok:$S/pc/kit/audit_ok.txt")
python3 -I "$S/pc/kit/audit.py" "${args[@]}"
rc=$?
for d in $D; do umount "$d" 2>/dev/null; done
exit $rc
