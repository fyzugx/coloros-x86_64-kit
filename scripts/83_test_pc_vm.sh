#!/usr/bin/env bash
# QEMU で「ふつうの PC」を真似て、ISO からのインストールとディスクからの起動を試す。
#   UEFI (OVMF、Secure Boot なし)・NVMe の SSD・USB のキーボードとマウス・Intel の有線 LAN (e1000e)・
#   HD Audio・ふつうの VGA (1920x1080)。virtio の部品は使わない (下の NIC・VGA で LAN と画面の機種を替えられる)
# 使い方 (WSL 内):
#   bash /root/coloros/test_pc_vm.sh new          仮想ディスク (64 GB) と UEFI の設定を作り直す
#   bash /root/coloros/test_pc_vm.sh start iso    ISO から起動 (インストーラー)
#   bash /root/coloros/test_pc_vm.sh start disk   ディスクから起動 (インストールした ColorOS)
#   INPUT=ps2 bash /root/coloros/test_pc_vm.sh start disk   キーボードとマウスを PS/2 だけにして起動 (VMware と同じ)
#   NIC=pcnet bash /root/coloros/test_pc_vm.sh start disk    有線 LAN の機種を変える (QEMU の機器名: e1000e (既定)・e1000・
#                                     e1000-82545em (VMware の e1000)・igb・pcnet (VMware・VirtualBox の AMD PCnet)・vmxnet3・
#                                     rtl8139・virtio-net-pci・i82559er・usb-net。none = LAN なし)
#   VGA=vmware bash /root/coloros/test_pc_vm.sh start disk   画面の機種を変える (std (既定。QEMU の VGA)・virtio・vmware・qxl・
#                                     cirrus・bochs)
#   RTC=2020-01-01 bash ...           起動時の時計 (QEMU の -rtc base=)。既定はホストの時刻 (UTC)
#   NET=restrict bash ...             LAN はあるがインターネットにはつながない (adb だけ通る)
#   bash /root/coloros/test_pc_vm.sh stop
#   python3 /root/coloros/qmp.py shot /tmp/a.png  画面の写真 (ほかにキー入力・マウス・シリアルのシェル。qmp.py を参照)
#   画面は VNC の 127.0.0.1:5907 でも見られる。adb は 127.0.0.1:5557 (仮想 PC の 5555 番)
set -euo pipefail
T=/root/coloros/pc/vm
ISO=${ISO:-/root/coloros/pc/ColorOS16_x86_64_installer.iso}
mkdir -p "$T"

case "${1:-}" in
new)
  [ -f "$T/qemu.pid" ] && kill "$(cat "$T/qemu.pid")" 2>/dev/null && sleep 2 || true
  rm -f "$T/disk.qcow2" "$T/disk.raw" "$T/vars.fd"
  truncate -s "${DISK_GB:-64}G" "$T/disk.raw"   # raw にしておくと、止めている間にホストから中を書き換えられる (84_update_pc_vm.sh)
  cp /usr/share/OVMF/OVMF_VARS_4M.fd "$T/vars.fd"
  echo "new disk: $T/disk.raw"
  ;;
start)
  [ -f "$T/disk.raw" ] || "$0" new
  if [ -f "$T/qemu.pid" ] && kill -0 "$(cat "$T/qemu.pid")" 2>/dev/null; then echo "already running"; exit 1; fi
  rm -f "$T/serial.log"
  args=(-name coloros-pc -machine q35,accel=kvm -cpu host -smp "${CPUS:-4}" -m "${MEM:-6144}"
    -drive "if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd"
    -drive "if=pflash,format=raw,file=$T/vars.fd"
    -drive "id=disk0,if=none,format=raw,file=$T/disk.raw,cache=writeback,discard=unmap"
    -device "nvme,serial=CXTEST0001,drive=disk0,bootindex=2"
    -device qemu-xhci
    -audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0
    -chardev "socket,id=ser0,path=$T/serial.sock,server=on,wait=off,logfile=$T/serial.log"
    -serial chardev:ser0
    -display none -vnc 127.0.0.1:7 -qmp "unix:$T/qmp.sock,server=on,wait=off"
    -pidfile "$T/qemu.pid")
  # キーボードとマウス: 既定は USB。INPUT=ps2 なら PS/2 だけ (VMware の「その他」の仮想マシン・ノート PC の内蔵キーボードと
  # 同じ。Android は PS/2 の機器を本体の一部とみなす)
  if [ "${INPUT:-usb}" != ps2 ]; then
    args+=(-device usb-kbd -device usb-mouse)
  fi
  # 画面 (UEFI の画面を出せる機種だけ。OVMF が起動画面を出す)
  W=${XRES:-1920} H=${YRES:-1080}
  case "${VGA:-std}" in
    std)    args+=(-device "VGA,xres=$W,yres=$H,edid=on,vgamem_mb=64") ;;
    virtio) args+=(-device "virtio-vga,xres=$W,yres=$H,edid=on") ;;
    vmware) args+=(-device vmware-svga,vgamem_mb=64) ;;
    qxl)    args+=(-device "qxl-vga,xres=$W,yres=$H,vgamem_mb=64") ;;
    cirrus) args+=(-device cirrus-vga) ;;
    bochs)  args+=(-device "bochs-display,xres=$W,yres=$H,edid=on") ;;
    *) echo "VGA=$VGA は知らない機種"; exit 2 ;;
  esac
  # 有線 LAN。adb (仮想 PC の 5555 番) はこの LAN を通るので、none や Android が使えない機種では使えない (シリアルのシェルを使う)
  # NET=restrict: 外 (インターネット) にはつながない (adb だけ通る。時刻合わせ (NTP) が無いときの試験用)
  restrict=""; [ "${NET:-}" = restrict ] && restrict=",restrict=on"
  case "${NIC:-e1000e}" in
    none) args+=(-nic none) ;;
    *)    args+=(-netdev "user,id=net0$restrict,hostfwd=tcp:127.0.0.1:5557-:5555" -device "${NIC:-e1000e},netdev=net0") ;;
  esac
  [ -z "${RTC:-}" ] || args+=(-rtc "base=$RTC")
  if [ "${2:-disk}" = iso ]; then
    args+=(-drive "id=cd0,if=none,media=cdrom,format=raw,readonly=on,file=$ISO" -device "ide-cd,drive=cd0,bootindex=1")
  fi
  setsid -f qemu-system-x86_64 "${args[@]}" > "$T/qemu.log" 2>&1 < /dev/null
  sleep 2; cat "$T/qemu.log"; echo "started (${2:-disk})"
  ;;
stop)
  [ -f "$T/qemu.pid" ] && kill "$(cat "$T/qemu.pid")" 2>/dev/null || true
  rm -f "$T/qemu.pid"; echo stopped
  ;;
*)
  sed -n '2,19p' "$0"; exit 2 ;;
esac
