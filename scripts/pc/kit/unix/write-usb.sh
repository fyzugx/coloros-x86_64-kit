#!/usr/bin/env bash
# write-usb.sh - ColorOS x86_64 Kit (unofficial): write the installer ISO to a USB stick, byte for byte, on Linux or macOS
# (like Rufus "DD image" mode on Windows). EVERYTHING ON THE STICK IS ERASED.
# Only USB disks are offered, never the disk that this system runs from.
#
#   bash write-usb.sh [<ISO>] [--allow-large]
#
# It asks you to type YES before it erases anything, writes with sudo (it may ask for your password), and then reads
# the stick back and compares it with the ISO.
#   --allow-large   also offer USB disks larger than 256 GB (external SSDs and hard disks)
# Written for bash 3.2 (the bash of macOS).
set -eu
ISO= DEVICE= YES=0 MAX_GB=256
OS=$(uname -s)
if [ -t 1 ]; then CY=$(printf '\033[36m'); YE=$(printf '\033[33m'); RE=$(printf '\033[31m'); GR=$(printf '\033[32m'); NO=$(printf '\033[0m'); else CY= YE= RE= GR= NO=; fi
step() { echo; echo "${CY}== $*${NO}"; }
note() { echo "   $*"; }
warn() { echo "${YE}   $*${NO}"; }
die() { echo; echo "${RE}STOPPED: $*${NO}"; exit 1; }
ask() {
  local a=
  # the question goes to stderr, the same way as the rest of the output, so it cannot overtake it
  printf '%s ' "$1" >&2
  if { IFS= read -r a < /dev/tty; } 2> /dev/null; then
    if [ "${CX_COLOR:-}" = 1 ]; then printf '\033[1A\n' >&2; fi   # a line end for the log of build-iso.sh
  else
    a=; echo >&2
  fi
  printf '%s' "$a" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
size_of() { wc -c < "$1" | tr -d ' '; }
gb() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1e9 }'; }
sha() { if command -v sha256sum > /dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

while [ $# -gt 0 ]; do
  case $1 in
  --allow-large) MAX_GB=100000; shift ;;
  --device) DEVICE=$2; shift 2 ;;   # testing only: write to this device or file without the disk list
  --yes) YES=1; shift ;;            # testing only (with --device): do not ask for YES
  -*) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  *) ISO=$1; shift ;;
  esac
done
SUDO=; [ "$(id -u)" = 0 ] || SUDO=sudo

step "USB stick: write the installer ISO"
if [ -z "$ISO" ]; then
  d=$(cd "$(dirname "$0")/.." && pwd)
  for f in "$d/ColorOS16_x86_64_installer.iso" "$PWD/ColorOS16_x86_64_installer.iso"; do [ -f "$f" ] && { ISO=$f; break; }; done
  [ -n "$ISO" ] || ISO=$(ask "Path of the ISO (ColorOS16_x86_64_installer.iso; you can drag it into this window):")
  case $ISO in \"*\") ISO=${ISO#\"}; ISO=${ISO%\"} ;; \'*\') ISO=${ISO#\'}; ISO=${ISO%\'} ;; esac
  ISO=$(printf '%s' "$ISO" | sed 's/\\\(.\)/\1/g')
fi
[ -f "$ISO" ] || die "ISO not found: $ISO"
ISO_SIZE=$(size_of "$ISO")
note "ISO: $ISO ($(gb "$ISO_SIZE") GB)"

# ------------------------------------------------------------------ the USB disks
LIST=   # lines: device|size in bytes|description
if [ -n "$DEVICE" ]; then
  if [ -b "$DEVICE" ]; then s=$($SUDO blockdev --getsize64 "$DEVICE"); else s=$(size_of "$DEVICE" 2>/dev/null || echo 0); fi
  LIST="$DEVICE|$s|(given with --device)"
elif [ "$OS" = Linux ]; then
  command -v lsblk > /dev/null 2>&1 || die "lsblk (util-linux) is needed."
  # the disks under this system's own file systems (also through LVM, encryption or RAID), even when they are USB disks
  SYSDISKS=$(for m in / /boot /boot/efi /usr /var /home; do
      s=$(findmnt -nvo SOURCE "$m" 2>/dev/null) || continue
      [ -b "$s" ] && lsblk -lnspo NAME,TYPE "$s" 2>/dev/null
    done | awk '$2 == "disk" { print $1 }' | sort -u)
  LIST=$(lsblk -dnbpo NAME,TRAN,TYPE,SIZE,MODEL 2>/dev/null | while read -r name tran type size model; do
    [ "$type" = disk ] && [ "$tran" = usb ] || continue
    printf '%s\n' "$SYSDISKS" | grep -qx "$name" && continue
    echo "$name|$size|${model:-USB disk}"
  done)
elif [ "$OS" = Darwin ]; then
  LIST=$(diskutil list external physical 2>/dev/null | awk '/^\/dev\/disk[0-9]+/ { print $1 }' | while read -r d; do
    info=$(diskutil info "$d" 2>/dev/null) || continue
    echo "$info" | grep -q 'Protocol: *USB' || continue
    echo "$info" | grep -q 'Internal: *Yes' && continue
    size=$(echo "$info" | sed -n 's/.*Disk Size:.*(\([0-9]*\) Bytes).*/\1/p' | head -n 1)
    name=$(echo "$info" | sed -n 's/.*Device \/ Media Name: *//p' | head -n 1)
    echo "$d|${size:-0}|${name:-USB disk}"
  done)
else
  die "this script is for Linux and macOS. On Windows, use Write-USB.cmd."
fi
[ -n "$LIST" ] || die "no USB disk was found. Plug in the USB stick (16 GB or larger) and start again."

n=0
echo "$LIST" | while IFS='|' read -r dev size desc; do
  n=$((n + 1))
  note "  $n  $dev  $(gb "$size") GB  $desc"
done
count=$(echo "$LIST" | wc -l | tr -d ' ')
if [ "$count" = 1 ]; then pick=1; else pick=$(ask "Which disk? 1-$count:"); fi
case $pick in ''|*[!0-9]*) die "no disk was chosen." ;; esac
[ "$pick" -ge 1 ] && [ "$pick" -le "$count" ] || die "no disk was chosen."
line=$(echo "$LIST" | sed -n "${pick}p")
DEV=${line%%|*}; rest=${line#*|}; DEV_SIZE=${rest%%|*}; DESC=${rest#*|}
[ "$DEV_SIZE" -ge "$ISO_SIZE" ] || die "$DEV ($(gb "$DEV_SIZE") GB) is smaller than the ISO ($(gb "$ISO_SIZE") GB)."
[ "$DEV_SIZE" -le $((MAX_GB * 1000000000)) ] || die "$DEV is larger than $MAX_GB GB, so it is probably not a USB stick. Use --allow-large if you are sure."

step "Writing"
warn "EVERYTHING on $DEV ($(gb "$DEV_SIZE") GB, $DESC) will be erased."
if [ "$OS" = Linux ] && [ -b "$DEV" ]; then
  parts=$(lsblk -lnpo NAME,MOUNTPOINT "$DEV" 2>/dev/null | awk 'NF == 2 { print "     " $1 " is mounted at " $2 }')
  [ -z "$parts" ] || { note "Mounted now (they are unmounted first):"; echo "$parts"; }
fi
if [ "$YES" != 1 ]; then
  [ "$(ask "Type YES to erase $DEV and write the ISO:")" = YES ] || die "nothing was written."
fi

if [ "$OS" = Darwin ] && [ -z "$DEVICE" ]; then
  diskutil unmountDisk "$DEV" > /dev/null || die "could not unmount $DEV (close any window that uses it)."
  RAW=/dev/r${DEV#/dev/}
  progress=; dd if=/dev/zero of=/dev/null count=1 status=progress > /dev/null 2>&1 && progress=status=progress
  note "Writing (this takes 5 to 30 minutes; sudo may ask for your password)"
  # shellcheck disable=SC2086
  $SUDO dd if="$ISO" of="$RAW" bs=4m $progress || die "writing failed."
  note "Reading it back to compare"
  want=$(sha < "$ISO")
  got=$($SUDO dd if="$RAW" bs=4m 2>/dev/null | head -c "$ISO_SIZE" | sha)
  [ "$want" = "$got" ] || die "the stick does not match the ISO (a bad stick?). Try again or use another stick."
  diskutil eject "$DEV" > /dev/null 2>&1 || true
else
  if [ -b "$DEV" ]; then
    for p in $(lsblk -lnpo NAME "$DEV" 2>/dev/null); do
      if lsblk -no MOUNTPOINT "$p" 2>/dev/null | grep -q .; then $SUDO umount "$p" || die "could not unmount $p (close any window that uses it)."; fi
    done
  fi
  note "Writing (this takes 5 to 30 minutes; sudo may ask for your password)"
  $SUDO dd if="$ISO" of="$DEV" bs=4M conv=fsync oflag=direct status=progress || die "writing failed."
  [ -b "$DEV" ] && { $SUDO blockdev --flushbufs "$DEV" 2>/dev/null || true; }
  note "Reading it back to compare"
  want=$(sha < "$ISO")
  got=$($SUDO dd if="$DEV" bs=4M iflag=direct status=none 2>/dev/null | head -c "$ISO_SIZE" | sha)
  [ "$want" = "$got" ] || die "the stick does not match the ISO (a bad stick?). Try again or use another stick."
fi
echo
echo "${GR}Done: $DEV has the installer and matches the ISO. You can remove the stick now.${NO}"
