# Phase 4 — the SDX55 modem

Phase 3 is done: phones join `Mi10-Hotspot`, get a `192.168.78.x` address and reach LuCI at `http://192.168.78.1`. Wi-Fi now **starts at boot**. The slow part (calibration and driver load, about 16 s) runs in the background, so it doesn't delay SSH or the screen.

> **First on-device attempt:**
> - The kernel brought up the modem's PCIe link and loaded `sbl1.mbn`, and the Sahara channel opened.
> - `mi10-mdm` then quit with "No error information". The kernel's request call returns 4 on success, and `mi10-mdm` took that for an error. Fixed.
> - Quitting mid-boot also left it stuck in the kernel, so `start` did nothing afterwards. It now tells the kernel the boot failed before exiting, which frees it.
> - Both paths are now tested against a stand-in for the kernel driver.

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

A one-shot probe then talks QMI to the modem with OpenWrt's `uqmi`, sets it online and logs what it reports.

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

## 2. Start the modem

```bash
ssh root@192.168.77.1 /etc/init.d/mi10-modem start
```

The main firmware image is 84 MB, so give it **about 2 minutes**. The `lte` line on the screen should go:
1. `modem starting...`
2. `modem up, checking the network...`
3. `registered to ...`, with the signal.

Then collect the report:

```bash
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```

Send `mi10-diag.txt` back either way. Its modem section has:
- the firmware file list and the image map;
- each image as it loaded, and the kernel's esoc and MHI messages;
- the QMI answers: firmware version, SIM state, registration, signal, and the stored APN profile;
- the QMI services the modem registered (`qrtr-lookup`).

Wi-Fi clients still have no internet after this round. That's step 4b.

**If the phone reboots or freezes:** hold Power for about 15 s if needed; it comes back in LineageOS. Before rebooting again, collect the kernel log kept from the failed boot, as in Phase 1:

```bash
adb shell 'ls /sys/fs/pstore; cat /sys/fs/pstore/console-ramoops*' | sed -E 's/((serialno|cpuid)[^= ]*)=[^ ]*/\1=<redacted>/g' > ramoops.txt
```

## Back to LineageOS

```bash
ssh root@192.168.77.1 reboot
```
