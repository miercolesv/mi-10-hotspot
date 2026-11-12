#!/usr/bin/env python3
"""Turn an OpenWrt rootfs tarball into a gzip'd initramfs (newc cpio).

Runs without root: ownership is forced to root:root and the /dev/console
node the kernel wants before init starts is written straight into the
archive. Kernel modules and /boot from OpenWrt's own kernel are dropped,
since the phone boots the LineageOS kernel.

  mkinitramfs.py <rootfs.tar.gz> <initramfs.cpio.gz>
"""
import gzip
import stat
import sys
import tarfile

EXCLUDE_PREFIXES = ("lib/modules/", "boot/")
EXCLUDE_EXACT = {"lib/modules", "boot"}


class Cpio:
    def __init__(self, fh):
        self.fh = fh
        self.ino = 1
        self.names = set()

    def _pad(self, n):
        self.fh.write(b"\0" * ((4 - n % 4) % 4))

    def add(self, name, mode, data=b"", mtime=0, nlink=1, rdev=(0, 0)):
        name_b = name.encode() + b"\0"
        hdr = "070701" + "".join(f"{v:08x}" for v in (
            self.ino, mode, 0, 0, nlink, int(mtime), len(data),
            0, 0, rdev[0], rdev[1], len(name_b), 0))
        self.fh.write(hdr.encode() + name_b)
        self._pad(110 + len(name_b))
        self.fh.write(data)
        self._pad(len(data))
        self.ino += 1
        self.names.add(name)

    def trailer(self):
        self.ino = 0
        self.add("TRAILER!!!", 0)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, dst = sys.argv[1:]
    tar = tarfile.open(src)
    members = tar.getmembers()
    by_name = {m.name.lstrip("./").rstrip("/"): m for m in members}

    with gzip.GzipFile(dst, "wb", compresslevel=9, mtime=0) as gz:
        out = Cpio(gz)
        for m in members:
            name = m.name.lstrip("./").rstrip("/")
            if not name or name in EXCLUDE_EXACT or name.startswith(EXCLUDE_PREFIXES):
                continue
            perm = m.mode & 0o7777
            if m.isdir():
                out.add(name, stat.S_IFDIR | perm, mtime=m.mtime, nlink=2)
            elif m.issym():
                out.add(name, stat.S_IFLNK | 0o777, m.linkname.encode(), m.mtime)
            elif m.islnk():
                # Hard link: store a full copy of the target's contents.
                target = by_name[m.linkname.lstrip("./")]
                out.add(name, stat.S_IFREG | (target.mode & 0o7777),
                        tar.extractfile(target).read(), m.mtime)
            elif m.isreg():
                out.add(name, stat.S_IFREG | perm, tar.extractfile(m).read(), m.mtime)
            elif m.ischr() or m.isblk():
                kind = stat.S_IFCHR if m.ischr() else stat.S_IFBLK
                out.add(name, kind | perm, mtime=m.mtime, rdev=(m.devmajor, m.devminor))
            elif m.isfifo():
                out.add(name, stat.S_IFIFO | perm, mtime=m.mtime)

        if "init" not in out.names:
            sys.exit("rootfs has no /init; is this an OpenWrt rootfs?")
        if "dev" not in out.names:
            out.add("dev", stat.S_IFDIR | 0o755, nlink=2)
        if "dev/console" not in out.names:
            out.add("dev/console", stat.S_IFCHR | 0o600, rdev=(5, 1))
        out.trailer()
    print(f"wrote {dst} ({len(out.names) - 1} entries)")


if __name__ == "__main__":
    main()
