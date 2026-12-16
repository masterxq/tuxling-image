#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Minimal writer for Android boot images with header v2 (format as in AOSP bootimg.h).
Addresses and page size as the bootloader of the Moto G60s expects them."""
import struct, sys, hashlib

PAGE = 2048
KADDR, RADDR, TAGS, DADDR = 0x40080000, 0x47c80000, 0x4bc80000, 0x4bc80000
OSV = 0x1800016a  # 12.0.0, 2022-10

def pad(b):
    return b + b"\0" * ((-len(b)) % PAGE)

def main(kernel, ramdisk, dtb, cmdline, out):
    k, r, d = (open(p, "rb").read() for p in (kernel, ramdisk, dtb))
    c = cmdline.encode()
    assert len(c) < 512
    sha = hashlib.sha1()
    for blob in (k, r, b"", b"", d):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    hdr = struct.pack("<8s10I16s512s32s1024s", b"ANDROID!", len(k), KADDR, len(r), RADDR,
                      0, 0, TAGS, PAGE, 2, OSV, b"", c, sha.digest(), b"")
    hdr += struct.pack("<IQI", 0, 0, 1660)
    hdr += struct.pack("<IQ", len(d), DADDR)
    assert len(hdr) == 1660
    with open(out, "wb") as f:
        f.write(pad(hdr) + pad(k) + pad(r) + pad(d))
    print(f"{out}: kernel={len(k)} ramdisk={len(r)} dtb={len(d)} cmdline='{cmdline}'")

if __name__ == "__main__":
    main(*sys.argv[1:6])
