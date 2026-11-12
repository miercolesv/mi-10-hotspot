# Mi 10 hotspot

A stripped-down OS that turns a Xiaomi Mi 10 (umi) into a 4G hotspot: OpenWrt userspace on the stock LineageOS 4.19 kernel, booted from RAM with `fastboot boot`. Nothing is flashed, and nothing is written to the phone's storage.

**Status:** the proof of concept works on a global Mi 10 (M2001J2G).
- Wi-Fi access point with DHCP. Settings in LuCI under Network → Wireless.
- USB network link to a PC (`192.168.77.1`).
- LTE mobile data from the SDX55 modem, shared to Wi-Fi and USB with NAT. It starts at boot and reconnects on its own.
- Next: battery tuning (Phase 5), then packaging (Phase 6). See `PLAN.md`.

## Documentation
- [User guide](docs/guide.md): booting, the status screen, Wi-Fi, USB, LuCI, APN, troubleshooting
- [How it works](docs/architecture.md): boot, Wi-Fi, modem, mobile data, safety rules
- [Building, testing, releasing](docs/building.md)
- [Plan and device facts](PLAN.md), and bring-up logs per phase: [1](docs/phase1.md), [3](docs/phase3.md), [4](docs/phase4.md)

## Use a release
Download `mi10-openwrt-boot.img` from Releases. You need an unlocked bootloader.
```
adb reboot bootloader
fastboot boot mi10-openwrt-boot.img
```
Each phone gets its own Wi-Fi password, shown on its screen. Reboot to return to the installed system.

## Build it yourself
On Debian or Ubuntu:
```
tools/build.sh <boot.img>
```
`boot.img` is your phone's LineageOS boot image, or the official one from `tools/fetch-lineage-boot.py boot.img`. Settings come from environment variables (`WIFI_SSID`, `WIFI_PSK`, `MODEM_APN`, …); see the header of `tools/build.sh`. Releases are built by `.github/workflows/release.yml` whenever `VERSION` changes.

## Layout
| Path | What |
|---|---|
| `tools/` | build script, boot image and DTB tools, backup script |
| `openwrt/` | package list and the files added to OpenWrt: init scripts, netifd protocol, LuCI pages, status screen, diag |
| `src/mi10-mdm` | modem boot: esoc request engine, Sahara loader, EFS sync kept in RAM |
| `src/mi10-qmi` | QMI over QRTR client: status and the data session |
| `src/mi10-screen` | status display on the phone's panel |
| `src/qrtr`, `src/tqftpserv` | patches to Linaro's tools (pinned, fetched at build time) |
| `tests/` | unit tests (`run-unit.sh`) and QEMU scenarios (`vm/`) |
| `docs/` | bring-up notes per phase |

## Safety
- The modem and Wi-Fi firmware are read from the phone's own partitions, read-only. The modem's NV partitions (IMEI, calibration) are only opened read-only.
- The modem's settings syncs are kept in RAM.
- Never commit device dumps or diag reports; `.gitignore` excludes them.

## License
`mi10-mdm`, `mi10-qmi` and `mi10-screen` are GPL-2.0, as their file headers state. The patches follow their upstream projects' licenses. The rest has no license chosen yet.
