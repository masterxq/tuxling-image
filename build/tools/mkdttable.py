#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Packs a DTB/DTBO file into an Android DT table image (magic 0xd7b7ab1e, AOSP dt_table.h).

Header and entry as the bootloader of the Moto G60s expects them:
  total_size, header_size 0x20, dt_entry_size 0x20, dt_entry_count 1, dt_entries_offset 0x20,
  page_size 0x800, version 0; entry: dt_size, dt_offset 0x40, id 0, rev 0, custom[4] = 0.
Usage: mkdttable.py <in.dtb> <out.img> [id] [rev]
"""
import struct, sys


def main(src, out, did=0, rev=0):
    d = open(src, "rb").read()
    assert d[:4] == b"\xd0\x0d\xfe\xed", "not an FDT file"
    hdr_size = entry_size = 0x20
    off = hdr_size + entry_size
    total = off + len(d)
    hdr = struct.pack(">8I", 0xd7b7ab1e, total, hdr_size, entry_size, 1, hdr_size, 0x800, 0)
    ent = struct.pack(">8I", len(d), off, did, rev, 0, 0, 0, 0)
    open(out, "wb").write(hdr + ent + d)
    print(f"{out}: dt_table total={total} dtb={len(d)} id={did:#x} rev={rev:#x}")


if __name__ == "__main__":
    a = sys.argv[1:]
    main(a[0], a[1], int(a[2], 0) if len(a) > 2 else 0, int(a[3], 0) if len(a) > 3 else 0)
