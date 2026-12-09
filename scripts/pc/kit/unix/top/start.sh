#!/usr/bin/env bash
# ColorOS x86_64 Kit (unofficial) - Linux and macOS: choose your OTA zip, build the installer ISO, then (optionally)
# write it to a USB stick. Run it in a terminal:   bash start.sh
# Options: bash start.sh --help        (on a Mac you can also double-click Start.command)
exec bash "$(cd "$(dirname "$0")" && pwd)/unix/build-iso.sh" "$@"
