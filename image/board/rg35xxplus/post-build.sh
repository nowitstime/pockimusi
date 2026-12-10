#!/bin/sh
# $1 = target dir
set -e
TARGET=$1
EXT=$(cd "$(dirname "$0")/../.." && pwd)
# Mount points the init script needs on the read-only rootfs
mkdir -p "$TARGET/mnt/POCKIMUSI" "$TARGET/proc" "$TARGET/sys" "$TARGET/dev" "$TARGET/tmp" "$TARGET/run"
# The app built into the image (a newer POCKIMUSI/Pockimusi.love wins at boot)
mkdir -p "$TARGET/usr/share/pockimusi"
cp "$EXT/../pockimusi/Pockimusi.love" "$TARGET/usr/share/pockimusi/Pockimusi.love"
