#!/usr/bin/env bash
# x86_64 版の Google の部品 (Play 開発者サービス・Play ストア・WebView・Chrome) を、Google が配布している Android 16 の
# エミュレーター用のイメージ (Android SDK の system-images;android-36.1;google_apis_playstore;x86_64・r04。dl.google.com) から
# 取り出す (2026-11-28)。81_build_pc_images.sh が odm の /odm/cxgapps に入れ、/product の重ね合わせのいちばん上に置く。
#   なぜ: ColorOS に入っている Google の部品はスマートフォン用の arm64 で、x86 では ARM 翻訳層を通して動く。
#         Play 開発者サービスは翻訳層の中で落ち、WebView はそもそも選ばれていなかった (候補の一覧が AOSP の WebView だけ)。
#         Google のログインの画面は WebView でできているので、ログインを押してもすぐに戻っていた
#   出力: /root/coloros/pc/gapps/out/{priv-app,app,permissions,overlay}
# 使い方 (WSL 内): bash /root/coloros/prepare_pc_gapps.sh   (REBUILD=1 で取り出し直す)
set -euo pipefail
OT=/root/coloros/otatools/bin
G=/root/coloros/pc/gapps
REPO=https://dl.google.com/android/repository/sys-img/google_apis_playstore
PKG="system-images;android-36.1;google_apis_playstore;x86_64"
ZIP=x86_64-36.1_r04.zip
O=$G/out
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }
if [ -f "$O/.done" ] && [ "${REBUILD:-0}" != 1 ]; then echo "already prepared: $O"; exit 0; fi
mkdir -p "$G/dl"
if [ ! -f "$G/dl/$ZIP" ]; then
  step "ダウンロード: $ZIP"
  curl -sSfL -o "$G/dl/$ZIP.part" "$REPO/$ZIP"
  mv "$G/dl/$ZIP.part" "$G/dl/$ZIP"
fi
# 配布元の一覧 (sys-img2-3.xml) にある SHA-1 と比べる
curl -sSfL -o "$G/dl/sys-img2-3.xml" "$REPO/sys-img2-3.xml"
want=$(python3 -I - "$G/dl/sys-img2-3.xml" "$PKG" "$ZIP" <<'EOF'
import re, sys
x = open(sys.argv[1], encoding="utf-8").read()
i = x.find('path="%s"' % sys.argv[2]); blk = x[i:x.find("</remotePackage>", i)]
for a in re.findall(r"<archive>(.*?)</archive>", blk, re.S):
    if "<url>%s</url>" % sys.argv[3] in a:
        print(re.search(r"<checksum[^>]*>([0-9a-f]+)</checksum>", a).group(1))
EOF
)
have=$(sha1sum "$G/dl/$ZIP" | cut -d' ' -f1)
[ -n "$want" ] && [ "$want" = "$have" ] || { echo "SHA-1 が合わない ($have / 一覧 $want)"; exit 1; }
step "SHA-1 OK ($have)"

step "取り出し (system.img -> super -> product・system_ext)"
W=$G/work; rm -rf "$W" "$O"; mkdir -p "$W/x" "$W/super" "$W/prod" "$O"
unzip -q -o "$G/dl/$ZIP" x86_64/system.img -d "$W/x"
L=$(losetup -P -f --show -r "$W/x/x86_64/system.img"); sleep 1
dd if="${L}p2" of="$W/super/super.img" bs=16M status=none
losetup -d "$L"; rm -f "$W/x/x86_64/system.img"
( cd "$W/super" && "$OT/lpunpack" -p product super.img . > /dev/null )
rm -f "$W/super/super.img"
"$OT/fsck.erofs" --extract="$W/prod" "$W/super/product.img" > /dev/null
P=$W/prod
step "部品"
# priv-app: Play 開発者サービス・Play ストア (ColorOS の Phonesky と同じ名前のディレクトリは中身が混ざるので名前を変える)
install -D -m 0644 "$P/priv-app/PrebuiltGmsCore/PrebuiltGmsCore.apk" "$O/priv-app/PrebuiltGmsCore/PrebuiltGmsCore.apk"
install -D -m 0644 "$P/priv-app/Phonesky/Phonesky.apk" "$O/priv-app/PhoneskyX86/PhoneskyX86.apk"
# app: WebView・Trichrome (WebView と Chrome が共有するライブラリ)・Chrome。どれも「小さな代わり (-Stub)」と圧縮した本体
# (.apk.gz) の組で、初回起動で Android が本体を展開して入れる (AOSP の圧縮したシステムアプリの仕組み)
for n in WebViewGoogle TrichromeLibrary Chrome; do
  install -D -m 0644 "$P/app/$n-Stub/$n-Stub.apk" "$O/app/$n-Stub/$n-Stub.apk"
  install -D -m 0644 "$P/app/$n/$n.apk.gz" "$O/app/$n/$n.apk.gz"
done
# 特権の許可の一覧 (この版の Play 開発者サービス・Play ストアが求めるもの。ColorOS の一覧に足す)
install -D -m 0644 "$P/etc/permissions/privapp-permissions-google-p.xml" "$O/permissions/cx-emu-privapp-permissions-google-p.xml"
# 足すだけにする (ColorOS のアプリから許可を取り上げる「deny」は除く)
sed -i '/<deny-permission/d' "$O/permissions/cx-emu-privapp-permissions-google-p.xml"
# WebView の候補の一覧を com.google.android.webview にする上書き (framework-res への RRO)
install -D -m 0644 "$P/overlay/GoogleWebViewOverlay.apk" "$O/overlay/GoogleWebViewOverlay.apk"
rm -rf "$W"
touch "$O/.done"
step "OK: $O ($(du -sh "$O" | cut -f1))"
