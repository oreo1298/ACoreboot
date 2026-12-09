# coreboot for the Lenovo ThinkPad E595 (work in progress)

A coreboot port for the ThinkPad E595 (AMD Ryzen 3000 "Picasso", BIOS family
R11ET). This folder is separate from the ASUS PRIME B360M-C port in the
repository root.

> **Status: the port builds, not yet tested on hardware. Do not flash it
> yet.** A second data collection under the Lenovo BIOS (below) has to
> confirm the pin functions and the memory SPD address first. Progress:
> [PROGRESS.md](PROGRESS.md); open risks: [DECISIONS.md](DECISIONS.md) E-019.

## What we know so far

- The SoC is AMD Family 17h Models 10h-1Fh (Raven Ridge/Picasso), which coreboot
  supports (`soc/amd/picasso`, used by the AMD Mandolin/Bilby reference boards and
  the Zork Chromebooks).
- The 16 MiB SPI chip (Winbond W25Q128FW, **1.8 V**) also holds the **embedded
  controller firmware**: a Microchip EC image at 0x0-0x11000. A coreboot image
  must carry it unchanged, or the laptop will not power on or charge.
- AMD Platform Secure Boot is **not** enabled on this laptop: the PSP reports
  `boot_integrity: 0`, and Lenovo's image carries no PSB signature. A coreboot
  image can run.
- The embedded controller is on LPC and uses the classic ThinkPad register map,
  which coreboot already supports for other ThinkPads.
- PCIe lanes, display outputs and PCIe clocks come from Lenovo's own AMD
  platform tables, cross-checked against the running system.

Details and sources: [DECISIONS.md](DECISIONS.md).

## Step 1: collect data under the Lenovo BIOS

Boot Linux on the laptop. A live USB is fine. Add `iomem=relaxed` to the kernel
command line for this boot, then:

```bash
sudo pacman -S --needed acpica dmidecode pciutils usbutils i2c-tools lm_sensors
```
```bash
sudo lenovo-thinkpad-e595/scripts/collect.sh
```

The script only reads. It records:
- ACPI tables, including the EC interface;
- FCH GPIO and IOMUX registers;
- PCI, USB and I2C devices;
- memory SPD, the panel EDID and the audio codec;
- battery and thermal information;
- the EC registers (read-only);
- the PSP security attributes.

Serial numbers, UUIDs and MAC addresses are redacted. It ends with
`lenovo-thinkpad-e595/collect-<time>.tar.gz`; send that file.

## Files

- `board-data/vendor/`: your flash dump (`dump.bin`) and the Lenovo BIOS 1.53
  updater go here. Both are git-ignored, because the dump contains your serial
  numbers and UEFI variables. `SHA256SUMS` records which files the analysis
  used.
- `scripts/`:
  - `collect.sh`, `fch_dump.py`: read-only data collection under the Lenovo
    BIOS;
  - `setup.sh`: creates coreboot branch `ports` with `patches/*.patch`
    (after the repository's `scripts/setup.sh`);
  - `build.sh`: builds `out/e595_<variant>_*.rom` (A SeaBIOS, B EDK2) and
    checks each image with `check_rom.py`;
  - `gen_gpio.py`, `gen_dxio.py`, `make_apcb.py`: generate the board's GPIO
    and PCIe tables and its APCB from Lenovo's data;
  - `apcb_dump.py`, `gpio_decode.py`: analysis helpers.
- `patches/`: the coreboot board port as a patch (no vendor binaries).
- `out/`: build outputs. The `.rom` files are git-ignored: they carry
  Lenovo's EC firmware and are not tested yet.

## Safety rules for this port

- The EC firmware region (0x0-0x11000; the image preserves 0x0-0x20000) is
  never modified.
- The EC owns fans, battery charging and power sequencing. coreboot only talks to
  the EC the way Lenovo's ACPI code does.
- CPU power limits (STAPM/PPT/TDC) and thermal limits come from Lenovo's
  values, never higher. Critical trip points stay enabled.
- GPIO pads must match the Lenovo configuration; an undecodable pad stays at
  its reset default.
- AMD's blobs are used unmodified and never reverse-engineered (their license
  forbids it). Only the directory and configuration structures around them are
  parsed.
- Recovery is by writing the original dump back with the 1.8 V programmer.
  Keep that dump safe.
