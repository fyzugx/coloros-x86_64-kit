#!/usr/bin/env bash
# ColorOS 16 の Java 部分 (フレームワーク / アプリ / 設定) を、AOSP x86_64 (Cuttlefish, Android 16 BP2A) の
# ネイティブ部分 (カーネル・init・bin・lib64・APEX・vendor) に載せたイメージ一式を作る。命令の翻訳はしない。
#
#  system     : AOSP x86_64 の system を土台に、ColorOS の framework / app / priv-app / fonts / Java 向け設定を載せる
#               - ColorOS の arm64 用事前コンパイル (boot*.art / oat/arm64) は捨てる (初回起動で x86_64 用を作る)
#               - libcolorosx86.so (OPPO 独自 native の空実装・登録の互換・翻訳なしネイティブブリッジ) を追加し、
#                 zygote に LD_PRELOAD で読み込ませる
#               - ColorOS だけにある init rc からは、ディレクトリ作成などの「アクション」だけを取り出して入れる
#  system_ext : ColorOS の system_ext から arm64 のネイティブ (bin/lib64/apex/init) を除き、x86_64 のものに差し替え
#  product    : ColorOS の product + my_* パーティションの build.prop (AOSP の init は my_* を読まないため) + 上書き設定
#  my_*       : ColorOS のイメージをそのまま
#  vendor/odm/dlkm/boot/init_boot : AOSP x86_64 のまま (odm の fstab と vendor_boot の 1 段目 fstab に my_* を追加)
# 使い方 (WSL 内): bash /root/coloros/build_coloros_x86.sh   (先に build_colorosx86.sh でライブラリを作っておく)
set -euo pipefail

OT=/root/coloros/otatools/bin
CFX=/root/coloros/cf/x86_64            # x86_64 版イメージ zip の中身
XP=/root/coloros/cf/x86parts           # x86_64 版 super の中身 (*_a.img)
IMG=/root/coloros/images               # ColorOS から取り出したイメージ
M=/root/coloros/mnt
SCRIPTS=${CX_SCRIPTS:-/root/cxkit/scripts}
LIBS=/root/coloros/x86build/libs       # 72_build_colorosx86.sh (組み立てのたびに作る)
# ビルド済みの部品: 組み立てのキット (pc/kit/make_kit.sh) ならスクリプトの隣の prebuilt/、無ければこの PC でビルドした出力
PRE=${PRE:-$( [ -d "$SCRIPTS/../prebuilt" ] && cd "$SCRIPTS/../prebuilt" && pwd || true )}
TO=${PRE:+$PRE/tools}; TO=${TO:-/root/coloros/pc/tools_out}   # 86_build_pc_tools.sh (coloros-x86-helper.jar)
B=/root/coloros/build_x86
OUT=$B/out
KEY=/root/coloros/otatools/external/avb/test/data/testkey_rsa4096.pem
# the my_* partitions of this firmware (90_assemble.sh extracts the ones its OTA has; my_product is always there)
MY_PARTS=()
for p in my_product my_engineering my_stock my_heytap my_carrier my_region my_bigball my_manifest; do
  if [ -f "$IMG/$p.img" ]; then MY_PARTS+=("$p"); fi
done
RS=(rsync -aH)
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }

[ -f "$LIBS/libcolorosx86.so" ] || { echo "先に build_colorosx86.sh を実行してください"; exit 1; }
[ -f "$TO/coloros-x86-helper.jar" ] || { echo "先に build_pc_tools.sh を実行してください ($TO/coloros-x86-helper.jar が無い)"; exit 1; }
for p in system system_ext product vendor odm; do
  d=$M/x86_$p; mkdir -p "$d"
  mountpoint -q "$d" || mount -t erofs -o loop,ro "$XP/${p}_a.img" "$d"
done
rm -rf "$B/sys" "$B/sext" "$B/prod" "$B/odm" "$B/vb" "$OUT"
mkdir -p "$B" "$OUT"

# ================================================================ system (ルート)
step "system: AOSP x86_64 を土台にコピー"
T=$B/sys; S=$T/system
mkdir -p "$T"; "${RS[@]}" "$M/x86_system/" "$T/"
step "system: ColorOS の framework / app / priv-app / fonts"
for d in app priv-app framework fonts; do
  rm -rf "${S:?}/$d"; "${RS[@]}" "$M/system/system/$d/" "$S/$d/"
done
find "$S/app" "$S/priv-app" "$S/framework" -type d -name oat -prune -exec rm -rf {} +
rm -rf "$S/framework/arm64" "$S/framework/arm"
# etc: AOSP x86_64 を土台に、ColorOS だけにあるファイルを足す (init / vintf / bpf / 公開ライブラリ一覧は AOSP のまま)
"${RS[@]}" --ignore-existing --exclude=/init --exclude=/vintf --exclude=/bpf --exclude='/public.libraries*' \
  "$M/system/system/etc/" "$S/etc/"
# Java 側が読む設定は ColorOS のものにそろえる
for f in permissions sysconfig classpaths compatconfig preloaded-classes dirty-image-objects boot-image.prof \
         fonts.xml font_fallback.xml event-log-tags aconfig aconfig_flags.pb build_flags.json selinux security; do
  if [ -e "$M/system/system/etc/$f" ]; then rm -rf "${S:?}/etc/$f"; "${RS[@]}" "$M/system/system/etc/$f" "$S/etc/"; fi
done
"${RS[@]}" --ignore-existing "$M/x86_system/system/etc/security/" "$S/etc/security/"
# APEX: ネイティブを含むものは AOSP x86_64 のまま。Java だけのモジュールは ColorOS の Google 版に替える
# (ColorOS の設定は com.google.android.ext.services などの Google 版のパッケージ名を前提にしているため。
#  APEX 名は同じなので AOSP 版のファイルは消す)
for pair in extservices:com.google.android.extservices_tplus_compressed.apex \
            permission:com.google.android.permission_compressed.apex \
            cellbroadcast:com.google.android.cellbroadcast_compressed.apex \
            devicelock:com.google.android.devicelock.apex \
            healthfitness:com.google.android.healthfitness_compressed.apex \
            ipsec:com.google.android.ipsec_compressed.apex \
            rkpd:com.google.android.rkpd_compressed.apex \
            scheduling:com.google.android.scheduling_compressed.apex \
            crashrecovery:com.android.crashrecovery.apex; do
  name=${pair%%:*}; g=${pair#*:}
  [ -f "$M/system/system/apex/$g" ] || { echo "  missing ColorOS apex $g"; continue; }
  rm -f "$S/apex/com.android.$name.apex" "$S/apex/com.android.$name.capex"
  cp -a "$M/system/system/apex/$g" "$S/apex/$g"
done
ls "$S/apex" | tr '\n' ' '; echo
# 通信まわり: 接続モジュール (tethering APEX) はネイティブを含むので AOSP x86_64 版。それと対になる
# NetworkStack / CaptivePortalLogin も同じ AOSP のものにそろえる (ColorOS の Google 版は arm64 の JNI を持ち、
# x86_64 では BPF の初期化に失敗して落ち、system_server も "Lost network stack" で落ちる)
for pair in priv-app/NetworkStackGoogle:priv-app/NetworkStack app/CaptivePortalLoginGoogle:app/CaptivePortalLogin; do
  rm -rf "${S:?}/${pair%%:*}"
  "${RS[@]}" "$M/x86_system/system/${pair#*:}" "$S/$(dirname "${pair#*:}")/"
done
grep -l "com.android.networkstack\|com.android.captiveportallogin" "$M"/x86_system/system/etc/permissions/*.xml 2>/dev/null |
  while read -r f; do [ -e "$S/etc/permissions/$(basename "$f")" ] || cp -a "$f" "$S/etc/permissions/"; done
# NFC: ColorOS の NfcNci は OPPO/NXP のハードウェア前提 (VendorNfcService) で起動直後に落ち続ける。
# AOSP x86_64 の nfcservices APEX の NFC アプリ (この仮想端末の NFC HAL に合う) に任せる
rm -rf "${S:?}/priv-app/NfcNci"
# 起動後の調整 (初期設定・壁紙・文字・電池・回転・ホームなど。中身は coloros_x86_firstboot.sh の説明)
install -o root -g root -m 0755 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_firstboot.sh") "$S/etc/coloros_x86_firstboot.sh"
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_firstboot.rc") "$S/etc/init/coloros_x86_firstboot.rc"
# 端末の種類 (スマートフォン / タブレット) を起動のたびに bootconfig から決める (system_ext の側は下で用意する)
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_formfactor.rc") "$S/etc/init/coloros_x86_formfactor.rc"
# マウス: ビューアーのマウスを「絶対位置のマウス」として Android に渡す常駐プログラム (静的リンク) とその設定
tr -d '\r' < "$SCRIPTS/x86/coloros_x86_mouse.c" > "$B/coloros_x86_mouse.c"
gcc -O2 -static -Wall -Wextra -o "$B/coloros_x86_mouse" "$B/coloros_x86_mouse.c" 2>&1 | grep -v "statically linked" || true
[ -x "$B/coloros_x86_mouse" ] || { echo "coloros_x86_mouse のビルドに失敗"; exit 1; }
strip "$B/coloros_x86_mouse"
install -o root -g root -m 0755 "$B/coloros_x86_mouse" "$S/bin/coloros_x86_mouse"
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_mouse.rc") "$S/etc/init/coloros_x86_mouse.rc"
install -d -o root -g root -m 0755 "$S/usr/idc"
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/ColorOS_x86_Mouse.idc") "$S/usr/idc/ColorOS_x86_Mouse.idc"
# zygote に libcolorosx86.so を先読みさせる (RegisterNatives の互換と OPPO 独自 native の空実装)
Z=$S/etc/init/hw/init.zygote64.rc
sed -i '/^service zygote /a\    setenv LD_PRELOAD /system/lib64/libcolorosx86.so' "$Z"
grep -q "LD_PRELOAD" "$Z" || { echo "zygote rc の書き換えに失敗"; exit 1; }
# シェルから使う Java のコマンド (content, svc, uiautomator, monkey, abx2xml, am instrument など) も app_process で動く。
# zygote と同じく libcolorosx86.so を先読みしないと、AOSP と ColorOS で型の違う native
# (SurfaceControl.nativeMirrorSurface) の登録で止まる (abort) ので、各スクリプトの exec app_process の前に足す
n=0
for f in $(grep -lI "exec app_process" "$S"/bin/* 2>/dev/null); do
  sed -i 's|^\([[:space:]]*\)exec app_process|\1export LD_PRELOAD=/system/lib64/libcolorosx86.so; exec app_process|' "$f"
  n=$((n + 1))
done
echo "app_process のコマンド $n 個に LD_PRELOAD を追加"
install -o root -g root -m 0644 "$LIBS"/*.so "$S/lib64/"
install -o root -g root -m 0644 "$TO/coloros-x86-helper.jar" "$S/framework/coloros-x86-helper.jar"
# ARM 翻訳層 (74_extract_ndk_translation.sh で Google 公式のエミュレーター用イメージから取り出したもの) があれば重ねる。
# libcolorosx86.so のネイティブブリッジがこれに中継し、アプリの arm64 ネイティブコードを翻訳実行する
NT=/root/coloros/x86build/ndk_translation
if [ -f "$NT/lib64/libndk_translation.so" ]; then
  for d in lib64 bin etc; do cp -a "$NT/$d/." "$S/$d/"; done
  echo "ARM 翻訳層を追加: $(find "$NT" -type f | wc -l) ファイル"
fi
# ColorOS の build.prop (ABI だけ x86_64 に)
cp -a "$M/system/system/build.prop" "$S/build.prop"
sed -i -e 's/^ro.system.product.cpu.abilist=.*/ro.system.product.cpu.abilist=x86_64,arm64-v8a/' \
       -e 's/^ro.system.product.cpu.abilist64=.*/ro.system.product.cpu.abilist64=x86_64,arm64-v8a/' \
       -e 's/^ro.product.cpu.abi=.*/ro.product.cpu.abi=x86_64/' "$S/build.prop"
# ルート: ColorOS の init.environ.rc (MY_*_ROOT を export する) と my_* のマウント先
cp -a "$M/system/init.environ.rc" "$T/init.environ.rc"
# CUST_LEVEL_LIST: ColorOS の設定ファイルの優先順位表 (OplusCfgFilePolicy が読む)。実機では ColorOS の
# init (バイナリ) が組み立てて export する。AOSP の init には無いので、ColorOS の init の逆アセンブルで
# 分かった順番 (system_ext, odm/cust, my_stock, my_region/global, my_product, my_region, my_product/cust/<地域>,
# my_bigball, my_carrier, my_engineering) で書く。無いと my_* の privapp 許可リストなどが読まれず、
# ColorOS のアプリ (テーマストアなど) が特権を得られない
# <地域> はファームの地域 (my_region の build.prop の ro.oplus.pipeline.region など。日本版は JP)。my_product/cust に
# その地域のフォルダーが無ければ入れない (2026-12-04 まで JP 固定)
fwprop() { cat "$M/my_region/build.prop" "$M/my_manifest/build.prop" "$M/vendor/build.prop" 2>/dev/null | tr -d '\r' | sed -n "s/^$1=//p" | head -n 1 || true; }
REGION=$(fwprop 'ro\.oplus\.pipeline\.region')
[ -n "$REGION" ] || REGION=$(fwprop 'ro\.vendor\.oplus\.regionmark')
[ -n "$REGION" ] || REGION=$(fwprop 'ro\.oplus\.image\.my_region\.type' | sed 's/_.*//')
case $REGION in *[!A-Za-z0-9-]*) REGION= ;; esac
CUST=
if [ -n "$REGION" ] && [ -d "$M/my_product/cust/$REGION" ]; then CUST="/my_product/cust/$REGION:"; fi
echo "  地域: ${REGION:-不明}${CUST:+ ($CUST)}"
sed -i "/export MY_BIGBALL_ROOT/a\\    export CUST_LEVEL_LIST /system_ext:/odm/cust:/my_stock:/my_region/global:/my_product:/my_region:${CUST}/my_bigball:/my_carrier:/my_engineering" "$T/init.environ.rc"
grep -q CUST_LEVEL_LIST "$T/init.environ.rc" || { echo "init.environ.rc の書き換えに失敗"; exit 1; }
for d in $(cd "$M/system" && ls -d my_* special_preload 2>/dev/null); do
  install -d -o root -g root -m 0755 "$T/$d"
done
# ファイルケーパビリティ (run-as / simpleperf_app_runner) を戻す
( cd "$M/x86_system" && getfattr -h -d -m security.capability system/bin/run-as system/bin/simpleperf_app_runner ) > "$B/caps.txt"
( cd "$T" && setfattr -h --restore="$B/caps.txt" )

# ColorOS だけにある init rc から「アクション」(ディレクトリ作成・権限・プロパティ設定など) だけを取り出す。
# サービス定義やサービスの起動、バイナリの実行は入れない (arm64 のネイティブは動かないため)
step "system: ColorOS の init アクションを抽出"
python3 -I - "$S/etc/init/coloros_x86_actions.rc" \
  "$M/system/system/etc/init/hw/init.rc=$M/x86_system/system/etc/init/hw/init.rc" \
  "$M/system/system/etc/init:$M/x86_system/system/etc/init" \
  "$M/system_ext/etc/init:$M/x86_system_ext/etc/init" <<'EOF'
import os, re, sys
out = sys.argv[1]
KEEP = {"mkdir", "chown", "chmod", "symlink", "setprop", "write", "copy", "rm", "rmdir",
        "restorecon", "restorecon_recursive", "trigger"}
res, nfiles, ncmds = [], 0, 0

def blocks_of(path, skip_lines=frozenset()):
    """rc ファイルの on ブロックから、KEEP の命令だけを取り出す (skip_lines にある行は除く)"""
    text = open(path, errors="replace").read().replace("\\\n", " ")
    cur, blocks = None, []
    for raw in text.splitlines():
        l = raw.strip()
        if not l or l.startswith("#"):
            continue
        w = l.split()
        if w[0] == "on":
            cur = [l, []]; blocks.append(cur); continue
        if w[0] in ("service", "import"):
            cur = None; continue
        if cur is None or w[0] not in KEEP or l in skip_lines:
            continue
        if w[0] == "setprop" and len(w) > 1 and re.search(r"usb|adb", w[1]):
            continue
        cur[1].append(l)
    return [b for b in blocks if b[1]]

def emit(label, blocks):
    global nfiles, ncmds
    if not blocks:
        return
    nfiles += 1
    res.append(f"# --- {label}")
    for h, cmds in blocks:
        ncmds += len(cmds)
        res.append(h); res.extend("    " + c for c in cmds); res.append("")

# ColorOS の init.rc にだけある命令 (/data/oplus などの親ディレクトリを先に作る)。AOSP の init.rc にある行は除く
for pair in [a for a in sys.argv[2:] if "=" in a]:
    color, aosp = pair.split("=")
    aosp_lines = {l.strip() for l in open(aosp, errors="replace")}
    emit(os.path.relpath(color, "/root/coloros/mnt") + " (ColorOS だけの行)", blocks_of(color, aosp_lines))
for pair in [a for a in sys.argv[2:] if "=" not in a]:
    src, aosp = pair.split(":")
    have = set(os.listdir(aosp)) if os.path.isdir(aosp) else set()
    for fn in sorted(os.listdir(src)):
        p = os.path.join(src, fn)
        if fn in have or not fn.endswith(".rc") or not os.path.isfile(p):
            continue
        emit(os.path.relpath(p, "/root/coloros/mnt"), blocks_of(p))
open(out, "w").write("# ColorOS の init rc から取り出したアクションだけ (70_build_coloros_x86.sh が生成)\n\n" + "\n".join(res) + "\n")
print(f"  {nfiles} files, {ncmds} commands -> {out}")
EOF
chmod 0644 "$S/etc/init/coloros_x86_actions.rc"

# ================================================================ system_ext
step "system_ext: ColorOS から arm64 のネイティブを除き x86_64 のものに差し替え"
T=$B/sext
mkdir -p "$T"; "${RS[@]}" "$M/system_ext/" "$T/"
rm -rf "$T/lib64" "$T/lib" "$T/bin" "$T/apex" "$T/etc/init" "$T/etc/vintf" "$T/etc/linker.config.pb" \
       "$T"/etc/public.libraries-*.txt
find "$T" -type d -name oat -prune -exec rm -rf {} +
for d in bin apex etc/init etc/vintf etc/linker.config.pb; do
  [ -e "$M/x86_system_ext/$d" ] && "${RS[@]}" "$M/x86_system_ext/$d" "$(dirname "$T/$d")/"
done
# Qualcomm のハードウェア専用で x86_64 では動かず、常駐 (persistent) のため落ちては再起動を繰り返すアプリ
#   QCC              : Qualcomm の機能
#   OplusAtlasService: OPPO のメディアの場面判定 (com.oplus.atlas、プロセス com.oplus.persist.multimedia)。
#                      system の uid を共有するアプリ群の ABI が x86_64 に決まった起動では、OPPO 独自の arm64 の
#                      ライブラリ (libOplusAtlas.so) を読めずに落ち続ける (1 回の起動で 1700 回以上)
for a in app/QCC app/OplusAtlasService; do rm -rf "${T:?}/$a"; done
# 端末の種類: ColorOS の値 (phone) は消し、起動のたびに coloros_x86_formfactor.rc が bootconfig から決める。
# タブレットの機能フラグは、空の置き場所に起動時に重ねる (同じ rc)
sed -i '/^ro\.oplus\.image\.system_ext\.device_type=/d' "$T/etc/build.prop"
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_formfactor.xml") "$T/etc/permissions/coloros_x86_formfactor.xml"
install -d -o root -g root -m 0755 "$T/etc/coloros_x86"
install -o root -g root -m 0644 <(tr -d '\r' < "$SCRIPTS/x86/coloros_x86_tablet_features.xml") "$T/etc/coloros_x86/tablet_features.xml"
# 解像度切り替え (実機のパネル用) の機能フラグを外した写し。起動時に my_product の元のファイルに重ねる (同じ rc)
# (ファームに無ければ作らない。rc の重ねる命令は失敗するだけ)
DF=$M/my_product/etc/permissions/oplus.product.display_features.xml
if [ -f "$DF" ]; then
  # (resolution_switch の付く機能はみな外す。Find X9 には resolution_switch_disableauto_support もある)
  grep -vE 'name="oplus\.software\.[a-z0-9_.]*resolution_switch[a-z0-9_]*"' "$DF" > "$T/etc/coloros_x86/oplus.product.display_features.xml"
  chmod 0644 "$T/etc/coloros_x86/oplus.product.display_features.xml"
  [ "$(grep -c 'resolution_switch' "$T/etc/coloros_x86/oplus.product.display_features.xml")" = 0 ] || { echo "display_features の書き換えに失敗"; exit 1; }
else
  echo "  (このファームには $DF が無い)"
fi

# ================================================================ product
step "product: ColorOS + my_* の build.prop + 上書き設定"
T=$B/prod
mkdir -p "$T"; "${RS[@]}" "$M/product/" "$T/"
rm -rf "$T/lib64" "$T/lib" "$T/bin" "$T/etc/init" "$T/etc/vintf" "$T/etc/linker.config.pb" "$T"/etc/public.libraries-*.txt
find "$T" -type d -name oat -prune -exec rm -rf {} +
for d in etc/vintf etc/linker.config.pb; do
  [ -e "$M/x86_product/$d" ] && "${RS[@]}" "$M/x86_product/$d" "$(dirname "$T/$d")/"
done
# ColorOS の起動アニメーション (AOSP の bootanimation は /product/media を見る。形式は AOSP 用に直す)。
# ファームに無ければ AOSP の既定のアニメーションのまま
BA=/root/coloros/x86build/bootanimation_720.zip
BASRC=$M/my_product/media/bootanimation/bootanimation.zip
if [ -f "$BASRC" ]; then
  if [ ! -f "$BA" ]; then
    python3 -I "$SCRIPTS/73_convert_bootanim.py" "$BASRC" "$BA" 720
  fi
  install -d -o root -g root -m 0755 "$T/media"
  install -o root -g root -m 0644 "$BA" "$T/media/bootanimation.zip"
  # 横長の画面をタブレットとして使うとき用に、時計回りに 90 度 (反時計回りに 270 度) 回したもの
  # (起動時に coloros_x86_formfactor.rc が重ねる)
  BAR=/root/coloros/x86build/bootanimation_720_rot270.zip
  if [ ! -f "$BAR" ]; then
    python3 -I "$SCRIPTS/73_convert_bootanim.py" "$BASRC" "$BAR" 720 270
  fi
  install -d -o root -g root -m 0755 "$T/media/coloros_x86"
  install -o root -g root -m 0644 "$BAR" "$T/media/coloros_x86/bootanimation_rot270.zip"
else
  echo "  (このファームには起動アニメーション $BASRC が無い)"
fi
P=$T/etc/build.prop
{
  echo
  echo "# ===== ColorOS の my_* パーティションの build.prop (実機では ColorOS の init が読む)"
  for p in "${MY_PARTS[@]}"; do
    [ -f "$M/$p/build.prop" ] || continue
    echo "# --- $p"; grep -vE '^[[:space:]]*(#|import )' "$M/$p/build.prop" || true
  done
  echo
  # 実機用の ColorOS の値が、この仮想端末のハードウェアを表す AOSP x86_64 の vendor の値を上書きしないように、
  # 両方にあるキーは vendor の値をもう一度書く (端末の名前やビルド情報は ColorOS のまま)
  echo "# ===== AOSP x86_64 の vendor の値に戻すもの (ColorOS にもあるキー)"
  python3 -I - "$M/x86_vendor/build.prop" "$M/x86_vendor/default.prop" "$M/x86_odm/etc/build.prop" \
     --colors "$S/build.prop" "$B/sext/etc/build.prop" "$P" <<'EOF'
import sys
args = sys.argv[1:]
i = args.index("--colors")
def load(paths):
    d = {}
    for p in paths:
        try:
            for l in open(p, errors="replace"):
                l = l.strip()
                if l and not l.startswith("#") and "=" in l and not l.startswith("import "):
                    k, v = l.split("=", 1); d[k.strip()] = v.strip()
        except OSError:
            pass
    return d
vendor, color = load(args[:i]), load(args[i + 1:])
KEEP_COLOR = ("ro.product.", "ro.build.", "ro.system.", "ro.com.google.", "persist.sys.timezone", "ro.sf.lcd_density",
              "ro.product.cpu.", "ro.dalvik.vm.", "ro.zygote")
n = 0
for k, v in sorted(vendor.items()):
    if k in color and color[k] != v and not k.startswith(KEEP_COLOR):
        print(f"{k}={v}"); n += 1
print(f"# ({n} keys)")
EOF
  echo
  tr -d '\r' < "$SCRIPTS/x86/coloros_x86.prop"
  # ARM 翻訳層の設定 (後に書いたものが勝つ。ro.enable.native.bridge.exec=1 など)
  if [ -f /root/coloros/x86build/ndk_translation/ndk_translation.prop ]; then
    echo "# ARM 翻訳層 (libndk_translation)"
    cat /root/coloros/x86build/ndk_translation/ndk_translation.prop
  fi
} >> "$P"
# 画面の密度と端末の種類は、起動のたびに決める (どちらも ro. なので、build.prop に書くと最初の値に固定される)
#   ro.sf.lcd_density        : Cuttlefish の vendor の init が起動オプション --dpi (ro.boot.lcd_density) から入れる
#                              (ColorOS の 640 は実機の 1440p パネル用)
#   ro.build.characteristics : coloros_x86_formfactor.rc が bootconfig から入れる
sed -i -e '/^ro\.sf\.lcd_density=/d' -e '/^ro\.build\.characteristics=/d' "$P"

# ================================================================ fstab 追記分
FS1=$B/fstab_my_first_stage.txt
: > "$FS1"
for p in "${MY_PARTS[@]}"; do
  echo "$p /$p erofs ro wait,logical,first_stage_mount,slotselect,nofail" >> "$FS1"
done
# ColorOS の overlayfs 定義 (my_* のアプリ・設定を /product に重ねる)。存在しない下層は除く。
# lib/lib64 は重ねない (arm64 のライブラリが見えると、x86_64 側の同名ライブラリより先に見つかって失敗するため)。
# 定義は vendor の fstab にある (Qualcomm の機種は fstab.qcom。ほかの名前でも読めるように vendor/etc/fstab.* を全部見る)
FS2=$B/fstab_overlay.txt
python3 -I - "$FS2" "$M"/vendor/etc/fstab.* <<'EOF'
import os, sys
dst, srcs = sys.argv[1], sys.argv[2:]
MNT = "/root/coloros/mnt"
def host_path(p):
    top, _, rest = p.strip("/").partition("/")
    return os.path.join(MNT, top, rest)
out, seen = [], set()
for line in (l for src in srcs if os.path.isfile(src) for l in open(src, errors="replace")):
    if not line.startswith("overlay-overlay"):
        continue
    f = line.split()
    target, opts = f[1], f[3]
    if target in seen:   # the same mount in two fstab files: the first one
        continue
    seen.add(target)
    if target.rstrip("/").split("/")[-1] in ("lib", "lib64"):
        print("  skip (libs):", target); continue
    if not os.path.isdir(host_path(target)):
        print("  skip (no target):", target); continue
    new_opts, n = [], 0
    for o in opts.split(","):
        if o.startswith("lowerdir="):
            dirs = [d for d in o[len("lowerdir="):].split(":") if os.path.isdir(host_path(d))]
            o = "lowerdir=" + ":".join(dirs); n = len(dirs)
        new_opts.append(o)
    if n < 2:
        print("  skip (single layer):", target); continue
    f[3] = ",".join(new_opts)
    out.append("  ".join(f[:4] + ["defaults"]))
    print("  keep:", target, "layers=%d" % n)
open(dst, "w").write("\n".join(out) + "\n")
EOF

# ================================================================ vendor_boot (1 段目 fstab に my_*)
step "vendor_boot"
mkdir -p "$B/vb/rd"
"$OT/unpack_bootimg" --boot_img "$CFX/vendor_boot.img" --out "$B/vb" --format mkbootimg > "$B/vb/args.txt"
lz4 -dc "$B/vb/vendor_ramdisk00" > "$B/vb/rd.cpio"
( cd "$B/vb/rd" && cpio -idm --quiet < ../rd.cpio )
n=0
for f in "$B"/vb/rd/first_stage_ramdisk/system/etc/fstab.cf.* "$B"/vb/rd/first_stage_ramdisk/fstab.cf.*; do
  [ -f "$f" ] || continue; cat "$FS1" >> "$f"; n=$((n + 1))
done
[ "$n" -gt 0 ] || { echo "vendor_boot に 1 段目 fstab が見つからない"; find "$B/vb/rd" -name 'fstab*'; exit 1; }
find "$B/vb/rd" -exec touch -h -d @1230768000 {} +   # 日時を固定 (作り直しても同じ中身になるように。mkfs.erofs の -T と同じ)
( cd "$B/vb/rd" && find . -mindepth 1 | LC_ALL=C sort | cpio -o -H newc -R root:root --reproducible --quiet ) > "$B/vb/rd.new.cpio"
lz4 -l -12 --favor-decSpeed -f -q "$B/vb/rd.new.cpio" "$B/vb/vendor_ramdisk.new"
python3 -I - "$B/vb/args.txt" "$B/vb/vendor_ramdisk.new" "$OUT/vendor_boot.img" "$OT/mkbootimg" <<'EOF'
import shlex, subprocess, sys
args = shlex.split(open(sys.argv[1]).read())
new_rd, out, mkbootimg = sys.argv[2:5]
res, i = [], 0
while i < len(args):
    a = args[i]
    if a in ("--vendor_ramdisk", "--ramdisk"):
        res += [a, new_rd]; i += 2; continue
    if a in ("--ramdisk_type", "--ramdisk_name", "--vendor_ramdisk_fragment"):
        i += 2; continue
    res.append(a); i += 1
if "--vendor_ramdisk" not in res:
    res += ["--vendor_ramdisk", new_rd]
subprocess.check_call([mkbootimg] + res + ["--vendor_boot", out])
EOF
# salt は固定する (指定しないと毎回乱数になり、作り直すたびに中身が変わる。vbmeta で検証は切っているので値は何でもよい)
"$OT/avbtool" add_hash_footer --image "$OUT/vendor_boot.img" --partition_name vendor_boot \
  --partition_size "$(stat -c %s "$CFX/vendor_boot.img")" --key "$KEY" --algorithm SHA256_RSA4096 \
  --salt "$(printf 'coloros-x86 vendor_boot' | sha256sum | cut -c1-64)"

# ================================================================ odm (2 段目 fstab)
step "odm"
mkdir -p "$B/odm/src"
"$OT/fsck.erofs" --extract="$B/odm/src" --preserve "$XP/odm_a.img" >/dev/null
for f in "$M"/x86_vendor/etc/fstab.cf.*; do
  n=$(basename "$f")
  { cat "$f"; echo; echo "# --- ColorOS my_* partitions"; cat "$FS1"; echo "# --- ColorOS overlayfs"; cat "$FS2"; } > "$B/odm/src/etc/$n"
  chmod 0644 "$B/odm/src/etc/$n"
done
if [ -d "$SCRIPTS/odm_overlay_x86" ]; then
  ( cd "$SCRIPTS/odm_overlay_x86" && find . -type f ) | while read -r rel; do
    mkdir -p "$B/odm/src/$(dirname "$rel")"
    tr -d '\r' < "$SCRIPTS/odm_overlay_x86/$rel" > "$B/odm/src/$rel"; chmod 0644 "$B/odm/src/$rel"
  done
fi

# ================================================================ ファイルシステムイメージ (ラベルは ColorOS のポリシーで付ける)
FC=$M/system/system/etc/selinux/plat_file_contexts
mk() {  # 名前 マウント先 元ツリー file_contexts...
  local name=$1 mp=$2 src=$3 f; shift 3
  : > "$B/fc_$name.txt"
  for f in "$@"; do [ -f "$f" ] && cat "$f" >> "$B/fc_$name.txt"; done
  "$OT/mkfs.erofs" -zlz4 --mount-point="$mp" --file-contexts="$B/fc_$name.txt" -T 1230768000 \
    "$OUT/$name.img" "$src" > "$B/mkfs_$name.log" 2>&1 || { tail -20 "$B/mkfs_$name.log"; exit 1; }
  step "  $name.img $(( $(stat -c %s "$OUT/$name.img") / 1048576 )) MiB"
}
step "mkfs.erofs"
mk system / "$B/sys" "$FC"
mk system_ext /system_ext "$B/sext" "$FC" "$M/system_ext/etc/selinux/system_ext_file_contexts"
mk product /product "$B/prod" "$FC" "$M/product/etc/selinux/product_file_contexts"
mk odm /odm "$B/odm/src" "$FC" "$M/x86_vendor/etc/selinux/vendor_file_contexts" "$B/odm/src/etc/selinux/odm_file_contexts"

# ================================================================ super
step "super"
declare -A SRC=(
  [system]="$OUT/system.img" [system_ext]="$OUT/system_ext.img" [product]="$OUT/product.img"
  [vendor]="$XP/vendor_a.img" [odm]="$OUT/odm.img"
  [system_dlkm]="$XP/system_dlkm_a.img" [vendor_dlkm]="$XP/vendor_dlkm_a.img" [odm_dlkm]="$XP/odm_dlkm_a.img"
)
for p in "${MY_PARTS[@]}"; do SRC[$p]="$IMG/$p.img"; done
total=0; part_args=()
for p in "${!SRC[@]}"; do
  sz=$(stat -c %s "${SRC[$p]}"); sz=$(( (sz + 4095) / 4096 * 4096 )); total=$((total + sz))
  part_args+=( --partition "${p}_a:readonly:${sz}:google_dynamic_partitions_a" --image "${p}_a=${SRC[$p]}" )
  part_args+=( --partition "${p}_b:readonly:0:google_dynamic_partitions_b" )
done
GROUP=$(( total + 256 * 1024 * 1024 ))
DEVICE=$(( (GROUP + 512 * 1024 * 1024) / 4096 * 4096 ))
"$OT/lpmake" --metadata-size 65536 --super-name super --metadata-slots 3 --virtual-ab \
  --device "super:${DEVICE}" --group "google_dynamic_partitions_a:${GROUP}" --group "google_dynamic_partitions_b:0" \
  "${part_args[@]}" --sparse --output "$OUT/super.img"

# ================================================================ vbmeta (検証無効) とその他
"$OT/avbtool" make_vbmeta_image --key "$KEY" --algorithm SHA256_RSA4096 \
  --rollback_index 1749081600 --flags 3 --padding_size 4096 --output "$OUT/vbmeta.img"
for f in boot.img init_boot.img vbmeta_system.img vbmeta_system_dlkm.img vbmeta_vendor_dlkm.img \
         userdata.img android-info.txt fastboot-info.txt; do
  cp -f "$CFX/$f" "$OUT/$f"
done
# マウス: android-info.txt に mouse=supported があると、Cuttlefish がマウス (左・右・中ボタンとホイール) の
# 仮想デバイスを付け、ビューアーにマウスの入力が通る (assemble_cvd がこの鍵を読む。起動の引数では有効にできない)
grep -q '^mouse=' "$OUT/android-info.txt" || echo "mouse=supported" >> "$OUT/android-info.txt"
DATA_MB="${DATA_MB:-16384}"
truncate -s "${DATA_MB}M" "$OUT/userdata.img"
"$OT/resize.f2fs" "$OUT/userdata.img" > "$B/resize_userdata.log" 2>&1 || { echo "userdata の拡張に失敗"; tail -5 "$B/resize_userdata.log"; exit 1; }
ls -la "$OUT"
step "BUILD OK -> $OUT"
