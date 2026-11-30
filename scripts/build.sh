#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build the ASUS PRIME B360M-C coreboot variants into out/.
#
#   scripts/build.sh            build A B C
#   scripts/build.sh A B        build only A and B
#
#   A  SeaBIOS + libgfxinit                (primary first-boot image)
#   B  SeaBIOS + FSP GOP                   (display fallback, VGA)
#   C  EDK2 (coreboot default fork) + FSP GOP   (needs GitHub access)
#   D  A + PCHSTRP0[16] ("HAP", me_cleaner -S equivalent)   } NOT recommended: on
#   E  C + PCHSTRP0[16]                                      } hardware this bit did
#      not disable the ME (DECISIONS.md D-028). Built only with HAP_EXPERIMENT=1.
#      To disable the ME use the me_state CMOS option instead (BRINGUP.md §9).
#   S  C + S3 resume trace (debug only, never built by default): records the
#      POST codes of an S3 resume in CMOS 0x7d-0x7f (scripts/debug/s3trace,
#      installed in the coreboot tree for this build only). BRINGUP.md §10.
#   O  debug only: S with Intel's public FSP 7.0.68.41 instead of 7.0.74.20
#      (fetched from the coreboot FSP mirror, SHA-256 checked). DECISIONS.md D-040.
#   V  debug only, local: EDK2 + libgfxinit with the vendor firmware's own FSP-M/S
#      (7.0.4E.20, scripts/extract_vendor_fsp.py into blobs/) + the S3 trace.
#      Vendor binaries: never part of the patch series. Does NOT boot (D-039).
#
# Every variant produces:
#   out/<name>.rom              full 16 MiB image (IFD + GbE + ME + BIOS)
#   out/<name>.bios-region.bin  BIOS region only (13 MiB, 0x300000-0xffffff)
#   out/<name>.cbfs.txt         cbfstool print
#   out/<name>.ifd.txt          ifdtool dump of the result
#
# Environment:
#   MAC=xx:xx:xx:xx:xx:xx   put this MAC into the GbE region of the full images
#                           (default: keep blobs/gbe.bin as extracted)
#   JOBS=n                  parallel jobs (default: nproc)
set -euo pipefail

TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CB="$TOP/coreboot"
OUT="$TOP/out"
JOBS="${JOBS:-$(nproc)}"
TOOLCHAIN="$(cat "$TOP/logs/toolchain-method" 2>/dev/null || echo crossgcc)"
BOARD=asus_prime-b360m-c
VARIANTS="${*:-A B C}"

declare -A CFG=(
	[A]=A_seabios_libgfxinit
	[B]=B_seabios_fspgop
	[C]=C_edk2_fspgop
	[S]=C_edk2_fspgop
	[V]=V_edk2_vendorfsp_s3trace
	[O]=O_edk2_fsp6841_s3trace
	[D]=none
	[E]=none
)
declare -A NAME=(
	[A]="${BOARD}_A_seabios_libgfxinit"
	[B]="${BOARD}_B_seabios_fspgop"
	[C]="${BOARD}_C_edk2_fspgop"
	[S]="${BOARD}_S_edk2_fspgop_s3trace_DEBUG"
	[V]="${BOARD}_V_edk2_vendorfsp_s3trace_DEBUG"
	[O]="${BOARD}_O_edk2_fsp6841_s3trace_DEBUG"
	[D]="${BOARD}_D_seabios_libgfxinit_ME_HAP_UNVERIFIED"
	[E]="${BOARD}_E_edk2_fspgop_ME_HAP_UNVERIFIED"
)
# HAP variants: built from the finished image of their base variant by setting
# only the HAP strap (scripts/set_hap.py)
declare -A HAPBASE=(
	[D]=A
	[E]=C
)

# Debug code installed as coreboot/site-local/ for one variant
declare -A SITELOCAL=(
	[S]=s3trace
	[V]=s3trace
	[O]=s3trace
)

log() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

SL="$CB/site-local"
SL_SRC="$CB/src/s3trace-debug"
SL_MARK=MARKER-b360m-c-s3trace

# Remove the debug files this script installed (also after a failed build).
remove_sitelocal() {
	local d
	for d in "$SL" "$SL_SRC"; do
		if [ -f "$d/$SL_MARK" ]; then
			rm -rf "$d"
		fi
	done
}
trap remove_sitelocal EXIT

# Install scripts/debug/<name>: Makefile.mk as site-local/, the sources under
# src/ (coreboot builds per-stage objects only for sources under src/).
install_sitelocal() {	# <name>
	local src="$TOP/scripts/debug/$1"
	remove_sitelocal
	[ ! -e "$SL" ] || die "coreboot/site-local exists and is not ours; move it away first"
	[ ! -e "$SL_SRC" ] || die "coreboot/src/s3trace-debug exists and is not ours"
	mkdir -p "$SL" "$SL_SRC"
	cp "$src/Makefile.mk" "$src/$SL_MARK" "$SL/"
	cp "$src"/*.c "$src/$SL_MARK" "$SL_SRC/"
}

[ -d "$CB/.git" ] || die "run scripts/setup.sh first"
"$TOP/scripts/extract_blobs.sh" >/dev/null
mkdir -p "$OUT" "$TOP/build" "$TOP/logs"

GBE="$TOP/blobs/gbe.bin"
if [ -n "${MAC:-}" ]; then
	GBE="$TOP/build/gbe-${MAC//:/}.bin"
	python3 -I "$TOP/scripts/gbe_mac.py" "$TOP/blobs/gbe.bin" "$MAC" "$GBE"
fi

# FSP-M/S of the vendor firmware for variant V, into blobs/vendor-fsp/
vendor_fsp() {
	local cap img
	cap="$(ls "$TOP"/board-data/vendor/*.CAP | head -1)"
	img="$(mktemp)"
	tail -c +2049 "$cap" > "$img"
	python3 -I "$TOP/scripts/extract_vendor_fsp.py" "$img" "$TOP/blobs/vendor-fsp" \
		> "$TOP/logs/vendor-fsp.log" || { rm -f "$img"; die "vendor FSP extraction failed"; }
	rm -f "$img"
}

# Intel's public Coffee Lake FSP 7.0.68.41 for variant O, into blobs/fsp-7.0.68.41/
OLD_FSP_COMMIT=3421e5ead1f336c7b3024dd8e42a9c05749e341b
OLD_FSP_SHA256=c24b27a9b8738e8c7801c0aaf2f24a1aaed77bc803c95c149965b0ee180f91da
old_fsp() {
	local dst="$TOP/blobs/fsp-7.0.68.41/Fsp.fd" repo="$CB/3rdparty/fsp"
	if [ -f "$dst" ] && echo "$OLD_FSP_SHA256  $dst" | sha256sum -c --quiet 2>/dev/null; then
		return
	fi
	mkdir -p "$(dirname "$dst")"
	git -C "$repo" cat-file -e "$OLD_FSP_COMMIT" 2>/dev/null ||
		git -C "$repo" fetch -q --depth 1 origin "$OLD_FSP_COMMIT" ||
		die "cannot fetch FSP 7.0.68.41 ($OLD_FSP_COMMIT)"
	git -C "$repo" show "$OLD_FSP_COMMIT:CoffeeLakeFspBinPkg/Fsp.fd" > "$dst"
	echo "$OLD_FSP_SHA256  $dst" | sha256sum -c --quiet ||
		die "FSP 7.0.68.41 checksum mismatch"
}

github_reachable() {
	timeout 20 git ls-remote https://github.com/mrchromebox/edk2 HEAD >/dev/null 2>&1
}

check_rom() {	# <variant> <rom>
	local v="$1" rom="$2" n="${NAME[$1]}" t
	local IFDTOOL="$TOP/build/$v/util/ifdtool/ifdtool"
	t="$(mktemp -d)"
	(cd "$t" && "$IFDTOOL" -p cnl -x "$rom" >/dev/null)
	"$IFDTOOL" -p cnl -d "$rom" > "$OUT/$n.ifd.txt" 2>&1
	"$TOP/build/$v/cbfstool" "$rom" print > "$OUT/$n.cbfs.txt"
	cmp -s "$t/flashregion_2_intel_me.bin" "$TOP/blobs/me.bin" || die "$v: ME region differs"
	cmp -s "$t/flashregion_3_gbe.bin" "$GBE" || die "$v: GbE region differs"
	if [ -n "${HAPBASE[$v]:-}" ]; then
		# only the HAP strap (PCHSTRP0 bit 16) may differ
		local diffs
		diffs="$( (cmp -l "$t/flashregion_0_flashdescriptor.bin" \
			"$TOP/blobs/descriptor.bin" || true) | wc -l)"
		[ "$diffs" -eq 1 ] || die "$v: expected exactly 1 changed descriptor byte, got $diffs"
		cmp -l "$t/flashregion_0_flashdescriptor.bin" "$TOP/blobs/descriptor.bin" \
			> "$OUT/$n.ifd-diff.txt" || true
	else
		cmp -s "$t/flashregion_0_flashdescriptor.bin" "$TOP/blobs/descriptor.bin" ||
			die "$v: flash descriptor differs from vendor"
	fi
	grep -q 'fallback/payload' "$OUT/$n.cbfs.txt" || die "$v: no payload in CBFS"
	grep -q 'fallback/romstage' "$OUT/$n.cbfs.txt" || die "$v: no romstage in CBFS"
	cp "$t/flashregion_1_bios.bin" "$OUT/$n.bios-region.bin"
	rm -rf "$t"
}

for v in $VARIANTS; do
	[ -n "${CFG[$v]:-}" ] || die "unknown variant $v"
	n="${NAME[$v]}"
	if [ -n "${HAPBASE[$v]:-}" ]; then
		[ "${HAP_EXPERIMENT:-0}" = 1 ] ||
			die "$v sets PCHSTRP0[16], which did not disable the ME on hardware" \
			    "(DECISIONS.md D-028). Use me_state instead, or HAP_EXPERIMENT=1."
		# HAP variant: the base variant's image with only the HAP strap set
		b="${HAPBASE[$v]}"
		if [ -f "$OUT/${NAME[$b]}.SKIPPED.txt" ] && [ ! -f "$TOP/build/$b/coreboot.rom" ]; then
			log "$v: skipped, base variant $b was not built"
			continue
		fi
		[ -f "$OUT/${NAME[$b]}.rom" ] && [ -f "$TOP/build/$b/coreboot.rom" ] ||
			die "$v needs variant $b, run: scripts/build.sh $b $v"
		cmp -s "$OUT/${NAME[$b]}.rom" "$TOP/build/$b/coreboot.rom" ||
			die "out/${NAME[$b]}.rom is stale, rebuild $b"
		log "$v: setting HAP on variant $b's image"
		mkdir -p "$TOP/build/$v/util/ifdtool"
		cp "$TOP/build/$b/util/ifdtool/ifdtool" "$TOP/build/$v/util/ifdtool/"
		cp "$TOP/build/$b/cbfstool" "$TOP/build/$v/"
		python3 -I "$TOP/scripts/set_hap.py" "$OUT/${NAME[$b]}.rom" "$OUT/$n.rom" \
			> "$TOP/logs/build-$v.log"
		cp "$OUT/${NAME[$b]}.config" "$OUT/$n.config"
		check_rom "$v" "$OUT/$n.rom"
		cmp -s "$OUT/$n.bios-region.bin" "$OUT/${NAME[$b]}.bios-region.bin" ||
			die "$v: BIOS region differs from $b"
		log "$v: OK -> out/$n.rom"
		continue
	fi
	if grep -q '^CONFIG_PAYLOAD_EDK2=y' "$TOP/configs/${CFG[$v]}.defconfig" && ! github_reachable; then
		log "$v: GitHub not reachable, skipping EDK2 (see BRINGUP.md, 'Building variant C')"
		cat > "$OUT/$n.SKIPPED.txt" <<-EOF
		Variant C (EDK2 + FSP GOP) was not built: github.com is not reachable from
		the build host. coreboot's EDK2 payload clones edk2 and its submodules
		(openssl, brotli, libfdt, mipisyst, ...) from GitHub. Build it on a machine
		with GitHub access:  scripts/setup.sh && scripts/build.sh C
		EOF
		continue
	fi
	if [ -n "${SITELOCAL[$v]:-}" ]; then
		install_sitelocal "${SITELOCAL[$v]}"
	else
		remove_sitelocal
		[ ! -e "$SL" ] || log "$v: note: coreboot/site-local exists and is built in"
	fi
	[ "$v" = V ] && vendor_fsp
	[ "$v" = O ] && old_fsp
	obj="$TOP/build/$v"
	mkdir -p "$obj"
	{
		sed -e "s|@TOP@|$TOP|g" -e "s|@GBE@|$GBE|g" "$TOP/configs/common.defconfig"
		sed -e "s|@TOP@|$TOP|g" "$TOP/configs/${CFG[$v]}.defconfig"
		[ "$TOOLCHAIN" = system ] && echo "CONFIG_ANY_TOOLCHAIN=y"
	} > "$obj/defconfig"
	log "$v: configuring ($n)"
	make -C "$CB" -s obj="$obj" DOTCONFIG="$obj/.config" \
		KBUILD_DEFCONFIG="$obj/defconfig" defconfig > "$TOP/logs/build-$v.log" 2>&1
	# every line of the fragment must have survived Kconfig
	while IFS= read -r line; do
		case "$line" in ''|'#'*) continue ;; esac
		grep -qxF "$line" "$obj/.config" || die "$v: '$line' not in resulting .config"
	done < <(grep -v '^# CONFIG_.* is not set' "$obj/defconfig")
	log "$v: building (log: logs/build-$v.log)"
	make -C "$CB" obj="$obj" DOTCONFIG="$obj/.config" -j"$JOBS" >> "$TOP/logs/build-$v.log" 2>&1 ||
		{ tail -30 "$TOP/logs/build-$v.log"; die "$v: build failed"; }
	remove_sitelocal
	cp "$obj/coreboot.rom" "$OUT/$n.rom"
	cp "$obj/.config" "$OUT/$n.config"
	check_rom "$v" "$OUT/$n.rom"
	log "$v: OK -> out/$n.rom"
done

(cd "$OUT" && sha256sum ./*.rom ./*.bios-region.bin 2>/dev/null | sed 's| \./| |' > SHA256SUMS)
log "out/SHA256SUMS:"
cat "$OUT/SHA256SUMS"
