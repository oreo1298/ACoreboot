# DECISIONS — ThinkPad E595 coreboot port

Every finding and assumption, with its source and confidence (H/M/L).

## E-001 Platform identification — H

- **Flash:** the owner's dump of a W25Q128FW (1.8 V, 16 MiB), BIOS **R11ET51W**.
  The Lenovo updater `r11uj53w.exe` is an Inno Setup package; it contains BIOS
  R11ET53W (`$0AR1100.FL1`: 0x320-byte header, 16 MiB image, ~605 KiB trailer)
  and the WinFlash/ShellFlash tools.
- **SoC:** the AMD Embedded Firmware Structure at 0x20000 lists a BIOS directory
  for **Family 17h Models 10h-1Fh**. The PSP directory carries SMU firmware for
  two sub-programs, as Raven Ridge/Picasso images do. So the SoC is Ryzen
  3000 mobile, "Picasso".
- **Model:** the BIOS's model table pairs R11ET with "Dooku2/ThinkPad E495" and
  "Jinn2/ThinkPad E595". The owner confirms an **E595**.

## E-002 Embedded controller firmware lives in the SPI flash — H

- Offset 0x0 holds a Microchip EC tag (`01 00 00 3e`: header at 0x100, with a
  CRC). The header at 0x100 starts with `PHCM` (Microchip "MCHP").
- The EC image spans 0x0-0x11000. It is byte-identical in BIOS 1.51 (dump) and
  1.53 (package).
- **Decision:** a coreboot image keeps 0x0-0x11000 exactly as in the owner's
  dump. Nothing coreboot places may overlap 0x0-0x1FFFF.

## E-003 AMD firmware layout of the vendor image — H

| Item | Offset | Notes |
|---|---|---|
| EC firmware | 0x000000-0x011000 | E-002 |
| EFS | 0x020000 | first-generation EFS |
| PSP NVRAM | 0x021000 | 0x20000 |
| PSP L1 dir (`$PSP`) | 0x041000 | 20 entries |
| BIOS L1 dir (`$BHD`) | 0x104000 | APCB, PMU, BIOS_BIN, L2 pointer |
| PSP L2 dir (`$PL2`) | 0x11c000 | 29 entries |
| BIOS L2 dir (`$BL2`) | 0x263000 | adds APOB_NV, UCODE, MP2_CFG |
| UEFI FVs | 0x9c0000-0xdbd000 | |
| BIOS_BIN | 0xe80000, 0x180000 | reset vector at the top of flash |

coreboot's Picasso support can place its EFS at 0x20000, the same place.

## E-004 AMD Platform Secure Boot — H (not enabled)

- **Image:** the BIOS directories contain an OEM BIOS public key (type 0x05)
  but **no BIOS RTM signature** (type 0x07). A PSB-fused CPU refuses to run a
  BIOS without that signature, and Lenovo's own image boots.
- **Running system** (collection 2026-12-09, kernel ccp driver, PSP
  `0000:05:00.2`): `boot_integrity: 0`. The kernel documents this attribute as
  "whether the AMD CPU or APU is used for a hardware root of trust during the
  boot process"; fwupd maps it to its "AMD Platform Secure Boot" check.
- `fused_part: 1` means a production part fused against tampering. It is not
  the PSB fuse.
- `fwupdmgr security` listed "Platform secure boot changed: Enabled → Enabled"
  under *Host Security Events*. That is history from an earlier fwupd run,
  not part of the current report: the current report has no such attribute.
  The same history claims "SPI replay protection: Enabled", which the current
  `rpmc_production_enabled: 0` contradicts. It is not used as evidence.
- `rom_armor_enforced: 0` (no SPI access restriction); `anti_rollback_status: 0`.
- **Conclusion:** PSB is not enabled. The first coreboot boot confirms it.

## E-005 AMD blob licence — H (rule)

- `3rdparty/amd_blobs` may be redistributed unmodified; reverse engineering,
  disassembly and decompilation are not permitted.
- **Rule:** AMD binaries (PSP, ABL, SMU, FSP) are treated as opaque. Only the
  directory and configuration structures (EFS, directories, APCB) are parsed.

## E-006 Memory configuration (APCB) — H

Tool: `scripts/apcb_dump.py` (walks APCB groups/types only, E-005).

- Lenovo's APCB (BIOS dir type 0x60; L2 copy at 0x264000) and
  `APCB_mandolin.bin` (3rdparty/blobs) have the same format (0x20) and the
  same group/type list. Some type sizes differ (FCH, CBS, MEM 0x5b), so
  they come from different AGESA releases.
- Lenovo's ABL is version 18.12.10.00, coreboot's (amd_blobs) is 26.01.28.00.
  FSP-M must read the APOB of its own ABL, so the port uses **coreboot's PSP
  blobs and an APCB built for them**.
- **Board difference that matters** — type 0x31 (DIMM SPD SMBus addresses):

  | socket/channel/DIMM | Lenovo | mandolin |
  |---|---|---|
  | 0/A/0 | 0xA0 | 0xA0 |
  | 0/A/1 | 0xA4 | 0xA4 |
  | 0/B/0 | **0xA4** | 0xA2 |
  | 0/B/1 | 0xA6 | 0xA6 |

  The E595 has one SO-DIMM per channel (DMI: "DIMM 0" in channel A and B).
  Linux bound only the SPD at 0x50 (8-bit 0xA0); it probes 0x50-0x51 for two
  DIMMs, which fits channel B's SPD being at 0x52 (8-bit 0xA4).
  `collect.sh` now probes 0x50-0x57 to confirm.
- Type 0x30 ("SPD info") holds SPD images in both files, with `SpdValid` = 0,
  so the ABL ignores them and reads the SMBus. Lenovo's copy holds the SPD of
  the owner's installed SO-DIMMs (Hynix HMA41GS6AFR8N-TF, with serial
  numbers), written back by the Lenovo BIOS. The extracted Lenovo APCB must
  stay out of git.
- Other differing bytes (DF type 5/6 one byte; MEM type 7/8 six bytes, among
  them a 16-bit value 1200 vs 1600; MEM type 0x52) cannot be identified
  without AMD's APCB definitions. They are not copied.
- **Decision:** `APCB_mandolin.bin` with one change, type 0x31 channel B
  DIMM 0 SMBus address 0xA2 → 0xA4 (`scripts/make_apcb.py`, checked by
  re-reading).

## E-007 Reference build — H

`amd/mandolin` (Picasso CRB) builds unmodified with the existing crossgcc
toolchain and `3rdparty/amd_blobs` at 949f8b2c (log:
`logs/ref-mandolin.log`, not committed).

## E-008 Hardware inventory (collection 2026-12-09) — H

- CPU Ryzen 5 3500U, family 17h model 18h stepping 1 (Picasso B1), microcode
  0x08108102. PSP bootloader 00.08.00.90.
- DMI: 20NF0019US, "ThinkPad E595", BIOS R11ET51W (1.31), EC R11HT51W (string
  at EC RAM 0xF0).
- Memory: 2 × 8 GiB DDR4-2133 SO-DIMM (Hynix), one per channel.
- PCIe (lspci): 01.1 NVMe x4 (Gen3), 01.2 Realtek RTL8111 x1, 01.3 Realtek
  RTS522A card reader x1, 01.6 Intel 9260 Wi-Fi x1 (slot "HotPlug+").
  No SATA controller listed (no SATA drive fitted; the DXIO table has one).
- Displays (DRM): eDP-1 (panel), HDMI-A-1, DP-1, DP-2.
- Audio: Conexant CX11880 (0x14f11f86, subsystem 0x17aa0018) on the
  Picasso HD Audio controller 05:00.6; plus the GPU HDMI/DP codec.
- Input: PS/2 keyboard, Synaptics touchpad and Elan TrackPoint, all through
  the EC (i8042). No I2C HID device.
- TPM: discrete ST TPM 2.0 (`STM7364`, tpm_tis at 0xFED40000); GPIO29 is in
  its SPI_TPM_CS_L function. Deferred (E-013).

## E-009 DXIO, DDI and PCIe clocks (Lenovo CPM tables) — H

Source: the Lenovo PEI module `AmdCpmOemInitPeim` (FFS at 0xedb968) holds
AMD CPM tables with `$Axx` headers. They are OEM data, not AMD code. Two
variants of the DXIO table (`$A26`) and of the PCIe clock table (`$A17`) are
selected by platform mask.

- Variant 0x7f003f (table at 0xeddfb8) has an x8 port on logical lanes 15..8
  and four display outputs. Variant 0x7f003f00 (0xedc060) has an x4 port on
  lanes 8..11 and three outputs, the shape of Raven2 parts, which have fewer
  lanes and display pipes.
- This laptop matches the first variant:
  - the 01.1 root port reports "Width x8";
  - Linux lists four connectors.

Port descriptors used (the first 16 bytes after the flags word match the
FSP `dxio_descriptor` layout):

| Port | Engine | Logical lanes | Dev.Fn | ASPM | L1.1/L1.2 | CLK_REQ | Hotplug |
|---|---|---|---|---|---|---|---|
| NVMe | PCIe | 15..8 (reversed) | 1.1 | L1 | on/on | CLK_REQ2 | off |
| Wi-Fi | PCIe | 0..1 | 1.6 | L1 | on/off | CLK_REQ4 | enhanced |
| Ethernet | PCIe | 4 | 1.2 | L1 | on/on | CLK_REQ0 | off |
| Card reader | PCIe | 5 | 1.3 | L1 | on/on | CLK_REQ1 | off |
| (not present) | PCIe | 6 | 1.4 | | | | |
| (not present) | PCIe | 7 | 1.5 | | | | |
| SATA bay | SATA | 2..3 | | | | | channel "long" |

- Every PCIe port has "turn off unused lanes" set. In both variants, speed is
  "max" and the Gen3 preset is 0.
- DDI: eDP (AUX1/HDP1), HDMI (AUX2/HDP2), DP (AUX3/HDP3), DP (AUX4/HDP4).
- PCIe clock outputs (`$A17` and the live FCH MISC 0x00 = 0x1186c055):
  - GPP_CLK0, CLK1, CLK2 and CLK4 are on CLKREQ# control;
  - CLK3, CLK5 and CLK6 are off.
  - In coreboot's `gpp_clk_config[]` that is [0]=REQ, [1]=REQ, [2]=REQ,
    [3]=OFF, [4]=REQ, [5]=OFF, [6]=OFF.
- The CLK_REQ pins are native in the CPM GPIO table: 92 = CLK_REQ0,
  115 = CLK_REQ1, 116 = CLK_REQ2, 132 = CLK_REQ4.

## E-010 Embedded controller interface — H

- **Bus: LPC.** The CPM GPIO table (`$A10`) puts the LPC pins in their LPC
  functions: LAD0-3, LFRAME#, LDRQ0#, LPCCLK0, SERIRQ, CLKRUN#, LPC_RST#. The
  eSPI chip-select pins (GPIO30/31) are not in their eSPI function.
  `collect.sh` now dumps the eSPI registers as a cross-check.
- **LPC decodes set by Lenovo** (D14F3, from lspci):
  - 0x44 = 0xff03ffd5 and 0x48 = 0x0331ff07;
  - wide I/O 0x1640, 0x0068 and 0x0700;
  - 0x74 = 0x0000000c;
  - no LPC memory range.
- **ACPI EC:** `PNP0C09` on ports 0x62/0x66, `_GPE` 3. GPE 3 is GEVENT 3, which
  is GPIO22: an input with pull-up, idle high. That makes GPIO22 the EC SCI#.
- **EC RAM map:** the classic ThinkPad layout, the same field names and
  offsets as coreboot's `ec/lenovo/h8` ASL (HKEY `LEN0268`, query events,
  battery through the EC page at 0x81, fan and thermal readouts).
- The EC also has a memory window at 0xFE000000 (fields ACOS, S3ST, TWBT...),
  which Lenovo's ACPI reads. Its decode path is not identified, so the port
  does not use it.
- **Decision:**
  - use coreboot's H8 ACPI code for EC, battery, AC, LID, HKEY and thermal;
  - do **not** run the H8 boot-time configuration writes (`h8_enable`),
    because they were written for other EC firmware;
  - any EC write must be one Lenovo's ACPI also makes.

## E-011 GPIO — M (IOMUX to be confirmed)

- The control registers (FCH 0x1500+) were captured correctly.
  `scripts/gpio_decode.py` decodes them next to Lenovo's CPM GPIO init table.
- The IOMUX block in collection 2026-12-09 is **invalid**: `fch_dump.py` read it
  with wide loads, and IOMUX returns the addressed byte four times. Fixed (byte
  loads); the next collection gives the real functions. Until then, the CPM
  table's function per pin is used, as it is the configuration Lenovo applies
  at boot.
- Pins whose runtime state differs from the CPM init table (changed later by
  Lenovo code):
  - GPIO21: CPM output high, runtime output low;
  - GPIO27: CPM input with pull-down, runtime output high.
  Their role is not yet identified. The port uses the runtime state.

## E-012 USB over-current mapping — M

- OC1/OC2/OC3 (GPIO17/18/24) are in their native function.
- Which ports Lenovo maps to them is not known.
- Ports are left unmapped (USB_OC_NONE). The ports' load switches still
  limit current; the OS just does not get over-current reports.

## E-013 Deferred features

- **Discrete TPM** on the SPI TPM chip select: off in the first port.
- **Power limits:** STAPM/PPT values are left at the SoC defaults (0 in the
  devicetree) until Lenovo's values are read with `ryzenadj --info` (added to
  `collect.sh`). AMD's default for this OPN is within the part's rating.
- **SMU telemetry calibration:** left at the defaults; Lenovo's values are not
  known.
