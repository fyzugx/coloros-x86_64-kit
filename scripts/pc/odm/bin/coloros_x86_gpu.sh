#!/system/bin/sh
# ColorOS x86 (PC): 画面を出している GPU のドライバーを読み込み、Android の画面の部品に GPU を使わせる。
#   画面の合成 (drm_hwcomposer) : GPU の画面の窓口 (/dev/dri/cardN) に出す       -> vendor.hwc.drm.device
#   画面のメモリ (minigbm)        : GPU の描画の窓口に確保する (81 が名前を教えてある)
#   描画 (ANGLE + Vulkan)         : Mesa の Vulkan ドライバー (AMD: radeon・Intel: intel) -> ro.hardware.vulkan
#   描画 (OpenGL ES。2026-11-28)  : VMware・VirtualBox の仮想 GPU (vmwgfx) では Mesa の EGL / OpenGL ES (svga) を
#                                   そのまま使う -> ro.hardware.egl=mesa (ほかは ANGLE: ro.hardware.egl=angle)
# 使えないときは、これまでどおりファームウェアの画面 (simpledrm) とソフトウェアの描画 (SwiftShader) で起動する。
# init (/odm/etc/init/coloros_x86_pc.rc) が段ごとに呼ぶ:
#   load     early-init (裏で)  画面を出している GPU (boot_vga) を探し、そのドライバーを読み込む
#   display  late-fs            画面の窓口と、つながっている画面の解像度 (vendor.coloros_x86.screen) を決める
#   postfs   post-fs-data       Vulkan ドライバーが Android の描画に使えるかを cxvkprobe で確かめ、cxdisplay boot で
#                               描画の解像度と密度 (拡大/縮小の設定 /metadata/coloros_x86/display.conf を使う) を決める
#   watch    boot (裏で)        SurfaceFlinger が落ち続けないか見張る
# 起動設定 androidboot.coloros_x86.gpu (GRUB のメニューが渡す): auto (既定) / off (使わない) / on (前に失敗していても試す) /
#   kms (調べるとき用: GPU のドライバーで画面を出し、描画はソフトウェアにする。前に失敗していても試す)
# GPU で起動しきれなかったら (固まって電源を切った・画面が出なかった・SurfaceFlinger が落ち続けた)、次からは GPU を
# 使わない (/metadata/coloros_x86/gpu_off に理由。GRUB の "try the GPU again" で起動すると試し直す)。
# 状態: getprop vendor.coloros_x86.gpu.state
#   off (使わない) / none (使える GPU が無い) / failed (失敗) / kms-only (GPU の画面 + ソフトウェアの描画) / gpu (GPU で描く)
# 記録: /metadata/coloros_x86/gpu.txt (暗号化されないので、ほかのパソコンからも読める) とカーネルのログ (dmesg)
ST=/metadata/coloros_x86
LOG=$ST/gpu.txt
MODDIR=/vendor/lib/modules

say() {
  echo "<6>coloros_x86_gpu: $*" > /dev/kmsg 2>/dev/null
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}
set_state() {  # $1 状態, $2 説明
  [ -n "$2" ] && setprop vendor.coloros_x86.gpu.reason "$(echo "$2" | cut -c1-90)"
  setprop vendor.coloros_x86.gpu.state "$1"
  say "$1${2:+: $2}"
}
disable_gpu() {  # $1 理由。次の起動から GPU を使わない
  echo "$1" > "$ST/gpu_off"
  rm -f "$ST/gpu_trying"
  sync
}

# ---------------------------------------------------------------- load
do_load() {
  mkdir -p "$ST"
  [ -f "$LOG" ] && tail -n 300 "$LOG" > "$LOG.new" 2>/dev/null && mv "$LOG.new" "$LOG"
  mode=$(getprop ro.boot.coloros_x86.gpu)
  [ -n "$mode" ] || mode=auto
  say "---- start (androidboot.coloros_x86.gpu=$mode)"
  if [ -f "$ST/gpu_trying" ]; then
    disable_gpu "the last start with the GPU did not finish ($(cat "$ST/gpu_trying"))"
    say "the last start with the GPU did not finish: GPU turned off"
  fi
  case "$mode" in
    off) set_state off "androidboot.coloros_x86.gpu=off"; return 0;;
    on|kms) [ -f "$ST/gpu_off" ] && say "trying the GPU again (was: $(cat "$ST/gpu_off"))"; rm -f "$ST/gpu_off";;
  esac
  if [ -f "$ST/gpu_off" ]; then
    set_state off "$(cat "$ST/gpu_off")"
    return 0
  fi

  # 画面を出している GPU (ファームウェアが起動画面を出したもの)。印が無ければ最初の表示用の機器
  dev=
  for d in /sys/bus/pci/devices/*; do
    [ "$(cat "$d/boot_vga" 2>/dev/null)" = 1 ] && { dev=$d; break; }
  done
  if [ -z "$dev" ]; then
    for d in /sys/bus/pci/devices/*; do
      case "$(cat "$d/class" 2>/dev/null)" in 0x03*) dev=$d; break;; esac
    done
  fi
  if [ -z "$dev" ]; then
    set_state none "no display controller on PCI"
    return 0
  fi
  pci=${dev##*/}
  vid=$(cat "$dev/vendor"); did=$(cat "$dev/device")
  id="${vid#0x}:${did#0x}"
  setprop vendor.coloros_x86.gpu.pci "$pci"
  setprop vendor.coloros_x86.gpu.id "$id"
  case "$vid" in
    0x1002) drivers=amdgpu; vk=radeon;;
    # i915 は Skylake から Meteor Lake・Arc A、xe はそれより新しいもの (Lunar Lake・Arc B)
    0x8086) drivers="i915 xe"; vk=intel;;
    # Mesa の NVIDIA 用 (NVK) は Android の画面のメモリ (AHardwareBuffer) をまだ扱えず、ANGLE で描けない
    0x10de) set_state none "NVIDIA $id at $pci: not supported yet"; return 0;;
    # VMware・VirtualBox の仮想 GPU (SVGA II)。描画は Mesa の OpenGL ES (svga) で、ホストの GPU を使う
    0x15ad) drivers=vmwgfx; vk=;;
    *) set_state none "$id at $pci: no driver for this display controller"; return 0;;
  esac
  setprop vendor.coloros_x86.gpu.vulkan "$vk"
  set_state loading "$id at $pci"
  echo "$drivers on $pci ($id)" > "$ST/gpu_trying"
  sync
  for drv in $drivers; do
    out=$(modprobe -d "$MODDIR" "$drv" 2>&1) || say "modprobe $drv: $out"
    # ドライバーが結び付くと、PCI の機器の下に画面の窓口 (cardN) ができる
    i=0
    while [ $i -lt 30 ] && ! ls "$dev/drm" 2>/dev/null | grep -q '^card'; do
      sleep 0.1; i=$((i + 1))
    done
    if ls "$dev/drm" 2>/dev/null | grep -q '^card'; then
      setprop vendor.coloros_x86.gpu.driver "$drv"
      set_state loaded "$drv on $pci ($id)"
      return 0
    fi
  done
  set_state failed "$drivers did not start on $pci ($id)"
}

# ---------------------------------------------------------------- display
pick_connector() {  # $1 cardN。つながっている画面 (内蔵の画面を先に) の名前 (例 card1-eDP-1)
  first=
  for s in /sys/class/drm/$1-*/status; do
    [ -f "$s" ] && [ "$(cat "$s")" = connected ] || continue
    c=${s%/status}; c=${c##*/}
    [ -n "$(head -n 1 "/sys/class/drm/$c/modes" 2>/dev/null)" ] || continue
    case "$c" in *-eDP-*|*-LVDS-*|*-DSI-*) echo "$c"; return 0;; esac
    [ -n "$first" ] || first=$c
  done
  [ -n "$first" ] && echo "$first"
}

do_display() {
  # load が終わるのを待つ (読み込み中なら最長 30 秒。load が動いていなければ 5 秒)
  i=0
  while :; do
    state=$(getprop vendor.coloros_x86.gpu.state)
    case "$state" in
      loading) [ $i -ge 300 ] && break;;
      "") [ $i -ge 50 ] && break;;
      *) break;;
    esac
    sleep 0.1; i=$((i + 1))
  done
  if [ "$state" = loading ]; then
    set_state failed "the GPU driver was still starting after 30 s"
    state=failed
  fi
  W= H=
  card=
  conn=
  if [ "$state" = loaded ]; then
    card=$(ls "/sys/bus/pci/devices/$(getprop vendor.coloros_x86.gpu.pci)/drm" 2>/dev/null | grep -m 1 '^card[0-9]*$')
  fi
  if [ -n "$card" ]; then
    # つながっている画面を待つ (最長 10 秒。3 秒で見つからなければ、つながりを調べ直させる)
    i=0
    while [ $i -lt 100 ]; do
      conn=$(pick_connector "$card")
      [ -n "$conn" ] && break
      if [ $i = 30 ]; then
        for s in /sys/class/drm/$card-*/status; do echo detect > "$s" 2>/dev/null; done
      fi
      sleep 0.1; i=$((i + 1))
    done
    setprop vendor.hwc.drm.device "/dev/dri/$card"
    set_state kms "$(getprop vendor.coloros_x86.gpu.driver) /dev/dri/$card ${conn:-(no screen connected)}"
  else
    # ファームウェアの画面 (simpledrm)
    sd=
    for c in /sys/class/drm/card[0-9]*; do
      case "${c##*/}" in *-*) continue;; esac
      [ "$(basename "$(readlink "$c/device/driver")")" = simple-framebuffer ] && { sd=${c##*/}; break; }
    done
    if [ -z "$sd" ] && { [ "$state" = failed ] || [ "$state" = loaded ]; }; then
      # GPU のドライバーがファームウェアの画面を引き取ってから失敗した (このままでは何も映らない)。GPU を使わずに起動し直す
      disable_gpu "$(getprop vendor.coloros_x86.gpu.reason); no screen was left"
      set_state failed "no screen was left; restarting without the GPU"
      setprop sys.powerctl reboot,coloros_x86_gpu
      exit 0
    fi
    [ "$state" = failed ] && disable_gpu "$(getprop vendor.coloros_x86.gpu.reason)"
    if [ -n "$sd" ]; then
      setprop vendor.hwc.drm.device "/dev/dri/$sd"
      conn=$(pick_connector "$sd")
    fi
  fi
  if [ -n "$conn" ]; then
    # 画面の解像度: 使う画面の推奨の解像度 (最初の行。GPU なら画面の本来の解像度、ファームウェアの画面なら GRUB が選んだもの)
    mode=$(head -n 1 "/sys/class/drm/$conn/modes")
    W=${mode%%x*}; H=${mode#*x}; H=${H%%[!0-9]*}
  fi
  # 描画の解像度と密度は post-fs-data で cxdisplay が決める (分からなければインストール時の画面の値を使う)
  if [ -n "$W" ] && [ -n "$H" ] && [ "$W" -gt 0 ] 2>/dev/null && [ "$H" -gt 0 ] 2>/dev/null; then
    setprop vendor.coloros_x86.screen "${W}x${H}"
  fi
  say "screen: $(getprop vendor.hwc.drm.device) ${conn:-(no connector)} $(getprop vendor.coloros_x86.screen)"
}

# ---------------------------------------------------------------- postfs
do_postfs() {
  if [ "$(getprop vendor.coloros_x86.gpu.state)" = kms ] && [ "$(getprop ro.boot.coloros_x86.gpu)" = kms ]; then
    set_state kms-only "androidboot.coloros_x86.gpu=kms (the GPU shows the screen; drawing stays on the CPU)"
  elif [ "$(getprop vendor.coloros_x86.gpu.state)" = kms ] && [ "$(getprop vendor.coloros_x86.gpu.driver)" = vmwgfx ]; then
    # VMware・VirtualBox: 仮想 GPU に 3D (DirectX 10) があり、Mesa の OpenGL ES で実際に描けるかを確かめる
    pci=$(getprop vendor.coloros_x86.gpu.pci)
    node=$(ls "/sys/bus/pci/devices/$pci/drm" 2>/dev/null | grep -m 1 '^renderD')
    out=$(timeout 20 /odm/bin/cxeglprobe /vendor/lib64/egl/libEGL_mesa.so "/dev/dri/$node" 2>&1 | head -n 1)
    case "$out" in
      "ok "*)
        # Android の GL を Mesa にし、画面の合成 (SurfaceFlinger) とアプリの描画 (HWUI) も GL で描かせる
        # (Vulkan は SwiftShader (CPU) のままなので、Vulkan で描かせない)
        setprop ro.hardware.egl mesa
        if [ "$(getprop ro.hardware.egl)" = mesa ]; then
          setprop debug.renderengine.backend skiaglthreaded
          setprop debug.hwui.renderer skiagl
          set_state gpu "OpenGL ES: ${out#ok }"
        else
          # 以前のインストールの起動設定 (androidboot.hardware.egl=angle) が先に GL を決めている
          set_state kms-only "OpenGL ES works (${out#ok }) but ro.hardware.egl is already $(getprop ro.hardware.egl)"
        fi;;
      "no3d "*)
        # 3D が無いと、vmwgfx は Android の RGBA の画面を正しい色で出せない。次からはファームウェアの画面を使う
        disable_gpu "VMware/VirtualBox virtual GPU: ${out#no3d }"
        set_state failed "${out#no3d }; restarting without the GPU"
        setprop sys.powerctl reboot,coloros_x86_gpu
        exit 0;;
      *)
        # 画面は vmwgfx で出し、描画はソフトウェア (ANGLE + SwiftShader)
        set_state kms-only "OpenGL ES (mesa): ${out#kms }";;
    esac
  elif [ "$(getprop vendor.coloros_x86.gpu.state)" = kms ]; then
    vk=$(getprop vendor.coloros_x86.gpu.vulkan)
    out=$(timeout 20 /odm/bin/cxvkprobe "/vendor/lib64/hw/vulkan.$vk.so" "$(getprop vendor.coloros_x86.gpu.pci)" 2>&1 | head -n 1)
    case "$out" in
      "ok "*)
        setprop ro.hardware.vulkan "$vk"
        set_state gpu "${out#ok }";;
      *)
        # 画面は GPU のドライバーで出し、描画はソフトウェア (SwiftShader)
        set_state kms-only "Vulkan ($vk): ${out:-no answer}";;
    esac
  fi
  # GL は、Mesa に決まらなければ ANGLE (2026-11-28 から起動設定ではなくここで決める。読み取り専用なので、決まっていれば変わらない)
  setprop ro.hardware.egl angle
  # 描画の解像度と密度 (ro.sf.lcd_density・ro.config.density_override・ro.config.size_override)。
  # 拡大/縮小と描画の解像度の設定 (/metadata/coloros_x86/display.conf) と、GPU で描くかどうかで決まる
  out=$(/odm/bin/cxdisplay boot 2>&1)
  say "display: $out"
  # 描画の解像度・密度が前回の起動から変わったら (GPU とファームウェアの画面の切り替え・解像度の設定など)、Android が
  # 最初の起動時に記録した「安定した画面の大きさ」を消す (coloros_x86_firstboot.sh の postfs と同じ理由。あちらは
  # インストール時の画面だけを見る)
  eff=$(getprop vendor.coloros_x86.display)
  last=$(cat /data/system/coloros_x86_display_pc 2>/dev/null)
  if [ -n "$eff" ] && [ "$eff" != "$last" ] && [ -d /data/system ]; then
    rm -f /data/system/display-manager-state.xml
    echo "$eff" > /data/system/coloros_x86_display_pc
    say "display changed (${last:-none} -> $eff): stable display size reset"
  fi
}

# ---------------------------------------------------------------- watch
do_watch() {
  # GPU を使うとき: SurfaceFlinger が 30 秒続けて動いたら、GPU で起動できたとみなす (次の起動でも使う)。
  # 起動が終わる前に 3 回落ちたら、GPU を使わずに起動し直す
  state=$(getprop vendor.coloros_x86.gpu.state)
  pid=; restarts=0; stable=0; done_said=0; i=0
  while [ $i -lt 900 ]; do
    if [ "$state" = gpu ] || [ "$state" = kms-only ]; then
      p=$(pidof surfaceflinger)
      if [ -n "$p" ]; then
        if [ -n "$pid" ] && [ "$p" != "$pid" ]; then
          restarts=$((restarts + 1)); stable=0
          say "SurfaceFlinger restarted ($restarts)"
        fi
        pid=$p; stable=$((stable + 1))
      else
        stable=0
      fi
      if [ $stable -ge 30 ] && [ -f "$ST/gpu_trying" ]; then
        rm -f "$ST/gpu_trying"; sync
        say "SurfaceFlinger ran 30 s with the GPU ($state): OK"
      fi
      if [ $restarts -ge 3 ] && [ "$(getprop sys.boot_completed)" != 1 ]; then
        disable_gpu "SurfaceFlinger kept crashing ($state: $(getprop vendor.coloros_x86.gpu.reason))"
        set_state failed "SurfaceFlinger kept crashing; restarting without the GPU"
        setprop sys.powerctl reboot,coloros_x86_gpu
        return 0
      fi
    fi
    if [ "$(getprop sys.boot_completed)" = 1 ] && [ $done_said = 0 ]; then
      done_said=1
      say "boot completed: state=$state vulkan=$(getprop ro.hardware.vulkan) screen=$(getprop vendor.hwc.drm.device) $(getprop vendor.coloros_x86.display)"
    fi
    [ $done_said = 1 ] && [ ! -f "$ST/gpu_trying" ] && return 0
    sleep 1; i=$((i + 1))
  done
}

case "$1" in
  load) do_load;;
  display) do_display;;
  postfs) do_postfs;;
  watch) do_watch;;
  *) echo "usage: $0 load|display|postfs|watch" >&2; exit 2;;
esac
exit 0
