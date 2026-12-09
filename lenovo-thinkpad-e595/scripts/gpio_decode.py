#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Decode the FCH GPIO control registers from a collect.sh fch.txt dump.

Usage: gpio_decode.py fch.txt [vendor-dump.bin]

With the vendor flash dump, the AMD CPM GPIO init table ($A10) of the Lenovo
BIOS is decoded next to each pin, to cross-check the IOMUX function.
Bit layout of the control register: coreboot src/soc/amd/common/block/
include/amdblocks/gpio_defs.h.
"""
import re
import struct
import sys

PICASSO_PINS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 18, 19,
                20, 21, 22, 23, 24, 26, 27, 29, 30, 31, 32, 40, 42, 67, 68, 69, 70,
                74, 75, 76, 84, 85, 86, 87, 88, 89, 90, 91, 92, 104, 105, 106, 107,
                108, 109, 113, 114, 115, 116, 120, 121, 129, 130, 131, 132, 135, 136,
                137, 138, 139, 140, 141, 142, 143, 144]
CPM_GPIO_TABLE = 0xedf940   # "$A10" in R11ET51W (E-009)


def decode(v):
    f = []
    if v & (1 << 23):
        f.append("OUT=%d" % ((v >> 22) & 1))
    else:
        f.append("IN")
    f.append("pin=%d" % ((v >> 16) & 1))
    if v & (1 << 20):
        f.append("PU")
    if v & (1 << 21):
        f.append("PD")
    if v & (1 << 11):
        trig = "level" if v & (1 << 8) else "edge"
        act = ("high", "low", "both", "?")[(v >> 9) & 3]
        f.append("INT_STS(%s,%s)%s" % (trig, act, "+DELIVER" if v & (1 << 12) else ""))
    wake = [n for b, n in ((13, "S0i3"), (14, "S3"), (15, "S4/S5")) if v & (1 << b)]
    if wake:
        f.append("WAKE(" + ",".join(wake) + ")")
    if v & 0xff:
        f.append("deb=%#x" % (v & 0xff))
    return " ".join(f)


def cpm_table(path):
    d = open(path, "rb").read()
    t = d[CPM_GPIO_TABLE:CPM_GPIO_TABLE + 0x410]
    if t[:4] != b"$A10":
        return {}
    out = {}
    for i in range(16, len(t), 4):
        pin, s = struct.unpack_from("<HH", t, i)
        if pin == 0xff:
            break
        out[pin] = s
    return out


def main():
    regs = {}
    for line in open(sys.argv[1]):
        m = re.match(r"0x(1[5-8][0-9a-f]{2}) GPIO(\d+)\s+0x([0-9a-f]{8})", line)
        if m:
            regs[int(m.group(2))] = int(m.group(3), 16)
    cpm = cpm_table(sys.argv[2]) if len(sys.argv) > 2 else {}
    for p in PICASSO_PINS:
        v = regs.get(p)
        if v is None:
            continue
        c = cpm.get(p)
        cs = ""
        if c is not None:
            cs = " | CPM mux=%d %s%s%s" % ((c >> 8) & 3,
                                         "keep-pad" if c & 8 else ("IN" if c & 2 else "OUT=%d" % (c & 1)),
                                         " PU" if c & 0x20 else "", " PD" if c & 0x40 else "")
        print("GPIO%-3d %08x %s%s" % (p, v, decode(v), cs))


if __name__ == "__main__":
    main()
