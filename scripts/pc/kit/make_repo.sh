#!/usr/bin/env bash
# Exports the public source repository from a kit made by make_kit.sh (its paths are already rewritten and it is
# audited): the kit without prebuilt/ and the generated lists, plus the Windows entry (windows/, Start.cmd,
# Write-USB.cmd), the Linux and macOS entry (unix/, start.sh, write-usb.sh, Start.command) and the repository files in pc/kit/repo/ (README.md, README.ja.md, LICENSE, NOTICE.md, .gitattributes,
# .gitignore). A .git folder in the destination is kept.
# Usage (in WSL): bash make_repo.sh <destination> [kit (default /root/cxkit)]
set -euo pipefail
DEST=${1:?destination folder}
KIT=${2:-/root/cxkit}
HERE=$(cd "$(dirname "$0")" && pwd)
[ -f "$KIT/assemble.sh" ] || { echo "not a kit: $KIT"; exit 1; }
mkdir -p "$DEST"
rsync -rlt --delete --exclude=/.git --exclude=/prebuilt --exclude=/MANIFEST.sha256 --exclude=/BUILDINFO.txt --exclude=/.kit-tar \
  "$KIT/" "$DEST/"
mkdir -p "$DEST/windows"
for f in gui.ps1 lang-ja.txt build-iso.ps1 write-usb.ps1 wsl-run.sh supported.txt; do cp "$HERE/windows/$f" "$DEST/windows/$f"; done
cp "$HERE/windows/Start.cmd" "$HERE/windows/Write-USB.cmd" "$DEST/"
mkdir -p "$DEST/unix"
for f in build-iso.sh linux-build.sh write-usb.sh; do sed 's/\r$//' "$HERE/unix/$f" > "$DEST/unix/$f"; done
for f in start.sh write-usb.sh Start.command; do sed 's/\r$//' "$HERE/unix/top/$f" > "$DEST/$f"; done
chmod 0755 "$DEST"/unix/*.sh "$DEST/start.sh" "$DEST/write-usb.sh" "$DEST/Start.command" "$DEST/windows/wsl-run.sh" 2>/dev/null || true
for f in README.md README.ja.md LICENSE NOTICE.md; do cp "$HERE/repo/$f" "$DEST/$f"; done
cp "$HERE/repo/gitattributes" "$DEST/.gitattributes"
cp "$HERE/repo/gitignore" "$DEST/.gitignore"
# the same check as make_kit.sh: no owner's information (private words from ~/.cx-private-words, LAN addresses)
OWNER=$(echo "$HERE" | sed -n 's|^/mnt/[a-z]/Users/\([^/]*\)/.*|\1|p')   # the Windows user name, from where this script is
PRIVATE="192[.]168[.]${OWNER:+|$OWNER}"
if [ -f "$HOME/.cx-private-words" ]; then
  while read -r w; do [ -n "$w" ] && PRIVATE="$PRIVATE|$w"; done < <(grep -v '^#' "$HOME/.cx-private-words")
fi
if grep -rnIiE --exclude-dir=.git "$PRIVATE" "$DEST"; then echo "owner's information found (above)"; exit 1; fi
echo "OK: $DEST ($(find "$DEST" -path "$DEST/.git" -prune -o -type f -print | wc -l) files)"
