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

The coreboot image puts its EFS at 0xE20000 instead (E-014).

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
  **Confirmed** by the second collection (2026-12-09 14:55): the SMBus scan
  finds SPD EEPROMs at 0x50 and 0x52 (8-bit 0xA0 and 0xA4) and nothing else
  in 0x50-0x57.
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
| (not present) | PCIe | 6 | 1.4 | L1 | on/on | CLK_REQ6 | off |
| (not present) | PCIe | 7 | 1.5 | L1 | on/on | CLK_REQ3 | off |
| SATA bay | SATA | 2..3 | | | | | channel "long" |
| (unused) | UNUSED | 2..3 | 1.7 | | | | |

- The table has these 8 entries in this order. The UNUSED engine describes
  nothing and AGESA ignores it, so `scripts/gen_dxio.py` leaves it out of
  `port_descriptors.c`. The other 7 are transcribed field by field; the
  generator stops if a reserved bit is set.
- The descriptors are consumed by **FSP-S**, so PCIe trains in ramstage
  (coreboot's `mainboard_get_dxio_ddi_descriptors`). Both variants are in the
  port, chosen by `soc_is_reduced_io_sku()`.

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
  eSPI chip-select pins (GPIO30/31) are not in their eSPI function. In the
  second collection the eSPI register block (SPI BAR + 0x10000) reads all
  0xFF: eSPI is not in use.
- **LPC decodes set by Lenovo** (D14F3, from lspci):
  - 0x44 = 0xff03ffd5 and 0x48 = 0x0331ff07;
  - wide I/O 0x1640, 0x0068 and 0x0700;
  - 0x74 = 0x0000000c;
  - no LPC memory range.
  The port enables the KBC (0x60/0x64) and ACPI EC (0x62/0x66) decodes in
  the bootblock, which is all its ACPI code uses. The wide I/O ranges are not
  opened: nothing in the port uses them.
- **ACPI EC:** `PNP0C09` on ports 0x62/0x66, `_GPE` 3. GPE 3 is GEVENT 3, which
  is GPIO22: an input with pull-up, idle high. That makes GPIO22 the EC SCI#.
- **EC RAM map:** the classic ThinkPad layout. The fields the port uses, with
  Lenovo's name and the coreboot H8 name:

  | Offset | Bit | Lenovo | Port | Meaning |
  |---|---|---|---|---|
  | 0x32 | 2 | HWLO | WKLD | wake on lid open |
  | 0x32 | 4 | HWFN | WKFN | wake on Fn key |
  | 0x38 | | HB0S/HB0A | B0ST/B0PR | battery 0 status / present |
  | 0x46 | 2 | HPLD | LIDS | lid open = 1 |
  | 0x46 | 4 | HPAC | HPAC | AC adapter present |
  | 0x81 | | HIID | PAGE | battery information page |

- The EC also has a memory window at 0xFE000000 (fields ACOS, S3ST, TWBT...),
  which Lenovo's ACPI reads. Its decode path is not identified, so the port
  does not use it.
- **Decision** (replaces the first plan of reusing `ec/lenovo/h8` whole):
  - the board has its own `acpi/ec.asl`, with only the EC accesses Lenovo's
    ACPI makes: AC adapter (`_Q26`/`_Q27`), lid (`_Q2A`/`_Q2B`), sleep
    button (`_Q13`), battery events (`_Q22`, `_Q2F`), and the wake enables
    in `_PSW` of LID and SLPB;
  - battery: `ec/lenovo/h8/acpi/battery.asl`, whose only EC write is the
    information page (0x81), as in Lenovo's ACPI;
  - the H8 `ec.asl`, `lid.asl` and `sleepbutton.asl` are **not** used.
    Checked against Lenovo's DSDT: H8 writes 0x50 to EC register 0x2A
    (EVNT) in `_Q27`, which Lenovo never does; its LID and SLPB wake on
    GPE 0x18, Lenovo's on GPE 8 (`_PRW {0x08, 0x03}`); its SLPB `_PSW` also
    writes register 0x83 (FNKY);
  - `h8_enable()` is not called: coreboot makes no EC writes at boot;
  - the fan register (0x2F) is never written: the EC keeps fan control.
- Not replicated yet (E-019): Lenovo's `_PTS`/`_WAK` EC writes (S3 state
  flags), HKEY (`LEN0268`, hotkeys, brightness keys).

## E-011 GPIO — H

- Sources: Lenovo's CPM GPIO init table (`$A10`) and the second collection
  (2026-12-09 14:55, `board-data/dumps/lenovo/2026-12-09-1455-collect`),
  whose IOMUX rows are valid. The first collection's IOMUX rows were not:
  `fch_dump.py` read them with wide loads, and IOMUX returns the addressed
  byte four times. Its control registers were valid and match the second
  collection except for input levels (GPIO23, GPIO74).
- The live IOMUX agrees with the CPM table for 72 of its 73 pins. The
  exception is GPIO6 (below). 80 pins have an IOMUX; the 7 outside the CPM
  table are GPIO40 and GPIO95-100.
- `gpio.c` is generated by `scripts/gen_gpio.py`, which stops if any pin with
  an IOMUX is not accounted for:
  - **bootblock table:** every pin of the CPM table, with its function,
    direction, output level and pulls. Lenovo applies this table in PEI,
    before memory and PCIe training. Entries flagged "keep pad" only select
    the function; their pad bits are the runtime ones.
  - **ramstage table** (mainboard `.init`, before FSP-S trains PCIe): the
    exact runtime register of the pins Lenovo sets after PEI or outside the
    CPM table:
    - GPIO2 (GEVENT8 → GPE 8, lid and sleep button wake) and GPIO22 (GEVENT3 →
      GPE 3, EC SCI#): routed to SCI, falling edge as in the CPM GEVENT table
      (`$A11`: GEVENT 3 and 8 enabled, edge, active low).
    - GPIO6: DEVSLP1 in the CPM table, a GPIO input without pull at runtime
      (no SATA drive is fitted). The runtime state is used.
    - GPIO27: CPM input with pull-down, runtime output high. Lenovo's
      `AmdCpmOemSmm` drives it low together with GPIO40 and GPIO140, so it
      acts as an enable whose S0 level is high. The port sets the S0 level.
    - GPIO40: input without pull at runtime.
- GPIO95-100 (the SoC's SD0 pins; the card reader is on PCIe) are GPIO
  inputs at runtime, pull-down on 95 (SD0_CLK) and pull-up on 96-100. No ACPI
  resource of Lenovo's uses them. coreboot's Picasso support does not declare
  them as pins (its pin list skips 93-112; only their IOMUX values exist), so
  the port leaves them at their default. As inputs in Lenovo's state, they
  drive nothing either way. The first coreboot boot's collection shows
  whether FSP sets them the same way.
- GPIO21 is the Fn-lock LED (Lenovo's ACPI method WFIO drives it). Its
  runtime level only shows the Fn-lock state at capture time, so the port
  keeps the CPM level (output high).
- No pin is driven that Lenovo does not drive: every output in the tables is
  an output in Lenovo's configuration with the same level.

## E-012 USB over-current mapping — M

- OC1/OC2/OC3 (GPIO17/18/24) are in their native function.
- Which ports Lenovo maps to them is not known.
- Ports are left unmapped (USB_OC_NONE). The ports' load switches still
  limit current; the OS just does not get over-current reports.

## E-013 Deferred features

- **Discrete TPM** on the SPI TPM chip select: off in the first port.
- **Power limits:** resolved, see E-020.
- **SMU telemetry calibration:** left at the defaults; Lenovo's values are not
  known.

## E-014 Flash layout and EFS — H

- `board.fmd`:

  | Region | Offset | Size | Contents |
  |---|---|---|---|
  | EC (PRESERVE) | 0x000000 | 0x20000 | first 128 KiB of the owner's dump |
  | RW_MRC_CACHE | 0x020000 | 0x10000 | APOB copy (AMD) |
  | SMMSTORE | 0x030000 | 0x40000 | UEFI variables (EDK2) |
  | FMAP | 0x070000 | 0x1000 | |
  | COREBOOT | 0x071000 | rest | CBFS, PSP/BIOS directories |

- The EC image is 0x0-0x11000; 0x11000-0x20000 is erased in the dump. The
  build copies the whole 128 KiB unchanged (`LENOVO_E595_EC_FIRMWARE`), and
  warns not to flash an image built without it.
- coreboot places the EFS inside CBFS at a fixed offset, so the vendor's slot
  (0x20000) is not available: the port uses 0xE20000
  (`AMD_FWM_POSITION_E20000_DEFAULT`). The PSP searches 0xFA0000, 0xF20000,
  0xE20000, 0xC20000, 0x820000 and 0x020000. `check_rom.py` checks that the
  image has exactly one EFS, at 0xE20000; 0x20000 is erased, so the vendor
  EFS cannot be found.
- EFS SPI settings as in the vendor EFS: read mode 5 (Quad 1-4-4), fast
  speed 0 (66 MHz), no Micron dummy-cycle override (0x45 = 0xFF). Normal
  read, alternate and TPM speeds are 33 MHz, as on AMD Mandolin.

## E-015 LPC SERIRQ — H

The vendor firmware leaves PM 0x54 = 0x90: SERIRQ enabled, continuous mode,
21 frames. The port selects `SERIRQ_CONTINUOUS_MODE`.

## E-016 Thermal — H

- Lenovo's ACPI (DSDT and SSDTs) has **no thermal zone**. The EC runs the fan
  on its own, and the port does not touch it (E-010).
- The SoC's own protections stay as AMD sets them: THERMTRIP and PROCHOT.
  The SMU temperature and power limits are Lenovo's lowest set (E-020).

## E-017 HD Audio verbs — M

- Codec: Conexant CX11880, vendor 0x14f11f86, subsystem 0x17aa0018.
- Pin configuration from the codec dump under the Lenovo BIOS (collection
  2026-12-09, `/proc/asound`): 0x16 = 0x03211040 (headphone), 0x17 =
  0x91170110 (speaker), 0x18 = 0x40f001f0, 0x19 = 0x03a11030 (mic jack),
  0x1a = 0x95a60120 (internal mic), 0x21 = 0x40f001f0.
- Linux shows pin overrides of its driver in the same place, so these values
  may include Linux fixups. Low risk: Linux applies the same fixups again.

## E-018 Build checks (P4) — H

`scripts/build.sh` builds each variant and runs `scripts/check_rom.py`:
16 MiB image; EC region byte-identical to the dump; FMAP as `board.fmd`;
exactly one EFS, at 0xE20000, with the vendor SPI settings; the PSP directory
pointer leads to `$PSP`; the APCB differs from Mandolin's only in the SPD
address byte and the checksum, and is in the image; no serial console;
SERIRQ continuous mode; power and thermal limits equal to Lenovo's set 7
(E-020).

## E-019 Known risks and gaps before the first boot

- **No serial console** is configured; the console is CBMEM only (`cbmem -c`
  after a boot). A hang before the payload leaves no log.
- **EC:** no boot-time EC setup (no `h8_enable`); Lenovo's `_PTS`/`_WAK` EC
  writes are not replicated, so S3 may not work at first. No HKEY: hotkeys
  and brightness keys do not report, and the battery charge thresholds
  (Lenovo's BCTG/BCCS methods, 95/100 % on this laptop) cannot be changed.
  The EC's DYTC requests (queries 0x86, 0x87, 0x8B, 0x8C) are not handled,
  which is why the power limits stay at Lenovo's lowest set (E-020).
- **PCIe power policy** `pspp_policy` is BALANCED as on Mandolin; Lenovo's
  value is not known.
- **USB:** PHY tuning at the SoC defaults; over-current not mapped (E-012).
- **SATA** is enabled. Under Lenovo's firmware the controller was not listed
  on this laptop, which has no SATA drive (E-008).

Settled by the second collection: the pin functions (E-011), the SPD address
of channel B (E-006), the EC bus (E-010).

## E-020 Power and thermal limits — H

- Lenovo sets the APU limits at runtime from ACPI: HKEY method `DYTC` calls
  AMD's `ALIB` function 0x0C with one of eight sets of named values (DSDT,
  BIOS R11ET51W). The names give the meaning: SPL sustained power limit
  (mW), FPP fast PPT (mW), SPP slow PPT (mW), TCL temperature limit (°C), STC
  STAPM time constant (s).

  | Set | SPL | FPP | SPP | TCL | STC | Used for |
  |---|---|---|---|---|---|---|
  | 0 | 12000 | 13000 | 13000 | 70 | 50 | CQL mode |
  | 1 | 15000 | 25000 | 25000 | 80 | 50 | MMC mode 1 |
  | 2 | 25000 | 30000 | 25000 | 90 | 200 | MMC mode 2 |
  | 3 | 25000 | 30000 | 25000 | 90 | 200 | PSC mode 8 |
  | 4 | 25000 | 30000 | 25000 | 90 | 200 | PSC mode 7 |
  | 5 | 15000 | 30000 | 25000 | 80 | 50 | PSC mode 2 |
  | 6 | 22000 | 25000 | 25000 | 90 | 200 | default (`HKEY._INI`) |
  | 7 | 12000 | 12000 | 12000 | 70 | 50 | EC request (LGBF) |

- `HKEY._INI` applies set 6 when the OS loads the ACPI tables. When the EC
  raises query 0x8B, Lenovo's ACPI sets LGBF and switches every mode to set 7
  for power (SPL/FPP/SPP); query 0x8C clears it. Which condition makes the
  EC ask is not known; it may be a power source that cannot deliver more.
- **Decision:** this port does not handle those EC requests yet, so it uses
  set 7 statically, in the devicetree (FSP-M): sustained, fast and slow PPT
  12 W, temperature limit 70 °C, STAPM time constant 50 s. Each is the lowest
  value in any of Lenovo's sets, so the port never exceeds what Lenovo would
  apply. The slow PPT time constant (5 s) is not set by Lenovo; coreboot
  needs it for the PPT limits to apply, and 5 s is what the other Picasso
  laptops in coreboot (google/zork) use. `check_rom.py` checks the values.
- Raising the limits to Lenovo's default (set 6) needs the EC queries 0x8B
  and 0x8C handled first, so that set 7 still applies when the EC asks.
- THERMTRIP and PROCHOT stay as AMD sets them.

## E-021 Display and payloads — H

- The display is brought up by AMD's generic Picasso VBIOS
  (`3rdparty/amd_blobs/picasso/PicassoGenericVbios.bin`, CBFS
  `pci1002,15d8.rom`; the E595's GPU is 1002:15d8). Picasso has no FSP GOP
  in coreboot; its boards (google/zork) run the VBIOS. The Raven2 VBIOS
  (`pci1002,15dd.rom`) is added as well, for Dali parts.
- **A (SeaBIOS):** coreboot's default with SeaBIOS (`NO_GFX_INIT`): SeaBIOS
  runs the VBIOS from CBFS itself and uses VGA text mode. A is the
  first-boot image: the simplest payload, no flash writes from the payload,
  a visible menu as soon as coreboot hands over. It boots BIOS-mode media
  only (a live USB is fine), not a UEFI-only installed system.
- **B (EDK2):** coreboot runs the VBIOS (`VGA_ROM_RUN`) and has it set VESA
  mode 0x118 (1024x768, 32 bpp; `FRAMEBUFFER_SET_VESA_MODE`, as google/zork
  does), which EDK2 uses as its framebuffer. EDK2 writes UEFI variables to
  SMMSTORE through SMM. It boots UEFI installs (the owner's Linux boots
  through UEFI under the Lenovo BIOS).

## E-022 First flash of B: no video — missing FSP and VBIOS — H

- The owner flashed B (built before this entry) and got no video.
- Cause: the images were built without `USE_AMD_BLOBS`. Without it,
  coreboot leaves out FSP-M and FSP-S (`ADD_FSP_BINARIES` off) and the board
  did not add the Picasso VBIOS (`VGA_BIOS` off). Without FSP-M there is no
  memory init: coreboot stops in romstage. Every earlier A and B image had
  this fault; `check_rom.py` did not look at CBFS contents.
- Fix: `common.defconfig` sets `USE_AMD_BLOBS`, `ADD_FSP_BINARIES` and
  `VGA_BIOS` (the board Kconfig also defaults `VGA_BIOS` with AMD blobs, as
  google/zork does). `check_rom.py` now requires fspm.bin, fsps.bin, both
  VBIOS images, romstage, ramstage, payload, DSDT and amdfw in CBFS, and the
  graphics settings of E-021. The old images fail those checks.
- The `.config` diff from enabling `USE_AMD_BLOBS` is only: FSP files added,
  VBIOS added, graphics init per E-021. Nothing else changed.
