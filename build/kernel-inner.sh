#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Inner part of build/kernel.sh, runs in the container build/Dockerfile as the calling user.
#   /proj  this repository (read only)   /src  kernel source at the commit to build   /work  result folder
#   /ccache  compiler cache
# Environment: DEVICE, RELEASE, PUBLISHED, DTB, KERNEL_COMMIT, SOURCE_DATE_EPOCH, JOBS, BUSYBOX, E2FSPROGS (file
# names in /work/dl), IMAGE_COMMIT, BASE_COMMIT.
# Steps: configure, kernel (Image.gz, device trees, modules), modules into their groups, static tools, initramfs and
# boot images, checks, packages.
set -euo pipefail
P=/proj
C=$P/kernel/$DEVICE
R=$P/rootfs
W=/work
KB=$W/kbuild
MAINT="masterxq <masterxq@users.noreply.github.com>"
CROSS=aarch64-linux-gnu-
log() { echo "=== $(date +%H:%M:%S) kernel: $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
LV=-$DEVICE-$(echo "$RELEASE" | tr 'A-Z' 'a-z')
TS=$(LC_ALL=C TZ=UTC date -d "@$SOURCE_DATE_EPOCH")
mkdir -p "$KB" "$W/config"

# ---------------- configuration: base.config + fragments (later ones win) + release name ----------------
log configure
{
	printf 'CONFIG_LOCALVERSION="%s"\n' "$LV"
	for f in $(grep -vE '^[[:space:]]*(#|$)' "$C/config/fragments.txt"); do cat "$C/config/$f.config"; done
} | awk '
	function sym(l, s) {
		if (l ~ /^# CONFIG_[A-Za-z0-9_]+ is not set/) { s = substr(l, 3); sub(/ .*/, "", s); return s }
		if (l ~ /^CONFIG_[A-Za-z0-9_]+=/) { s = l; sub(/=.*/, "", s); return s }
		return ""
	}
	{ line[NR] = $0; s = sym($0); if (s != "") last[s] = NR }
	END { for (i = 1; i <= NR; i++) { s = sym(line[i]); if (s == "" || last[s] == i) print line[i] } }
' > "$W/config/fragment.config"
cp "$C/config/base.config" "$W/config/base.config"

# uname -v as in an ordinary build, but reproducible: .version is set before every make and "date" without
# arguments prints the commit time. KBUILD_BUILD_TIMESTAMP is not used, it would also end up in init/version.o.
export KBUILD_BUILD_USER=tuxling KBUILD_BUILD_HOST=tuxling-image
mkdir -p "$W/bin"
printf '#!/bin/sh\n[ $# -eq 0 ] && { echo "%s"; exit 0; }\nexec /bin/date "$@"\n' "$TS" > "$W/bin/date"
chmod 755 "$W/bin/date"
export PATH=$W/bin:$PATH
mk() {
	echo 0 > "$KB/.version"
	make -C /src O="$KB" ARCH=arm64 LLVM=1 -j"$JOBS" "$@"
}
if [ ! -f "$KB/.config" ] || ! cmp -s "$W/config/fragment.config" "$KB/.tuxling-fragment" \
	|| ! cmp -s "$W/config/base.config" "$KB/.tuxling-base"; then
	cp "$W/config/base.config" "$KB/.config"
	mk olddefconfig > /dev/null
	(cd "$KB" && /src/scripts/kconfig/merge_config.sh -m -O "$KB" "$KB/.config" "$W/config/fragment.config" > /dev/null)
	mk olddefconfig > /dev/null
	# modules: everything the base has as =m is built in, only what a fragment names with =m stays a module
	sed -i -E 's/^(CONFIG_[A-Z0-9_]+)=m$/\1=y/' "$KB/.config"
	grep -E '^CONFIG_[A-Z0-9_]+=m$' "$W/config/fragment.config" | while read -r l; do
		sym=${l%%=*}; sed -i -E "s/^$sym=y$/$sym=m/" "$KB/.config"
	done
	mk olddefconfig > /dev/null
	cp "$W/config/fragment.config" "$KB/.tuxling-fragment"
	cp "$W/config/base.config" "$KB/.tuxling-base"
fi
# values the fragments ask for and the configuration does not have (merge_config only warns)
grep -E '^(# )?CONFIG_[A-Z0-9_]+(=| is not set)' "$W/config/fragment.config" | while read -r l; do
	case "$l" in
		"# "*) sym=${l#\# }; sym=${sym%% *}; ! grep -q "^$sym=" "$KB/.config" || echo "DEVIATION: $sym is set" ;;
		*) grep -qxF "$l" "$KB/.config" || echo "DEVIATION: $l -> $(grep "^${l%%=*}=" "$KB/.config" || echo not set)" ;;
	esac
done > "$W/config/deviations.txt"
cat "$W/config/deviations.txt"
cp "$KB/.config" "$W/config/kernel.config"

# ---------------- kernel ----------------
log "kernel (make -j$JOBS)"
rm -f "$KB"/arch/arm64/boot/dts/mediatek/mt6785-motorola-*.dtb
mk Image.gz dtbs
mk modules
rm -rf "$KB/modinst"
mk INSTALL_MOD_PATH="$KB/modinst" INSTALL_MOD_STRIP=1 modules_install > "$KB/modules_install.log" 2>&1
KREL=$(cat "$KB/include/config/kernel.release")
case $KREL in *"$LV"+) ;; *) die "kernel release $KREL is not <version>$LV+" ;; esac
VER=${KREL%%-"$DEVICE"-*}+$(echo "$RELEASE" | tr 'A-Z' 'a-z')
KIMG=$KB/arch/arm64/boot/Image.gz
DTBF=$KB/arch/arm64/boot/dts/mediatek/mt6785-motorola-$DTB.dtb
[ -f "$DTBF" ] || die "device tree mt6785-motorola-$DTB.dtb was not built"

# ---------------- modules into their groups ----------------
log "modules $KREL"
. "$C/groups.sh"
MI=$KB/modinst/lib/modules/$KREL
D=$W/modules/$KREL
rm -rf "$W/modules"; mkdir -p "$D"
(cd "$MI" && find kernel -name '*.ko' | sort) | while read -r m; do
	g=$(group "$m")
	if [ -n "$g" ]; then install -D -m 644 "$MI/$m" "$D/lisbon/$g/${m##*/}"; else install -D -m 644 "$MI/$m" "$D/$m"; fi
done
bad=0
# a module of a theme fragment (=m outside module.config) has to be in a group, otherwise it lands below kernel/
# and no theme can switch it off. Symbol -> module through "obj-$(CONFIG_X) += name.o".
grep -rhE '^obj-\$\(CONFIG_[A-Z0-9_]+\)[[:space:]]*[+:]?=' --include=Makefile --include=Kbuild /src > "$W/obj-lines"
sed -n 's/^\(CONFIG_[A-Z0-9_]*\)=m$/\1/p' "$W/config/fragment.config" \
	| grep -vxF -f <(sed -n 's/^\(CONFIG_[A-Z0-9_]*\)=m$/\1/p' "$C/config/module.config"; echo CONFIG_-) \
	| while read -r s; do grep -F "obj-\$($s)" "$W/obj-lines" || true; done \
	| sed 's/^[^=]*=//' | tr ' \t' '\n\n' | sed -n 's/\.o$//p' | sort -u > "$W/fragment-modules"
while read -r n; do
	f=$(cd "$D" && find kernel -name "$n.ko" 2>/dev/null | head -1)
	[ -z "$f" ] || { echo "ERROR: $f comes from a theme fragment and needs a group (kernel/$DEVICE/groups.sh)" >&2; bad=1; }
done < "$W/fragment-modules"
rm -f "$W/obj-lines" "$W/fragment-modules"
[ -d "$D/kernel" ] || die "no regular modules (dm-mod for the initramfs is one)"
(cd "$D" && find kernel -name '*.ko' | sort) > "$W/regular"
grep -xF -f "$W/regular" "$MI/modules.order" > "$D/modules.order" || true
rm -f "$W/regular"
cp "$MI/modules.builtin" "$MI/modules.builtin.modinfo" "$D/"
# depmod over the layout of the phone: every symbol resolves, and no dependency crosses between kernel/ and a group
T=$W/depmod; rm -rf "$T"; mkdir -p "$T/lib/modules"
cp -a "$D" "$T/lib/modules/$KREL"
depmod -b "$T" -e -F "$KB/System.map" "$KREL" > "$T/log" 2>&1 || { cat "$T/log" >&2; die depmod; }
! grep -E 'WARNING|ERROR|FATAL' "$T/log" >&2 || bad=1
awk '{ for (i = 2; i <= NF; i++) if (substr($1, 1, 7) != substr($i, 1, 7)) print $1 " -> " $i }' \
	"$T/lib/modules/$KREL/modules.dep" > "$T/cross"
[ ! -s "$T/cross" ] || { cat "$T/cross" >&2; echo "ERROR: dependency between kernel/ and lisbon/" >&2; bad=1; }
rm -rf "$T"
[ $bad = 0 ] || exit 1
echo "modules: $(find "$D/lisbon" -name '*.ko' | wc -l) in groups, $(find "$D/kernel" -name '*.ko' | wc -l) regular"

# ---------------- static tools of the initramfs ----------------
TL=$W/tools
mkdir -p "$TL"
if [ "$(cat "$TL/busybox.src" 2>/dev/null)" != "$BUSYBOX" ] || [ ! -x "$TL/busybox" ]; then
	log "busybox ($BUSYBOX)"
	B=$W/build-busybox; rm -rf "$B"; mkdir -p "$B"
	tar -C "$B" --strip-components=1 -xf "$W/dl/$BUSYBOX"
	(
		cd "$B"
		make ARCH=arm64 CROSS_COMPILE=$CROSS defconfig > /dev/null
		# static; without the applets that need libraries or headers the cross toolchain does not have
		# and with the small tools the default configuration leaves out
		sed -i -E 's/^# CONFIG_(RFKILL|INOTIFYD) is not set/CONFIG_\1=y/' .config
		sed -i -E 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/; s/^CONFIG_(TC|FEATURE_TC_INGRESS|FEATURE_INETD_RPC|FEATURE_MOUNT_NFS|PAM|SELINUX|SELINUXENABLED)=y/# CONFIG_\1 is not set/' .config
		{ yes '' || true; } | make ARCH=arm64 CROSS_COMPILE=$CROSS oldconfig > /dev/null
		make ARCH=arm64 CROSS_COMPILE=$CROSS KCONFIG_NOTIMESTAMP=1 -j"$JOBS" busybox > build.log 2>&1 || { tail -30 build.log >&2; exit 1; }
		${CROSS}strip -o "$TL/busybox" busybox
		cp .config "$TL/busybox.config"
	)
	rm -rf "$B"
	echo "$BUSYBOX" > "$TL/busybox.src"
fi
if [ "$(cat "$TL/e2fsprogs.src" 2>/dev/null)" != "$E2FSPROGS" ] || [ ! -x "$TL/mke2fs" ]; then
	log "mke2fs, e2fsck ($E2FSPROGS)"
	B=$W/build-e2fsprogs; rm -rf "$B"; mkdir -p "$B"
	tar -C "$B" --strip-components=1 -xf "$W/dl/$E2FSPROGS"
	(
		cd "$B"
		# static against the glibc of the cross toolchain; libuuid and libblkid from the source package itself
		./configure --host=aarch64-linux-gnu --prefix=/usr --disable-nls --disable-fuse2fs --disable-uuidd \
			--disable-defrag --disable-debugfs --disable-imager --disable-resizer --disable-e2initrd-helper \
			--disable-tls --disable-backtrace --enable-libuuid --enable-libblkid --without-libarchive --without-pthread \
			LDFLAGS=-static CFLAGS="-O2" > /dev/null
		make -j"$JOBS" libs > /dev/null
		make -j"$JOBS" -C misc mke2fs > /dev/null
		make -j"$JOBS" -C e2fsck e2fsck > /dev/null
		${CROSS}strip -o "$TL/mke2fs" misc/mke2fs
		${CROSS}strip -o "$TL/e2fsck" e2fsck/e2fsck
	)
	rm -rf "$B"
	echo "$E2FSPROGS" > "$TL/e2fsprogs.src"
fi
for b in busybox mke2fs e2fsck; do
	file "$TL/$b" | grep -q "statically linked" || die "$TL/$b is not statically linked"
done

# ---------------- initramfs ----------------
log initramfs
I=$R/devices/$DEVICE/initramfs
RD=$W/initramfs-root
rm -rf "$RD" "$W/img"; mkdir -p "$RD/bin" "$RD/lib/lisbon-dm" "$W/img"
chmod 700 "$RD"
cp "$TL/busybox" "$TL/mke2fs" "$TL/e2fsck" "$RD/bin/"
cp "$I/init" "$RD/init"
cp "$I/lisbon-power" "$I/lisbon-weiter" "$I/lisbon-super" "$I/lisbon-strom" "$I/lisbon-backlight" \
	"$I/lisbon-stock-laden" "$I/lisbon-slot" "$RD/bin/"
# the same files as in the root file system: A/B counters in misc, identity of the USB network
cp "$R/devices/$DEVICE/files/usr/lib/lisbon/lisbon-bootctl" "$R/common/files/usr/lib/tuxling/usb-netz" "$RD/bin/"
cc() { ${CROSS}gcc -static -O2 -s -Wall "$@"; }
cc -o "$RD/bin/fbfill" "$I/src/fbfill.c"
cc -o "$RD/bin/touchtest" "$I/src/touchtest.c"
# charging and boot screen; the fonts are included with .incbin
(cd "$I/src" && cc -Wextra -o "$RD/bin/tuxling-screen" tuxling-screen.c -lm)
for t in lisbon-lpdm lisbon-stock lisbon-peek; do cc -Wextra -o "$RD/bin/$t" "$I/src/$t.c"; done
NOLIBC="-static -nostdlib -ffreestanding -Os -s -Wl,--build-id=none -Wl,-z,max-page-size=4096"
${CROSS}gcc $NOLIBC -fno-builtin -Wall -Wextra -o "$RD/bin/lisbon-pmic" "$I/src/lisbon-pmic.c"
${CROSS}gcc $NOLIBC -o "$RD/bin/reboot-bootloader" "$I/src/reboot-to.c"
# dm-mod of this kernel: the root file system in the area of the own slot in super is a dm-linear device
cp "$D/kernel/drivers/md/dm-mod.ko" "$RD/lib/lisbon-dm/"
# driver of the Type-C port: USB PD while the phone charges switched off (later the root file system loads it)
install -D -m 644 "$D/lisbon/typec/tcpci_mt6360.ko" "$RD/lib/lisbon-typec/tcpci_mt6360.ko"
chmod 755 "$RD/init" "$RD"/bin/*
for s in init bin/lisbon-power bin/lisbon-weiter bin/lisbon-strom bin/lisbon-backlight bin/lisbon-super \
	bin/lisbon-stock-laden bin/lisbon-slot bin/lisbon-bootctl bin/usb-netz; do sh -n "$RD/$s"; done
# fixed time stamps and --reproducible (consecutive inode numbers, device 0): the same cpio for the same content
find "$RD" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
(cd "$RD" && find . | sort | cpio -o -H newc -R 0:0 --reproducible 2>/dev/null | gzip -9 -n > "$W/img/initramfs.cpio.gz")
(cd "$RD" && find . -type f | sort | xargs sha256sum) > "$W/img/initramfs.sha256"
rm -rf "$RD"

# ---------------- boot images (Android header v2) ----------------
# Variables for images.conf. The bootloader filters console= and appends its own arguments.
# firmware_class.path: firmware from the stock data the initramfs unpacks to /run/lisbon-stock
BASE="bootopt=64S3,32N2,64N2 buildvariant=user loglevel=3 firmware_class.path=/run/lisbon-stock/firmware"
LOUD="bootopt=64S3,32N2,64N2 buildvariant=user loglevel=7 firmware_class.path=/run/lisbon-stock/firmware"
python3 "$P/build/tools/mkdttable.py" "$DTBF" "$W/img/dttable.img"
MAIN=
while read -r suffix dtb cmd; do
	[ "$dtb" = "$DTB" ] || die "images.conf: $suffix wants the device tree $dtb, source.conf builds $DTB"
	cmd=$(eval "echo \"$cmd\"")
	python3 "$P/build/tools/mkbootimg_v2.py" "$KIMG" "$W/img/initramfs.cpio.gz" "$W/img/dttable.img" "$cmd" \
		"$W/img/boot-$RELEASE-$suffix.img"
	[ -n "$MAIN" ] || MAIN=$W/img/boot-$RELEASE-$suffix.img
done < <(grep -vE '^[[:space:]]*(#|$)' "$C/images.conf")
[ -n "$MAIN" ] || die "images.conf names no image"

# ---------------- checks ----------------
log checks
CH=$W/check; rm -rf "$CH"; mkdir -p "$CH"
bad=0
# boot images: the header the bootloader of the phone expects, below the size of the boot partition, kernel unchanged
for i in "$W"/img/boot-"$RELEASE"-*.img; do
	n=$(basename "$i" .img)
	python3 "$P/build/tools/unpack_v2.py" "$i" "$CH/$n" > "$CH/$n.txt"
	for kv in "header_version: 2" "page_size: 2048" "kernel_addr: 0x40080000" "ramdisk_addr: 0x47c80000" \
		"tags_addr: 0x4bc80000" "dtb_addr: 0x4bc80000" "header_size: 1660" "os_version_raw: 0x1800016a"; do
		grep -qxF "$kv" "$CH/$n.txt" || { echo "ERROR: $n: header is not '$kv' ($(grep "^${kv%%:*}:" "$CH/$n.txt"))" >&2; bad=1; }
	done
	[ "$(stat -c %s "$i")" -lt 33554432 ] || { echo "ERROR: $n: $(stat -c %s "$i") bytes, the boot partition has 32 MiB" >&2; bad=1; }
	cmp -s "$CH/$n/kernel" "$KIMG" || { echo "ERROR: $n: kernel differs" >&2; bad=1; }
	head -c 4 "$CH/$n/dtb" | od -An -tx1 | grep -q "d7 b7 ab 1e" || { echo "ERROR: $n: dtb is not a DT table" >&2; bad=1; }
	rm -rf "${CH:?}/$n"
	echo "$n: $(stat -c %s "$i") bytes"
done
# device tree: decompiles without an error
dtc -I dtb -O dts -o "$CH/$DTB.dts" "$DTBF" 2> "$CH/dtc-warnings.txt" || { echo "ERROR: dtc cannot read the device tree" >&2; bad=1; }
# The bootloader applies the dtbo of the phone to the device tree before it starts the kernel. That overlay is made
# for the vendor kernel: the device tree offers its labels only as /chosen and as nodes below /lk-dtbo-sink, which no
# driver reads. dtbo-symbols.txt is the exact list (label and target); a missing label makes the overlay fail, an
# additional one lets it write into a real node.
fdtget -p "$DTBF" /__symbols__ | while read -r s; do echo "$s $(fdtget -t s "$DTBF" /__symbols__ "$s")"; done | sort > "$CH/symbols.txt"
diff -u "$C/dtbo-symbols.txt" "$CH/symbols.txt" > "$CH/symbols.diff" \
	|| { cat "$CH/symbols.diff" >&2; echo "ERROR: /__symbols__ of the device tree is not kernel/$DEVICE/dtbo-symbols.txt" >&2; bad=1; }
# properties the overlay sets on the root node: the device tree must not carry them itself
while read -r p; do
	! fdtget -p "$DTBF" / | grep -qxF "$p" || { echo "ERROR: the root node has $p, the bootloader would overwrite it" >&2; bad=1; }
done < "$C/dtbo-root.txt"
echo "device tree: $(wc -l < "$CH/symbols.txt") labels for the overlay, $(grep -c Warning "$CH/dtc-warnings.txt" || true) dtc warnings"
[ $bad = 0 ] || exit 1

# ---------------- packages ----------------
log "packages $VER"
PK=linux-image-$KREL
DEB=$W/deb; rm -rf "$DEB" "$W/pkg"; mkdir -p "$DEB"
K=$W/pkg/k
mkdir -p "$K/DEBIAN" "$K/boot/tuxling" "$K/usr/lib/modules"
cp "$MAIN" "$K/boot/tuxling/boot-$KREL.img"
cp -a "$D" "$K/usr/lib/modules/$KREL"
# mark of a published kernel, see tuxling-kernel-select
[ "${PUBLISHED:-0}" != 1 ] || echo "$VER" > "$K/usr/lib/modules/$KREL/tuxling-release"
cat > "$K/DEBIAN/control" <<EOF
Package: $PK
Source: tuxling-kernel-$DEVICE
Version: $VER
Architecture: arm64
Maintainer: $MAINT
Section: kernel
Priority: optional
Depends: kmod
Installed-Size: $(du -sk --exclude=DEBIAN "$K" | cut -f1)
Description: Linux $KREL for the Motorola Moto G60s (lisbon)
 Boot image (kernel, device tree, initramfs) and modules, including the
 vendor drivers for WLAN, modem and TEE. Installing the package writes the
 boot image to the boot partition of the running slot; the kernel then runs
 on trial and the previous kernel stays as fallback (tuxling-kernel-select).
EOF
cat > "$K/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
if [ "\$1" = configure ]; then
	depmod "$KREL"
	if [ -x /usr/sbin/tuxling-kernel-select ]; then
		/usr/sbin/tuxling-kernel-select --installed "$KREL"
	else
		echo "tuxling-kernel-select is missing: boot partition unchanged" >&2
	fi
fi
exit 0
EOF
cat > "$K/DEBIAN/prerm" <<EOF
#!/bin/sh
set -e
if [ "\$1" = remove ] && [ -x /usr/sbin/tuxling-kernel-select ]; then
	/usr/sbin/tuxling-kernel-select --check-remove "$KREL"
fi
exit 0
EOF
cat > "$K/DEBIAN/postrm" <<EOF
#!/bin/sh
set -e
if [ "\$1" = remove ] || [ "\$1" = purge ]; then
	rm -f /usr/lib/modules/$KREL/modules.*
	[ ! -d /usr/lib/modules/$KREL ] || find /usr/lib/modules/$KREL -depth -type d -empty -delete
fi
exit 0
EOF
# meta package: depends on exactly this kernel; apt autoremove keeps the installed kernels as fallback
T=$W/pkg/t
A=usr/share/tuxling/etc/apt/apt.conf.d/50tuxling-kernel
mkdir -p "$T/DEBIAN" "$T/${A%/*}"
cat > "$T/$A" <<'EOF'
// tuxling: shipped as /usr/share/tuxling/etc/apt/apt.conf.d/50tuxling-kernel, /etc holds a link to it; every
// update replaces it. Own settings belong in a separate file in /etc/apt/apt.conf.d/.
// Installed kernels stay as fallback: apt autoremove keeps them (tuxling-kernel-select --prune keeps three).
APT::NeverAutoRemove { "^linux-image-[0-9.]+-lisbon-.*$"; };
EOF
cat > "$T/DEBIAN/control" <<EOF
Package: linux-image-tuxling-$DEVICE
Source: tuxling-kernel-$DEVICE
Version: $VER
Architecture: arm64
Maintainer: $MAINT
Section: kernel
Priority: optional
Depends: $PK (= $VER)
Description: Linux kernel for the Motorola Moto G60s (lisbon), latest version
 Depends on the newest kernel package; upgrading it installs and selects
 the new kernel. Older kernel packages stay installed as fallback.
EOF
find "$W/pkg" -type d -exec chmod 755 {} +
find "$W/pkg" -type f -exec chmod 644 {} +
chmod 755 "$K/DEBIAN/postinst" "$K/DEBIAN/prerm" "$K/DEBIAN/postrm"
find "$W/pkg" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --root-owner-group -Zxz --build "$K" "$DEB/${PK}_${VER}_arm64.deb" > /dev/null
dpkg-deb --root-owner-group -Zxz --build "$T" "$DEB/linux-image-tuxling-${DEVICE}_${VER}_arm64.deb" > /dev/null
rm -rf "$W/pkg"
(cd "$DEB" && sha256sum ./*.deb | sed 's|\./||' > SHA256SUMS)
{
	echo "device=$DEVICE release=$RELEASE"
	echo "kernel_commit=$KERNEL_COMMIT"
	echo "kernel_release=$KREL"
	echo "package_version=$VER"
	echo "uts_version=$(sed -n 's/^#define UTS_VERSION "\(.*\)"/\1/p' "$KB/include/generated/utsversion.h")"
	echo "source_date_epoch=$SOURCE_DATE_EPOCH"
	echo "tuxling_image=$IMAGE_COMMIT tuxling_base=$BASE_COMMIT"
	echo "busybox=$BUSYBOX e2fsprogs=$E2FSPROGS"
	echo "boot_image_sha256=$(sha256sum "$MAIN" | cut -d' ' -f1)"
} > "$W/BUILDINFO"
cat "$W/BUILDINFO"
ls -l "$DEB"/*.deb | awk '{print "  " $5 "  " $NF}'
log done
