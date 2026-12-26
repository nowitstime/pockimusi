#!/bin/sh
# mkdirect.sh <output>: everything before the first partition of the direct
# boot card (SPL, then a FIT with TF-A and the payload). From post-image.sh:
# uses HOST_DIR and BINARIES_DIR. CROSS overrides the compiler prefix.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$1
CROSS=${CROSS:-$HOST_DIR/bin/aarch64-linux-}
PATH=$HOST_DIR/bin:$PATH
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
LOAD=0x4a000000      # where TF-A starts BL33 (its PRELOADED_BL33_BASE)

"${CROSS}gcc" -DLOAD_ADDR=$LOAD -DSTACK_TOP=0x49ff0000 -DKERNEL_ADDR=0x40200000 \
  -O2 -Wall -Wextra -ffreestanding -fno-stack-protector -fno-pic -no-pie \
  -mgeneral-regs-only -mstrict-align -mcpu=cortex-a53 \
  -fno-tree-loop-distribute-patterns -nostdlib -static \
  -Wl,--build-id=none -Wl,--defsym=LOAD=$LOAD -Wl,-T,"$HERE/direct.ld" \
  "$HERE/start.S" "$HERE/main.c" -o "$W/direct.elf"
"${CROSS}objcopy" -O binary -j .text "$W/direct.elf" "$W/direct.bin"

# What U-Boot adds to the device tree: the command line and the memory
ARGS=$(sed -n 's/^setenv bootargs "\(root=[^"]*\)"$/\1/p' "$HERE/../boot.cmd" | head -n 1)
[ -n "$ARGS" ]
cp "$BINARIES_DIR/sun50i-h700-anbernic-rg35xx-plus.dtb" "$W/k.dtb"
# room for the additions
dtc -q -I dtb -O dtb -p 2048 -o "$W/kernel.dtb" "$W/k.dtb"
fdtput -t s "$W/kernel.dtb" /chosen bootargs "$ARGS pocki.kernel=direct"
fdtput -cp "$W/kernel.dtb" /memory@40000000
fdtput -t s "$W/kernel.dtb" /memory@40000000 device_type memory
fdtput -t x "$W/kernel.dtb" /memory@40000000 reg 0 40000000 0 40000000
python3 "$HERE/mkpayload.py" "$W/direct.bin" "$BINARIES_DIR/Image.lz4" "$W/kernel.dtb" "$W/payload.bin"

# SPL and the small device tree it hands on, out of the normal boot loader
SPL_SIZE=$(od -An -tu4 -j16 -N4 "$BINARIES_DIR/u-boot-sunxi-with-spl.bin" | tr -d ' ')
dd if="$BINARIES_DIR/u-boot-sunxi-with-spl.bin" of="$W/direct" bs="$SPL_SIZE" count=1 2>/dev/null
cp "$BINARIES_DIR/bl31.bin" "$W/bl31.bin"
cat > "$W/direct.its" <<EOF
/dts-v1/;
/ {
	description = "Pockimusi direct boot";
	#address-cells = <1>;
	images {
		payload {
			description = "Kernel loader, kernel and device tree";
			type = "standalone";
			os = "u-boot";
			arch = "arm64";
			compression = "none";
			load = <$LOAD>;
			data = /incbin/("payload.bin");
		};
		atf {
			description = "ARM Trusted Firmware";
			type = "firmware";
			os = "arm-trusted-firmware";
			arch = "arm64";
			compression = "none";
			load = <0x40000000>;
			entry = <0x40000000>;
			data = /incbin/("bl31.bin");
		};
		fdt-1 {
			description = "allwinner/sun50i-h700-anbernic-rg35xx-2024";
			type = "flat_dt";
			compression = "none";
			data = /incbin/("kernel.dtb");
		};
	};
	configurations {
		default = "config-1";
		config-1 {
			description = "allwinner/sun50i-h700-anbernic-rg35xx-2024";
			firmware = "atf";
			loadables = "payload";
			fdt = "fdt-1";
		};
	};
};
EOF
# Data outside the FIT's own tree and on whole sectors, so SPL reads each part
# straight to its place instead of copying it with the caches off
( cd "$W" && mkimage -E -B 200 -f direct.its direct.itb > /dev/null )
cat "$W/direct.itb" >> "$W/direct"
cp "$W/direct" "$OUT"
cp "$W/payload.bin" "$BINARIES_DIR/direct-payload.bin"
