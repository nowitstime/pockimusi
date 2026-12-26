# Direct boot (experiment)

The normal card runs SPL → TF-A → **U-Boot** → Linux. U-Boot proper starts its
drivers, sets the SD card up a second time, reads a script, the device tree and
the kernel from a FAT partition, and unpacks the kernel. Here a 1.4 KB program
takes its place: SPL reads it together with the LZ4 kernel and the device tree
in one go from the raw sectors after itself, TF-A starts it, and it only
unpacks the kernel and jumps to it.

`post-image.sh` builds it as a second card image,
`pockimusi-rg35xxplus-direct.img`; the normal image doesn't change. SPL and
TF-A are the same binaries in both.

- `start.S`, `main.c`, `direct.ld`: the program. It has U-Boot's header, so
  TF-A finds and patches the device tree as it does with U-Boot.
- `mkpayload.py`: program + kernel + device tree in one file.
- `mkdirect.sh`: builds it, fills in what U-Boot would (the kernel command line
  and the 1 GB of memory) and wraps it for SPL.
- `test-qemu.sh`: starts a kernel through it in QEMU at EL2, as TF-A would.
  QEMU has no H700 and doesn't model caches, so this checks the unpacking and
  the hand-over, not SPL, TF-A or cache handling.

If it doesn't start on the handheld the screen stays black: hold power for 10 s
and flash the normal image.
