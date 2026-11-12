# User guide

## What it does
The phone works as a pocket 4G router.
- It boots OpenWrt from RAM and leaves the installed system untouched.
- It brings up the LTE modem and starts mobile data on its own.
- It shares the connection over Wi-Fi (`192.168.78.0/24`) and over USB (`192.168.77.0/24`).
- A status screen on the phone shows what's going on.

## Requirements
- Xiaomi Mi 10 (umi), global M2001J2G tested, with an **unlocked bootloader**. LineageOS 23.2 was installed during development.
- A PC with `adb` and `fastboot`.
- A SIM with data. Tested with a prepaid operator, LTE.

## First boot
1. Download `mi10-openwrt-boot.img` from Releases, or build it yourself (see `building.md`).
2. Put the phone into fastboot: `adb reboot bootloader`, or hold Power and Volume-down.
3. Boot it from RAM:
   ```
   fastboot boot mi10-openwrt-boot.img
   ```
4. After about 10 s the screen shows the status page. USB networking is up. Wi-Fi follows at about 25 s, and mobile data within about a minute.

Nothing is written to the phone. To go back, reboot (`ssh root@192.168.77.1 reboot`, or hold Power for about 15 s). The phone then starts its installed system.

## The status screen
| Line | Meaning |
|---|---|
| `battery` | charge, state, temperature, current |
| `usb` | `192.168.77.1/24 connected` when a PC is attached |
| `wifi` | network name and client count; `starting...` while the driver loads |
| `pass` | Wi-Fi password, release builds only (one per phone) |
| `lte` | `registered, lte, <operator>, RSRP <n> dBm` once on the network |
| `data` | the mobile IP address when connected; otherwise the latest state or error |
| `log` | the newest boot and service messages; failures in red |

## Connecting
- **Wi-Fi:** network `Mi10-Hotspot` (unless changed). Clients get `192.168.78.100`–`149`.
- **USB:** plug into a PC. It gets `192.168.77.100`–`149` over USB networking (NCM; Linux, macOS and recent Windows have drivers).
- **Web UI (LuCI):** `http://192.168.77.1` over USB, or `http://192.168.78.1` over Wi-Fi. User `root`, no password. Set one under System → Administration.
- **SSH:** `ssh root@192.168.77.1`. Your own builds authorize your `~/.ssh/*.pub` keys.

## Settings
Everything runs from RAM. **Changes made on the phone are lost at reboot.** To keep them, set them at build time (see `building.md`).
- **Wi-Fi name, password, band, channel, country:** LuCI → Network → **Wireless**. Saving restarts the access point; Wi-Fi clients reconnect. 2.4 GHz uses channels 1–13. 5 GHz uses channels 36–48 at 80 MHz, which need no radar detection.
- **APN and credentials:** LuCI → Network → Interfaces → `wan` → Edit. An empty APN uses the network's default, which worked for the operator. From a shell:
  ```
  uci set network.wan.apn='APN'; uci commit network; ifup wan
  ```
- **Restart mobile data:** `ifup wan`. **Restart Wi-Fi:** `/etc/init.d/mi10-wifi restart`.

## Troubleshooting
Collect a report and read it, or attach it to an issue after checking it for anything private:
```
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```
The diag redacts the serial number, CPU ID and MAC addresses. It covers:
- system and mounts;
- USB, display and battery;
- the QRTR services;
- the modem's boot, mobile data (wan state, session log, routes, DNS, NAT, a ping and a DNS lookup);
- Wi-Fi (driver, hostapd, clients);
- netifd interfaces with error codes;
- the kernel and service logs.

| Symptom | Look at |
|---|---|
| `data` shows `connecting FAILED ... call end reason` | wrong or missing APN: set it as above |
| `lte` stays `modem starting...` | the "modem" section of the diag: images loaded, `pon`/boot state |
| Wi-Fi clients get no address | "netifd interfaces": `lan` must be up on `wlan0` |
| `wifi failed` | the "wifi" section: firmware mount, `cnss` messages |
| phone reboots or freezes | boot back into LineageOS and save the kernel log kept from the failed boot: `adb shell cat /sys/fs/pstore/console-ramoops*` |

## Limits (current state)
- LTE only. The modem supports 5G, but enabling it is not done yet.
- No persistence: settings reset at reboot until the image is flashed (Phase 6).
- Battery tuning is not done yet (Phase 5). Expect drain similar to a phone with its screen on.
- IPv4 mobile data only.
