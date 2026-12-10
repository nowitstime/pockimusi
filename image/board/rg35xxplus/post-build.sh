#!/bin/sh
# $1 = target dir
set -e
TARGET=$1
EXT=$(cd "$(dirname "$0")/../.." && pwd)
# Mount points the init script needs on the read-only rootfs
mkdir -p "$TARGET/mnt/POCKIMUSI" "$TARGET/proc" "$TARGET/sys" "$TARGET/dev" "$TARGET/tmp" "$TARGET/run"
# The app built into the image, unpacked (a POCKIMUSI/Pockimusi.love wins at
# boot). Unpacked, conf.lua finds libs/linux-aarch64/libpockidsp.so on the very
# first boot, turns OpenAL off and miniaudio gets the sound device; from a
# .love the library only exists after the first run extracted it.
APP="$TARGET/usr/share/pockimusi"
rm -rf "$APP"
mkdir -p "$APP"
unzip -q "$EXT/../pockimusi/Pockimusi.love" -d "$APP"
for d in "$APP"/libs/*/; do
  [ "$(basename "$d")" = linux-aarch64 ] || rm -rf "$d"
done
