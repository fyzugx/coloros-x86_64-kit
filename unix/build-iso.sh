#!/usr/bin/env bash
# build-iso.sh - ColorOS x86_64 Kit (unofficial): build the installer ISO from your own OTA zip on Linux or macOS, and
# optionally write it to a USB stick. Start it in a terminal with:  bash start.sh
# (on a Mac you can also double-click Start.command).
#
#   bash start.sh [--ota <zip>] [--out-dir <folder>] [--linux debian|ubuntu|arch|none] [--env-dir <folder>]
#                 [--accept-sdk-license] [--no-usb] [--keep-env]
#
# Linux: the build runs as root (sudo asks for your password) inside a dedicated Ubuntu 24.04 folder
#        (default /var/lib/coloros-x86-build, --env-dir changes it; about 100 GB while building).
#        Nothing is installed on your Linux itself.
# macOS: the build runs in a Linux virtual machine named "coloros-x86-build", made with Lima (https://lima-vm.io;
#        installed with Homebrew if you allow it). It sees only the folder of the OTA zip (read-only); the ISO is
#        copied out of it at the end. On Apple silicon, Apple's Rosetta runs the x86-64 build programs.
# The ISO goes next to the OTA zip unless --out-dir is given. What it prints is also saved in logs/ next to start.sh.
# If it stops halfway (network error, window closed, computer restarted), start it again: finished steps are skipped.
# Written for bash 3.2 (the bash of macOS): no arrays and no bash 4 features.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
KIT_TAR=$ROOT/kit.tar
RUNNER=$ROOT/windows/wsl-run.sh
SUPPORTED=$ROOT/windows/supported.txt
ISO_NAME=ColorOS16_x86_64_installer.iso
VM_NAME=coloros-x86-build
SDK_TERMS=https://developer.android.com/studio/terms
OS=$(uname -s)

# everything this prints is also saved in logs/ next to start.sh (without colours), for a bug report: run again
# with the output going through tee
if [ -z "${CX_LOG:-}" ] && [ "${1:-}" != --help ] && [ "${1:-}" != -h ] && mkdir -p "$ROOT/logs" 2> /dev/null; then
  CX_LOG=$ROOT/logs/build-$(date +%Y%m%d-%H%M%S).log
  [ ! -e "$CX_LOG" ] || CX_LOG=${CX_LOG%.log}-$$.log
  if : > "$CX_LOG" 2> /dev/null; then
    export CX_LOG
    set +e
    if [ -t 1 ]; then
      CX_COLOR=1 bash "$0" "$@" 2>&1 | tee /dev/tty | sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" >> "$CX_LOG"
    else
      bash "$0" "$@" 2>&1 | tee -a "$CX_LOG"
    fi
    rc=${PIPESTATUS[0]}
    echo "   (This output is also saved in $CX_LOG)"
    exit "$rc"
  fi
  CX_LOG=
fi

if [ -t 1 ] || [ "${CX_COLOR:-}" = 1 ]; then
  CY=$(printf '\033[36m'); YE=$(printf '\033[33m'); RE=$(printf '\033[31m'); GR=$(printf '\033[32m'); NO=$(printf '\033[0m')
else
  CY= YE= RE= GR= NO=
fi
step() { echo; echo "${CY}== $*${NO}"; }
note() { echo "   $*"; }
warn() { echo "${YE}   $*${NO}"; }
die() { echo; echo "${RE}STOPPED: $*${NO}"; exit 1; }
ask() {  # question -> the answer, trimmed (empty when there is no terminal)
  local a=
  # the question goes to stderr: the same way as the rest of the output (and into the log), so it cannot overtake it
  printf '%s ' "$1" >&2
  if { IFS= read -r a < /dev/tty; } 2> /dev/null; then
    if [ "${CX_COLOR:-}" = 1 ]; then printf '\033[1A\n' >&2; fi   # a line end for the log; no change on the screen
  else
    a=; echo >&2
  fi
  printf '%s' "$a" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
size_of() { wc -c < "$1" | tr -d ' '; }
free_gb() { df -Pk "$1" | awk 'NR == 2 { print int($4 / 1048576) }'; }
clean_path() {  # a path typed or dragged into the terminal: quotes, backslash escapes, ~, file://
  local p=$1
  case $p in \"*\") p=${p#\"}; p=${p%\"} ;; \'*\') p=${p#\'}; p=${p%\'} ;; esac
  case $p in file://*) p=${p#file://} ;; esac
  p=$(printf '%s' "$p" | sed 's/\\\(.\)/\1/g')
  # shellcheck disable=SC2088
  case $p in "~/"*) p=$HOME/${p#\~/} ;; esac
  printf '%s' "$p"
}
abs_path() { (cd "$(dirname "$1")" && printf '%s/%s' "$(pwd)" "$(basename "$1")"); }
ota_info() {  # what an OTA zip is, from its metadata: "<Android version> <incremental: 0 or 1> <text>",
               # "- 0 -" if it has none (not a phone OTA), nothing if it cannot be read here (no unzip)
  local m v a i=0
  command -v unzip > /dev/null 2>&1 || return 0
  m=$(unzip -p "$1" META-INF/com/android/metadata 2> /dev/null | head -c 65536 | tr -d '\r') || m=
  v=$(printf '%s\n' "$m" | sed -n 's/^version_name=//p' | head -n 1)
  a=$(printf '%s\n' "$m" | sed -n 's/^android_version=//p' | head -n 1)
  [ -n "$v" ] || { printf '%s' '- 0 -'; return 0; }
  v=$(printf '%s\n' "$v" | sed -E 's/^([A-Za-z0-9]+)_([0-9][0-9A-Za-z.]*)\(([A-Za-z0-9]+)\)$/\1, version \2 (\3)/')
  if printf '%s\n' "$m" | grep -q '^pre-build='; then i=1; fi
  printf '%s %s %s, Android %s' "${a:-?}" "$i" "$v" "${a:-?}"
}

OTA= OUT_DIR= LINUX= ENV_DIR= ACCEPT=0 NO_USB=0 KEEP_ENV=0
while [ $# -gt 0 ]; do
  case $1 in
  --ota) OTA=$2; shift 2 ;;
  --out-dir) OUT_DIR=$2; shift 2 ;;
  --linux) LINUX=$2; shift 2 ;;
  --env-dir) ENV_DIR=$2; shift 2 ;;
  --accept-sdk-license) ACCEPT=1; shift ;;
  --no-usb) NO_USB=1; shift ;;
  --keep-env) KEEP_ENV=1; shift ;;
  *) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  esac
done

echo
echo "ColorOS x86_64 Kit (unofficial) - installer ISO builder. Not affiliated with OPPO or Google."
echo "The ISO you build contains OPPO's and Google's software. It is for your own use only: do not share it."

case $OS in
Linux|Darwin) ;;
*) die "this script is for Linux and macOS. On Windows, double-click Start.cmd." ;;
esac
[ -f "$KIT_TAR" ] || die "kit.tar is missing (expected at $KIT_TAR). Unpack the whole release zip and start from there."
[ -f "$SUPPORTED" ] && [ -f "$RUNNER" ] || die "the windows folder of the release is missing (it has files that this script uses too)."
FIRST=$(awk '$1 !~ /^#/ && NF >= 3 { print $1; exit }' "$SUPPORTED")
[ -n "$FIRST" ] || die "windows/supported.txt is empty."

# ------------------------------------------------------------------ 1. the OTA zip
step "1. The OTA zip"
note "A full OTA of ColorOS 16 (Android 16). Tested with the kit:"
awk '$1 !~ /^#/ && NF >= 3 { f = $1; $1 = $2 = $3 = ""; sub(/^ +/, ""); print "     " f "  " $0 }' "$SUPPORTED"
note "Others can be tried, but have not been tested."
if [ -z "$OTA" ]; then
  if [ "$OS" = Darwin ]; then
    OTA=$(osascript -e "POSIX path of (choose file with prompt \"Select the OTA zip (ColorOS 16, full OTA)\")" 2>/dev/null) || OTA=
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    if command -v zenity > /dev/null 2>&1; then
      OTA=$(zenity --file-selection --title="Select the OTA zip (ColorOS 16, full OTA)" --file-filter='OTA zip | *.zip' 2>/dev/null) || OTA=
    elif command -v kdialog > /dev/null 2>&1; then
      OTA=$(kdialog --title "Select the OTA zip (ColorOS 16, full OTA)" --getopenfilename "$HOME" '*.zip' 2>/dev/null) || OTA=
    fi
  fi
  [ -n "$OTA" ] || OTA=$(ask "Path of the OTA zip (you can drag the file into this window), then Enter:")
fi
OTA=$(clean_path "$OTA")
[ -n "$OTA" ] || die "no file was selected."
[ -f "$OTA" ] || die "file not found: $OTA"
OTA=$(abs_path "$OTA")
OTA_SIZE=$(size_of "$OTA")
if awk -v s="$OTA_SIZE" '$1 !~ /^#/ && $2 == s { ok = 1 } END { exit !ok }' "$SUPPORTED"; then
  note "OK: $OTA (a firmware tested with the kit; its SHA-256 is checked during the build)"
else
  INFO=$(ota_info "$OTA")   # another phone or version: what it is (the build checks it again)
  if [ -z "$INFO" ]; then
    warn "This is not a tested firmware, and what it is cannot be read here (no unzip): the build checks it."
  else
    read -r OTA_ANDROID OTA_INCR OTA_TEXT <<< "$INFO"
    [ "$OTA_ANDROID" != - ] || die "this file ($OTA_SIZE bytes) is not an OTA zip for a phone with A/B updates. Choose a full OTA of ColorOS 16."
    [ "$OTA_ANDROID" = 16 ] || die "this OTA is not supported: $OTA_TEXT. The kit works only with full OTAs of ColorOS 16 (Android 16)."
    [ "$OTA_INCR" = 0 ] || die "this is an incremental OTA ($OTA_TEXT): it only updates a phone from an earlier version. Choose the full OTA."
    note "OK: $OTA ($OTA_TEXT)"
    warn "This firmware has not been tested with the kit (the tested ones are listed above), so the build or the first start may fail."
  fi
fi
OTA_DIR=$(dirname "$OTA")
[ -n "$OUT_DIR" ] || OUT_DIR=$OTA_DIR
OUT_DIR=$(clean_path "$OUT_DIR")
mkdir -p "$OUT_DIR" || die "cannot create $OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)
[ -w "$OUT_DIR" ] || die "cannot write to $OUT_DIR. Choose another folder for the ISO with --out-dir <folder>."
ISO=$OUT_DIR/$ISO_NAME
[ "$(free_gb "$OUT_DIR")" -ge 11 ] || die "the ISO (about 10 GB) needs 11 GB free on the disk of $OUT_DIR."
[ -e "$ISO" ] && warn "$ISO exists and will be replaced."
note "The ISO will be written to: $ISO"

# ------------------------------------------------------------------ 2. the Linux distribution inside ColorOS (none = Android only)
step "2. Linux distribution inside ColorOS (optional)"
note 'The "Linux" app runs Linux desktop apps (Firefox, a terminal, anything you install with the package manager)'
note "in their own windows next to Android apps, and a full Linux desktop (XFCE)."
if [ -z "$LINUX" ]; then
  note "  1  Debian 13 (default, about 0.8 GB)"
  note "  2  Ubuntu 24.04 LTS (about 0.7 GB)"
  note "  3  Arch Linux (about 1.1 GB)"
  note '  4  Android only (no extra distribution and no "Linux" app; a smaller ISO and a shorter build)'
  while [ -z "$LINUX" ]; do
    case $(ask "Choose 1-4 (Enter = 1)") in
    ''|1) LINUX=debian ;; 2) LINUX=ubuntu ;; 3) LINUX=arch ;; 4) LINUX=none ;;
    esac
  done
fi
case $LINUX in
debian) note "Linux distribution: Debian 13" ;; ubuntu) note "Linux distribution: Ubuntu 24.04 LTS" ;;
arch) note "Linux distribution: Arch Linux" ;; none) note "Linux distribution: none (Android only)" ;;
*) die "--linux must be debian, ubuntu, arch or none" ;;
esac

# ------------------------------------------------------------------ 3. terms
step "3. Terms"
note "The build downloads two of Google's Android emulator images (dl.google.com, about 3.7 GB): the ARM translation"
note "layer and the Google apps (Play services, Play Store, WebView, Chrome) are taken from them."
note "They are distributed under the Android SDK License Agreement: $SDK_TERMS"
if [ "$ACCEPT" != 1 ]; then
  [ "$(ask 'If you have read and accept those terms, type yes')" = yes ] || die "the terms were not accepted."
fi

# after a failure: the build's own logs (and on macOS Lima's) go next to the log of this run, for a bug report
save_details() {
  [ -n "${CX_LOG:-}" ] || return 0
  local d=${CX_LOG%.log}-details s= logs=/root/coloros/logs
  mkdir -p "$d" 2> /dev/null || return 0
  if [ "$OS" = Darwin ]; then
    cp "${LIMA_HOME:-$HOME/.lima}/$VM_NAME/"*.log "$d/" 2> /dev/null || true
    limactl shell --workdir / "$VM_NAME" sudo tar -C "/var/lib/coloros-x86-build/rootfs$logs" -czf - . \
      > "$d/build-logs.tgz" 2> /dev/null || rm -f "$d/build-logs.tgz"
  else
    [ "$(id -u)" = 0 ] || s="sudo -n"
    $s tar -C "${ENV_DIR:-/var/lib/coloros-x86-build}/rootfs$logs" -czf - . > "$d/build-logs.tgz" 2> /dev/null \
      || rm -f "$d/build-logs.tgz"
  fi
  rmdir "$d" 2> /dev/null && return 0   # nothing could be saved
  note "Details for a bug report: $d"
}

# ------------------------------------------------------------------ 4. build (Linux)
build_linux() {
  local sudo= c extra= inhibit=
  [ "$(id -u)" = 0 ] || sudo=sudo
  if [ -n "$sudo" ] && ! command -v sudo > /dev/null 2>&1; then die "sudo is needed (or start this as root)."; fi
  for c in unshare chroot mount tar sha256sum readlink; do
    command -v $c > /dev/null 2>&1 || die "'$c' is missing on this Linux (packages util-linux, coreutils, tar)."
  done
  command -v curl > /dev/null 2>&1 || command -v wget > /dev/null 2>&1 || die "curl or wget is needed."
  case $(uname -m) in
  x86_64) ;;
  aarch64|arm64)
    warn "This is an ARM computer: the x86-64 build programs run through emulation (much slower, several hours)."
    [ "$(ask 'If x86-64 emulation (qemu-user-static) is not set up yet, may it be installed with apt? (y/N)')" = y ] \
      && extra=--allow-install ;;
  *) die "this computer's CPU ($(uname -m)) is not supported." ;;
  esac
  step "4. Building the ISO (30 to 60 minutes, plus about 7 GB of downloads)"
  note "This computer: $(uname -sr), $(uname -m), $(getconf _NPROCESSORS_ONLN 2> /dev/null) CPUs"
  note "Keep this window open.${sudo:+ sudo may ask for your password.}"
  if command -v systemd-inhibit > /dev/null 2>&1 && systemd-inhibit --what=sleep:idle --who=x --why=x true > /dev/null 2>&1; then
    inhibit="systemd-inhibit --what=sleep:idle --who=ColorOS-x86_64-Kit --why=building"
    note "The computer will not go to sleep while it runs."
  fi
  # shellcheck disable=SC2086
  $inhibit $sudo bash "$HERE/linux-build.sh" run --ota "$OTA" --out "$ISO" --kit-tar "$KIT_TAR" --runner "$RUNNER" \
    --linux "$LINUX" ${ENV_DIR:+--env-dir "$ENV_DIR"} $extra \
    || { save_details; die "the build stopped (the reason is above). Start again to continue from where it stopped."; }
}

# ------------------------------------------------------------------ 4. build (macOS, in a Lima virtual machine)
vm_status() { limactl list --format '{{.Status}}' "$VM_NAME" 2>/dev/null || true; }
build_macos() {
  local major arch rosetta= brew= b cpus mem status
  major=$(sw_vers -productVersion | cut -d. -f1)
  [ "$major" -ge 13 ] || die "macOS 13 (Ventura) or later is needed."
  arch=$(uname -m)
  step "4. The Linux virtual machine (Lima)"
  note "This Mac: macOS $(sw_vers -productVersion), $arch, $(sysctl -n hw.ncpu) CPUs, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB of memory, $(free_gb "$HOME") GB free"
  for b in /opt/homebrew/bin /usr/local/bin; do
    if ! command -v limactl > /dev/null 2>&1 && [ -x "$b/limactl" ]; then PATH=$b:$PATH; fi
  done
  if ! command -v limactl > /dev/null 2>&1; then
    for b in brew /opt/homebrew/bin/brew /usr/local/bin/brew; do
      if command -v "$b" > /dev/null 2>&1; then brew=$b; break; fi
    done
    [ -n "$brew" ] || die "Lima is needed. Install Homebrew (https://brew.sh), then run: brew install lima - and start this again."
    [ "$(ask 'Lima (a tool for Linux virtual machines, https://lima-vm.io) is not installed. Install it with Homebrew now? (y/N)')" = y ] \
      || die "install Lima (brew install lima), then start this again."
    "$brew" install lima || die "brew install lima failed (see above)."
    PATH=$("$brew" --prefix)/bin:$PATH
  fi
  note "$(limactl --version 2>/dev/null | head -n 1)"
  if [ "$arch" = arm64 ]; then
    if ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
      warn "Apple's Rosetta is needed to run the x86-64 build programs on Apple silicon."
      [ "$(ask "Install Rosetta now? This accepts Apple's Rosetta license (y/N)")" = y ] \
        || die "install Rosetta (softwareupdate --install-rosetta), then start this again."
      softwareupdate --install-rosetta --agree-to-license || die "Rosetta could not be installed."
    fi
    rosetta=--rosetta
  fi
  cpus=$(sysctl -n hw.ncpu)
  mem=$(( $(sysctl -n hw.memsize) / 1073741824 / 2 ))
  [ "$mem" -ge 4 ] || mem=4
  [ "$mem" -le 16 ] || mem=16
  if ! limactl list -q 2>/dev/null | grep -qx "$VM_NAME"; then
    [ "$(free_gb "$HOME")" -ge 110 ] || die "the build needs about 110 GB free on this Mac's disk (now $(free_gb "$HOME") GB)."
    [ "$(sysctl -n hw.memsize)" -ge 12000000000 ] || warn "This Mac has less than 12 GB of memory; the build may be slow or fail."
    note "Creating the virtual machine '$VM_NAME' (Ubuntu 24.04, $cpus CPUs, $mem GB of memory, disk up to 160 GB)"
    # the folder of the OTA zip is shared read-only, at the same path inside the virtual machine
    # shellcheck disable=SC2086
    limactl create --tty=false --name="$VM_NAME" --vm-type=vz $rosetta --cpus="$cpus" --memory="$mem" --disk=160 \
        --mount-only "$OTA_DIR" template:ubuntu-24.04 \
      || limactl create --tty=false --name="$VM_NAME" --vm-type=vz $rosetta --cpus="$cpus" --memory="$mem" --disk=160 \
        --mount-only "$OTA_DIR" template://ubuntu-24.04 \
      || { save_details; die "could not create the virtual machine (see above)."; }
  else
    note "The virtual machine '$VM_NAME' exists already (from an earlier run); it is used again."
  fi
  status=$(vm_status)
  if [ "$status" != Running ]; then
    note "Starting it (the first start downloads Ubuntu and takes a few minutes)"
    limactl start --tty=false "$VM_NAME" > /dev/null || { save_details; die "the virtual machine does not start (see above)."; }
  fi
  if ! limactl shell --workdir / "$VM_NAME" test -f "$OTA"; then
    note "Sharing $OTA_DIR with the virtual machine (it restarts)"
    limactl stop "$VM_NAME" > /dev/null || true
    limactl edit --tty=false "$VM_NAME" --mount-only "$OTA_DIR" > /dev/null || die "could not change the shared folder."
    limactl start --tty=false "$VM_NAME" > /dev/null || { save_details; die "the virtual machine does not start (see above)."; }
    limactl shell --workdir / "$VM_NAME" test -f "$OTA" \
      || die "the virtual machine cannot read $OTA. If macOS asked whether Lima (or Terminal) may access that folder, allow it and start again; or move the OTA zip to another folder."
  fi
  limactl shell --workdir / "$VM_NAME" mkdir -p /tmp/cxsrc
  limactl copy "$KIT_TAR" "$HERE/linux-build.sh" "$RUNNER" "$VM_NAME:/tmp/cxsrc/" || die "could not copy the kit into the virtual machine."
  step "5. Building the ISO (about 1 to 2 hours, plus about 7 GB of downloads)"
  note "Keep this window open. The Mac will not go to sleep while it runs."
  local vm_iso=/var/lib/coloros-x86-build/out/$ISO_NAME
  caffeinate -i limactl shell --workdir / "$VM_NAME" sudo bash /tmp/cxsrc/linux-build.sh run --vm --ota "$OTA" \
      --out "$vm_iso" --kit-tar /tmp/cxsrc/kit.tar --runner /tmp/cxsrc/wsl-run.sh --linux "$LINUX" \
    || { save_details; die "the build stopped (the reason is above). Start again to continue from where it stopped."; }
  note "Copying the ISO out of the virtual machine"
  limactl shell --workdir / "$VM_NAME" sudo chmod 0644 "$vm_iso"
  rm -f "$ISO.part"
  caffeinate -i limactl copy "$VM_NAME:$vm_iso" "$ISO.part" || { rm -f "$ISO.part"; die "could not copy the ISO out of the virtual machine (start again: finished steps are skipped)."; }
  mv -f "$ISO.part" "$ISO"
  limactl shell --workdir / "$VM_NAME" sudo rm -f "$vm_iso" || true
  note "Stopping the virtual machine (it is started again by the next build)"
  limactl stop "$VM_NAME" > /dev/null 2>&1 || true
}

if [ "$OS" = Darwin ]; then build_macos; else build_linux; fi
[ -f "$ISO" ] || die "the build finished, but $ISO is not there."
echo
echo "${GR}ISO ready: $ISO ($(( $(size_of "$ISO") / 1048576 )) MiB)${NO}"

# ------------------------------------------------------------------ USB stick
if [ "$NO_USB" != 1 ]; then
  step "USB stick"
  if [ "$(ask 'Write the ISO to a USB stick now (16 GB or larger; everything on it is erased)? (y/N)')" = y ]; then
    bash "$HERE/write-usb.sh" "$ISO" || warn "The USB stick was not written. You can try again with: bash write-usb.sh"
  else
    note "You can do it later with: bash write-usb.sh"
  fi
fi

# ------------------------------------------------------------------ the build environment
if [ "$KEEP_ENV" != 1 ]; then
  step "The build environment"
  if [ "$OS" = Darwin ]; then
    note "The virtual machine '$VM_NAME' takes about $(du -sh "${LIMA_HOME:-$HOME/.lima}/$VM_NAME" 2>/dev/null | cut -f1) (it keeps the downloads for the next build)."
    if [ "$(ask 'Remove it now? The next build downloads everything again. (y/N)')" = y ]; then
      limactl delete -f "$VM_NAME" && note "Removed."
    else
      note "Kept. To remove it later: limactl delete -f $VM_NAME"
    fi
  else
    s=; [ "$(id -u)" = 0 ] || s=sudo
    note "The build environment takes about $($s bash "$HERE/linux-build.sh" size ${ENV_DIR:+--env-dir "$ENV_DIR"}) (it keeps the downloads for the next build)."
    if [ "$(ask 'Remove it now? The next build downloads everything again. (y/N)')" = y ]; then
      $s bash "$HERE/linux-build.sh" remove ${ENV_DIR:+--env-dir "$ENV_DIR"}
    else
      note "Kept. To remove it later: sudo bash unix/linux-build.sh remove${ENV_DIR:+ --env-dir $ENV_DIR}"
    fi
  fi
fi
echo
echo "${GR}Next: boot the target PC from the USB stick (Secure Boot off). See README for the steps.${NO}"
