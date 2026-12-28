#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Android boot image with header v0 (format of AOSP bootimg.h), page size and load addresses of the OnePlus 6
(enchilada) as in the Mobian images: base 0, kernel 0x10008000, ramdisk 0x11000000, tags 0x10000100, page 4096.
The output equals that of AOSP mkbootimg with these arguments (id = SHA-1 over kernel, ramdisk, second and their
sizes).

    mkbootimg_v0.py <kernel> <ramdisk> <cmdline> <out>
"""
import hashlib
import struct
import sys

PAGE = 4096
KADDR, RADDR, SADDR, TAGS = 0x10008000, 0x11000000, 0x00000000, 0x10000100


def pad(b):
    return b + b"\0" * ((-len(b)) % PAGE)


def main(kernel, ramdisk, cmdline, out):
    k, r = (open(p, "rb").read() for p in (kernel, ramdisk))
    c = cmdline.encode()
    if len(c) >= 512 + 1024:
        sys.exit("cmdline too long")
    sha = hashlib.sha1()
    for blob in (k, r, b""):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    hdr = struct.pack("<8s10I16s512s32s1024s", b"ANDROID!", len(k), KADDR, len(r), RADDR, 0, SADDR, TAGS, PAGE, 0,
                      0, b"", c[:512], sha.digest(), c[512:])
    with open(out, "wb") as f:
        f.write(pad(hdr) + pad(k) + pad(r))
    print(f"{out}: kernel={len(k)} ramdisk={len(r)} cmdline='{cmdline}'")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:5])
