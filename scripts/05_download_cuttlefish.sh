#!/usr/bin/env bash
# Cuttlefish (Android 16 / android16-release / arm64) のイメージと x86_64 ホストツールを Android CI から取得する
# 配信元: ci.android.com -> storage.googleapis.com (Google 公式)
set -euo pipefail
BUILD="${BUILD:-14253210}"                       # android16-release (2025-10-13)
TARGET="${TARGET:-aosp_cf_arm64_only_phone-userdebug}"
PRODUCT="${TARGET%%-*}"
OUT="/root/coloros/cf/${BUILD}"
mkdir -p "$OUT"
cd "$OUT"

base="https://ci.android.com/builds/submitted/${BUILD}/${TARGET}/latest/raw"

fetch() {
  local name="$1"
  if [ -s "$name" ] && [ ! -f "$name.aria2" ]; then echo "skip $name"; return 0; fi
  # ci.android.com は署名付き storage URL へリダイレクトするので curl -L で取得
  curl -fL --retry 3 -C - -o "$name" "$base/$name"
  echo "got $name ($(du -h "$name" | cut -f1))"
}

case "${1:-all}" in
  probe)
    for n in "$@"; do :; done
    for n in "${PRODUCT}-img-${BUILD}.zip" cvd-host_package.tar.gz "${PRODUCT}-target_files-${BUILD}.zip" otatools.zip; do
      code=$(curl -sL -r 0-0 -o /dev/null -w "%{http_code}" "$base/$n")
      echo "$code $n"
    done
    ;;
  all)
    fetch "${PRODUCT}-img-${BUILD}.zip"
    fetch cvd-host_package.tar.gz
    fetch otatools.zip || true
    ;;
  *)
    fetch "$1"
    ;;
esac
