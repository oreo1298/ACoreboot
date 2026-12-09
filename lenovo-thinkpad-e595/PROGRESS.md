# PROGRESS — ThinkPad E595 coreboot port

Resume rule: after a restart, read this file and DECISIONS.md first.

## Inputs
- Owner's dump of the 1.8 V W25Q128FW (BIOS R11ET51W): `board-data/vendor/dump.bin`
  (git-ignored, SHA-256 in `board-data/vendor/SHA256SUMS`).
- Lenovo updater `r11uj53w.exe` (BIOS R11ET53W), also git-ignored.
- Owner: ThinkPad **E595**, has a 1.8 V programmer and can write the chip back.

## Phases
- [x] P0 folder, `3rdparty/amd_blobs` checked out, `amd/mandolin` reference build OK
- [x] P1 read-only collector `scripts/collect.sh` (+ `fch_dump.py`), dry-run OK
- [x] P1 owner ran the collector under the Lenovo BIOS (2026-12-09)
- [x] P2 analysis: PSB off (E-004), APCB (E-006), hardware (E-008), DXIO/DDI/clocks
      from Lenovo's CPM tables (E-009), EC on LPC with the ThinkPad map (E-010),
      GPIO control registers (E-011)
- [ ] P2 second collection: real IOMUX functions, eSPI registers, SPD addresses,
      power limits (collector fixed)
- [ ] P3 port (soc/amd/picasso), EC ACPI, devicetree, flash layout keeping the EC
- [ ] P4 build + checks
- [ ] P5 bring-up with the owner
