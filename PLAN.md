# Mi 10 5G Hotspot OS — Plan

## Goal

A single-purpose appliance: the Xiaomi Mi 10 (`umi`) boots a minimal **mainline Linux** (no Android), brings up the 5G modem, and shares the connection over Wi-Fi and USB-C. Headless, always on, always plugged in.

**Out of scope:** calls, audio, camera, GPU, sensors, Bluetooth, a display UI, and app support of any kind.

## Hardware that matters

| Block | Part | Bus | Mainline status |
|---|---|---|---|
| SoC | Snapdragon 865 (SM8250) | – | Well supported upstream (RB5, Sony and Xiaomi tablets). No `umi` DTS upstream, so we write one. |
| Modem | **SDX55M**, external and flashless | PCIe2 + MHI, 4 GPIOs, PMX55 PMIC on SPMI | **Not upstream.** Reverse-engineered and working on Poco F3 (same SoC and modem) with out-of-tree patches. |
| Wi-Fi | QCA6390 (Wi-Fi 6) | PCIe0, `ath11k` | Upstream, and AP mode is supported. Needs the board data file from the vendor firmware. |
| USB-C | dwc3 + PM8150B Type-C | – | Upstream. Device (gadget) mode works. |
| Charger / fuel gauge | PM8150B | SPMI | **Uncertain.** Control over charging current and a charge limit may not exist on mainline. |
| Display | AMOLED panel | DSI | Not needed. We only need to make sure it is **off**. |

The rows for the modem pins (GPIO 56/57/3/1), the PMIC address (SPMI SID 8) and the PCIe2 layout come from the **Poco F3**. They are *assumptions* for the Mi 10 until checked against the stock `umi` device tree.

## Target architecture

```
 SIM ─ SDX55 ──PCIe/MHI──► mhi_net + rmnet (wwan0) ──nftables NAT──► br-lan ─┬─► wlan0  (hostapd, QCA6390)
          ▲                                                                   └─► usb0   (USB NCM gadget)
          │
   sahara loader ─ EFS server ─ tqftpserv        hotspotd (QMI supervisor) · dnsmasq · IPv6 relay · dropbear · watchdog
```

**Boot chain:** stock XBL/ABL stay untouched, so fastboot always works for recovery. The `boot` partition holds an Android boot image containing the mainline kernel, the `umi` DTB and a small initramfs. The root filesystem lives on `userdata`: a read-only squashfs with a tmpfs overlay, plus a small read-write partition for config.

**Userspace (complete list):** init (OpenRC or BusyBox), the modem bring-up helpers (Sahara image loader, EFS/NV server, `tqftpserv`), `libqmi`/`qmicli`, a supervisor (`hotspotd`), `hostapd`, `dnsmasq`, an IPv6 relay (`odhcpd` or `radvd` + `ndppd`), `nftables`, `dropbear`, and an optional tiny status page.

## Key decisions (recommended)

1. **Mainline kernel, not the downstream Xiaomi 4.19.** The downstream modem path depends on `mdm_helper` and other Android vendor binaries built against Android's C library. Running them outside Android means dragging Android userspace back in. On mainline, the Poco F3 work already shows the modem reaching mission mode with live LTE data, using only Linux-native drivers and small helpers.
2. **Build on postmarketOS (Alpine) tooling, with UI set to "none".** It already packages an SM8250 mainline kernel and the Qualcomm helpers (`tqftpserv`, `libqmi`, the QRTR tools), and `pmbootstrap` handles boot images and flashing. The result is already small. Moving to Buildroot is only worth it in Phase 5 if we want the smallest possible immutable image.
3. **A small QMI supervisor instead of ModemManager.** It avoids dbus and glib and the behaviour is predictable. Its job: connect, watch the link, reconnect, reset the modem when needed, and reboot as a last resort. ModemManager stays available as a fallback if handling SIM PINs or multiple bearers gets complicated.
4. **Never suspend.** A hotspot has to stay online. On the Poco F3, mainline `s2idle` breaks the SDX55's PCIe link and only a reboot recovers it. We save power instead by capping CPU frequency and taking big cores offline.
5. **Read-only root filesystem.** The device should survive having its power pulled. Config lives on a separate small partition.

## Phases

### Phase 0 — Prep and safety (nothing is flashed until this is done)
- Unlock the bootloader (Xiaomi enforces a waiting period).
- **Back up every partition**, above all the irreplaceable ones: `mdm1m9kefs1-3` (modem NV data: IMEI and calibration), `modemst1/2`, `fsg`, `fsc` and `persist`. If these are lost, the modem loses its identity for good.
- Extract the firmware: the SDX55 images (`sbl1`, `tz`, `qdsp6sw` and others), the QCA6390 Wi-Fi firmware and board data, and the carrier configs (`mcfg_hw/sw`). These files are proprietary, so the repo stores scripts to extract them, never the files.
- Pull the stock `umi` device tree (from the kernel source or the DTB on the phone). Use it to confirm the modem GPIOs, the PMX55 SPMI address, the PCIe pins, the regulators and the keys.
- Check whether the partition layout is A-only (assumption: yes, since it has a recovery partition), the boot image header version, and whether `vbmeta` has to be disabled.
- Baseline under stock MIUI: does 5G register with your SIM, and on which bands? Record speed, temperature and power draw for later comparison.

**Exit:** verified backups stored off the phone, a firmware bundle, and a hardware facts sheet for `umi`.

### Phase 1 — Boot mainline headless
- Minimal `sm8250-xiaomi-umi.dts`: CPUs, memory, UFS, USB in device mode, PMIC keys, watchdog, ramoops. Display disabled, and the panel confirmed dark.
- USB NCM gadget, DHCP to the laptop, SSH in. Kernel logs that survive a crash through pstore and ramoops (there is no UART).

**Exit:** SSH over USB, 24 hours uptime, panel dark, logs survive a reboot.

### Phase 2 — Wi-Fi access point (separate from the modem)
- Bring up `ath11k` on QCA6390: firmware plus the converted `board-2.bin`.
- `hostapd` on 5 GHz at 80 MHz, WPA2 and WPA3-SAE, 802.11ax if AP mode allows it, and the correct regulatory country.
- Test the uplink by **sharing the laptop's internet over USB**. That way Wi-Fi gets proven while the modem doesn't exist yet.

**Exit:** several clients connected, `iperf3` numbers recorded, 24 hours stable.

### Phase 3 — 5G modem (the main body of work and the main unknown)
- Port the Poco F3 SDX55 patch set to the `umi` DTS:
  - the full set of modem-boot MHI channels (SAHARA, BL, EFS, DIAG, QMI, IPCR, IP_HW0)
  - the bandwidth-scaling handshake
  - letting MHI power-up finish while the modem is still in its bootloader stage (SBL)
  - restoring the PCI BARs after the link is retrained
  - the SPMI warm-reset driver for the PMX55
  - the modem-control GPIO driver (raise `ap2mdm_status` 150 ms after reset)
  - disabling the SLPI sensor DSP (its crashes take the modem down)
- Userspace bring-up, in this order: `tqftpserv` on QRTR instance 3, then the Sahara and EFS servers, then `mhi_pci_generic` → images loaded → mission mode → `/dev/wwan0qmi0`.
- QMI data: the raw-IP/QMAP data format, start the data session, `rmnet` on top of `mhi_hwip0`, IPv4 first, then IPv6.
- Get LTE working first, then 5G (NSA, then SA if the carrier offers it). Set band and mode preferences over QMI.

**Exit:** a public IP on `wwan0`, 5G NR registration confirmed, and a 24-hour soak test including forced reconnects and modem resets.

### Phase 4 — Hotspot glue
- NAT through `nftables`, `dnsmasq` for DHCP and DNS, IPv6 by sharing or relaying the carrier's /64, and both `wlan0` and `usb0` bridged into `br-lan`.
- `hotspotd`, with escalating recovery: reconnect → modem reset through sysfs → reboot. The hardware watchdog is fed only while the system is healthy.
- A single config file: SSID, passphrase, APN, band and mode preferences, Wi-Fi channel and country.
- The physical buttons mean something, for example: long press = reboot, vol+ = toggle Wi-Fi.
- Optional status page: signal, connection type (RAT), band, data used, clients, battery, temperatures.

**Exit:** cold boot to working hotspot with no manual steps, with a measured time-to-online.

### Phase 5 — Harden and strip down
- Cut the kernel config down to what is needed. Replace the Python helpers with small C programs (the Sahara and EFS servers).
- **Thermal policy:** kernel thermal zones and CPU caps, plus throttling the modem's throughput if it overheats.
- **Battery for 24/7 use:** a charge limit (about 60–80 %) if the charger can be controlled. If it can't, decide on a mitigation (see Risks).
- Read-only root and tests that pull the power mid-run.
- Measure image size, boot time, idle and loaded power draw, and temperature at sustained 5G throughput.

**Exit:** a 7-day soak test with no manual intervention.

### Phase 6 — Packaging
- A reproducible build from this repo: kernel patch series, config, DTS, rootfs recipe, and a firmware extraction script that reads from **your own** backup.
- A flashing script and a written recovery procedure (fastboot plus the stored backups).

## Proposed repo layout
```
kernel/     patches/ (series on a pinned stable tag), configs/umi-hotspot.config, dts/
firmware/   extract scripts only (no blobs committed)
rootfs/     pmbootstrap device/kernel packages, or a Buildroot external tree later
overlay/    hostapd, dnsmasq, nftables, init scripts, default config
tools/      sahara loader, EFS server, hotspotd
docs/       hardware facts sheet, bring-up log, recovery guide
```

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| SDX55 bring-up on `umi` differs from the Poco F3 (GPIOs, PMIC address, image IDs, timing) | Medium | High | Phase 0 facts sheet; port step by step with MHI and BL-channel logs; the Poco F3 log is the reference |
| 5G NR doesn't work on mainline even though LTE does (missing carrier MBN configs, QMI policy) | Medium | High | Serve the stock `mcfg` files through TFTP and compare with the Android baseline; agree in advance whether LTE-only is acceptable |
| No charge control on mainline, so a battery left at 100 % for months swells | Medium | High (safety) | Charger driver work; otherwise a smart plug that cycles power or a hardware workaround. Monitor temperature and voltage. **Treat as a must-fix before leaving it unattended.** |
| Limits of QCA6390 AP mode (number of clients, HE, DFS, throughput below Android's) | Medium | Medium | Measure in Phase 2; fall back to 802.11ac with 80 MHz on a non-DFS channel |
| Thermals: no Android thermal engine | Medium | Medium | Kernel thermal zones, CPU caps, modem throttling, passive airflow |
| Out-of-tree modem patches drift as the kernel moves | High | Low | Pin a stable kernel; only rebase on purpose |
| Bricking or losing NV/IMEI | Low | Very high | Phase 0 backups; never write to xbl/abl/modem NV partitions; fastboot stays available |

## Plan B
If Phase 3 stalls: **headless LineageOS** for `umi`. Strip it to the framework, telephony and Wi-Fi, start the hotspot on boot, and disable everything else. 5G, charging and thermal handling are already solved there. It is much heavier and it is Android, but it can be ready in days. **Not recommended:** the downstream kernel plus Linux userspace running Android vendor blobs, which combines the drawbacks of both approaches.

## Open questions
1. Which Mi 10 variant (global or China) and which carrier? This decides the 5G bands and the carrier configs.
2. If 5G isn't reachable on mainline in reasonable time, is a mainline LTE-only hotspot acceptable, or do we switch to Plan B?
3. USB-C output: Wi-Fi only, or USB tethering to a router or PC as well?
4. Will it run unattended for weeks on mains power? That makes the charge limit a hard requirement.
