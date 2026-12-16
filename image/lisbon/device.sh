# SPDX-License-Identifier: GPL-3.0-or-later
# Image steps of the Motorola Moto G60s ("lisbon") for build/image-inner.sh; only functions. Variables from there:
# R (root file system), W (output folder), P (this repository), DE (rootfs/devices/lisbon), VERSION,
# INSTALLER_VERSION, SOURCE_DATE_EPOCH, die.
#   device_kernel    prints the kernel release of the root file system
#   device_system    checks after the packages, inside the bootstrap
#   device_modules   checks of the kernel modules
#   device_images    $W/boot.img and $W/installer.img
# The phone starts with the kernel package of this repository (build/kernel.sh): it carries the boot image, and
# from that image the installer image takes kernel, device tree and the static tools.

device_kernel() {
	set -- "$R"/usr/lib/modules/*/
	[ $# = 1 ] && [ -d "$1" ] || die "expected exactly one kernel in /usr/lib/modules of the root file system"
	basename "$1"
}

# plasma-login-manager creates the alias display-manager.service when it is enabled; here the theme oberflaeche
# pulls the unit in and the generator (lisbon-profil) sets default.target. The postinst of tuxling-lisbon removes
# both at the first installation; this is only the check.
device_system() {
	[ ! -e "$R/etc/systemd/system/display-manager.service" ] && [ ! -e "$R/etc/systemd/system/default.target" ] \
		|| die "display-manager.service or default.target is enabled (postinst of tuxling-lisbon)"
}

device_modules() {
	D=$R/usr/lib/modules/$(device_kernel)
	[ -s "$D/modules.dep" ] || die "no modules.dep in ${D#"$R"}"
	# every module of a group has to be named by a theme, otherwise it could not be switched off
	for ko in "$D"/lisbon/*/*.ko; do
		mn=$(basename "$ko" .ko | tr - _)
		grep -q -E "^(MODULE|LADEN)=.*[\" ]$mn[\" ]" "$R"/usr/lib/lisbon/themen/*.thema \
			|| die "module $mn (${ko#"$D"/}) is in no theme"
	done
	echo "modules $(basename "$D"): $(find "$D" -name '*.ko' | wc -l) ($(find "$D/lisbon" -name '*.ko' | wc -l) in theme groups)"
}

device_images() {
	KREL=$(device_kernel)
	B=$R/boot/tuxling/boot-$KREL.img
	[ -f "$B" ] || die "the kernel package carries no boot image (${B#"$R"})"
	cp "$B" "$W/boot.img"

	# ---- installer image: kernel and DT table unchanged from the boot image, an initramfs of its own with the
	# fastboot service (rootfs/devices/lisbon/installer) and the programs it shares with the initramfs of the system
	I=$DE/installer
	S=$DE/initramfs
	T=$W/work
	rm -rf "$T"; mkdir -p "$T/main"
	python3 -I "$P/build/tools/unpack_v2.py" "$B" "$T/boot" > "$T/boot.txt"
	(cd "$T/main" && gzip -dc "$T/boot/ramdisk" | cpio -i -d --quiet bin/busybox bin/mke2fs bin/e2fsck lib/lisbon-dm/dm-mod.ko)
	RD=$T/root
	mkdir -p "$RD/bin" "$RD/etc" "$RD/lib/lisbon-dm"
	chmod 700 "$RD"
	# busybox, mke2fs, e2fsck (static, built with the kernel package) and dm-mod of exactly this kernel
	cp "$T/main/bin/busybox" "$T/main/bin/mke2fs" "$T/main/bin/e2fsck" "$RD/bin/"
	cp "$T/main/lib/lisbon-dm/dm-mod.ko" "$RD/lib/lisbon-dm/"
	for b in busybox mke2fs e2fsck; do
		file "$RD/bin/$b" | grep -q "statically linked" || die "$b of the boot image is not statically linked"
	done
	cp "$I/init" "$RD/init"
	cp "$I/lisbon-installer-oem" "$I/lisbon-schreiben" "$I/lisbon-stock-schreiben" "$S/lisbon-super" "$S/lisbon-slot" "$RD/bin/"
	CC="gcc -static -O2 -s -Wall -Wextra -Werror"
	$CC -pthread -o "$RD/bin/lisbon-fastboot" "$S/src/lisbon-fastboot.c"
	for t in lisbon-gpt lisbon-lpdm lisbon-stock; do $CC -o "$RD/bin/$t" "$S/src/$t.c"; done
	NOLIBC="-static -nostdlib -ffreestanding -Os -s -Wl,--build-id=none -Wl,-z,max-page-size=4096"
	gcc $NOLIBC -fno-builtin -Wall -Wextra -o "$RD/bin/lisbon-pmic" "$S/src/lisbon-pmic.c"
	gcc $NOLIBC -o "$RD/bin/reboot-bootloader" "$S/src/reboot-to.c"
	echo "$INSTALLER_VERSION" > "$RD/etc/lisbon-installer-version"
	chmod 755 "$RD/init" "$RD"/bin/*
	for s in init bin/lisbon-installer-oem bin/lisbon-schreiben bin/lisbon-stock-schreiben bin/lisbon-super bin/lisbon-slot; do
		sh -n "$RD/$s"
	done
	find "$RD" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
	(cd "$RD" && find . | sort | cpio -o -H newc -R 0:0 --reproducible 2>/dev/null | gzip -9 -n > "$T/initramfs.cpio.gz")
	CMD="bootopt=64S3,32N2,64N2 buildvariant=user loglevel=3 panic=0 lisbon.installer cpufreq.default_governor=schedutil mediatek_cpufreq.cap0=2000000 mediatek_cpufreq.cap6=2050000"
	python3 -I "$P/build/tools/mkbootimg_v2.py" "$T/boot/kernel" "$T/initramfs.cpio.gz" "$T/boot/dtb" "$CMD" "$W/installer.img"
	python3 -I "$P/build/tools/unpack_v2.py" "$W/installer.img" "$T/new" > "$T/new.txt"
	for k in header_version page_size kernel_addr ramdisk_addr tags_addr dtb_addr header_size os_version_raw; do
		[ "$(grep "^$k:" "$T/boot.txt")" = "$(grep "^$k:" "$T/new.txt")" ] || die "installer image: $k differs from the boot image"
	done
	cmp -s "$T/boot/kernel" "$T/new/kernel" && cmp -s "$T/boot/dtb" "$T/new/dtb" || die "installer image: kernel or DT table changed"
	sz=$(stat -c %s "$W/installer.img")
	[ "$sz" -lt 33554432 ] || die "installer image: $sz bytes >= 32 MiB"
	echo "installer.img: $sz bytes, kernel $KREL"
}
