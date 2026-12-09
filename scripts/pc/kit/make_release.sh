#!/usr/bin/env bash
# Packs a kit made by make_kit.sh into the release zip:
#   <name>/Start.cmd            Windows, double-click: a window: choose the OTA zip -> ISO (in a dedicated WSL
#                               distribution) -> USB stick (Start.cmd /console: the same in a console window)
#   <name>/Write-USB.cmd        Windows: write an ISO built earlier to a USB stick
#   <name>/start.sh             Linux and macOS (bash start.sh): the same, in a dedicated Ubuntu folder / a Lima VM
#   <name>/Start.command        macOS, double-click: runs start.sh in Terminal
#   <name>/write-usb.sh         Linux and macOS: write an ISO built earlier to a USB stick
#   <name>/windows/             gui.ps1 (the window) + lang-ja.txt, build-iso.ps1, write-usb.ps1, wsl-run.sh, supported.txt
#                               (the last two are used by unix/ too)
#   <name>/unix/                build-iso.sh, linux-build.sh, write-usb.sh
#   <name>/kit.tar              the kit (prebuilt parts + scripts). By hand on Linux: tar -xf kit.tar && bash assemble.sh
#   <name>/README.txt
# Usage (in WSL): bash make_release.sh [kit (default /root/cxkit)] [output folder (default /root/cxrelease)]
set -euo pipefail
KIT=${1:-/root/cxkit}
OUT=${2:-/root/cxrelease}
HERE=$(cd "$(dirname "$0")" && pwd)
W=$HERE/windows
[ -f "$KIT/assemble.sh" ] && [ -f "$KIT/MANIFEST.sha256" ] || { echo "not a kit: $KIT (run make_kit.sh first)"; exit 1; }
STAMP=$(sed -n '1s/.* \([0-9]\{8\}-[0-9]\{4\}\)$/\1/p' "$KIT/BUILDINFO.txt")
[ -n "$STAMP" ] || STAMP=$(date +%Y%m%d-%H%M)
NAME=${RELEASE_NAME:-coloros-x86_64-kit}-$STAMP
T=$OUT/$NAME
U=$HERE/unix
rm -rf "$T" "$OUT/$NAME.zip"; mkdir -p "$T/windows" "$T/unix"

crlf() { sed 's/\r$//; s/$/\r/' "$1" > "$2"; }          # .cmd files for cmd.exe
lf() { sed 's/\r$//' "$1" > "$2"; }                      # files read by bash
ascii() { if LC_ALL=C grep -nP '[^\x00-\x7F]' "$1"; then echo "$1 has non-ASCII characters (above)"; exit 1; fi; }
for f in gui.ps1 build-iso.ps1 write-usb.ps1 Start.cmd Write-USB.cmd supported.txt; do ascii "$W/$f"; done
crlf "$W/Start.cmd" "$T/Start.cmd"
crlf "$W/Write-USB.cmd" "$T/Write-USB.cmd"
crlf "$W/gui.ps1" "$T/windows/gui.ps1"
crlf "$W/lang-ja.txt" "$T/windows/lang-ja.txt"     # UTF-8 (gui.ps1 reads it as UTF-8)
crlf "$W/build-iso.ps1" "$T/windows/build-iso.ps1"
crlf "$W/write-usb.ps1" "$T/windows/write-usb.ps1"
lf "$W/wsl-run.sh" "$T/windows/wsl-run.sh"
lf "$W/supported.txt" "$T/windows/supported.txt"
# Linux and macOS (the zip keeps the execute bits, so Start.command opens with a double-click on a Mac)
for f in build-iso.sh linux-build.sh write-usb.sh; do ascii "$U/$f"; lf "$U/$f" "$T/unix/$f"; done
for f in start.sh write-usb.sh Start.command; do ascii "$U/top/$f"; lf "$U/top/$f" "$T/$f"; done
chmod 0755 "$T"/unix/*.sh "$T/start.sh" "$T/write-usb.sh" "$T/Start.command" "$T/windows/wsl-run.sh"
# the kit as one tar (keeps the Linux permissions that a zip unpacked on Windows would lose)
tar -C "$KIT" --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$(stat -c %Y "$KIT/MANIFEST.sha256")" -cf "$T/kit.tar" .
crlf "$HERE/release_readme.txt" "$T/README.txt"
sed -i "s/@KIT@/$(head -n1 "$KIT/BUILDINFO.txt" | tr -d '\r')/" "$T/README.txt"
( cd "$T" && find . -type f ! -name SHA256SUMS -printf '%P\n' | LC_ALL=C sort | xargs -d '\n' sha256sum ) > "$T/SHA256SUMS"
python3 -I - "$OUT" "$NAME" <<'EOF'
import os, sys, zipfile
out, name = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(os.path.join(out, name + ".zip"), "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    for root, dirs, files in os.walk(os.path.join(out, name)):
        dirs.sort()
        for f in sorted(files):
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, out))
EOF
echo "OK: $OUT/$NAME.zip ($(( $(stat -c %s "$OUT/$NAME.zip") / 1048576 )) MiB)"
