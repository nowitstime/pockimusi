#!/usr/bin/env python3
"""mkpayload.py <program.bin> <Image.lz4> <device tree> <output>

Program, kernel and device tree in one file, with their offsets filled in at
the top (start.S). The device tree comes last: TF-A grows it in place."""
import struct
import sys


def main():
    program, kernel, dtb = (bytearray(open(p, "rb").read()) for p in sys.argv[1:4])
    if kernel[:4] != b"\x04\x22\x4d\x18":
        sys.exit("mkpayload: the kernel is not an LZ4 frame")
    program.extend(bytes(-len(program) % 4096))
    blob = program + kernel
    blob.extend(bytes(-len(blob) % 8))
    struct.pack_into("<QQQ", blob, 16, len(blob), len(program), len(kernel))
    with open(sys.argv[4], "wb") as out:
        out.write(blob + dtb)


main()
