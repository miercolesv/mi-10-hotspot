#!/usr/bin/env python3
"""Exercise mi10-mdm's Sahara and EFS servers against a simulated modem.

Builds nothing itself: pass host builds of mi10-mdm and, for the esoc
tests, of the esoc stand-in (test-esoc-shim.c):
  gcc -O2 -Wall -pthread -o /tmp/mi10-mdm src/mi10-mdm/mi10-mdm.c
  gcc -O2 -Wall -shared -fPIC -o /tmp/shim.so src/mi10-mdm/test-esoc-shim.c -ldl -pthread
  python3 src/mi10-mdm/test.py /tmp/mi10-mdm /tmp/shim.so

A SOCK_SEQPACKET socketpair stands in for the MHI channel: like the MHI char
device, it keeps one packet per read.
"""
import os, random, signal, socket, struct, subprocess, sys, tempfile, time

BIN = sys.argv[1]
SHIM = sys.argv[2] if len(sys.argv) > 2 else None
CHUNK = 0x8000  # MHI MRU on this channel


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        part = s.recv(n - len(buf) if n - len(buf) < 0x10000 else 0x10000)
        assert part, "host closed the channel"
        buf += part
    return buf


def words(*w):
    return struct.pack("<%dI" % len(w), *w)


def run(args, fd_child):
    return subprocess.Popen([BIN] + args, pass_fds=[fd_child.fileno()],
                            stderr=subprocess.PIPE, text=True)


def feed_images(modem, files, reject=None):
    """Play SBL: ask for each image over Sahara and check what arrives."""
    order = list(files)
    for k, img_id in enumerate(order):
        modem.send(words(1, 0x30, 2, 1, 0x400, 0, 0, 0, 0, 0, 0, 0))   # HELLO
        resp = modem.recv(0x100)
        assert struct.unpack("<6I", resp[:24])[:2] == (2, 0x30), resp
        data, got, wide = files[img_id], b"", k % 2 == 1
        off = 0
        # SBL reads the header first, then the rest in MRU-sized pieces
        while off < len(data):
            ln = min(0x50 if off == 0 else CHUNK, len(data) - off)
            if wide:
                modem.send(struct.pack("<II3Q", 0x12, 0x20, img_id, off, ln))
            else:
                modem.send(words(3, 0x14, img_id, off, ln))
            got += recv_exact(modem, ln)
            off += ln
        assert got == data, "image %d corrupted" % img_id
        if img_id == reject:
            modem.send(words(4, 0x10, img_id, 1))       # END_OF_IMAGE, failed
            return
        modem.send(words(4, 0x10, img_id, 0))           # END_OF_IMAGE
        assert modem.recv(0x100) == words(5, 8)         # DONE
        last = k == len(order) - 1
        modem.send(words(6, 0xc, 1 if last else 0))     # DONE_RESP


def make_images(tmp):
    rnd = random.Random(1)
    files = {}
    with open(os.path.join(tmp, "map"), "w") as m:
        for img_id, size in ((34, 40), (25, 200_000), (16, 300_001), (8, 1_000_000)):
            data = bytes(rnd.getrandbits(8) for _ in range(size))
            p = os.path.join(tmp, "img%d.bin" % img_id)
            open(p, "wb").write(data)
            files[img_id] = data
            m.write("%d %s  # comment\n" % (img_id, p))
    return files


def test_images(tmp):
    files = make_images(tmp)
    modem, host = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    proc = run(["-m", os.path.join(tmp, "map"), "-S", str(host.fileno())], host)
    host.close()
    feed_images(modem, files)
    rc = proc.wait(10)
    err = proc.stderr.read()
    assert rc == 0, err
    assert "all 4 images loaded" in err, err
    print("images: ok (4 images, 32- and 64-bit reads)")

    # an unmapped image must fail cleanly
    modem, host = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    proc = run(["-m", os.path.join(tmp, "map"), "-S", str(host.fileno())], host)
    host.close()
    modem.send(words(1, 0x30, 2, 1, 0x400, 0, 0, 0, 0, 0, 0, 0))
    modem.recv(0x100)
    modem.send(words(3, 0x14, 99, 0, 0x50))
    assert proc.wait(10) == 1
    assert "no file for it" in proc.stderr.read()
    print("images: ok (unmapped id fails)")


def test_efs(tmp):
    efs = os.path.join(tmp, "efs")
    regions = [("m9kefs1", 0x1000_0000, 2 << 20), ("m9kefs2", 0x1100_0000, 300_000),
               ("", 0x1200_0000, 5000), ("zero", 0x1300_0000, 0)]
    mem = {a: os.urandom(l) for _, a, l in regions}
    table = b""
    for name, a, l in regions:
        table += struct.pack("<3Q", 1, a, l) + b"desc".ljust(20, b"\0") + \
            name.encode().ljust(20, b"\0")
    TABLE_AT = 0x2000_0000
    mem[TABLE_AT] = table

    def serve_reads(modem):
        cmd = modem.recv(0x100)
        c = struct.unpack("<I", cmd[:4])[0]
        if c == 7:
            return None
        assert c == 0x11, cmd
        addr, ln = struct.unpack("<2Q", cmd[8:24])
        base = max(b for b in mem if b <= addr)
        blob = mem[base][addr - base:addr - base + ln]
        assert len(blob) == ln
        for i in range(0, ln, CHUNK):
            modem.send(blob[i:i + CHUNK])
        return addr

    modem, host = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    open(os.path.join(tmp, "empty.map"), "w").write("")
    proc = run(["-m", os.path.join(tmp, "empty.map"), "-e", efs, "-E", str(host.fileno())], host)
    host.close()
    for _ in range(2):                                  # two sync rounds
        modem.send(words(1, 0x30, 2, 1, 0x400, 2, 0, 0, 0, 0, 0, 0))
        resp = modem.recv(0x100)
        assert struct.unpack("<6I", resp[:24])[5] == 2, "mode not echoed"
        modem.send(struct.pack("<II2Q", 0x10, 0x18, TABLE_AT, len(table)))
        while serve_reads(modem) is not None:
            pass
        modem.send(words(8, 8))                         # RESET_RESP
    modem.close()
    proc.wait(10)
    err = proc.stderr.read()
    assert open(os.path.join(efs, "m9kefs1"), "rb").read() == mem[0x1000_0000]
    assert open(os.path.join(efs, "m9kefs2"), "rb").read() == mem[0x1100_0000]
    assert open(os.path.join(efs, "region02.bin"), "rb").read() == mem[0x1200_0000]
    assert not os.path.exists(os.path.join(efs, "zero"))
    assert "EFS sync 2: 3 region(s)" in err, err
    print("efs: ok (2 syncs, 3 regions, unnamed and empty regions handled)")


def esoc_run(tmp, modem_fd=None):
    env = dict(os.environ, LD_PRELOAD=SHIM)
    fds = []
    if modem_fd is not None:
        env["SHIM_SAHARA_FD"] = str(modem_fd.fileno())
        fds = [modem_fd.fileno()]
    return subprocess.Popen([BIN, "-m", os.path.join(tmp, "map"), "-e",
                             os.path.join(tmp, "efs-esoc")], env=env,
                            pass_fds=fds, stderr=subprocess.PIPE, text=True)


def test_esoc(tmp):
    files = make_images(tmp)

    # full boot: images, IMG_XFER_DONE, status high, BOOT_DONE, power-up returns
    modem, host = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    proc = esoc_run(tmp, host)
    host.close()
    feed_images(modem, files)
    time.sleep(1)
    proc.send_signal(signal.SIGTERM)
    rc = proc.wait(10)
    err = proc.stderr.read()
    assert rc == 0, err
    assert 0 <= err.find("shim: notify 1") < err.find("shim: notify 2"), err
    assert "modem is up" in err and "shim: notify 3" not in err, err
    print("esoc: ok (boot confirmed after the images, clean stop)")

    # the modem rejects an image: IMG_XFER_FAIL, power-up fails, process exits
    modem, host = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    proc = esoc_run(tmp, host)
    host.close()
    feed_images(modem, files, reject=25)
    rc = proc.wait(10)
    err = proc.stderr.read()
    assert rc == 1 and "shim: notify 5" in err and "power-up FAILED" in err, err
    print("esoc: ok (rejected image ends the boot, process exits)")

    # stopped while the modem is booting: BOOT_FAIL first, so the kernel's
    # wait in open() ends and the process can exit
    proc = esoc_run(tmp)
    time.sleep(1.5)
    proc.send_signal(signal.SIGTERM)
    rc = proc.wait(10)
    err = proc.stderr.read()
    assert rc == 0 and "shim: notify 3" in err, err
    print("esoc: ok (stop during boot releases the kernel first)")


with tempfile.TemporaryDirectory() as tmp:
    test_images(tmp)
    test_efs(tmp)
    if SHIM:
        test_esoc(tmp)
