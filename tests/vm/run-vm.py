#!/usr/bin/env python3
"""Boot the image's OpenWrt userspace in QEMU and run test scenarios.

  tests/vm/run-vm.py [-w build] [-o out] [-j N] scenario.txt...

The phone's kernel can't run in QEMU, so this boots OpenWrt's own armsr
kernel (from the ImageBuilder output of tools/build.sh) with our initramfs.
Phone hardware is absent: Wi-Fi, modem, display and battery services fail
or wait, as they should. What it checks is the userspace glue: init
scripts, UCI defaults, netifd protocols and hooks, LuCI pages, the diag.
The VM's one NIC is renamed to wlan0 or wwan0 to stand in for the phone's.

Scenario files, one step per line:
  <command>        run on the VM's serial console (as root)
  host: <command>  run on this PC; $HTTP_PORT reaches the VM's port 80,
                   $OUT is the output directory, $REPO the repository
  expect: <regex>  must match somewhere in the scenario's output
  # comment
Each scenario boots a fresh VM. Needs qemu-system-aarch64; the LuCI
scenario also needs Node.js with Playwright and Chromium.
"""
import argparse
import concurrent.futures
import glob
import gzip
import os
import re
import secrets
import select
import shutil
import subprocess
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ANSI = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]")


class VM:
    def __init__(self, kernel, initrd, http_port, console_log):
        self.p = subprocess.Popen(
            ["qemu-system-aarch64", "-M", "virt", "-cpu", "cortex-a57", "-m", "512", "-smp", "2",
             "-nographic", "-no-reboot", "-kernel", kernel, "-initrd", initrd,
             "-append", "panic=-1 console=ttyAMA0 androidboot.serialno=TESTSERIAL123",
             "-nic", "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:%d-:80" % http_port],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.buf = b""
        self.log = open(console_log, "wb")
        self.mark = "END" + secrets.token_hex(4)

    def read_until(self, pat, timeout):
        """Output up to and including pat, or None on timeout/exit."""
        end = time.time() + timeout
        while time.time() < end:
            i = self.buf.find(pat)
            if i >= 0:
                out, self.buf = self.buf[:i + len(pat)], self.buf[i + len(pat):]
                return out
            r, _, _ = select.select([self.p.stdout], [], [], 0.5)
            if r:
                chunk = os.read(self.p.stdout.fileno(), 65536)
                if not chunk:
                    return None
                self.buf += chunk
                self.log.write(chunk)
                self.log.flush()
        return None

    def send(self, line):
        self.p.stdin.write(line.encode() + b"\n")
        self.p.stdin.flush()

    def boot(self):
        if self.read_until(b"Please press Enter to activate this console", 300) is None:
            return False
        self.send("")
        self.read_until(b"# ", 20)
        self.send("stty -echo; PS1=''")
        return self.run("true", 30) is not None

    def run(self, cmd, timeout=600):
        # the marker is split in the command, so only the output contains it
        m = self.mark
        self.send('%s; echo "__%s""%s__"' % (cmd, m[:3], m[3:]))
        out = self.read_until(("__%s__" % m).encode(), timeout)
        if out is None:
            return None
        out = ANSI.sub(b"", out).replace(b"\r\n", b"\n").decode(errors="replace")
        return out.replace("__%s__" % m, "")

    def stop(self):
        try:
            self.send("poweroff")
            self.read_until(b"Power down", 60)
        finally:
            self.p.kill()
            self.log.close()


def parse(path):
    steps, expects = [], []
    for line in open(path):
        line = line.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line.startswith("expect:"):
            expects.append(line[7:].strip())
        elif line.startswith("host:"):
            steps.append(("host", line[5:].strip()))
        else:
            steps.append(("vm", line))
    return steps, expects


def run_scenario(path, kernel, initrd, out, port):
    name = os.path.splitext(os.path.basename(path))[0]
    steps, expects = parse(path)
    transcript = []
    vm = VM(kernel, initrd, port, os.path.join(out, name + ".console.log"))
    try:
        if not vm.boot():
            return name, ["VM did not boot"], ""
        for kind, cmd in steps:
            if kind == "vm":
                res = vm.run(cmd)
                transcript.append("$ %s\n%s" % (cmd, res if res is not None else "(timed out)\n"))
            else:
                env = dict(os.environ, HTTP_PORT=str(port), OUT=out, REPO=REPO)
                r = subprocess.run(cmd, shell=True, env=env, capture_output=True, text=True, timeout=900)
                transcript.append("host$ %s\n%s%s" % (cmd, r.stdout, r.stderr))
    finally:
        vm.stop()
    text = "".join(transcript)
    with open(os.path.join(out, name + ".log"), "w") as f:
        f.write(text)
    missing = [e for e in expects if not re.search(e, text, re.M)]
    return name, missing, text


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("-w", "--work", default=os.path.join(REPO, "build"), help="tools/build.sh WORK dir")
    ap.add_argument("-o", "--out", default=None, help="output dir (default WORK/vm-tests)")
    ap.add_argument("-j", "--jobs", type=int, default=1, help="VMs at once")
    ap.add_argument("scenarios", nargs="*")
    a = ap.parse_args()
    scenarios = a.scenarios or sorted(glob.glob(os.path.join(REPO, "tests/vm/scenarios/*.txt")))
    kernels = glob.glob(os.path.join(a.work, "ib-bin", "*-generic-kernel.bin"))
    if not kernels:
        sys.exit("no OpenWrt kernel in %s/ib-bin: run tools/build.sh first" % a.work)
    out = a.out or os.path.join(a.work, "vm-tests")
    os.makedirs(out, exist_ok=True)
    initrd = os.path.join(out, "initramfs.cpio")
    with gzip.open(os.path.join(a.work, "out", "initramfs.cpio.gz"), "rb") as src, open(initrd, "wb") as dst:
        shutil.copyfileobj(src, dst)
    failed = 0
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
        futs = [ex.submit(run_scenario, s, kernels[0], initrd, out, 18080 + i) for i, s in enumerate(scenarios)]
        for f in futs:
            name, missing, _ = f.result()
            if missing:
                failed += 1
                print("FAIL %s: missing %s (see %s/%s.log)" % (name, missing, out, name))
            else:
                print("ok   %s" % name)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
