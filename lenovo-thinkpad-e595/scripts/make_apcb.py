#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build the E595 APCB from AMD's Mandolin APCB (DECISIONS E-006).

The only change: the DIMM SPD SMBus address table (MEM group 0x1704, type
0x31) gets channel B DIMM 0 at 0xA4 (7-bit 0x52), as in Lenovo's APCB.
Everything else stays as AMD built it for the ABL in 3rdparty/amd_blobs.

Usage: make_apcb.py APCB_mandolin.bin OUT.bin
"""
import struct
import sys

MEM_GROUP = 0x1704
DIMM_INFO_SMBUS = 0x31
# (socket, channel, dimm) -> (expected old address, new address)
CHANGES = {(0, 1, 0): (0xA2, 0xA4)}


def chksum(data):
    """APCB header byte 16: makes the byte sum of the whole APCB 0 (util/apcb)."""
    s = sum(data[:16]) + sum(data[17:])
    return (0x100 - (s & 0xff)) & 0xff


def find_type(apcb, group, typ):
    sig, hsz, ver, size = struct.unpack_from("<4sHHI", apcb, 0)
    assert sig == b"APCB" and ver == 0x20, "not an APCB v0x20"
    off = hsz
    while off + 16 <= size:
        _, gid, ghsz, _, _, gsize = struct.unpack_from("<4sHHHHI", apcb, off)
        t = off + ghsz
        while t + 16 <= off + gsize:
            tgid, tid, tsize, _ = struct.unpack_from("<HHHH", apcb, t)
            if tgid == group and tid == typ:
                return t, tsize
            t += (tsize + 3) & ~3
        off += gsize
    raise SystemExit("type %#x/%#x not found" % (group, typ))


def main():
    apcb = bytearray(open(sys.argv[1], "rb").read())
    assert chksum(apcb) == apcb[16], "input checksum invalid"
    t, tsize = find_type(apcb, MEM_GROUP, DIMM_INFO_SMBUS)
    done = set()
    # entries: present, socket, channel, dimm, smbus addr, mux addr, mux ctl, mux ch
    for e in range(t + 16, t + tsize, 8):
        present, sock, ch, dimm, addr = apcb[e:e + 5]
        key = (sock, ch, dimm)
        if present and key in CHANGES:
            old, new = CHANGES[key]
            assert addr == old, "unexpected address %#x for %s" % (addr, key)
            apcb[e + 4] = new
            done.add(key)
            print("socket %d channel %d dimm %d: SPD address %#x -> %#x" % (sock, ch, dimm, old, new))
    assert done == set(CHANGES), "not all changes applied"
    apcb[16] = chksum(apcb)
    assert chksum(apcb) == apcb[16]
    open(sys.argv[2], "wb").write(apcb)


if __name__ == "__main__":
    main()
