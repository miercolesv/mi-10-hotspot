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

### Phase 3 — Wi-Fi access point — **done** (`docs/phase3.md`)
- **Result on the phone:** clients join `Mi10-Hotspot` (2.4 GHz, channel 6, WPA2), get DHCP on 192.168.78.0/24 and reach LuCI. Wi-Fi starts at boot; the driver load runs in a procd instance (`/usr/libexec/mi10/wifi-up`), so it doesn't hold up the boot.
- What it took, beyond the stock kernel:
  - **QRTR name service:** the 4.19 kernel has none; Android runs `qrtr-ns` in userspace. `build.sh` cross-compiles Linaro's `qrtr-ns`/`qrtr-lookup` (BSD-3, pinned to the last commit containing `ns.c`).
  - **One QMI client, not two:** the stock DT's `cnss-daemon-support` makes the firmware wait for Android's `cnss-daemon`. `build.sh` NOPs that one property in our copy of the DTB (`tools/dtb-drop-prop.py`; `dtc` shows a one-line difference per variant).
  - **Cold boot calibration:** `fs_ready=1` before `ON > /dev/wlan`, as Android's `init.target.rc` does.
  - **No bridge:** `netifd` never created `br-lan` on 4.19, and `hostapd` read the WPA handshake from the down bridge. `lan` is `wlan0` itself, with DHCP `force=1`. USB is its own subnet (192.168.77.0/24).
- Firmware from the `modem` partition, mounted read-only; `wlan_mac.bin` generated in RAM; stock `WCNSS_qcom_cfg.ini` (Green AP etc. tuned in Phase 5).
- Settings: LuCI **Network → Wireless** (our page, UCI `mi10wifi`; saving restarts hostapd). OpenWrt's own Wireless page needs netifd's wireless stack, which drives mac80211 drivers, not this vendor driver. Changes last until reboot; the build's `WIFI_*` values are the defaults.
- Not done yet: `iperf3` numbers and the Wi-Fi on/off battery measurement (`mi10-powerlog`).

### Phase 4 — LTE modem → proof of concept complete (`docs/phase4.md`)
Facts from the stock kernel and DT (LineageOS `lineage-23.2` @ `71b13e62f057`, umi DTB):
- `esoc0` is `qcom,ext-sdx55m`, without `mdm-auto-boot`: the kernel waits for a userspace request engine, then holding `/dev/subsys_esoc0` open powers the modem up.
- PCIe2 has `qcom,boot-option = 1`: it is not enumerated at boot. On the phone, the kernel brings the link up itself during power-on, before `ESOC_REQ_IMG` (`mi10-mdm` writes `enumerate` only as a fallback).
- `ESOC_WAIT_FOR_REQ` returns 4 (bytes read) on success, not 0. The first on-device run treated that as an error and exited mid-boot. A process exiting while another thread waits in `open(/dev/subsys_esoc0)` hangs in the kernel, because that wait is uninterruptible. `mi10-mdm` now notifies `ESOC_BOOT_FAIL` before exiting during a boot, which ends the wait.
- `mhi_qcom` loads `sdx55m/sbl1.mbn` itself (BHI). SBL then requests the rest over Sahara on channel 2 (`/dev/mhi_0306_02.01.00_pipe_2`).
- Mission-mode channels:
  - `EFS` (10): the NV sync;
  - `QMI0` (14);
  - `IPCR` (20): QRTR, built-in `qrtr-mhi`;
  - `IP_HW0` (100): `mhi_netdev`, `rmnet_mhi0`, MRU 32 KiB.
- `rmnet` is built in, for QMAP muxing.
- On this kernel (`CONFIG_MACH_XIAOMI_SM8250`), a modem boot failure does not panic by default; we also set the shutdown action explicitly.

**4a — boot, built, waiting for the on-device test:**
- `mi10-mdm` (ours, GPL-2.0) replaces `mdm_helper`/`ks`. It is the esoc request engine and serves the Sahara boot images from a map. It sends `IMG_XFER_DONE`, then `BOOT_DONE` once `MDM2AP_STATUS` is high, and answers `REQ_DEBUG` with no dumps. It keeps the modem's EFS syncs (Sahara memory debug) in RAM.
- The map comes from the image ids seen on the POCO F3 port of the same modem (`mdm1m9kefs1-3` as images 16, 17 and 20), opened read-only. Tested against a simulated modem, plus a stand-in for the esoc driver that follows its source (`src/mi10-mdm/test.py`, `test-esoc-shim.c`).
- `tqftpserv` (Linaro, BSD-3, pinned) is patched to fall back to the firmware path on kernels without `remoteproc`. It is published as service version 1 and 3, because which one the modem looks up is unknown.
- **On the phone (second run):**
  - 12 images loaded in 4.4 s, and the boot was confirmed. Mission-mode channels and `rmnet_mhi0` came up.
  - EFS sync (`m9kefs1`, 2 MiB) went to RAM. TFTP served `modem_pr` (`mcfg_hw`, `so/`); the modem is QRTR node 3.
  - The SDX55's apps processor is node 2: IPA control, SSCTL (instance 16), RFS and audio. It relays node 3's announcements, which the pinned `qrtr-ns` rejected as spoofed. `src/qrtr/` drops that check for remote senders; mainline's in-kernel name service doesn't have it.
- `uqmi` on `QMI0` (QMUX) got no answer. `modem-probe` now uses `mi10-qmi` (ours, GPL-2.0): QMI over QRTR, one socket per client, as Android does. It covers lookup, info (revision, mode, SIM, serving system, signal, APN of profile 1, WDA data format), `online`, a one-line network status, raw requests, and DTR. It is tested against a simulated name service and modem (`src/mi10-qmi/test.py`). The probe also retries `QMI0` with DTR raised.
- Subsystem restart level `related`.

- **On the phone (third run): registered** on the operator, LTE, SIM ready, PIN disabled. About 45 QMI services on node 3. Profile 1 has an empty APN. WDA answers for endpoint PCIe/4 (raw IP, no aggregation) and rejects requests without an endpoint (error 48). `uqmi` on `QMI0` still gets no answer with DTR raised.

**4b — data — works on the phone:**
1. WDA data format: raw IP, QMAP up and down.
2. DPM open port, if this modem needs it.
3. WDS bind the mux data port, then start the network with the operator's APN.
4. `rmnet_data0` on `rmnet_mhi0` (mux id 1) becomes netifd's `wan`, with masquerading to `lan` and `usb`.

- **How it's built:**
  - `mi10-qmi connect` (QRTR) does:
    1. DMS online;
    2. DPM open port (PCIe/4, IP_HW0 channels 101/100);
    3. WDA set data format: raw IP, QMAP up and down, DL 32 datagrams / 31 KiB, endpoint PCIe/4;
    4. WDS bind mux data port (PCIe/4, mux 1);
    5. WDS start network (APN optional, IPv4);
    6. get current settings;
    7. run the hook, then hold the socket.

    It exits on the "disconnected" indication or when the WDS server goes away. On SIGTERM it stops the network first. No periodic wake-ups.
  - On this kernel, `mhi_netdev` passes raw IP through and labels everything else QMAP. `rmnet` defaults to no deaggregation, so `wwan0` is created with `ingress-deaggregation on`.
  - netifd: proto `mi10lte` (`/lib/netifd/proto/mi10lte.sh`). `lte-connect` waits for the modem, makes the link and retries with backoff. `lte-up` hands the address, route and DNS to netifd.
  - The kernel has NAT, MASQUERADE, conntrack and TCPMSS built in, so OpenWrt's default `wan` zone does the NAT.
  - The APN comes from `MODEM_APN` at build time (`build/modem.conf`), or `uci` on the phone.
  - The modem now starts at boot. Its firmware mount is shared with Wi-Fi under a lock.
- Tested: `mi10-qmi connect` against the simulated modem (exact request TLVs; settings to the hook; stop, network drop and a refused call). In the VM, netifd loads the protocol, and the hook brings `wan` up with address, route, DNS and MTU.
- **On the phone (fourth run): mobile data works.** `wan` came up on its own as a 10.x.x.x/29 address (MTU 1410) with an empty APN, and a PC on USB browses over LTE: 3/3 pings to 1.1.1.1 at about 40 ms, DNS resolves. Wi-Fi clients got no address on this boot: netifd's first attempt to set up `wlan0` failed while the driver was still starting, and it never retried, so `lan` stayed down (also seen on one earlier boot). `wifi-up` now brings `lan` up once hostapd runs, if it isn't.
- **Later:** a 5G option. NAS system selection lets 5G NR in, if a prepaid operator and the coverage allow it. Measure its battery cost against LTE-only in Phase 5.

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
src/        our on-device programs, cross-compiled by build.sh (mi10-screen: status display,
            mi10-mdm: modem boot, mi10-qmi: QMI over QRTR), and patches to third-party
            ones (qrtr, tqftpserv)
tools/      build, boot image packing, DTB patching, backup and host-side helpers
firmware/   extraction scripts only (no blobs committed)
docs/       hardware facts, baseline table, bring-up log, recovery guide
```
