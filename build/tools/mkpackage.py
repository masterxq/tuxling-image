#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Writes the tuxling package for tuxling-installer and prints its manifest.

    mkpackage.py <zip> <device> <version> <installer image> <installer version line> <boot image> <rootfs archive>

One zip file with installer.img, boot.img and rootfs.tar.gz, each stored without compression (the installer reads
the parts in place), plus the manifest tuxling-package.json with size and sha256 of every part. Fixed time stamps.
"""
import hashlib
import json
import os
import sys
import zipfile

target, device, version, img, img_version, boot, root = sys.argv[1:8]


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


parts = {"installer_image": ("installer.img", img, img_version), "boot_image": ("boot.img", boot, version),
         "rootfs": ("rootfs.tar.gz", root, version)}
m = {"format": 1, "device": device, "version": version, "parts": {}}
for key, (name, path, v) in parts.items():
    m["parts"][key] = {"file": name, "bytes": os.path.getsize(path), "sha256": sha(path), "version": v}
manifest = json.dumps(m, indent=2) + "\n"
tmp = target + ".part"
with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_STORED, allowZip64=True) as z:
    z.writestr(zipfile.ZipInfo("tuxling-package.json", (2020, 1, 1, 0, 0, 0)), manifest)
    for key, (name, path, v) in parts.items():
        i = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
        i.file_size = os.path.getsize(path)
        with open(path, "rb") as src, z.open(i, "w", force_zip64=i.file_size >= (1 << 31)) as dst:
            for b in iter(lambda: src.read(1 << 20), b""):
                dst.write(b)
os.replace(tmp, target)
sys.stdout.write(manifest)
