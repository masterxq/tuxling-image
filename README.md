# tuxling-image

Builds what a phone starts from for tuxling (Linux with Plasma Mobile, based on Mobian): the kernel packages and,
later, the installable images. Supported so far: the kernel of the Motorola Moto G60s ("lisbon").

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
```
Needs docker; everything runs in the container `build/Dockerfile`. The build takes the kernel commit named in
[kernel/lisbon/source.conf](kernel/lisbon/source.conf) and makes

- `linux-image-<kernel release>`: the boot image (kernel, device tree, initramfs) and the modules. Installing it on
  the phone writes the boot image to the boot partition of the running slot; the kernel then runs on trial and the
  previous one stays as fallback (`tuxling-kernel-select` of tuxling-base).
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

Every push is built by the workflow [kernel](.github/workflows/kernel.yml); the packages are an artifact of the
run. They reach the phones in a second step: after the packages of a run were installed and started on a phone,
the workflow [publish-kernel](.github/workflows/publish-kernel.yml), started by hand with the id of that run,
puts exactly these packages into the APT registry `codeberg.org/tuxling` (suite `testing`). A new kernel gets a new
`RELEASE` in `source.conf`; a version that is published is never built again.

## No vendor files
This repository and the packages it builds contain no files of the phone manufacturers. Firmware and calibration
stay on the device. The kernel contains the vendor drivers for WLAN, modem and TEE that are part of the kernel
source (GPL-2.0).

tuxling is an independent project with no connection to Motorola, Lenovo, MediaTek or Google. Product names are
used only to name the supported phones.

## Risk
A kernel package replaces the kernel of a phone. It is made for the phone named above and comes without any
warranty: you use it at your own risk.

## License
The build scripts are GPL-3.0-or-later, see [LICENSE](LICENSE). The kernel configuration is derived from the Linux
kernel and from pmaports (GPL-2.0). The packages contain software under its own licenses: the Linux kernel
(GPL-2.0), busybox (GPL-2.0), e2fsprogs (GPL-2.0, libraries LGPL-2.0 and others); their sources are the commit and
the archives named in `kernel/lisbon/source.conf`.

Parts of this project were written with the help of AI tools.
