#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Kernel packages of the OnePlus 6 (enchilada), called by build/kernel.sh in the container build/Dockerfile.
#   /proj  this repository (read only)   /src  kernel source at the commit to build   /work  result folder
#   /ccache  compiler cache
# Environment: DEVICE, RELEASE, PUBLISHED, DTB, KERNEL_COMMIT, SOURCE_DATE_EPOCH, JOBS, IMAGE_COMMIT.
#
# The boot path is the one of Mobian for SDM845: the package carries kernel, device tree and modules. On the phone
# the hooks in /etc/kernel/postinst.d make the initramfs (initramfs-tools, with the firmware of the phone) and write
# the boot image of the running slot (zz-qcom-bootimg of qcom-phone-utils hands over to tuxling-kernel-select of
# tuxling-base).
set -euo pipefail
C=/proj/kernel/$DEVICE
W=/work
KB=$W/kbuild
MAINT="masterxq <masterxq@users.noreply.github.com>"
log() { echo "=== $(date +%H:%M:%S) kernel: $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
N=$(echo "$RELEASE" | tr 'A-Z' 'a-z')
LV=-$DEVICE-$N
mkdir -p "$KB" "$W/config" "$W/img"

# reproducible: names and time of the build come from the commit
export KBUILD_BUILD_USER=tuxling KBUILD_BUILD_HOST=tuxling-image KBUILD_BUILD_VERSION=1
KBUILD_BUILD_TIMESTAMP=$(LC_ALL=C TZ=UTC date -d "@$SOURCE_DATE_EPOCH")
export KBUILD_BUILD_TIMESTAMP
# LOCALVERSION is set (empty), so that setlocalversion adds no "+"
mk() { make -C /src O="$KB" ARCH=arm64 LLVM=1 LOCALVERSION= -j"$JOBS" "$@"; }

# ---------------- configuration: base.config + fragments (later ones win) + release name ----------------
log configure
frags=()
for f in $(grep -vE '^[[:space:]]*(#|$)' "$C/config/fragments.txt"); do frags+=("$C/config/$f.config"); done
printf 'CONFIG_LOCALVERSION="%s"\n' "$LV" > "$W/config/release.config"
cp "$C/config/base.config" "$KB/.config"
/src/scripts/kconfig/merge_config.sh -m -O "$KB" "$KB/.config" "${frags[@]}" "$W/config/release.config" > /dev/null
mk -s olddefconfig
# base.config and the fragments have to be in the result as written: a symbol that is gone or misses a dependency
# after a kernel update must not disappear silently
: > "$W/config/deviations.txt"
cat "$C/config/base.config" "${frags[@]}" "$W/config/release.config" | awk '
	{ s = "" }
	/^# CONFIG_[A-Za-z0-9_]+ is not set/ { s = $2 }
	/^CONFIG_[A-Za-z0-9_]+=/ { s = $0; sub(/=.*/, "", s) }
	s != "" { if (!(s in last)) order[++n] = s; last[s] = $0 }
	END { for (i = 1; i <= n; i++) print last[order[i]] }
' | while read -r l; do
	case "$l" in
		"# "*) sym=${l#\# }; sym=${sym%% *}; ! grep -q "^$sym=" "$KB/.config" || echo "$sym is set" ;;
		*) grep -qxF "$l" "$KB/.config" || echo "$l -> $(grep "^${l%%=*}=" "$KB/.config" || echo not set)" ;;
	esac
done > "$W/config/deviations.txt"
[ ! -s "$W/config/deviations.txt" ] || { cat "$W/config/deviations.txt" >&2; die "configuration is not as base.config and the fragments ask"; }
cp "$KB/.config" "$W/config/kernel.config"

# ---------------- kernel ----------------
log "kernel (make -j$JOBS)"
mk Image.gz "qcom/$DTB.dtb" modules
KREL=$(cat "$KB/include/config/kernel.release")
case $KREL in *"$LV") ;; *) die "kernel release $KREL is not <version>$LV" ;; esac
VER=${KREL%"$LV"}+$N
KIMG=$KB/arch/arm64/boot/Image.gz
DTBF=$KB/arch/arm64/boot/dts/qcom/$DTB.dtb
[ -f "$DTBF" ] || die "device tree $DTB.dtb was not built"

# ---------------- packages ----------------
log "packages $VER"
PK=linux-image-$KREL
DEB=$W/deb; rm -rf "$DEB" "$W/pkg"; mkdir -p "$DEB"
K=$W/pkg/k
mkdir -p "$K/DEBIAN" "$K/boot" "$K/usr/lib/$PK/qcom"
cp "$KIMG" "$K/boot/vmlinuz-$KREL"
cp "$KB/System.map" "$K/boot/System.map-$KREL"
cp "$KB/.config" "$K/boot/config-$KREL"
cp "$DTBF" "$K/usr/lib/$PK/qcom/"
mk INSTALL_MOD_PATH="$K/usr" INSTALL_MOD_STRIP=1 modules_install > "$W/modules_install.log" 2>&1 \
	|| { tail -20 "$W/modules_install.log" >&2; die modules_install; }
MD=$K/usr/lib/modules/$KREL
rm -f "$MD/build" "$MD/source"
# mark of a published kernel, see tuxling-kernel-select
[ "${PUBLISHED:-0}" != 1 ] || echo "$VER" > "$MD/tuxling-release"

# checks: all module symbols resolve; kernel and device tree with an initramfs fit into the boot partition (64 MiB);
# the watchdog switch of the boot image command line exists (a hang at the start has to end in a reset)
depmod -b "$K/usr" -e -F "$KB/System.map" "$KREL" > "$W/depmod.log" 2>&1 || { cat "$W/depmod.log" >&2; die depmod; }
! grep -E 'WARNING|ERROR|FATAL' "$W/depmod.log" >&2 || die "modules with unresolved symbols"
s=$(($(stat -c %s "$KIMG") + $(stat -c %s "$DTBF")))
[ "$s" -le $((24 << 20)) ] || die "kernel and device tree: $s bytes, more than 24 MiB leave no room for the initramfs"
fdtget "$DTBF" / compatible | grep -qw oneplus,enchilada || die "$DTB.dtb is not the device tree of the OnePlus 6"
zcat "$KIMG" | grep -a -c 'qcom_wdt.early_enable' > /dev/null || die "the kernel does not know qcom_wdt.early_enable"
echo "modules: $(find "$MD" -name '*.ko*' | wc -l), kernel and device tree: $s bytes"

cat > "$K/DEBIAN/control" <<EOF
Package: $PK
Source: tuxling-kernel-$DEVICE
Version: $VER
Architecture: arm64
Maintainer: $MAINT
Section: kernel
Priority: optional
Depends: kmod, initramfs-tools | linux-initramfs-tool, qcom-phone-utils
Installed-Size: $(du -sk --exclude=DEBIAN "$K" | cut -f1)
Description: Linux $KREL for the OnePlus 6 (enchilada)
 Kernel, device tree and modules. Installing the package makes the
 initramfs and writes the boot image to the boot partition of the running
 slot; the kernel then runs on trial and the last published one stays as
 fallback (tuxling-kernel-select).
EOF
for s in preinst postinst prerm postrm; do
	cat > "$K/DEBIAN/$s" <<EOF
#!/bin/sh
set -e
export DEB_MAINT_PARAMS="\$*" INITRD=Yes
dirs=
for d in /etc/kernel/$s.d /usr/share/kernel/$s.d; do [ ! -d "\$d" ] || dirs="\$dirs \$d"; done
[ -z "\$dirs" ] || run-parts --arg="$KREL" --arg="/boot/vmlinuz-$KREL" \$dirs
exit 0
EOF
done
T=$W/pkg/t
mkdir -p "$T/DEBIAN"
cat > "$T/DEBIAN/control" <<EOF
Package: linux-image-tuxling-$DEVICE
Source: tuxling-kernel-$DEVICE
Version: $VER
Architecture: arm64
Maintainer: $MAINT
Section: kernel
Priority: optional
Depends: $PK (= $VER)
Description: Linux kernel for the OnePlus 6 (enchilada), latest version
 Depends on the newest kernel package; upgrading it installs the new kernel.
EOF
find "$W/pkg" -type d -exec chmod 755 {} +
find "$W/pkg" -type f -exec chmod 644 {} +
chmod 755 "$K"/DEBIAN/p*
find "$W/pkg" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --root-owner-group -Zxz --build "$K" "$DEB/${PK}_${VER}_arm64.deb" > /dev/null
dpkg-deb --root-owner-group -Zxz --build "$T" "$DEB/linux-image-tuxling-${DEVICE}_${VER}_arm64.deb" > /dev/null
rm -rf "$W/pkg"
(cd "$DEB" && sha256sum ./*.deb | sed 's|\./||' > SHA256SUMS)
# for a test boot image made on the PC
cp "$KIMG" "$DTBF" "$W/img/"
{
	echo "device=$DEVICE release=$RELEASE"
	echo "kernel_commit=$KERNEL_COMMIT"
	echo "kernel_release=$KREL"
	echo "package_version=$VER"
	echo "source_date_epoch=$SOURCE_DATE_EPOCH"
	echo "tuxling_image=$IMAGE_COMMIT"
} > "$W/BUILDINFO"
cat "$W/BUILDINFO"
ls -l "$DEB"/*.deb | awk '{print "  " $5 "  " $NF}'
log done
