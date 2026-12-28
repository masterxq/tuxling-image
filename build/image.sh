#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the image of a device: the tuxling package for tuxling-installer, one zip file with the root file system,
# the boot image and the installer image.
#
#   build/image.sh [<device>] [--version <version>] [--out <folder>]
#
# Nothing is compiled from the system itself: the root file system is Debian with the Mobian packages plus the
# packages of the APT registry codeberg.org/tuxling in the state of this moment, among them tuxling-common,
# tuxling-<device> and the kernel. What is published there is what the image contains; rootfs/ (repository
# tuxling-base, a submodule) only gives the package sources, the state of a new system (devices/<device>/anlegen)
# and the sources of the installer image. The steps of a device are in image/<device>/device.sh.
#
# Everything runs in a container for linux/arm64 (build/Dockerfile.image; needs docker and, on a PC, qemu-user
# with binfmt_misc). Result in <folder> (default out/image-<device>):
#   tuxling-<device>-<version>.zip   the package (format: docs/interface.md of tuxling-installer)
#   rootfs.tar.gz, boot.img, installer.img   its parts
#   packages.txt, packages-tuxling.txt       all packages, and those from the registry
#   BUILDINFO, SHA256SUMS
# <version> defaults to the content of image/<device>/version.
# Environment: CACHE (folder for the package archives of apt, kept between builds; default none).
set -euo pipefail
RP=$(cd "$(dirname "$0")/.." && pwd)
DEVICE=lisbon OUT= VERSION=
while [ $# -gt 0 ]; do
	case "$1" in
		--out) OUT=$2; shift ;;
		--version) VERSION=$2; shift ;;
		-*) echo "unknown option: $1" >&2; exit 2 ;;
		*) DEVICE=$1 ;;
	esac
	shift
done
[ -f "$RP/image/$DEVICE/device.sh" ] || { echo "ERROR: unknown device $DEVICE (image/$DEVICE/device.sh missing)" >&2; exit 1; }
[ -d "$RP/rootfs/devices/$DEVICE" ] || { echo "ERROR: rootfs/ is empty (git submodule update --init)" >&2; exit 1; }
NOW=$(date -u +%s)
VERSION=${VERSION:-$(grep -vE '^[[:space:]]*(#|$)' "$RP/image/$DEVICE/version" | head -n 1)}
printf %s "$VERSION" | grep -qxE '[A-Za-z0-9][A-Za-z0-9.+~-]*' || { echo "ERROR: version $VERSION: only letters, digits and . + ~ -" >&2; exit 2; }
OUT=${OUT:-$RP/out/image-$DEVICE}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
CACHE_MOUNT=()
if [ -n "${CACHE:-}" ]; then mkdir -p "$CACHE"; CACHE_MOUNT=(-v "$(cd "$CACHE" && pwd):/cache"); fi

IMAGE=tuxling-image-rootfs
docker build -q --platform linux/arm64 -t "$IMAGE" - < "$RP/build/Dockerfile.image" > /dev/null
echo "=== $(date +%H:%M:%S) image: $DEVICE $VERSION -> $OUT"
# root in the container with CAP_SYS_ADMIN: mmdebstrap mounts /proc, /sys and /dev of the new system
docker run --rm --platform linux/arm64 \
	--cap-add SYS_ADMIN --security-opt apparmor=unconfined --security-opt seccomp=unconfined \
	-e DEVICE="$DEVICE" -e VERSION="$VERSION" -e SOURCE_DATE_EPOCH="$NOW" -e HUID="$(id -u)" -e HGID="$(id -g)" \
	-e IMAGE_COMMIT="$(git -C "$RP" describe --always --dirty 2>/dev/null || echo -)" \
	-e BASE_COMMIT="$(git -C "$RP/rootfs" rev-parse --short=8 HEAD 2>/dev/null || echo -)" \
	-v "$RP:/proj:ro" -v "$OUT:/work" "${CACHE_MOUNT[@]}" \
	"$IMAGE" bash /proj/build/image-inner.sh build
