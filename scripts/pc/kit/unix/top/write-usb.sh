#!/usr/bin/env bash
# ColorOS x86_64 Kit (unofficial) - Linux and macOS: write an installer ISO built earlier to a USB stick.
# Run it in a terminal:   bash write-usb.sh [<ISO>]
exec bash "$(cd "$(dirname "$0")" && pwd)/unix/write-usb.sh" "$@"
