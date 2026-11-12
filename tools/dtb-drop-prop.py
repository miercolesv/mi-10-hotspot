#!/usr/bin/env python3
"""Remove a property from every node with a given compatible, in a file of
one or more concatenated flattened device trees (the DTB section of an
Android boot image).

The property is overwritten in place with FDT_NOP tokens, as libfdt's
fdt_nop_property() does: no offsets or sizes change, so nothing else in
the blob is touched.

  dtb-drop-prop.py <in.dtb> <out.dtb> <compatible> <property>

Used to drop "cnss-daemon-support" from the QCA6390 node: with it the
driver tells the Wi-Fi firmware to expect a second QMI client (Android's
cnss-daemon) and the firmware waits for it forever.
"""
import struct
import sys

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9


def align4(n):
    return (n + 3) & ~3


def patch_blob(blob, compatible, prop):
    magic, total, off_struct, off_strings = struct.unpack_from(">IIII", blob, 0)
    assert magic == FDT_MAGIC
    size_struct = struct.unpack_from(">I", blob, 36)[0]
    end_struct = off_struct + size_struct

    def string_at(nameoff):
        s = off_strings + nameoff
        return blob[s:blob.index(b"\0", s)].decode()

    # pass 1: find nodes (by struct offset) whose compatible list contains `compatible`,
    # and the property occurrences per node
    stack = []          # [node_start_offset]
    matches = {}        # node offset -> True if compatible matches
    props = []          # (node offset, prop offset, prop total length)
    p = off_struct
    while p < end_struct:
        (tok,) = struct.unpack_from(">I", blob, p)
        if tok == FDT_BEGIN_NODE:
            name_end = blob.index(b"\0", p + 4)
            stack.append(p)
            p = align4(name_end + 1)
        elif tok == FDT_END_NODE:
            stack.pop()
            p += 4
        elif tok == FDT_PROP:
            length, nameoff = struct.unpack_from(">II", blob, p + 4)
            name = string_at(nameoff)
            data = blob[p + 12:p + 12 + length]
            if name == "compatible" and compatible.encode() in data.split(b"\0"):
                matches[stack[-1]] = True
            if name == prop:
                props.append((stack[-1], p, 12 + align4(length)))
            p += 12 + align4(length)
        elif tok == FDT_NOP:
            p += 4
        elif tok == FDT_END:
            break
        else:
            raise ValueError(f"bad FDT token {tok:#x} at {p:#x}")

    out = bytearray(blob)
    removed = 0
    for node, at, length in props:
        if matches.get(node):
            out[at:at + length] = struct.pack(">I", FDT_NOP) * (length // 4)
            removed += 1
    return bytes(out), removed, len(matches)


def main():
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    src, dst, compatible, prop = sys.argv[1:]
    data = open(src, "rb").read()
    out = bytearray()
    off = n = total_removed = 0
    while off < len(data):
        magic, total = struct.unpack_from(">II", data, off)
        if magic != FDT_MAGIC:
            # trailing padding after the last blob is copied unchanged
            out += data[off:]
            break
        patched, removed, nodes = patch_blob(data[off:off + total], compatible, prop)
        n += 1
        print(f"dtb {n}: {nodes} '{compatible}' node(s), removed '{prop}' {removed}x")
        total_removed += removed
        out += patched
        off += total
    if not total_removed:
        sys.exit(f"'{prop}' not found in any '{compatible}' node")
    assert len(out) == len(data)
    open(dst, "wb").write(out)


if __name__ == "__main__":
    main()
