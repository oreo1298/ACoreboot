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

coreboot's Picasso support can place its EFS at 0x20000, the same place.

## E-004 AMD Platform Secure Boot — M (likely not enforced)

- The BIOS directories contain an OEM BIOS public key (type 0x05) but **no BIOS
  RTM signature** (type 0x07). On Family 17h, PSB verifies the BIOS against that
  signature.
- So the image is not PSB-signed, and the CPU is most likely not PSB-fused.
- The fuse cannot be read from a flash dump. `collect.sh` records whatever PSP
  security attributes the kernel exposes. The first coreboot boot settles it.

## E-005 AMD blob licence — H (rule)

- `3rdparty/amd_blobs` may be redistributed unmodified; reverse engineering,
  disassembly and decompilation are not permitted.
- **Rule:** AMD binaries (PSP, ABL, SMU, FSP) are treated as opaque. Only the
  directory and configuration structures (EFS, directories, APCB) are parsed.

## E-006 Memory configuration (APCB) — M

- Lenovo's APCB (BIOS directory type 0x60, L1 at 0x105000, L2 at 0x264000)
  has format version **0x0020**, the same as `amd/mandolin`'s.
- It contains two DDR4 SPD images (`23 11 0c ...` at APCB+0x3f8 and +0x830),
  most likely the soldered-RAM variants. The L1 and L2 copies differ slightly.
- **Plan:** start from Lenovo's L2 APCB, which carries this board's soldered-SPD
  and memory settings. Its compatibility with coreboot's Picasso ABL (amd_blobs
  "CABLRV26012800") is to be checked.

## E-007 Reference build — H

`amd/mandolin` (Picasso CRB) builds unmodified with the existing crossgcc
toolchain and `3rdparty/amd_blobs` at 949f8b2c (log:
`logs/ref-mandolin.log`, not committed).
