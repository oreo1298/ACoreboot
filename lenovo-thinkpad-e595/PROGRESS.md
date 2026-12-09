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
- [ ] P1 owner runs the collector under the Lenovo BIOS
- [~] P2 vendor image: SoC, EC region, layout, PSB evidence, APCB done.
      To do: GPIO and DSDT/EC interface (from the collection), VBIOS, power limits.
- [ ] P3 port (template: amd/mandolin or google/zork), EC ACPI, devicetree, flash layout
- [ ] P4 build + checks
- [ ] P5 bring-up with the owner
