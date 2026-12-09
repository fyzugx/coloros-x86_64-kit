#!/bin/bash
# ColorOS x86_64 Kit (unofficial) - macOS: double-click this file to build the installer ISO (it runs in Terminal).
# If macOS does not open it, open Terminal, type "bash " (with a space), drag start.sh into the window and press Enter.
cd "$(dirname "$0")" || exit 1
bash unix/build-iso.sh "$@"
echo
echo 'You can close this window now.'
