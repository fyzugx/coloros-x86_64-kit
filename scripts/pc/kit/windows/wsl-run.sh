#!/usr/bin/env bash
# Helper for build-iso.ps1. Runs as root inside the dedicated WSL distribution.
#   wsl-run.sh kit     unpack $CX_KIT_TAR (the kit, from the release zip) to /root/cxkit
#   wsl-run.sh build   build the ISO: bash /root/cxkit/assemble.sh "$CX_OTA" "$CX_OUT"
# build-iso.ps1 passes the Windows paths in CX_KIT_TAR, CX_OTA and CX_OUT through WSLENV (/p), already translated.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
case "${1:-}" in
kit)
  [ -f "${CX_KIT_TAR:-}" ] || { echo "kit.tar not found: ${CX_KIT_TAR:-}"; exit 1; }
  id=$(stat -c '%s %Y' "$CX_KIT_TAR")
  if [ -f /root/cxkit/assemble.sh ] && [ "$(cat /root/cxkit/.kit-tar 2> /dev/null)" = "$id" ]; then
    echo "kit already unpacked: $(head -n1 /root/cxkit/BUILDINFO.txt)"; exit 0
  fi
  rm -rf /root/cxkit.new; mkdir -p /root/cxkit.new
  tar -C /root/cxkit.new -xf "$CX_KIT_TAR"
  [ -f /root/cxkit.new/assemble.sh ] || { echo "kit.tar does not contain assemble.sh"; exit 1; }
  echo "$id" > /root/cxkit.new/.kit-tar
  rm -rf /root/cxkit; mv /root/cxkit.new /root/cxkit
  echo "kit unpacked: $(head -n1 /root/cxkit/BUILDINFO.txt)"
  ;;
build)
  [ -f "${CX_OTA:-}" ] || { echo "OTA zip not found: ${CX_OTA:-}"; exit 1; }
  [ -n "${CX_OUT:-}" ] || { echo "CX_OUT is not set"; exit 1; }
  exec bash /root/cxkit/assemble.sh "$CX_OTA" "$CX_OUT"
  ;;
*)
  sed -n '2,5p' "$0"; exit 1 ;;
esac
