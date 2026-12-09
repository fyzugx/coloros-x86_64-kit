#!/system/bin/sh
# ColorOS on AOSP x86_64: 起動後の調整 (init が sys.boot_completed=1 のたびに root で 1 回動かす)
#   1. 初期設定 (ColorOS の bootreg と Google の SetupWizard): PC では初期設定の画面をそのまま出し、終わるのを待ってから
#      ホームを整える (下の 7・8)。仮想端末 (ブラウザーの画面) と、PC の「初期設定を飛ばす」起動項目 (ro.setupwizard.mode が
#      DISABLED) では、設定済みにしてウィザードを止め、ホームへ移る
#   2. 壁紙: 既定の動く壁紙 (動画) は arm64 の再生ライブラリ頼みで真っ黒になるので、静止画の壁紙にする
#      (壁紙が黒いと、ColorOS は文字やアイコンを壁紙に合わせた暗い色で描くので、画面がほぼ何も見えなくなる)
#   3. 文字の太さ (font_variation_settings): 未設定時の ColorOS の既定値 (4646) は、可変フォント (OSans) の
#      指定として AOSP の文字描画に渡ると、どの文字も描かれなくなる。1226 (標準) に固定する。
#      変えたときは SystemUI とランチャーを再起動する (起動時に読んだ書体を使い続けるため)
#   4. 電池: Cuttlefish の仮想電池は 85% で充電し続けるため、ColorOS が「充電制限を 80% に設定」ダイアログや
#      「充電電圧が高すぎます」通知を出す。電源につながっていない 85% に見せて止める (再起動のたびに戻るので毎回)。
#      ただし PC で本物の電池がある (ノートパソコン) ときは何もしない (電池の HAL が本物の値を出す。scripts/pc/patch_health.py。
#      unplug をすると、それ以降の本物の値の更新も止まってしまう。2026-11-28)
#   5. 画面が消えるまでの時間 (30 分)
#   6〜8. 画面の形に合わせた調整 (回転の固定・ホームの並べ直し・タブレットのホームの余白)。詳しくは各段の説明
# 引数 postfs: /data がつながった直後 (system_server より前) に呼ばれる。画面の大きさ・密度を前回から変えたときは、
# Android が最初の起動時に記録して使い続ける「安定した画面の大きさ」(/data/system/display-manager-state.xml) を消して、
# 今の画面で記録し直させる。古いままだと、SystemUI がパンチホールの位置を計算し間違えて、ステータスバーの時計を
# 画面の外に置く (2560x1600 のタブレットから 720x1600 のスマートフォンに戻したときなど)
if [ "$1" = postfs ]; then
  cur="$(getprop ro.boot.coloros_x86.display)"
  last="$(cat /data/system/coloros_x86_display 2>/dev/null)"
  if [ -n "$cur" ] && [ "$cur" != "$last" ]; then
    rm -f /data/system/display-manager-state.xml
    echo "$cur" > /data/system/coloros_x86_display
    log -t coloros_x86 "post-fs-data: display changed (${last:-none} -> $cur), stable display size reset"
  fi
  exit 0
fi
# 4 の電池を偽る (PC で本物の電池があるときは偽らない)。本物の電池 = 種類が Battery で、マウスなどの機器の電池
# (scope が Device) ではないもの (Android の電池の HAL と同じ選び方)
fake_battery() {
  if [ "$(getprop ro.boot.coloros_x86.platform)" = pc ]; then
    for d in /sys/class/power_supply/*; do
      [ "$(cat "$d/type" 2>/dev/null)" = Battery ] || continue
      [ "$(cat "$d/scope" 2>/dev/null)" = Device ] && continue
      log -t coloros_x86 "boot: real battery $(basename "$d"), not faking the battery state"
      return 0
    done
  fi
  dumpsys battery unplug > /dev/null 2>&1
  dumpsys battery set status 3 > /dev/null 2>&1
}
# 引数 early: 起動の早い段階 (zygote の開始時) に呼ばれ、電池のサービスができるのを待って 4 だけを行う
if [ "$1" = early ]; then
  i=0
  while [ $i -lt 300 ]; do
    service check battery 2>/dev/null | grep -q ": found" && break
    sleep 1; i=$((i + 1))
  done
  fake_battery
  exit 0
fi
# unplug だけだと、電池の状態は「充電中」(status 2) のまま残るので、状態も「放電中」(status 3) にする
fake_battery
#   6. 画面の回転: 横長の画面をタブレットとして使うとき (起動スクリプトが androidboot.coloros_x86.user_rotation=1 を
#      渡す) は、自動回転を止めて横向き (回転 90 度) に固定する。縦長のパネルを 270 度回して取り付けたことに
#      しているので (coloros_x86_formfactor.rc)、回転 0 のままだと映像が横倒しになる。
#      設定は残るので、次からは起動の途中 (ロック画面) から正しい向きになる。スマートフォンに戻したときは元に戻す。
#      最初の起動では初期設定の画面が横倒しで出ているので、ほかの調整より先 (ここ) で固定する。初期設定を終えると
#      自動回転がオンに戻ることがあるので (2026-12-04)、終わった後 (下の 7 の前) にもう一度見る
lock_rotation() {
  if [ "$(getprop ro.boot.coloros_x86.user_rotation)" = 1 ]; then
    if [ "$(settings get system user_rotation)" != 1 ] || [ "$(settings get system accelerometer_rotation)" != 0 ]; then
      settings put system accelerometer_rotation 0
      settings put system user_rotation 1
      settings put global coloros_x86_rotation_locked 1
      log -t coloros_x86 "boot: rotation locked to 90 (tablet on a landscape screen)"
    fi
  elif [ "$(settings get global coloros_x86_rotation_locked)" = "1" ]; then
    settings put system user_rotation 0
    settings put system accelerometer_rotation 1
    settings put global coloros_x86_rotation_locked 0
    log -t coloros_x86 "boot: rotation unlocked"
  fi
}
lock_rotation
#   4b. それでも ColorOS の電池アプリは「充電制限を 80% に設定」ダイアログを出す (電池の状態によらず、一度キャンセル
#       しても次の起動でまた出る)。出ていたら、画面の部品の一覧からキャンセルの位置を探して押す (最後にも待って見る)
dismiss_charge_dialog() {
  dumpsys window 2>/dev/null | grep -q "mCurrentFocus=.*com.oplus.battery" || return 1
  uiautomator dump /data/local/tmp/coloros_x86_ui.xml > /dev/null 2>&1
  # キャンセルはダイアログの 2 番目のボタン (android:id/button2)。表示の言語によらず探せる
  b=$(grep -oE 'resource-id="android:id/button2"[^>]*package="com.oplus.battery"[^>]*bounds="\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]"' \
        /data/local/tmp/coloros_x86_ui.xml 2>/dev/null | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]' | head -1)
  rm -f /data/local/tmp/coloros_x86_ui.xml
  [ -n "$b" ] || return 1
  set -- $(echo "$b" | tr '[],' '   ')
  input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
  log -t coloros_x86 "boot: dismissed the charge limit dialog"
}
dismiss_charge_dialog
#   4c. このダイアログは ColorOS の電池アプリの「充電保護のおすすめ」(regular_charge_protect_recommend_alert)。充電保護
#       (Settings.System の regular_charge_protection_switch_state) がオフのときに出るので、PC では最初からオンにする
#       (PC には ColorOS の充電の HAL が無いので、オンでも充電は何も変わらない。2026-11-29。キャンセルで閉じても
#       起動のたびや Android の枠組みの再起動のたびに出直し、出ている間は ほかのアプリの画面に入れなかった)
if [ "$(getprop ro.boot.coloros_x86.platform)" = pc ] && [ "$(settings get system regular_charge_protection_switch_state)" != 1 ]; then
  settings put system regular_charge_protection_switch_state 1
  log -t coloros_x86 "boot: charge protection on (stops the charge limit recommendation dialog)"
fi
#   4d. ColorOS の「すりガラス」の背景 (Settings.System の system_material_blur_enable): ランチャーのフォルダー・Dock や
#       COUI の部品は、OPPO だけの描画の機能 (RenderNode の背景の効果 setBackdropRenderEffect) で後ろをぼかす。この版の
#       描画部品 (AOSP の HWUI) には無く、colorosx86 で何もしない関数にしているので、入っているとその背景が黒く塗られた
#       (VMware・2026-11-29)。切ると ColorOS は ぼかさない半透明の背景で描く。起動のたびに切り、切ったときはランチャーを
#       起動し直す (ランチャーは起動したときの値で描く)
if [ "$(settings get system system_material_blur_enable)" != 0 ]; then
  settings put system system_material_blur_enable 0
  am force-stop com.android.launcher > /dev/null 2>&1
  log -t coloros_x86 "boot: material blur off (no backdrop blur in this build; it drew black backgrounds)"
fi
#   5. 画面が消えるまでの時間: 既定の 30 秒は、ブラウザーの画面で操作する仮想端末には短すぎるので 30 分にする。
#      最初の 1 回だけ (印を残す。後で利用者が変えた値は上書きしない)
if [ "$(settings get global coloros_x86_timeout_set)" != "1" ]; then
  settings put system screen_off_timeout 1800000
  settings put global coloros_x86_timeout_set 1
  sync
  log -t coloros_x86 "boot: screen_off_timeout -> 30 min"
fi
#   (1・3) 初期設定ウィザードと文字の太さ。ホームを並べ直す (下の 7・8) より先に、ホームが出る状態にしておく
restart_ui=0
in_setup=0
if [ "$(settings get global device_provisioned)" = "1" ] && [ "$(settings get secure user_setup_complete)" = "1" ]; then
  :
elif [ "$(getprop ro.boot.coloros_x86.platform)" = pc ] && [ "$(getprop ro.setupwizard.mode)" != DISABLED ]; then
  # 初期設定の画面を出したままにする (終わるまで下の 7 の前で待つ)
  in_setup=1
  log -t coloros_x86 "boot: setup screens running (waiting for them to finish)"
else
  settings put global device_provisioned 1
  settings put secure user_setup_complete 1
  for p in com.google.android.setupwizard com.google.android.apps.setupwizard.searchselector; do
    pm disable "$p" > /dev/null 2>&1 && log -t coloros_x86 "boot: disabled $p"
  done
  am start -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null 2>&1
  log -t coloros_x86 "boot: setup marked complete, went home"
fi
pm disable com.android.wallpaper.livepicker/com.android.wallpaper.livepicker.service.video.Lighthouse2VideoWallpaper > /dev/null 2>&1
#   2b. 既定の動く壁紙は機種ごとに違う (Find X9 Ultra は Lighthouse2、Find X9 は Zhujiang1。2026-12-04)。今の壁紙が
#       livepicker の動画の壁紙なら、その部品も止める (Android が既定の静止画の壁紙に戻す)。初期設定の画面を出したときは、
#       ColorOS が初期設定の最後に動画の壁紙を入れるので、終わった後 (下の 1b) にもう一度見る (2026-12-05)
fix_wallpaper() {
  for c in $(dumpsys wallpaper 2>/dev/null | grep -oE 'mWallpaperComponent=ComponentInfo\{com\.android\.wallpaper\.livepicker/[A-Za-z0-9_.]*\.video\.[A-Za-z0-9_]*\}' |
               sed 's/.*{//; s/}$//' | sort -u); do
    pm disable "$c" > /dev/null 2>&1 && log -t coloros_x86 "boot: disabled the video wallpaper $c"
  done
}
fix_wallpaper
if [ "$(settings get system font_variation_settings)" != "1226" ]; then
  settings put system font_variation_settings 1226
  restart_ui=1
  log -t coloros_x86 "boot: font_variation_settings -> 1226"
fi
if [ "$restart_ui" = 1 ]; then
  sleep 2
  for p in com.android.systemui com.android.launcher; do
    pid=$(pidof "$p") && kill "$pid"
  done
  log -t coloros_x86 "boot: restarted SystemUI and launcher"
  if [ "$in_setup" = 1 ]; then
    # 初期設定の画面も前の文字の太さで描かれていて、文字が出ない。その画面のアプリを止めて出し直させる
    # (下の HOME で出し直す。起動の直後なので、まだ最初の画面にいる)
    fp=$(dumpsys window 2>/dev/null | sed -n 's/.*mCurrentFocus=Window{[^ ]* [^ ]* \([^/}]*\).*/\1/p' | head -1)
    case "$fp" in
      ""|com.android.systemui|com.android.launcher) ;;
      *) am force-stop "$fp" > /dev/null 2>&1; log -t coloros_x86 "boot: restarted the setup screen ($fp)";;
    esac
  fi
  sleep 3
  am start -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null 2>&1
fi
#   1b. 初期設定の画面を出しているときは、終わるのを待ってからホームを整える (ホームは初期設定の後に初めて出る)。
#       待つ間も 4b のダイアログを見る。終わったら壁紙 (2b) と回転の固定 (6) をもう一度見る
if [ "$in_setup" = 1 ]; then
  while [ "$(settings get secure user_setup_complete)" != "1" ]; do
    dismiss_charge_dialog
    sleep 5
  done
  log -t coloros_x86 "boot: setup screens finished"
  sleep 5
  fix_wallpaper
  lock_rotation
fi
#   7. ホームの並び: 端末の種類 (スマートフォン / タブレット) か、画面の dp の大きさ (描画の解像度 ÷ 密度) を変えて
#      起動したときは、前の並びの記録が残っているとホームが崩れる (アイコンが巨大になる・上が画面の外にはみ出す・縦向き用の
#      並びのままになるなど) ので、ランチャーのデータを消して初めから並べ直させる (ホームに置いたアイコンの配置は既定に戻る)。
#      ランチャーは起動時の密度 (ro.sf.lcd_density) と描画の解像度 (wm size。PC 版で変えたときは Override) で並べるので、
#      その dp の大きさで見る (解像度を変えても密度が比例していれば同じ並び。拡大/縮小 (wm density) はランチャーに効かない)。
#      ランチャーは回転を固定した後 (上の 6) で並べ直させる。印がないときは従来の既定 (720x1600 のスマートフォン) とみなす
home_dp() {  # $1 種類, $2 WxH, $3 密度 -> 種類-<幅>x<高さ>dp
  w=${2%x*}; h=${2#*x}; d=$3
  case "$w$h$d" in *[!0-9]*|"") echo "$1-$2-$3"; return;; esac
  [ "$d" -gt 0 ] || d=160
  echo "$1-$(( (w * 160 + d / 2) / d ))x$(( (h * 160 + d / 2) / d ))dp"
}
home_size=$(wm size | sed -n 's/^Override size: //p')
[ -n "$home_size" ] || home_size=$(wm size | sed -n 's/^Physical size: //p')
home_type=$(getprop ro.boot.coloros_x86.device_type); [ -n "$home_type" ] || home_type=phone
home_mode=$(home_dp "$home_type" "$home_size" "$(getprop ro.sf.lcd_density)")
last_mode="$(settings get global coloros_x86_home_mode)"
{ [ -z "$last_mode" ] || [ "$last_mode" = "null" ]; } && last_mode="phone-720x1600-320"
# 以前の形 (種類-WxH-密度) の記録は dp の形に直して比べる
case "$last_mode" in
  *dp) ;;
  *-*x*-*) t=${last_mode%%-*}; r=${last_mode#*-}; last_mode=$(home_dp "$t" "${r%-*}" "${r##*-}");;
esac
HOME_OVERLAY=com.android.shell:coloros_x86_home
if [ "$home_mode" != "$last_mode" ]; then
  cmd overlay disable "$HOME_OVERLAY" > /dev/null 2>&1
  pm clear com.android.launcher > /dev/null 2>&1
  settings put global coloros_x86_home_mode "$home_mode"
  sync
  am start -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null 2>&1
  log -t coloros_x86 "boot: home layout reset for $home_mode (was $last_mode)"
fi
#   8. タブレットのホームの 1 行目がステータスバーに潜らないようにする。ColorOS のタブレットのホームは横向きで
#      10 列 x 6 行・正方形のマス目 (ホームの横幅 ÷ 10) で、OPPO Pad (縦横比 約 1.4) なら縦に収まるが、それより横長の
#      画面 (16:9 など) では 6 行が収まらず、1 行目 (Google の検索バーなど) がステータスバーの下に潜る。
#      ホームの左右の余白 (ランチャーの整数リソース oplusLayoutWorkspacePaddingHorBigScreenDp、既定 8dp) を、実行時の
#      リソースの上書き (fabricated overlay。/data に残り、次からも効く) で広げてマス目を小さくする。
#      ランチャーはマス目を小さくするほどマス目全体を下げる (1 行目の上端 = 定数 - 2 x マス目) ので、今の配置を測って
#      必要なマス目の大きさと余白を計算し、ランチャーを起動し直して確かめる (足りなければ少し広げてやり直す)
home_measure() {  # 出力: "1 行目の上端 マス目の高さ ホームの横幅" (測れなければ空)
  dumpsys activity com.android.launcher/.Launcher > /data/local/tmp/coloros_x86_home.txt 2>/dev/null
  line=$(grep -m1 -E "OplusCellLayout\{.* -?[0-9]+,-?[0-9]+--?[0-9]+,-?[0-9]+ " /data/local/tmp/coloros_x86_home.txt)
  top=$(echo "$line" | sed -E 's/.* (-?[0-9]+),(-?[0-9]+)-(-?[0-9]+),(-?[0-9]+) .*/\2/')
  cell=$(grep -m1 -oE "cellHeight=[0-9]+" /data/local/tmp/coloros_x86_home.txt | cut -d= -f2)
  if [ -z "$cell" ] && [ -n "$top" ]; then  # フォルダーが無いと cellHeight が出ないので、高さ ÷ 6 行で代える
    bottom=$(echo "$line" | sed -E 's/.* (-?[0-9]+),(-?[0-9]+)-(-?[0-9]+),(-?[0-9]+) .*/\4/')
    cell=$(( (bottom - top) / 6 ))
  fi
  width=$(grep -m1 -E "app:id/workspace " /data/local/tmp/coloros_x86_home.txt | sed -E 's/.* (-?[0-9]+),(-?[0-9]+)-(-?[0-9]+),(-?[0-9]+) .*/\3/')
  bottom=$(echo "$line" | sed -E 's/.* (-?[0-9]+),(-?[0-9]+)-(-?[0-9]+),(-?[0-9]+) .*/\4/')
  rm -f /data/local/tmp/coloros_x86_home.txt
  # 配置が終わる前 (大きさ 0) の値は使わない
  [ -n "$top" ] && [ -n "$bottom" ] && [ "$bottom" -gt "$top" ] && [ -n "$cell" ] && [ "$cell" -gt 0 ] \
    && [ -n "$width" ] && [ "$width" -gt 0 ] && echo "$top $cell $width"
}
home_kick() {  # ランチャーを起動し直す
  pid=$(pidof com.android.launcher) && kill "$pid"
  sleep 3
  am start -a android.intent.action.MAIN -c android.intent.category.HOME > /dev/null 2>&1
}
home_wait() {  # ランチャーが並べ終わるまで待つ (最長 $1 秒)。データを消した直後のランチャーは、ホームを描かないまま
               # (画面が黒いまま) 止まることがあるので、30 秒ごとに起動し直す
  i=0; m=""
  while [ $i -lt "$1" ]; do
    m=$(home_measure) && [ -n "$m" ] && return 0
    sleep 3; i=$((i + 3))
    [ $((i % 30)) -eq 0 ] && home_kick
  done
  return 1
}
home_restart() { home_kick; home_wait 90; }
# 余白の目標はステータスバーの高さで決まり、ステータスバーは拡大/縮小 (PC 版の wm density) で大きさが変わるので、
# 並び (home_mode) と今の密度の組ごとに合わせる
pad_dens=$(wm density | sed -n 's/^Override density: //p')
[ -n "$pad_dens" ] || pad_dens=$(getprop ro.sf.lcd_density)
pad_key="$home_mode@$pad_dens"
pad_state="$(settings get global coloros_x86_home_pad)"
if [ "$(getprop ro.boot.coloros_x86.device_type)" = tablet ]; then
  case "$pad_state" in
    "$pad_key:"*)
      # この画面の設定ではもう合わせてある。ただし実行時の上書き (fabricated overlay) は、この環境では再起動で
      # 消える (/data/resource-cache から無くなる) ので、記録した余白で作り直してランチャーを起動し直す
      pad=${pad_state#*:}
      if [ -n "$pad" ] && [ "$pad" -gt 8 ] 2>/dev/null && \
         ! cmd overlay list com.android.launcher 2>/dev/null | grep -q "\[x\] $HOME_OVERLAY"; then
        cmd overlay fabricate --target com.android.launcher --name coloros_x86_home \
          com.android.launcher:integer/oplusLayoutWorkspacePaddingHorBigScreenDp 0x10 "$pad" > /dev/null 2>&1
        cmd overlay enable "$HOME_OVERLAY" > /dev/null 2>&1
        home_kick
        log -t coloros_x86 "boot: home side padding ${pad}dp re-applied"
      fi
      ;;
    *)
      dpi=$(getprop ro.sf.lcd_density)
      # ステータスバーの高さ (隠れている間は 0 と出るので、いちばん大きい値。読めなければ 32dp とみなす)
      sb=$(dumpsys window 2>/dev/null | grep -oE "type=statusBars frame=\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]" | sed -E 's/.*\]\[[0-9]+,([0-9]+)\]/\1/' | sort -n | tail -1)
      [ -n "$sb" ] && [ "$sb" -ge 10 ] || sb=$(( 32 * dpi / 160 ))
      # 目標: 1 行目の上端をステータスバーの高さの 5/12 まで下げる (アイコンや検索バーはマス目の中で上下中央に
      # 描かれるので、これでステータスバーの下から始まる。1920x1080・216dpi では上端 約 18px、余白 約 150dp)
      target=$(( sb * 5 / 12 ))
      # 前の上書きを外して、ColorOS 本来の並びを測る
      if cmd overlay list com.android.launcher 2>/dev/null | grep -q "\[x\] $HOME_OVERLAY"; then
        cmd overlay disable "$HOME_OVERLAY" > /dev/null 2>&1
        home_restart
      fi
      # 初めての起動やホームを並べ直した直後は、ランチャーが並べ終わるまで時間がかかる (最長 3 分待つ)
      home_wait 180
      pad=8 measured=0
      for try in 1 2 3; do
        set -- $m
        [ $# -eq 3 ] || break
        measured=1
        top=$1 cell=$2 width=$3
        [ "$top" -ge "$target" ] && break
        # 1 行目の上端 = k - 2 x マス目。上端を target にするマス目の大きさから、左右の余白を求める (dp に切り上げ)
        k=$(( top + 2 * cell ))
        want=$(( (k - target) / 2 ))
        [ "$want" -gt 40 ] || break
        padpx=$(( (width - 10 * want + 1) / 2 ))
        newpad=$(( (padpx * 160 + dpi - 1) / dpi ))
        [ "$newpad" -le "$pad" ] && newpad=$(( pad + 8 ))
        [ "$newpad" -le 400 ] || break
        pad=$newpad
        cmd overlay fabricate --target com.android.launcher --name coloros_x86_home \
          com.android.launcher:integer/oplusLayoutWorkspacePaddingHorBigScreenDp 0x10 "$pad" > /dev/null 2>&1
        cmd overlay enable "$HOME_OVERLAY" > /dev/null 2>&1
        log -t coloros_x86 "boot: home side padding -> ${pad}dp (row 1 top ${top}px < ${target}px, cell ${cell}px, try $try)"
        home_restart || break
        m=$(home_measure)
      done
      # 測れたときだけ「合わせた」印を残す (測れなかったときは次の起動でやり直す)
      [ "$measured" = 1 ] && settings put global coloros_x86_home_pad "$pad_key:$pad"
      ;;
  esac
elif [ -n "$pad_state" ] && [ "$pad_state" != "null" ]; then
  cmd overlay disable "$HOME_OVERLAY" > /dev/null 2>&1
  settings delete global coloros_x86_home_pad > /dev/null 2>&1
fi
# 最後に 4b をもう一度。電池アプリはダイアログを起動の直後に作るが、画面に出すのはロック画面を開いた後などで、
# 電池の状態を変えても電池アプリを起動し直しても出る。出るまで最長 10 分、10 秒ごとに見て、出たら閉じる
i=0
while [ $i -lt 600 ]; do
  dismiss_charge_dialog && break
  sleep 10; i=$((i + 10))
done
