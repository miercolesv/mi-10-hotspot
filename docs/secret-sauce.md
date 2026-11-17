# The secret sauce

This is the exact recipe: every device node, sysfs file, ioctl, protocol message and value that makes the Mi 10 work as a Linux device without Android (boot, debugging, USB, screen, power, Wi-Fi and the SDX55 modem), named as they appear in the kernel and in this repo's code. [findings.md](findings.md) explains the *why* in plain words. This page is the reference you'd copy from.

Values were confirmed on a global Mi 10 (M2001J2G) with the LineageOS 23.2 kernel `4.19.325-cip131-st15-perf-g71b13e62f057`.

---

## 1. Firmware location

The Wi-Fi and modem firmware sit on the `modem` partition, a FAT filesystem.

```sh
# find the partition by GPT name (PARTNAME=modem in /sys/class/block/*/uevent)
mount -t vfat -o ro,shortname=lower /dev/<modem partition> /vendor/firmware_mnt
echo -n /vendor/firmware_mnt/image > /sys/module/firmware_class/parameters/path
```

- `shortname=lower` matters. The files are stored as 8.3 names, and the drivers ask for lowercase ones.
- Wi-Fi firmware: `image/qca6390/` (`amss20.bin`, `bd_j1gl.elf`, `m3.bin`, `regdb.bin`).
- Modem images: `image/sdx55m/`.
- Code: `openwrt/files/lib/mi10/functions.sh` (`mount_firmware`).

---

## 2. Wi-Fi (QCA6390, qcacld-3.0, `cnss2`)

### 2.1 Device tree: remove `cnss-daemon-support`

In the node with `compatible = "qcom,cnss-qca6390"`, delete the property **`cnss-daemon-support`**. With it, the firmware waits for a second QMI client, Android's `cnss-daemon`, and never sends "FW ready". It's the only change to the stock DTB; `tools/dtb-drop-prop.py` does it and `build.sh` calls:

```
dtb-drop-prop.py <in.dtb> <out.dtb> qcom,cnss-qca6390 cnss-daemon-support
```

### 2.2 QRTR name service

The Wi-Fi firmware (QRTR node 7) needs a name service, and this kernel has none. Use Linaro's userspace `qrtr-ns` from `github.com/linux-msm/qrtr` at commit `6d950d26e50d9ea3607510308fdd653bccc54400`, the last one with `ns.c`, patched as in section 3.6.

### 2.3 MAC address file

The driver reads `/lib/firmware/wlan/qca_cld/wlan_mac.bin`. Without it, it logs "hw_mac is zero". Format:

```
Intf0MacAddress=02XXXXXXXXXX
Intf1MacAddress=06XXXXXXXXXX
Intf2MacAddress=0AXXXXXXXXXX
Intf3MacAddress=0EXXXXXXXXXX
END
```

We derive the 10 hex digits from the serial number. The first octets 02, 06, 0A and 0E are locally administered unicast addresses.

### 2.4 Load sequence

```sh
qrtr-ns &                                              # must be running first
echo 1 > /sys/devices/platform/soc/*.qcom,cnss-qca6390/fs_ready   # cold boot calibration
echo ON > /dev/wlan                                     # blocks until FW ready (~16 s)
# wlan0, p2p0, wifi-aware0 appear
```

- `fs_ready=1` is what Android's `init.target.rc` writes in `post-fs-data`.
- `ON > /dev/wlan` is what the Android Wi-Fi HAL does.
- The write fails with `EINVAL` after about 40 s if the firmware never reports ready.
- To unload: `echo OFF > /dev/wlan`.

Code: `openwrt/files/usr/libexec/mi10/wifi-up`.

### 2.5 hostapd

Run plain `hostapd` with `driver=nl80211` on `wlan0`, **without `bridge=`**:
- netifd couldn't create a bridge on this kernel;
- with `bridge=`, hostapd read EAPOL frames from the down bridge, and the WPA handshake failed.

Give `wlan0` itself the LAN address (`network.lan.device='wlan0'`).

Since netifd's first claim of `wlan0` can fail while the driver is still starting, call `ubus call network.interface.lan up` once `hostapd_cli -i wlan0 status` reports `state=ENABLED`. On failure, netifd records `DEVICE_CLAIM_FAILED` and never retries.

---

## 3. Modem (SDX55M over PCIe: esoc + MHI)

### 3.1 Kernel facts

| Item | Value |
|---|---|
| esoc device | `esoc0`, `qcom,ext-sdx55m`; no `mdm-auto-boot` |
| link info | `/sys/bus/esoc/devices/esoc0/esoc_link_info` = `0306_02.01.00` |
| PCIe | RC2, `qcom,boot-option = 1` (not enumerated at boot; the kernel brings the link up during power-on) |
| first stage | `sdx55m/sbl1.mbn`, loaded by `mhi_qcom` itself over BHI |
| MHI channel devices | `/dev/mhi_0306_02.01.00_pipe_<n>` |
| Sahara | channel 2 (`..._pipe_2`) |
| EFS sync | channel 10 (`..._pipe_10`) |
| QMI0 (QMUX) | channel 14 — **never answers**, don't use |
| IPCR (QRTR) | channel 20, built-in `qrtr-mhi` |
| IP_HW0 (data) | channels 100 (up) / 101 (down) → netdev `rmnet_mhi0`, MRU 32 KiB |

### 3.2 esoc ioctls

These come from `include/uapi/linux/esoc_ctrl.h`. Code: `ESOC_CODE` = `0xCC`.

| ioctl | Number |
|---|---|
| `ESOC_WAIT_FOR_REQ` | `_IOR(0xCC, 2, unsigned int)` |
| `ESOC_NOTIFY` | `_IOW(0xCC, 3, unsigned int)` |
| `ESOC_GET_STATUS` | `_IOR(0xCC, 4, unsigned int)` |
| `ESOC_REG_REQ_ENG` | `_IO(0xCC, 7)` |
| `ESOC_SET_BOOT_FAIL_ACT` | `_IOW(0xCC, 10, unsigned int)` |

Requests:
- `ESOC_REQ_IMG` = 1
- `ESOC_REQ_DEBUG` = 2
- `ESOC_REQ_SHUTDOWN` = 3

Notifications:
- `ESOC_IMG_XFER_DONE` = 1
- `ESOC_BOOT_DONE` = 2
- `ESOC_BOOT_FAIL` = 3
- `ESOC_IMG_XFER_RETRY` = 4
- `ESOC_IMG_XFER_FAIL` = 5
- `ESOC_DEBUG_DONE` = 7

### 3.3 The boot handshake

```
fd = open("/dev/esoc-0", O_RDWR)
ioctl(fd, ESOC_SET_BOOT_FAIL_ACT, &(u32){2})      # 2 = shut down; Xiaomi's default does nothing
ioctl(fd, ESOC_REG_REQ_ENG)                       # become the request engine
thread A: open("/dev/subsys_esoc0")               # powers the modem on; BLOCKS until boot done/failed
loop:
    ioctl(fd, ESOC_WAIT_FOR_REQ, &req)            # returns 4 (bytes) on success, not 0!
    ESOC_REQ_IMG:
        serve Sahara on /dev/mhi_0306_02.01.00_pipe_2 (3.4)
        ioctl(fd, ESOC_NOTIFY, ESOC_IMG_XFER_DONE)
        poll ioctl(fd, ESOC_GET_STATUS) until 1    # MDM2AP_STATUS high (~0.1 s)
        ioctl(fd, ESOC_NOTIFY, ESOC_BOOT_DONE)     # thread A's open() now returns
    ESOC_REQ_DEBUG:                                 # modem crashed and offers dumps
        ioctl(fd, ESOC_NOTIFY, ESOC_DEBUG_DONE)    # take none; the kernel restarts it
```

**The rule that matters:** while thread A is inside `open("/dev/subsys_esoc0")`, the process can't exit cleanly. That wait is uninterruptible, so the process hangs in the kernel and every later boot attempt does nothing. On any fatal error or `SIGTERM`, first send `ioctl(fd, ESOC_NOTIFY, ESOC_BOOT_FAIL)`.

Also set the subsystem restart level, as Android's `persist.vendor.ssr.restart_level` does:

```sh
for d in /sys/bus/msm_subsys/devices/*; do echo related > $d/restart_level; done
```

Code: `src/mi10-mdm/mi10-mdm.c` (`run_esoc`, `abort_boot`); `openwrt/files/etc/init.d/mi10-modem`.

### 3.4 Sahara image map

The modem requests images by ID. Files are in `image/sdx55m/`:

| ID | File | ID | File |
|---|---|---|---|
| 6 | `apps.mbn` | 34 | `mdmddr.mbn` |
| 8 | `qdsp6sw.mbn` | 36 | `multi_image_qti.mbn` |
| 21 | `sbl1.mbn` | 37 | `multi_image.mbn` |
| 23 | `aop.mbn` | 38 | `xbl_cfg.elf` |
| 25 | `tz.mbn` | 40 | `apdp.mbn` |
| 29 | `acdb.mbn` | 41 | `devcfg.mbn` |
| 33 | `hyp.mbn` | 42 | `sec.elf` |
| **16** | raw partition **`mdm1m9kefs1`** | **17** | **`mdm1m9kefs2`** |
| **20** | raw partition **`mdm1m9kefs3`** | | |

- IDs 16, 17 and 20 are the modem's NV data (IMEI, RF calibration), 8 MiB each. **Open them read-only.**
- The `efs*.bin` files in `sdx55m/` are empty placeholders: don't serve those.
- All 12 requested images load in about 4.4 s.

Sahara commands used:
- `HELLO` (1) → reply `HELLO_RESP` (2), 0x30 bytes: version 2, compatible 1, the mode from HELLO
- `READ_DATA` (3) and `READ_DATA64` (0x12) → send that slice of the image
- `END_OF_IMAGE` (4) → `DONE` (5) → `DONE_RESP` (6); a status of 1 there means all images are done

### 3.5 EFS sync, kept in RAM

While it runs, the modem opens `..._pipe_10` and pushes its NV data using Sahara **memory debug**:
1. `HELLO`;
2. `MEM_DEBUG` (9) or `MEM_DEBUG64` (0x10) with a region table;
3. read each region with `MEM_READ` (0xA) or `MEM_READ64` (0x11), in chunks of up to 0x40000;
4. `RESET` (7) → `RESET_RESP` (8).

Android writes the result to the `mdm1m9kefs` partitions. We keep it in RAM and never write back.

### 3.6 QRTR: let node 2 speak for node 3

| Node | What |
|---|---|
| 1 | apps (Linux) |
| 2 | SDX55 apps processor: IPA control, SSCTL (instance 16), RFS |
| 3 | SDX55 modem DSP (MPSS): about 45 QMI services: WDS, NAS, DMS, UIM, … |
| 7 | Wi-Fi firmware |

Node 2 relays node 3's `NEW_SERVER` announcements. Linaro's `ns.c` drops them ("failed while handling packet from 2:…"). The fix, in three places in `ns.c` (`src/qrtr/0001-...patch`):

```c
-	if (from->sq_node != node_id)
+	if (from->sq_node == ctx->local_node && from->sq_node != node_id)
 		return -EINVAL;
```

### 3.7 TFTP server

The modem fetches carrier configs (`modem_pr/mcfg/...`, `modem_pr/so/...`) over QRTR TFTP (service 4096).
- Linaro's `tqftpserv` at commit `eb4b9a04ff92d2753ededf32cc3b6ed287f6e29b` finds files through the `remoteproc` class, which this kernel lacks. Patched to fall back to `/sys/module/firmware_class/parameters/path`, then `/lib/firmware` (`src/tqftpserv/`).
- Run it twice, published as service versions 1 and 3 (`tqftpserv -v 1`, `tqftpserv -v 3`).
- Write requests (`/readwrite/...`) are refused, which is harmless.

What the modem actually requests. These were seen on every run; the files come from the phone's `modem` partition, with `/readonly/firmware/` = `<mount>/`:

| When | Request | Result |
|---|---|---|
| ~1 s after boot is confirmed, before any QMI | write `/readwrite/server_check.txt` | accepted (kept in RAM) |
| same moment, twice | read `/readwrite/ota_firewall/ruleset` | not found, rejected: harmless |
| ~8–10 s after boot, **with or without DMS online** | read `/readwrite/mcfg.tmp` | not found, rejected |
| | read `/readonly/firmware/image/modem_pr/so/549_0_0.mbn` | served, 7 times |
| | write, read, write `/readwrite/mcfg.tmp` | accepted (RAM) |
| | read `/readonly/firmware/image/modem_pr/mcfg/configs/mcfg_hw/mbn_hw.dig` | served, twice |

- In a run where no QMI request could reach the modem (before the `qrtr-ns` fix), the same requests still came, so TFTP doesn't depend on the operating mode.
- Only one of the two `tqftpserv` instances logged requests. By process start order that was most likely the version 3 one; the logs don't say directly.
- The files are proprietary. Copy them from the phone with `tools/pull-firmware.sh` into `firmware/blobs/`, which may be committed while the repository is private.

---

## 4. QMI over QRTR (not QMUX)

`QMI0` (MHI channel 14) never answers QMUX, even with DTR raised. Use QMI over QRTR, as Android does:
- open `socket(AF_QIPCRTR, SOCK_DGRAM, 0)`;
- look the service up through the name service (control packet `QRTR_TYPE_NEW_LOOKUP` = 10 to `QRTR_PORT_CTRL` = `0xFFFFFFFE`; the answers are `NEW_SERVER` packets with node and port);
- send to `(node, port)`.

There's no QMUX header and no client ID: **one socket is one client**, and the client's state lives as long as the socket does.

Message format:

```
u8 type (0 request, 2 response, 4 indication) | u16 txn | u16 msg_id | u16 len | TLVs…
TLV: u8 type | u16 len | value          response TLV 0x02 = { u16 result, u16 error }
```

| Service | ID | Message used |
|---|---|---|
| WDS | 1 | 0x0020 Start Network, 0x0021 Stop Network, 0x0022 Packet Service Status (ind.), 0x002B Get Profile Settings, 0x002D Get Current Settings, 0x00A2 Bind Mux Data Port |
| DMS | 2 | 0x0023 Get Revision, 0x002D Get Operating Mode, 0x002E Set Operating Mode |
| NAS | 3 | 0x0024 Get Serving System, 0x004F Get Signal Info |
| UIM | 11 | 0x002F Get Card Status |
| WDA | 0x1A | 0x0020 Set Data Format, 0x0021 Get Data Format |
| DPM | 0x2F | 0x0020 Open Port |

The **endpoint** TLV value used throughout is `{ u32 ep_type = 3 (PCIe), u32 iface = 4 }`.

### 4.1 The data connection, request by request

1. **DMS Set Operating Mode** (0x002E): TLV 0x01 = `00` (online).
2. **DPM Open Port** (0x0020): TLV 0x11 = `{ u8 count = 1; u32 ep_type = 3, iface = 4, rx = 101, tx = 100 }`. These are the IP_HW0 MHI channels.
3. **WDA Set Data Format** (0x0020):

   | TLV | Value |
   |---|---|
   | 0x11 link layer | 2 (raw IP) |
   | 0x12 uplink aggregation | 5 (QMAP) |
   | 0x13 downlink aggregation | 5 (QMAP) |
   | 0x15 downlink max datagrams | 32 |
   | 0x16 downlink max size | 31744 |
   | **0x17 endpoint** | `{3, 4}` |

   **Without TLV 0x17 the modem replies with QMI error 48.** The same applies to Get Data Format (TLV 0x10).
4. **WDS Bind Mux Data Port** (0x00A2): TLV 0x10 endpoint `{3, 4}`, TLV 0x11 mux ID = `1`.
5. **WDS Start Network** (0x0020):
   - TLV 0x14 APN, optional: empty worked; the network picked its default;
   - TLV 0x16 auth (1 PAP, 2 CHAP, 3 both), 0x17 username and 0x18 password, only if the operator needs them;
   - TLV 0x19 IP family = 4.

   The response carries TLV 0x01, the packet data handle. A refusal carries TLV 0x10 (call end reason) and TLV 0x11 (verbose reason: type and reason).
6. **WDS Get Current Settings** (0x002D): TLV 0x10 mask = bits 2, 4, 8, 9, 13 and 15. The reply has:
   - IPv4 address (0x1E), gateway (0x20), netmask (0x21);
   - DNS (0x15, 0x16);
   - MTU (0x29, u32; 1410 was seen).
7. Keep the socket open. **WDS Packet Service Status** indications (0x0022, TLV 0x01 `{status, reconfig}`, status 1 = disconnected) tell you when the call drops. To hang up, send **Stop Network** (0x0021, TLV 0x01 handle).

Code: `src/mi10-qmi/mi10-qmi.c` (`cmd_connect`).

### 4.2 The network interface

```sh
ip link set rmnet_mhi0 up
ip link add link rmnet_mhi0 name wwan0 type rmnet mux_id 1 ingress-deaggregation on
ip link set wwan0 mtu <MTU from 0x29> up
ip addr add <IP>/<prefix> dev wwan0
ip route add default dev wwan0
```

**`ingress-deaggregation on` is required.** On this kernel, `mhi_netdev` passes packets starting with 0x4x or 0x6x through as IP and labels everything else `ETH_P_MAP`. `rmnet` defaults to `data_format = 0` (no deaggregation), so aggregated QMAP frames would be dropped.

NAT is a plain `MASQUERADE` out of `wwan0`. `IP_NF_NAT`, `MASQUERADE`, conntrack and `TCPMSS` are built into the stock kernel. OpenWrt's fw3 `wan` zone does it.

Code: `openwrt/files/usr/libexec/mi10/lte-connect`, `lte-up`, `openwrt/files/lib/netifd/proto/mi10lte.sh`.

---

## 5. Booting your own userspace on the stock kernel

**The boot image:**
- The Mi 10 uses **boot image header v2**. The 128 MiB `boot` partition holds the kernel *and* the DTB (the v2 `dtb` field).
- `dtbo` is a separate partition that the bootloader applies itself (the command line shows `androidboot.dtbo_idx=11` on this phone).
- **`fastboot boot` works** on an unlocked umi. The phone runs the image from RAM and never writes it.

**Repacking:** keep every header field of the stock image (load addresses, page size, OS version, command line) and replace only the ramdisk. Our repack is byte-identical to stock except for the ramdisk, plus the one-property DTB change from section 2.1. Code: `tools/bootimg.py repack`; no Android build tools needed.

**Kernel features you don't get** (the stock config is `kona-perf_defconfig` + `debugfs.config` + `xiaomi/sm8250-common.config`):

| Missing | Consequence |
|---|---|
| `devtmpfs` | device nodes aren't created; make them from sysfs |
| nftables | OpenWrt's fw4 won't work: use **fw3 + iptables** (`firewall`, `iptables-zz-legacy`) |
| `PM_AUTOSLEEP` | suspend must be driven from userspace, as Android does it |

Making a node from sysfs:

```sh
mknod /dev/<name> c|b $(tr ':' ' ' < /sys/class/*/<name>/dev)
```

That's needed for `/dev/dri/card0`, the partitions, the MHI pipes, `/dev/esoc-0` and `/dev/subsys_esoc0`. MHI pipes come and go with the modem state, so create them on demand. Code: `open_node()` in `mi10-mdm.c`, `part_dev` in `functions.sh`.

**Init:** use OpenWrt's initramfs path (`INITRAMFS=1`, then `switch_root` to a tmpfs) so preinit never runs `mount_root`. Nothing on the phone gets mounted read-write. Code: `openwrt/files/init`.

---

**Two systems, one key:** put the hotspot in `boot` and LineageOS's own `boot.img` in `recovery`.
- From power-off, Power + Volume up starts LineageOS.
- From the hotspot, `reboot(LINUX_REBOOT_CMD_RESTART2, "recovery")` does the same; BusyBox's `reboot` can't pass a reason, hence `src/mi10-reboot`.
- `mi10-screen` runs `mi10-boot-lineage` when Volume down (`KEY_VOLUMEDOWN`) is held for 5 s.

---

## 6. Debugging without a serial console

The kernel has no console you can reach. It logs `Warning: unable to open an initial console`, and the UART isn't exposed. What works:
- **pstore/ramoops is built in and survives a warm reboot.** The stock command line has `ramoops_memreserve=4M` and `reboot=panic_warm`. After a crash or a forced reboot into LineageOS, read the last kernel log from `/sys/fs/pstore/console-ramoops-0`.
- **Write your own milestones to `/dev/kmsg`.** Set `/proc/sys/kernel/printk_devkmsg` to `on`, or the kernel rate-limits userspace lines and drops them.
- **Mirror syslog into the kernel log**, so service logs end up in pstore too:
  ```sh
  logread -f | while read -r l; do case "$l" in *" kernel: "*) ;; *) echo "owrt: $l" > /dev/kmsg ;; esac; done
  ```
  Skip the `kernel:` lines, or logd re-reads them and they loop forever. Code: `mi10-kmsglog`.
- The very first line `/init` writes (`mi10: OpenWrt initramfs /init running`) tells you whether the ramdisk ran at all.

---

## 7. USB networking without Android's USB HAL

configfs gadget, NCM function, bound to the controller the stock command line names (`androidboot.usbcontroller=a600000.dwc3`):

```sh
mount -t configfs configfs /sys/kernel/config
G=/sys/kernel/config/usb_gadget/mi10
mkdir -p $G/strings/0x409 $G/configs/c.1/strings/0x409 $G/functions/ncm.usb0
echo 0x1d6b > $G/idVendor; echo 0x0104 > $G/idProduct
echo <dev MAC>  > $G/functions/ncm.usb0/dev_addr     # fixed, so the PC keeps
echo <host MAC> > $G/functions/ncm.usb0/host_addr    # its interface name and lease
ln -s $G/functions/ncm.usb0 $G/configs/c.1/
echo a600000.dwc3 > $G/UDC
ip addr add 192.168.77.1/24 dev usb0; ip link set usb0 up
```

- Do this **before and independently of netifd**, so SSH works even when everything else fails.
- Write each value with a single `write()` (the shell's `echo`).
- Code: `mi10-usb-gadget`.

---

## 8. Drawing on the screen without Android

- The panel is `qcom,mdss_dsi_j2_mp_42_02_0b_dsc_cmd`, a 1080×2340 DSC command-mode OLED. It works through plain **DRM/KMS dumb buffers** on `/dev/dri/card0`, the same way recovery's minui draws.
- No GPU, libdrm or compositor is needed. The call sequence is `DRM_IOCTL_SET_MASTER`, then `MODE_GETRESOURCES`, then a connected DSI connector, then `MODE_CREATE_DUMB` / `ADDFB` / `MAP_DUMB`, then `MODE_SETCRTC`.
- Brightness: `/sys/class/backlight/*/brightness` (relative to `max_brightness`).
- Keys: the power and volume keys arrive as `KEY_POWER`, `KEY_VOLUMEUP` and `KEY_VOLUMEDOWN` on `/dev/input/event*`.
- To switch the panel off (otherwise the bootloader splash stays lit), write `0` to the backlight and `4` (`FB_BLANK_POWERDOWN`) to `/sys/class/graphics/fb*/blank`.

Code: `src/mi10-screen/mi10-screen.c`, `mi10-panel-off`.

---

## 9. Power: the kernel boots with deep sleep disabled

The stock command line contains **`lpm_levels.sleep_disabled=1`**, and the CPUs come up on the `performance` governor at full clock. Android turns this off late in boot, in `init.qcom.post_boot.sh` (kona section), `init.qti.dcvs.sh` and `init.qcom.power.rc`. Without an equivalent, the SoC **never reaches its deep idle states**. The essentials:

```sh
# CPU clusters: schedutil
for p in 0 4 7; do echo schedutil > /sys/devices/system/cpu/cpufreq/policy$p/scaling_governor; done
# core_ctl: let the kernel park big cores (cpu4 min_cpus 2, cpu7 min_cpus 0, ...)
# bus DCVS: bw_hwmon on *cpu-cpu-llcc-bw and *cpu-llcc-ddr-bw; mem_latency on the *-lat devfreqs
# UFS clock scaling and gating back on
for u in /sys/devices/platform/soc/*.ufshc; do echo 1 > $u/clkscale_enable; echo 1 > $u/clkgate_enable; done
# last: allow deep low-power modes
echo N > /sys/module/lpm_levels/parameters/sleep_disabled
```

Some values depend on the chip and memory:
- `/sys/devices/soc0/revision` (2.0/2.1 or later) selects the `hispeed_freq` values.
- `/proc/device-tree/memory/ddr_device_type` (`07` or `08`) selects the DDR bandwidth zones.

Code: `openwrt/files/etc/init.d/mi10-power`, with all values copied from the LineageOS scripts.

**Battery facts:**
- `battery/current_now` is in µA and **negative while charging** on this phone.
- `battery/input_suspend` exists, so a charge limit can be built on it.
- `charge_full` vs `charge_full_design` gives the fuel gauge's estimate of wear.

---

## 10. Where the phone keeps what

| Partition | Contents | Here |
|---|---|---|
| `boot` (128 MiB) | kernel + DTB + ramdisk, header v2 | replaced in RAM only |
| `dtbo` | overlays; the bootloader applies them | untouched |
| `modem` | FAT: `image/sdx55m/` (modem), `image/qca6390/` (Wi-Fi) | mounted read-only |
| `mdm1m9kefs1/2/3` | the modem's NV: IMEI, RF calibration | read-only, served as Sahara images 16/17/20 |
| `mdm1m9kefsc`, `modemst1/2`, `fsg`, `fsc`, `persist` | more modem/NV state | never opened; **back them up, never write** |
| `vendor` (inside `super`) | `WCNSS_qcom_cfg.ini` (Wi-Fi driver settings) | stock copy shipped in `/lib/firmware/wlan/qca_cld/` |

Partitions are A-only (no `_a`/`_b`), with a separate `recovery`. Find them by GPT name: the line `PARTNAME=<name>` in `/sys/class/block/*/uevent`.

---

## 11. Things that look like errors but aren't

| Message | Meaning |
|---|---|
| `tqftpserv: unable to open /readwrite/...` | the modem tries to save files; refused on purpose |
| `qmi signal_error=qmi error 74` early after boot | no signal info yet |
| `cnss: Timeout to wait for wlfw mac ready` | harmless: the MAC comes from `wlan_mac.bin` |
| `hostapd: Error loading ucode: ... module 'common'` | OpenWrt's hostapd ucode hooks aren't installed; hostapd works without them |
| `qdss_bridge: probe of 0306_02.01.00_IP_HW_QDSS failed` | modem debug-trace channel, not used |
