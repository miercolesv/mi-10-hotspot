#!/bin/sh
# Sample mi10-status output (the @x prefixes pick colours) for previewing
# mi10-screen on a PC; used by tests/run-unit.sh. Taken from an early boot
# where the Wi-Fi driver load failed, so it shows a red line too.
cat <<T
@g Mi 10 hotspot - OpenWrt 25.12.6
@d up 0h05m   load 0.05
@w battery 100%  charging  27.7C  -388mA
@g usb   192.168.77.1/24  connected
@y wifi  starting...
@d lte   not set up yet

@c log
@w 2s OpenWrt initramfs /init running
@w 7s panel: off via: nothing found
@w 7s usb gadget: start
@w 7s usb gadget: NCM bound to a600000.dwc3
@w 7s usb gadget: usb0 up at 192.168.77.1/24
@w 8s boot finished, uptime 8.69s
@w 47s wifi: modem partition /dev/sde51 mounted read-only at /vendor/firmware_mnt
@w 47s wifi: firmware present: qca6390/amss20.bin qca6390/bd_j1gl.elf qca6390/m3.bin qca6390/regdb.bin
@w 47s wifi: cold boot calibration requested (/sys/devices/platform/soc/b0000000.qcom,cnss-qca6390/fs_ready)
@w 47s wifi: loading driver (ON > /dev/wlan)
@r 68s wifi: driver load FAILED (no 'FW ready' from the firmware; see dmesg | grep cnss)
T
