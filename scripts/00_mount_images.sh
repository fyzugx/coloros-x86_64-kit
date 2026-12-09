#!/usr/bin/env bash
# 展開した ColorOS / Cuttlefish のイメージを読み取り専用でマウントする（調査用・組み立て用）
# WSL が再起動するとマウントは消えるので、必要なときに毎回実行する
set -uo pipefail
M=/root/coloros/mnt
mkdir -p "$M"
mnt() {  # マウント先 イメージ (イメージが無ければ飛ばす。arm64 版 Cuttlefish は調査用で、組み立てには要らない)
  [ -f "$2" ] || return 0
  mkdir -p "$1"
  mountpoint -q "$1" || mount -t erofs -o loop,ro "$2" "$1"
}
for p in system system_ext product odm vendor my_product my_stock my_manifest my_region my_heytap my_carrier my_engineering my_bigball; do
  mnt "$M/$p" "/root/coloros/images/$p.img"
done
for p in vendor odm system system_ext product; do
  mnt "$M/cf_$p" "/root/coloros/cf/cfparts/${p}_a.img"
done
# x86_64 版 Cuttlefish (載せ替えの土台)
for p in system system_ext product vendor odm; do
  mnt "$M/x86_$p" "/root/coloros/cf/x86parts/${p}_a.img"
done
mount | grep -c " $M/" | xargs echo "mounted:"
