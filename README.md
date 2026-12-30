# tuxling-image

Builds what a phone starts from for tuxling (Linux with Plasma Mobile, based on Mobian): the kernel packages and
the installable images, which are the [releases](https://github.com/masterxq/tuxling-image/releases) of this
repository, for the Motorola Moto G60s ("lisbon") and the OnePlus 6 ("enchilada").

| Repository | Content |
|---|---|
| [tuxling](https://github.com/masterxq/tuxling) | the project: concepts, devices |
| [linux](https://github.com/masterxq/linux) | the kernel source (branch per kernel version) |
| [tuxling-base](https://github.com/masterxq/tuxling-base) | the base system as Debian packages; here as the submodule `rootfs/` |
| tuxling-image | this repository: kernel packages and images |
| [tuxling-installer](https://github.com/masterxq/tuxling-installer) | puts an image onto a phone |

## Kernel packages
```sh
git submodule update --init
build/kernel.sh lisbon          # out/kernel-lisbon/deb/*.deb
build/kernel.sh enchilada       # out/kernel-enchilada/deb/*.deb
```
Needs docker; everything runs in the container `build/Dockerfile`. Both phones use the same kernel source, each with
its own configuration, its own packages and the commit named in its `kernel/<device>/source.conf`.

### Moto G60s
The build takes the commit of [kernel/lisbon/source.conf](kernel/lisbon/source.conf) and makes

- `linux-image-<kernel release>`: the boot image (kernel, device tree, initramfs) and the modules. Installing it on
  the phone writes the boot image to the boot partition of the running slot; the kernel then runs on trial and the
  last published one stays as fallback (`tuxling-kernel-select` of tuxling-base).
- `linux-image-tuxling-lisbon`: the meta package that depends on exactly this kernel.

What goes into them:

- **Configuration**: `kernel/lisbon/config/base.config` plus the fragments listed in `fragments.txt`, later ones
  win. One fragment per theme (display, sound, modem, camera ...); many names are German because they match the
  themes of tuxling-base.
- **Modules**: modules of a theme are installed in a group of their own (`kernel/lisbon/groups.sh`), so a theme
  that is switched off loads none of them.
- **Initramfs**: the scripts and programs of `rootfs/devices/lisbon/initramfs` (tuxling-base), with busybox,
  mke2fs and e2fsck built statically from their sources (versions and checksums in `source.conf`). A change of the
  initramfs therefore reaches a phone with the next kernel package.
- **Boot images**: Android boot images with header v2, one per line of `kernel/lisbon/images.conf`; the first one
  is the image in the package.

The build checks its results: the header values the bootloader expects, the size of the boot image, that every
module of a theme has a group and all module symbols resolve, and the labels of the device tree. The bootloader
applies the dtbo of the phone to the device tree; the device tree offers exactly the labels of
`kernel/lisbon/dtbo-symbols.txt`, all below a node no driver reads, so that this overlay succeeds and changes
nothing that matters.

### OnePlus 6
[kernel/enchilada/build.sh](kernel/enchilada/build.sh) makes

- `linux-image-<kernel release>`: kernel, device tree and modules. On the phone the package makes the initramfs
  with the firmware of the phone and writes the boot image to the boot partition of the running slot (hook
  `zz-qcom-bootimg` of qcom-phone-utils, which hands the kernel to `tuxling-kernel-select`); trial and fallback are
  the same as on the Moto G60s.
- `linux-image-tuxling-enchilada`: the meta package that depends on exactly this kernel.

The configuration is `kernel/enchilada/config/base.config` (a defconfig: the general part as on the Moto G60s, of the
hardware only what the OnePlus 6 has or what can be plugged into it) plus the fragments listed in `fragments.txt`,
later ones win. The build stops if a value of them is not in the result.

### Release
A pull request is built by the workflow [kernel](.github/workflows/kernel.yml); the packages are an artifact of
the run and can be installed on a phone before the merge. The merge to main builds again and publishes the
packages to the APT registry `codeberg.org/tuxling` (suite `testing`), from where the phones get them with
`apt upgrade`. Every run numbers its build itself (release `K<n>`), so the build of the pull request and the one
of the merge are two releases; the published one is marked with the tag `kernel-<device>-k<n>` and brings the file
`tuxling-release` in its module folder. Only such a kernel becomes the fallback on a phone; the build of a pull request
is a test kernel.

## Images
```sh
build/image.sh lisbon           # out/image-lisbon/tuxling-lisbon-<version>.zip
build/image.sh enchilada        # out/image-enchilada/tuxling-enchilada-<version>.zip
```
Needs docker and, on a PC, qemu-user with binfmt_misc: the build runs in a container for arm64
(`build/Dockerfile.image`). The result is the tuxling package that
[tuxling-installer](https://github.com/masterxq/tuxling-installer) puts onto a phone: one zip file with

- `rootfs.tar.gz`, the root file system: Debian testing with the Mobian packages and the packages of the APT
  registry `codeberg.org/tuxling`. Installed are `tuxling-common` and `tuxling-<device>` of tuxling-base; they depend
  on everything else, the kernel included. Nothing of the system is compiled here, so an image contains what the
  sources carry at the time of the build, and a phone that was installed earlier reaches the same state with
  `apt full-upgrade`. On top comes the state of a new system: host name, start profile, the user `mobian` with
  the password `1234` (change it on the phone), language en_US, time zone UTC. No SSH key and no host keys;
  the installer enters the keys of its user.
- `boot.img`, on the Moto G60s the boot image out of the installed kernel package, on the OnePlus 6 kernel, device
  tree and the initramfs that the installation of the kernel package made (header v0).
- `installer.img`, the image the installer starts to write the others: kernel and device tree of that boot image
  with an initramfs of its own (`rootfs/devices/<device>/installer`). On the OnePlus 6 busybox, mke2fs and e2fsck come
  from `build/static-tools.sh`.
- `tuxling-package.json`, the manifest with size and checksum of each part.

The steps of a device are in `image/<device>/device.sh`. Every phone has its own
image version, the content of `image/<device>/version`.

A new image is rarely needed: a phone gets every update with `apt`, and the installer updates a freshly installed
phone as its last step. A new image is a commit that changes the version of its device; the
images of the other phones are not released with it. The pull request is built by the
workflow [image](.github/workflows/image.yml); its package is an artifact of the run, to be installed on a phone
with tuxling-installer. The merge to main builds again and publishes the package as the release `v<version>`.

## No vendor files
This repository and what it builds contain no files of the phone manufacturers. Firmware and calibration
stay on the device. The kernel contains the vendor drivers for WLAN, modem and TEE that are part of the kernel
source (GPL-2.0).

tuxling is an independent project with no connection to Motorola, Lenovo, MediaTek or Google. Product names are
used only to name the supported phones.

## Risk
A kernel package replaces the kernel of a phone, an image its system. Both are made for the phone named above and
come without any warranty: you use them at your own risk.

## License
The build scripts are GPL-3.0-or-later, see [LICENSE](LICENSE). The kernel configuration is derived from the Linux
kernel and from pmaports (GPL-2.0). The packages contain software under its own licenses: the Linux kernel
(GPL-2.0), busybox (GPL-2.0), e2fsprogs (GPL-2.0, libraries LGPL-2.0 and others); their sources are the commit and
the archives named in `kernel/lisbon/source.conf`.

Parts of this project were written with the help of AI tools.
