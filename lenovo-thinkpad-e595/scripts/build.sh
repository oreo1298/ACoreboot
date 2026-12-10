#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build the ThinkPad E595 coreboot images into lenovo-thinkpad-e595/out/.
#
#   lenovo-thinkpad-e595/scripts/build.sh        build A
#   lenovo-thinkpad-e595/scripts/build.sh A B    build A and B
#
#   A  SeaBIOS                                   (first-boot image)
#   B  EDK2 (MrChromebox fork) + SMMSTORE        (needs GitHub access)
#
# Every variant produces out/e595_<variant>.rom (16 MiB, the whole flash)
# and is checked by scripts/check_rom.py against the owner's dump:
# EC region byte-identical, EFS at 0xE20000 with the vendor SPI settings,
# FMAP as in board.fmd, APCB patched as intended.
#
# The images contain Lenovo's EC firmware (the first 128 KiB of the dump,
# identical to the copy in Lenovo's BIOS 1.53 package, no machine data).
# out/SHA256SUMS lists the committed images.
#
# Needs ./coreboot on branch 'ports' (lenovo-thinkpad-e595/scripts/setup.sh).
set -euo pipefail

E="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOP="$(cd "$E/.." && pwd)"
CB="$TOP/coreboot"
OUT="$E/out"
DUMP="$E/board-data/vendor/dump.bin"
JOBS="${JOBS:-$(nproc)}"
TOOLCHAIN="$(cat "$TOP/logs/toolchain-method" 2>/dev/null || echo crossgcc)"

declare -A CFG=([A]=A_seabios [B]=B_edk2)

log() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[ -d "$CB/.git" ] || die "coreboot tree missing (scripts/setup.sh)"
[ -f "$DUMP" ] || die "owner's flash dump missing: $DUMP"
[ "$(git -C "$CB" branch --show-current)" = ports ] || die "coreboot is not on branch 'ports' (run lenovo-thinkpad-e595/scripts/setup.sh)"
mkdir -p "$OUT" "$E/build" "$TOP/logs"

# EC region: first 128 KiB of the owner's dump, unchanged
EC="$E/build/ec_region.bin"
head -c $((0x20000)) "$DUMP" > "$EC"

variants=("$@")
[ ${#variants[@]} -gt 0 ] || variants=(A)

for v in "${variants[@]}"; do
	[ -n "${CFG[$v]:-}" ] || die "unknown variant $v"
	n="e595_${v}_${CFG[$v]#*_}"
	obj="$E/build/$v"
	mkdir -p "$obj"
	{
		sed -e "s|@EC@|$EC|g" "$E/configs/common.defconfig"
		cat "$E/configs/${CFG[$v]}.defconfig"
		[ "$TOOLCHAIN" = system ] && echo "CONFIG_ANY_TOOLCHAIN=y"
	} > "$obj/defconfig"
	log "$v: configuring ($n)"
	make -C "$CB" -s obj="$obj" DOTCONFIG="$obj/.config" \
		KBUILD_DEFCONFIG="$obj/defconfig" defconfig > "$TOP/logs/e595-build-$v.log" 2>&1
	# every line of the fragment must have survived Kconfig
	while IFS= read -r line; do
		case "$line" in ''|'#'*) continue ;; esac
		grep -qxF "$line" "$obj/.config" || die "$v: '$line' not in resulting .config"
	done < <(grep -v '^# CONFIG_.* is not set' "$obj/defconfig")
	while IFS= read -r line; do
		grep -qxF "$line" "$obj/.config" || die "$v: '$line' not in resulting .config"
	done < <(grep '^# CONFIG_.* is not set' "$obj/defconfig")
	log "$v: building (log: logs/e595-build-$v.log)"
	make -C "$CB" obj="$obj" DOTCONFIG="$obj/.config" -j"$JOBS" >> "$TOP/logs/e595-build-$v.log" 2>&1 ||
		{ tail -30 "$TOP/logs/e595-build-$v.log"; die "$v: build failed"; }
	cp "$obj/coreboot.rom" "$OUT/$n.rom"
	cp "$obj/.config" "$OUT/$n.config"
	"$obj/cbfstool" "$OUT/$n.rom" print -r COREBOOT > "$OUT/$n.cbfs.txt"
	python3 -I "$E/scripts/check_rom.py" "$OUT/$n.rom" "$DUMP" "$obj/APCB_e595.bin" \
		"$CB/3rdparty/blobs/mainboard/amd/mandolin/APCB_mandolin.bin" "$obj/.config"
	log "$v: OK -> lenovo-thinkpad-e595/out/$n.rom"
done
