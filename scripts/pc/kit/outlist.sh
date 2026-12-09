#!/usr/bin/env bash
# 組み立てた PC 用のイメージ一式 (81 の出力。既定は /root/coloros/pc/out) の中身の一覧を作る。
# 組み立てのやり方を変えたとき、前と中身が同じかを確かめるため (diff -r で比べる)。
#   super.img の各パーティション: imglist.py の一覧 (ファイルごとの SHA-256・持ち主・SELinux のラベル)
#   ほかのファイル: SHA-256 (layout.txt の built= の行は日時なので除く)
# 使い方 (WSL 内): bash outlist.sh <出力先のディレクトリ> [イメージ一式のディレクトリ]
#   作業に super.img を展開した大きさ (約 10 GB) の 2 倍の空きを使う (終わったら消す)
set -euo pipefail
DST=$1
OUT=${2:-/root/coloros/pc/out}
OT=/root/coloros/otatools/bin
K=$(cd "$(dirname "$0")" && pwd)
W=/root/coloros/pc/outlist_work
rm -rf "$W" "$DST"; mkdir -p "$W/parts" "$W/m" "$DST"
trap 'mountpoint -q "$W/m" && umount "$W/m"; rm -rf "$W"' EXIT

( cd "$OUT" && for f in *; do
    [ "$f" = super.img ] && continue
    if [ "$f" = layout.txt ]; then grep -v '^built=' "$f" | sha256sum | sed "s|-\$|$f (built= を除く)|"
    else sha256sum "$f"; fi
  done ) > "$DST/files.sha256"
"$OT/simg2img" "$OUT/super.img" "$W/super.raw"
"$OT/lpunpack" "$W/super.raw" "$W/parts/" > /dev/null
rm -f "$W/super.raw"
for img in "$W"/parts/*.img; do
  n=$(basename "$img" .img)
  [ -s "$img" ] || continue
  if mount -t erofs -o loop,ro "$img" "$W/m" 2> /dev/null; then
    python3 -I "$K/imglist.py" "$W/m" > "$DST/$n.tsv"
    umount "$W/m"
  else
    sha256sum "$img" | sed "s|$W/parts/||" > "$DST/$n.sha256"
  fi
  echo "  $n: $(cat "$DST/$n".* | wc -l) 行"
done
