#!/usr/bin/env bash
# Mesa の Vulkan ドライバーを Android (x86_64) 用にビルドする。実機の PC の GPU で描くため。
#   AMD: RADV (vulkan.radeon.so) / Intel: ANV (vulkan.intel.so) / NVIDIA: NVK (vulkan.nouveau.so)
# Android の OpenGL ES は、システムに入っている ANGLE がこの Vulkan の上で動く (Mesa の OpenGL は作らない)。
#   ソース   : Mesa 26.3.1 (archive.mesa3d.org)。修正は scripts/pc/mesa/patch_mesa.py (minigbm のバッファーを直接読む)
#   道具     : Android NDK r28c、meson (venv)、Rust 1.86.0 (x86_64-linux-android)、bindgen 0.71.1 と cbindgen 0.28.0 (cargo install --root /root/coloros/gpu/bindgen)、
#              ホスト用に作った mesa_clc / vtn_bindgen2 (Intel と NVIDIA の内部シェーダー用。LLVM 18 が要る)
#   出力     : /root/coloros/gpu/out/vulkan.{radeon,intel,nouveau}.so と cxvkprobe (起動時にドライバーが使えるかを確かめる。
#              scripts/pc/mesa/cxvkprobe.c)。81_build_pc_images.sh は radeon と intel を入れる (nouveau は Android の
#              画面のメモリ (AHardwareBuffer) をまだ扱えないので入れない)。
#              2026-11-28 から VMware・VirtualBox 用の OpenGL ES (out/svga/: libEGL_mesa.so・libGLESv1_CM_mesa.so・
#              libGLESv2_mesa.so・libgallium_dri.so) と、それが使えるかを確かめる cxeglprobe (scripts/pc/mesa/cxeglprobe.c) も作る
# 使い方 (WSL 内): bash /root/coloros/build_pc_mesa.sh
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
G=/root/coloros/gpu
MESA_VER=26.3.1
NDK=$G/android-ndk-r28c
TC=$NDK/toolchains/llvm/prebuilt/linux-x86_64
API=35
B=$G/build-android
OUT=$G/out
export PATH=$G/bindgen/bin:$G/venv/bin:$G/clc/bin:/usr/lib/llvm-18/bin:/root/.cargo/bin:$PATH   # bindgen 0.71.1 (Mesa 用。カーネル用の 0.69.5 とは別の場所)
export RUSTUP_TOOLCHAIN=1.86.0   # Mesa 26.3 は Rust 1.85 以上 (カーネルは 1.82.0 のまま)
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }

mkdir -p "$G/dl"
[ -f "$G/dl/mesa-$MESA_VER.tar.xz" ] || curl -sSfL -o "$G/dl/mesa-$MESA_VER.tar.xz" "https://archive.mesa3d.org/mesa-$MESA_VER.tar.xz"
[ -d "$NDK" ] || { [ -f "$G/dl/android-ndk-r28c-linux.zip" ] || curl -sSfL -o "$G/dl/android-ndk-r28c-linux.zip" https://dl.google.com/android/repository/android-ndk-r28c-linux.zip; ( cd "$G" && unzip -q dl/android-ndk-r28c-linux.zip ); }
[ -x "$G/venv/bin/meson" ] || { python3 -m venv "$G/venv"; "$G/venv/bin/pip" install -q meson mako pyyaml ply packaging pycparser; }
rustup target add x86_64-linux-android > /dev/null
rustup component add rustfmt > /dev/null 2>&1 || true

step "Mesa $MESA_VER のソース (毎回展開し直して修正をかける)"
rm -rf "$G/mesa"; mkdir -p "$G/mesa"
tar -xf "$G/dl/mesa-$MESA_VER.tar.xz" -C "$G/mesa" --strip-components=1
mkdir -p "$G/patch"; for f in patch_mesa.py u_gralloc_cros_handle.c; do tr -d '\r' < "$S/pc/mesa/$f" > "$G/patch/$f"; done
python3 -I "$G/patch/patch_mesa.py" "$G/mesa" "$G/patch"

if [ ! -x "$G/clc/bin/mesa_clc" ]; then
  step "ホスト用の mesa_clc"
  ( cd "$G/mesa" && meson setup "$G/build-clc" -Dprefix="$G/clc" -Dbuildtype=release -Dstrip=true -Dplatforms= \
      -Dgallium-drivers= -Dvulkan-drivers= -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dllvm=enabled > "$G/clc-setup.log" )
  ninja -C "$G/build-clc" > "$G/clc-build.log" && meson install -C "$G/build-clc" > /dev/null
fi

step "NVK 用の小さな libelf (NDK には libelf が無い。NVK が使う関数だけを持つ)"
ME=$G/minielf; rm -rf "$ME"; mkdir -p "$ME/include" "$ME/lib"
tr -d '\r' < "$S/pc/mesa/minielf/libelf.h" > "$ME/include/libelf.h"
tr -d '\r' < "$S/pc/mesa/minielf/minielf.c" > "$ME/minielf.c"
"$TC/bin/x86_64-linux-android$API-clang" -O2 -fPIC -Wall -I"$ME/include" -c "$ME/minielf.c" -o "$ME/minielf.o"
"$TC/bin/llvm-ar" rcs "$ME/lib/libelf.a" "$ME/minielf.o"

# クロスビルドの設定 (ELF の扱いだけ違う 2 種類)。libelf があると Mesa 全体が libelf を使う形になり、
# AMD の部品は gelf (小さな libelf に無い関数) まで要るので、NVIDIA (NVK) だけ別に、小さな libelf を付けてビルドする
cross() {  # $1: 出力するファイル, $2: 追加の [built-in options] (空でもよい)
  cat > "$1" <<EOF
[built-in options]
$2

[binaries]
ar = '$TC/bin/llvm-ar'
c = ['$TC/bin/x86_64-linux-android$API-clang']
cpp = ['$TC/bin/x86_64-linux-android$API-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments']
c_ld = 'lld'
cpp_ld = 'lld'
strip = '$TC/bin/llvm-strip'
rust = ['rustc', '--target', 'x86_64-linux-android']
pkg-config = ['env', 'PKG_CONFIG_LIBDIR=', '/usr/bin/pkg-config']

[properties]
bindgen_clang_arguments = ['-target', 'x86_64-linux-android$API', '--sysroot', '$TC/sysroot']
needs_exe_wrapper = true

[host_machine]
system = 'android'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF
}
cross "$G/android-x86_64.cross" ""
cross "$G/android-x86_64-elf.cross" "c_args = ['-I$ME/include']
c_link_args = ['-L$ME/lib']
cpp_link_args = ['-L$ME/lib']"

build() {  # $1: ビルド先, $2: クロスの設定, 残り: 作るドライバーの選択 (meson の -D)
  local dir=$1 cross=$2; shift 2
  rm -rf "$dir"
  ( cd "$G/mesa" && meson setup "$dir" --cross-file "$cross" \
      -Dbuildtype=release -Db_ndebug=true -Dstrip=true \
      -Dplatforms=android -Dplatform-sdk-version=$API -Dandroid-stub=true -Dandroid-libbacktrace=disabled \
      -Dglx=disabled -Dgbm=disabled \
      -Dllvm=disabled -Dmesa-clc=system -Dintel-rt=disabled -Dvideo-codecs= -Dzstd=disabled -Dxmlconfig=disabled \
      -Dvulkan-layers= -Dtools= -Dallow-fallback-for=libdrm --force-fallback-for=libdrm -Dlibdrm:default_library=static -Dexpat:default_library=static \
      "$@" > "$dir.setup.log" 2>&1 ) \
    || { tail -30 "$dir.setup.log"; exit 1; }
  ninja -C "$dir" -j"$(nproc)" > "$dir.build.log" 2>&1 || { grep -E "error|FAILED" "$dir.build.log" | head -30; exit 1; }
}
VK_ONLY=(-Dgallium-drivers= -Dopengl=false -Degl=disabled -Dgles1=disabled -Dgles2=disabled)
step "ビルド: AMD (RADV) と Intel (ANV)"
build "$B" "$G/android-x86_64.cross" "${VK_ONLY[@]}" -Dvulkan-drivers=amd,intel
step "ビルド: NVIDIA (NVK)"
build "$B-nvk" "$G/android-x86_64-elf.cross" "${VK_ONLY[@]}" -Dvulkan-drivers=nouveau
# VMware・VirtualBox の仮想 GPU (vmwgfx) 用の OpenGL ES (2026-11-28)。Mesa の Vulkan ドライバーは無いので、
# ANGLE ではなく Mesa の EGL と OpenGL ES をそのまま Android の GL として使う (/vendor/lib64/egl/libEGL_mesa.so など。
# ro.hardware.egl=mesa)。ドライバー本体は libgallium_dri.so (/vendor/lib64)
step "ビルド: VMware (svga の OpenGL ES)"
build "$B-svga" "$G/android-x86_64.cross" -Dvulkan-drivers= -Dgallium-drivers=svga \
  -Dopengl=false -Degl=enabled -Dgles1=enabled -Dgles2=enabled -Degl-lib-suffix=_mesa -Dgles-lib-suffix=_mesa \
  -Dunversion-libgallium=true -Dgallium-va=disabled -Dgallium-rusticl=false -Dteflon=false

mkdir -p "$OUT"
for pair in radeon:$B/src/amd/vulkan/libvulkan_radeon.so intel:$B/src/intel/vulkan/libvulkan_intel.so \
            nouveau:$B-nvk/src/nouveau/vulkan/libvulkan_nouveau.so; do
  name=${pair%%:*}; f=${pair#*:}
  [ -f "$f" ] || { echo "見つからない: $f"; exit 1; }
  cp "$f" "$OUT/vulkan.$name.so"
done
rm -rf "$OUT/svga"; mkdir -p "$OUT/svga"
for f in src/egl/libEGL_mesa.so src/mesa/glapi/es1api/libGLESv1_CM_mesa.so src/mesa/glapi/es2api/libGLESv2_mesa.so \
         src/gallium/targets/dri/libgallium_dri.so; do
  [ -f "$B-svga/$f" ] || { echo "見つからない: $B-svga/$f"; find "$B-svga" -name '*.so' | head; exit 1; }
  cp "$B-svga/$f" "$OUT/svga/"
done
step "cxvkprobe"
tr -d '\r' < "$S/pc/mesa/cxvkprobe.c" > "$G/patch/cxvkprobe.c"
"$TC/bin/x86_64-linux-android$API-clang" -O2 -Wall -Wextra -I"$G/mesa/include" -I"$G/mesa/include/android_stub" \
  "$G/patch/cxvkprobe.c" -o "$OUT/cxvkprobe" -ldl
"$TC/bin/llvm-strip" "$OUT/cxvkprobe"
step "cxeglprobe (VMware の 3D と Mesa の OpenGL ES が使えるかを確かめる)"
tr -d '\r' < "$S/pc/mesa/cxeglprobe.c" > "$G/patch/cxeglprobe.c"
"$TC/bin/x86_64-linux-android$API-clang" -O2 -Wall -Wextra "$G/patch/cxeglprobe.c" -o "$OUT/cxeglprobe" -ldl
"$TC/bin/llvm-strip" "$OUT/cxeglprobe"
ls -la "$OUT" "$OUT/svga"
step "OK"
