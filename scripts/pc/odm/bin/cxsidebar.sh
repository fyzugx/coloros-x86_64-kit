#!/system/bin/sh
# ColorOS x86 PC (2026-11-28): ColorOS のスマートサイドバー (com.coloros.smartsidebar) の取っ手 (画面の端の細い縦棒。
# 窓の名前 OplusOSEdgeFloatBar) が画面の端から外れて取り残されたら、サイドバーを起動し直す (coloros_x86_pc.rc の cx_sidebar。
# 起動完了から常駐する)。
# この PC 版の画面は、本来の向きが縦 (1080x1920) で、それを横に回して (回転 90 度) 使っている。サイドバーは画面が縦向きの
# ときに取っ手の位置 (縦の画面の右端 x=1070) を決めると、横向きに戻ったあとも追いつかずに、横向きの画面の真ん中あたりに
# 残ることがあった (新しいディスクの初回起動で、3 回のうち 2 回。毎回ではない)。起動し直すと、横向きで位置を決め直す。
# (サイドバーは画面の本来の幅 1080 からこの画面をスマートフォンとみなし、横向き (回転 90 度) で 3 ボタンのナビゲーションの
# ときは、スマートフォンでは右に来るナビゲーションバーを避けて取っ手を左端に置く。それは ColorOS の決まりのままにする)
# 見張りは軽くする: ふだんはサイドバー自身が書く取っ手の場所 (Settings.Secure の sidebar_scene_region。「左 上 右 下」) と
# 回転の設定だけを 30 秒ごとに読み (起動直後の 15 分は 20 秒ごと)、外れていそうなときだけ窓の一覧 (dumpsys) で確かめる。
# 結果は debug.coloros_x86.sidebar に残す (調べるとき用。ok = 端にある / restarted N = N 回起動し直した / waiting = 待っている)
P=com.coloros.smartsidebar:edgepanel

# 横向きに固定する起動 (起動設定 androidboot.coloros_x86.user_rotation=1) だけ
[ "$(getprop ro.boot.coloros_x86.user_rotation)" = 1 ] || exit 0
setprop debug.coloros_x86.sidebar waiting

W=                  # 横向きの画面の幅 (横向きに固定されたら 1 回だけ dumpsys で読む)
restarts=0 recent=0 # 起動し直した回数 (全部・この 30 分)
t=0
while :; do
  if [ $t -lt 900 ]; then sleep 20; t=$((t + 20)); else sleep 30; t=$((t + 30)); fi
  [ $((t % 1800)) -eq 0 ] && recent=0
  # 横向きに固定されているときだけ見る (自動回転にしているときや、縦向きの間は見送る)
  [ "$(settings get system accelerometer_rotation)" = 0 ] && [ "$(settings get system user_rotation)" = 1 ] || continue
  if [ -z "$W" ]; then
    dumpsys window displays | grep -q "mRotation=1" || continue
    W=$(dumpsys window displays | grep -oE 'cur=[0-9]+x[0-9]+' | head -n 1 | sed 's/cur=//; s/x.*//')
    [ -n "$W" ] || continue
    setprop debug.coloros_x86.sidebar ok
  fi
  # 取っ手の場所 (「左 上 右 下」。サイドバーを使わない設定・隠れているときは 0 0 0 0 か空)
  set -- $(settings get secure sidebar_scene_region 2>/dev/null)
  [ $# -eq 4 ] && [ "$3" != 0 ] || continue
  [ "$1" -gt 0 ] && [ "$3" -lt "$W" ] || continue
  # 外れていそう: 窓の一覧で確かめる (回転の直後なら、サイドバーが追いつくのを待つ)
  sleep 5
  f=$(dumpsys window windows | sed -n '/OplusOSEdgeFloatBar}:/,/Window #/p' \
    | grep -oE 'frame=\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]' | head -n 1)
  [ -n "$f" ] || continue
  x1=$(echo "$f" | sed -E 's/^frame=\[(-?[0-9]+),.*/\1/')
  x2=$(echo "$f" | sed -E 's/^.*\]\[(-?[0-9]+),.*/\1/')
  [ "$x1" -gt 0 ] && [ "$x2" -lt "$W" ] || continue
  if [ $recent -ge 3 ]; then
    continue   # 30 分に 3 回まで (起動し直しても直らないときに繰り返さない)
  fi
  log -t cxsidebar "float bar is not at the edge ($f, screen width $W): restarting the sidebar"
  restarts=$((restarts + 1)) recent=$((recent + 1))
  pid=$(pidof "$P")
  if [ -n "$pid" ]; then
    kill "$pid"
    sleep 3
    [ "$(pidof "$P")" = "$pid" ] && kill -9 "$pid"
  fi
  # SystemUI がサイドバーのサービスにつないだままなので、Android がすぐに起動し直す
  setprop debug.coloros_x86.sidebar "restarted $restarts"
done
