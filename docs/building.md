# Building, testing, releasing

## Build
Debian or Ubuntu with:
```
sudo apt install build-essential gawk rsync unzip zstd bzip2 python3 file wget perl git openssh-client
```
Then:
```
tools/build.sh <boot.img>
```
`build.sh` does the following; the output is `build/out/mi10-openwrt-boot.img` and fits the 128 MiB boot partition:
1. Downloads and checks the OpenWrt 25.12.6 ImageBuilder and toolchain.
2. Builds our C tools and the pinned, patched Linaro `qrtr` and `tqftpserv`, statically for aarch64 musl.
3. Stages `openwrt/files` and builds the root filesystem.
4. Packs it as the ramdisk of the stock boot image, keeping the kernel and command line and patching the DTB.

`tools/pull-firmware.sh` copies the phone's modem and Wi-Fi firmware (including the `modem_pr` carrier configs) to `firmware/blobs/` for local work such as a mainline port. The files are proprietary: commit them only while the repository is private.

`tools/phone-mode.sh` switches an installed phone between hotspot mode and plain LineageOS (see the user guide).

`<boot.img>` is the stock LineageOS boot image. Either:
- dump your phone's own (`tools/backup.sh`, Phase 0), or
- fetch the official one: `tools/fetch-lineage-boot.py boot.img [YYYY-MM-DD]`.

### Build settings (environment variables)
| Variable | Default | Meaning |
|---|---|---|
| `WIFI_SSID` | `Mi10-Hotspot` | network name |
| `WIFI_PSK` | random, saved in `build/wifi.conf` | password; `device` = derived per phone and shown on its screen |
| `WIFI_BAND` | `2g` | `2g` or `5g` |
| `WIFI_COUNTRY` | none (world default) | two-letter regulatory country |
| `MODEM_APN` | empty (network default) | APN; saved in `build/modem.conf` |
| `MODEM_USER`, `MODEM_PASS`, `MODEM_AUTH` | none | APN credentials, `pap`/`chap`/`both` |
| `SSH_PUBKEYS` | `~/.ssh/*.pub` | keys authorized for root; `none` to skip |
| `SSH_HOSTKEY` | fixed key in `build/` | `none`: the phone makes one each boot |
| `WORK` | `./build` | build directory |

Saved values are reused by later builds; environment variables override them.

## Tests
- `tests/run-unit.sh`: the C tools against simulated hardware (seconds; runs in CI).
- `tests/vm/run-vm.py`: QEMU scenarios for the userspace glue (see `tests/README.md`).
- `tests/archive/`: the raw bring-up scripts.

## Releases
`.github/workflows/release.yml` runs on every push and by hand. It releases `v<VERSION>` once:
1. runs the unit tests;
2. fetches the newest official LineageOS umi boot image (checksum verified);
3. builds with `WIFI_PSK=device SSH_HOSTKEY=none SSH_PUBKEYS=none`, so the image has no passwords or keys;
4. publishes the image, its SHA-256 and the package manifest.

To release, bump `VERSION` and push. The workflow can also be run by hand from the Actions tab, optionally with a LineageOS build date.
