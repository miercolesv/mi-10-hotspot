#!/usr/bin/env python3
"""Check mi10-qmi against a simulated name service and modem.

Pass host builds of mi10-qmi and of the QRTR stand-in (test-qrtr-shim.c):
  gcc -O2 -Wall -o /tmp/mi10-qmi src/mi10-qmi/mi10-qmi.c
  gcc -O2 -Wall -shared -fPIC -o /tmp/qrtr-shim.so src/mi10-qmi/test-qrtr-shim.c -ldl
  python3 src/mi10-qmi/test.py /tmp/mi10-qmi /tmp/qrtr-shim.so

The replies are laid out as libqmi defines them.
"""
import os, struct, subprocess, sys, tempfile

BIN, SHIM = sys.argv[1], sys.argv[2]
OK = bytes([0x02, 4, 0, 0, 0, 0, 0])


def tlv(t, v):
    return struct.pack("<BH", t, len(v)) + v


def err(code):
    return tlv(0x02, struct.pack("<HH", 1, code))


AID = bytes(range(16))
card = struct.pack("<4HB", 0, 0xFFFF, 0xFFFF, 0xFFFF, 1) + bytes([1, 0, 0, 0, 0, 1]) + \
    bytes([2, 7, 3, 0, 0, 0, len(AID)]) + AID + bytes([0, 3, 3, 10, 1, 3, 10])
REPLIES = {
    (2, 0x23): OK + tlv(0x01, b"SDX55-TEST-REV"),
    (2, 0x2D): OK + tlv(0x01, bytes([1])),
    (2, 0x2E): OK,
    (11, 0x2F): OK + tlv(0x10, card),
    (3, 0x24): OK + tlv(0x01, bytes([1, 1, 1, 2, 1, 8])) +
               tlv(0x12, struct.pack("<HHB", 999, 99, 7) + b"TestNet"),
    (3, 0x4F): OK + tlv(0x14, struct.pack("<bbhh", -70, -9, -98, 123)),
    (1, 0x2B): OK + tlv(0x14, b"internet") + tlv(0x1B, b"user") + tlv(0x1C, b"secret"),
    # WDA (26) never answers: the data format queries time out
}
SERVERS = "2:3:10,11:3:11,3:3:12,1:3:13,26:3:14"


def run(tmp, *args, replies=REPLIES):
    path = os.path.join(tmp, "replies")
    with open(path, "w") as f:
        for (s, m), body in replies.items():
            f.write("%d %d %s\n" % (s, m, body.hex()))
    env = dict(os.environ, LD_PRELOAD=SHIM, SHIM_SERVERS=SERVERS, SHIM_REPLIES=path)
    p = subprocess.run([BIN, "-t", "300"] + list(args), env=env, capture_output=True,
                       text=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


with tempfile.TemporaryDirectory() as tmp:
    rc, out, err_ = run(tmp, "lookup")
    assert rc == 0 and out.splitlines()[0] == "2 1 0 3 10" and len(out.splitlines()) == 5, out
    print("lookup: ok")

    rc, out, log = run(tmp, "info")
    want = [
        "revision=SDX55-TEST-REV",
        "mode=low_power",
        "sim=present app=ready pin1=disabled pin1_retries=3 cards=1",
        "registration=registered cs=attached ps=attached radio=lte plmn=999-99 TestNet",
        "lte_signal=rssi -70 dBm, rsrq -9 dB, rsrp -98 dBm, snr 12.3 dB",
        "apn=internet",
        "data_format_error=Connection timed out",
        "data_format_pcie4_error=Connection timed out",
    ]
    for w in want:
        assert w in out.splitlines(), "missing %r in:\n%s" % (w, out)
    assert "secret" not in out and "user" not in out.replace("data_format", ""), out
    # the requests carry the right TLVs
    assert "shim: req 1 0x002b 0102000001" in log, log
    assert "shim: req 26 0x0021 1008000300000004000000" in log, log
    print("info: ok (decoders, APN without credentials, timeouts)")

    rc, out, _ = run(tmp, "network")
    assert rc == 0 and out.strip() == "registered, lte, 999-99 TestNet, RSRP -98 dBm", out
    print("network: ok")

    rc, out, log = run(tmp, "online")
    assert rc == 0 and out.strip() == "online=ok" and "req 2 0x002e 01010000" in log, (out, log)
    print("online: ok")

    r = dict(REPLIES)
    r[(2, 0x2E)] = err(0x30)
    rc, out, _ = run(tmp, "online", replies=r)
    assert rc == 1 and out.strip() == "online_error=qmi error 48", out
    print("error reply: ok")

    rc, out, log = run(tmp, "raw", "3", "0x24", "10:0102")
    assert rc == 0 and out.startswith("reply=02:00000000 01:010101020108 12:"), out
    assert "req 3 0x0024 1002000102" in log, log
    print("raw: ok")

    r = {k: v for k, v in REPLIES.items() if k[0] != 3}
    rc, out, _ = run(tmp, "network", replies=r)
    assert rc == 1 and "network_error=Connection timed out" in out, out
    print("no answer: ok")
