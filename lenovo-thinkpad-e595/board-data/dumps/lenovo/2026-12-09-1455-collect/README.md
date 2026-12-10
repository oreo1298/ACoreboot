# Lenovo BIOS R11ET51W capture, 2026-12-09 14:55 (firmware data only)

Second `collect.sh` run on the E595 under the Lenovo BIOS, booted with
`iomem=relaxed`. Only the files the port uses are kept:
- `fch.txt`: FCH registers. The IOMUX rows are valid in this capture (byte
  reads); the eSPI block reads all 0xFF (eSPI not in use, the EC is on LPC).
- `gpio-debugfs.txt`: Linux pinctrl-amd view of the GPIO registers.
- `smbus.txt`: SMBus scan 0x50-0x57 (SPD EEPROMs at 0x50 and 0x52).

The rest of the run (dmesg, DMI, power data, SPD decode, ACPI tables with
MSDM/SLIC, EC registers, EDID) is left out, as for the first capture.
