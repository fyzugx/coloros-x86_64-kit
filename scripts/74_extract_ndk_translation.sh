#!/usr/bin/env bash
# Google 公式の Android エミュレーター用 x86_64 システムイメージ (Android 16 / API 36、Google APIs) から、
# ARM 翻訳層 (libndk_translation = berberis。arm64 のアプリのネイティブコードを x86_64 で実行する) の部品だけを取り出し、
# /root/coloros/x86build/ndk_translation/ に /system と同じ並びで置く。70_build_coloros_x86.sh がこれを system に重ねる。
# 個人の実験用。取り出したファイルやイメージは配布しない。
#
# 入手元: https://dl.google.com/android/repository/sys-img/google_apis/x86_64-36_r07.zip
#         (sys-img2-3.xml の system-images;android-36;google_apis;x86_64、SHA-1 c6bf44bdcd885bb902b4ba752d111a073ad7a817)
# 使い方 (WSL 内): bash /root/coloros/extract_ndk_translation.sh
set -euo pipefail
W=/root/coloros/sysimg
Z=$W/x86_64-36_r07.zip
SHA=c6bf44bdcd885bb902b4ba752d111a073ad7a817
E=$W/ex36
OUT=/root/coloros/x86build/ndk_translation
OT=/root/coloros/otatools/bin

mkdir -p "$W"
if [ ! -f "$Z" ]; then
  curl -sSfL -C - -o "$Z" https://dl.google.com/android/repository/sys-img/google_apis/x86_64-36_r07.zip
fi
echo "$SHA  $Z" | sha1sum -c -

# system.img は GPT のディスク (vbmeta + super)。super を切り出して動的パーティションに分ける
if [ ! -f "$E/parts/system.img" ]; then
  mkdir -p "$E" && (cd "$E" && unzip -o -q "$Z" x86_64/system.img)
  start=$(sgdisk -i 2 "$E/x86_64/system.img" | awk '/First sector/ {print $3}')
  end=$(sgdisk -i 2 "$E/x86_64/system.img" | awk '/Last sector/ {print $3}')
  dd if="$E/x86_64/system.img" of="$E/super.img" bs=512 skip="$start" count=$((end - start + 1)) status=none
  mkdir -p "$E/parts" && "$OT/lpunpack" "$E/super.img" "$E/parts/" > /dev/null
fi
MS=$E/m_system
mkdir -p "$MS"
mountpoint -q "$MS" || mount -o ro,loop "$E/parts/system.img" "$MS"
R=$MS/system

rm -rf "$OUT"
mkdir -p "$OUT/lib64" "$OUT/bin" "$OUT/etc/init" "$OUT/etc/binfmt_misc"
# ホスト側 (x86_64): 翻訳エンジン本体、OS の機能への中継ライブラリ、翻訳したコードを置くメモリ領域
cp -a "$R"/lib64/libndk_translation.so "$R"/lib64/libndk_translation_proxy_*.so "$R"/lib64/libberberis_exec_region.so "$OUT/lib64/"
# ゲスト側 (arm64): 翻訳される側から見えるライブラリとリンカー
cp -a "$R/lib64/arm64" "$OUT/lib64/"
cp -a "$R/bin/arm64" "$OUT/bin/"
# arm64 の実行ファイルを直接実行するための binfmt_misc (arm64 だけ。この端末に 32 ビットの ABI は無い)
cp -a "$R"/bin/ndk_translation_program_runner_binfmt_misc_arm64 "$OUT/bin/"
cp -a "$R"/etc/binfmt_misc/arm64_exe "$R"/etc/binfmt_misc/arm64_dyn "$OUT/etc/binfmt_misc/"
cp -a "$R"/etc/cpuinfo.arm64.txt "$R"/etc/ld.config.arm64.txt "$OUT/etc/"
cp -a "$R"/etc/init/ndk_translation.rc "$OUT/etc/init/"
# 設定 (エミュレーターの build.prop と同じもの。ro.berberis.* は vendor 側にある。
# ネイティブブリッジ本体は libcolorosx86.so のまま。それが翻訳層に中継する)
MV=$E/m_vendor
mkdir -p "$MV"
mountpoint -q "$MV" || mount -o ro,loop "$E/parts/vendor.img" "$MV"
grep -hE '^ro\.(berberis\.|enable\.native\.bridge\.exec=)' "$R/build.prop" "$MV/build.prop" | sort -u > "$OUT/ndk_translation.prop"
umount "$MV"
umount "$MS"

echo "ndk_translation: $(find "$OUT" -type f | wc -l) files, $(du -sh "$OUT" | cut -f1)"
cat "$OUT/ndk_translation.prop"
