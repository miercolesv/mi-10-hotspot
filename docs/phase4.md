# Phase 4 — the SDX55 modem

Phase 3 is done: phones join `Mi10-Hotspot`, get a `192.168.78.x` address and reach LuCI at `http://192.168.78.1`. Wi-Fi now **starts at boot**. The slow part (calibration and driver load, about 16 s) runs in the background, so it doesn't delay SSH or the screen.

> **First on-device attempt:**
> - The kernel brought up the modem's PCIe link and loaded `sbl1.mbn`, and the Sahara channel opened.
> - `mi10-mdm` then quit with "No error information". The kernel's request call returns 4 on success, and `mi10-mdm` took that for an error. Fixed.
> - Quitting mid-boot also left it stuck in the kernel, so `start` did nothing afterwards. It now tells the kernel the boot failed before exiting, which frees it.
> - Both paths are now tested against a stand-in for the kernel driver.

> **Second attempt: the modem boots.**
> - All 12 images loaded in 4.4 s. The modem confirmed its boot and opened its mission-mode channels, and `rmnet_mhi0` appeared.
> - It synced its settings into RAM and fetched its carrier configs over TFTP.
> - Its SIM, network and data services never showed up. Our QRTR name service (`qrtr-ns`) rejected them as "spoofed". The SDX55 is two processors: its main DSP (QRTR node 3) announces services through its apps processor (node 2), and `qrtr-ns` only accepted announcements from the node that hosts the service. The kernel's own name service has no such rule. It is patched (`src/qrtr/`).
> - `uqmi` got no answer on the QMI0 channel either. Android talks QMI over QRTR, so the probe now uses `mi10-qmi` (`src/mi10-qmi/`), a small QMI-over-QRTR tool. It also tries QMI0 once more with DTR raised.
> - "network: unknown" on the screen was the probe giving up after every request had failed.

> **Third attempt: registered on the network** (LTE, SIM ready, no PIN). The modem's services all register now (about 45, on node 3). The stored APN profile is empty. The data endpoint (PCIe, interface 4) answers, set to raw IP without aggregation. QMUX on QMI0 stays silent even with DTR, so QRTR is the transport. 4b is below.

> **Fourth attempt: mobile data works.** `wan` came up by itself with an empty APN, and a PC on USB browses over LTE. Wi-Fi clients got no address: on some boots netifd's first try at `wlan0` fails while the driver is still starting, and it doesn't retry, so `lan` stays down. `wifi-up` now brings `lan` up once hostapd is running. Wi-Fi settings are now in LuCI, under **Network → Wireless**.

Phase 4 is split in two:
- **4a (this round):** boot the modem, put it online, and see what it reports: SIM, network, signal, and the APN it kept from Android.
- **4b (next round):** the data session (QMI data format, APN, `rmnet`), plus NAT to Wi-Fi and USB.

## How the modem boots without Android

The kernel's esoc and MHI drivers do the hardware work: power, reset lines, the PCIe link, and loading the first-stage loader `sbl1.mbn`. Android adds three userspace programs. We replace each one:

| Android | Here | What it does |
|---|---|---|
| `mdm_helper` + `ks` | `mi10-mdm` (ours, `src/mi10-mdm/`) | Powers the modem up through the esoc driver. Brings up its PCIe link, which this board leaves off at boot. Sends the boot images it asks for (the Sahara protocol). Confirms the boot to the kernel. |
| `ks` (EFS sync) | `mi10-mdm` | Receives the copies of its settings (EFS) the modem sends back from time to time, and keeps them **in RAM** |
| `tftp_server` | `tqftpserv` (Linaro, patched for this kernel) | Serves the files the modem fetches while it starts, such as carrier configs |

A one-shot probe then talks QMI to the modem over QRTR with `mi10-qmi` (ours), sets it online and logs what it reports. `mi10-qmi` reads; apart from `online`, it changes nothing. It never asks for the IMEI, IMSI or SIM number, and from the stored APN profile it shows only the APN name.

**Safety:**
- The boot images come from `image/sdx55m/` on the `modem` partition, which is mounted read-only.
- The modem's NV data (IMEI, calibration) comes from `mdm1m9kefs1-3`. Those partitions are opened read-only.
- **Nothing is written to the phone's storage.**
- If the modem crashes, only the modem restarts, not the phone (restart level `related`, as on Android).
- If it fails to boot, it is powered off and retried twice.

The image list follows the boot log of the same modem on a POCO F3 port. If this phone's firmware asks for an image the list doesn't cover, the log names it.

## 1. Build and boot

```bash
git pull && tools/build.sh ~/Downloads/mi10-backup/boot.img
```
```bash
adb reboot bootloader
```
```bash
fastboot boot build/out/mi10-openwrt-boot.img
```

Check that Wi-Fi came up by itself: `Mi10-Hotspot` should appear about 30 s after the screen does.

## 2. Mobile data

The modem now starts at boot, and mobile data is the router's `wan` interface:
- `mi10-qmi connect` sets the modem's data channel to QMAP, binds it to mux 1, starts the session and holds it.
- An `rmnet` link, `wwan0`, carries the traffic.
- netifd gets the address, route and DNS. The default firewall masquerades `lan` (Wi-Fi) and `usb` out of `wan`.
- If the session drops, it reconnects, waiting longer between tries, up to 2 minutes.

After booting, the screen should show:
1. `lte` going from `modem starting...` to `registered, lte, the operator, ...` (about a minute);
2. `data` going from `connecting (APN 'network default')` to `data  10.x.x.x/nn`.

Then browse from a phone on `Mi10-Hotspot`, or from the PC over USB.

**Wi-Fi name and password:** LuCI → **Network → Wireless** (`http://192.168.77.1` over USB, or `http://192.168.78.1` over Wi-Fi). Saving restarts the access point: devices on Wi-Fi drop for a few seconds and reconnect with the new settings. Changes last until the phone reboots; to keep them, build with `WIFI_SSID`, `WIFI_PSK`, `WIFI_BAND` and `WIFI_COUNTRY`.

**APN:** the modem had no APN stored, so the first try uses none. On LTE the network then usually picks its default. If `data` shows `connecting FAILED ... call end reason ...`, take the APN from LineageOS: **Settings → Network & internet → SIMs → Access Point Names**, the selected entry. Then try it on the phone (RAM only, gone after a reboot):

```bash
ssh root@192.168.77.1 "uci set network.wan.apn='APN-HERE'; uci commit network; ifup wan"
```

To keep it, build with it. It's saved in `build/modem.conf` for later builds:

```bash
MODEM_APN='APN-HERE' tools/build.sh ~/Downloads/mi10-backup/boot.img
```

If it needs a username and password, add `MODEM_USER=... MODEM_PASS=...`.

Either way, send the report:

```bash
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```

Its "mobile data" section has `wan`'s state, the session log (including why a call was refused), routes, DNS and NAT. When connected, it also has a 3-packet ping to 1.1.1.1 and a DNS lookup.

**If the phone reboots or freezes:** hold Power for about 15 s if needed; it comes back in LineageOS. Before rebooting again, collect the kernel log kept from the failed boot, as in Phase 1:

```bash
adb shell 'ls /sys/fs/pstore; cat /sys/fs/pstore/console-ramoops*' | sed -E 's/((serialno|cpuid)[^= ]*)=[^ ]*/\1=<redacted>/g' > ramoops.txt
```

## Back to LineageOS

```bash
ssh root@192.168.77.1 reboot
```
