#!/usr/bin/env bash
# Assemble (since 2026-11-30): build the PC installer ISO from the user's own ColorOS OTA zip and this kit
# (prebuilt parts + scripts). Everything else (the AOSP base, Google's emulator images, firmware for PC hardware,
# the Linux distribution) is downloaded from its official source and checked against the size and SHA-256 in pc/kit/inputs.txt.
# The OTA zip: the firmware tested with the kit is the one in inputs.txt (its SHA-256 and those of its images are checked).
# Since 2026-12-04 other full OTAs of ColorOS 16 (Android 16) are tried as they are: untested, so they may fail.
#
# Usage (as root on WSL or another Linux):
#   bash 90_assemble.sh <OTA zip> [ISO path (default /root/coloros/out/ColorOS16_x86_64_installer.iso)]
#   bash 90_assemble.sh --check-urls        only check that the download locations still answer (downloads nothing)
# Environment:
#   ACCEPT_ANDROID_SDK_LICENSE=1  accept the Android SDK License Agreement, under which Google's emulator images are
#                                 distributed. Without it, the script shows where the terms are and asks first
#   KEEP=1                        keep the intermediate files (by default everything except dl/ and the ISO is deleted)
#   CX_LINUX=<distribution>       the Linux that runs inside ColorOS (the "Linux" app: Linux desktop apps in windows):
#                                 debian (default, Debian 13), ubuntu (Ubuntu 24.04 LTS), arch (Arch Linux) or none
#
# The work folder is always /root/coloros (the other scripts expect it). If it has files but no assembly marker
# (.cx-assemble), it may belong to something else (a development setup), so the script stops.
# If the script stops halfway, run the same command again: finished steps are skipped.
# The resulting ISO contains OPPO's and Google's software: it is for your own use only. Do not share it.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin   # never the Windows tools that WSL appends
S=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)   # where this script is (the kit's scripts/)
export CX_SCRIPTS=$S
C=/root/coloros
DL=$C/dl                    # downloads (kept at the end, reused by the next build)
ST=$C/.assemble             # markers of finished steps
LOGS=$C/logs                # one log per step
OT=$C/otatools/bin
IN=$S/pc/kit/inputs.txt
# the ColorOS partitions taken from the OTA: all of FW_NEED, and those of FW_OPT that it has
FW_NEED=(system system_ext product vendor my_product)
FW_OPT=(odm my_engineering my_stock my_heytap my_carrier my_region my_bigball my_manifest)
NEED_GB=${NEED_GB:-100}     # free space needed (the 2026-11-30 test peaked at about 75 GB, including 6 GB of downloads, not the OTA zip)
SDK_TERMS=https://developer.android.com/studio/terms
t0=$SECONDS
say() { printf '[%s %4dm] %s\n' "$(date +%H:%M:%S)" $(( (SECONDS - t0) / 60 )) "$*"; }
die() { echo "STOPPED: $*" >&2; exit 1; }
field() { awk -v k="$1" -v n="$2" '$1 == k { print $n; exit }' "$IN"; }   # inputs.txt columns (2 file 3 size 4 SHA-256 5 URL)
drop_caches() { echo 1 > /proc/sys/vm/drop_caches 2>/dev/null || true; }   # on WSL the page cache of read files can use up the memory

# run a step's command with its output in $LOGS/<name>.log; print a line every minute so that it does not look stuck
run_logged() {  # name command...
  local name=$1 log=$LOGS/$1.log n=0 pid rc=0; shift
  mkdir -p "$LOGS"
  "$@" > "$log" 2>&1 < /dev/null &
  pid=$!
  while kill -0 "$pid" 2> /dev/null; do
    sleep 5; n=$((n + 1))
    [ $((n % 12)) = 0 ] && say "    ... still working ($((n / 12)) min)"
  done
  wait "$pid" || rc=$?
  if [ "$rc" != 0 ]; then
    tail -n 25 "$log" | sed 's/^/    | /'
    die "this step failed (exit code $rc). Full log: $log"
  fi
}

# ---------------------------------------------------------------- only check the download locations
if [ "${1:-}" = --check-urls ]; then
  bad=0
  while read -r k f size sha url; do
    case $k in ''|'#'*) continue ;; esac
    [ "$url" = - ] && continue
    code=$(curl -sL --connect-timeout 20 --max-time 60 -r 0-0 -o /dev/null -w '%{http_code}' "$url" || true)
    printf '%-9s %s %s\n' "$k" "$code" "$f"
    case $code in 200|206) ;; *) bad=1 ;; esac
  done < "$IN"
  exit $bad
fi
[ $# -ge 1 ] || { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 1; }
OTA=$(readlink -f "$1")
ISO_OUT=${2:-$C/out/ColorOS16_x86_64_installer.iso}
LINUX=${CX_LINUX:-debian}
case $LINUX in
debian) LINUX_NAME="Debian 13"; LINUX_INPUTS="debkeyring" ;;
ubuntu) LINUX_NAME="Ubuntu 24.04 LTS"; LINUX_INPUTS="ubukeyring mozkey" ;;
arch)   LINUX_NAME="Arch Linux"; LINUX_INPUTS="archboot" ;;
none)   LINUX_NAME="none"; LINUX_INPUTS="" ;;
*) die "CX_LINUX=$LINUX is not one of: debian, ubuntu, arch, none" ;;
esac
export CX_LINUX=$LINUX   # 81 reads it too
[ "$(id -u)" = 0 ] || die "run this as root"
[ -f "$OTA" ] || die "OTA zip not found: $1"

# ---------------------------------------------------------------- work folder
if [ -d "$C" ] && [ -n "$(ls -A "$C" 2>/dev/null)" ] && [ ! -f "$C/.cx-assemble" ]; then
  die "$C has other files in it (it does not look like an assembly folder). Empty it, or run this in another environment"
fi
mkdir -p "$C" "$DL" "$ST" "$LOGS"
touch "$C/.cx-assemble"
exec > >(tee -a "$C/assemble.log") 2>&1
say "Starting (kit: $(cd "$S/.." && pwd), OTA: $OTA, Linux: $LINUX_NAME)"

# step markers. When the kit changes, the steps that depend on it (72 and later) run again
done_mark() { touch "$ST/$1"; }
is_done() { [ -f "$ST/$1" ]; }
KIT_ID=$( { cat "$S/../MANIFEST.sha256" 2>/dev/null || find "$S" -type f -name '*.sh' -exec sha256sum {} + | sort; } | sha256sum | cut -c1-16)
if [ "$(cat "$ST/kit" 2>/dev/null)" != "$KIT_ID" ]; then
  rm -f "$ST"/build_*
  echo "$KIT_ID" > "$ST/kit"
fi
# another Linux choice than last time: the Linux part and the steps that use it run again
if [ "$(cat "$ST/linux" 2>/dev/null)" != "$LINUX" ]; then
  rm -f "$ST/build_linux" "$ST/build_images" "$ST/build_iso"
  echo "$LINUX" > "$ST/linux"
fi

# ---------------------------------------------------------------- 1. tools and free space
step_host() {
  say "1. Tools and free space"
  if [ -f "$S/../MANIFEST.sha256" ]; then
    ( cd "$S/.." && sha256sum -c --quiet MANIFEST.sha256 ) || die "kit files are damaged or modified (they do not match MANIFEST.sha256)"
  fi
  local pkgs=(gcc libc6-dev python3 python3-pil rsync cpio lz4 zstd xz-utils unzip curl ca-certificates openssl e2fsprogs gdisk
              busybox-static efibootmgr dosfstools grub-common grub-efi-amd64-bin grub-pc-bin xorriso mtools debootstrap kmod file
              util-linux mount attr)
  if command -v dpkg > /dev/null; then
    local missing=() p
    for p in "${pkgs[@]}"; do dpkg -s "$p" > /dev/null 2>&1 || missing+=("$p"); done
    command -v java > /dev/null || missing+=(default-jre-headless)   # otatools' signapk.jar (81 signs two APEXes)
    if [ ${#missing[@]} -gt 0 ]; then
      say "  installing Ubuntu packages: ${missing[*]}"
      DEBIAN_FRONTEND=noninteractive apt-get update -q > "$LOGS/apt.log" 2>&1 || { tail -20 "$LOGS/apt.log"; die "apt-get update failed"; }
      DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${missing[@]}" >> "$LOGS/apt.log" 2>&1 \
        || { tail -20 "$LOGS/apt.log"; die "could not install the packages"; }
    fi
  else
    echo "  (no dpkg: package check skipped. Only Ubuntu and Debian are tested)"
  fi
  grep -qw erofs /proc/filesystems || modprobe erofs 2> /dev/null || die "this Linux kernel cannot read erofs"
  [ -e /dev/loop-control ] || modprobe loop 2> /dev/null || die "loop devices are not available"
  local free; free=$(df -P -BG "$C" | awk 'NR == 2 { sub("G", "", $4); print $4 }')
  [ "$free" -ge "$NEED_GB" ] || [ -f "$ST/space_ok" ] \
    || die "only ${free} GB free (about ${NEED_GB} GB is needed; NEED_GB= changes this)"
  touch "$ST/space_ok"   # when resuming, the space already used is not free any more, so do not check again
  say "  OK (${free} GB free)"
}

# ---------------------------------------------------------------- downloads (size and SHA-256 are checked)
fetch() {  # name -> $DL/<file>
  local k=$1 f size sha url
  f=$(field "$k" 2); size=$(field "$k" 3); sha=$(field "$k" 4); url=$(field "$k" 5)
  [ -n "$f" ] || die "$k is missing in inputs.txt"
  local d=$DL/$f ok=$DL/.ok.$f
  if [ -f "$d" ] && [ -f "$ok" ] && [ "$(cat "$ok")" = "$(stat -c '%s %Y' "$d")" ]; then return 0; fi
  if [ ! -f "$d" ]; then
    say "  downloading $f ($(( size / 1048576 )) MiB)"
    curl -fL --connect-timeout 30 --speed-limit 10240 --speed-time 120 --retry 5 --retry-delay 10 --retry-all-errors -C - -sS -o "$d.part" "$url" || die "could not download $f ($url)"
    mv "$d.part" "$d"
  fi
  [ "$(stat -c %s "$d")" = "$size" ] || { mv "$d" "$d.bad"; die "$f has the wrong size (run again to download it again)"; }
  [ "$(sha256sum < "$d" | cut -d' ' -f1)" = "$sha" ] || { mv "$d" "$d.bad"; die "$f has the wrong SHA-256 (run again to download it again)"; }
  rm -f "$d.bad"
  stat -c '%s %Y' "$d" > "$ok"
}
place() {  # put a download where a step's script looks for it (a hard link on the same disk takes no space)
  mkdir -p "$(dirname "$2")"
  [ -f "$2" ] && [ "$(stat -c %i "$2")" = "$(stat -c %i "$1")" ] && return 0
  rm -f "$2"; ln "$1" "$2" 2> /dev/null || cp "$1" "$2"
}

# ---------------------------------------------------------------- 2. the OTA zip, and the ColorOS images in it
# The firmware tested with the kit are the "ota" lines of inputs.txt: the zip's SHA-256 picks the line, and the SHA-256
# of its images are in pc/kit/firmware/<file name without .zip>.sha256 (2026-12-04: two, Find X9 Ultra and Find X9).
# Other full OTAs of ColorOS 16 (Android 16) are used as they are; the steps read what they need from the firmware itself
FW_TESTED=0
FW_HASHES=
step_ota() {
  say "2. Checking the OTA zip"
  local id info sha
  id="$OTA $(stat -c '%s %Y' "$OTA")"
  if [ "$(sed -n 1p "$ST/ota_ok" 2>/dev/null)" != "$id" ] || [ -z "$(sed -n 3p "$ST/ota_ok" 2>/dev/null)" ]; then
    info=$(python3 -I - "$OTA" <<'EOF'
import sys, zipfile
def fail(m):
    print(m); sys.exit(1)
try:
    z = zipfile.ZipFile(sys.argv[1]); names = set(z.namelist())
except Exception as e:
    fail("this file is not a zip file (%s)" % e)
if "payload.bin" not in names or "META-INF/com/android/metadata" not in names:
    fail("this zip is not an OTA for a phone with A/B updates (it has no payload.bin or no metadata)")
p = {}
for l in z.read("META-INF/com/android/metadata").decode("utf-8", "replace").splitlines():
    k, _, v = l.partition("=")
    p[k.strip()] = v.strip()
v = p.get("version_name") or p.get("ota_version") or "unknown version"
a = p.get("android_version", "")
if a != "16":
    fail("this OTA (%s) is for Android %s. The kit works only with ColorOS 16 (Android 16)" % (v, a or "?"))
if "pre-build" in p or p.get("ota-type", "AB") != "AB":
    fail("this is an incremental OTA (%s): it only updates a phone from an earlier version. Use the full OTA" % v)
b = p.get("post-build", "").split("/")   # brand/product/device:version/build id/...
print("%s (%s, Android 16%s)" % (v, b[0] or "?", ", " + b[3] if len(b) > 3 else ""))
EOF
) || die "${info:-the OTA zip could not be read}"
    say "  computing the SHA-256 of the OTA zip"
    sha=$(sha256sum < "$OTA" | cut -d' ' -f1)
    printf '%s\n%s\n%s\n' "$id" "$sha" "$info" > "$ST/ota_ok"
  fi
  sha=$(sed -n 2p "$ST/ota_ok"); info=$(sed -n 3p "$ST/ota_ok")
  local tested
  tested=$(awk -v s="$sha" '$1 == "ota" && $4 == s { print $2; exit }' "$IN")
  if [ -n "$tested" ] && [ "${CX_TEST_UNTESTED:-0}" != 1 ]; then   # (testing: CX_TEST_UNTESTED=1)
    FW_TESTED=1; FW_HASHES=$S/pc/kit/firmware/${tested%.zip}.sha256
    [ -f "$FW_HASHES" ] || die "the kit is incomplete: $FW_HASHES is missing"
    say "  OK: $info, a firmware tested with the kit"
  else
    say "  OK: $info"
    say "  NOTE: this firmware has not been tested with the kit (tested: $(awk '$1 == "ota" { printf "%s%s", s, $2; s = ", " }' "$IN")). The build or the first start may fail"
  fi
  # another firmware than last time: everything made from it is made again (kits before 2026-12-04 kept no record, and
  # could only use the tested firmware)
  if [ ! -f "$ST/firmware" ] && is_done images; then field ota 4 > "$ST/firmware"; fi
  if [ "$(cat "$ST/firmware" 2>/dev/null)" != "$sha" ]; then
    rm -f "$ST/images" "$ST/build_libs" "$ST/build_merge" "$ST/build_images" "$ST/build_iso"
    echo "$sha" > "$ST/firmware"
  fi
}
step_tools() {
  is_done tools && return 0
  say "3. AOSP tools (otatools)"
  fetch otatools
  rm -rf "$C/otatools"; mkdir -p "$C/otatools"
  unzip -q -o "$DL/$(field otatools 2)" -d "$C/otatools"
  [ -x "$OT/ota_extractor" ] && [ -x "$OT/lpmake" ] || die "otatools does not contain what was expected"
  done_mark tools
}
step_images() {
  is_done images && return 0
  local pl off parts p want=() T=$C/images.tmp
  # payload.bin is stored uncompressed in the zip, so it is read in place (no 10 GB copy). Its manifest lists the partitions
  pl=$(python3 -I - "$OTA" <<'EOF'
import struct, sys, zipfile
def fail(m):
    print(m); sys.exit(1)
z = zipfile.ZipFile(sys.argv[1])
i = z.getinfo("payload.bin")
if i.compress_type != zipfile.ZIP_STORED:
    fail("payload.bin is compressed")
f = open(sys.argv[1], "rb"); f.seek(i.header_offset); h = f.read(30)
n, m = struct.unpack("<HH", h[26:30])
off = i.header_offset + 30 + n + m
f.seek(off); hd = f.read(24)
if hd[:4] != b"CrAU":
    fail("payload.bin is not an A/B OTA payload")
ver, size = struct.unpack(">QQ", hd[4:20])
f.seek(off + (24 if ver >= 2 else 20)); man = f.read(size)
def varint(b, p):
    r = s = 0
    while True:
        c = b[p]; p += 1; r |= (c & 0x7f) << s; s += 7
        if c < 0x80:
            return r, p
def fields(b):  # protobuf: (field number, value) pairs
    p = 0
    while p < len(b):
        k, p = varint(b, p); t = k & 7
        if t == 0: v, p = varint(b, p)
        elif t == 1: v = b[p:p + 8]; p += 8
        elif t == 2: l, p = varint(b, p); v = b[p:p + l]; p += l
        elif t == 5: v = b[p:p + 4]; p += 4
        else: fail("payload.bin: unexpected protobuf wire type %d" % t)
        yield k >> 3, v
print(off)   # DeltaArchiveManifest.partitions = 13, PartitionUpdate.partition_name = 1
print(" ".join(v2.decode() for k, v in fields(man) if k == 13 for k2, v2 in fields(v) if k2 == 1))
EOF
) || die "${pl:-could not read payload.bin}"
  off=${pl%%$'\n'*}; parts=" ${pl#*$'\n'} "
  for p in "${FW_NEED[@]}"; do
    case $parts in *" $p "*) want+=("$p") ;; *) die "this OTA has no $p partition: it does not look like a ColorOS firmware" ;; esac
  done
  for p in "${FW_OPT[@]}"; do
    case $parts in *" $p "*) want+=("$p") ;; esac
  done
  say "4. Extracting the ColorOS images (${#want[@]} partitions, about 12 GB)"
  rm -rf "$T"; mkdir -p "$T"
  "$OT/ota_extractor" --payload "$OTA" --payload_offset "$off" --output_dir "$T" \
    --partitions "$(IFS=,; echo "${want[*]}")" > "$LOGS/ota_extractor.log" 2>&1 || { tail -5 "$LOGS/ota_extractor.log"; die "extraction failed"; }
  if [ "$FW_TESTED" = 1 ]; then
    ( cd "$T" && sha256sum -c --quiet "$FW_HASHES" ) || die "the extracted images do not match their SHA-256"
  fi
  rm -rf "$C/images"; mv "$T" "$C/images"
  drop_caches
  done_mark images
}

# ---------------------------------------------------------------- 3. the AOSP base (Cuttlefish x86_64)
step_aosp() {
  is_done aosp && return 0
  say "5. AOSP base (Cuttlefish x86_64, build 14253210)"
  fetch aosp
  local z=$DL/$(field aosp 2) X=$C/cf/x86_64 T=$C/cf/tmp f
  rm -rf "$C/cf"; mkdir -p "$X" "$T" "$C/cf/x86parts"
  unzip -q -o "$z" -d "$X" -x super.img userdata.img
  # the same shape Cuttlefish gives them before it boots: vbmeta padded with zeros to 64 KiB, userdata unsparsed
  for f in vbmeta.img vbmeta_system.img vbmeta_system_dlkm.img vbmeta_vendor_dlkm.img; do
    [ "$(stat -c %s "$X/$f")" -lt 65536 ] && truncate -s 65536 "$X/$f"
  done
  unzip -q -o "$z" super.img userdata.img -d "$T"
  "$OT/simg2img" "$T/userdata.img" "$X/userdata.img"
  "$OT/simg2img" "$T/super.img" "$T/super.raw"; rm -f "$T/super.img"
  "$OT/lpunpack" "$T/super.raw" "$C/cf/x86parts/" > /dev/null
  rm -rf "$T"
  drop_caches
  done_mark aosp
}

# ---------------------------------------------------------------- 4. Google's emulator images (ARM translation, Google apps)
step_google() {
  if is_done ndk && is_done gapps; then return 0; fi
  if [ "${ACCEPT_ANDROID_SDK_LICENSE:-0}" != 1 ]; then
    echo
    echo "Two of Google's Android emulator images are needed (from dl.google.com, about 3.7 GB together):"
    echo "  $(field ndk 2)   (for the ARM translation layer, libndk_translation)"
    echo "  $(field gapps 2) (for Google Play services, Play Store, WebView and Chrome)"
    echo "They are distributed under the Android SDK License Agreement: $SDK_TERMS"
    if [ -t 0 ]; then
      local a; read -r -p "If you have read and accept those terms, type yes: " a
      [ "$a" = yes ] || die "the terms were not accepted"
    else
      die "to accept those terms, run again with ACCEPT_ANDROID_SDK_LICENSE=1"
    fi
  fi
  if ! is_done ndk; then
    say "6. ARM translation layer (74)"
    fetch ndk; place "$DL/$(field ndk 2)" "$C/sysimg/$(field ndk 2)"
    run_logged 74_ndk_translation bash "$S/74_extract_ndk_translation.sh"
    rm -rf "$C/sysimg/ex36"; drop_caches
    done_mark ndk
  fi
  if ! is_done gapps; then
    say "7. Google apps, x86_64 (88)"
    fetch gapps; place "$DL/$(field gapps 2)" "$C/pc/gapps/dl/$(field gapps 2)"
    run_logged 88_gapps env REBUILD=1 bash "$S/88_prepare_pc_gapps.sh"
    rm -rf "$C/pc/gapps/work"; drop_caches
    done_mark gapps
  fi
}

# ---------------------------------------------------------------- 5. firmware for PC hardware (81 unpacks and picks it)
step_fw() {
  is_done fw && return 0
  say "8. Firmware for PC hardware (linux-firmware, SOF, wireless-regdb)"
  local k
  for k in linuxfw sof regdb; do fetch "$k"; place "$DL/$(field "$k" 2)" "$C/pc/fw/dl/$(field "$k" 2)"; done
  done_mark fw
}

# ---------------------------------------------------------------- the Linux part (87), or none
step_linux() {
  if [ "$LINUX" = none ]; then say "9. Linux part: not included (CX_LINUX=none)"; return 0; fi
  is_done build_linux && return 0
  say "9. Linux part ($LINUX_NAME, from its official mirrors)"
  # the pinned signing keys (and Arch's bootstrap tarball) that 87 starts from
  local k
  for k in $LINUX_INPUTS; do fetch "$k"; place "$DL/$(field "$k" 2)" "$C/pc/linux/dl/$(field "$k" 2)"; done
  # the tree is built again from its base every time (about 3 to 10 minutes): 87's settings expect a fresh tree
  run_logged build_linux env REBUILD=1 bash "$S/87_build_pc_linux.sh"
  drop_caches
  done_mark build_linux
}

# ---------------------------------------------------------------- 6. build (the kit's scripts)
build() {  # marker description command...
  local n=$1 d=$2; shift 2
  is_done "build_$n" && return 0
  say "$d"
  run_logged "build_$n" "$@"
  drop_caches
  done_mark "build_$n"
}

step_host
step_ota
step_tools
step_images
step_aosp
step_google
step_fw
# the build steps read the ColorOS and AOSP images through read-only mounts. A WSL restart drops them, and on a resumed
# run the step that mounted them first (72) may be finished already, so mount them on every run (mounted ones are kept)
bash <(tr -d '\r' < "$S/00_mount_images.sh") > "$LOGS/mount.log" 2>&1 || die "could not mount the images (see $LOGS/mount.log)"
step_linux
build libs   "10. Compatibility library (tables of ColorOS native methods and AIDL codes, then build; 52, 53, 71, 72)" env REGEN=1 bash "$S/72_build_colorosx86.sh"
# 70 reuses a boot animation it made before, so make it again every time (the kit or the firmware may have changed)
rm -f "$C"/x86build/bootanimation_720*.zip
build merge  "11. Merging ColorOS and AOSP (70)" bash "$S/70_build_coloros_x86.sh"
build images "12. PC images (81)" bash "$S/81_build_pc_images.sh"
build iso    "13. ISO (82)" bash "$S/82_build_pc_iso.sh"
mkdir -p "$(dirname "$ISO_OUT")"
if [ -f "$C/pc/ColorOS16_x86_64_installer.iso" ]; then
  say "  moving the ISO to $ISO_OUT"
  mv -f "$C/pc/ColorOS16_x86_64_installer.iso" "$ISO_OUT"
fi
[ -f "$ISO_OUT" ] || die "the ISO was not found"
say "ISO: $ISO_OUT ($(( $(stat -c %s "$ISO_OUT") / 1048576 )) MiB)"
du -sh --exclude=dl "$C" 2> /dev/null | awk '{ print "  work folder size (without dl/): " $1 }'

# ---------------------------------------------------------------- 7. clean up
if [ "${KEEP:-0}" != 1 ]; then
  say "Cleaning up (everything except the downloads in dl/ and the ISO; KEEP=1 keeps it all)"
  # unmount what is mounted under the work folder (images, the /dev that Debian's chroot used) first; delete nothing if one stays
  mounts() { findmnt -rn -o TARGET | { grep "^$C/" || true; } | sort -r; }
  mounts | while read -r m; do umount "$m" 2> /dev/null || umount -l "$m"; done
  [ -z "$(mounts)" ] || die "some mounts could not be removed, so nothing was deleted: $(mounts | tr '\n' ' ')"
  keep_out=$(cd "$(dirname "$ISO_OUT")" && pwd)
  for e in "$C"/* "$C"/.assemble; do
    [ -e "$e" ] || continue
    case $e in "$DL"|"$LOGS"|"$C/assemble.log") continue ;; esac
    case $keep_out/ in "$e"/*) continue ;; esac   # the folder of the ISO (default out/) stays
    rm -rf --one-file-system "$e"
  done
fi
say "Done"
