# SPDX-License-Identifier: GPL-3.0-or-later
# Build environment of build/kernel.sh: clang/LLVM for the kernel, the aarch64 cross toolchain for the static tools
# of the initramfs, device tree and packaging tools.
FROM debian:trixie
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential bc bison flex libssl-dev libelf-dev python3 python3-venv \
    clang lld llvm gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu libc6-dev-arm64-cross \
    cpio gzip lz4 xz-utils zstd kmod device-tree-compiler ca-certificates git perl rsync \
    qemu-system-arm file python3-libfdt python3-dev swig \
    && rm -rf /var/lib/apt/lists/*
# dtschema for "make dtbs_check" (in a venv of its own; pylibfdt from Debian)
RUN python3 -m venv --system-site-packages /opt/dtschema && /opt/dtschema/bin/pip install --no-cache-dir dtschema yamllint
ENV PATH=/opt/dtschema/bin:$PATH
# pahole (dwarves), and wireless-regdb for the regulatory.db built into the kernel (fragment debian.config).
# Debian selects its own version, signed with the Debian key, through an alternative; the kernel only knows the
# upstream key (net/wireless/certs): hence the upstream files below /opt/regdb.
RUN apt-get update && apt-get install -y --no-install-recommends dwarves wireless-regdb && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /opt/regdb && cp /usr/lib/firmware/regulatory.db-upstream /opt/regdb/regulatory.db \
    && cp /usr/lib/firmware/regulatory.db.p7s-upstream /opt/regdb/regulatory.db.p7s
# ccache in front of all compilers (/usr/lib/ccache first in PATH, the command lines of kbuild stay the same).
# Cache in /ccache: build/kernel.sh mounts a folder there.
RUN apt-get update && apt-get install -y --no-install-recommends ccache && rm -rf /var/lib/apt/lists/* \
    && mkdir -m 1777 /ccache
ENV PATH=/usr/lib/ccache:$PATH CCACHE_DIR=/ccache CCACHE_MAXSIZE=30G
