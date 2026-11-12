# Phase 1 — OpenWrt boots on the Mi 10 (from RAM)

**Goal:** boot OpenWrt on the phone with the stock LineageOS kernel, and reach it over SSH through the USB-C cable. Nothing is flashed: the image runs from RAM, and a reboot goes back to LineageOS.

## What the image contains

- **Kernel, DTB, load addresses and command line:** byte-for-byte the ones from your LineageOS `boot.img`.
- **Ramdisk:** OpenWrt 25.12.6 (`armsr/armv8` userspace) with:
  - `mi10-usb-gadget`: USB-C becomes a network link (CDC NCM). The phone is `192.168.77.1` and hands the PC an address over DHCP.
  - `mi10-panel-off`: tries to switch the screen off (backlight to 0, framebuffer blank).
  - `mi10-power`: Android's SM8250 power tuning, ported. **Installed but disabled** in this phase, so it can be tested on its own.
  - `mi10-diag`: a read-only hardware report. Serial numbers and MACs are redacted.
  - OpenWrt's iptables firewall (fw3), `dnsmasq`, `dropbear` (SSH) and the LuCI web UI.
- **Safety:** OpenWrt's `/init` sets `INITRAMFS=1`, so it never mounts the phone's storage. No formatting tools are included.
- **Already tested** in an arm64 VM (OpenWrt's own kernel, our userspace): the defaults apply, and SSH, DNS/DHCP and the web UI all come up.

## 1. Build (on your PC)

Install the tools once:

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

After about 20–40 s the PC should see a new USB network interface (named something like `enx…` or `usb0`), and NetworkManager should get an address from the phone automatically. Check with:

```bash
ip -br addr
```

If no address arrives, set one by hand (replace `enxXXXX` with the new interface):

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

If there's no USB network interface after 2 minutes, hold Power for about 15 s to get back to LineageOS. Then fetch the failed boot's kernel log, which survives the reboot in RAM (pstore):

```bash
adb root
```
```bash
adb shell 'ls /sys/fs/pstore; cat /sys/fs/pstore/console-ramoops*' > ramoops.txt
```

Send `ramoops.txt`. It ends where the OpenWrt boot stopped.

## Exit criteria

- [ ] SSH over USB works.
- [ ] `mi10-diag.txt` collected.
- [ ] Panel state noted (off, or stuck on the logo).
- [ ] Optional: `mi10-power` applied and SSH still alive.
