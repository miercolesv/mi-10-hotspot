# Tests

- `run-unit.sh`: builds `mi10-mdm`, `mi10-qmi` and `mi10-screen` for the PC and runs them against simulated hardware (a modem, the esoc driver, the QRTR name service). It takes seconds and runs in CI.
- `vm/run-vm.py`: boots the built image's userspace in QEMU and runs `vm/scenarios/*.txt`. These cover boot services, Wi-Fi config and `lan`, the mobile data hook, and LuCI (with `vm/luci.js` and Playwright). Run `tools/build.sh` first. These scripts are archived from bring-up; in this form they haven't been re-run.
- `screen-sample.sh`: sample status text for previewing the screen.
