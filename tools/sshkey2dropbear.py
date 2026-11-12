#!/usr/bin/env python3
"""Convert an unencrypted OpenSSH ed25519 private key to dropbear's format.

The RAM image would otherwise generate a new SSH host key on every boot,
which makes ssh warn about a changed host key each time. build.sh creates
one key per build directory with ssh-keygen and converts it with this.

  sshkey2dropbear.py <openssh_ed25519_key> <dropbear_ed25519_host_key>

Dropbear's format: string "ssh-ed25519", uint32 64, 32-byte seed, 32-byte
public key (see buf_put_ed25519_priv_key in dropbear's ed25519.c).
"""
import base64
import struct
import sys


def read_string(buf, off):
    (n,) = struct.unpack_from(">I", buf, off)
    return buf[off + 4:off + 4 + n], off + 4 + n


def ssh_string(b):
    return struct.pack(">I", len(b)) + b


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    text = open(sys.argv[1]).read()
    body = "".join(l for l in text.splitlines() if not l.startswith("-----"))
    blob = base64.b64decode(body)
    magic = b"openssh-key-v1\0"
    if not blob.startswith(magic):
        sys.exit("not an OpenSSH private key")
    off = len(magic)
    cipher, off = read_string(blob, off)
    kdf, off = read_string(blob, off)
    _, off = read_string(blob, off)            # kdf options
    (nkeys,) = struct.unpack_from(">I", blob, off); off += 4
    if cipher != b"none" or kdf != b"none" or nkeys != 1:
        sys.exit("key must be unencrypted and contain exactly one key")
    _, off = read_string(blob, off)            # public key blob
    priv, _ = read_string(blob, off)           # private section

    p = 0
    c1, c2 = struct.unpack_from(">II", priv, p); p += 8
    if c1 != c2:
        sys.exit("corrupt key (check ints differ)")
    ktype, p = read_string(priv, p)
    if ktype != b"ssh-ed25519":
        sys.exit(f"not an ed25519 key: {ktype!r}")
    pub, p = read_string(priv, p)
    sk, p = read_string(priv, p)               # 32-byte seed + 32-byte public key
    if len(pub) != 32 or len(sk) != 64 or sk[32:] != pub:
        sys.exit("unexpected ed25519 key layout")

    out = ssh_string(b"ssh-ed25519") + struct.pack(">I", 64) + sk[:32] + pub
    with open(sys.argv[2], "wb") as f:
        f.write(out)


if __name__ == "__main__":
    main()
