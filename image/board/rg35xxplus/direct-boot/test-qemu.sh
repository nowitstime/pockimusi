#!/bin/sh
# test-qemu.sh <Image.lz4>: does the payload unpack this kernel and start it?
# Needs qemu-system-aarch64, dtc, an aarch64 compiler (CROSS).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
CROSS=${CROSS:-aarch64-linux-gnu-}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
M="-M virt,gic-version=2,virtualization=on -cpu cortex-a53 -smp 4 -m 1024 -nographic"
"${CROSS}gcc" -DLOAD_ADDR=0x4a000000 -DSTACK_TOP=0x49ff0000 -DKERNEL_ADDR=0x40200000 \
  -O2 -ffreestanding -fno-stack-protector -fno-pic -no-pie -mgeneral-regs-only \
  -mstrict-align -mcpu=cortex-a53 -fno-tree-loop-distribute-patterns -nostdlib -static \
  -Wl,--build-id=none -Wl,--defsym=LOAD=0x4a000000 -Wl,-T,"$HERE/direct.ld" \
  "$HERE/start.S" "$HERE/main.c" -o "$W/e"
"${CROSS}objcopy" -O binary -j .text "$W/e" "$W/b"
qemu-system-aarch64 $M -M dumpdtb="$W/v.dtb" > /dev/null 2>&1
dtc -q -I dtb -O dtb -p 2048 -o "$W/k.dtb" "$W/v.dtb"
fdtput -t s "$W/k.dtb" /chosen bootargs "earlycon=pl011,0x9000000 console=ttyAMA0 panic=-1"
python3 "$HERE/mkpayload.py" "$W/b" "$1" "$W/k.dtb" "$W/p"
timeout 40 qemu-system-aarch64 $M -no-reboot -device loader,file="$W/p",addr=0x4a000000,force-raw=on \
  -device loader,addr=0x4a000000,cpu-num=0 > "$W/log" 2>&1 || true
grep -a "CPU(s) started at EL2" "$W/log" && grep -a "Unable to mount root" "$W/log" | head -n 1 && echo "PASS"
