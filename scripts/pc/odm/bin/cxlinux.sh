#!/system/bin/sh
# ColorOS x86 PC (2026-11-28): Linux (chroot。2026-12-03 からディストリビューションを選べる) を始める・止める
# (root の常駐プログラム cxlinux が呼ぶ)。
#   cxlinux.sh start                                  Linux の土台 (つなぎ・D-Bus・日本語入力・アプリの一覧) を始める
#   cxlinux.sh app <id> <幅> <高さ> <アプリの uid> <dpi> Linux のアプリ 1 つを専用の画面で始める (アプリ「Linux」の窓 1 つに映す)
#   cxlinux.sh desktop <幅> <高さ> <アプリの uid> <dpi>  デスクトップ (XFCE) 全体を始める
#   cxlinux.sh close <id|desktop>                     アプリ (またはデスクトップ) を閉じる (アプリには「閉じて」と頼む)
#   cxlinux.sh apps                                   アプリの一覧を作り直す
#   cxlinux.sh stop | status
# Linux の中身は読み取り専用の /odm/linux/rootfs.erofs (87_build_pc_linux.sh。どのディストリビューションかは distro.txt の
# id= と name=)。書き込み (入れたアプリ・設定・ホーム) は
# overlayfs で重ねる。重ねる層は /data/cxlinux/rw.img (ext4。中身のある分だけ場所を取るファイル。最大 32 GB) の中に置く:
# Android の /data (f2fs) は大文字・小文字を区別しない設定 (casefold) が使える形式で、6.12 の overlayfs はその上に
# 書き込みの層を置けない (「case-insensitive capable filesystem ... not supported」)。
# chroot の中の /tmp/.cxvnc は /data/cxlinux/sock を、/var/lib/cxlinux/apps は /data/cxlinux/apps を重ね、アプリが Xvnc の
# ソケットとアプリの一覧を読めるようにする (アプリの名前空間からも見える場所)。Android の保存領域 (/data/media/0) は
# Linux の ~/Android に見せる (利用者 user は media_rw の集まりにも入っている)。
# init から動くプログラムは umask が 077 で、そのまま作ると書き込みの層のいちばん上 (Linux の / になる) が root しか
# 入れない形になり、利用者 user が何も動かせない。一般の Linux と同じ 022 にする
umask 022
IMG=/odm/linux/rootfs.erofs
DISTRO_TXT=/odm/linux/distro.txt
L=/data/cxlinux
R=$L/root
RW=$L/rw.img
SOCKD=$L/sock
APPS=$L/apps

in_chroot() {
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin chroot "$R" "$@"
}

mounted() {
  mountpoint -q "$R/proc" 2>/dev/null && mountpoint -q "$R/tmp/.cxvnc" 2>/dev/null
}

# chroot の中のプロセスを全部止める
kill_all() {
  for sig in TERM KILL; do
    n=0
    for p in /proc/[0-9]*; do
      [ "$(readlink "$p/root" 2>/dev/null)" = "$R" ] || continue
      kill -$sig "${p#/proc/}" 2>/dev/null && n=$((n + 1))
    done
    [ $n = 0 ] && break
    sleep 2
  done
}

MOUNTS="$R/var/lib/cxlinux/apps $R/home/user/Android $R/tmp/.cxvnc $R/tmp $R/run $R/dev/shm $R/dev/pts $R/dev $R/sys $R/proc $R $L/rw $L/lower"
umount_all() {
  for m in $MOUNTS; do mountpoint -q "$m" 2>/dev/null && umount "$m" 2>/dev/null; done
  for m in $MOUNTS; do mountpoint -q "$m" 2>/dev/null && umount -l "$m" 2>/dev/null; done
  true
}

# Linux をつなぐ (つないであればそのまま)
mount_all() {
  mounted && return 0
  [ -f "$IMG" ] || { echo "error=no $IMG"; return 1; }
  kill_all
  umount_all
  # cxlinux は自分だけのマウント名前空間で動く (coloros_x86_pc.rc の namespace mnt)。cxlinux が起動し直したときは、前の
  # 名前空間に書き込みの層がまだつながっていることがある (中のプロセスが全部止まると名前空間ごと外れる)。外れるまで待つ:
  # 同じ ext4 を 2 か所でつなぐと壊れる。toybox の mount -o loop は loop を自動では外さない (umount が外す) ので、名前空間ごと
  # 消えたときの loop は残る: ext4 が載っていなければ外す。別の名前空間のファイルは backing_file が /cxlinux/rw.img のように
  # 短く見える (2026-12-03)
  n=0
  for f in /sys/block/loop*/loop/backing_file; do
    case "$(cat "$f" 2>/dev/null)" in
    */cxlinux/rw.img)
      d=${f#/sys/block/}; d=${d%%/*}
      while [ -d "/proc/fs/ext4/$d" ]; do
        n=$((n + 1)); [ $n -ge 15 ] && { echo "error=$RW is still in use ($d)"; return 1; }
        sleep 1
      done
      losetup -d "/dev/block/$d" 2>/dev/null ;;
    */linux/rootfs.erofs) d=${f#/sys/block/}; losetup -d "/dev/block/${d%%/*}" 2>/dev/null ;;
    esac
  done
  mkdir -p "$L/lower" "$L/rw" "$R" "$SOCKD" "$APPS"
  chmod 0711 "$L" "$SOCKD"
  chmod 0755 "$APPS"
  rm -f "$SOCKD"/*.sock
  # 書き込みの層は 1 つのディストリビューションのもの。別のディストリビューションで作った ISO を入れ直したときは、古い層を
  # rw-<古い id>.img として残し (中のファイルはループでつなげば読める)、新しく作る。2026-12-03 より前の層は Debian のもの
  id=$(sed -n 's/^id=//p' "$DISTRO_TXT" 2>/dev/null); id=${id:-debian}
  if [ -f "$RW" ]; then
    old=$(cat "$L/rw.distro" 2>/dev/null); old=${old:-debian}
    if [ "$old" != "$id" ]; then
      keep="$L/rw-$old.img"; [ -e "$keep" ] && keep="$L/rw-$old-$(date +%Y%m%d%H%M%S).img"
      mv "$RW" "$keep" || { echo "error=mv $RW"; return 1; }
    fi
  fi
  echo "$id" > "$L/rw.distro"
  mountpoint -q "$L/lower" || mount -t erofs -o ro,loop "$IMG" "$L/lower" || { echo "error=mount $IMG"; return 1; }
  # 書き込みの層 (初回に作る。inode の表は使うときに作り (lazy_itable_init)、裏で 0 を書き込ませない (noinit_itable))
  if [ ! -f "$RW" ]; then
    truncate -s 32G "$RW" && mke2fs -t ext4 -q -F -i 65536 -E lazy_itable_init=1,nodiscard -L cxlinux "$RW" > /dev/null \
      || { rm -f "$RW"; echo "error=mke2fs $RW"; return 1; }
  fi
  if ! mountpoint -q "$L/rw"; then
    e2fsck -p "$RW" > /dev/null 2>&1
    mount -t ext4 -o loop,noatime,noinit_itable "$RW" "$L/rw" || { echo "error=mount $RW"; return 1; }
  fi
  mkdir -p "$L/rw/upper" "$L/rw/work"
  chmod 0755 "$L/rw" "$L/rw/upper"
  mountpoint -q "$R" || mount -t overlay overlay -o "lowerdir=$L/lower,upperdir=$L/rw/upper,workdir=$L/rw/work" "$R" \
    || { echo "error=overlay"; return 1; }
  mount -t proc proc "$R/proc"
  mount -t sysfs sysfs "$R/sys"
  mount --bind /dev "$R/dev"
  mount --bind /dev/pts "$R/dev/pts"
  # 共有メモリ (/dev/shm。Android の /dev には無いので作る)
  mkdir -p "$R/dev/shm"
  mount -t tmpfs -o mode=1777 tmpfs "$R/dev/shm"
  mount -t tmpfs -o mode=0755 tmpfs "$R/run"
  mount -t tmpfs -o mode=1777,size=2g tmpfs "$R/tmp"
  mkdir -p "$R/tmp/.cxvnc" "$R/var/lib/cxlinux/apps" "$R/home/user/Android"
  mount --bind "$SOCKD" "$R/tmp/.cxvnc"
  mount --bind "$APPS" "$R/var/lib/cxlinux/apps"
  mount --bind /data/media/0 "$R/home/user/Android" 2>/dev/null
  true
}

base() {
  mount_all || exit 1
  # Linux の言語と時間帯は Android に合わせる (cx-base が、用意してある言語から合うものを選ぶ)
  loc=$(getprop persist.sys.locale); [ -n "$loc" ] || loc=$(getprop ro.product.locale)
  out=$(in_chroot /usr/bin/env CX_LOCALE="$loc" CX_TZ="$(getprop persist.sys.timezone)" /usr/local/bin/cx-base 2>&1)
  echo "$out" | grep -qE '^state=running' || { echo "$out" | grep -E '^error=' || echo "error=cx-base: $(echo "$out" | tail -2 | tr '\n' ' ')"; exit 1; }
}

valid_id() {
  case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
  return 0
}

case "$1" in
start)
  base
  echo "state=running"
  sed -n -e 's/^name=/distro_name=/p' -e 's/^install=/distro_install=/p' "$DISTRO_TXT" 2>/dev/null
  echo "apps=$APPS/apps.tsv"
  ;;
app)
  ID=$2 W=$3 H=$4 APP=$5 DPI=${6:-96}
  valid_id "$ID" || { echo "error=bad id"; exit 1; }
  base
  out=$(in_chroot /usr/local/bin/cx-app-session start "$ID" "$W" "$H" "$APP" "$DPI" 2>&1)
  echo "$out" | grep -E '^(state|error)='
  echo "$out" | grep -q '^state=running' || { echo "error=$(echo "$out" | tail -2 | tr '\n' ' ')"; exit 1; }
  echo "sock=$SOCKD/app-$ID.sock"
  ;;
desktop)
  W=$2 H=$3 APP=$4 DPI=${5:-96}
  base
  out=$(in_chroot /usr/local/bin/cx-session "$W" "$H" "$APP" "$DPI" 2>&1)
  echo "$out" | grep -E '^(state|error)='
  echo "$out" | grep -q '^state=running' || { echo "error=$(echo "$out" | tail -2 | tr '\n' ' ')"; exit 1; }
  echo "sock=$SOCKD/vnc.sock"
  ;;
close)
  valid_id "$2" || { echo "error=bad id"; exit 1; }
  if [ "$2" = desktop ]; then
    mounted && in_chroot /usr/local/bin/cx-app-session close desktop > /dev/null 2>&1
  elif mounted; then
    # アプリの窓に「閉じて」と頼む (保存していない内容があれば、アプリが尋ねる)。尋ねているあいだは窓が残るので、
    # ColorOS の窓を開き直して見せる。待つ間も次の指示を受けられるように、後ろで動かす
    (
      r=$(in_chroot /usr/local/bin/cx-app-session close "$2" 2>&1 | grep -E '^state=')
      [ "$r" = "state=asking" ] && am start -a android.intent.action.VIEW -d "linuxapp:$2" \
        -n org.coloros_x86.linux/.AppActivity > /dev/null 2>&1
    ) < /dev/null > /dev/null 2>&1 &
  fi
  echo "state=closed"
  ;;
apps)
  base
  in_chroot /usr/local/bin/cx-apps --quiet > /dev/null 2>&1
  echo "state=running"
  echo "apps=$APPS/apps.tsv"
  ;;
stop)
  kill_all
  umount_all
  rm -f "$SOCKD"/*.sock
  echo "state=stopped"
  ;;
status)
  if mounted; then
    echo "state=running"
    in_chroot /usr/local/bin/cx-app-session list 2>/dev/null
  else
    echo "state=stopped"
  fi
  ;;
*)
  echo "error=usage: cxlinux.sh start | app <id> <w> <h> <uid> <dpi> | desktop <w> <h> <uid> <dpi> | close <id> | apps | stop | status"
  exit 2
  ;;
esac
