# Lenovo BIOS R11ET51W capture, 2026-12-09 (firmware data only)

A subset of the owner's `collect.sh` run on the E595 under the Lenovo BIOS.
Left out on purpose:
- dmesg, DMI, lspci -vvv and power data (serials, MACs);
- the MSDM/SLIC tables (Windows licence);
- the EC register file (battery page);
- EDID.

Note: the IOMUX rows in `fch.txt` are invalid (DECISIONS E-011); the GPIO
control registers are valid.
