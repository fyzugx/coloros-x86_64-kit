#!/usr/bin/env bash
# PC 版の「画面の大きさ」(どの解像度の画面でも自由に拡大・縮小する) の部品を作る。81_build_pc_images.sh が odm に入れる。
#   cxdisplay      : scripts/pc/cxdisplay.c。起動時に密度と描画の解像度を決め、起動後は常駐してキーボード (Ctrl + Alt + ＋/−/0)・
#                    マウスのホイール・アプリからの指示で変える (Android NDK r28c、API 35。85_build_pc_mesa.sh が用意した NDK)
#   CxDisplay.apk  : scripts/pc/app/。設定アプリ「画面の大きさ」(org.coloros_x86.display)。Gradle は使わず、Android SDK の
#                    build-tools 36 (aapt2・d8・zipalign・apksigner) と android-36 の android.jar で作る (初回にダウンロード)。
#                    署名の鍵はこの実験用に作ったもの (WSL の /root/coloros/pc/keys/app.*)
#   2026-11-28 から: cxlinux と アプリ「Linux」(CxLinux.apk)
#   2026-11-30 から (組み立てのキットに入れる部品をここにまとめた。81・72 にあったもの):
#     cxlights・cxmouse : scripts/pc/cxlights.c・cxmouse.c (NDK。cxlights は AOSP x86_64 の libbinder_ndk.so につなぐ)
#     coloros-x86-helper.jar : scripts/x86/java (system_server 用の Java の補助。javac → D8)
#   2026-12-03 から: アプリの文は res/values (英語) と res/values-ja (日本語)。aapt2 の --java で R.java を作ってコードから引く
#   出力: /root/coloros/pc/tools_out/{cxdisplay,CxDisplay.apk,cxlinux,CxLinux.apk,cxlights,cxmouse,coloros-x86-helper.jar}
# 使い方 (WSL 内): bash /root/coloros/build_pc_tools.sh
set -euo pipefail
S=${CX_SCRIPTS:-/root/cxkit/scripts}
M=/root/coloros/mnt
TC=/root/coloros/gpu/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64
SDK=/root/coloros/pc/sdk
KEYS=/root/coloros/pc/keys
W=/root/coloros/pc/tools_work
O=/root/coloros/pc/tools_out
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }

[ -x "$TC/bin/x86_64-linux-android35-clang" ] || { echo "先に build_pc_mesa.sh を実行してください (NDK が無い)"; exit 1; }
rm -rf "$W"; mkdir -p "$W" "$O"

step "cxdisplay"
tr -d '\r' < "$S/pc/cxdisplay.c" > "$W/cxdisplay.c"
"$TC/bin/x86_64-linux-android35-clang" -O2 -Wall -Wextra -Werror -o "$W/cxdisplay" "$W/cxdisplay.c" -llog
"$TC/bin/llvm-strip" "$W/cxdisplay"
install -m 0755 "$W/cxdisplay" "$O/cxdisplay"
# Linux (chroot) を始める・止める root の常駐プログラム (2026-11-28。scripts/pc/cxlinux.c)
step "cxlinux"
tr -d '\r' < "$S/pc/cxlinux.c" > "$W/cxlinux.c"
"$TC/bin/x86_64-linux-android35-clang" -O2 -Wall -Wextra -Werror -o "$W/cxlinux" "$W/cxlinux.c" -llog
"$TC/bin/llvm-strip" "$W/cxlinux"
install -m 0755 "$W/cxlinux" "$O/cxlinux"
# 画面の明るさ (ライトの HAL。PC の /sys/class/backlight に伝える。2026-11-28)。system の libbinder_ndk とつなぐ
step "cxlights"
bash <(tr -d '\r' < "$S/00_mount_images.sh") > /dev/null
LIBBINDER=$M/x86_system/system/lib64/libbinder_ndk.so
[ -f "$LIBBINDER" ] || { echo "AOSP x86_64 の libbinder_ndk.so が無い ($LIBBINDER)"; exit 1; }
tr -d '\r' < "$S/pc/cxlights.c" > "$W/cxlights.c"
"$TC/bin/x86_64-linux-android35-clang" -O2 -Wall -Wextra -Werror -o "$W/cxlights" "$W/cxlights.c" "$LIBBINDER" -llog -lm \
  -Wl,--allow-shlib-undefined
"$TC/bin/llvm-strip" "$W/cxlights"
install -m 0755 "$W/cxlights" "$O/cxlights"
# 仮想マシンの絶対位置のマウス (VMware の VMMouse・USB タブレット) を、Android がマウスとして扱える入力に直す (2026-11-28)
step "cxmouse"
tr -d '\r' < "$S/pc/cxmouse.c" > "$W/cxmouse.c"
"$TC/bin/x86_64-linux-android35-clang" -O2 -Wall -Wextra -Werror -o "$W/cxmouse" "$W/cxmouse.c" -llog
"$TC/bin/llvm-strip" "$W/cxmouse"
install -m 0755 "$W/cxmouse" "$O/cxmouse"
# Java の補助 (system_server 用): javac -> D8 (R8 の jar に入っている) -> classes.dex の jar
step "coloros-x86-helper.jar"
R8=/root/coloros/tools/r8-8.13.25.jar
mkdir -p "$(dirname "$R8")"
[ -f "$R8" ] || curl -sSfL -o "$R8" https://dl.google.com/dl/android/maven2/com/android/tools/r8/8.13.25/r8-8.13.25.jar
J=$W/helper; mkdir -p "$J/java" "$J/javac" "$J/dex"
( cd "$S/x86/java" && find . -name '*.java' ) | while read -r f; do
  mkdir -p "$J/java/$(dirname "$f")"; tr -d '\r' < "$S/x86/java/$f" > "$J/java/$f"
done
javac -nowarn --release 11 -d "$J/javac" $(find "$J/java" -name '*.java') 2>&1 | grep -v "^Note:" || true
java -cp "$R8" com.android.tools.r8.D8 --release --min-api 34 --output "$J/dex" $(find "$J/javac" -name '*.class')
# jar の中の日時は固定する (作り直しても同じ中身になるように)
python3 -I -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[2],'w',zipfile.ZIP_STORED); z.writestr(zipfile.ZipInfo('classes.dex',(2009,1,1,0,0,0)),open(sys.argv[1],'rb').read()); z.close()" \
  "$J/dex/classes.dex" "$O/coloros-x86-helper.jar"

# ---------------------------------------------------------------- Android SDK (build-tools と android.jar)
# ダウンロードしたものは、それぞれ専用の空のディレクトリに展開する
get() {  # $1 zip の名前, $2 展開先
  [ -d "$2" ] && return 0
  mkdir -p "$SDK/dl"
  if [ ! -f "$SDK/dl/$1" ]; then
    step "  ダウンロード: $1"
    curl -sSfL -o "$SDK/dl/$1.part" "https://dl.google.com/android/repository/$1"
    mv -f "$SDK/dl/$1.part" "$SDK/dl/$1"
  fi
  rm -rf "$2.tmp"; mkdir -p "$2.tmp"
  unzip -q "$SDK/dl/$1" -d "$2.tmp"
  mv "$2.tmp" "$2"
}
get build-tools_r36_linux.zip "$SDK/build-tools-36"
get platform-36_r02.zip "$SDK/platform-36"
BT=$(dirname "$(find "$SDK/build-tools-36" -name aapt2 -type f | head -n 1)")
JAR=$(find "$SDK/platform-36" -name android.jar | head -n 1)
[ -x "$BT/aapt2" ] && [ -f "$JAR" ] || { echo "build-tools / android.jar が見つからない"; exit 1; }

# ---------------------------------------------------------------- アプリ
step "画面の大きさ (CxDisplay.apk)"
A=$W/app
mkdir -p "$A"
cp -r "$S/pc/app/." "$A/"
find "$A" -type f \( -name '*.java' -o -name '*.xml' \) -exec sed -i 's/\r$//' {} +
"$BT/aapt2" compile --dir "$A/res" -o "$A/res.zip"
"$BT/aapt2" link -o "$A/base.apk" -I "$JAR" --manifest "$A/AndroidManifest.xml" "$A/res.zip" --java "$A/gen" \
  --min-sdk-version 35 --target-sdk-version 35 --version-code 1 --version-name 1.0
mkdir -p "$A/classes" "$A/dex"
javac -source 17 -target 17 -encoding UTF-8 -Xlint:-options -cp "$JAR" -d "$A/classes" $(find "$A/src" "$A/gen" -name '*.java')
"$BT/d8" --release --min-api 35 --lib "$JAR" --output "$A/dex" $(find "$A/classes" -name '*.class')
( cd "$A/dex" && zip -q -X "$A/base.apk" classes.dex )
"$BT/zipalign" -p -f 4 "$A/base.apk" "$A/aligned.apk"
if [ ! -f "$KEYS/app.pk8" ]; then
  mkdir -p "$KEYS"
  openssl req -x509 -newkey rsa:2048 -nodes -days 36500 -subj "/CN=ColorOS x86 PC app test key" \
    -keyout "$KEYS/app.pem" -out "$KEYS/app.x509.pem" 2> /dev/null
  openssl pkcs8 -topk8 -inform PEM -outform DER -nocrypt -in "$KEYS/app.pem" -out "$KEYS/app.pk8"
fi
rm -f "$O"/*.idsig   # v4 署名の別ファイル (以前のビルドの残り。使わない)
"$BT/apksigner" sign --v4-signing-enabled false --key "$KEYS/app.pk8" --cert "$KEYS/app.x509.pem" --out "$O/CxDisplay.apk" "$A/aligned.apk"
"$BT/apksigner" verify "$O/CxDisplay.apk"

# ---------------------------------------------------------------- アプリ「Linux」(2026-11-28。scripts/pc/linuxapp/)
step "Linux (CxLinux.apk)"
A=$W/linuxapp
mkdir -p "$A"
cp -r "$S/pc/linuxapp/." "$A/"
find "$A" -type f \( -name '*.java' -o -name '*.xml' \) -exec sed -i 's/\r$//' {} +
"$BT/aapt2" compile --dir "$A/res" -o "$A/res.zip"
"$BT/aapt2" link -o "$A/base.apk" -I "$JAR" --manifest "$A/AndroidManifest.xml" "$A/res.zip" --java "$A/gen" \
  --min-sdk-version 35 --target-sdk-version 35 --version-code 1 --version-name 1.0
mkdir -p "$A/classes" "$A/dex"
javac -source 17 -target 17 -encoding UTF-8 -Xlint:-options -cp "$JAR" -d "$A/classes" $(find "$A/src" "$A/gen" -name '*.java')
"$BT/d8" --release --min-api 35 --lib "$JAR" --output "$A/dex" $(find "$A/classes" -name '*.class')
( cd "$A/dex" && zip -q -X "$A/base.apk" classes.dex )
"$BT/zipalign" -p -f 4 "$A/base.apk" "$A/aligned.apk"
"$BT/apksigner" sign --v4-signing-enabled false --key "$KEYS/app.pk8" --cert "$KEYS/app.x509.pem" --out "$O/CxLinux.apk" "$A/aligned.apk"
"$BT/apksigner" verify "$O/CxLinux.apk"
ls -la "$O"
step "OK -> $O"
