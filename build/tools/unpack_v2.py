#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unpacks an Android boot image with header v0-v2 (format as in AOSP bootimg.h)."""
import struct, sys, os

def main(img, outdir):
    d = open(img, "rb").read()
    assert d[:8] == b"ANDROID!"
    (ks, ka, rs, ra, ss, sa, ta, page, hv, osv) = struct.unpack("<10I", d[8:48])
    name = d[48:64].split(b"\0")[0].decode()
    cmd = d[64:576].split(b"\0")[0].decode()
    extra = d[608:1632].split(b"\0")[0].decode()
    info = dict(header_version=hv, page_size=page, kernel_size=ks, kernel_addr=hex(ka),
                ramdisk_size=rs, ramdisk_addr=hex(ra), second_size=ss, second_addr=hex(sa),
                tags_addr=hex(ta), name=name, cmdline=cmd + extra,
                os_version_raw=hex(osv),
                os_version="%d.%d.%d" % ((osv >> 25) & 127, (osv >> 18) & 127, (osv >> 11) & 127),
                os_patch="%d-%02d" % (2000 + ((osv >> 4) & 127), osv & 15))
    rdo = dto = ds = 0
    if hv >= 1:
        rdo_size, rdo_off, hsize = struct.unpack("<IQI", d[1632:1648])
        info.update(recovery_dtbo_size=rdo_size, header_size=hsize)
        rdo = rdo_size
    if hv >= 2:
        ds, da = struct.unpack("<IQ", d[1648:1660])
        info.update(dtb_size=ds, dtb_addr=hex(da))
    pad = lambda n: (n + page - 1) // page * page
    off = page
    os.makedirs(outdir, exist_ok=True)
    for nm, sz in (("kernel", ks), ("ramdisk", rs), ("second", ss), ("recovery_dtbo", rdo), ("dtb", ds)):
        if sz:
            open(os.path.join(outdir, nm), "wb").write(d[off:off + sz])
        off += pad(sz)
    for k, v in info.items():
        print(f"{k}: {v}")
    print("end of the payload at", off, "of", len(d))

main(sys.argv[1], sys.argv[2])
