#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Device tree of the OnePlus 6 for the installer image, which has to start next to the dtbo of Android.

With a valid dtbo on the active slot the bootloader (abl) applies one of its overlays to the appended device tree. The
overlays belong to the device tree of Android and do not fit ours: abl gives up and stays in fastboot mode. abl skips
the dtbo only when the appended device tree matches the board exactly: qcom,msm-id with the foundry of the SoC,
qcom,board-id, qcom,pmic-id, oem,project-id and oem,hw-id. This writes them to the root node. With an empty dtbo abl
takes the appended device tree as it is, but only when it is the only one.

    dtb-abl-exact.py <in.dtb> <out.dtb>
"""
import struct
import sys

PROPS = {
    # SDM845 v2.1, every foundry (bits 16 to 19)
    "qcom,msm-id": tuple(v for foundry in range(16) for v in (foundry << 16 | 321, 0x20001)),
    "qcom,board-id": (8, 0),
    # PM8998, PMI8998; revision 0: every revision
    "qcom,pmic-id": (0x14, 0x15, 0, 0),
    # 17819 is the OnePlus 6 (the 6T has 18801)
    "oem,project-id": (17819,),
    # the hardware versions of project 17819 in the dtbo of OxygenOS 11
    "oem,hw-id": (11, 12, 13, 14, 15, 21, 22, 23, 24, 25, 55),
}


def main(src, dst):
    d = open(src, "rb").read()
    magic, total, o_struct, o_strings, o_rsv, version, last, cpu, n_strings, n_struct = struct.unpack_from(">10I", d)
    if magic != 0xD00DFEED or version < 17 or o_rsv >= min(o_struct, o_strings):
        sys.exit(f"{src}: no device tree of version 17")
    tree, strings = d[o_struct:o_struct + n_struct], d[o_strings:o_strings + n_strings]
    if tree[:8] != struct.pack(">II", 1, 0):
        sys.exit(f"{src}: no root node at the start")
    # the other properties of the root node stay
    at, keep = 8, b""
    while struct.unpack_from(">I", tree, at)[0] == 3:
        size, name = struct.unpack_from(">II", tree, at + 4)
        end = at + 12 + (size + 3) // 4 * 4
        if strings[name:strings.index(b"\0", name)].decode() not in PROPS:
            keep += tree[at:end]
        at = end
    new = b""
    for name, cells in PROPS.items():
        new += struct.pack(f">III{len(cells)}I", 3, 4 * len(cells), len(strings), *cells)
        strings += name.encode() + b"\0"
    tree = tree[:8] + new + keep + tree[at:]
    head = d[40:min(o_struct, o_strings)]
    out = head + tree + strings
    out += b"\0" * (-(40 + len(out)) % 8)
    out = struct.pack(">10I", magic, 40 + len(out), 40 + len(head), 40 + len(head) + len(tree), o_rsv, version, last,
                      cpu, len(strings), len(tree)) + out
    open(dst, "wb").write(out)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:3])
