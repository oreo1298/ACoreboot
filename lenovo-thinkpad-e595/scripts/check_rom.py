#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Check a ThinkPad E595 coreboot image before anyone flashes it.

Usage: check_rom.py coreboot.rom vendor-dump.bin APCB_e595.bin APCB_mandolin.bin .config

Checks (exit status 1 on any failure):
  - 16 MiB image;
  - EC region (0x0-0x20000) byte-identical to the owner's dump;
  - FMAP regions exactly as board.fmd;
  - exactly one EFS, at 0xE20000, with the vendor SPI settings (read mode 5,
    fast speed 0, no Micron dummy-cycle override); no EFS signature left at
    any other location the PSP searches;
  - the EFS PSP directory pointer leads to a "$PSP" directory;
  - the APCB differs from AMD's Mandolin APCB only in the SPD address of
    channel B DIMM 0 (0xA2 -> 0xA4) and the checksum, and is in the image;
  - every file a bootable image needs is in CBFS: FSP-M and FSP-S, both
    AMD VBIOS images (pci1002,15d8.rom for Picasso, the E595's GPU;
    pci1002,15dd.rom for Raven2/Dali), romstage, ramstage, payload, DSDT,
    the AMD firmware;
  - graphics: SeaBIOS runs the VBIOS itself; with EDK2 coreboot runs it and
    sets a VESA framebuffer;
  - .config: no serial console, SERIRQ continuous mode;
  - static.c (next to .config): the power and thermal limits are Lenovo's
    lowest DYTC set (DECISIONS E-020), not higher.
"""
import os
import re
import struct
import sys

SIZE = 16 << 20
EC_END = 0x20000
EFS_AT = 0xE20000
EFS_SEARCH = (0xFA0000, 0xF20000, 0xE20000, 0xC20000, 0x820000, 0x020000)
FMAP_EXPECT = [("SI_ALL", 0x0, 0x1000000), ("EC", 0x0, 0x20000),
               ("RW_MRC_CACHE", 0x20000, 0x10000), ("SMMSTORE", 0x30000, 0x40000),
               ("FMAP", 0x70000, 0x1000), ("COREBOOT", 0x71000, 0xf8f000)]

# Lenovo DYTC set 7 (ACPI HKEY SPL7/FPP7/SPP7/TCL7/STC7); slow PPT time
# constant as on google/zork (Lenovo does not set it)
LIMITS = {"sustained_power_limit_mW": 12000, "fast_ppt_limit_mW": 12000,
          "slow_ppt_limit_mW": 12000, "stapm_time_constant_s": 50,
          "slow_ppt_time_constant_s": 5, "thermctl_limit_degreeC": 70}

CBFS_REQUIRED = ("fspm.bin", "fsps.bin", "pci1002,15d8.rom", "pci1002,15dd.rom",
                 "fallback/romstage", "fallback/ramstage", "fallback/payload",
                 "fallback/dsdt.aml", "apu/amdfw")

fails = []


def check(cond, msg):
    print(("ok    " if cond else "FAIL  ") + msg)
    if not cond:
        fails.append(msg)


def fmap(rom):
    off = rom.find(b"__FMAP__")
    assert off >= 0, "no FMAP"
    _, _, _, base, size, name, nareas = struct.unpack_from("<8sBBQI32sH", rom, off)
    areas = []
    p = off + 8 + 2 + 8 + 4 + 32 + 2
    for _ in range(nareas):
        a_off, a_size, a_name, _flags = struct.unpack_from("<II32sH", rom, p)
        areas.append((a_name.rstrip(b"\0").decode(), a_off, a_size))
        p += 42
    return off, areas


def main():
    rom = open(sys.argv[1], "rb").read()
    dump = open(sys.argv[2], "rb").read()
    apcb = open(sys.argv[3], "rb").read()
    mandolin = open(sys.argv[4], "rb").read()
    config = open(sys.argv[5]).read().splitlines()

    check(len(rom) == SIZE, "image is 16 MiB")
    check(rom[:EC_END] == dump[:EC_END], "EC region 0x0-0x20000 identical to the dump")

    off, areas = fmap(rom)
    check(off == 0x70000, "FMAP at 0x70000")
    check(sorted(areas) == sorted(FMAP_EXPECT), "FMAP regions as board.fmd: %s" % areas)

    for pos in EFS_SEARCH:
        sig = struct.unpack_from("<I", rom, pos)[0]
        if pos == EFS_AT:
            check(sig == 0x55aa55aa, "EFS signature at %#x" % pos)
        else:
            check(sig != 0x55aa55aa, "no EFS signature at %#x" % pos)
    efs = rom[EFS_AT:EFS_AT + 0x50]
    check(efs[0x43] == 5, "EFS SPI read mode 5 (Quad 1-4-4), vendor: %d" % dump[0x20043])
    check(efs[0x44] == 0, "EFS SPI fast speed 0 (66 MHz), vendor: %d" % dump[0x20044])
    check(efs[0x45] == 0xff, "EFS no Micron dummy-cycle override, vendor: %#x" % dump[0x20045])
    psp = struct.unpack_from("<I", efs, 0x14)[0] or struct.unpack_from("<I", efs, 0x10)[0]
    psp_off = psp & (SIZE - 1)
    check(rom[psp_off:psp_off + 4] in (b"$PSP", b"2PSP"),
          "PSP directory at %#x (EFS pointer %#x): %r" % (psp_off, psp, rom[psp_off:psp_off + 4]))

    diff = [i for i in range(max(len(apcb), len(mandolin)))
            if i >= len(apcb) or i >= len(mandolin) or apcb[i] != mandolin[i]]
    check(len(apcb) == len(mandolin) and len(diff) == 2 and diff[0] == 16,
          "APCB differs from Mandolin's in the checksum and one byte: %s" % [hex(d) for d in diff])
    if len(diff) == 2:
        check((mandolin[diff[1]], apcb[diff[1]]) == (0xA2, 0xA4), "APCB SPD address 0xA2 -> 0xA4")
    check(rom.find(apcb) >= 0, "patched APCB is in the image")

    for name in CBFS_REQUIRED:
        check(rom.find(name.encode() + b"\0") >= 0, "CBFS has %s" % name)
    check("CONFIG_ADD_FSP_BINARIES=y" in config, "FSP binaries added")
    check("CONFIG_VGA_BIOS=y" in config, "VBIOS added")
    if "CONFIG_PAYLOAD_SEABIOS=y" in config:
        check("CONFIG_NO_GFX_INIT=y" in config, "SeaBIOS runs the VBIOS")
    else:
        check("CONFIG_VGA_ROM_RUN=y" in config and "CONFIG_VBE_LINEAR_FRAMEBUFFER=y" in config,
              "coreboot runs the VBIOS and sets a VESA framebuffer")

    check("# CONFIG_CONSOLE_SERIAL is not set" in config, "no serial console")
    check("CONFIG_SERIRQ_CONTINUOUS_MODE=y" in config, "SERIRQ continuous mode")

    static = open(os.path.join(os.path.dirname(sys.argv[5]),
                               "mainboard/lenovo/e595/static.c")).read()
    for field, want in LIMITS.items():
        got = re.findall(r"\.%s = (\d+)," % field, static)
        check(got == [str(want)], "%s = %s (Lenovo: %d)" % (field, "/".join(got) or "unset", want))

    if fails:
        print("%d check(s) FAILED" % len(fails))
        sys.exit(1)
    print("all checks passed")


if __name__ == "__main__":
    main()
