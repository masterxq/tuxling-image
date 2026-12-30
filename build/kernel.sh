#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the kernel packages of a device from the kernel commit named in kernel/<device>/source.conf:
#
#   linux-image-<kernel release>     boot image (kernel, device tree, initramfs) and modules
#   linux-image-tuxling-<device>     meta package that depends on exactly this kernel
#
#   build/kernel.sh [<device>] [--out <folder>]
#
# Every device has its own configuration and its own packages; the kernel source is shared.
# Everything runs in the container build/Dockerfile (needs docker). A device with a script kernel/<device>/build.sh is
# built by that (enchilada), the others by build/kernel-inner.sh: configuration from kernel/<device>/config
# (base.config and the fragments of fragments.txt, later ones win), kernel, device trees and modules, the static
# tools of the initramfs (busybox, mke2fs, e2fsck) from their sources, the initramfs from rootfs/ (repository
# tuxling-base, a submodule), the boot images of kernel/<device>/images.conf, the checks and the packages.
# Result: <folder>/deb/*.deb with SHA256SUMS, <folder>/img/, <folder>/BUILDINFO (default folder out/kernel-<device>).
# The folder also keeps the kernel source and the objects (about 10 GB) and is used again by the next build.
# Environment: RELEASE (name of the build, e.g. K79; default DEV, the workflow kernel numbers its runs), PUBLISHED (1: the
# packages get the file tuxling-release in the module folder, only such a kernel becomes the fallback on a phone, see
# tuxling-kernel-select; the workflow sets it for the builds of main it publishes), KERNEL_REPO
# (another source of the same commit, e.g. a local clone), JOBS, CCACHE_DIR (compiler cache kept between builds,
# default <folder>/ccache).
set -euo pipefail
RP=$(cd "$(dirname "$0")/.." && pwd)
DEVICE=lisbon OUT=
while [ $# -gt 0 ]; do
	case "$1" in
		--out) OUT=$2; shift ;;
		-*) echo "unknown option: $1" >&2; exit 2 ;;
		*) DEVICE=$1 ;;
	esac
	shift
done
C=$RP/kernel/$DEVICE
[ -f "$C/source.conf" ] || { echo "ERROR: unknown device $DEVICE ($C/source.conf missing)" >&2; exit 1; }
[ -f "$RP/rootfs/build.sh" ] || { echo "ERROR: rootfs/ is empty (git submodule update --init)" >&2; exit 1; }
REPO_OVERRIDE=${KERNEL_REPO:-}
RELEASE=${RELEASE:-DEV}
. "$C/source.conf"
KERNEL_REPO=${REPO_OVERRIDE:-$KERNEL_REPO}
OUT=${OUT:-$RP/out/kernel-$DEVICE}
mkdir -p "$OUT/dl"
OUT=$(cd "$OUT" && pwd)
# one build at a time per folder: the next one waits and goes on with its objects
exec 9> "$OUT/.lock"
flock -n 9 || { echo "waiting for another build in $OUT"; flock 9; }
CCACHE=${CCACHE_DIR:-$OUT/ccache}
mkdir -p "$CCACHE"
log() { echo "=== $(date +%H:%M:%S) kernel: $*"; }

# kernel source: exactly the commit of source.conf, without history
S=$OUT/src
[ -d "$S/.git" ] || git init -q "$S"
if [ "$(git -C "$S" rev-parse -q --verify HEAD 2>/dev/null || true)" != "$KERNEL_COMMIT" ]; then
	log "fetch $KERNEL_COMMIT from $KERNEL_REPO"
	git -C "$S" fetch -q --depth 1 "$KERNEL_REPO" "$KERNEL_COMMIT"
	git -C "$S" checkout -q --force --detach FETCH_HEAD
fi
git -C "$S" clean -q -fdx
[ "$(git -C "$S" rev-parse HEAD)" = "$KERNEL_COMMIT" ] || { echo "ERROR: $S is not at $KERNEL_COMMIT" >&2; exit 1; }
SDE=$(git -C "$S" log -1 --format=%ct HEAD)

# sources of the static tools, checked against the sums of source.conf
fetch() {   # fetch <url> <sha256>
	local f=$OUT/dl/${1##*/}
	[ -f "$f" ] || { log "download ${1##*/}"; curl -fsSL --retry 3 -o "$f.new" "$1"; mv "$f.new" "$f"; }
	[ "$(sha256sum "$f" | cut -d' ' -f1)" = "$2" ] || { echo "ERROR: checksum of $f is not $2" >&2; exit 1; }
}
[ -z "${BUSYBOX_URL:-}" ] || fetch "$BUSYBOX_URL" "$BUSYBOX_SHA256"
[ -z "${E2FSPROGS_URL:-}" ] || fetch "$E2FSPROGS_URL" "$E2FSPROGS_SHA256"
INNER=build/kernel-inner.sh
[ ! -f "$C/build.sh" ] || INNER=kernel/$DEVICE/build.sh

IMAGE=tuxling-image-kernel
docker build -q -t "$IMAGE" - < "$RP/build/Dockerfile" > /dev/null
log "$DEVICE $RELEASE, commit ${KERNEL_COMMIT:0:12} -> $OUT"
# /tmp in memory: temporary files of the compiler
docker run --rm --tmpfs /tmp:exec -u "$(id -u):$(id -g)" \
	-e DEVICE="$DEVICE" -e RELEASE="$RELEASE" -e PUBLISHED="${PUBLISHED:-0}" -e DTB="$DTB" -e KERNEL_COMMIT="$KERNEL_COMMIT" \
	-e SOURCE_DATE_EPOCH="$SDE" -e JOBS="${JOBS:-$(nproc)}" \
	-e BUSYBOX="$(basename "${BUSYBOX_URL:-}")" -e E2FSPROGS="$(basename "${E2FSPROGS_URL:-}")" \
	-e IMAGE_COMMIT="$(git -C "$RP" describe --always --dirty 2>/dev/null || echo -)" \
	-e BASE_COMMIT="$(git -C "$RP/rootfs" rev-parse --short=8 HEAD 2>/dev/null || echo -)" \
	-v "$RP:/proj:ro" -v "$S:/src" -v "$OUT:/work" -v "$CCACHE:/ccache" \
	"$IMAGE" bash "/proj/$INNER"
