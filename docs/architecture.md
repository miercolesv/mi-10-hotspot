# How it works

## Layers
| Layer | What |
|---|---|
| Bootloader | the phone's own; `fastboot boot` loads our boot image into RAM |
| Kernel | LineageOS 4.19 for sm8250, **unmodified**, from the stock boot image |
| Device tree | stock, with one property removed (`cnss-daemon-support` on the Wi-Fi node) |
| Ramdisk | OpenWrt 25.12 userspace (ImageBuilder, `armsr/armv8` packages) plus our files |

The phone's kernel already has the drivers for the Wi-Fi chip (QCA6390, qcacld-3.0), the modem link (esoc, MHI, rmnet), NAT, iptables and the USB gadget. Android's userspace helpers are replaced by small programs here.

## Boot
1. `/init` (`openwrt/files/init`) mounts the basics, sets up kmsg logging, and starts procd.
2. `mi10-usb-gadget` exposes USB NCM at `192.168.77.1` early, independent of netifd, so SSH is reachable even if later steps fail.
3. `uci-defaults/90-mi10-defaults` writes the network, DHCP, firewall, Wi-Fi and mobile data configuration on each boot.
4. Services start in parallel: Wi-Fi (`mi10-wifi`), modem (`mi10-modem`), status screen (`mi10-display`), power tuning (`mi10-power`).

## Wi-Fi (`mi10-wifi`, `/usr/libexec/mi10/wifi-up`)
1. Mount the phone's `modem` partition read-only. It holds the Wi-Fi and modem firmware, and the firmware loader is pointed at it.
2. Write `wlan_mac.bin` to RAM: locally administered MACs derived from the serial number.
3. Request cold boot calibration (`fs_ready=1`), then load the driver with `ON > /dev/wlan`, as Android's Wi-Fi HAL does.
4. Run `hostapd` on `wlan0` directly (no bridge). netifd's `lan` gives `wlan0` its address, and dnsmasq serves DHCP. If netifd's first attempt to set up `wlan0` failed while the driver was starting, `wifi-up` brings `lan` up once hostapd runs.

Supporting pieces:
- `qrtr-ns` (Linaro, patched) is the QRTR name service that the kernel lacks. The Wi-Fi firmware and the modem both use QRTR.
- Settings live in UCI `mi10wifi`. LuCI page: `www/luci-static/resources/view/mi10/wifi.js`.

## Modem (`mi10-modem`)
The SDX55 is a separate chip on PCIe. Android boots it with `mdm_helper`, `ks` and `tftp_server`; here:

| Program | Role |
|---|---|
| `mi10-mdm` (`src/mi10-mdm`) | registers as the esoc request engine; powers the modem through `/dev/subsys_esoc0`; serves its boot images over Sahara (MHI channel 2) from `image/sdx55m/` on the read-only `modem` partition and the read-only `mdm1m9kefs1-3` partitions; confirms the boot; keeps the modem's EFS syncs in RAM |
| `tqftpserv` (Linaro, patched) | serves the carrier configs the modem fetches over QRTR TFTP |
| `qrtr-ns` | patched to accept services the modem's apps processor (node 2) announces for its DSP (node 3) |
| `modem-probe` | once up: sets the modem online and logs SIM, registration and signal |

If the modem crashes, only the modem restarts (restart level `related`).

## Mobile data (netifd proto `mi10lte`)
`/lib/netifd/proto/mi10lte.sh` runs `/usr/libexec/mi10/lte-connect`. Once the modem's data services appear, it:
1. creates `wwan0`, an `rmnet` link on `rmnet_mhi0` (mux 1, QMAP deaggregation);
2. runs `mi10-qmi connect` (`src/mi10-qmi`), QMI over QRTR sockets:
   1. DMS online;
   2. DPM open port;
   3. WDA data format: raw IP, QMAP, endpoint PCIe/4;
   4. WDS bind mux;
   5. WDS start network;
   6. get settings;
3. hands the address, route, DNS and MTU to netifd through `lte-up`.

`mi10-qmi` holds the session until the network drops it, then `lte-connect` retries with backoff. OpenWrt's default firewall masquerades `lan` and `usb` out of `wan`.

`mi10-qmi` never requests the IMEI, IMSI or ICCID, and it never prints credentials.

## Status screen (`src/mi10-screen`, `mi10-status`)
`mi10-screen` draws text on the panel through DRM dumb buffers. It runs `mi10-status` every few seconds and renders its output, with colour tags.

## Safety rules
- Nothing writes to the phone's storage. Partitions are mounted or opened read-only.
- The modem's EFS syncs stay in RAM.
- No firmware blobs are in this repository or in the image; they're read from the phone at runtime.
- Diag output redacts the serial number, CPU ID and MAC addresses.
