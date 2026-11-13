# User guide

This guide assumes you've never booted a custom image on a phone before. If you have, skip to [Boot it](#boot-it).

## What you get

The phone becomes a small 4G router:
- **Mobile data** comes from the SIM in the phone.
- It's shared over **Wi-Fi** (network `Mi10-Hotspot`) and over a **USB cable** to a computer.
- The phone's **screen** shows the status: signal, data connection, connected devices, battery.
- You change settings in a **web page** (LuCI) from any connected device.

It runs entirely in the phone's memory. **Nothing on the phone is changed.** When you restart the phone, it's back to normal, with your system, apps and files untouched.

## A few words you'll see

| Word | Meaning |
|---|---|
| **Bootloader** | The small program that starts the phone. It must be "unlocked" to run anything that isn't Xiaomi's own system. |
| **Fastboot** | A special mode of the bootloader. A computer can send the phone an image to start from in this mode. |
| **adb / fastboot tools** | Small command-line programs from Google that talk to the phone over USB. |
| **Image** (`mi10-openwrt-boot.img`) | The file you download from this project's Releases page. |
| **OpenWrt** | A Linux system made for routers. This project runs it on the phone. |
| **LuCI** | OpenWrt's settings web page. |
| **APN** | A setting some mobile operators need for data. Most work without it. |

## What you need

- A **Xiaomi Mi 10** (codename *umi*). It was tested on the global model M2001J2G. Other Mi 10 variants may work but haven't been tried. **The Mi 10 Pro, Lite and others are different phones and won't work.**
- An **unlocked bootloader**. Unlocking is done with Xiaomi's official process and tool. It erases the phone, and Xiaomi may make you wait before it allows it. Follow Xiaomi's instructions, or the LineageOS install guide for umi.
- A computer (Windows, macOS or Linux) with Google's **platform tools** (`adb` and `fastboot`).
- A **USB cable** that carries data, not just charging.
- A **SIM card** with mobile data, inserted in the phone.

Development used a phone running LineageOS 23.2. The image brings its own kernel, so in principle the installed system doesn't matter, but only LineageOS has been tried.

## Install adb and fastboot

- **Linux (Debian, Ubuntu):** `sudo apt install adb fastboot`
- **macOS (with Homebrew):** `brew install android-platform-tools`
- **Windows:** download "SDK Platform-Tools" from Google's Android developer site and unzip it. Open a terminal in that folder. On Windows the commands are `.\adb` and `.\fastboot`.

To check, run `fastboot --version`.

## Boot it

1. **Download** `mi10-openwrt-boot.img` from the Releases page. It's about 56 MB.
2. **Put the phone in fastboot mode.** Either:
   - turn it off, then hold **Power + Volume down** until the fastboot screen appears; or
   - with USB debugging on in Android, run `adb reboot bootloader`.
3. **Connect the phone** to the computer with the USB cable.
4. **Check that the computer sees it:**
   ```
   fastboot devices
   ```
   One line with a serial number should appear. If nothing appears, see [Troubleshooting](#troubleshooting).
5. **Start the image:**
   ```
   fastboot boot mi10-openwrt-boot.img
   ```
   Use `fastboot boot`, **not** `fastboot flash`. `boot` only loads the image into memory; `flash` would write it to the phone.
6. **Wait.** The timing is roughly:
   - ~10 s: the status screen appears, and USB networking works.
   - ~25 s: the Wi-Fi network appears.
   - under a minute: the mobile data connection is up (the `data` line turns green).

## Connect to it

**Over Wi-Fi.** Look for the network `Mi10-Hotspot`. The password is shown on the phone's screen, on the `pass` line. With release images, each phone has its own password. If you built the image yourself, it's the one the build printed.

**Over USB.** Leave the cable plugged in. The computer gets a new network connection with an address like `192.168.77.1xx`. Linux and macOS need nothing extra. Windows 10 and 11 include the driver (USB NCM).

**Settings page.** Open a browser on a connected device:
- `http://192.168.78.1` from Wi-Fi
- `http://192.168.77.1` from USB

Log in as `root` with an empty password. **Set a password** under System → Administration, because anyone on your Wi-Fi could otherwise reach the settings.

**Command line (optional).** `ssh root@192.168.77.1`

## The status screen

<img src="img/status-screen.png" width="300" alt="Status screen">

| Line | What it tells you |
|---|---|
| `battery` | charge, charging or not, temperature, current |
| `usb` | green when a computer is connected |
| `wifi` | network name and how many devices are connected |
| `pass` | the Wi-Fi password (release images) |
| `lte` | yellow while the modem starts; green with the operator and signal strength once registered |
| `data` | green with the mobile IP address when connected; red with the reason if it failed |
| `log` | the latest events; errors in red |

Signal strength is shown as RSRP. Around -80 dBm is very good, -100 dBm is fine, and below about -115 dBm is weak.

## Changing settings

> Everything runs from memory, so **settings changed on the phone are lost when it restarts.** To keep them, build your own image with them (see [building.md](building.md)).

**Wi-Fi name, password, band and channel:** Network → **Wireless**. Press *Save & Apply*. The Wi-Fi restarts, and devices reconnect after a few seconds (with the new password, if you changed it).
- *2.4 GHz* reaches further and uses less battery.
- *5 GHz* is faster when you're close.
- *Country code*: set the two-letter code of the country you're in. That allows all the channels permitted there. Left empty, the driver uses a conservative worldwide setting.

**APN (only if data doesn't connect):** Network → Interfaces → `wan` → Edit. Enter the APN your operator publishes, plus a username and password only if they give you one. *Save & Apply*.

## Install on the phone (no cable needed)

`fastboot boot` starts the hotspot once; after a restart the phone is back to normal. To have the phone **start as the hotspot by itself** and still switch to LineageOS with a key press, two partitions change:

| Partition | Normally | Hotspot mode |
|---|---|---|
| `boot` | LineageOS | **the hotspot** (starts on every power-on) |
| `recovery` | LineageOS recovery | **LineageOS's `boot.img`**, so "recovery" starts LineageOS |

Nothing else on the phone is touched. In particular the bootloader and **fastboot are never touched**, so you can always go back from a PC.

### Switching modes (from a PC, phone in fastboot mode)

Get LineageOS's images for the build you have installed. These fetch the newest official build; add a date such as `2026-11-08` to fetch an older one:
```
tools/fetch-lineage-boot.py boot.img
tools/fetch-lineage-boot.py recovery.img "" recovery.img
```
**Hotspot mode:**
```
tools/phone-mode.sh hotspot mi10-openwrt-boot.img boot.img
```
**Back to plain LineageOS** (the stock layout, with its recovery):
```
tools/phone-mode.sh lineage boot.img recovery.img
```
The script checks that the phone is a Mi 10, that both files are boot images and that they differ. It writes only `boot` and `recovery`, then restarts the phone.

### In hotspot mode
- **Hotspot → LineageOS:** hold **Volume down for 5 seconds**. The screen says "Rebooting into LineageOS...". Or run `ssh root@192.168.77.1 mi10-boot-lineage`.
- **From power-off → LineageOS:** hold **Power + Volume up**.
- **LineageOS → hotspot:** restart the phone.
- **Fastboot:** hold **Power + Volume down** from power-off, as always.

`mi10-boot-lineage` first checks that `recovery` holds a boot image other than the hotspot. If it doesn't, it says why on the screen and stays put.

### LineageOS updates
On this phone (no A/B slots), LineageOS updates install **through its recovery**. In hotspot mode that recovery isn't there, so an update can't install. The updater's reboot just lands in LineageOS again, and nothing breaks. To update:
1. Switch back: `tools/phone-mode.sh lineage boot.img recovery.img`
2. Update LineageOS as usual, from its Updater or by sideloading.
3. Fetch the **new** build's `boot.img` (`tools/fetch-lineage-boot.py boot.img`) and switch to hotspot mode again with it.

Using the new build's `boot.img` matters: an old LineageOS kernel with a newer system may not start.

### If something goes wrong
Hold **Power + Volume down** for fastboot, then run `tools/phone-mode.sh lineage boot.img recovery.img`. That's exactly the stock layout again. Never flash anything to `modem`, `mdm1m9kefs*`, `persist`, `fsg` or `modemst*`: they hold the IMEI and calibration.

Settings changed on the phone still last only until restart; build them into the image (see [building.md](building.md)).

This setup hasn't been tested on a phone yet. It relies on standard behaviour: the bootloader starts `recovery` on Power + Volume up or on a reboot with reason `recovery`, and LineageOS's boot image starts the normal system wherever it's loaded from. Keep the `lineage` command at hand the first time.

## Going back to normal

Restart the phone: hold **Power** for about 15 seconds, or run `ssh root@192.168.77.1 reboot`. It starts your normal system, unchanged.

## Troubleshooting

| Problem | What to try |
|---|---|
| `fastboot devices` shows nothing | Try another cable or USB port; on Linux, try with `sudo`; on Windows, install a fastboot driver for the phone |
| `fastboot boot` fails with an error about the bootloader | The bootloader isn't unlocked |
| The screen stays black | Wait 30 s; if still black, the computer may still reach it over USB; try `ssh root@192.168.77.1` |
| `lte` stays yellow | Check the SIM is inserted and has service; wait a minute |
| `data` is red with "call end reason" | Your operator needs an APN: set it as above |
| Wi-Fi network doesn't appear | Check the `wifi` line and the red log lines |
| Wi-Fi connects but no internet | Check that `data` is green; if Wi-Fi devices get no address, restart Wi-Fi: `ssh root@192.168.77.1 /etc/init.d/mi10-wifi restart` |
| The phone restarts by itself | It returned to your normal system; report it (below) |

**Getting a report.** With the phone connected over USB:
```
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```
This creates `mi10-diag.txt` with everything needed to find the problem. Serial numbers and MAC addresses are hidden automatically. Read through it before sharing anyway: it contains your mobile IP address and operator.

If the phone crashed and restarted into your normal system, the log of the failed start is kept in memory until the next restart. Collect it with:
```
adb shell cat /sys/fs/pstore/console-ramoops*
```

## Questions

**Can this damage my phone?** The image doesn't write to the phone's storage. Every partition it reads is opened read-only, including the modem's IMEI and calibration data. The usual risk is in unlocking the bootloader, which is Xiaomi's process.

**Does it work without a SIM?** Wi-Fi and USB work, but there's no internet.

**5G?** Not yet. The modem supports it, but it's LTE only for now.

**How long does the battery last?** It hasn't been measured or tuned yet. That's the next step of the project.

**Can I install it permanently?** Yes, see [Install on the phone](#install-on-the-phone-no-cable-needed). LineageOS stays one key press away.
