#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Extract the FSP-M and FSP-S binaries of the vendor firmware (local use only).

The ASUS BIOS 3202 image carries Intel FSP 7.0.78.32 ($CFLFSP$), which it runs
in dispatch mode. coreboot uses 7.0.116.32 from 3rdparty/fsp. For the S3
investigation (DECISIONS.md D-039) the debug variant V runs the vendor's FSP
instead. These are vendor binaries from the owner's board image: they are
written to blobs/ (git-ignored) and never go into the coreboot patch series.

Each firmware volume is located by its FSP information header, checked
(signature, image id, component type, revision, size) and written as is;
cbfstool relocates FSP-M when it is added to CBFS, coreboot relocates FSP-S
when it loads it.

Usage: extract_vendor_fsp.py <vendor 16 MiB image> <output directory>
"""
import os
import struct
import sys

IMAGE_ID = b"$CFLFSP$"
EXPECTED_REV = 0x07004e20          # 7.0.78.32
TYPES = {2: "M", 3: "S"}
FVH_SIG_OFF = 0x28                  # "_FVH" in an EFI firmware volume header


def find_components(img):
    found = {}
    i = img.find(b"FSPH")
    while i != -1:
        if img[i + 0x10:i + 0x18] == IMAGE_ID:
            rev, = struct.unpack_from("<I", img, i + 0x0c)
            size, = struct.unpack_from("<I", img, i + 0x18)
            cattr, = struct.unpack_from("<H", img, i + 0x22)
            kind = TYPES.get(cattr >> 12)
            # The FSP information header follows the FV header (0x94) or an
            # FV header with an extended header (0x104).
            fv = next((i - d for d in (0x94, 0x104)
                       if img[i - d + FVH_SIG_OFF:i - d + FVH_SIG_OFF + 4] == b"_FVH"), None)
            if kind and fv is not None and kind not in found:
                fvlen, = struct.unpack_from("<Q", img, fv + 0x20)
                found[kind] = (fv, size, fvlen, rev)
        i = img.find(b"FSPH", i + 4)
    return found


def main(src, outdir):
    img = open(src, "rb").read()
    comps = find_components(img)
    for kind in ("M", "S"):
        if kind not in comps:
            sys.exit("FSP-%s not found in %s" % (kind, src))
        fv, size, fvlen, rev = comps[kind]
        if rev != EXPECTED_REV:
            sys.exit("FSP-%s revision 0x%08x, expected 0x%08x" % (kind, rev, EXPECTED_REV))
        if fvlen != size:
            sys.exit("FSP-%s: FV length 0x%x != FSP image size 0x%x" % (kind, fvlen, size))
    os.makedirs(outdir, exist_ok=True)
    for kind in ("M", "S"):
        fv, size, _, rev = comps[kind]
        dst = os.path.join(outdir, "Fsp_%s.fd" % kind)
        open(dst, "wb").write(img[fv:fv + size])
        print("FSP-%s %d.%d.%d.%d at image offset 0x%x, 0x%x bytes -> %s" %
              (kind, rev >> 24, (rev >> 16) & 0xff, (rev >> 8) & 0xff, rev & 0xff,
               fv, size, dst))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
