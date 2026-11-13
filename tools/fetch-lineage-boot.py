#!/usr/bin/env python3
"""Download an official LineageOS image for the Mi 10 (umi).

  tools/fetch-lineage-boot.py <out.img> [YYYY-MM-DD] [file]

file is boot.img (default) or recovery.img.

Uses the newest build unless a date is given (LineageOS keeps the last few
weekly builds). The SHA-256 published by LineageOS is checked. Prints the
build date and the kernel version, whose "-g<hash>" suffix is the kernel
commit. The image holds only LineageOS's kernel, device tree and ramdisk:
nothing from any phone.
"""
import hashlib
import json
import re
import sys
import urllib.request

API = "https://download.lineageos.org/api/v2/devices/umi/builds"


def main():
    out = sys.argv[1]
    want = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
    name = sys.argv[3] if len(sys.argv) > 3 else "boot.img"
    with urllib.request.urlopen(API, timeout=60) as r:
        builds = json.load(r)
    build = next((b for b in builds if want in (None, b["date"])), None)
    if not build:
        sys.exit("no umi build %s; available: %s" % (want, ", ".join(b["date"] for b in builds)))
    f = next((f for f in build["files"] if f["filename"] == name), None)
    if not f:
        sys.exit("build %s has no %s; files: %s" % (build["date"], name, ", ".join(x["filename"] for x in build["files"])))
    h = hashlib.sha256()
    with urllib.request.urlopen(f["url"], timeout=300) as r, open(out, "wb") as o:
        while chunk := r.read(1 << 20):
            h.update(chunk)
            o.write(chunk)
    if h.hexdigest() != f["sha256"]:
        sys.exit("SHA-256 mismatch for %s" % f["url"])
    data = open(out, "rb").read()
    m = re.search(rb"(\d+\.\d+\.\d+-[A-Za-z0-9._+-]*-g[0-9a-f]{12})", data)
    print("lineage_build=%s" % build["date"])
    print("lineage_version=%s" % build.get("version", "?"))
    print("kernel=%s" % (m.group(1).decode() if m else "unknown"))
    print("sha256=%s" % f["sha256"])


if __name__ == "__main__":
    main()
