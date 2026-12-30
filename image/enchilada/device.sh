# SPDX-License-Identifier: GPL-3.0-or-later
# Image steps of the OnePlus 6 ("enchilada") for build/image-inner.sh; only functions. Variables from there:
# R (root file system), W (output folder), P (this repository), DE (rootfs/devices/enchilada), VERSION,
# INSTALLER_VERSION, SOURCE_DATE_EPOCH, die.
#   device_kernel    prints the kernel release of the root file system
#   device_system    checks after the packages, inside the bootstrap
#   device_modules   checks of the kernel modules
#   device_images    $W/boot.img and $W/installer.img
# The phone starts as with Mobian: kernel with the device tree appended and the initramfs of initramfs-tools in a
# boot image with header v0. The kernel package brings vmlinuz, device tree and modules, its installation makes the
# initramfs. On the phone tuxling-kernel-select writes the boot image after every kernel update; here there is no phone,
# so it does nothing and device_images packs the same parts.

DTB_PATH=qcom/sdm845-oneplus-enchilada.dtb
# boot_a and boot_b
BOOT_MAX=67108864
# mobile.*: the device for the hooks of qcom-phone-utils. qcom_wdt.early_enable starts the watchdog in the kernel, it
# waits watchdog.open_timeout seconds for systemd to take over. cpuidle_psci.states_on: idle states from the start on.
BOOT_CMDLINE="mobile.root=PARTLABEL=linux mobile.qcomsoc=qcom/sdm845 mobile.vendor=oneplus mobile.model=enchilada \
console=ttyMSM0,115200 init=/sbin/init ro loglevel=7 splash qcom_wdt.early_enable=1 watchdog.open_timeout=180 \
cpuidle_psci.states_on=1"
INSTALLER_CMDLINE="console=ttyMSM0,115200 loglevel=4 panic=10 qcom_wdt.early_enable=1 watchdog.open_timeout=120 \
tuxling.installer"

# Exactly one kernel, the one of this repository: the kernel installed last is started, a second one
# would sooner or later end up in the boot image.
device_kernel() {
	set -- "$R"/usr/lib/modules/*/
	[ $# = 1 ] && [ -d "$1" ] || die "expected exactly one kernel in /usr/lib/modules of the root file system: $*"
	basename "$1"
}

device_system() {
	[ -L "$R/etc/systemd/system/display-manager.service" ] || die "display-manager.service is not enabled (preset of plasma-login-manager)"
	[ ! -e "$R/etc/systemd/system/default.target" ] || die "default.target is set (postinst of tuxling-enchilada)"
	grep -q "^linux-image-tuxling-enchilada " "$W/packages-tuxling.txt" || die "the kernel does not come from the package source tuxling"
	[ -s "$R/boot/initrd.img-$(device_kernel)" ] || die "no initramfs for $(device_kernel) in /boot"
	grep -q "^PARTLABEL=linux[[:space:]]" "$R/etc/fstab" || die "fstab without PARTLABEL=linux"
}

device_modules() {
	D=$R/usr/lib/modules/$(device_kernel)
	[ -s "$D/modules.dep" ] || die "no modules.dep in ${D#"$R"}"
	echo "modules $(basename "$D"): $(find "$D" -name '*.ko*' | wc -l)"
}

# known_parameters <kernel> <command line>: every parameter of a driver has to exist in this kernel
known_parameters() {
	gzip -dcf "$1" 2>/dev/null | grep -a -o -E '(qcom_wdt|cpuidle_psci|watchdog)\.[a-z_]+' | sort -u > "$T/parameters" || true
	for w in $2; do
		case "$w" in
			qcom_wdt.*=*|cpuidle_psci.*=*|watchdog.*=*)
				grep -qxF "${w%%=*}" "$T/parameters" || die "kernel $KREL does not know ${w%%=*}" ;;
		esac
	done
}

# pack <kernel with device tree> <ramdisk> <command line> <out>
pack() {
	python3 -I "$P/build/tools/mkbootimg_v0.py" "$1" "$2" "$3" "$4"
	shift
	sz=$(stat -c %s "$3")
	[ "$sz" -le $BOOT_MAX ] || die "$(basename "$3"): $sz bytes, the boot partition has $BOOT_MAX"
	echo "$(basename "$3"): $sz bytes, kernel $KREL"
}

device_images() {
	KREL=$(device_kernel)
	T=$W/work
	rm -rf "$T"; mkdir -p "$T"
	DTB=$R/usr/lib/linux-image-$KREL/$DTB_PATH
	[ -s "$R/boot/vmlinuz-$KREL" ] && [ -s "$DTB" ] || die "vmlinuz or $DTB_PATH of $KREL missing"
	cat "$R/boot/vmlinuz-$KREL" "$DTB" > "$T/kernel"
	known_parameters "$R/boot/vmlinuz-$KREL" "$BOOT_CMDLINE $INSTALLER_CMDLINE"
	pack "$T/kernel" "$R/boot/initrd.img-$KREL" "$BOOT_CMDLINE" "$W/boot.img"
	installer_ramdisk
	# The installer image starts next to the dtbo of Android, which abl must not apply (boot.img does not: the installer
	# empties the dtbo of its slot), and with an empty one on a phone with tuxling. Only one device tree: without a dtbo
	# abl does not start a kernel with two.
	python3 -I "$P/build/tools/dtb-abl-exact.py" "$DTB" "$T/exact.dtb"
	cat "$R/boot/vmlinuz-$KREL" "$T/exact.dtb" > "$T/kernel-installer"
	pack "$T/kernel-installer" "$T/initramfs.cpio.gz" "$INSTALLER_CMDLINE" "$W/installer.img"
}

# add_module <path below the module folder>: dependencies first, into $T/order
add_module() {
	grep -qxF "$1" "$T/order" && return 0
	for d in $(sed -n "s|^$1: *||p" "$MD/modules.dep"); do add_module "$d"; done
	echo "$1" >> "$T/order"
}

# initramfs of the installer image: busybox, the fastboot service (shared with the Moto G60s) and the helpers of
# rootfs/devices/enchilada/installer, the USB gadget modules of this kernel
installer_ramdisk() {
	I=$DE/installer
	L=$P/rootfs/devices/lisbon
	MD=$R/usr/lib/modules/$KREL
	RD=$T/root
	TOOLS=${TOOLS:-$W/tools}
	mkdir -p "$RD/bin" "$RD/etc" "$RD/lib/modules"
	chmod 700 "$RD"
	[ -x "$TOOLS/busybox" ] || bash "$P/build/static-tools.sh" "$TOOLS"
	cp "$TOOLS/busybox" "$TOOLS/mke2fs" "$TOOLS/e2fsck" "$RD/bin/"
	cp "$I/init" "$RD/init"
	cp "$I/enchilada-installer-oem" "$I/enchilada-einspielen" "$L/installer/lisbon-schreiben" "$L/initramfs/lisbon-slot" "$RD/bin/"
	CC="gcc -static -O2 -s -Wall -Wextra -Werror"
	$CC -pthread -o "$RD/bin/lisbon-fastboot" "$L/initramfs/src/lisbon-fastboot.c"
	$CC -o "$RD/bin/enchilada-gpt" "$I/src/enchilada-gpt.c"
	gcc -static -nostdlib -ffreestanding -Os -s -Wl,--build-id=none -Wl,-z,max-page-size=4096 \
		-o "$RD/bin/reboot-bootloader" "$L/initramfs/src/reboot-to.c"
	: > "$T/order"
	for m in libcomposite usb_f_fs usb_f_acm; do
		p=$(sed -n "s|^\([^:]*/$m\.ko[^:]*\):.*|\1|p" "$MD/modules.dep")
		if [ -n "$p" ]; then add_module "$p"
		else grep -q "/$m\.ko$" "$MD/modules.builtin" || die "module $m missing in $KREL"
		fi
	done
	: > "$RD/lib/modules/reihenfolge"
	while read -r p; do
		n=$(basename "$p")
		case "$p" in
			*.zst) n=${n%.zst}; zstd -q -dc "$MD/$p" > "$RD/lib/modules/$n" ;;
			*.xz) n=${n%.xz}; xz -dc "$MD/$p" > "$RD/lib/modules/$n" ;;
			*.gz) n=${n%.gz}; gzip -dc "$MD/$p" > "$RD/lib/modules/$n" ;;
			*) cp "$MD/$p" "$RD/lib/modules/$n" ;;
		esac
		echo "$n" >> "$RD/lib/modules/reihenfolge"
	done < "$T/order"
	echo "$INSTALLER_VERSION" > "$RD/etc/lisbon-installer-version"
	chmod 755 "$RD/init" "$RD"/bin/*
	for s in init bin/enchilada-installer-oem bin/enchilada-einspielen bin/lisbon-schreiben bin/lisbon-slot; do
		sh -n "$RD/$s"
	done
	# every command of the scripts that busybox has to bring
	for c in $(printf '%s\n' insmod blockdev watchdog cryptpw usleep mdev setsid hostname dd od sha256sum tar gzip awk df stat reboot umount mount readlink); do
		"$RD/bin/busybox" --list | grep -qx "$c" || die "busybox without $c"
	done
	find "$RD" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
	(cd "$RD" && find . | sort | cpio -o -H newc -R 0:0 --reproducible 2>/dev/null | gzip -9 -n > "$T/initramfs.cpio.gz")
}
