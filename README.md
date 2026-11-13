# mi-10-hotspot

This turns an old Xiaomi Mi 10 into a 4G pocket router. Put a SIM in, boot it, and it shares mobile data over Wi-Fi and USB, like a MiFi.

It isn't Android. It's OpenWrt's userspace running on the phone's stock LineageOS kernel, booted straight into RAM with `fastboot boot`. Nothing gets flashed. Reboot the phone and it's back to whatever you had installed.

<p>
<img src="docs/img/status-screen.png" width="300" alt="Status screen on the phone">
&nbsp;
<img src="docs/img/luci-wireless.png" width="520" alt="Wi-Fi settings page in LuCI">
</p>

The phone's screen shows what's going on: signal, mobile IP, Wi-Fi clients and battery. (The operator and addresses in the picture are placeholders.) Everything else is in LuCI, OpenWrt's web interface.

## What works

Tested on a global Mi 10 (M2001J2G):

- the LTE modem boots without Android, registers and gets a data connection on its own. The test SIM needed no APN.
- Wi-Fi hotspot (2.4 or 5 GHz, WPA2), with DHCP
- USB networking to a PC, at 192.168.77.1
- NAT from Wi-Fi and USB out over LTE, with automatic reconnect
- SSH and LuCI for settings

Not done yet:
- battery tuning
- 5G
- IPv6 on the mobile side
- keeping settings changed on the phone across reboots (it all runs in RAM; settings are built into the image)

See [PLAN.md](PLAN.md).

## Try it

You need an unlocked bootloader and `fastboot` on a PC. Grab `mi10-openwrt-boot.img` from [Releases](../../releases), then:

```
adb reboot bootloader
fastboot boot mi10-openwrt-boot.img
```

About half a minute later the Wi-Fi network `Mi10-Hotspot` shows up. Release images give every phone its own Wi-Fi password, and it's shown on the screen. Over USB, `ssh root@192.168.77.1` or open http://192.168.77.1.

To keep it on the phone, so it starts by itself with LineageOS one key press away (hold Volume down), see [Install on the phone](docs/guide.md#install-on-the-phone-no-cable-needed).

New to this? The [user guide](docs/guide.md) walks through it step by step, from installing `fastboot` to troubleshooting.

## Building

```
tools/build.sh path/to/boot.img
```

`boot.img` is a LineageOS boot image for umi. Dump your own, or fetch the official one with `tools/fetch-lineage-boot.py boot.img`. The script downloads the OpenWrt 25.12 ImageBuilder and builds the helper programs. It then puts the result in `build/out/`. The Wi-Fi name, password, APN and so on can be set with environment variables; see [docs/building.md](docs/building.md).

Releases are built by GitHub Actions (`.github/workflows/release.yml`) from the official LineageOS image.

## How it works, briefly

Android normally does a lot of the hardware setup in userspace, so most of this repo replaces those bits:

- `src/mi10-mdm` boots the SDX55 modem over PCIe (it replaces Qualcomm's `mdm_helper` and `ks`)
- `src/mi10-qmi` talks QMI to the modem over QRTR and holds the data session
- `src/mi10-screen` draws the status page on the panel
- `openwrt/files` has the init scripts, the netifd protocol for mobile data and the LuCI pages
- Linaro's `qrtr` and `tqftpserv` are patched slightly (`src/qrtr`, `src/tqftpserv`)

**[docs/secret-sauce.md](docs/secret-sauce.md)** is the exact recipe: every device node, sysfs file, ioctl, Sahara command, QRTR detail and QMI message (with IDs and TLVs) needed to run the Wi-Fi and the SDX55 modem without Android. **[docs/findings.md](docs/findings.md)** explains the same in plain words: it lists what we had to work out ourselves because we couldn't find it documented anywhere: the device tree property that keeps the Wi-Fi firmware waiting for an Android daemon, how the SDX55 boot handshake really works (and the kernel calls that hang if you get it wrong), the modem's image list, the name service bug that hides the modem's services, and the QMI sequence that gets a data connection. The details of how it all fits together are in [docs/architecture.md](docs/architecture.md). The bring-up notes ([phase 1](docs/phase1.md), [3](docs/phase3.md), [4](docs/phase4.md)) explain how each part was figured out, dead ends included.

## Safety

Nothing here writes to the phone's storage.
- Firmware is read from the phone's own partitions, mounted read-only.
- The modem's NV partitions (IMEI, calibration) are only ever opened read-only.
- The modem's own settings syncs are kept in RAM.
- No firmware blobs are in this repo or in the images.

## Tests

- `tests/run-unit.sh` runs the C tools against simulated hardware.
- `tests/vm/` boots the userspace in QEMU.
- `tests/archive/` keeps the raw scripts used during bring-up.

## License

`mi10-mdm`, `mi10-qmi` and `mi10-screen` are GPL-2.0. The patches follow their upstream licenses. The rest isn't licensed yet.
