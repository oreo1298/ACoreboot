#!/usr/bin/env python3
"""List the groups and types of an AMD APCB v2 (format 0x20) blob.

Read-only structure walk (E-005: only configuration structures are parsed,
AMD code blobs are never inspected).  Usage:
    apcb_dump.py FILE [OFFSET]          # OFFSET: where the APCB starts in FILE
    apcb_dump.py FILE OFFSET --hex G:T  # also hex-dump group G type T
"""
import struct, sys

GROUPS = {0x1701: "PSP", 0x1702: "CCX", 0x1703: "DF", 0x1704: "MEM",
          0x1705: "GNB", 0x1706: "FCH", 0x1707: "CBS", 0x1708: "OEM",
          0x3000: "TOKEN"}

def walk(buf, base):
    sig, hsz, ver, size = struct.unpack_from("<4sHHI", buf, base)
    if sig != b"APCB":
        sys.exit(f"no APCB signature at {base:#x}")
    print(f"APCB at {base:#x}: header {hsz:#x} version {ver:#x} size {size:#x}")
    off = base + hsz
    end = base + size
    out = []
    while off + 16 <= end:
        gsig, gid, ghsz, gver, _, gsize = struct.unpack_from("<4sHHHHI", buf, off)
        if gsize == 0:
            break
        print(f"  group {gsig.decode(errors='replace')} id {gid:#06x} "
              f"({GROUPS.get(gid, '?')}) size {gsize:#x}")
        t = off + ghsz
        gend = off + gsize
        while t + 16 <= gend:
            tgid, tid, tsize, inst = struct.unpack_from("<HHHH", buf, t)
            if tsize == 0:
                break
            print(f"    type {tid:#06x} instance {inst:#x} size {tsize:#x} at {t - base:#x}")
            out.append((tgid, tid, inst, t, tsize))
            t += (tsize + 3) & ~3
        off += gsize
    return out

def main():
    buf = open(sys.argv[1], "rb").read()
    base = int(sys.argv[2], 0) if len(sys.argv) > 2 and not sys.argv[2].startswith("-") else 0
    types = walk(buf, base)
    if "--hex" in sys.argv:
        g, ty = (int(x, 0) for x in sys.argv[sys.argv.index("--hex") + 1].split(":"))
        for tgid, tid, inst, t, tsize in types:
            if tgid == g and tid == ty:
                print(f"-- group {g:#x} type {ty:#x} instance {inst:#x}")
                data = buf[t:t + tsize]
                for i in range(0, len(data), 16):
                    print(f"{i:05x}: " + " ".join(f"{b:02x}" for b in data[i:i + 16]))

if __name__ == "__main__":
    main()
