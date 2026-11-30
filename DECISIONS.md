# DECISIONS — ASUS PRIME B360M-C coreboot port

Every assumption, and every value that does not come straight from your hardware,
is listed here with its source, a confidence level and how to check it on the board.

Confidence: **H** high (vendor firmware is unambiguous, or Intel docs/spec),
**M** medium (one indirect source, or reference-board convention),
**L** low (best guess, chosen to be the safe option).

"Vendor image" always means `board-data/vendor/PRIME-B360M-C-ASUS-3202.CAP`
(BIOS 3202, 2021-07-10). It is the only input that was provided.

## D-000 Input gap: no hardware dumps at all — H

- **Situation:** `board-data/` held no `notes.md`, no `dumps/` and no external-programmer
  dump. The only upload was the ASUS update capsule (`.CAP` plus `BIOSRenamer.exe`, which
  I deleted).
- **What I did:** derived everything I could from the vendor image instead
  (descriptor, ME, GbE, VBT, GPIO table, HDA verbs, Super I/O init, SMBIOS slot and port
  tables, DSDT). Everything else comes from reference boards or is set to a safe default,
  and the entries below say which.
- **Verify:** bring the dumps listed in BRINGUP.md §7, especially
  `inteltool -G`, `lspci -nnvvv -t`, `superiotool -deV` and the external SPI dump.

## D-001 Capsule = full SPI image — H

- **Finding:** the `.CAP` is a 0x800-byte AMI capsule header followed by a complete
  16 MiB image. The flash descriptor signature sits at 0x810.
- **Use:** `scripts/extract_blobs.sh` strips the header and extracts the regions to
  `blobs/`.
- **Source priority:** if you drop your own 16 MiB programmer dump (`*.bin` or `*.rom`)
  into `board-data/vendor/`, it is used instead of the capsule.

## D-002 GbE region from the capsule is a template — H

- **Finding:** the capsule's GbE region has the ASUS placeholder MAC `88:88:88:88:87:88`.
  The NVM checksum word (0x3F) is `0xFFFF`; with the "checksum valid" bit (word 0x03
  bit 0) clear, Linux e1000e recomputes the checksum on first probe.
- **Consequence:** flashing a full image built from the capsule replaces your board's
  real MAC with the placeholder. LAN should still work, but every board built this way
  gets the same MAC.
- **Mitigation:**
  1. Flash the BIOS region only (keeps your IFD, ME and GbE). This is the default
     procedure in BRINGUP.md.
  2. Or put your SPI dump into `board-data/vendor/`.
  3. Or build with `MAC=<sticker MAC> scripts/build.sh`; `scripts/gbe_mac.py` sets the
     MAC and fixes the checksum.

## D-003 Flash descriptor left byte-identical — H

- **Finding:** coreboot's default `UNLOCK_FLASH_REGIONS` rewrote FLMSTR1-5 to
  `0xffffffff`.
- **Decision:** set `CONFIG_DO_NOT_TOUCH_DESCRIPTOR_REGION=y`. `scripts/build.sh`
  checks that the descriptor in every ROM is byte-identical to `blobs/descriptor.bin`.
- **Exception:** variant D, where exactly one byte (the HAP strap) may differ, and the
  build checks that too.
- **Consequence:** host write access stays as the vendor set it (IFD and ME read-only,
  BIOS and GbE writable). Internal flashing works only for the BIOS region; a full image
  needs the external programmer.

## D-004 ME firmware — H

- **Finding:** CSME 12.0.64.1551 (consumer), taken unmodified from the capsule.
- **Difference from your board:** your board's ME region also holds runtime state in MFS.
  The capsule's copy is factory-fresh, so a full-image flash resets ME state (harmless
  for coreboot).
- **Variant D:** `me_cleaner -S` sets only the HAP bit and does not touch the ME
  partitions.

## D-005 Boot Guard — H (for "not provisioned in firmware")

- **Finding:** the FIT has 1 header plus 4 microcode entries. There is no Startup ACM
  (type 2), no Key Manifest (0x0B) and no Boot Policy Manifest (0x0C).
- **Reasoning:** a board with Boot Guard fused on cannot boot without an ACM, KM and BPM.
  The vendor firmware boots, so verified/measured Boot Guard is not active.
- **Not checked:** the fuse state (`intelmetool -b`). Please bring it.

## D-006 GPIO table source — M-H

- **Source:** board PEIM `2accd044-284c-432f-9a1a-4cde31036c9f` (4 KiB, ASUS) holds a
  228-entry `GPIO_INIT_CONFIG[]` in Intel Coffee Lake RC format that covers every CNP-H
  pad exactly once. The identical table appears at flash 0xF6258C and 0xFE258C (main and
  backup PEI FV).
  - The PEIM depends only on the PCD PPI, so it runs early in PEI (pre-memory).
  - A second module, `3eaf5e3a…`, holds Intel CRB tables (scattered pads, several
    boards). These are not used.
- **Conversion:** `scripts/vendor_gpio.py` turns each entry into DW0/DW1/HOSTSW_OWN the
  way RC `GpioConfigurePad()` does, and writes a mask of the bits the table really
  determines.
  - Inputs: pad encoding and enum values from Intel's `GpioPinsCnlH.h` and
    `GpioConfig.h` (Slim Bootloader copies).
  - Output: a synthetic inteltool-format dump, `board-data/dumps/inteltool-G-synthetic.txt`.
  - That dump goes through util/intelp2m with the new `cnl-h` platform, then
    `scripts/gen_gpio_c.py` (restores DRIVER ownership).
- **Unknowns:**
  - Fields the vendor leaves at "default" keep their hardware reset value, which I don't
    know without a dump. In practice that is RXEVCFG for GPIO inputs (assumed `OFF`,
    affects only interrupt edge detection; routing is disabled).
  - RC/FSP reconfigures some pads after this table (e.g. CLKREQ#, see D-012). Those
    changes are not in the vendor table.
- **Verify:** `inteltool -G` under vendor firmware, then
  `scripts/gpio_check.py --dump <file>`.

## D-007 GPIO programming time — M

- **Decision:** the whole table is applied in `bootblock_mainboard_init()`, right after
  the COM1 console is up.
- **Why:** the vendor PEIM is pre-memory, and every SMBus/LPC pad in the table keeps its
  native function, so console and SPD reads are unaffected.

## D-008 intelp2m `cnl` is wrong for PCH-H — H

- **Finding:** the `cnl` platform models CNL-LP. Its PADRSTCFG remap gives wrong reset
  sources for GPP_A, GPP_B, GPP_G and GPD on PCH-H.
- **Decision:** add `-p cnl-h` (patch 0001). The correct maps come from
  `soc/intel/cannonlake/gpio_cnp_h.c`.

## D-009 Super I/O = Nuvoton NCT6793D @ 0x2E — H

- **Identification:**
  - SMBIOS type 34 says "Nuvoton NCT6793D".
  - DSDT `SIO1`: `SP1O=0x2E`, entry key 0x87, exit key 0xAA, HWM `IO3B/IOHW=0x290`
    length 0x10.
  - DSDT `DCAT`: LDN map UART A=2, UART B=3, LPT=1, KBC=5, CIR=6.
- **Driver:** new `superio/nuvoton/nct6793d` (patch 0002), modeled on nct6796d.
  - `pnp_dev_info` lists only the logical devices with I/O resources: LPT, UART A/B,
    KBC, CIR, HWM and CIR wake-up. This came out of the audit (A-1).
  - Reason: coreboot creates and *enables* every `pnp_dev_info` entry the devicetree
    does not list. The other LDNs (ACPI 0x0A, WDT/GPIO groups 0x07-0x09/0x0D/0x0F,
    LDN 0x12, port-80 UART 0x14, deep-sleep 0x16) are therefore not exposed and keep
    their power-on state.
  - The header still defines them; the bootblock programs LDN 0x12 CR EB directly,
    as the vendor does.

## D-010 Super I/O early init copied from vendor PEI — H

- **Source:** vendor PEIM `9029f23e…` table (AMI `{port, and, or}` triplets), decoded:
  - CR27: clear bit 2, set bit 4
  - CR2A: clear bit 6 and bits 1:0
  - CR2F: clear bit 1
  - LDN12 CRE B: clear bits 5:4
  - KBC 0x60/0x64, IRQ1
  - UART A 0x3F8
- **Also:** the AMI status-code modules clear CR2A bit 7 (UART A pin routing), which is
  exactly what `SUPERIO_NUVOTON_COMMON_COM_A` does.
- **Decision:** the bootblock replays these writes. No other global CRs are touched.
- **Unknown:** what each pin-mux bit means without the datasheet. Keeping the vendor
  values is the safe choice.

## D-011 Hardware monitor / fans — H (safety rule)

- **Finding:** no vendor fan register values could be extracted (the SIO DXE driver has
  no recognisable table).
- **Decision:** the HWM LDN only gets its base address (0x290, as in the vendor DSDT).
  No SmartFan / PECI programming happens, so fans run with Nuvoton power-on defaults
  (normally full speed). Expect it to be loud.
- **Verify:** fans spin at boot; `sensors` under Linux.

## D-012 PCIe clocks: all free-running, no CLKREQ — L (safe default)

- **Problem:** the CLKSRC → root port / GbE mapping is set at runtime by AMI code and is
  not in any table I could find. The vendor GPIO table leaves `SRCCLKREQ#` pads
  (GPP_B5-B10, GPP_H0-H9) as GPIO inputs; RC switches the used ones to native later.
- **Decision:** `PcieClkSrcUsage[0..15] = PCIE_CLK_FREE`,
  `PcieClkSrcClkReq[*] = PCIE_CLK_NOTUSED`. Every reference clock runs all the time.
- **Effect:** every device gets a clock whatever the routing. The cost is no
  CLKREQ-based power management (no L1 substates) and slightly more power and EMI.
- **Verify:** `inteltool -G` under vendor firmware (CLKREQ pads that are native = used),
  plus `lspci -vv` LnkCtl/L1SS.

## D-013 Root ports: all 24 enabled — M (mapping confirmed on hardware, see D-033)

- **Known:** vendor SMBIOS type 9 gives PCIEX16=00:01.0, PCIEX1_1=00:1c.3 (RP4),
  PCIEX1_2=00:1c.4 (RP5), PCI slot=00:1c.5 (RP6, ASM1083 bridge).
- **Unknown:** the M.2_1/M.2_2 root ports and the GbE lane.
- **Decision:** all RP1-24 are enabled. The soft straps decide lane ownership, and FSP
  disables ports without lanes or links (the AMI default also enables all RPs). Slot
  descriptors are set for RP4, RP5 and PEG.
- **Verify:** `lspci -tv` under vendor firmware.

## D-014 USB port map — M; over-current mapping — L

- **Port names:** from vendor SMBIOS type 8 and the manual: U31G2_12/U31G2_34 (rear Gen2),
  U31G1_56 (header), USB78 (header), LAN_USB910 (rear), USB1112 (header). I assumed they
  map 1:1 to PCH USB2 ports 1-12 and USB3 ports 1-6, which is ASUS's naming practice and
  matches the B360 maximum of 12 USB2 / 6 USB3.
- **OC pins:** OC0-OC5 are native in the GPIO table, but the port → OC mapping is unknown,
  so all ports use `OC_SKIP`. The ports still get power; the board's power switches
  limit current in hardware, but the OS won't see OC events.
- **Tuning:** `USB2_PORT_MID` / `USB3_PORT_DEFAULT` (FSP defaults, no RVP tuning).
- **Verify:** plug a device into each port and compare with `lsusb -t`.

## D-015 SATA — H/M

- **Finding:** 6 ports (SATA6G_1-6 = ports 0-5) per the manual and SMBIOS. M.2_1 in SATA
  mode shares SATA6G_2 (manual).
- **Decision:** all 6 ports enabled. No hot-plug, no DevSleep (DEVSLP0/1 pads are native
  per the vendor table, but DevSleep stays off as the safe default).

## D-016 Memory: SPD 0xA0/0xA2/0xA4/0xA6 — M/H (DIMM_B2 verified on hardware)

- **Finding:** four DDR4 UDIMM slots (DIMM_A1/A2/B1/B2, 2DPC).
  - The vendor FSP-M default UPD has an **empty** SPD table.
  - The vendor runs FSP in dispatch mode. Its platform PEIM `eeee611d` holds a
    config-block default `{0xA0,0xA2,0xA4,0xA6}`, and a setup-driven policy-update path
    that can copy `{0xA2,0xA0,0xA2,0xA0}` instead (that table is selected by board ID).
  - Which one this board ends up with could not be established from the image.
- **Decision:** spd[0..3] = Ch A DIMM0, Ch A DIMM1, Ch B DIMM0, Ch B DIMM1.
- **Rcomp / DQ / CA:** `rcomp_resistor {121,75,100}`, `rcomp_targets {60,26,20,20,26}`,
  `dq_pins_interleaved=1`, `vref_ca_config=2`. These are the CFL-S desktop values used
  by asrock/h370m-itx_ac. The same values are one of the Intel desktop RVP entries in
  the vendor module `1051ec65` (also board-ID selected) — M.
- **Safety:** SPD is read-only SMBus. A wrong mapping means no memory or swapped
  DIMM0/DIMM1 ODT, not damage.
- **Hardware (2026-11-27):**
  - A single 4 GiB DIMM in DIMM_B2 trains.
  - `dmidecode -t 17` reports it as Channel-1-DIMM-1, so DIMM_B2 = spd[3] =
    0xA6. The alternative table `{0xA2,0xA0,0xA2,0xA0}` has no 0xA6, so the
    standard table is the one this board needs.
  - DIMM_A2 = 0xA2 (spd[1]) confirmed too: the owner's 16 GiB stick in DIMM_A2.
  - DIMM_A1/B1 = 0xA0/0xA4 follow by symmetry and are still to be tested.
- **SMBIOS:** `mainboard.c` names the slots `DIMM_<channel letter><DIMM number + 1>`,
  so type 17 shows DIMM_A1..DIMM_B2 instead of Channel-x-DIMM-y.
- **Verify:** see BRINGUP.md §5 (one DIMM in each slot alone; `decode-dimms` addresses
  under vendor firmware).

## D-017 Display: VBT and DDI mapping — H

- **VBT:** IntelGopVbt FFS file `56752da9…` (`$VBT SKYLAKE`, BDB 221, 4449 bytes),
  copied unmodified as `data.vbt`. The legacy VBIOS option ROM's own VBT (BDB 209) has the
  same child devices.
- **DDI mapping:**
  - DDI B = DP1 (DP++, AUX B)
  - DDI C = DP2 (DP++, AUX C)
  - DDI D = HDMI
  - DDI E = DP-only on AUX A, i.e. the DP-to-VGA converter feeding the D-Sub port
- **Note:** the manual (rev 3) lists 2×DP + HDMI + D-Sub on the rear panel.

## D-018 libgfxinit and VGA — M (DDI E lanes fixed after hardware test, see D-031)

- **Port list:** HDMI3, DP1, DP2, HDMI1, HDMI2.
- **VGA:** not supported by libgfxinit on this GPU generation.
  - `Valid_Port(Analog)` needs `Has_PCH_DAC`, which is false for Skylake-family GPUs.
  - On CNP, `PCH_DAC` has no GMBUS pin pair.
  - So `Analog` was removed from the list (audit A-4). VGA output therefore needs FSP
    GOP (variant B/C).

## D-019 HDA verbs — H

- **Source:** vendor HDA verb PEIM `60c33d7a…`, copied verbatim:
  - subsystem 1043:86ca
  - AFG reset ×4
  - pin configs for NID 0x11-0x1f
  - coefficient 0x07=0x09c8 on NID 0x20 (written twice, as the vendor does)
- **Not used:** the alternative pin sets in the same module (other front-panel modes).
- **iDisp codec:** the vendor has no verb table for it, so coreboot has none either.

## D-020 ACPI — M

- **Decision:** a standard CNL DSDT, plus the Super I/O SSDT generated by the
  `superio/common` generator (COM1, COM2, LPT, PS/2).
- **From the vendor DSDT:** nothing board-specific besides the SIO data. Its GPE
  handlers are generic Intel RC. GPE0 group routing (GPP_C/K/E) is taken from H370M.
  - GPP_D23 is SCI-armed exactly as in the vendor table, but GPP_D is not mapped to
    GPE0 and no handler exists in either DSDT. It is an input, so this is harmless
    (audit A-3).

## D-021 CPU power / VR — H

- **Decision:** no overrides.
  - PL1 = TDP, PL2 = 1.25×TDP (Intel default, coreboot common code).
  - IccMax comes from the CFL-S datasheet table in `soc/intel/cannonlake/vr_config.c`.
  - TCC offset 0; PROCHOT/THERMTRIP untouched (FSP defaults).
- No overclocking, no undervolting.

## D-022 SLP_Sx assertion widths, power-fail state — H

- **Decision:** not set, so FSP defaults apply. After power loss the board stays off
  (coreboot default).

## D-023 TPM — not implemented

- The LPC TPM header is not enabled in this first image (priority 11).

## D-024 Toolchain — H

- **Used:** coreboot crossgcc at commit c49935a4 (GCC 15.2.0, binutils 2.46.1, NASM 3.02,
  IASL 20251212).
- **How:** `make crossgcc-i386 CPUS=4 BUILDGCC_OPTIONS=-m` (the `-m` flag uses the
  coreboot tarball mirror because github.com is blocked here), plus `make iasl`. Host:
  Ubuntu 24.04 gcc/gnat 13.3.
- The Docker SDK fallback was not needed.
- **Arch Linux:** `scripts/setup.sh` installs packages with pacman (`gcc-ada`
  provides GNAT), and `scripts/build-arch.sh` wraps setup + build.
  - Verified in a clean Arch container (host GCC/GNAT 16.2.1): the crossgcc 15.2
    toolchain and all variants A-D build.
  - The EDK2 payload needs ImageMagick (`convert`) for the boot logo. It is now in
    both package lists.

## D-025 EDK2 (variant C) — H

- **Built:** variant C uses coreboot's default EDK2 payload (MrChromebox fork,
  UefiPayloadPkg) + FSP GOP.
- **Network:** github.com web pages return 403 from this VM, but git over HTTPS works.
  So `build.sh` checks with `git ls-remote` and only skips C (writing
  `out/*_C_*.SKIPPED.txt`) when GitHub is really unreachable.
- **Footprint:** the EDK2 clone with recursive submodules is about 7 GB.

## D-026 coreboot pin — H

- **Pin:** `main` @ c49935a44f99585488dec654bd4f3eefe262160c (2026-11-26).
- **Patches:** the series in `patches/` applies on top of it.

## D-027 Signed-off-by / trailers — H

- The patches carry no `Signed-off-by:`. The DCO is a statement only you can make.
  `git commit --amend -s` each patch before you send it to Gerrit.
- checkpatch runs with `--no-signoff` for that reason.
- The AI attribution trailer is written `Co-authored-by:` (checkpatch's preferred
  casing) in the coreboot series.

## D-028 Variant D: HAP bit location on CNP-H — **disproved on hardware, variants removed**

- **Asked for:** "variant A with me_cleaner (HAP)".
- **Blockers:**
  - coreboot's `USE_ME_CLEANER` Kconfig does not support Cannon/Coffee Lake.
  - me_cleaner (in-tree and upstream master) cannot parse CSME 12 images: it requires
    `$FPT` at ME+0x0/0x10, but this image starts with a CSE layout table and its FPT
    is at +0x20E000.
  - coreboot's ifdtool has a per-platform HAP table without CNL and reports "HAP bit
    location not known for platform".
- **What I did:** `scripts/set_hap.py` does exactly what `me_cleaner -S` does for any
  ME >= 11: set PCHSTRP0 bit 16, nothing else. It is applied to variant A's finished
  ROM, so A and D differ in exactly one byte (descriptor offset 0x102, bit 0 = PCHSTRP0 bit 16; checked by
  build.sh).
- **Why not skip D:** the vendor PCHSTRP0 is 0x00000000. This strap word is the CSME
  strap word on SPT/KBP. The expected failure mode of a wrong bit is "no boot / ME
  error", which your programmer recovers. No I/O-voltage strap is known to live in
  this word.
- **Naming:** `_ME_HAP_UNVERIFIED`. Test D last.
- **Variant E:** the same strap change applied to variant C (EDK2), added on request.
  `build.sh` checks that E differs from C in exactly that byte and that its BIOS
  region is identical to C's.
- **Verify:** HECI (00:16.0) disappears and the coreboot log reports the ME
  disabled. If D does not boot, reflash A: that proves the location is wrong.

## D-029 Super I/O LPT DMA, COM2, LPT, PS/2 enabled — M

- **Settings:**
  - LPT: 0x378, IRQ 7, no DMA (DRQ 4 = none).
  - COM2: 0x2F8, IRQ 3.
  - PS/2: 0x60/0x64, IRQ 1/12.
- **Source:** the vendor DSDT `_PRS`.
  - `UAR2` prefers 0x2F8/IRQ 3.
  - `LPTE` prefers 0x378/IRQ 5 and allows IRQ 5,6,7,9-12. I kept the legacy IRQ 7,
    which is in that list.
  - The KBC setup (0x60/0x64, IRQ 1) is the same as the vendor PEI.
- Enabling these logical devices does not change pin multiplexing, which only the
  global CRs of D-010 do.

## Audit (Phase 5) — findings and resolution

- **Auditor:** an independent subagent with no access to my reasoning. It re-derived the
  facts from the vendor image.
- **Full report:** `AUDIT.md`; the findings are summarised here.
- **Independently confirmed:**
  - **GPIO:** the right table (applied by `eeee611d` before memory init); 228/228 pads
    match; no GPIO outputs.
  - **Super I/O:** the bootblock writes are byte-identical to the vendor PEI table;
    no fan register writes.
  - **Other data:** slots, HDA verbs and VBT/DDI mapping match the vendor.
  - **Regions and config:** IFD, ME and GbE are identical in A/B/C, and D changes only
    the HAP bit. No power, voltage or thermal overrides.

| # | Severity | Finding | Resolution |
|---|---|---|---|
| A-1 | BLOCKER | Super I/O LDNs that the devicetree does not list (ACPI, GPIO/WDT groups, LDN 0x12, port-80 UART, deep-sleep VLDNs) were allocated *enabled* by ramstage and their CR30 bits written. The vendor never touches them. | **Fixed.** The driver exposes only the LDNs with I/O resources; the devicetree lists all of them (CIR and CIR wake-up `off`). The generated `static.c` now holds exactly 2e.0/1/2/3/5/6/b/e. Writing `off` to CIR/CIR wake-up assumes their power-on default is off — verify with `superiotool -deV`. |
| A-2 | SHOULD-FIX | The romstage.c comment claimed the SPD table came from the vendor FSP-M defaults; it does not. | **Fixed.** Comment reworded and TODO added; D-016 corrected and downgraded to L/M. Values unchanged (standard, harmless). |
| A-3 | NIT | GPP_D23 is SCI-armed but routes nowhere. | **Kept** (vendor-identical, input only); the devicetree comment now says so. |
| A-4 | NIT | `Analog` in gma-mainboard.ads never works on this generation. | **Fixed.** Removed from the list; docs say VGA needs FSP GOP. |
| A-5 | NIT | USB uses OC_SKIP although OC0-5 pads are native. | **Kept.** The mapping is unknown (D-014). |
| A-6 | NIT | The vendor locks its GPIO pads; coreboot leaves them unlocked. | **Kept.** This is hardening only and has no functional effect. Add locks after the table is verified on hardware. |
| A-7 | NIT | Full ROMs carry the capsule's placeholder MAC and factory ME. | **Documented** (D-002, BRINGUP §0/§2). Rebuild from your dump, or use `MAC=`. |
| A-8 | NIT | gpio_check.py did not report fields coreboot writes as 0 where the vendor keeps the reset value. | **Fixed.** They are now listed per field as "assumed 0, confirm with --dump"; there are still 0 unexplained differences. |
| A-9 | NIT | USB connector labels in the devicetree are assumptions. | **Fixed.** The comments now say so (TODO verify). |
| A-10 | NIT | All PCIe clocks free-running. | **Kept** (D-012, the safe default). |

## Hardware results (2026-11-27, variant E captures in `board-data/dumps/coreboot/2026-11-27-E/`)

## D-030 HAP strap does not disable the ME; use `me_state` — H

- **Observation:** with E written as a full image, so the descriptor had
  PCHSTRP0[16] set, the ME still ran normally:
  - HFSTS1 0x90000245: working state 5 (normal), operation mode 0 (normal).
  - HECI 00:16.0 was present.
- **Conclusion:** PCHSTRP0[16] is not the HAP bit on CNP-H.
- **What changed:**
  - D/E removed from the default build; `build.sh` builds them only with
    `HAP_EXPERIMENT=1`.
  - The D ROM was removed from `out/`.
- **Replacement:** the board now has a CMOS option table. `me_state=Disable` makes
  coreboot's CSE code send the MKHI "ME disable" request over HECI (Soft Temporary
  Disable) and do a global reset. It's the same mechanism asrock/h370m-itx_ac uses
  on this chipset, and it touches nothing in flash.
- **Default:** Enable. Verify with BRINGUP §9.
- **Verified on hardware (2026-11-27):** variant C with the CMOS backend,
  `nvramtool -w me_state=Disable`, then a reboot:
  - HFSTS1 0x80032044: operation mode 3 (`ME_HFS1_COM_SOFT_TEMP_DISABLE`), error
    code 2, working state 4.
  - 00:16.0 is gone from `lspci`.
  - Capture: `board-data/dumps/coreboot/2026-11-27-C-me_state/`.
- **Your chip:** if E's descriptor is still on it, it carries the bit-16 change.
  Flash the descriptor back from your backup (BRINGUP §2.3).

## D-031 DDI E bifurcation selected — H

- **Observation:** i915 logged "Not enough lanes (0) for DP on DDI E" with a WARN
  backtrace.
- **Cause:** coreboot sets DDI_A_4_LANES unless the board selects
  `SOC_INTEL_GFX_ENABLE_DDI_E_BIFURCATION`. That leaves the DP-to-VGA converter on
  DDI E without lanes.
- **Decision:** the board selects it. The VBT already describes DDI E as a DP port.
- **Verify:** VGA output under Linux, and no i915 warning.

## D-032 HWM second I/O base and IRQ no longer written — H

- **Observation:** `io 0x62 = 0` made the LPC window code print
  "LPC IO decode base 0!".
- **Decision:** the devicetree sets only the HWM base (0x290). The unassigned
  resources are skipped with a notice and their registers keep their power-on
  values, which is also one fewer write without vendor data.

## D-033 PCIe and GPIO as seen on hardware — H

- **Root ports kept by FSP:**
  - RP6 → ASM1083 (PCI slot behind it)
  - RP7 and RP8: x1, empty
  - RP9: x4, NVMe trained at 8 GT/s x4
  - RP21: x4, empty
- **Owner (2026-11-27):** the NVMe is in M.2_1, so M.2_1 = RP9. M.2_2 = RP21, as
  the only other x4 port (not tested with a device). The DIMM is in DIMM_B2.
  `dmidecode -t 17` reports it as Channel-1-DIMM-1, i.e. SPD 0x53 (see D-016).
- RP1-RP5 have no lanes. So the x1 slots must be RP7/RP8, not the RP4/RP5 of the
  vendor SMBIOS; slot descriptors moved. Which slot is which is still unconfirmed.
- **GPIO** (`gpio_check.py --dump`): 2 of 228 pads differ.
  - GPP_J1 becomes NF2 = CPU_C10_GATE#. FSP does this through
    `PmcCpuC10GatePinEnable` (default on), probably the vendor's behaviour too.
  - GPP_A12 has RXDIS set later in boot, so the pad is fully disabled.
  - Neither is a wrongly driven output. Confirming them needs an `inteltool -G` from
    the vendor BIOS.

## D-034 Variant C: options in the EDK2 setup menu (CFR) — M

- **Why:** the owner looked for the ME switch in the firmware setup.
  MrChromebox's EDK2 already contains `CfrSetupMenuDxe`, which shows coreboot's CFR
  forms under Device Manager > Platform Setup Menu.
- **What the board does:**
  - Selects `DRIVERS_OPTION_CFR_ENABLED if PAYLOAD_EDK2 && SMMSTORE`, the same as
    google/drallion, a Comet Lake board on the same SoC code.
  - `cfr.c` lists only two forms, using coreboot's common objects: System
    (`me_state`, hidden `me_state_counter`) and Power (`power_on_after_fail`).
  - No CPU, power-limit or PCIe tuning options are exposed.
- **Backend per variant:** C sets `USE_UEFI_VARIABLE_STORE` (SMMSTORE). A and B
  keep the CMOS table and nvramtool.
- **Power loss:** `POWER_STATE_OFF_AFTER_FAILURE` is set in common.defconfig. The
  CFR default and the no-option fallback now match the CMOS default (stay off);
  before, they would have powered on.
- **Migration note:** a C board that was disabled through CMOS keeps the ME
  disabled on the first boot of the new image, because coreboot finds no
  `me_state` variable and does nothing. EDK2 then writes the menu default
  (Enabled), so the ME comes back on the following boot unless the menu is set to
  Disabled on that first boot.
- **Not yet verified on hardware.**

## D-035 S3 resume fails — investigation (open)

- **Capture:** `board-data/dumps/coreboot/2026-11-30-s3-test1/`, from
  `scripts/s3-debug.sh` on variant C with the CFR build, ME soft-disabled, and
  2 DIMMs (16 GiB DIMM_A2 + 4 GiB DIMM_B2).
- **Facts:**
  - S3 entry works: `mem_sleep` = deep, and fans and power LED go off.
  - The RTC alarm powers the board back on (fans spin).
  - Linux never ran again: the heartbeat file has no line after the suspend.
  - Reset did not bring the board back. On the next boot GEN_PMCON_A had
    GBL_RST_STS set (GBLRST_CAUSE0 = 0x1000, HPR_CAUSE0 = 0x4).
  - The 300-series PCH datasheet (vol. 1, 337347-009, ch. 27, "Causes of Host
    and Global Resets") says a host reset that the processor does not acknowledge
    turns into a global reset with power cycle after 4 s. So the CPU was hung, or
    not running, when Reset was pressed.
  - That global reset cleared RAM, so the firmware log of the wake attempt is lost.
- **Not yet known:**
  - Whether the hang is in coreboot/FSP (S3 path) or in the early kernel resume.
  - The meaning of GBLRST_CAUSE0 bit 12 and HPR_CAUSE0 bit 2: the register volume
    of the datasheet was not available.
- **Super I/O ACPI LDN (0x0A):** E3/E7/EC/F3 read 14/11/80/40 against defaults
  00/00/00/00. Their origin and meaning are unknown: coreboot does not write
  LDN 0x0A. asrock/h370m-itx_ac programs this LDN on cold boots only (not on S3
  resume), so the ASUS firmware's values are needed for comparison.
- **Test 2 (2026-11-30; capture not committed, it contains LAN details):**
  - Setup: ME enabled (HFSTS1 0x90000245, normal), `--pm-trace`.
  - The resume still fails, so the disabled ME is not the cause.
  - The RTC alarm did not fire. pm_trace stores its marker in the RTC date/time,
    so that is expected.
  - After the power-button press, the board powered on, then cycled off and on
    by itself and booted normally: a global reset without any Reset press.
    GBLRST_CAUSE = 0x00001440/0x00010001, HPR_CAUSE0 0x2, then 0x4.
  - pm_trace: magic 2:126:4 with no device match. This hints that the kernel
    never reached device resume, but the marker may also have gone stale.
- **Owner confirms DIMM_A2:** the 16 GiB stick is in DIMM_A2, which is SPD 0x51
  (D-016).
- **Variant S (debug):**
  - C plus `scripts/debug/s3trace`, built with `scripts/build.sh S`.
  - During an S3 resume only, it writes coreboot's POST codes to CMOS
    0x7d-0x7f. CMOS keeps them across the global reset.
  - `s3-debug.sh` reads them back with `nvramtool -x` and names the last code.
    0x92 means inside FSP-M; 0xfd means coreboot jumped to the OS waking vector.
  - The code sits outside the upstream patch series. build.sh installs it in the
    coreboot tree (site-local/ plus src/s3trace-debug/) for S only, then
    removes it.
- **Test 3 (variant S, ME enabled):**
  - Capture, firmware data only: `board-data/dumps/coreboot/2026-11-30-s3-test3-variantS/`.
  - S3 trace: attempt counter 0 -> 1, last POST code **0x92
    (POSTCODE_FSP_MEMORY_INIT) in romstage**. coreboot found the MRC data (with
    none, memory_init.c would have reset before posting 0x92), set
    BootMode = S3 resume, called FspMemoryInit, and it never returned
    (no 0x98 / POSTCODE_FSP_MEMORY_EXIT).
  - The board then power-cycled by itself and booted normally.
  - With the ME disabled (test 1) the board hung until Reset. With it enabled
    (tests 2, 3) the platform reset itself. The hang is inside FSP-M's S3
    memory-restore path, apparently before FSP-M reports DRAM-init-done to the ME.
- **Status:** coreboot reaches FSP-M correctly on S3, so the kernel and the
  OS-side ACPI are ruled out.
- **Candidates:**
  - memory or power state across S3 (DRAM supply or reset in S3, Super I/O
    power-control registers that the ASUS firmware sets and we don't);
  - an FSP-M S3 requirement this board doesn't meet.
  The memory UPDs equal asrock/h370m-itx_ac's, where S3 works. The differences
  are board-side: GPIO table, Super I/O, 2DPC slots.
- **Next test:** the ASUS-firmware control (BRINGUP §10). Does S3 work there?
  Diff its Super I/O (LDN 0x0A), GPIO and PMC registers against
  `before/superiotool.txt`, `inteltool-G.txt` and `inteltool-p.txt`.

## D-036 S3: what the ASUS firmware sets that we did not — M (fix candidate, untested)

- **Control test (2026-11-30):** under the ASUS firmware (BIOS 3202, same board, ME
  and kernel), `s3-debug.sh` suspended to S3 and Linux was back after 35 s. The
  hardware and kernel are fine; the difference is in our firmware.
- **Runtime dumps under the ASUS firmware** (firmware data only):
  `board-data/dumps/vendor/inteltool-G.txt` and `board-data/dumps/vendor/superiotool.txt`.
  `inteltool -p` does not support B360, so there is no PMC dump.
- **PCH GPIO differences** against the coreboot table (inteltool -G of 2026-11-27):
  - GPP_C14, GPP_D18: ASUS drives them **low as outputs, reset domain RSMRST**
    (0x04000200), so the level holds through Sx. Our table, copied from the PEI
    table, had them as PLTRST inputs. The vendor changes them after PEI (DXE or
    reference code); its ASL does not touch them.
  - GPP_D20, K0, K2, K3: ASUS moves them to the RSMRST reset domain (still inputs).
  - GPP_J1: ASUS leaves it a GPIO input. Under coreboot, FSP-S makes it
    CPU_C10_GATE# (`PmcCpuC10GatePinEnable` defaults on). That UPD makes the PMC
    gate VccIO/VccSTG with this pin instead of SLP_S0#.
  - Harmless differences:
    - RXEVCFG on 37 native-function pads (reference-code translation);
    - eDP pins F19/F20/F21/I4 (ASUS switches them to eDP; no eDP connector);
    - GPP_A12 RXDIS, set by FSP;
    - I2S1 pads.
- **Why J1/the PMC fits S3-only failures:**
  - The PMC configuration FSP-S writes lives in the suspend well and survives S3.
  - On a cold boot FSP-M runs before FSP-S has configured the PMC.
  - On S3 resume FSP-M runs with the previous boot's PMC configuration, i.e. with
    rail gating assigned to a pin the board does not use.
- **Changes (board patch):**
  1. `PmcCpuC10GatePinEnable = 0` in `mainboard_silicon_init_params()`.
  2. The six pads above set as ASUS leaves them at runtime
     (`scripts/gen_gpio_c.py` RUNTIME_OVERRIDES, regenerated `gpio.c`).
  `gpio_check.py` accepts a PEI-table difference only where it matches the
  runtime dump. `check.sh` now also compares the table against the runtime dump,
  with the two harmless categories explained.
- **Not changed: Super I/O.** ASUS also configures:
  - the GPIO logical devices 7/8/9, driving GPIO2 bits 6/7 and GPIO3 bit 7;
  - the global multi-function registers CR1B, 1C, 1D, 24, 27, 28, 2B, 2C, 2D, 2F;
  - LDN 0x0A CR F2 bit 0, LDN 0x12 CR EC bit 1;
  - LDN 0x0B/0x0D (HWM, WDT2).
  The global registers include fan-pin muxing (asrock/h370m-itx_ac comments on
  the same chip: AUXFANIN, FANOUT). Without the datasheet, changing them could
  move a fan pin, which the safety rules forbid. This is the next candidate if
  the PCH-side change does not fix S3.
- **Test 4 (variant S with these changes):** still fails. The trace's last code
  is again 0x92 in romstage (FSP-M), and the platform power-cycles by itself.
  Capture: `board-data/dumps/coreboot/2026-11-30-s3-test4-fix1/`. The flashed
  banner `4700dfa13a1d-dirty` matches the build, so the changes were in effect.
  They stay: they match the vendor runtime state.
- **Second candidate: the Super I/O, now applied in the bootblock.**
  - Linux's nct6775 decode of the global registers for nct6793 (the chip ID 0xd121
    family) sets fan3-5 from CR1C bits 5-7 and pwm3-5 from CR1C bits 0-2.
    fan6/pwm6 come from CR2D bits 1/0 (when CR2F bit 3, DSW, is clear). CR1B
    bit 5, CR2D bit 7 and LDN 0x12 CR EB add pins.
  - ASUS's values turn FAN4/FAN5/PWM4/PWM5 into other functions and add FAN6 as
    an input; FAN1-3/PWM1-3 are unchanged. So matching ASUS cannot take a fan pin
    away from a fan the vendor firmware controls.
  - Under our firmware those PWM4/PWM5 pins were outputting fan PWM.
  - CR2F bit 0, `vsb_ctl_en` in Linux, was left set by us and is cleared by ASUS.
    It is a standby-power control, plausible for an S3-only failure.
  - Written with ASUS's runtime values:
    - CR1B/1C/1D/24/27/28/2B/2C/2D/2F;
    - LDN 9 GPIO2-5 (GPIO2[7:6] and GPIO3[7] outputs at ASUS's levels, set
      before their direction);
    - LDN 7 (GPIO7) and LDN 8 (GPIO0) activated, inputs;
    - LDN 0x0F E1/E4;
    - LDN 0x0A F2 bit 0, LDN 0x12 EC bit 1.
  - Still untouched: HWM (LDN 0x0B), WDT2, CIR, KBC CR F0.
- **Test 5:** variant S again.

## D-037 S3: the CPU wedges inside FSP-M; DRAM state across S3 is the suspect (open)

- **Test 5** (variant S with the PCH GPIO, C10-gate and Super I/O changes; capture
  `board-data/dumps/coreboot/2026-11-30-s3-test5-sio/`):
  - Still 0x92 (inside FSP-M); the board power-cycles by itself.
  - The runtime state now matches the ASUS dumps, apart from registers left alone
    on purpose (HWM, WDT2, CIR, KBC F0), status bits, the eDP pins and GPP_A12.
    So the visible GPIO and Super I/O state is not the cause.
- **Reset causes**, decoded with the 100-series PCH datasheet vol. 2 (332691)
  GBLRST_CAUSE0/1 layout. The 300-series volume 2 was not available, so this is
  an assumption.
  - GBLRST_CAUSE0 bit 12 SYSPWR_FLR (test 1: the owner pulled power), bit 10
    PMC_GRST, bit 6 ME_GBL. Test 5, taken right after a flash (these bits are
    sticky until DSW_PWROK drops), shows only PMC_GRST.
  - GBLRST_CAUSE1 bit 0 HOST_RESET_TIMEOUT and bit 2 HOST_RST_PROM: a host
    reset was requested, the timer for it ran out without the CPU completing it,
    and it was promoted to a global reset.
  - So the CPU was wedged hard inside FSP-M, typically by a memory access that
    never completes. That points at DRAM state across S3 (self-refresh, DRAM
    reset, or power) rather than at a firmware loop.
- **Registers that decide DRAM state across S3** (same datasheet):
  - GEN_PMCON_A bit 21 MEM_SR: set if DRAM should have stayed in self-refresh
    through the last transition (CPU handshake at S3 entry).
  - PM_CFG2 (SPT 0x3C, so CNP PWRMBASE + 0x183C) bit 26 DRAM_RESET_CTL:
    0 = PCH DRAM_RESET# asserted, 1 = released. Hardware clears it when SLP_S4#
    goes low; BIOS sets it.
  - coreboot does not touch PM_CFG2. FSP-M sets it on a cold boot.
- **Debug build:** variant S now also stores, at the first traced point in romstage
  (before FSP-M), GEN_PMCON_A/B, PM_CFG, PM_CFG2, S3_PWRGATE_POL and DSX_CFG in
  upper CMOS 0x80-0x98. `s3-debug.sh` decodes MEM_SR and DRAM_RESET_CTL from it.
  `scripts/pmc_dump.py` (read-only /dev/mem, PWRMBASE + 0x1000-0x1FFF) is part of
  every capture, so ASUS and coreboot PMC settings can be compared.
- **Next:** test 6 with this S.
  - MEM_SR = 0: self-refresh entry failed at S3 entry.
  - DRAM_RESET_CTL = 0: the DIMMs were reset during S3.
  - Both fine: DRAM power during S3, or something inside FSP-M.
- **Test 6 (variant S with the PMC snapshot):**
  - Capture: `board-data/dumps/coreboot/2026-11-30-s3-test6-snapshot/`.
  - Still 0x92. The snapshot at the start of the wake (romstage, before FSP-M):
    - GEN_PMCON_A 0x60a01409: **MEM_SR = 1**, DISB = 1, no PWR_FLR or SUS_PWR_FLR;
    - **PM_CFG2 0x04000000: DRAM_RESET_CTL = 1** (released);
    - S3_PWRGATE_POL = 0, DSX_CFG = 0, PM_CFG 0x008a0000.
  - So self-refresh entry was acknowledged and the PCH kept DRAM_RESET# released.
    DRAM power during S3 cannot be seen from here.
- **ASUS control with PMC dumps:** S3 works again. Dumps in
  `board-data/dumps/vendor/pmc.txt` and `pmc-after-resume.txt`. Configuration
  differences against coreboot (counters and status bits left out):
  - GEN_PMCON_A bits 27-29 (SX_PP_EN, AG3_PP_EN, DSX_PP_DIS): ASUS keeps the LAN
    PHY powered in Sx (Wake-on-LAN). Bits 11:10 SLP_S3 min width: ASUS 50 ms, ours
    1 ms. Bits 5:4 SLP_S4 min width differ too.
  - GEN_PMCON_B: ASUS sets WOL_EN_OVRD and BIOS_PCI_EXP_EN; we set ACPI_BASE_LOCK.
  - PM_CFG bits 19:16 SLP_SUS#/SLP_A# min widths: ASUS 2 s, ours 98 ms.
  - DSX_CFG bit 0 (LAN wake in DeepSx): ASUS 1. ACPI_TMR_CTL: ASUS disables the
    ACPI timer.
  - GPIO_CFG (CNP 0x1920): GPE0 group mapping, ASUS DW1 = GPP_D (D23 SCI), ours
    GPP_K.
  - PMSYNC_TPR_CFG bit 31 (we lock it), ACTL bit 8.
  - 0x1B68 (ASUS 0x9001) and 0x1B80 (ASUS 0x88458845): not documented for
    SPT/CNP, ours 0.
  None of these is evidently about DRAM retention or FSP-M's S3 path.
- **FSP:** coreboot uses CoffeeLakeFspBinPkg image revision 0x07007420 (7.0.74.20).
  The ASUS BIOS uses its own Intel reference code.
- **DIMMs:** the owner reports the same failure with a single DIMM, before the
  second one was added. So the mixed 16+4 GiB flex mode is not the cause.

## D-038 FSP version and DDR4 refresh: TCR disabled — M (S3 fix candidate, untested)

- **Version names:** Intel's release names print the image revision fields in hex.
  0x07007420 is Intel's "7.0.74.20" and 0x07004E20 is "7.0.4E.20". Earlier notes
  said 7.0.116.32 and 7.0.78.32 (decimal); corrected here.
- **FSP versions:**
  - The ASUS image carries FSP 7.0.4E.20 (T/M/S, twice, at 0xC20000 and
    0xD90000; dispatch mode).
  - coreboot uses CoffeeLakeFspBinPkg 7.0.74.20.
  - The UPD regions have the same sizes (M 0x5C0, S 0xA82, T 0x82).
- **Default UPD diff** (ASUS 7.0.4E.20 vs coreboot 7.0.74.20):
  - FSP-M: only 5 bytes differ. Ddr4SkipRefreshEn (0x518), RefreshPanicWm
    (0x51A) and RefreshHpWm (0x51B) are 0 in 7.0.4E.20, i.e. not present, and
    1/9/8 in 7.0.74.20. The others are OcLock and LpddrDramOdt.
  - FSP-S: USB3 HSIO tuning, GT chicken bits, eSPI lock, SerialIo SPI CS and
    six bytes at 0xA74-0xA79.
- **Candidate:** Ddr4SkipRefreshEn is "DDR4 Temperature Controlled Refresh". With
  TCR the DRAM may lower its refresh rate based on its own temperature reading.
  It concerns exactly the self-refresh state that FSP-M's S3 path depends on.
  asrock/h370m-itx_ac reports working S3 with the same FSP, so if this is the
  cause it is DIMM-dependent.
- **Change (board patch):** `Ddr4SkipRefreshEn = 0` in
  `mainboard_memory_init_params()`. The watermarks keep their defaults, since 0 is
  outside their 1-9 range. Normal-rate refresh is the conservative setting.
- **Next:**
  - Test 7: variant S.
  - If S3 still fails: try ASUS's FSP 7.0.4E.20 binaries in a local-only build,
    never in the patch series. The layout looks compatible.
- **Test 7** (variant S with Ddr4SkipRefreshEn = 0; capture
  `board-data/dumps/coreboot/2026-11-30-s3-test7-notcr/`):
  - Still 0x92, with the same clean snapshot (MEM_SR 1, DRAM_RESET_CTL 1).
  - The banner `42fe932fe8b7-dirty` matches the build.
  - TCR is not the cause. The setting stays (conservative and harmless).

## D-039 Debug variant V: the vendor firmware's FSP under coreboot (local only)

- **Question:** is the hang specific to FSP 7.0.74.20 (or how coreboot drives it),
  or does it also happen with the FSP that ASUS ships (7.0.4E.20), where S3 works?
- **Variant V:**
  - EDK2 with libgfxinit, since the vendor FSP-S, built for dispatch mode, may lack
    the GOP.
  - The vendor FSP-M/FSP-S, cut from the tracked capsule by
    `scripts/extract_vendor_fsp.py`. It checks the FSPH, image id, component
    type, revision 0x07004E20 and FV length; output goes to the git-ignored
    `blobs/vendor-fsp/`.
  - The S3 trace.
  - `build.sh V` builds it; it is never built by default and never part of the
    patch series.
  - The FSP headers stay at 7.0.74.20: the UPD regions have identical sizes, and the
    default diff shows only new or reserved fields (D-038).
- **Build check:**
  - CBFS fspm.bin holds 7.0.4E.20, relocated by cbfstool to 0xFF534000.
  - fsps.bin holds 7.0.4E.20 (LZMA).
- **Reading the result:**
  - S3 works with V: the problem is FSP 7.0.74.20's S3 path on this board.
    Options are an older public FSP from Intel's repository, or keeping the vendor
    FSP locally.
  - V also hangs at 0x92: the difference is in what coreboot passes or does
    (UPDs, memory configuration), not the FSP version.


- **Test 8: variant V does not boot** (owner report, no further detail).
  - The vendor FSP is built for AMI's dispatch mode and evidently does not work
    when coreboot calls it in API mode (FSP-T not used, coreboot's own CAR and
    stack). Not conclusive about the FSP version.
  - V's ROM is removed from `out/`; the scripts stay for reference.

## D-040 Debug variant O: Intel's public FSP 7.0.68.41 — test pending

- **Public Coffee Lake FSP releases** (intel/FSP, CoffeeLakeFspBinPkg):
  7.0.35.40 to 7.0.3D.60 (2018), "Gold" = 7.0.3B.30 (2018-11), 7.0.68.40/41
  (2019-10), 7.0.74.20 (2020-08, coreboot's). The vendor's 7.0.4E.20 was never
  published; 7.0.68.41 is the nearest public release after it.
- **Compatibility:**
  - 7.0.68.41 has the same UPD region sizes.
  - Its FSP-M header lacks only RefreshPanicWm/HpWm (reserved bytes there) and
    already has Ddr4SkipRefreshEn.
  - Its FSP-S header lacks only the eSPI lock, USB3 HSIO CTLE multiplier and
    SerialIo SPI CS fields, also reserved there.
  - So coreboot's 7.0.74.20 headers are used.
- **Variant O:**
  - S (FSP GOP, trace) with `CONFIG_FSP_FD_PATH` pointing at 7.0.68.41.
  - `build.sh O` fetches commit 3421e5ea from the coreboot FSP mirror and checks
    SHA-256 c24b27a9…80f91da, the same file as on GitHub.
  - Built and verified: fspm.bin and fsps.bin are 0x07006841.
- **Reading the result:**
  - O resumes: a regression between 7.0.68.41 and 7.0.74.20. The board could pin
    7.0.68.41 in local builds, and it would be worth reporting.
  - O hangs at 0x92 too: the version is unlikely to be the cause.
- **Test 9 (variant O; capture `board-data/dumps/coreboot/2026-11-30-s3-test9-fsp6841/`):**
  - O boots normally; the FSP version HOB reports "Reference Code - CPU =
    7.0.68.41".
  - S3 still ends at 0x92 in FSP-M, with the same clean snapshot.
  - **The FSP version is not the cause** (7.0.74.20 and 7.0.68.41 behave the
    same).

## D-041 S3 status after nine tests (open)

- **Ruled out:**
  - the kernel (coreboot never hands over);
  - DIMM count and mix;
  - ME enabled or disabled;
  - PCH GPIO and Super I/O runtime state (now identical to the vendor's);
  - CPU_C10_GATE#;
  - DRAM_RESET# and self-refresh entry (MEM_SR) at wake;
  - deep-S3 power gating (S3_PWRGATE_POL 0);
  - DDR4 TCR;
  - FSP 7.0.74.20 vs 7.0.68.41.
- **Known:**
  - Every wake reaches FSP-M in S3 boot mode with valid MRC data.
  - FSP-M wedges the CPU hard: a host reset times out and is promoted to a
    global reset.
  - The same hardware and kernel resume under the vendor firmware.
- **Remaining candidates, none testable from software here:**
  - DRAM power during S3, if the vendor firmware sets something at S3 entry in
    SMM (not visible in S0 dumps).
  - Vendor memory policy values (RCOMP/ODT/DQ maps: ours are the
    asrock/h370m-itx_ac values) that matter only for the S3 restore.
  - Something in FSP-M's S3 path that a POST code reader would show.
- **Ways forward:**
  1. An LPC POST code card on the TPM header shows FSP-M's own POST codes during
     the failed wake (hardware, about USD 10).
  2. Reverse-engineering the vendor's SMM S3-entry and PEI memory-policy code
     (large effort).
- **Workaround:** s2idle (`mem_sleep=s2idle`, `mem_sleep_default=s2idle`). The
  firmware takes no part in the wake. To be tested.

