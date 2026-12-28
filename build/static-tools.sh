#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Static busybox, mke2fs and e2fsck for arm64 from their sources, for an initramfs that does not take them from a
# boot image. The busybox of Debian does not fit: its shell runs built-in applets before the programs in PATH, so
# its own mke2fs (ext2 only) hides the one of e2fsprogs, and cryptpw is missing.
#
#   build/static-tools.sh <out folder>
#
# Sources and checksums: kernel/lisbon/source.conf (BUSYBOX_*, E2FSPROGS_*), downloaded to <out folder>/dl.
# Environment: CROSS (prefix of a cross compiler, default none), JOBS.
set -euo pipefail
RP=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:?out folder}
CROSS=${CROSS:-}
JOBS=${JOBS:-$(nproc)}
. "$RP/kernel/lisbon/source.conf"
mkdir -p "$OUT/dl"
OUT=$(cd "$OUT" && pwd)

source_of() {   # source_of <url> <sha256> <folder>: checked download, unpacked
	f=$OUT/dl/$(basename "$1")
	echo "$2  $f" | sha256sum -c --status 2>/dev/null || curl -fsSL --retry 3 -o "$f" "$1"
	echo "$2  $f" | sha256sum -c --quiet
	rm -rf "$3"; mkdir -p "$3"
	tar -C "$3" --strip-components=1 -xf "$f"
}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

(
	source_of "$BUSYBOX_URL" "$BUSYBOX_SHA256" "$T/busybox"
	cd "$T/busybox"
	make ARCH=arm64 CROSS_COMPILE="$CROSS" defconfig > /dev/null
	# without the applets that need libraries or headers a plain toolchain does not have
	sed -i -E 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/; s/^CONFIG_(TC|FEATURE_TC_INGRESS|FEATURE_INETD_RPC|FEATURE_MOUNT_NFS|PAM|SELINUX|SELINUXENABLED)=y/# CONFIG_\1 is not set/' .config
	{ yes '' || true; } | make ARCH=arm64 CROSS_COMPILE="$CROSS" oldconfig > /dev/null
	! grep -E '^CONFIG_FEATURE_(SH_STANDALONE|PREFER_APPLETS)=y' .config
	make ARCH=arm64 CROSS_COMPILE="$CROSS" KCONFIG_NOTIMESTAMP=1 -j"$JOBS" busybox > build.log 2>&1 || { tail -30 build.log >&2; exit 1; }
	"${CROSS}strip" -o "$OUT/busybox" busybox
) &
B=$!
(
	source_of "$E2FSPROGS_URL" "$E2FSPROGS_SHA256" "$T/e2fsprogs"
	cd "$T/e2fsprogs"
	# libuuid and libblkid from the source package itself
	./configure ${CROSS:+--host="${CROSS%-}"} --prefix=/usr --disable-nls --disable-fuse2fs --disable-uuidd \
		--disable-defrag --disable-debugfs --disable-imager --disable-resizer --disable-e2initrd-helper \
		--disable-tls --disable-backtrace --enable-libuuid --enable-libblkid --without-libarchive --without-pthread \
		LDFLAGS=-static CFLAGS="-O2" > /dev/null
	make -j"$JOBS" libs > /dev/null
	make -j"$JOBS" -C misc mke2fs > /dev/null
	make -j"$JOBS" -C e2fsck e2fsck > /dev/null
	"${CROSS}strip" -o "$OUT/mke2fs" misc/mke2fs
	"${CROSS}strip" -o "$OUT/e2fsck" e2fsck/e2fsck
)
wait $B
for b in busybox mke2fs e2fsck; do
	file "$OUT/$b" | grep -q "statically linked" || { echo "ERROR: $b is not statically linked" >&2; exit 1; }
done
