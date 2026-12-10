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
- [x] P2 second collection (2026-12-09 14:55): IOMUX valid and matching
      Lenovo's table except GPIO6 (E-011); SPD at 0x50/0x52 (E-006); eSPI off
      (E-010). Power limits taken from Lenovo's DYTC tables in the DSDT
      (E-020); `ryzenadj` was not installed.
- [x] P3 port: `coreboot/src/mainboard/lenovo/e595` on coreboot branch `ports`,
      exported as `patches/0001-mb-lenovo-Add-ThinkPad-E595.patch`
      (`scripts/setup.sh` re-creates the branch). GPIO and DXIO tables are
      generated from Lenovo's tables (`scripts/gen_gpio.py`, `gen_dxio.py`).
- [x] P4 build + checks (`scripts/build.sh`, `scripts/check_rom.py`, E-018)
  - [x] A SeaBIOS: builds, all checks pass
  - [x] B EDK2 (MrChromebox): builds, all checks pass
- [ ] P5 bring-up with the owner
  - [x] first flash (B, early build): no video. Cause found: images lacked
        FSP-M/FSP-S and the Picasso VBIOS (E-022). Fixed; checks extended.
  - [ ] flash the fixed A, boot a BIOS-mode live USB, run `collect.sh`
