# PROGRESS — coreboot port for ASUS PRIME B360M-C

Resume rule: after any restart / context compaction, re-read this file and
DECISIONS.md before doing anything else. Then `scripts/setup.sh` (idempotent)
restores ./coreboot with the patch series applied.

## Inputs actually available (gap analysis)
- ONLY input provided: ASUS update capsule `board-data/vendor/PRIME-B360M-C-ASUS-3202.CAP`
  (BIOS 3202, 07/10/2021). It is a 0x800-byte AMI capsule header + full 16 MiB SPI image
  (IFD + GbE + ME + BIOS). **No external-programmer dump, no board-data/dumps/*, no notes.md.**
- Everything that would have come from dumps is derived from the vendor image instead
  (see DECISIONS.md D-001 .. ) or taken from reference boards and marked TODO(verify).

## Phase checklist
- [x] P0 repo skeleton, .gitignore, vendor capsule committed
- [x] P0 toolchain: crossgcc-i386 (gcc 15.2.0) + nasm + iasl built with `BUILDGCC_OPTIONS=-m` (~10 min)
- [x] P0 reference build: asrock/h370m-itx_ac unmodified builds (logs/ref-h370m.log)
- [x] P1 survey: template asrock/h370m-itx_ac; refs cfl_s RVP, asus/h610m-k (ASUS/Nuvoton style), asrock/h110m (DDI-E VGA)
- [x] P2 IFD/regions/ME -> blobs/ (scripts/extract_blobs.sh)
- [x] P2 Boot Guard: FIT has only 4 microcode entries -> not provisioned
- [x] P2 GPIO: vendor_gpio.py -> intelp2m -p cnl-h -> gen_gpio_c.py; gpio_check.py 0 unexplained
- [x] P2 PCI/USB/SATA mapping (SMBIOS type 8/9 + manual; see DECISIONS D-012..D-015)
- [x] P2 Super I/O NCT6793D: vendor PEI init table decoded (D-010)
- [x] P2 HDA verbs from vendor PEIM 60c33d7a
- [x] P2 VBT + DDI mapping (B=DP1, C=DP2, D=HDMI, E=VGA bridge)
- [x] P2 memory: SPD A0/A2/A4/A6 (FSP default, no vendor override)
- [x] P2 ACPI: vendor DSDT only gives SIO data
- [x] P3 port written: patches 0001 intelp2m cnl-h, 0002 superio nct6793d, 0003 board + Documentation page
- [x] P4 A/B/C/D built + region checks; scripts/check.sh: abuild, lint-stable, checkpatch 0/0, gpio_check all PASS
- [x] DoD#1 fresh clone (`git clone` of this repo) -> setup.sh && build.sh: toolchain + A/B/C/D all OK
      (2026-11-27, build part 23 min; ROM hashes differ run-to-run because of coreboot build timestamps)
- [x] P5 independent audit done (AUDIT.md); 1 blocker (SIO LDN auto-enable) fixed, all items resolved in DECISIONS "Audit"
- [x] P6 BRINGUP/DECISIONS/SUMMARY/AUDIT + coreboot Documentation page; clean rebuild of A-D; check.sh all PASS;
      ROMs committed (git add -f out/). DONE — next step is hardware testing (BRINGUP.md §6/§7).

## Key facts so far
- Flash: 16 MiB, W25Q128 (JID ef4018) / GD25Q128 (c84018) in VSCC table.
- Layout: IFD 0x0-0xfff, GbE 0x1000-0x2fff, ME 0x3000-0x2fffff, BIOS 0x300000-0xffffff.
- FLMSTR1 (host): ME region read-only, IFD read-only -> internal flashing of BIOS region only.
- ME: CSME 12.0.64.1551 (consumer). GbE region carries placeholder MAC 88:88:88:88:87:88,
  I219-V device id 0x15bc.
- Boot Guard: FIT = header + 4 microcode entries; no Startup ACM / KM / BPM -> not provisioned.
- Super I/O: Nuvoton NCT6793D (SMBIOS type 34 + DSDT SIO1, config 0x2E, keys 0x87/0xAA),
  DSDT LDN map: UARTA=2, UARTB=3, LPT=1, KBC=5, CIR=6. HWM base 0x290 len 0x10.
- SMBIOS slots (vendor static table): PCIEX16=00:01.0, PCIEX1_1=00:1c.3, PCIEX1_2=00:1c.4,
  PCI(ASM1083)=00:1c.5.
- VBT: FFS file 56752da9-de6b-4895-8819-1945b6b76c22 ("$VBT SKYLAKE", 4449 bytes valid).
- GPIO: ASUS board PEIM 2accd044-284c-432f-9a1a-4cde31036c9f holds a 228-entry
  GPIO_INIT_CONFIG table covering every CNP-H pad (A..K, GPD).

## Toolchain record
- coreboot crossgcc @ c49935a4: GCC 15.2.0, binutils 2.46.1, NASM 3.02, IASL 20251212 (DECISIONS D-024)

## Working notes
- coreboot tree: branch asus-prime-b360m-c in ./coreboot, commits on top of c49935a4; regenerate
  patches with `git -C coreboot format-patch -o ../patches c49935a4`.
- git to github.com works through the proxy (web pages 403); EDK2 clone is ~6+ GB.

## Hardware phase (2026-11-27)
- [x] C and E boot on the board (owner). Captures: board-data/dumps/coreboot/2026-11-27-E/
- [x] Findings applied: DDI E bifurcation, HWM IO1 not assigned, x1 slot labels → RP7/RP8,
      HAP disproved → D/E removed, me_state CMOS option added (DECISIONS D-030..D-033)
- [x] me_state=Disable verified on C (CMOS backend): Soft Temporary Disable, HECI hidden
- [x] C: CFR setup menu (me_state, power_on_after_fail) via UEFI variables (D-034); A/B keep CMOS
- [x] Owner keeps the placeholder MAC 88:88:88:88:87:88 (no descriptor/GbE restore)
- [x] M.2_1 = RP9 (NVMe), DIMM in DIMM_B2 (owner)
- [x] DIMM_B2 = Channel-1-DIMM-1 = SPD 0x53 (dmidecode); SMBIOS slot names DIMM_A1..B2 added
- [ ] Owner: test the C setup menu, VGA,
      per-slot DIMM test, x1 slot cards, DP (BRINGUP §6)
- [ ] BUG: S3 resume fails. Test 1: CPU hangs after the RTC wake, before Linux runs; the
      global reset lost the firmware log. Test 2: same with the ME enabled (D-035).
      Test 3 (variant S): hang inside FSP-M (POST 0x92) on the S3 path.
      ASUS firmware: S3 works. Diff -> fix candidate (D-036): PmcCpuC10GatePinEnable=0, six GPIO
      pads as ASUS sets them at runtime. Test 4: still 0x92. Now the Super I/O as ASUS leaves it
      at runtime (fan pins checked against the Linux nct6775 decode). Test 5: still 0x92.
      Reset causes: host reset timed out (CPU wedged) -> DRAM state across S3 suspected (D-037).
      Test 6: at wake MEM_SR=1, DRAM_RESET_CTL=1, no power failure; still 0x92. ASUS PMC diff:
      LAN PHY power, SLP widths, GPE map, two undocumented regs (D-037).
      One DIMM also failed before (owner). FSP diff: ASUS FSP 7.0.4E.20 lacks DDR4 TCR
      (Ddr4SkipRefreshEn), on by default in coreboot's 7.0.74.20 -> disabled (D-038). Test 7: still 0x92.
      Test 8: variant V (vendor FSP 7.0.4E.20) does not boot (dispatch-mode build, D-039).
      Test 9: variant O (FSP 7.0.68.41) boots, S3 still 0x92 -> FSP version ruled out.
      Status and options: D-041. Next: s2idle as a workaround (s3-debug.sh --mode s2idle)
- [x] DIMM_A2 confirmed by the owner (16 GiB stick) -> A2 = SPD 0x51

