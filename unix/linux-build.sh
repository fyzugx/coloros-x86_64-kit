#!/usr/bin/env bash
# linux-build.sh - ColorOS x86_64 Kit (unofficial). Helper for build-iso.sh: runs as root on Linux (on macOS: inside the
# Lima virtual machine). It builds the ISO inside a dedicated Ubuntu 24.04 (x86-64) folder, the same Ubuntu that the
# Windows version imports into WSL, so nothing is installed on this Linux itself (only on an ARM computer, the x86-64
# emulation when it is missing and you allowed it).
#
#   linux-build.sh run --ota <zip> --out <iso> --kit-tar <kit.tar> --runner <wsl-run.sh>
#                      [--linux debian|ubuntu|arch|none] [--env-dir <folder>] [--allow-install] [--vm]
#   linux-build.sh remove [--env-dir <folder>]      delete the build environment (and its downloads)
#   linux-build.sh size   [--env-dir <folder>]
#
# The default folder is /var/lib/coloros-x86-build (about 100 GB while building). The mounts the build needs (/proc,
# /sys, /dev and the folders of the OTA zip, the ISO and the kit) exist only in a private mount namespace that goes
# away with the build: nothing stays mounted, and no mount reaches the rest of this Linux.
#   --allow-install  on an ARM computer: install qemu-user-static (x86-64 emulation) if no other is set up
#   --vm             this Linux is the dedicated virtual machine of build-iso.sh on macOS (it may install what it needs)
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ROOTFS_BASE=https://cloud-images.ubuntu.com/wsl/releases/24.04/current/
ROOTFS_FILE=ubuntu-noble-wsl-amd64-24.04lts.rootfs.tar.gz
ENV=/var/lib/coloros-x86-build
NEED_GB=100
X86_MAGIC=7f454c4602010100000000000000000002003e00   # an x86-64 ELF program, as binfmt_misc shows it

say() { echo "   $*"; }
die() { echo; echo "STOPPED: $*" >&2; exit 1; }
usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }


# processes whose root is inside the environment (a build that is still running)
busy() { local p; for p in /proc/[0-9]*; do case "$(readlink "$p/root" 2>/dev/null)" in "$R"|"$R"/*) return 0 ;; esac; done; return 1; }

# programs that the build left running in the environment (they keep its private mounts alive)
stop_leftovers() {
  local p pids=
  for p in /proc/[0-9]*; do case "$(readlink "$p/root" 2>/dev/null)" in "$R"|"$R"/*) pids="$pids ${p#/proc/}" ;; esac; done
  [ -n "$pids" ] || return 0
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true; sleep 2
  for p in $pids; do kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null; done
  return 0
}

download() {  # url file
  if command -v curl > /dev/null; then
    curl -fL --retry 5 --retry-delay 5 -C - -o "$2" "$1"
  else
    wget -c -O "$2" "$1"
  fi
}
download_text() {
  if command -v curl > /dev/null; then curl -fsSL "$1"; else wget -qO- "$1"; fi
}

# ---------------------------------------------------------------- the dedicated Ubuntu
make_env() {
  [ -f "$ENV/.rootfs-ok" ] && [ -x "$R/bin/bash" ] && return 0
  command -v curl > /dev/null || command -v wget > /dev/null || die "curl or wget is needed"
  mkdir -p "$ENV"; chmod 0755 "$ENV"
  local free; free=$(df -Pk "$ENV" | awk 'NR == 2 { print int($4 / 1048576) }')
  [ "$free" -ge "$NEED_GB" ] || die "the build needs about $NEED_GB GB free in $ENV (now $free GB). Free some space, or use --env-dir <folder on another disk>"
  say "Creating the build environment in $ENV ($free GB free there)"
  say "Downloading Ubuntu 24.04 (the same image as the Windows version uses) from cloud-images.ubuntu.com"
  local sums want
  sums=$(download_text "${ROOTFS_BASE}SHA256SUMS") || die "could not download ${ROOTFS_BASE}SHA256SUMS (no internet connection?)"
  want=$(echo "$sums" | awk -v f="$ROOTFS_FILE" '$2 == f || $2 == "*" f { print $1; exit }')
  [ -n "$want" ] || die "$ROOTFS_FILE is not listed in SHA256SUMS"
  download "$ROOTFS_BASE$ROOTFS_FILE" "$ENV/$ROOTFS_FILE.part" || die "the Ubuntu download failed. Start again to continue it"
  [ "$(sha256sum < "$ENV/$ROOTFS_FILE.part" | cut -d' ' -f1)" = "$want" ] \
    || { rm -f "$ENV/$ROOTFS_FILE.part"; die "the Ubuntu download is damaged (SHA-256). Start again"; }
  say "Unpacking it"
  rm -rf --one-file-system "$R.new"; mkdir -p "$R.new"
  local xattrs=; tar --version 2>/dev/null | grep -q 'GNU tar' && xattrs="--xattrs --xattrs-include=*"
  # shellcheck disable=SC2086
  tar -C "$R.new" -xpzf "$ENV/$ROOTFS_FILE.part" --numeric-owner $xattrs || die "could not unpack Ubuntu"
  [ -x "$R.new/bin/bash" ] || die "the Ubuntu image has no /bin/bash"
  rm -rf --one-file-system "$R"; mv "$R.new" "$R"
  rm -f "$ENV/$ROOTFS_FILE.part"
  touch "$ENV/.rootfs-ok"
}

# ---------------------------------------------------------------- what the kernel must offer
need_kernel() {
  grep -qw erofs /proc/filesystems || modprobe erofs 2>/dev/null || {
    if [ "$VM" = 1 ] && command -v apt-get > /dev/null; then
      say "installing the erofs driver of this kernel (linux-modules-extra-$(uname -r))"
      DEBIAN_FRONTEND=noninteractive apt-get update -q > /dev/null 2>&1 || true
      DEBIAN_FRONTEND=noninteractive apt-get install -y -q "linux-modules-extra-$(uname -r)" > /dev/null 2>&1 || true
      modprobe erofs 2>/dev/null || true
    fi
    grep -qw erofs /proc/filesystems || die "this Linux kernel cannot read erofs (the file system of the ColorOS images). Linux 5.4 or later with EROFS is needed"
  }
  [ -e /dev/loop-control ] || modprobe loop 2>/dev/null || die "loop devices are not available in this Linux"
}

# on an ARM computer: run x86-64 programs. The emulator must be registered with the F flag, so that it also works in a
# chroot (the kernel opens it when it is registered instead of looking for it inside the chroot)
binfmt_ok() {
  local e
  for e in /proc/sys/fs/binfmt_misc/*; do
    [ -f "$e" ] && [ "$(basename "$e")" != register ] && [ "$(basename "$e")" != status ] || continue
    grep -qx enabled "$e" && grep -q "^magic $X86_MAGIC" "$e" && grep -q '^flags:.*F' "$e" && return 0
  done
  return 1
}
need_x86() {
  case $(uname -m) in
  x86_64) return 0 ;;
  aarch64|arm64) ;;
  *) die "this computer's CPU ($(uname -m)) is not supported (x86-64 or ARM64 is needed)" ;;
  esac
  [ -e /proc/sys/fs/binfmt_misc/register ] || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
  binfmt_ok && { say "x86-64 programs: OK (emulation is set up)"; return 0; }
  if [ -x /mnt/lima-rosetta/rosetta ]; then   # Apple's Rosetta, shared into the Lima virtual machine
    local e
    for e in /proc/sys/fs/binfmt_misc/*; do   # an entry without F would answer first: turn it off
      [ -f "$e" ] && grep -q "^magic $X86_MAGIC" "$e" 2>/dev/null && echo 0 > "$e" || true
    done
    echo ":cx-rosetta:M::\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x3e\\x00:\\xff\\xff\\xff\\xff\\xff\\xfe\\xfe\\x00\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xfe\\xff\\xff\\xff:/mnt/lima-rosetta/rosetta:OCF" \
      > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
    binfmt_ok && { say "x86-64 programs: OK (Rosetta)"; return 0; }
  fi
  if [ "$ALLOW_INSTALL" = 1 ] && command -v apt-get > /dev/null; then
    say "installing x86-64 emulation (qemu-user-static); the build is much slower than on an x86-64 computer"
    DEBIAN_FRONTEND=noninteractive apt-get update -q > /dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q qemu-user-static binfmt-support > /dev/null 2>&1 \
      || die "could not install qemu-user-static"
    systemctl restart systemd-binfmt 2>/dev/null || update-binfmts --enable 2>/dev/null || true
    binfmt_ok && { say "x86-64 programs: OK (qemu-user-static)"; return 0; }
  fi
  die "this ARM computer cannot run x86-64 programs. Install qemu-user-static (binfmt with the F flag), or run build-iso.sh again and allow it"
}

# ---------------------------------------------------------------- run
run() {
  [ -f "$OTA" ] || die "OTA zip not found: $OTA"
  [ -n "$OUT" ] || die "--out is missing"
  [ -f "$KIT_TAR" ] || die "kit.tar not found: $KIT_TAR"
  [ -f "$RUNNER" ] || die "wsl-run.sh not found: $RUNNER"
  case $LINUX in debian|ubuntu|arch|none) ;; *) die "--linux must be debian, ubuntu, arch or none" ;; esac
  command -v unshare > /dev/null && command -v chroot > /dev/null || die "unshare and chroot (util-linux, coreutils) are needed"
  OTA=$(readlink -f "$OTA"); KIT_TAR=$(readlink -f "$KIT_TAR"); RUNNER=$(readlink -f "$RUNNER")
  local outdir; outdir=$(dirname "$OUT"); mkdir -p "$outdir"; outdir=$(readlink -f "$outdir")
  busy && die "a build is still running in $ENV"
  need_kernel
  need_x86
  make_env
  rm -f "$R/etc/resolv.conf"; cat /etc/resolv.conf > "$R/etc/resolv.conf" 2>/dev/null || echo "nameserver 1.1.1.1" > "$R/etc/resolv.conf"
  mkdir -p "$R/mnt/cx/ota" "$R/mnt/cx/out" "$R/mnt/cx/kit"
  cp "$RUNNER" "$R/mnt/cx/run.sh"
  say "Logs: $R/root/coloros/logs"
  local rc=0
  unshare -m --propagation private -- /bin/bash "$(readlink -f "$0")" _inner "$R" "$(dirname "$OTA")" "$outdir" "$(dirname "$KIT_TAR")" \
    "$(basename "$OTA")" "$(basename "$OUT")" "$(basename "$KIT_TAR")" "$LINUX" || rc=$?
  stop_leftovers
  [ "$rc" = 0 ] || exit "$rc"
  # the ISO belongs to whoever owns the output folder (not to root)
  [ -f "$OUT" ] && chown "$(stat -c %u:%g "$outdir")" "$OUT" 2>/dev/null || true
}

# inside the private mount namespace: mount what the build needs, then build in the chroot
inner() {
  local r=$1 ota_dir=$2 out_dir=$3 kit_dir=$4 ota=$5 iso=$6 kit=$7 linux=$8
  # the root of the chroot must be a mount point: the build itself uses "unshare --propagation private", which
  # changes the propagation of / (and fails with "Invalid argument" when / is only a folder)
  mount --bind "$r" "$r"
  mount -t proc proc "$r/proc"
  mount --rbind /sys "$r/sys"
  mount --rbind /dev "$r/dev"
  mount -t tmpfs -o mode=0755 tmpfs "$r/run"
  mount --bind "$ota_dir" "$r/mnt/cx/ota" && mount -o remount,bind,ro "$r/mnt/cx/ota"
  mount --bind "$out_dir" "$r/mnt/cx/out"
  mount --bind "$kit_dir" "$r/mnt/cx/kit" && mount -o remount,bind,ro "$r/mnt/cx/kit"
  if [ -d /mnt/lima-rosetta ]; then mkdir -p "$r/mnt/lima-rosetta"; mount --bind /mnt/lima-rosetta "$r/mnt/lima-rosetta"; fi
  exec chroot "$r" /usr/bin/env -i HOME=/root LANG=C.UTF-8 TERM="${TERM:-dumb}" \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    CX_KIT_TAR="/mnt/cx/kit/$kit" CX_OTA="/mnt/cx/ota/$ota" CX_OUT="/mnt/cx/out/$iso" CX_LINUX="$linux" \
    ACCEPT_ANDROID_SDK_LICENSE=1 \
    /bin/bash -c 'cd /root && bash /mnt/cx/run.sh kit && exec bash /mnt/cx/run.sh build'
}

remove() {
  [ -d "$ENV" ] || { say "nothing to remove ($ENV does not exist)"; return 0; }
  [ -f "$ENV/.rootfs-ok" ] || [ -d "$R" ] || die "$ENV does not look like a build environment; not removing it"
  busy && die "a build is still running in $ENV"
  awk -v e="$ENV" '$5 == e || index($5, e "/") == 1 { found = 1 } END { exit !found }' /proc/self/mountinfo \
    && die "something is mounted inside $ENV; not removing it"
  rm -rf --one-file-system "$ENV"
  say "Removed $ENV"
}

# ---------------------------------------------------------------- main
if [ "${1:-}" = _inner ]; then shift; inner "$@"; fi
cmd=${1:-}; [ $# -gt 0 ] && shift
OTA= OUT= KIT_TAR= RUNNER= LINUX=debian ALLOW_INSTALL=0 VM=0
while [ $# -gt 0 ]; do
  case $1 in
  --ota) OTA=$2; shift 2 ;;
  --out) OUT=$2; shift 2 ;;
  --kit-tar) KIT_TAR=$2; shift 2 ;;
  --runner) RUNNER=$2; shift 2 ;;
  --linux) LINUX=$2; shift 2 ;;
  --env-dir) ENV=$2; shift 2 ;;
  --allow-install) ALLOW_INSTALL=1; shift ;;
  --vm) VM=1; ALLOW_INSTALL=1; shift ;;
  *) usage ;;
  esac
done
[ "$(id -u)" = 0 ] || die "run this as root"
case $ENV in /*) ;; *) die "--env-dir must be an absolute path" ;; esac
ENV=${ENV%/}
case $ENV in ''|/|/bin|/boot|/dev|/etc|/home|/lib*|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var|/var/lib)
  die "--env-dir $ENV is a system folder; choose a new folder for the build environment" ;; esac
R=$ENV/rootfs

case $cmd in
run) run ;;
remove) remove ;;
size) du -sh "$ENV" 2>/dev/null | cut -f1 ;;
*) usage ;;
esac
