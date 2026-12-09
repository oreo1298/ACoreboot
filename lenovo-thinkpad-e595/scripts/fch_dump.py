#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Dump AMD FCH registers through the ACPI MMIO window, read-only.

Reads blocks of the Picasso FCH ACPI MMIO space (0xFED80000) through /dev/mem:
SMI, PM, IOMUX (pad function per GPIO), MISC, GPIO (control register per
GPIO) and AOAC, then the eSPI controller registers (SPI BAR + 0x10000).
Nothing is written. Needs root, and usually iomem=relaxed on the kernel
command line because the pinctrl driver claims the GPIO block.

Byte-wide blocks are read one byte at a time: a wider read of the IOMUX
block returns the addressed byte repeated, not four registers.

Usage: fch_dump.py
"""
import mmap
import os
import struct
import sys

BASE = 0xFED80000
SIZE = 0x2000
BLOCKS = [
    ("SMI", 0x0200, 0x0100, 4),
    ("PM", 0x0300, 0x0100, 1),
    ("IOMUX", 0x0D00, 0x0100, 1),
    ("MISC", 0x0E00, 0x0100, 4),
    ("GPIO", 0x1500, 0x0400, 4),
    ("AOAC", 0x1E00, 0x0100, 1),
]


def main():
    try:
        fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
        mm = mmap.mmap(fd, SIZE, mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
    except OSError as e:
        sys.exit("cannot map FCH ACPI MMIO 0x%x: %s (root and iomem=relaxed needed)" % (BASE, e))
    print("FCH ACPI MMIO base 0x%08x" % BASE)
    for name, off, size, width in BLOCKS:
        print("\n# %s 0x%04x-0x%04x" % (name, off, off + size - 1))
        if width == 4:
            for i in range(0, size, 4):
                mm.seek(off + i)
                v = struct.unpack("<I", mm.read(4))[0]
                idx = " GPIO%-3d" % (i // 4) if name == "GPIO" else ""
                print("0x%04x%s 0x%08x" % (off + i, idx, v))
        else:
            for i in range(0, size, 16):
                # mm[n] is a single byte load; mm.read() may copy wider words
                row = [mm[off + i + j] for j in range(16)]
                print("0x%04x %s" % (off + i, " ".join("%02x" % b for b in row)))
    mm.close()
    os.close(fd)
    dump_espi()


def dump_espi():
    """eSPI controller registers, at the SPI BAR (LPC D14F3x0A0) + 0x10000."""
    try:
        with open("/sys/bus/pci/devices/0000:00:14.3/config", "rb") as f:
            cfg = f.read(0x100)
    except OSError as e:
        print("\n# eSPI: cannot read LPC config space: %s" % e)
        return
    spi_bar = struct.unpack_from("<I", cfg, 0xA0)[0] & 0xFFFFFF00
    print("\n# LPC D14F3xA0 SPI BAR 0x%08x" % spi_bar)
    if not spi_bar:
        return
    base = spi_bar + 0x10000
    try:
        fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
        mm = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
    except OSError as e:
        print("# eSPI: cannot map 0x%x: %s" % (base, e))
        return
    print("# eSPI 0x%08x + 0x00-0x7f" % base)
    for i in range(0, 0x80, 4):
        mm.seek(i)
        print("0x%02x 0x%08x" % (i, struct.unpack("<I", mm.read(4))[0]))
    mm.close()
    os.close(fd)


if __name__ == "__main__":
    main()
