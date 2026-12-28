#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs in the container build/Dockerfile.image as root, called by build/image.sh.
#   /proj   this repository (read-only)      /work   the output folder      /cache  package archives of apt (optional)
# Environment: DEVICE, VERSION, SOURCE_DATE_EPOCH (time of the build), HUID/HGID (owner of the results),
#              IMAGE_COMMIT, BASE_COMMIT
#   build           the whole image
#   system <root>   called by mmdebstrap inside "build" while /proc, /sys and /dev of the new system are mounted:
#                   packages and everything that runs programs of the new system
set -euo pipefail
P=/proj
W=/work
CO=$P/rootfs/common
DE=$P/rootfs/devices/$DEVICE
. "$CO/suite.conf"
. "$P/image/$DEVICE/device.sh"
log() { echo "=== $(date +%H:%M:%S) image: $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
BUILT=$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ)

# The state a new system starts with (host name, fstab, start profile, radio state, skel): only where nothing is yet
new_state() {
	# the placeholder of mmdebstrap would keep the fstab of the device out
	! grep -qx "# UNCONFIGURED FSTAB FOR BASE SYSTEM" "$R/etc/fstab" 2>/dev/null || rm -f "$R/etc/fstab"
	(cd "$DE/anlegen" && find . -type f) | while read -r f; do
		[ -e "$R/$f" ] || install -D -o 0 -g 0 -m 644 "$DE/anlegen/$f" "$R/$f"
	done
}

system() {
	R=$1
	cr() { chroot "$R" "$@"; }
	# ---- packages: tuxling-common and tuxling-<device> depend on everything the system consists of (package lists
	# of tuxling-base, kernel). The registry is pinned above Debian and Mobian, so every package it carries comes
	# from there. For this run apt gets the source as a copy; afterwards the files of tuxling-common apply.
	U=$CO/files/usr/share/tuxling/etc/apt
	cp "$U/sources.list.d/tuxling.sources" "$R/etc/apt/sources.list.d/tuxling-build.sources"
	cp "$U/preferences.d/tuxling" "$R/etc/apt/preferences.d/tuxling-build"
	install -D -m 644 "$CO/files/usr/share/keyrings/tuxling-registry.asc" "$R/usr/share/keyrings/tuxling-registry.asc"
	cr apt-get update -qq > /dev/null || die "package sources not reachable (tuxling, Debian, Mobian)"
	ls "$R"/var/lib/apt/lists/codeberg.org_api_packages_tuxling_*_Packages > /dev/null 2>&1 \
		|| die "package source tuxling not reachable"
	log "packages (tuxling-common, tuxling-$DEVICE and what they depend on)"
	cr env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends tuxling-common "tuxling-$DEVICE" \
		> "$W/apt.log" 2>&1 || { tail -40 "$W/apt.log" >&2; die "packages not installable ($W/apt.log)"; }
	# every installed package the registry carries has to come from it
	: > "$W/packages-tuxling.txt"
	for b in $(cat "$R"/var/lib/apt/lists/codeberg.org_api_packages_tuxling_*_Packages | sed -n 's/^Package: //p' | sort -u); do
		v=$({ cr dpkg-query -W -f '${db:Status-Abbrev} ${Version} ${Architecture}' "$b" 2>/dev/null || true; } | awk '$1 == "ii" {print $2, $3}')
		[ -n "$v" ] || continue
		cr apt-cache policy "$b" | awk '/^ +\*\*\* / {getline; if ($0 ~ /codeberg\.org/) f = 1} END {exit !f}' \
			|| die "$b is installed, but not from the package source tuxling"
		echo "$b $v" >> "$W/packages-tuxling.txt"
	done
	grep -q "^tuxling-$DEVICE " "$W/packages-tuxling.txt" || die "tuxling-$DEVICE is not installed"
	rm -f "$R/etc/apt/sources.list.d/tuxling-build.sources" "$R/etc/apt/preferences.d/tuxling-build"
	# the copy of the dpkg path filter that the bootstrap needed gives way to the link of tuxling-common
	S=/etc/dpkg/dpkg.cfg.d/lisbon-schlank
	if [ ! -L "$R$S" ] && cmp -s "$R$S" "$R/usr/share/tuxling$S"; then rm -f "$R$S"; fi
	cr /usr/lib/tuxling/etc-links > /dev/null

	# ---- the state of a new system ----
	new_state
	[ "$(stat -c %u:%a "$R")" = 0:755 ] || die "the root directory of the root file system is not root:755"
	printf 'system=mobian\nstand=%s\nkernel=%s\ngebaut=%s\n' "$VERSION" "$(device_kernel)" "${BUILT%:*}Z" > "$R/etc/lisbon-rootfs"
	echo "LANG=en_US.UTF-8" > "$R/etc/default/locale"
	ln -sf /usr/share/zoneinfo/Etc/UTC "$R/etc/localtime"
	echo Etc/UTC > "$R/etc/timezone"

	# ---- users: root only with an SSH key (the installer enters the keys of the user), mobian for the session ----
	cr passwd -l root > /dev/null
	cr getent passwd mobian > /dev/null || cr useradd -M -u 1000 -s /bin/bash -c Mobian mobian
	[ -d "$R/home/mobian" ] || { mkdir -p "$R/home/mobian"; cp -a "$R/etc/skel/." "$R/home/mobian/"; chown -R 1000:1000 "$R/home/mobian"; chmod 700 "$R/home/mobian"; }
	for g in sudo video render input audio plugdev netdev bluetooth feedbackd; do
		cr getent group $g > /dev/null && cr usermod -aG $g mobian || true
	done
	mkdir -p "$R/root/.ssh"; chmod 700 "$R/root/.ssh"
	: > "$R/root/.ssh/authorized_keys"; chmod 600 "$R/root/.ssh/authorized_keys"
	# Password of the user: the default of the Mobian images, to be changed on the device. Without a password the
	# lock screen (PAM) cannot be unlocked.
	echo mobian:1234 | cr chpasswd
	device_system

	# File capabilities get lost when busybox tar unpacks the archive on the phone: list for the first start.
	# Without the entry PowerDevil lacks CAP_WAKE_ALARM and no appointment wakes the device.
	mkdir -p "$R/var/lib/tuxling"
	cr sh -c 'cd / && getcap -r usr' > "$R/var/lib/tuxling/caps.list"
	for pd in "$R"/usr/lib/*/libexec/org_kde_powerdevil; do
		[ -e "$pd" ] || continue
		grep -q "^${pd#"$R"/} " "$R/var/lib/tuxling/caps.list" || { cat "$R/var/lib/tuxling/caps.list" >&2; die "caps.list without ${pd#"$R"/}"; }
	done
	cr dpkg-query -W -f '${Package} ${Version} ${Architecture}\n' > "$W/packages.txt"
}

build() {
	R=$W/root
	rm -rf "$R" "$W"/tuxling-*.zip "$W"/rootfs.tar.gz* "$W"/*.img "$W"/packages*.txt "$W/BUILDINFO" "$W/SHA256SUMS" "$W/work"
	if [ -n "$SNAPSHOT" ]; then
		SOURCE="deb [check-valid-until=no] http://snapshot.debian.org/archive/debian/$SNAPSHOT $SUITE ${COMPONENTS//,/ }"
	else
		SOURCE="deb $MIRROR $SUITE ${COMPONENTS//,/ }"
	fi
	CACHE=()
	if [ -d /cache ]; then
		CACHE=(--skip=download/empty --skip=essential/unlink
			--setup-hook='mkdir -p "$1"/var/cache/apt/archives/'
			--setup-hook='sync-in /cache /var/cache/apt/archives/'
			--customize-hook='sync-out /var/cache/apt/archives /cache')
	fi
	log "bootstrap ($SUITE)"
	# Stage 1: Debian with the key package of the Mobian source and the dpkg path filter of tuxling-common (it has
	# to apply from the first package on). Stage 2 (hook): everything else from all three sources.
	mmdebstrap --architectures=arm64 --variant=apt --format=directory \
		--aptopt='APT::Install-Recommends "false"' --aptopt='Acquire::Retries "3"' \
		--setup-hook='mkdir -p "$1"/etc/dpkg/dpkg.cfg.d' \
		--setup-hook="upload $CO/files/usr/share/tuxling/etc/dpkg/dpkg.cfg.d/lisbon-schlank /etc/dpkg/dpkg.cfg.d/lisbon-schlank" \
		--include=mobian-archive-keyring,ca-certificates \
		--customize-hook='bash /proj/build/image-inner.sh system "$1"' \
		"${CACHE[@]}" \
		"$SUITE" "$R" "$SOURCE"
	[ ! -d /cache ] || chown -R "$HUID:$HGID" /cache

	# ---- after the bootstrap: nothing of the build environment stays, identities arise on the device ----
	new_state
	[ ! -f "$DE/anlegen/etc/hostname" ] || install -o 0 -g 0 -m 644 "$DE/anlegen/etc/hostname" "$R/etc/hostname"
	rm -f "$R"/etc/ssh/ssh_host_*_key "$R"/etc/ssh/ssh_host_*_key.pub
	: > "$R/etc/machine-id"
	rm -f "$R/var/lib/dbus/machine-id" "$R/var/lib/systemd/random-seed"
	rm -rf "$R"/var/cache/apt/archives/*.deb "$R"/var/lib/apt/lists/*_Packages "$R"/var/lib/apt/lists/*_Sources \
		"$R"/var/lib/apt/lists/*_InRelease "$R"/var/log/*.log "$R"/var/log/apt/* "$R"/tmp/* "$R"/run/*
	rm -f "$R/etc/resolv.conf"
	ln -s ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
	device_modules

	# ---- archive (gzip: busybox tar in the initramfs unpacks it) ----
	log "archive"
	tar -C "$R" --numeric-owner --sort=name -cf - . | pigz -6 > "$W/rootfs.tar.gz.new"
	mv "$W/rootfs.tar.gz.new" "$W/rootfs.tar.gz"
	SIZE=$(du -sm "$R" | cut -f1)

	# ---- boot image and installer image, then the package ----
	log "boot image, installer image"
	INSTALLER_VERSION="$VERSION $IMAGE_COMMIT kernel=$(device_kernel) built=$BUILT"
	device_images
	rm -rf "$R" "$W/work"
	Z=tuxling-$DEVICE-$VERSION.zip
	python3 -I "$P/build/tools/mkpackage.py" "$W/$Z" "$DEVICE" "$VERSION" "$W/installer.img" "$INSTALLER_VERSION" \
		"$W/boot.img" "$W/rootfs.tar.gz" > "$W/tuxling-package.json"
	{
		echo "device=$DEVICE version=$VERSION"
		echo "built=$BUILT"
		echo "suite=$SUITE snapshot=${SNAPSHOT:-}"
		echo "packages=$(wc -l < "$W/packages.txt") from_tuxling=$(wc -l < "$W/packages-tuxling.txt") size_mib=$SIZE"
		sed -n "s/^\(tuxling-common\|tuxling-$DEVICE\|linux-image-tuxling-$DEVICE\) \([^ ]*\) .*/package=\1 \2/p" "$W/packages-tuxling.txt"
		echo "installer_version=$INSTALLER_VERSION"
		echo "image_commit=$IMAGE_COMMIT base_commit=$BASE_COMMIT"
	} > "$W/BUILDINFO"
	(cd "$W" && sha256sum "$Z" rootfs.tar.gz boot.img installer.img > SHA256SUMS)
	chown "$HUID:$HGID" "$W"/* 2>/dev/null || true
	log "done: $W/$Z ($(du -m "$W/$Z" | cut -f1) MiB, root file system $SIZE MiB unpacked)"
}

case "${1:-}" in
	build) build ;;
	system) system "$2" ;;
	*) echo "unknown step ${1:-}" >&2; exit 2 ;;
esac
