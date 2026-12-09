#!/usr/bin/env bash
# libcolorosx86.so (と OPPO 独自ライブラリ名のコピー) を x86_64 Android (bionic) 向けにビルドする。
#   NDK は使わず、WSL の gcc で -nostdlib ビルドし、x86_64 イメージの本物の libc.so / liblog.so にリンクする。
#   OPPO 独自の native メソッドの名前の表は、ColorOS のファームを調べて作る (52_native_diff.py → native_diff.json →
#   71_gen_jni_stub.py)。表はファームから作ったものなので、ビルド済みのものは配らず、組み立てのたびにここで作る。
#   出力: /root/coloros/x86build/libs/*.so
#   (Java の補助 coloros-x86-helper.jar は 2026-11-30 から 86_build_pc_tools.sh が作る)
# 使い方 (WSL 内): bash /root/coloros/build_colorosx86.sh   (REGEN=1 で native_diff.json・aidl_diff.json も作り直す)
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
M=/root/coloros/mnt
W=/root/coloros/x86build
G=$W/gen
L=$W/libs
SYSLIB=$W/syslib
mkdir -p "$G" "$SYSLIB"
rm -rf "$L"; mkdir -p "$L"
bash <(tr -d '\r' < "$S/00_mount_images.sh") > /dev/null

# ---- リンク用の bionic (libc/libdl/libm は runtime APEX の中、liblog は /system/lib64。どれも AOSP x86_64 のもの)
if [ ! -f "$SYSLIB/libc.so" ]; then
  T=$W/runtime_apex; rm -rf "$T"; mkdir -p "$T/p"
  python3 -I - "$M/x86_system/system/apex/com.android.runtime.apex" "$T" <<'EOF'
import sys, zipfile
src, w = sys.argv[1], sys.argv[2]
z = zipfile.ZipFile(src)
if "original_apex" in z.namelist():
    open(f"{w}/orig.apex", "wb").write(z.read("original_apex")); z = zipfile.ZipFile(f"{w}/orig.apex")
open(f"{w}/payload.img", "wb").write(z.read("apex_payload.img"))
EOF
  debugfs -R "rdump /lib64 $T/p" "$T/payload.img" >/dev/null 2>&1
  for f in libc.so libdl.so libm.so; do cp -L "$T/p/lib64/bionic/$f" "$SYSLIB/$f"; done
  cp -L "$M/x86_system/system/lib64/liblog.so" "$SYSLIB/liblog.so"
fi
file -L "$SYSLIB"/*.so | sed 's/,.*//'

# ---- ColorOS と AOSP の native メソッドの突き合わせ (無いときだけ。ファームを替えたら REGEN=1)
if [ ! -f "$W/native_diff.json" ] || [ "${REGEN:-0}" = 1 ]; then
  python3 -I "$S/52_native_diff.py" > "$W/native_diff.txt"
fi
# ---- AIDL の番号の突き合わせ (OPPO が番号をずらした installd・vold・update_engine の読み替え表。71 が使う。
#      2026-11-30 まで 72 は作らず、開発の PC に前からあった aidl_diff.json を使っていた。無ければ作る。ファームを替えたら REGEN=1)
if [ ! -f "$W/aidl_diff.json" ] || [ "${REGEN:-0}" = 1 ]; then
  python3 -I "$S/53_aidl_diff.py" > "$W/aidl_diff.txt"
fi

# ---- 表とアセンブリを生成
python3 -I "$S/71_gen_jni_stub.py" "$W/native_diff.json" "$G"
tr -d '\r' < "$S/x86/colorosx86.c" > "$G/colorosx86.c"

# ---- コンパイル (glibc 向けの既定 (FORTIFY / stack protector) は使わない)
CFLAGS=(-O2 -fPIC -fvisibility=hidden -fno-stack-protector -fno-builtin -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0
        -fcf-protection=none -fno-asynchronous-unwind-tables -Wall -Wextra -Werror=implicit-function-declaration)
gcc "${CFLAGS[@]}" -I"$G" -c "$G/colorosx86.c" -o "$G/colorosx86.o"
gcc -c "$G/cx_thunks.S" -o "$G/cx_thunks.o"

link() {
  gcc -shared -nostdlib -o "$1" "$G/colorosx86.o" "$G/cx_thunks.o" \
    -Wl,-soname,"$(basename "$1")" -Wl,-z,now -Wl,-z,relro -Wl,-z,noexecstack -Wl,--hash-style=both \
    -Wl,--no-undefined -Wl,--build-id=sha1 -L"$SYSLIB" -l:libc.so -l:libdl.so -l:liblog.so
}
link "$L/libcolorosx86.so"
n=0
while read -r name; do
  [ -n "$name" ] || continue
  link "$L/lib${name}.so"; n=$((n + 1))
done < "$G/stub_libs.txt"

# ---- 確認
readelf -d "$L/libcolorosx86.so" | grep -E "NEEDED|SONAME|FLAGS"
echo "undefined: $(nm -D --undefined-only "$L/libcolorosx86.so" | awk '{print $2}' | tr '\n' ' ')"
echo "exported: $(nm -D --defined-only "$L/libcolorosx86.so" | wc -l) symbols (Java_* $(nm -D --defined-only "$L/libcolorosx86.so" | grep -c ' Java_'))"
nm -D --defined-only "$L/libcolorosx86.so" | grep -vE " Java_"
ls -la "$L/libcolorosx86.so"; echo "stub copies: $n"
