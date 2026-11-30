#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Dump the Cannon Point PCH power management (PMC) registers, read-only.

inteltool -p does not support B360, so this reads PWRMBASE + 0x1000..0x1fff
as 32-bit registers through /dev/mem and names the ones used for the S3
investigation (DECISIONS.md D-035/D-036). The offsets are the Cannon Lake
ones from soc/intel/cannonlake/include/soc/pmc.h; PM_CFG/PM_CFG2 follow the
Sunrise Point layout moved up by 0x1800, like the others.

Needs root, and usually iomem=relaxed on the kernel command line.

Usage: pmc_dump.py [--base 0xfe000000]
"""
import argparse
import mmap
import os
import struct
import sys

NAMES = {
    0x1020: "GEN_PMCON_A",
    0x1024: "GEN_PMCON_B",
    0x1048: "ETR",
    0x1810: "PRSTS",
    0x1818: "PM_CFG",
    0x1828: "S3_PWRGATE_POL",
    0x182c: "S4_PWRGATE_POL",
    0x1830: "S5_PWRGATE_POL",
    0x1834: "DSX_CFG",
    0x183c: "PM_CFG2",
    0x18c4: "PMSYNC_TPR_CFG",
    0x18fc: "ACPI_TMR_CTL",
    0x1924: "GBLRST_CAUSE0",
    0x1928: "GBLRST_CAUSE1",
    0x192c: "HPR_CAUSE0",
    0x1b1c: "CPPMVRIC",
    0x1bd8: "ACTL",
}

START, END = 0x1000, 0x2000


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base", type=lambda x: int(x, 0), default=0xfe000000,
                    help="PWRMBASE (default 0xfe000000, as set by coreboot and Intel's code)")
    a = ap.parse_args()
    try:
        fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
        mm = mmap.mmap(fd, END, mmap.MAP_SHARED, mmap.PROT_READ, offset=a.base)
    except OSError as e:
        sys.exit("cannot map PWRMBASE 0x%x: %s (root and iomem=relaxed needed)" % (a.base, e))
    print("PWRMBASE 0x%08x, offsets 0x%x-0x%x" % (a.base, START, END - 4))
    regs = {}
    for off in range(START, END, 4):
        mm.seek(off)
        regs[off] = struct.unpack("<I", mm.read(4))[0]
    if all(v == 0xffffffff for v in regs.values()):
        sys.exit("all registers read 0xffffffff: wrong PWRMBASE?")
    print("\n# named registers")
    for off, name in sorted(NAMES.items()):
        print("0x%04x %-16s 0x%08x" % (off, name, regs[off]))
    v = regs[0x183c]
    print("  PM_CFG2 bit 26 DRAM_RESET_CTL = %d (%s)" %
          ((v >> 26) & 1, "DRAM_RESET# released" if v & (1 << 26) else "DRAM_RESET# asserted"))
    v = regs[0x1020]
    print("  GEN_PMCON_A bit 21 MEM_SR = %d, bit 23 DISB = %d" % ((v >> 21) & 1, (v >> 23) & 1))
    print("\n# all registers (non-zero)")
    for off in range(START, END, 4):
        if regs[off]:
            print("0x%04x 0x%08x" % (off, regs[off]))


if __name__ == "__main__":
    main()
