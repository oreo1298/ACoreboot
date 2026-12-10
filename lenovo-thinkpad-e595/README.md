# coreboot for the Lenovo ThinkPad E595 (work in progress)

A coreboot port for the ThinkPad E595 (AMD Ryzen 3000 "Picasso", BIOS family
R11ET). This folder is separate from the ASUS PRIME B360M-C port in the
repository root.

> **Status: the port builds and is ready for a first boot test, which has
> not happened yet.** Both data collections are analysed. Progress:
> [PROGRESS.md](PROGRESS.md); open risks: [DECISIONS.md](DECISIONS.md) E-019.
> Until hotkey/EC power events are handled, the CPU runs at Lenovo's lowest
> power setting (12 W, 70 °C; E-020).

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

## Step 2: first boot with coreboot (variant A, SeaBIOS)

Only with the 1.8 V programmer at hand: if the image does not boot, the way
back is writing your Lenovo firmware back with it. The examples use
`-p ch341a_spi`; use your programmer's name.

1. Shut down, unplug the AC adapter, and disconnect the internal battery
   (bottom cover off) before you clip onto the flash chip.
2. Read the chip twice. Both reads must be identical, which shows the clip
   connects well. Keep `read1.bin`: it is your newest backup.
   ```bash
   sudo flashrom -p ch341a_spi -c W25Q128.W -r read1.bin
   ```
   ```bash
   sudo flashrom -p ch341a_spi -c W25Q128.W -r read2.bin
   ```
   ```bash
   cmp read1.bin read2.bin && cmp -n 131072 read1.bin lenovo-thinkpad-e595/board-data/vendor/dump.bin && echo OK
   ```
   The second `cmp` checks that the EC firmware on the chip is the one the
   image carries. If it prints a difference, stop and send me `read1.bin`'s
   first 128 KiB.
3. Check the image and write it (flashrom verifies after writing):
   ```bash
   sha256sum -c lenovo-thinkpad-e595/out/SHA256SUMS
   ```
   ```bash
   sudo flashrom -p ch341a_spi -c W25Q128.W -w lenovo-thinkpad-e595/out/e595_A_seabios.rom
   ```
   Before you flash, prepare two USB sticks while the Lenovo BIOS still runs:
   - a **live USB that also boots in BIOS (legacy) mode**. SeaBIOS cannot
     start UEFI-only systems, including your installed Linux. The official
     Arch Linux ISO boots in both modes; write it with `dd` as usual;
   - any **second stick** (FAT32 is fine) with a copy of the
     `lenovo-thinkpad-e595` folder. The collector runs from there and saves
     its archive next to itself.
4. Reconnect the battery and AC, and power on. The first boot trains the
   memory and can take up to a minute before the screen shows anything.
   Press Esc for the SeaBIOS boot menu and pick the live USB. In the live
   USB's own menu, press Tab (BIOS-mode Arch ISO) and add `iomem=relaxed`
   to the kernel command line.
5. If Linux boots: plug in the second stick, mount it and run the collector
   from it:
   ```bash
   mount /dev/sdX1 /mnt
   ```
   ```bash
   bash /mnt/lenovo-thinkpad-e595/scripts/collect.sh
   ```
   (`/dev/sdX1`: the second stick, see `lsblk`.) The live system runs as
   root. If the script lists missing tools, install them into the live
   system first (network needed): `pacman -Sy --needed python acpica
   dmidecode pciutils usbutils i2c-tools lm_sensors`. The archive now also
   contains the coreboot log. Send it, then shut down.
6. If nothing appears after two minutes: hold the power button for 10 s,
   disconnect the battery and AC, and write `read1.bin` back with `-w`.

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
- `out/`: the images (`e595_A_seabios.rom`, `e595_B_edk2.rom`), their
  `.config`, CBFS listings and `SHA256SUMS`. Each image carries Lenovo's EC
  firmware from the first 128 KiB of your dump, which is identical to the
  copy in Lenovo's BIOS 1.53 package and holds no machine data.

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
