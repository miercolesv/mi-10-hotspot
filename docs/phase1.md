# Phase 1 — OpenWrt boots on the Mi 10 (from RAM)

**Goal:** boot OpenWrt on the phone with the stock LineageOS kernel, and reach it over SSH through the USB-C cable. Nothing is flashed: the image runs from RAM, and a reboot goes back to LineageOS.

## What the image contains

- **Kernel, DTB, load addresses and command line:** byte-for-byte the ones from your LineageOS `boot.img`.
- **Ramdisk:** OpenWrt 25.12.6 (`armsr/armv8` userspace) with:
  - `mi10-usb-gadget`: USB-C becomes a network link (CDC NCM). It brings `usb0` up at `192.168.77.1` itself, so it doesn't depend on OpenWrt's network manager (`netifd`). `netifd` then adds DHCP for the PC.
  - `mi10-kmsglog` and `mi10-bootdone`: debugging aids. They copy OpenWrt's log and a short end-of-boot status into the kernel log, which survives a reboot (pstore), so a failed boot can be read back from LineageOS.
  - `mi10-panel-off`: tries to switch the screen off (backlight to 0, framebuffer blank).
  - `mi10-power`: Android's SM8250 power tuning, ported. **Installed but disabled** in this phase, so it can be tested on its own.
  - `mi10-diag`: a read-only hardware report. Serial numbers and MACs are redacted.
  - OpenWrt's iptables firewall (fw3), `dnsmasq`, `dropbear` (SSH) and the LuCI web UI.
- **Safety:** OpenWrt's `/init` sets `INITRAMFS=1`, so it never mounts the phone's storage. No formatting tools are included.
- **Already tested** in an arm64 VM (OpenWrt's own kernel, our userspace): the defaults apply, and SSH, DNS/DHCP and the web UI all come up.

## 1. Build (on your PC)

Install the tools once. On Debian or Ubuntu:

```bash
sudo apt install build-essential gawk rsync unzip zstd python3 file wget perl
```
or on Arch:
```bash
sudo pacman -S --needed base-devel gawk rsync unzip zstd python file wget perl
```

Build from the `boot.img` you dumped in Phase 0. Your `~/.ssh/*.pub` keys are added for root automatically:

```bash
tools/build.sh ~/Downloads/mi10-backup/boot.img
```

The output is `build/out/mi10-openwrt-boot.img` (about 55 MiB).

## 2. Boot it

```bash
adb reboot bootloader
```
```bash
fastboot boot build/out/mi10-openwrt-boot.img
```

The boot logo may stay on screen. That's part of what this test finds out.

## 3. Connect

Within a few seconds of booting, the PC sees a new USB network interface, named `enx02…`. That only proves the kernel and our USB script ran. Wait about **60 s** for the rest of the boot, then check:

```bash
ip -br link | grep enx
```

- `UP` with `LOWER_UP`: the link is live, and NetworkManager should have an address from the phone. Go on to SSH.
- `NO-CARRIER`: the phone hasn't brought its side (`usb0`) up. Note that, and follow "If it doesn't come up" below.

If the link is up but no address arrived, set one by hand (replace `enxXXXX` with the interface name):

```bash
sudo ip addr add 192.168.77.2/24 dev enxXXXX && sudo ip link set enxXXXX up
```

Then log in:

```bash
ssh root@192.168.77.1
```

LuCI is at http://192.168.77.1 (no password set yet).

## 4. Collect the report

```bash
ssh root@192.168.77.1 mi10-diag > mi10-diag.txt
```

Send `mi10-diag.txt` back. It shows:
- what the display, battery, thermal, modem (`esoc`/MHI) and Wi-Fi (`cnss2`) drivers expose under a non-Android userspace
- every kernel error

That's the input for Phases 3 and 4.

## 5. Optional: the power tuning

Still on SSH:

```bash
/etc/init.d/mi10-power start; cat /sys/module/lpm_levels/parameters/sleep_disabled
```

It should print `N`. Check that SSH stays responsive for a minute, then run `mi10-diag` again. If SSH dies after this, that's useful information too: reboot (step 6) and say so.

## 6. Back to LineageOS

```bash
ssh root@192.168.77.1 reboot
```

If the phone is unreachable, hold **Power for about 15 s** until it restarts. Either way it boots LineageOS, since nothing was flashed.

## If it doesn't come up

First, from the PC, save its view of the USB link:

```bash
sudo dmesg | grep -iE 'cdc_ncm|enx|usb [0-9-]+:' | tail -n 30 | sed -E 's/(SerialNumber:).*/\1 <redacted>/' > pc-usb.txt
```

Then note what the phone's screen shows. Hold **Power for about 15 s** until it restarts into LineageOS. As soon as LineageOS is up, fetch the OpenWrt boot's kernel log. It survives one reboot in RAM (pstore), so grab it before rebooting again:

```bash
adb root
```
```bash
adb shell 'ls /sys/fs/pstore; cat /sys/fs/pstore/console-ramoops*' | sed -E 's/((serialno|cpuid)[^= ]*)=[^ ]*/\1=<redacted>/g' > ramoops.txt
```

Send `ramoops.txt` and `pc-usb.txt`. The `sed` steps remove the phone's serial number. Every step of our scripts and every OpenWrt log line is in the ramoops file, prefixed `mi10:` or `owrt:`. It ends with a `mi10: boot finished` block listing interfaces and running services, or it stops where the boot stopped.

## Exit criteria

- [ ] SSH over USB works.
- [ ] `mi10-diag.txt` collected.
- [ ] Panel state noted (off, or stuck on the logo).
- [ ] Optional: `mi10-power` applied and SSH still alive.
