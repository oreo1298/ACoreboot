#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Collect what the coreboot port for the ThinkPad E595 needs from the running
# Lenovo BIOS. Run it on the laptop, under Linux, from the repository checkout:
#
#   sudo lenovo-thinkpad-e595/scripts/collect.sh
#
# Everything here only reads. The EC register file is read through ec_sys
# with writes disabled; FCH registers are read through /dev/mem. For the
# GPIO/IOMUX dump, boot with iomem=relaxed on the kernel command line.
#
# Serial numbers, UUIDs and MAC addresses are replaced by "REDACTED" before
# anything is written to the archive.
#
# Output: lenovo-thinkpad-e595/collect-<time>.tar.gz. Send that file.

set -u

TOP=$(cd "$(dirname "$0")/.." && pwd)
TS=$(date +%Y%m%d-%H%M%S)
OUT=$TOP/collect/$TS
OWNER=${SUDO_USER:-root}

if [ "$(id -u)" != 0 ]; then
	echo "Run it as root: sudo $0" >&2
	exit 1
fi
mkdir -p "$OUT"

redact() {
	sed -E \
		-e 's/(Serial Number|Serial|UUID|Asset Tag)(:[[:space:]]*).*/\1\2REDACTED/I' \
		-e 's/([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}/REDACTED-MAC/g' \
		-e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/REDACTED-UUID/g'
}

# run NAME CMD...: output (redacted) to OUT/NAME.txt
run() {
	local f=$OUT/$1.txt
	shift
	{
		echo "\$ $*"
		timeout 120 "$@" 2>&1
		echo "[exit $?]"
	} | redact > "$f"
}

run_sh() {
	local f=$OUT/$1.txt
	{
		echo "\$ $2"
		timeout 120 bash -c "$2" 2>&1
		echo "[exit $?]"
	} | redact > "$f"
}

have() { command -v "$1" > /dev/null; }

echo "==> Output folder: $OUT"
missing=
for t in acpidump dmidecode lspci lsusb i2cdetect decode-dimms sensors; do
	have "$t" || missing="$missing $t"
done
[ -n "$missing" ] && echo "    missing tools (those parts are skipped):$missing" &&
	echo "    on Arch: sudo pacman -S --needed acpica dmidecode pciutils usbutils i2c-tools lm_sensors"
grep -qw 'iomem=relaxed' /proc/cmdline ||
	echo "    note: no iomem=relaxed on the kernel command line; the GPIO/IOMUX dump may fail"

echo "==> System, firmware and power"
run_sh system 'uname -a; echo; cat /proc/cmdline; echo; cat /proc/cpuinfo | sed -n "1,30p"'
run dmesg dmesg
run dmi dmidecode
run_sh power 'for d in /sys/class/power_supply/*; do echo "== $d"; grep -H . $d/* 2>/dev/null | grep -v -i serial; done'
run_sh thermal 'for z in /sys/class/thermal/thermal_zone*; do echo "== $z $(cat $z/type)"; grep -H . $z/temp $z/trip_point_* 2>/dev/null; done; echo; sensors 2>/dev/null'

echo "==> ACPI tables"
mkdir -p "$OUT/acpi"
if have acpidump; then
	acpidump -o "$OUT/acpi/acpidump.dat" > /dev/null 2>&1
fi
cp -r /sys/firmware/acpi/tables/. "$OUT/acpi/sysfs/" 2> /dev/null
run_sh acpi-wakeup 'cat /proc/acpi/wakeup'

echo "==> PCI, USB, I2C, input, audio, display"
run lspci-tree lspci -tvnn
run lspci lspci -nnvvvxxxx
run lsusb-tree lsusb -tv
run_sh lsusb 'lsusb -v 2>/dev/null | grep -E "^Bus|idVendor|idProduct|bcdUSB|iProduct|bInterfaceClass|wMaxPacketSize" '
run_sh usb-ports 'for p in /sys/bus/usb/devices/*/port/connect_type /sys/bus/usb/devices/*/*/port/connect_type; do [ -f "$p" ] && echo "$p: $(cat $p)"; done 2>/dev/null; for p in /sys/bus/usb/devices/*/*-port*/firmware_node/path; do [ -f "$p" ] && echo "$p: $(cat $p)"; done 2>/dev/null'
run_sh i2c 'i2cdetect -l 2>/dev/null; echo; ls -l /sys/bus/i2c/devices/; for d in /sys/bus/i2c/devices/*; do [ -f $d/name ] && echo "$d: $(cat $d/name) $(cat $d/firmware_node/path 2>/dev/null)"; done'
run_sh input 'cat /proc/bus/input/devices; echo; ls -l /sys/bus/serio/devices/ 2>/dev/null; for s in /sys/bus/serio/devices/*; do echo "$s: $(cat $s/description 2>/dev/null) $(cat $s/firmware_id 2>/dev/null)"; done'
run_sh hda 'for f in /proc/asound/card*/codec#*; do echo "=== $f"; cat "$f"; done'
mkdir -p "$OUT/edid"
# sysfs reports size 0 for edid files, so copy first and drop empty results
for e in /sys/class/drm/card*-*/edid; do
	[ -e "$e" ] || continue
	f=$OUT/edid/$(basename "$(dirname "$e")").bin
	cat "$e" > "$f" 2> /dev/null
	[ -s "$f" ] || rm -f "$f"
done
run_sh drm 'for c in /sys/class/drm/card*-*; do echo "$c: $(cat $c/status 2>/dev/null) $(cat $c/enabled 2>/dev/null)"; done; ls /sys/class/drm/card*-*/edid 2>/dev/null'

echo "==> Memory SPD"
run_sh spd 'modprobe ee1004 2>/dev/null; modprobe at24 2>/dev/null; decode-dimms 2>&1 | grep -v -i serial'
# Which SMBus addresses answer in the SPD range (read-byte probe, no writes)
run_sh smbus 'modprobe i2c-dev 2>/dev/null; for b in $(i2cdetect -l 2>/dev/null | awk "/PIIX4/{print \$1}"); do echo "== $b"; i2cdetect -y -r "${b#i2c-}" 0x50 0x57; done'

echo "==> FCH GPIO / IOMUX / PM registers"
run fch python3 -I "$TOP/scripts/fch_dump.py"
run_sh gpio-debugfs 'mount -t debugfs none /sys/kernel/debug 2>/dev/null; cat /sys/kernel/debug/gpio 2>/dev/null; for f in /sys/kernel/debug/pinctrl/*/pins; do echo "== $f"; cat "$f"; done 2>/dev/null'

echo "==> Embedded controller (read-only)"
run_sh ec 'mount -t debugfs none /sys/kernel/debug 2>/dev/null; modprobe ec_sys write_support=0 2>/dev/null; ls /sys/kernel/debug/ec/ 2>/dev/null; for e in /sys/kernel/debug/ec/ec*; do echo "== $e gpe $(cat $e/gpe 2>/dev/null) use_global_lock $(cat $e/use_global_lock 2>/dev/null)"; od -An -tx1 -v "$e/io"; done'

echo "==> PSP / security"
run_sh psp 'for d in /sys/bus/pci/drivers/ccp/*/; do [ -d "$d" ] || continue; echo "== $d"; for a in "$d"*; do [ -f "$a" ] && [ -r "$a" ] && case "$(basename $a)" in config|rom|resource*|remove|reset|rescan|driver_override|uevent|modalias|vendor|device|class|subsystem_*|revision|irq|local_cpu*|numa_node|enable|msi_bus|d3cold_allowed|power_state|ari_enabled|broken_parity_status|consistent_dma_mask_bits|dma_mask_bits|current_link_*|max_link_*|*_link*) ;; *) echo "$(basename $a): $(cat $a 2>/dev/null)";; esac; done; done; echo; fwupdmgr security --force 2>/dev/null | head -80; echo; echo "== JSON"; fwupdmgr security --force --json 2>/dev/null'
run_sh power-limits 'if command -v ryzenadj >/dev/null; then ryzenadj --info; else echo "ryzenadj not installed (optional)"; fi'
run_sh pmc 'grep -r . /sys/kernel/debug/amd_pmc/ 2>/dev/null | head -50; cat /sys/power/mem_sleep'

echo "==> coreboot log (only under coreboot)"
run_sh coreboot 'grep -q coreboot /sys/class/dmi/id/bios_vendor 2>/dev/null || { echo "not running coreboot"; exit 0; }; modprobe memconsole-coreboot 2>/dev/null; if [ -r /sys/firmware/log ]; then cat /sys/firmware/log; elif command -v cbmem >/dev/null; then cbmem -c; else echo "no access to the coreboot log: install cbmem (coreboot-utils)"; fi; command -v cbmem >/dev/null && cbmem -t'

echo "==> SPI flash (detection only)"
run_sh flash 'command -v flashrom >/dev/null && flashrom -p internal --flash-name 2>&1 | tail -5'

tgz=$TOP/collect-$TS.tar.gz
tar -C "$TOP/collect" -czf "$tgz" "$TS"
chown -R "$OWNER": "$TOP/collect" "$tgz" 2> /dev/null
echo
echo "==> Done. Send this file: $tgz"
