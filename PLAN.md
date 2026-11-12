# Mi 10 Hotspot OS — Plan (rev 3: OpenWrt proof of concept)

## Goal

Turn a Xiaomi Mi 10 (global, `umi`) into what is effectively a **4G MiFi**: a headless device that shares mobile data over Wi-Fi (and USB-C later), built for the **longest possible battery life**. No Android framework.

- SIM: a prepaid operator. LTE only is enough; 5G is out of scope.
- USB tethering: wanted, but not essential.
- **Success metric:** hours of hotspot runtime on one charge in the standard test profiles, compared with LineageOS on the same phone.

## The stack

| Layer | What | Notes |
|---|---|---|
| Bootloader | Stock XBL/ABL, already unlocked | Never touched, so fastboot always works |
| Kernel | **LineageOS SM8250 4.19**, pinned at `71b13e62f057` (tip of `lineage-23.2`) | Identical to what the phone runs now (`4.19.325-cip131`). It carries the long-term 4.19 security patches from the CIP project. |
| Userspace | **OpenWrt** (current stable, `armsr/armv8` target, rootfs only) | We use OpenWrt's userspace and ignore its kernel. It gives us `netifd`, `hostapd`, `dnsmasq`, `odhcpd`, the firewall, QMI tools, the LuCI web UI and the UCI config system. |
| Vendor pieces | Wi-Fi firmware and ini, SDX55 images, carrier configs, the Stage 1 modem helpers | Pulled from the phone's own partitions, never committed to the repo |

**Why OpenWrt:** it's a ready-made router userspace, so the proof of concept is mostly integration work rather than writing networking glue. Routers never sleep, so suspend support is added by us (`powerd`, Phase 5). Phase 5 also decides, from measurements, whether to keep OpenWrt or move to a leaner Buildroot image.

## Why the vendor kernel, not mainline

- The radios use most of the battery, and the OS's job is to let the processor, memory and PCIe links sleep between packets. Qualcomm's kernel does this well on this chip; mainline doesn't yet.
- On mainline, the SDX55 modem doesn't survive suspend: on the Poco F3 port (same chip and modem), a reboot is the only fix.
- Mainline stays parked until that changes.

## Architecture

```
 SIM ─ SDX55 ─PCIe/MHI─► rmnet (wan) ─firewall NAT─► br-lan ─┬─► wlan0 (hostapd, qcacld)
         ▲                                                   └─► usb0  (NCM gadget, later)
         │
   modem boot helpers (procd service) ─ tftp ─ QMI (uqmi / qmicli / ModemManager)
   OpenWrt: procd · netifd · dnsmasq · odhcpd · dropbear · LuCI     + our powerd
```

**Boot:** during development, everything runs from RAM. The kernel, the `umi` DTB and an OpenWrt initramfs go into an Android boot image, started with `fastboot boot`. Nothing is flashed, LineageOS stays installed, and a reboot goes back to it. The final layout is decided in Phase 6.

**Debug loop with no serial port:** SSH over USB once the USB gadget works. Until then: boot the test image, reboot into LineageOS, and read the previous boot's kernel log from `/sys/fs/pstore` as root.

## Known friction: OpenWrt on a 4.19 Android kernel

| Issue | Plan |
|---|---|
| OpenWrt's current firewall (fw4) puts NAT in an nftables `inet` table. I believe that needs kernel 5.2 or later; to be confirmed in Phase 2. | Option 1: OpenWrt's older iptables firewall (fw3); the Android kernel already has iptables NAT for tethering. Option 2: enable nftables in our kernel build and add or backport `inet` NAT. |
| OpenWrt's Wi-Fi scripts assume mac80211 drivers. `qcacld` is a cfg80211 "FullMAC" driver that creates `wlan0` itself. | PoC: start `hostapd` from its own procd service and add `wlan0` to `br-lan`. Later: a small custom wireless handler. |
| The Android kernel config may lack things OpenWrt expects (devtmpfs, bridge, nftables, USB NCM gadget) | First try the **stock kernel binary as is**; rebuild only for what's missing (Phase 2) |
| The modem's QMI control may be reachable only over QRTR, not as a `/dev/cdc-wdm`-style device | Try `uqmi` on the MHI QMI pipe if the kernel exposes one; otherwise `qmicli`/ModemManager over QRTR; wire it into a netifd protocol handler |
| The Stage 1 modem helpers are Android programs | Run them through Android's dynamic linker from read-only copies of `vendor` and `system`, as a procd service. Replace them with open tools later. |

## Power design (MiFi behaviour, Phase 5)

| State | Wi-Fi | Modem | System |
|---|---|---|---|
| Standby (no clients for N min, default 10) | AP off | LTE attached, radio idle | Suspended; wakes on the power button or USB |
| Idle (clients connected, no traffic) | AP beaconing, with qcacld power saving / wake-on-WLAN if available | Radio idle | Suspended between packets |
| Active | On | Connected | Awake, small cores only |

Policy settings:
- LTE only, VoLTE/IMS off, big CPU cores offline.
- Wi-Fi profiles: eco (2.4 GHz, 20 MHz) and performance (5 GHz, 80 MHz).
- Turn off periodic wake-ups: procd's watchdog ping, NTP polling, and periodic LuCI/rpcd timers.
- A charge limit when plugged in.

## Phases

### Phase 0 — Safety and baseline
- Confirm that `fastboot boot` works by booting the phone's own boot image that way.
- Get the partition list. Back up every partition with `adb root` + `dd`, above all `mdm1m9kefs1-3`, `modemst1/2`, `fsg`, `fsc` and `persist` (IMEI and calibration; losing them can't be undone).
- Get the kernel config (`/proc/config.gz`), the stock `boot` image, and copies of `vendor`, `system` and the firmware.
- Record the operator's APN and the LTE bands in use.
- Battery baseline under LineageOS (same kernel, so it isolates what removing Android's userspace gains), as %/hour:
  - **(A)** hotspot on, no clients
  - **(B)** one idle client
  - **(C)** one client with a steady modest load
  - **(D)** screen off, airplane mode

**Exit:** backups stored off the phone, the config and images, and the baseline table.

### Phase 1 — OpenWrt boots (no kernel build)
- OpenWrt ImageBuilder (`armsr/armv8`) → rootfs → initramfs.
- Repack the **stock LineageOS kernel and DTB** with it into a boot image, and start it with `fastboot boot`.
- Panel off, USB gadget, SSH. If something's missing, the pstore logs tell us what.

**Exit:** SSH into OpenWrt on the phone.

### Phase 2 — Our own kernel build
- Build `lineage-23.2` @ `71b13e62f057` with the `kona` defconfig, the Xiaomi fragments and an OpenWrt fragment (whatever Phase 1 showed was missing, plus the firewall choice).
- `qcacld` and the other modules go into the rootfs.

**Exit:** reproducible kernel build, with Phase 1 still passing.

### Phase 3 — Wi-Fi access point
- `qcacld` + firmware + ini, `hostapd`, `br-lan`, `dnsmasq`.
- Test the uplink by sharing a laptop's internet over USB, so Wi-Fi is proven before the modem.

**Exit:** several clients connected, `iperf3` numbers recorded.

### Phase 4 — LTE modem → proof of concept complete
- The SDX55 boot helpers run as a procd service. Then QMI, the operator's APN, LTE only and IMS off. `rmnet` becomes the netifd `wan` interface.

**Exit:** Wi-Fi clients browse over LTE, starting from a cold boot with no manual steps.

### Phase 5 — Battery
- `powerd`: autosleep through the kernel's wakelocks, Wi-Fi off when idle, buttons, small cores only, charge limit.
- Remove periodic wake-ups, then measure profiles A–D against the LineageOS baseline.
- **Decide:** keep OpenWrt, or move to Buildroot if OpenWrt's idle overhead shows up in the numbers.

**Exit:** better than the baseline on A, B and C, with the numbers reported.

### Phase 6 — Harden and package
- Flash to `boot` (or decide on another final layout), with config kept on a small partition.
- USB tethering (NCM), replacing the Stage 1 helpers with open tools, the hardware watchdog, a 7-day test.
- Flashing and recovery scripts.

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| OpenWrt userspace vs the 4.19 Android kernel (firewall, Wi-Fi scripts, missing config) | High | Medium | See "Known friction" above; kernel rebuild in Phase 2 |
| Vendor drivers and helpers expect Android userspace (Android properties, `cnss-daemon`, ini paths, `esoc` waiting for `mdm_helper`) | Medium | Medium | Small shims; open tools later |
| The system can't suspend while the AP has clients | Medium | High | qcacld wake-on-WLAN and AP options; Wi-Fi off when idle; report the real numbers |
| The result doesn't beat LineageOS by a meaningful margin | Medium | High | The baseline shows this early; Plan B |
| Losing the NV/IMEI partitions | Low | Very high | Phase 0 backups; never write to the modem NV partitions |

## Plan B
The LineageOS install already on the phone, debloated and headless, with the same policies wherever Android allows them.

## Proposed repo layout
```
kernel/     defconfig fragments, patches on lineage-23.2 @ 71b13e62f057
openwrt/    ImageBuilder profile: package list, files/ overlay (UCI defaults, init scripts)
tools/      powerd, modem bring-up wrapper, boot image packing, backup scripts
firmware/   extraction scripts only (no blobs committed)
docs/       hardware facts, baseline table, bring-up log, recovery guide
```
