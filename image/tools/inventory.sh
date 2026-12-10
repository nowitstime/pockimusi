#!/bin/sh
# Pockimusi appliance image, Step 1: take stock of the RG35XX Plus under muOS.
#
# Run it on the device over SSH, as root:
#   sh inventory.sh          # parts list + boot timing (about 30 s, no input needed)
#   sh inventory.sh keys     # then: record every button (follow the prompts)
#
# Everything goes into ./inventory-<date>/ next to the script, plus a .tar.gz of
# it. Copy the .tar.gz off the device (scp, or read the SD card on a PC).
# Read-only: it changes nothing on the device.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo now)
OUT="$HERE/inventory-$STAMP"
mkdir -p "$OUT"

have() { command -v "$1" >/dev/null 2>&1; }

# run <file> <command...>: append the command and its output to $OUT/<file>
run() {
  f="$OUT/$1"; shift
  { echo "### $*"; sh -c "$*" 2>&1; echo; } >> "$f"
}

# dump <file> <paths...>: append each readable file (name: value)
dump() {
  f="$OUT/$1"; shift
  for p in "$@"; do
    [ -f "$p" ] && [ -r "$p" ] || continue
    printf '%s: ' "$p" >> "$f"
    tr '\0' ' ' < "$p" 2>/dev/null | head -c 4000 >> "$f"
    echo >> "$f"
  done
}

keys_mode() {
  KO="$OUT/keys"
  mkdir -p "$KO"
  cat /proc/bus/input/devices > "$KO/devices.txt" 2>&1
  echo "Recording buttons. For each input device below, press EVERY button once,"
  echo "in this order, about 1 s apart, then wait for the next device:"
  echo "  D-pad up, down, left, right, A, B, X, Y, L1, R1, L2, R2,"
  echo "  SELECT, START, MENU, VOL+, VOL-, POWER (tap only, don't hold!)"
  echo "  and if it has sticks: move each stick around, then click it."
  echo
  for dev in /dev/input/event*; do
    n=$(basename "$dev")
    name=$(cat "/sys/class/input/$n/device/name" 2>/dev/null)
    echo ">>> $dev  ($name): 20 s, go!"
    if have evtest; then
      timeout 20 evtest "$dev" > "$KO/$n.evtest.txt" 2>&1
    else
      # raw struct input_event (24 bytes on aarch64), decoded later
      if od -An -v -tx1 -w24 /dev/null >/dev/null 2>&1; then
        timeout 20 od -An -v -tx1 -w24 "$dev" > "$KO/$n.raw.txt" 2>&1
      elif have hexdump; then
        timeout 20 hexdump -v -e '24/1 "%02x " "\n"' "$dev" > "$KO/$n.raw.txt" 2>&1
      else
        timeout 20 od -An -v -tx1 "$dev" > "$KO/$n.raw.txt" 2>&1
      fi
    fi
  done
  echo "Done."
}

info_mode() {
  echo "Collecting into $OUT ..."

  # ---- Boot timing ----------------------------------------------------
  run boot.txt "cat /proc/uptime"
  run boot.txt "cat /proc/cmdline"
  run boot.txt "dmesg | head -n 5"
  run boot.txt "dmesg | grep -iE 'Run /|Freeing unused kernel|init:|mmcblk|EXT4-fs|VFS: Mounted'"
  run boot.txt "dmesg | tail -n 5"
  run boot.txt "ps -o pid,etime,args 2>/dev/null || ps"
  run boot.txt "ls -la /etc/init.d /opt/muos 2>/dev/null | head -n 80"
  # The app logs a 'boot timeline' line that ends with how long after
  # power-on (kernel start) it became playable
  for log in /mnt/*/ports/pockimusi/log.txt /roms/ports/pockimusi/log.txt; do
    [ -f "$log" ] && run boot.txt "grep -E 'boot timeline|loaded in' '$log'"
  done

  # ---- System ---------------------------------------------------------
  run system.txt "uname -a"
  dump system.txt /proc/device-tree/model /proc/device-tree/compatible /etc/os-release /opt/muos/config/version.txt
  run system.txt "cat /proc/cpuinfo"
  run system.txt "cat /proc/meminfo | head -n 5"
  run system.txt "lsmod"
  run system.txt "cat /proc/partitions"
  run system.txt "blkid"
  run system.txt "mount"
  run system.txt "df -h"
  run system.txt "ldd --version | head -n 1"
  dmesg > "$OUT/dmesg.txt" 2>&1

  # The live device tree: panel timings, PMIC, codec, GPIO keys for the
  # mainline image
  if [ -r /sys/firmware/fdt ]; then
    cp /sys/firmware/fdt "$OUT/live.dtb"
    have dtc && dtc -I dtb -O dts -o "$OUT/live.dts" "$OUT/live.dtb" 2>/dev/null
  fi

  # ---- Display & GPU --------------------------------------------------
  run display.txt "ls -la /dev/fb* /dev/dri /dev/mali* 2>/dev/null"
  dump display.txt /sys/class/graphics/fb0/modes /sys/class/graphics/fb0/virtual_size /sys/class/graphics/fb0/bits_per_pixel
  run display.txt "ls /sys/class/drm 2>/dev/null"
  run display.txt "find / -xdev \( -name 'libmali*' -o -name 'libEGL*' -o -name 'libGLES*' -o -name 'libSDL2*' -o -name 'libgbm*' \) 2>/dev/null"
  for d in /opt/system/Tools/PortMaster /opt/tools/PortMaster /mnt/*/ports/PortMaster /roms/ports/PortMaster; do
    [ -d "$d/runtimes" ] || continue
    for b in $(find "$d/runtimes" -type f -name 'love*' 2>/dev/null); do
      [ -x "$b" ] && run display.txt "file '$b' 2>/dev/null; ldd '$b'"
    done
  done

  # ---- Input ----------------------------------------------------------
  run input.txt "cat /proc/bus/input/devices"
  for e in /sys/class/input/event*; do
    dump input.txt "$e/device/name" "$e/device/capabilities/key" "$e/device/capabilities/abs" "$e/device/capabilities/ev"
  done
  run input.txt "env | grep -i SDL"

  # ---- Audio ----------------------------------------------------------
  run audio.txt "cat /proc/asound/cards"
  run audio.txt "aplay -l"
  run audio.txt "amixer scontrols"
  run audio.txt "amixer contents"
  run audio.txt "cat /etc/asound.conf ~/.asoundrc 2>/dev/null"

  # ---- Power, backlight, CPU ------------------------------------------
  for d in /sys/class/power_supply/*; do dump power.txt "$d/uevent"; done
  for d in /sys/class/backlight/*; do
    dump power.txt "$d/brightness" "$d/max_brightness" "$d/actual_brightness"
  done
  c=/sys/devices/system/cpu/cpu0/cpufreq
  dump power.txt $c/scaling_governor $c/scaling_available_governors $c/scaling_available_frequencies $c/scaling_cur_freq $c/cpuinfo_min_freq $c/cpuinfo_max_freq
  for t in /sys/class/thermal/thermal_zone*; do dump power.txt "$t/type" "$t/temp"; done
  run power.txt "ls /sys/class/leds /sys/class/rtc 2>/dev/null"
  run power.txt "ls /sys/bus/i2c/devices 2>/dev/null; cat /sys/bus/i2c/devices/*/name 2>/dev/null"
  run power.txt "ls /sys/class/pwm /sys/class/gpio 2>/dev/null"

  # ---- Boot loader area (for the Track A fallback, ~16 MiB) ------------
  # boot0/SPL + U-Boot live before the first partition on Allwinner cards
  disk=$(awk '$4 ~ /^mmcblk[0-9]+$/ {print $4; exit}' /proc/partitions)
  if [ -n "$disk" ]; then
    dd if="/dev/$disk" of="$OUT/bootarea.bin" bs=1M count=16 2>/dev/null \
      && echo "saved first 16 MiB of /dev/$disk" >> "$OUT/system.txt"
  fi
}

case "${1:-info}" in
  keys) keys_mode ;;
  *)    info_mode ;;
esac

# BusyBox tar (muOS) has no -z, so pipe through gzip
( cd "$HERE" && tar cf - "inventory-$STAMP" | gzip > "inventory-$STAMP.tar.gz" ) \
  && echo "Wrote $HERE/inventory-$STAMP.tar.gz"
