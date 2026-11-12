# Phase 3 — Wi-Fi access point, and a first battery number

> **Done:** clients connect, get DHCP and reach LuCI. Wi-Fi now starts at boot (`/usr/libexec/mi10/wifi-up`, run in the background by `mi10-wifi`). Next: `docs/phase4.md`.

> **Update after the first on-device attempt.** The firmware loaded from the `modem` partition, and the Wi-Fi chip reached "mission mode". The driver then timed out waiting for the firmware's "FW ready" message.
>
> **Cause:** this 4.19 kernel has no built-in QRTR name service, the lookup service that Qualcomm's on-chip messaging relies on. Android runs one in userspace (`/vendor/bin/qrtr-ns`). Without it, the driver's control channel to the firmware never connects.
>
> **Fix:** `build.sh` now cross-compiles Linaro's open-source `qrtr-ns` (and `qrtr-lookup`, for debugging) with the OpenWrt toolchain, and `mi10-qrtr-ns` starts it at boot.
>
> **Second attempt.** With `qrtr-ns` running, the driver reached the firmware's control service and sent its capabilities. Then the firmware went silent. Two more Android-only steps were missing:
> - **The second-client flag.** The stock device tree marks the Wi-Fi node `cnss-daemon-support`, so the driver tells the firmware to expect a second client: Android's userspace `cnss-daemon`. The firmware waits for it indefinitely. `build.sh` now removes that one property from our copy of the device tree (`tools/dtb-drop-prop.py`). Nothing else changes: `dtc` shows a one-line difference per variant, and the kernel is byte-identical. The mainline driver for this chip always declares a single client.
> - **Calibration.** Android writes `fs_ready=1` during boot, which runs the firmware's cold boot calibration before the driver loads. `mi10-wifi` now does the same.
>
> **Third attempt: the access point is up.** Clients associated, then dropped after about 4 s without a "wrong password" error: the WPA handshake was timing out. `netifd` never managed to create `br-lan` on this kernel. `hostapd` (with `bridge=br-lan`) created a bare one, which stayed down, and read the handshake replies from it. The fix: no bridge. `wlan0` itself is the `lan` interface (192.168.78.1, DHCP .100–.149), and USB stays a separate subnet. `dnsmasq` is also told not to probe for another DHCP server first (`force`), which in testing made it refuse to serve.
>
> Also, the firmware lives under `image/qca6390/` on this board, which is why the first "firmware present" line was empty.
>
> **SSH:** the image now has a fixed SSH host key, generated once per build directory, so ssh stops warning about a changed key after every boot. Run `ssh-keygen -R 192.168.77.1` once to forget the old entry.

Phase 1 is done: OpenWrt boots on the stock kernel in about 9 s, and SSH over USB works.

This round adds:
- **The Wi-Fi access point** (`mi10-wifi`). It starts at boot.
- **Power tuning on at boot** (`mi10-power`). The first report showed all eight cores locked at full clock with the `performance` governor, and the deep sleep states off.
- **A battery-drain logger** (`mi10-powerlog`).

## How Wi-Fi is brought up

`mi10-wifi` does the same steps LineageOS does, without Android:

1. It mounts the phone's `modem` partition **read-only** at `/vendor/firmware_mnt` (Android's own mount point) and points the kernel's firmware loader at `image/` there. That's where the Wi-Fi firmware lives (`amss20.bin`, `m3.bin`, `bd_*.elf`, `regdb.bin`). This is the first time the image touches the phone's storage, and it only reads.
2. It writes `wlan_mac.bin` to RAM, with stable addresses derived from the serial number. The `persist` partition isn't used.
3. It loads the driver as Android's Wi-Fi HAL does: `echo ON > /dev/wlan`.
4. It runs `hostapd` on `wlan0`, with no bridge: `wlan0` itself is 192.168.78.1. Clients get `192.168.78.x`, and LuCI is at `http://192.168.78.1`. There's no internet yet; that needs the modem (Phase 4).

The driver config is the stock `WCNSS_qcom_cfg.ini` from LineageOS, unchanged for this first bring-up.

## The screen

The phone's display now shows a live status page, `mi10-display` (see `src/mi10-screen/`):
- battery, USB link, Wi-Fi state
- our boot and service log, with failures in red

It refreshes only when something changes. The **power button** toggles the screen, and the volume keys wake it. Brightness and an auto-off timeout can be set in `/etc/mi10/display.conf` (`BRIGHTNESS=30`, `TIMEOUT=0`).

If the screen stays on the boot logo, the display path didn't come up. `logread | grep mi10-screen` (also included in the kernel log copy kept in pstore) says why.

## 1. Build and boot

```bash
git pull && tools/build.sh ~/Downloads/mi10-backup/boot.img
```

The build prints the Wi-Fi name and password. The defaults are `Mi10-Hotspot` on 2.4 GHz with country `XX`; to change them, set `WIFI_SSID`, `WIFI_PSK`, `WIFI_BAND=5g` or `WIFI_COUNTRY` before building. On the phone, LuCI's **Network → Wireless** changes them until the next reboot.

```bash
adb reboot bootloader
```
```bash
fastboot boot build/out/mi10-openwrt-boot.img
```

## 2. Check Wi-Fi

Wi-Fi starts by itself about 30 s after boot. Join `Mi10-Hotspot` from another device and open `http://192.168.78.1`. If it doesn't appear, send the report:

```bash
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```

Its Wi-Fi section lists the firmware the driver found, whether `wlan0` and `hostapd` came up, and the driver's kernel messages.

## 3. First battery number (optional, about 25 min)

This measures drain with the system awake but idle. It doesn't suspend yet; automatic sleep comes in Phase 5.

```bash
ssh root@192.168.77.1 'mi10-powerlog start 10'
```

Unplug the USB cable for **10 minutes** (SSH drops; logging continues in RAM). Plug it back in, then:

```bash
ssh root@192.168.77.1 'mi10-powerlog stop; mi10-powerlog report; cat /tmp/powerlog.csv' > powerlog-wifi-off.txt
```

Repeat with Wi-Fi running and no clients connected, saving to `powerlog-wifi-on.txt`. For the Wi-Fi-off number, run `/etc/init.d/mi10-wifi stop` first.

## Back to LineageOS

```bash
ssh root@192.168.77.1 reboot
```
