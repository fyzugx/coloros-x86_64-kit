#!/usr/bin/env bash
# キットの入口: bash assemble.sh <OTA の zip> [ISO の置き場所]   (説明は scripts/90_assemble.sh の先頭)
exec bash "$(dirname "$(readlink -f "$0")")/scripts/90_assemble.sh" "$@"
