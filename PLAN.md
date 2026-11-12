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

## Confirmed device facts (Phase 0)

- **Partitions:** A-only (no `_a`/`_b`), with a separate `recovery`. `system` and `vendor` live inside `super` (dynamic partitions).
- **Boot:** `boot` is 128 MiB, uses boot image header v2, and holds the kernel and DTB; `dtbo` is a separate partition that the bootloader applies. **`fastboot boot` works.**
- **Modem NV (back up, never write):** `mdm1m9kefs1/2/3`, `mdm1m9kefsc`, `modemst1/2`, `fsg`, `fsc`, `persist`/`persistbak`, `mdmddr`.
- **Firmware:** the `modem` partition (a FAT image holding the SDX55 images under `image/sdx55m/`) can be mounted read-only in place, no copying needed. The Wi-Fi firmware and `WCNSS_qcom_cfg.ini` are in `vendor`.
- **Stock kernel config** (`kona-perf_defconfig` + `debugfs.config` + `xiaomi/sm8250-common.config`):
  - **Already present:**
    - initramfs support and `/proc/config.gz`
    - USB gadgets through configfs, including **NCM** (SSH over USB)
    - **pstore/ramoops**, so crash logs can be read back from LineageOS
    - **iptables NAT + MASQUERADE**, and **bridging**
    - wakelocks
    - the whole modem stack built in: `ESOC_MDM_4x`, `MHI_BUS`, `MHI_UCI`, `MHI_NETDEV`, `QRTR_MHI`, `RMNET`
    - the Wi-Fi stack built in: `CNSS2`, `QCA_CLD_WLAN`
  - **Missing:**
    - nftables, so OpenWrt's current firewall (fw4) won't work and the PoC uses fw3/iptables
    - devtmpfs, which procd can probably do without (to confirm in Phase 1)
    - `PM_AUTOSLEEP`, so suspend is driven from userspace, as Android does it
- **Power-saving catch:** the kernel command line boots with `lpm_levels.sleep_disabled=1`. Android's `init.qcom.post_boot.sh` (the `kona` section) turns the deep sleep states back on later, and also sets the CPU, L3 cache and memory-bus scaling and UFS clock gating. **Our image has to carry an equivalent script, or the chip never reaches deep sleep.**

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
| The stock kernel has no nftables, so fw4 can't run. Its `inet`-family NAT also needs a newer kernel than 4.19 (I believe 5.2). | **PoC:** OpenWrt's iptables firewall (fw3); the stock kernel's iptables NAT is already there. **Later, only if needed:** enable nftables in our own kernel build. |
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
- **First, a port of Android's `kona` post-boot power script:** turn the deep sleep states back on (`sleep_disabled=0`), the CPU frequency governors, the L3/DDR memory-latency and bus scaling governors, and UFS clock gating.
- Suspend works the way Android's does: a loop on `/sys/power/wakeup_count` plus kernel wakelocks.
- LTE only, VoLTE/IMS off, big CPU cores offline.
- Wi-Fi profiles: eco (2.4 GHz, 20 MHz) and performance (5 GHz, 80 MHz).
- Turn off periodic wake-ups: procd's watchdog ping, NTP polling, and periodic LuCI/rpcd timers.
- A charge limit when plugged in.

## Phases

### Phase 0 — Safety and baseline
- ~~Confirm that `fastboot boot` works.~~ Done.
- ~~Get the partition list and the kernel config.~~ Done (see the facts above).
- ~~Get the stock `boot` image.~~ Done.
- ~~**Back up every partition except `userdata` and `super`.**~~ Done, and the critical partitions' hashes match the phone. `modemst1/2` and `fsg` are 2 MiB of zeros, which is expected because the SoC has no built-in modem. The SDX55's real data is in `mdm1m9kefs1-3`. The process is repeatable with `tools/backup.sh`.
- Copy `vendor`, `system` and the firmware (needed from Phase 3 on).
- Record the operator's APN and the LTE bands in use.
- Battery baseline under LineageOS (same kernel, so it isolates what removing Android's userspace gains), as %/hour:
  - **(A)** hotspot on, no clients
  - **(B)** one idle client
  - **(C)** one client with a steady modest load
  - **(D)** screen off, airplane mode

**Exit:** backups stored off the phone, the config and images, and the baseline table.

### Phase 1 — OpenWrt boots (no kernel build) — **done**
**Result on the phone:** OpenWrt reaches all services about 9 s after the kernel starts, with SSH and DHCP over USB NCM and LuCI up.

First report:
- **Battery:** the fuel gauge's learned capacity is 3,278 mAh against 4,780 design (about 69 %). That's the gauge's own estimate, but it means the battery is worn.
- **CPUs:** all eight cores ran the `performance` governor at maximum clock until `mi10-power` was enabled at boot.
- **Charging:** `battery/input_suspend` exists, so a charge limit can be implemented.
- **Wi-Fi:** `cnss2` already enumerates the QCA6390 on PCIe0 at boot, and qcacld exposes `/dev/wlan` (loaded with `ON`).
- **Modem:** `esoc0` (SDX55M over PCIe) is registered, but the modem is not powered until userspace boots it (Phase 4).

Build details:
- `tools/build.sh <stock boot.img>`: the OpenWrt 25.12.6 ImageBuilder (`armsr/armv8`) builds the rootfs, `tools/mkinitramfs.py` turns it into the initramfs, and `tools/bootimg.py` repacks the **stock kernel and DTB** with it. Start it with `fastboot boot`.
- Panel off, USB NCM gadget at 192.168.77.1, SSH and LuCI. `mi10-diag` gathers the hardware report. If the boot fails, the pstore logs tell us why.
- **Verified here:**
  - The repack is byte-identical to the stock image apart from the ramdisk.
  - The userspace boots in an arm64 VM: the defaults apply, and SSH, DNS/DHCP and the web UI come up.
  - The diag report is redacted.
- Steps: `docs/phase1.md`.

**Exit:** SSH into OpenWrt on the phone.

### Phase 2 — Our own kernel build (deferred until something needs it)
- The stock kernel binary already covers the PoC: the Wi-Fi and modem drivers are built in, and so are NAT, bridging and the USB gadget.
- Build `lineage-23.2` @ `71b13e62f057` (`kona-perf_defconfig` + `debugfs.config` + `xiaomi/sm8250-common.config` + our fragment) only when we need something else: devtmpfs, nftables, or stripping drivers for power or size.

**Exit:** reproducible kernel build, with Phase 1 still passing.

### Phase 3 — Wi-Fi access point — **built, waiting for the on-device test** (`docs/phase3.md`)
- `mi10-wifi`: mount `modem` read-only at `/vendor/firmware_mnt`, set the firmware path to `image/`, generate `wlan_mac.bin` in RAM, `ON > /dev/wlan`, then `hostapd` on `wlan0` bridged into `br-lan` (192.168.78.1).
- The driver ini is the stock LineageOS `WCNSS_qcom_cfg.ini`. Power options (`gEnableGreenAp`, currently 0) are tuned in Phase 5.
- **First on-device attempt:**
  - The firmware loaded and MHI reached mission mode, but the driver timed out with "FW ready".
  - Cause: the 4.19 kernel has no in-kernel QRTR name service; Android runs `qrtr-ns` in userspace.
  - Fix: `build.sh` cross-compiles Linaro `qrtr-ns`/`qrtr-lookup` (BSD-3, pinned to the last commit containing `ns.c`) with the OpenWrt toolchain, and `mi10-qrtr-ns` starts it at boot.
  - Second attempt: QMI to the firmware connected, but it stalled after host capabilities. The stock DT has `cnss-daemon-support`, so the driver declares 2 QMI clients and the firmware waits for Android's `cnss-daemon`. `build.sh` now NOPs that property in our copy of the DTB (verified with `dtc`: one line per variant). `mi10-wifi` also writes `fs_ready=1` (cold boot calibration), as Android's `init.target.rc` does.
  - Third attempt: **the AP came up** (2.4 GHz, channel 6) and clients associated, but the WPA handshake timed out. `netifd` never created `br-lan` on 4.19, and `hostapd` read EAPOL from a bridge that was down. Fixed by not bridging: `lan` = `wlan0` (192.168.78.1), with DHCP `force=1`. Why `netifd` can't create the bridge is still open; `mi10-diag` now logs it. Phase 4 can route USB↔Wi-Fi instead of bridging.
  - The same name service is a prerequisite for the modem's QMI services in Phase 4. `tqftpserv` (the open replacement for Android's `tftp_server`) can be built the same way.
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

## Repo layout
```
kernel/     defconfig fragments, patches on lineage-23.2 @ 71b13e62f057 (when needed)
openwrt/    ImageBuilder profile: package list, files/ overlay (UCI defaults, init scripts)
src/        our on-device programs, cross-compiled by build.sh (mi10-screen: status display)
tools/      build, boot image packing, DTB patching, backup and host-side helpers
firmware/   extraction scripts only (no blobs committed)
docs/       hardware facts, baseline table, bring-up log, recovery guide
```
