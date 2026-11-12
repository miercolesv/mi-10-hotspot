# Phase 3 — Wi-Fi access point, and a first battery number

Phase 1 is done: OpenWrt boots on the stock kernel in about 9 s, and SSH over USB works.

This round adds:
- **The Wi-Fi access point** (`mi10-wifi`). It's started by hand for now.
- **Power tuning on at boot** (`mi10-power`). The first report showed all eight cores locked at full clock with the `performance` governor, and the deep sleep states off.
- **A battery-drain logger** (`mi10-powerlog`).

## How Wi-Fi is brought up

`/etc/init.d/mi10-wifi start` does the same steps LineageOS does, without Android:

1. It mounts the phone's `modem` partition **read-only** at `/vendor/firmware_mnt` (Android's own mount point) and points the kernel's firmware loader at `image/` there. That's where the Wi-Fi firmware lives (`amss20.bin`, `m3.bin`, `bd_*.elf`, `regdb.bin`). This is the first time the image touches the phone's storage, and it only reads.
2. It writes `wlan_mac.bin` to RAM, with stable addresses derived from the serial number. The `persist` partition isn't used.
3. It loads the driver as Android's Wi-Fi HAL does: `echo ON > /dev/wlan`.
4. It runs `hostapd` on `wlan0`, bridged into `br-lan`. Clients get `192.168.78.x`, and LuCI is at `http://192.168.78.1`. There's no internet yet; that needs the modem (Phase 4).

The driver config is the stock `WCNSS_qcom_cfg.ini` from LineageOS, unchanged for this first bring-up.

## 1. Build and boot

```bash
git pull && tools/build.sh ~/Downloads/mi10-backup/boot.img
```

The build prints the Wi-Fi name and password. The defaults are `Mi10-Hotspot` on 2.4 GHz with country `XX`; to change them, set `WIFI_SSID`, `WIFI_PSK`, `WIFI_BAND=5g` or `WIFI_COUNTRY` before building.

```bash
adb reboot bootloader
```
```bash
fastboot boot build/out/mi10-openwrt-boot.img
```

## 2. Start Wi-Fi

```bash
ssh root@192.168.77.1 '/etc/init.d/mi10-wifi start; sleep 40; mi10-diag' > mi10-diag.txt
```

Then try to join `Mi10-Hotspot` from another device, and open `http://192.168.78.1`. Send `mi10-diag.txt` back either way. Its Wi-Fi section lists the firmware the driver found, whether `wlan0` and `hostapd` came up, and the driver's kernel messages.

## 3. First battery number (optional, about 25 min)

This measures drain with the system awake but idle. It doesn't suspend yet; automatic sleep comes in Phase 5.

```bash
ssh root@192.168.77.1 'mi10-powerlog start 10'
```

Unplug the USB cable for **10 minutes** (SSH drops; logging continues in RAM). Plug it back in, then:

```bash
ssh root@192.168.77.1 'mi10-powerlog stop; mi10-powerlog report; cat /tmp/powerlog.csv' > powerlog-wifi-off.txt
```

If Wi-Fi came up in step 2, repeat with it running and no clients connected, saving to `powerlog-wifi-on.txt`. Run `/etc/init.d/mi10-wifi stop` first if you want the Wi-Fi-off number from the same boot.

## Back to LineageOS

```bash
ssh root@192.168.77.1 reboot
```
