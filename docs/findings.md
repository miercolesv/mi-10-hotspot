# What we found out

Getting the Mi 10's Wi-Fi and modem running without Android took a lot of digging. Much of what's below we couldn't find written down anywhere: not in kernel docs, forums or other ports. It was worked out from the kernel source, from logs on the phone and by trial and error. If you're porting something to another Snapdragon 865 phone (or another phone with an SDX55 modem), this page is probably the most useful part of the repo.

Each point says what the problem looked like, what was really going on, and what we did about it. The exact names, numbers and commands are in [secret-sauce.md](secret-sauce.md). The bring-up logs ([phase 3](phase3.md), [phase 4](phase4.md)) have the full story.

## Wi-Fi (QCA6390, qcacld-3.0 driver)

### The firmware waits forever for an Android daemon
**Symptom:** the driver loads, but the firmware never reports "ready" and the load times out after about 40 s.

**Cause:** the stock device tree has a `cnss-daemon-support` property on the Wi-Fi node. With it, the firmware waits for Android's `cnss-daemon` to connect as a second QMI client, and that daemon doesn't exist outside Android. Nothing in the logs says so.

**Fix:** `build.sh` removes that one property from our copy of the device tree (`tools/dtb-drop-prop.py`). The kernel itself is untouched.

### Calibration has to be asked for
**Cause:** Android's init writes `1` to the Wi-Fi device's `fs_ready` file before loading the driver. That triggers a one-time "cold boot calibration", and the driver load waits for it to finish.

**Fix:** we do the same. Then we load the driver by writing `ON` to `/dev/wlan`, as Android's Wi-Fi HAL does (`/usr/libexec/mi10/wifi-up`).

### No QRTR name service in this kernel
The Wi-Fi firmware and the modem talk over QRTR, which needs a name service. Newer kernels have one built in; this 4.19 kernel doesn't, and Android runs one in userspace. We build Linaro's userspace `qrtr-ns`, pinned to the last commit that still has it.

### A bridge breaks WPA
**Symptom:** phones see the network but fail to connect.

**Cause:** OpenWrt normally bridges Wi-Fi into `br-lan`. On this kernel netifd never managed to create the bridge, and `hostapd` with `bridge=` listened for the WPA handshake on the (down) bridge. The handshake replies were lost.

**Fix:** no bridge. `wlan0` is the LAN interface itself, and USB is a separate subnet.

### netifd sometimes gives up on wlan0
**Symptom:** Wi-Fi clients connect but get no IP address ("DHCP packet received on wlan0 which has no address"). It happens on some boots only.

**Cause:** netifd tries to set up `wlan0` the moment it appears, while the driver is still starting. If that attempt fails, netifd never retries.

**Fix:** once hostapd is running, `wifi-up` checks the `lan` interface and brings it up if needed.

## Modem (Snapdragon X55 over PCIe)

The SDX55 is a separate chip, connected over PCIe. Android boots it with three Qualcomm programs (`mdm_helper`, `ks`, `tftp_server`) whose behaviour isn't documented. Here's how the boot really works on this kernel.

### The boot sequence
1. A userspace program registers as the "request engine" on `/dev/esoc-0` (the `ESOC_REG_REQ_ENG` ioctl). Without it, the kernel won't boot the modem.
2. Opening `/dev/subsys_esoc0` powers the modem on. The open **blocks** until the boot is confirmed, and the wait can't be interrupted.
3. The kernel brings the PCIe link up by itself during power-on, then loads the first stage (`sbl1.mbn`) over MHI.
4. The modem then asks for the rest of its images over the Sahara protocol, on `/dev/mhi_0306_02.01.00_pipe_2`.
5. Userspace sends `IMG_XFER_DONE`. Once `ESOC_GET_STATUS` reads 1, it sends `BOOT_DONE`.

`src/mi10-mdm` does all of this.

### Traps in that sequence
- **`ESOC_WAIT_FOR_REQ` returns 4 on success, not 0.** It returns the number of bytes, and treating that as an error looks like "No error information".
- **Never exit while a boot is in progress.** The thread stuck in `open(/dev/subsys_esoc0)` can't be interrupted, so the process hangs in the kernel forever and every later attempt does nothing. Before exiting, tell the kernel the boot failed (`ESOC_BOOT_FAIL`). That ends the wait.
- **On Xiaomi's kernel, a failed modem boot does nothing by default.** We set the boot-fail action to "shut down" explicitly.

### Which files the modem asks for
The modem asks for images by number:

| ID | Image |
|---|---|
| 6 | apps |
| 8 | qdsp6sw |
| 21 | sbl1 |
| 23 | aop |
| 25 | tz |
| 29 | acdb |
| 33 | hyp |
| 34 | mdmddr |
| 36 | multi_image_qti |
| 37 | multi_image |
| 38 | xbl_cfg |
| 40 | apdp |
| 41 | devcfg |
| 42 | sec |

Images **16, 17 and 20** are the raw `mdm1m9kefs1`, `2` and `3` partitions, which hold the modem's NV data (IMEI, calibration). We serve those read-only. All 12 images load in about 4.4 s.

### The modem saves its settings back through you
While it runs, the modem sends its NV data ("EFS sync") back to the host through the Sahara memory-debug commands, on MHI channel 10. Android writes it to the `mdm1m9kefs` partitions. We keep it in RAM, so nothing on the phone is ever written.

### The name service rejects most of the modem's services
**Symptom:** the modem boots and registers, but none of its SIM, network or data services can be found.

**Cause:** the SDX55 has two processors on QRTR. Its main DSP is node 3, and its apps processor is node 2. Node 2 announces node 3's services on its behalf. Linaro's userspace `qrtr-ns` rejected those announcements as spoofed, because they didn't come from the node that hosts them. The kernel's own name service has no such check.

**Fix:** `src/qrtr/` lets a remote router relay announcements. After that, about 45 services show up.

### Use QMI over QRTR, not the QMI serial channel
**Symptom:** the modem exposes a QMI0 channel, but `uqmi` and libqmi get no answer on it, even with DTR raised.

**Fix:** talk QMI over QRTR sockets instead, as Android does: one socket per client and no client IDs. `src/mi10-qmi` is a small client that does this.

### Getting a data connection
This order works. The values come from matching Android's behaviour:
1. DMS: set the modem online.
2. DPM "open port": data endpoint PCIe, interface 4, hardware channels rx 101 / tx 100.
3. WDA "set data format": raw IP, QMAP aggregation up and down, endpoint PCIe/4. **The endpoint TLV is required**; without it the modem answers QMI error 48.
4. WDS "bind mux data port": mux 1.
5. WDS "start network": APN optional, IPv4. Then read the settings: address, gateway, DNS, MTU.

On the Linux side, `mhi_netdev` passes raw IP packets through but labels everything else as QMAP. So the `rmnet` link on `rmnet_mhi0` must be created with **`ingress-deaggregation on`**, or downloads stall.

### TFTP server without remoteproc
The modem fetches carrier configs over QRTR TFTP. Linaro's `tqftpserv` finds firmware through the `remoteproc` class, which this kernel lacks. `src/tqftpserv/` adds a fallback to the normal firmware path.
