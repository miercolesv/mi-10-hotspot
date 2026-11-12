# Mi 10 Hotspot OS — Plan (rev 2: battery first)

## Goal

Turn a Xiaomi Mi 10 (global, `umi`) into what is effectively a **4G MiFi**: a headless device that shares mobile data over Wi-Fi (and USB-C later), built for the **longest possible battery life**. No Android framework.

- SIM: a prepaid operator. **LTE only is enough**, so 5G is out of scope.
- USB tethering: wanted, but not essential.
- **Success metric:** hours of hotspot runtime on one charge in the standard test profiles (Phase 0), compared with stock Android on the same phone.

## Where the battery goes, and what the OS controls

- **The radios (LTE modem and Wi-Fi access point) use most of the power.** Their firmware is the same whatever OS runs on top, so they set the ceiling.
- The OS controls two things:
  1. **Whether the processor, memory and internal links sleep between packets.** This is kernel power management.
  2. **Policy:** Wi-Fi off when nobody is connected, LTE only, VoLTE/IMS off, only the small CPU cores, and no background wake-ups.
- (2) is where removing Android pays off. For (1), Qualcomm's vendor kernel is far ahead of mainline on this chip. On mainline, the SDX55 modem **does not survive system suspend**: on the Poco F3 port (same chip and modem), a reboot is the only fix. For a battery device that rules mainline out as the main path.

## Approach: vendor kernel + tiny Linux userspace

This is how commercial hotspots are built: Qualcomm's kernel plus a minimal embedded Linux userspace. No Android init, framework, Java or HALs.

- **Kernel:** the LineageOS SM8250 kernel (4.19, `kona` defconfig plus Xiaomi fragments). It is the same kernel the phone runs today under LineageOS 23 (Android 16). We pin its exact commit and strip it down to what the hotspot needs.
- **Userspace:** Buildroot, BusyBox init, read-only squashfs. It is not based on any distro: it is a custom firmware image, in the same family as OpenWrt-style router firmware.
- **Mainline:** parked (see the end of this file).

## Hardware (Mi 10 global)

| Block | Part | Vendor-kernel driver | Use |
|---|---|---|---|
| Modem | SDX55, external and flashless | `esoc` (mdm-4x) + MHI + `mhi_netdev`/`rmnet` | LTE data |
| Wi-Fi | QCA6390 | `cnss2` + `qcacld-3.0` (in-tree) | Access point |
| Charger / fuel gauge | PM8150B | `qpnp-smb5` + `qpnp-qg` | Charging, battery %, charge limit |
| USB-C | dwc3 + PD | gadget (NCM) | SSH for debugging, later USB tethering |
| Display | AMOLED | `msm_drm` | Kept **off** (a status screen on button press is an option for later) |
| Never loaded | ADSP, CDSP, SLPI, GPU, camera, audio, BT, NFC, haptics | – | Must confirm that none of them boot by themselves |

## Architecture

```
 SIM ─ SDX55 ─PCIe/MHI─► rmnet (wwan0) ─nftables NAT─► br-lan ─┬─► wlan0 (hostapd, qcacld)
         ▲                                                     └─► usb0  (NCM gadget, later)
         │
   modem boot helpers ─ tftp ─ qmicli/hotspotd         powerd · dnsmasq · IPv6 relay · dropbear
```

**Boot:** the stock XBL/ABL bootloaders are never touched, so fastboot always works.
- **During bring-up (Phases 1–5):** the whole OS lives in the initramfs and is started with `fastboot boot` (it runs from RAM, nothing is flashed). LineageOS stays installed, and a reboot goes back to it.
- **Final layout (decided in Phase 6):** either the OS stays entirely inside the boot image, MiFi-style, plus a small config partition, or it moves to a squashfs on `userdata`.

## Power design (MiFi behaviour)

| State | Wi-Fi | Modem | System |
|---|---|---|---|
| **Standby** (no clients for N min, default 10) | AP **off** | LTE attached, radio idle | Suspended. Wakes on the power button or a USB plug-in. |
| **Idle** (clients connected, no traffic) | AP beaconing, with qcacld power saving / wake-on-WLAN if available | Radio idle | Suspended between packets |
| **Active** | On | Connected | Awake, small cores only |

Policy settings:
- LTE-only mode, and VoLTE/IMS registration off (it keeps up its own keep-alive traffic).
- The 4 small Cortex-A55 cores only; the big cores are taken offline.
- Two Wi-Fi profiles: **eco** (2.4 GHz, 20 MHz, lower TX power) and **performance** (5 GHz, 80 MHz). Tune the DTIM interval.
- No periodic userspace wake-ups. Time is synced once per connection. Kernel autosleep is on.
- When plugged in: a charge limit (for example 80 %) through the `smb5` sysfs settings (the exact setting still has to be checked).

## Userspace (complete list)

- BusyBox init + mdev, dropbear.
- **Modem bring-up, in two stages:**
  - **Stage 1:** Qualcomm's own helpers (`mdm_helper`, `ks`, `tftp_server`). They run directly through Android's dynamic linker, from read-only copies of the stock vendor and system images. Android itself never runs: no init, no framework. This mirrors how the Poco F3 project first ran `ks`.
  - **Stage 2:** replace them with open tools (the Sahara and EFS servers from the Poco F3 reverse-engineering work, plus `tqftpserv`), so no Android code runs at all.
- `qmicli` (libqmi over QRTR) plus **hotspotd**: connect with the operator's APN, watch the link, reconnect, reset the modem as a last resort.
- `hostapd` (upstream, nl80211) and the tuned `WCNSS_qcom_cfg.ini`.
- `dnsmasq`, `nftables` (NAT in `ip`-family tables, because NAT in `inet`-family tables needs a newer kernel than 4.19), an IPv6 relay.
- **powerd:** autosleep, Wi-Fi off when idle, buttons, charge limit, thermal limits.

## Phases

### Phase 0 — Safety and baseline
**Starting point:** the bootloader is already unlocked, and the phone runs LineageOS 23 (Android 16).

- Confirm that `fastboot boot <img>` works on this bootloader. Every bring-up phase depends on it.
- **Back up every partition** using LineageOS's rooted debugging (`adb root` + `dd`), above all the modem NV partitions (`mdm1m9kefs1-3`, `modemst1/2`, `fsg`, `fsc`, `persist`). If they're lost, the IMEI and calibration are gone for good.
- Note the running kernel version (`uname -a`) so we can pin the matching `lineage-23.x` kernel commit.
- Keep copies of the `vendor`, `system` and firmware images currently on the phone, for the Stage 1 helpers, the firmware and the carrier configs. They are proprietary: the repo stores scripts that extract them, never the files.
- Record the operator's APN and the LTE bands in use (`*#*#4636#*#*`).
- **Battery baseline under LineageOS.** It uses the same kernel as our build, so the comparison isolates exactly what dropping Android's userspace gains. Same SIM, same spot, a full rundown for each profile, recording %/hour:
  - **(A)** hotspot on, no clients
  - **(B)** one idle client
  - **(C)** one client with a steady modest load
  - **(D)** screen off, airplane mode (the standby floor)

**Exit:** backups stored off the phone, and the baseline table. **These are the numbers to beat.**

### Phase 1 — Vendor kernel, minimal userspace
- Build the LineageOS SM8250 kernel for `umi`, and a Buildroot rootfs with SSH over the USB NCM gadget. Panel off, and pstore/ramoops for crash logs.
- Prove that suspend and resume work (woken by the power button), and measure the drain while suspended using the fuel gauge.

**Exit:** suspend drain close to baseline (D).

### Phase 2 — LTE modem
- Boot the modem through `esoc` with the Stage 1 helpers. QMI over QRTR with `qmicli`. operator's APN, LTE only, IMS off, `rmnet` data.
- Check that the connection survives suspend, and that incoming data wakes the system.

**Exit:** 24 hours of data with suspend enabled.

### Phase 3 — Wi-Fi access point
- `qcacld-3.0` + firmware + ini, and `hostapd`.
- **Key unknown:** can the system suspend while clients are connected (wake-on-WLAN in AP mode), and does qcacld's power saving for an AP with no clients ("Green AP") work?

**Exit:** a client stays connected across suspend cycles, with drain measured for profiles A and B.

### Phase 4 — Hotspot glue and MiFi behaviour
- NAT, DHCP/DNS, IPv6, hotspotd, Wi-Fi off when idle, buttons, the charge limit.
- USB tethering over NCM. Optional: read the operator SMS/USSD (balance, bundle expiry) over QMI.

**Exit:** cold boot to working hotspot with no manual steps.

### Phase 5 — Power tuning loop
- Measure → tune → compare with the baseline for each profile.
- Stage 2: replace the Qualcomm helpers with the open tools.

**Exit:** better than the baseline on A, B and C, with the numbers reported.

### Phase 6 — Harden and package
- Read-only root, hardware watchdog, a 7-day test.
- Reproducible build, flashing and recovery scripts.

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Vendor drivers and helpers expect Android userspace (Android properties, `cnss-daemon`, ini paths, `esoc` waiting for `mdm_helper`) | Medium | Medium | Small shims; Stage 2 open tools |
| The system can't suspend while the AP has clients, so profiles B and C are dominated by an awake processor | Medium | High | qcacld wake-on-WLAN and AP options; Wi-Fi off when idle; small cores only; report the real numbers |
| The result doesn't beat stock Android by a meaningful margin | Medium | High | Phase 0 baseline shows this early; Plan B |
| Old 4.19 kernel | Low | Low | Only LAN-facing services, a firewall, and the carrier side is behind carrier NAT |
| Losing the NV/IMEI partitions | Low | Very high | Phase 0 backups; never write to the modem NV partitions |

## Plan B

The LineageOS install already on the phone, debloated and headless, with the same policies wherever Android allows them. It uses the same kernel, so the battery gap with our build is **unknown until measured**: that is why the baseline exists.

## Parked: mainline track

The original rev-1 approach: mainline kernel plus the out-of-tree SDX55 patches from the Poco F3. It's the cleanest stack, but the modem can't survive suspend there, and mainline power management on this chip is behind. Reconsider only if mainline SDX55 suspend and resume get solved.

## Proposed repo layout
```
kernel/     defconfig fragment, patches on a pinned LineageOS branch, dts tweaks
buildroot/  external tree (packages, rootfs overlay, image recipe)
overlay/    hostapd, dnsmasq, nftables, init scripts, default config
tools/      hotspotd, powerd, modem bring-up (stage 1 wrapper → stage 2 open tools)
firmware/   extraction scripts only (no blobs committed)
docs/       hardware facts, baseline table, bring-up log, recovery guide
```
