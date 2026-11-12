# Bring-up scratch scripts

These are the raw scripts used during bring-up, kept as they were. Only paths were replaced with `$SCRATCH`, the scratch directory where they ran. Use `tests/` for the maintained versions.

- `qemu/run.py`, `run2.py`, `run3.py`: QEMU runners. They boot the ImageBuilder kernel with our initramfs and feed a command file to the serial console. `run2.py` adds SSH port forwarding. `run3.py` adds an HTTP forward, a host-side step and post-commands.
- `qemu/cmds*.txt`: console command files, in the order they were written:
  - `cmds`: services up;
  - `2`: diag redaction;
  - `3`: kmsg logging and UCI;
  - `4`: Wi-Fi service and powerlog;
  - `5`–`8`: networking, dropbear and SSH host key;
  - `9`: diag timing;
  - `10`: Wi-Fi diag;
  - `11`: status screen;
  - `12`–`13`: `lan` on `wlan0` and dnsmasq;
  - `14`–`15`: modem service and diag;
  - `16`–`17`: mobile data protocol and the `lte-up` hook;
  - `18`: modem at boot.
- `qemu/pre19.txt`, `pre20.txt`, `post19.txt`, `host19.js`, `host19.py`: the LuCI Wireless page test (Playwright).
- `pl.sh`: first version of `mi10-powerlog`.
- `wifi-funcs.sh`: Wi-Fi bring-up functions before they moved into `wifi-up`.
- `old-mdm.c`: `mi10-mdm` before the fix for the esoc ioctl return value. Kept to show the bug.
- `screen/sample.sh`, `screen/mi10-screen-preview.png`: sample status text and its rendering.
