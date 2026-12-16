# SPDX-License-Identifier: GPL-3.0-or-later
# Module groups of the lisbon kernel, read by build/kernel-inner.sh.
# group <path below lib/modules/<release>/>: prints the group of a module, nothing for a regular module.
# Modules of a group are installed to /usr/lib/modules/<release>/lisbon/<group>/ and load through their device
# aliases when the theme of the group is switched on (lisbon-profil, tuxling-base devices/lisbon/themen); regular
# modules (fragment module.config) stay below kernel/.
group() {
	case $1 in
		*/panfrost.ko|*/clk-mt6785-mfg.ko|*/gpu-sched.ko) echo gpu ;;
		kernel/sound/soc/*|*/clk-mt6785-aud.ko|*/mt6785-adsp.ko) echo audio ;;
		kernel/drivers/bluetooth/*|kernel/net/bluetooth/*) echo bt ;;
		kernel/drivers/thermal/mediatek/*) echo misc ;;
		*/mtk-cci-devfreq.ko) echo cci ;;
		*/lisbon-sensor-probe.ko) echo sensoren ;;
		kernel/drivers/remoteproc/mtk_scp.ko|kernel/drivers/remoteproc/mtk_scp_ipi.ko) echo scp ;;
		kernel/drivers/rpmsg/mtk_rpmsg.ko|*/lisbon-scp-hub.ko|*/lisbon-scp-iio.ko) echo scp ;;
		*/lisbon-camera-probe.ko) echo kamera ;;
		*/platform/mediatek/mdp-linear/*|*/platform/mediatek/vcodec/*|*/v4l2-core/v4l2-h264.ko|*/v4l2-core/v4l2-vp9.ko) echo video ;;
		kernel/drivers/media/*|*/phy-mtk-mipi-csi-0-5.ko) echo kamera ;;
		*/drivers/misc/eeprom/at24.ko|*/drivers/nvmem/at24.ko) echo kamera ;;
		*/mtk-connac1-gps.ko) echo gps ;;
		*/tcpci_mt6360.ko) echo typec ;;
		*/lisbon-fpc.ko) echo fingerabdruck ;;
		kernel/net/nfc/*|kernel/drivers/nfc/*) echo nfc ;;
		*/iio/proximity/sx9338.ko) echo sar ;;
		kernel/drivers/vendor/mediatek/connectivity/*) echo wlan ;;
		kernel/drivers/vendor/mediatek/eccci/*) echo modem ;;
		kernel/drivers/vendor/trustonic/*) echo fingerabdruck ;;
	esac
}
