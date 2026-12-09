#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Generate the E595 coreboot GPIO tables from Lenovo's own configuration.

Usage: gen_gpio.py fch.txt vendor-dump.bin picasso-gpio.h > gpio.c

Sources, in order of authority (DECISIONS.md E-011):
  1. Lenovo's AMD CPM GPIO init table ($A10 in AmdCpmOemInitPeim). It is
     applied in PEI, before memory and PCIe training, so it becomes the
     bootblock table: function (IOMUX), direction, output level and pulls.
     Entries flagged "keep pad" only select the function; their pad bits
     are taken from the runtime register so they are left as Lenovo leaves
     them.
  2. The runtime control registers (collect.sh fch.txt) for the pins Lenovo
     changes after PEI:
       GPIO2  - GEVENT8 -> GPE 8 (lid / sleep button wake), exact register
       GPIO22 - GEVENT3 -> GPE 3 (EC SCI), exact register
       GPIO27 - output high in S0 (input/pull-down in the CPM table; Lenovo's
                AmdCpmOemSmm drives it low together with GPIO40/140, so it
                behaves as an enable whose S0 level is high)
     They go into the ramstage table, applied in the mainboard init before
     FSP-S trains PCIe. GEVENT trigger (falling edge) is from the CPM GEVENT
     table ($A11).
GPIO21 (Fn-lock LED, driven by Lenovo's ACPI WFIO method) keeps the CPM level:
the runtime level only reflects the Fn-lock state at capture time.
Pins absent from the CPM table are not touched.
"""
import re
import struct
import sys

CPM_GPIO_TABLE = 0xedf940          # "$A10"

# Bits coreboot writes (PAD_CFG_MASK without the W1C status bits)
DEB_MASK = 0xff
TRIG_LEVEL = 1 << 8
ACTIVE_MASK = 3 << 9
INT_STS = 1 << 11
INT_DEL = 1 << 12
WAKE_S0I3, WAKE_S3, WAKE_S45 = 1 << 13, 1 << 14, 1 << 15
PU, PD = 1 << 20, 1 << 21
OUT_VAL, OUT_EN = 1 << 22, 1 << 23

RAMSTAGE_SCI = {2: "EDGE_LOW", 22: "EDGE_LOW"}   # pin -> GEVENT trigger ($A11)
RAMSTAGE_RUNTIME = {27}


def cpm_table(path):
    d = open(path, "rb").read()
    t = d[CPM_GPIO_TABLE:CPM_GPIO_TABLE + 0x410]
    assert t[:4] == b"$A10", "CPM GPIO table not found"
    out = []
    for i in range(16, len(t), 4):
        pin, s = struct.unpack_from("<HH", t, i)
        if pin == 0xff:
            break
        out.append((pin, s))
    return out


def runtime_regs(path):
    regs = {}
    for line in open(path):
        m = re.match(r"0x(1[5-8][0-9a-f]{2}) GPIO(\d+)\s+0x([0-9a-f]{8})", line)
        if m:
            regs[int(m.group(2))] = int(m.group(3), 16)
    return regs


def mux_names(path):
    names = {}
    for line in open(path):
        m = re.match(r"#define GPIO_(\d+)_IOMUX_(\w+)\s+(\d+)", line)
        if m:
            names[(int(m.group(1)), int(m.group(3)))] = m.group(2)
    return names


def pull(v):
    if v & PU and v & PD:
        raise ValueError("both pulls")
    return "PULL_UP" if v & PU else "PULL_DOWN" if v & PD else "PULL_NONE"


def control_expr(v):
    """Exact C expression for the coreboot-writable bits of a register."""
    parts = []
    if v & PU:
        parts.append("GPIO_PULLUP_ENABLE")
    if v & PD:
        parts.append("GPIO_PULLDOWN_ENABLE")
    if v & OUT_EN:
        parts.append("GPIO_OUTPUT_OUT_HIGH" if v & OUT_VAL else "GPIO_OUTPUT_OUT_LOW")
    parts.append("GPIO_TRIGGER_LEVEL" if v & TRIG_LEVEL else "GPIO_TRIGGER_EDGE")
    parts.append(("GPIO_ACTIVE_HIGH", "GPIO_ACTIVE_LOW", "GPIO_ACTIVE_BOTH", "?")[(v >> 9) & 3])
    if v & INT_STS:
        parts.append("GPIO_INT_ENABLE_STATUS")
    if v & INT_DEL:
        parts.append("GPIO_INT_ENABLE_DELIVERY")
    for b, n in ((WAKE_S0I3, "GPIO_WAKE_S0i3"), (WAKE_S3, "GPIO_WAKE_S3"),
                 (WAKE_S45, "GPIO_WAKE_S4_S5")):
        if v & b:
            parts.append(n)
    if v & DEB_MASK:
        raise ValueError("debounce bits set; not handled")
    return " | ".join(parts)


def early_entry(pin, s, rt, names):
    mux = (s >> 8) & 3
    assert s & 0x0800, "GPIO%d: CPM entry without IOMUX" % pin
    func = names[(pin, mux)]
    pinname = "GPIO_%d" % pin
    if s & 0x08:                       # keep pad: function only
        out = ("HIGH" if rt & OUT_VAL else "LOW") if rt & OUT_EN else None
        if func == "GPIOxx":
            raise ValueError("GPIO%d keep-pad with GPIO function" % pin)
        if out:
            return "PAD_NFO(%s, %s, %s)" % (pinname, func, out), "keep pad (runtime %08x)" % rt
        return "PAD_NF(%s, %s, %s)" % (pinname, func, pull(rt)), "keep pad (runtime %08x)" % rt
    p = "PULL_UP" if s & 0x20 else "PULL_DOWN" if s & 0x40 else "PULL_NONE"
    if s & 0x02:                       # input
        if func == "GPIOxx":
            return "PAD_GPI(%s, %s)" % (pinname, p), "CPM %04x" % s
        return "PAD_NF(%s, %s, %s)" % (pinname, func, p), "CPM %04x" % s
    lvl = "HIGH" if s & 0x01 else "LOW"
    if func == "GPIOxx":
        if p != "PULL_NONE":
            # PAD_GPO cannot carry a pull; keep Lenovo's pull bit as well
            return ("PAD_CFG_STRUCT(%s, %s_IOMUX_GPIOxx, GPIO_OUTPUT_OUT_%s | GPIO_%s)"
                    % (pinname, pinname, lvl, {"PULL_UP": "PULLUP_ENABLE",
                                                "PULL_DOWN": "PULLDOWN_ENABLE"}[p]),
                    "CPM %04x" % s)
        return "PAD_GPO(%s, %s)" % (pinname, lvl), "CPM %04x" % s
    return "PAD_NFO(%s, %s, %s)" % (pinname, func, lvl), "CPM %04x" % s


def main():
    regs = runtime_regs(sys.argv[1])
    cpm = cpm_table(sys.argv[2])
    names = mux_names(sys.argv[3])

    early, late = [], []
    for pin, s in sorted(cpm):
        rt = regs[pin]
        early.append((pin,) + early_entry(pin, s, rt, names))
        if pin in RAMSTAGE_SCI:
            ctl = control_expr(rt)
            late.append((pin, "PAD_CFG_STRUCT_FLAGS(GPIO_%d, GPIO_%d_IOMUX_GPIOxx,\n\t\t%s,\n\t\t"
                         "GPIO_FLAG_EVENT_TRIGGER_%s | GPIO_FLAG_SCI)"
                         % (pin, pin, ctl, RAMSTAGE_SCI[pin]),
                         "runtime %08x" % rt))
        elif pin in RAMSTAGE_RUNTIME:
            late.append((pin, "PAD_CFG_STRUCT(GPIO_%d, GPIO_%d_IOMUX_GPIOxx,\n\t\t%s)"
                         % (pin, pin, control_expr(rt)), "runtime %08x" % rt))

    print("/* SPDX-License-Identifier: GPL-2.0-only */")
    print()
    print("/*")
    print(" * Generated by lenovo-thinkpad-e595/scripts/gen_gpio.py from Lenovo's CPM")
    print(" * GPIO table and the runtime GPIO registers of the vendor firmware.")
    print(" * Do not edit by hand; see DECISIONS.md E-011.")
    print(" */")
    print()
    print("#include <amdblocks/gpio.h>")
    print("#include <soc/gpio.h>")
    print("#include <types.h>")
    print('#include "gpio.h"')
    print()
    print("/* Lenovo's PEI configuration (CPM GPIO init table) */")
    print("static const struct soc_amd_gpio early_gpio_table[] = {")
    for pin, expr, note in early:
        print("\t/* GPIO%d: %s */" % (pin, note))
        print("\t%s," % expr)
    print("};")
    print()
    for name, comment, rows in (
            ("gpio_table", "Pins Lenovo changes after PEI (runtime registers)", late),):
        print("/* %s */" % comment)
        print("static const struct soc_amd_gpio %s[] = {" % name)
        for pin, expr, note in rows:
            print("\t/* GPIO%d: %s */" % (pin, note))
            print("\t%s," % expr)
        print("};")
        print()
    print("void mainboard_program_early_gpios(void)")
    print("{")
    print("\tgpio_configure_pads(early_gpio_table, ARRAY_SIZE(early_gpio_table));")
    print("}")
    print()
    print("void mainboard_program_gpios(void)")
    print("{")
    print("\tgpio_configure_pads(gpio_table, ARRAY_SIZE(gpio_table));")
    print("}")



if __name__ == "__main__":
    main()
