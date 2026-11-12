#!/usr/bin/env python3
"""Inspect, unpack and repack Android boot images (header v0-v2).

Only the Python standard library is used. Repacking keeps every header
field of the source image (load addresses, page size, OS version, DTB,
...) and only replaces the parts asked for, so the result boots the
same way the stock image does on the bootloader that already accepts it.

  bootimg.py info   <boot.img>
  bootimg.py unpack <boot.img> <outdir>
  bootimg.py repack <boot.img> <out.img> [--ramdisk F] [--kernel F]
                    [--dtb F] [--cmdline S | --cmdline-append S]
"""
import argparse
import hashlib
import struct
import sys
from pathlib import Path

MAGIC = b"ANDROID!"
# v0 fields up to and including extra_cmdline (1632 bytes)
V0 = struct.Struct("<8s10I16s512s32s1024s")
V1 = struct.Struct("<IQI")  # recovery_dtbo_size, recovery_dtbo_offset, header_size
V2 = struct.Struct("<IQ")   # dtb_size, dtb_addr
V0_FIELDS = ("magic", "kernel_size", "kernel_addr", "ramdisk_size", "ramdisk_addr",
             "second_size", "second_addr", "tags_addr", "page_size",
             "header_version", "os_version", "name", "cmdline", "id", "extra_cmdline")
SECTIONS = ("kernel", "ramdisk", "second", "recovery_dtbo", "dtb")


def pad(n, page):
    return (page - n % page) % page


def parse(data):
    if data[:8] != MAGIC:
        sys.exit("not an Android boot image (bad magic)")
    h = dict(zip(V0_FIELDS, V0.unpack_from(data, 0)))
    ver = h["header_version"]
    if ver > 2:
        sys.exit(f"header v{ver} not supported (this phone uses v2)")
    h["recovery_dtbo_size"] = h["recovery_dtbo_offset"] = h["header_size"] = 0
    h["dtb_size"] = h["dtb_addr"] = 0
    if ver >= 1:
        (h["recovery_dtbo_size"], h["recovery_dtbo_offset"],
         h["header_size"]) = V1.unpack_from(data, V0.size)
    if ver >= 2:
        h["dtb_size"], h["dtb_addr"] = V2.unpack_from(data, V0.size + V1.size)

    page = h["page_size"]
    off = page  # header occupies one page
    blobs = {}
    for name in SECTIONS:
        size = h[f"{name}_size"]
        blobs[name] = data[off:off + size]
        if len(blobs[name]) != size:
            sys.exit(f"truncated image: {name} section is incomplete")
        off += size + pad(size, page)
    return h, blobs


def build(h, blobs):
    page = h["page_size"]
    ver = h["header_version"]
    for name in SECTIONS:
        h[f"{name}_size"] = len(blobs[name])

    # Same image id as AOSP mkbootimg: SHA-1 over each section and its size.
    sha = hashlib.sha1()
    for name in SECTIONS[:3 + min(ver, 2)]:
        sha.update(blobs[name])
        sha.update(struct.pack("<I", len(blobs[name])))
    h["id"] = sha.digest().ljust(32, b"\0")

    if ver >= 1 and blobs["recovery_dtbo"]:
        # offset of recovery_dtbo inside the image (only used by recovery images)
        off = page
        for name in ("kernel", "ramdisk", "second"):
            off += len(blobs[name]) + pad(len(blobs[name]), page)
        h["recovery_dtbo_offset"] = off

    hdr = V0.pack(*(h[f] for f in V0_FIELDS))
    if ver >= 1:
        hdr += V1.pack(h["recovery_dtbo_size"], h["recovery_dtbo_offset"], h["header_size"])
    if ver >= 2:
        hdr += V2.pack(h["dtb_size"], h["dtb_addr"])
    out = bytearray(hdr + b"\0" * pad(len(hdr), page))
    for name in SECTIONS:
        out += blobs[name] + b"\0" * pad(len(blobs[name]), page)
    return bytes(out)


def cmdline_of(h):
    return (h["cmdline"].rstrip(b"\0") + h["extra_cmdline"].rstrip(b"\0")).decode()


def set_cmdline(h, text):
    raw = text.encode()
    if len(raw) > 511 + 1023:
        sys.exit("kernel command line too long for a v0-v2 header")
    h["cmdline"] = raw[:511].ljust(512, b"\0")
    h["extra_cmdline"] = raw[511:].ljust(1024, b"\0")


def cmd_info(a):
    h, blobs = parse(Path(a.image).read_bytes())
    print(f"header_version  {h['header_version']}")
    print(f"page_size       {h['page_size']}")
    print(f"os_version      0x{h['os_version']:08x}")
    for k in ("kernel_addr", "ramdisk_addr", "second_addr", "tags_addr", "dtb_addr"):
        print(f"{k:<15} 0x{h[k]:08x}")
    for name in SECTIONS:
        b = blobs[name]
        print(f"{name + '_size':<15} {len(b):>10}  {b[:4].hex() if b else '-'}")
    print(f"name            {h['name'].rstrip(bytes(1)).decode(errors='replace')!r}")
    print(f"cmdline         {cmdline_of(h)!r}")


def cmd_unpack(a):
    h, blobs = parse(Path(a.image).read_bytes())
    out = Path(a.outdir)
    out.mkdir(parents=True, exist_ok=True)
    for name in SECTIONS:
        if blobs[name]:
            (out / name).write_bytes(blobs[name])
    (out / "cmdline").write_text(cmdline_of(h) + "\n")
    print(f"unpacked to {out}/")


def cmd_repack(a):
    h, blobs = parse(Path(a.image).read_bytes())
    for name in ("kernel", "ramdisk", "dtb"):
        src = getattr(a, name)
        if src:
            blobs[name] = Path(src).read_bytes()
    if a.cmdline is not None:
        set_cmdline(h, a.cmdline)
    elif a.cmdline_append:
        set_cmdline(h, (cmdline_of(h) + " " + a.cmdline_append).strip())
    img = build(h, blobs)
    # Sanity check: the result must parse back to what we put in.
    h2, b2 = parse(img)
    assert all(b2[n] == blobs[n] for n in SECTIONS)
    Path(a.out).write_bytes(img)
    print(f"wrote {a.out} ({len(img)} bytes, cmdline {cmdline_of(h2)!r})")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("info"); s.add_argument("image"); s.set_defaults(fn=cmd_info)
    s = sub.add_parser("unpack"); s.add_argument("image"); s.add_argument("outdir"); s.set_defaults(fn=cmd_unpack)
    s = sub.add_parser("repack"); s.add_argument("image"); s.add_argument("out")
    s.add_argument("--kernel"); s.add_argument("--ramdisk"); s.add_argument("--dtb")
    g = s.add_mutually_exclusive_group()
    g.add_argument("--cmdline"); g.add_argument("--cmdline-append")
    s.set_defaults(fn=cmd_repack)
    a = p.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
