#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Collect what is needed to debug suspend-to-RAM on the PRIME B360M-C running
# coreboot. Run it on the board, under Linux, from the repository checkout:
#
#   sudo scripts/s3-debug.sh
#
# Run 1 records the current state and then suspends the board. The RTC wakes
# it after WAIT seconds (default 30); press the power button if it does not.
#   - If the board comes back, the script finishes by itself.
#   - If it does not (fans on, no picture, nothing after a minute): press the
#     case RESET button once and wait up to two minutes. If the CPU is hung,
#     the chipset turns the reset into a full power cycle after 4 s and the
#     board then boots by itself. Once Linux is back, run the same command
#     again. It sees the unfinished test, collects the logs and asks a few
#     questions.
# Either way it ends with s3-debug-<time>.tar.gz in the checkout: send that.
#
# Options:
#   --wait N      seconds until the RTC alarm wakes the board (default 30)
#   --mode M      deep (S3) or s2idle; default: the kernel's current choice
#   --pm-trace    let the kernel store the last device it resumed in the RTC
#                 (the clock is wrong afterwards until NTP corrects it)
#   --no-suspend  only record the current state (e.g. under another firmware,
#                 for comparison)
#
# Apart from the suspend and the RTC alarm, everything here only reads. The
# Super I/O is read through its configuration space; the hardware monitor is
# not accessed.

set -u

TOP=$(cd "$(dirname "$0")/.." && pwd)
CB=$TOP/coreboot
BASE=$TOP/s3-debug
STATE=/var/tmp/b360m-c-s3-debug.state

WAIT=30
MODE=
PMTRACE=0
NOSUSPEND=0

usage() { sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

while [ $# -gt 0 ]; do
	case $1 in
	--wait) WAIT=${2:?}; shift ;;
	--mode) MODE=${2:?}; shift ;;
	--pm-trace) PMTRACE=1 ;;
	--no-suspend) NOSUSPEND=1 ;;
	-h|--help) usage 0 ;;
	*) echo "unknown option: $1" >&2; usage 1 ;;
	esac
	shift
done

case $WAIT in ''|*[!0-9]*) echo "--wait needs a number of seconds" >&2; exit 1 ;; esac
case $MODE in ''|deep|s2idle) ;; *) echo "--mode is deep or s2idle" >&2; exit 1 ;; esac

if [ "$(id -u)" != 0 ]; then
	echo "Run it as root: sudo $0" >&2
	exit 1
fi

OWNER=${SUDO_USER:-root}
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id)

say() { printf '\n==> %s\n' "$*"; }

# run DIR NAME CMD...: stdout+stderr to DIR/NAME.txt; never stops the script
run() {
	local f=$1/$2.txt
	shift 2
	{
		echo "\$ $*"
		timeout 120 "$@"
		echo "[exit $?]"
	} > "$f" 2>&1
}

# run_sh DIR NAME 'shell command'
run_sh() {
	local f=$1/$2.txt
	{
		echo "\$ $3"
		timeout 120 bash -c "$3"
		echo "[exit $?]"
	} > "$f" 2>&1
}

# run_fn DIR NAME FUNCTION: like run, for a function of this script
run_fn() {
	local f=$1/$2.txt
	shift 2
	{
		echo "\$ $*"
		"$@"
		echo "[exit $?]"
	} > "$f" 2>&1
}

as_owner() {
	if [ "$OWNER" = root ]; then "$@"; else sudo -u "$OWNER" "$@"; fi
}

# Find or build a coreboot utility; prints its path or nothing.
tool() {
	local name=$1 dir=$CB/util/$1
	if [ -x "$dir/$name" ]; then
		echo "$dir/$name"
	elif command -v "$name" > /dev/null; then
		command -v "$name"
	elif [ -f "$dir/Makefile" ]; then
		echo "    building $name" >&2
		as_owner make -C "$dir" > "$OUT/build-$name.log" 2>&1
		[ -x "$dir/$name" ] && echo "$dir/$name"
	fi
}

find_tools() {
	CBMEM=$(tool cbmem)
	INTELTOOL=$(tool inteltool)
	SUPERIOTOOL=$(tool superiotool)
	NVRAMTOOL=$(tool nvramtool)
	{
		echo "cbmem:       ${CBMEM:-missing}"
		echo "inteltool:   ${INTELTOOL:-missing}"
		echo "superiotool: ${SUPERIOTOOL:-missing}"
		echo "nvramtool:   ${NVRAMTOOL:-missing}"
	} > "$OUT/tools.txt"
	grep -q missing "$OUT/tools.txt" && sed 's/^/    /' "$OUT/tools.txt"
	grep -qw 'iomem=relaxed' /proc/cmdline ||
		echo "    note: iomem=relaxed is not on the kernel command line; inteltool may fail"
}

power_files() {
	local f
	for f in /sys/power/state /sys/power/mem_sleep /sys/power/disk \
		 /sys/power/pm_async /sys/power/pm_wakeup_irq /sys/power/pm_trace \
		 /sys/power/pm_trace_dev_match /sys/power/pm_debug_messages \
		 /sys/power/pm_print_times /sys/power/wakeup_count \
		 /sys/power/suspend_stats/*; do
		[ -r "$f" ] && printf '%s: %s\n' "$f" "$(tr '\n' ' ' < "$f" 2> /dev/null)"
	done
	echo
	echo "--- /proc/acpi/wakeup"
	cat /proc/acpi/wakeup 2> /dev/null
	echo
	echo "--- wakeup sources with events"
	for f in /sys/class/wakeup/wakeup*; do
		[ -r "$f/event_count" ] || continue
		[ "$(cat "$f/event_count")" = 0 ] && continue
		printf '%-24s events=%s wakeups=%s active=%s\n' "$(cat "$f/name")" \
			"$(cat "$f/event_count")" "$(cat "$f/wakeup_count")" "$(cat "$f/active_count")"
	done
	echo
	echo "--- RTC"
	cat /proc/driver/rtc 2> /dev/null
	echo "wakealarm: $(cat /sys/class/rtc/rtc0/wakealarm 2> /dev/null)"
}

cbmem_logs() {
	[ -n "$CBMEM" ] || return
	run "$1" cbmem-console "$CBMEM" -c
	run "$1" cbmem-timestamps "$CBMEM" -t
	run "$1" cbmem-list "$CBMEM" -l
}

# CMOS, including the S3 trace bytes 0x7d-0x7f of the debug build (variant S)
cmos_dump() {
	[ -n "$NVRAMTOOL" ] && run "$1" cmos "$NVRAMTOOL" -x
}

# Print "count code stage" (hex) from an nvramtool -x dump.
s3trace_bytes() {
	awk -F' [|] ' '$1 ~ /^ *0*70$/ { n = split($2, b, " "); if (n >= 16) print b[14], b[15], b[16] }' \
		"$1" 2> /dev/null
}

postcode_name() {
	grep -i -E "^#define POSTCODE_[A-Z0-9_]+[[:space:]]+0x0*$1([^0-9a-f]|$)" \
		"$CB/src/commonlib/include/commonlib/console/post_codes.h" 2> /dev/null |
		awk '{ print $2 }' | paste -sd/ -
}

# Little-endian bytes b0 b1 b2 b3 (hex) to 0xb3b2b1b0
w() { echo "0x${4}${3}${2}${1}"; }

# Decode the power-management snapshot (upper CMOS 0x80-0x98) of the S3 build.
s3trace_snapshot() {	# <cmos dump> <attempt count, hex>
	local b
	b=$(awk -F' [|] ' '$1 ~ /^ *0*(80|90)$/ { printf "%s ", $2 }' "$1" 2> /dev/null)
	# shellcheck disable=SC2086
	set -- $b "$2"
	[ $# -ge 26 ] || { echo "   (no upper-CMOS snapshot)"; return; }
	local cnt=${!#}
	local pmcon_a pmcon_b pm_cfg pm_cfg2 s3pol dsx snap
	pmcon_a=$(w "$1" "$2" "$3" "$4"); pmcon_b=$(w "$5" "$6" "$7" "$8")
	pm_cfg=$(w "$9" "${10}" "${11}" "${12}"); pm_cfg2=$(w "${13}" "${14}" "${15}" "${16}")
	s3pol=$(w "${17}" "${18}" "${19}" "${20}"); dsx=$(w "${21}" "${22}" "${23}" "${24}")
	snap=${25}
	if [ "$snap" != "$cnt" ]; then
		echo "   (power-management snapshot belongs to attempt 0x$snap, not 0x$cnt)"
		return
	fi
	echo "   Power-management state at the start of the wake (romstage, before FSP-M):"
	echo "   GEN_PMCON_A $pmcon_a  MEM_SR(21)=$(( (pmcon_a >> 21) & 1 ))" \
		"DISB(23)=$(( (pmcon_a >> 23) & 1 )) PWR_FLR(14)=$(( (pmcon_a >> 14) & 1 ))" \
		"SUS_PWR_FLR(16)=$(( (pmcon_a >> 16) & 1 ))"
	echo "   GEN_PMCON_B $pmcon_b  PM_CFG $pm_cfg"
	echo "   PM_CFG2 $pm_cfg2  DRAM_RESET_CTL(26)=$(( (pm_cfg2 >> 26) & 1 ))" \
		"(1 = DRAM_RESET# released, 0 = asserted)"
	echo "   S3_PWRGATE_POL $s3pol  DSX_CFG $dsx"
}

s3trace_summary() {	# <cmos dump before> <cmos dump after>
	local c0 c1 code st _x where
	read -r c0 _x _x <<< "$(s3trace_bytes "$1")"
	read -r c1 code st <<< "$(s3trace_bytes "$2")"
	echo "--- S3 trace (CMOS 0x7d-0x7f; written only by the debug build, variant S)"
	if [ -z "${c1:-}" ]; then
		echo "(no CMOS dump)"
		return
	fi
	case $st in
	01) where=bootblock ;; 02) where=romstage ;; 03) where=postcar ;; 04) where=ramstage ;;
	*) where="stage $st" ;;
	esac
	echo "attempts before: 0x${c0:-??}  after: 0x$c1  last code: 0x$code in $where"
	if [ "${c0:-}" = "$c1" ]; then
		echo "=> No new S3 attempt was recorded. Either this is not the S build, or the"
		echo "   CPU never ran coreboot's code after the wake (or hung before romstage)."
		return
	fi
	echo "=> Last POST code of the wake attempt: 0x$code $(postcode_name "$code") ($where)"
	s3trace_snapshot "$2" "$c1"
	case $code in
	92) echo "   0x92: inside FSP-M (memory init, S3 path)" ;;
	93) echo "   0x93: inside FSP-S (silicon init)" ;;
	fd) echo "   0xfd: coreboot jumped to the OS waking vector; the hang is in Linux" ;;
	esac
}

coreboot_options() {
	local v
	echo "--- coreboot options stored as UEFI variables"
	for v in /sys/firmware/efi/efivars/*; do
		case ${v##*/} in
		me_state-*|me_state_counter-*|power_on_after_fail-*)
			echo "${v##*/}: $(od -An -tx1 "$v" | tr -s ' ')" ;;
		esac
	done 2> /dev/null
	if [ -n "$NVRAMTOOL" ]; then
		echo "--- CMOS options (nvramtool -a)"
		timeout 30 "$NVRAMTOOL" -a 2>&1
	fi
}

collect_baseline() {
	local d=$OUT/before
	mkdir -p "$d"
	say "Recording the current state (about a minute)"
	run_sh "$d" system 'uname -a; echo; cat /proc/cmdline; echo; cat /etc/os-release'
	run_sh "$d" kernel-config 'zcat /proc/config.gz | grep -E "^CONFIG_(PM|SUSPEND|ACPI_SLEEP|HIBERNATE|PM_TRACE|PM_SLEEP_DEBUG|RTC_DRV_CMOS|ACPI_PROCESSOR|DRM_I915)"'
	run_fn "$d" power power_files
	run_sh "$d" dmi 'dmidecode -t 0 -t 1 -t 2 -t 17'
	run "$d" lspci lspci -nnvvv
	run "$d" lsusb lsusb -t
	run "$d" dmesg dmesg
	cbmem_logs "$d"
	[ -n "$INTELTOOL" ] && run "$d" inteltool-p "$INTELTOOL" -p
	[ -n "$INTELTOOL" ] && run "$d" inteltool-G "$INTELTOOL" -G
	[ -n "$SUPERIOTOOL" ] && run "$d" superiotool "$SUPERIOTOOL" -dV
	run_fn "$d" options coreboot_options
	cmos_dump "$d"
	run "$d" pmc python3 -I "$TOP/scripts/pmc_dump.py"
	run_sh "$d" journal-boots 'journalctl --list-boots --no-pager | tail -n 10'
	# Earlier boots may hold the failed suspend the owner already saw.
	run_sh "$d" journal-sleep-earlier 'for b in -1 -2 -3 -4 -5; do echo "=== boot $b"; journalctl -b "$b" --no-pager -o short-monotonic 2>&1 | grep -E -i "PM: |suspend|resume|ACPI: (PM|Waking|Preparing)|sleep" | tail -n 60; done'
	run_sh "$d" journal-k-b-1 'journalctl -b -1 -k --no-pager'
	mkdir -p "$d/acpi"
	cp -r /sys/firmware/acpi/tables/. "$d/acpi/" 2> /dev/null
}

start_heartbeat() {
	# Writes a line every second. A jump in the clock means Linux came back
	# from suspend; then it saves dmesg at once, in case the screen stays dark.
	setsid bash -c '
		out=$1; prev=$(date +%s)
		while :; do
			now=$(date +%s)
			echo "$now $(cut -d" " -f1 /proc/uptime)" >> "$out/heartbeat.log"
			if [ $((now - prev)) -gt 5 ]; then
				echo "RESUMED $(date -Is) after $((now - prev)) s" >> "$out/heartbeat.log"
				dmesg > "$out/heartbeat-dmesg.txt" 2>&1
			fi
			prev=$now
			sync -f "$out/heartbeat.log"
			sleep 1
		done' heartbeat "$OUT" < /dev/null > /dev/null 2>&1 &
	HB_PID=$!
}

write_state() {
	cat > "$STATE.tmp" <<-EOF
		OUT='$OUT'
		TS='$TS'
		BOOT_ID='$BOOT_ID'
		STAGE='$1'
		SUSPEND_AT='${SUSPEND_AT:-}'
		SLEEP_MODE='${SLEEP_MODE:-}'
		WAIT='$WAIT'
		PMTRACE='$PMTRACE'
	EOF
	mv "$STATE.tmp" "$STATE"
	sync
}

# Print the last boot in a cbmem console log that was an S3 resume.
s3_segment() {
	awk '/bootblock starting/ { n++ }
	     { line[NR] = $0; boot[NR] = n }
	     /prev_sleep_state 3/ { s3 = n; found = 1 }
	     END { if (!found) exit 1; for (i = 1; i <= NR; i++) if (boot[i] == s3) print line[i] }' "$1"
}

firmware_summary() {
	local log=$1
	echo "--- firmware log: $log"
	if [ ! -s "$log" ]; then
		echo "(no firmware log)"
		return
	fi
	echo "boots in the log: $(grep -c 'bootblock starting' "$log")"
	grep -E 'prev_sleep_state|GEN_PMCON|GBLRST_CAUSE|HPR_CAUSE0|PM1_STS' "$log" | tail -n 16
	pmcon_flags "$log"
	if s3_segment "$log" > "$OUT/s3-resume-firmware-log.txt"; then
		echo
		echo "An S3 resume is in the log (full text: s3-resume-firmware-log.txt)."
		echo "Its last 40 lines:"
		tail -n 40 "$OUT/s3-resume-firmware-log.txt"
	else
		rm -f "$OUT/s3-resume-firmware-log.txt"
		echo
		echo "No S3 resume in the firmware log (prev_sleep_state 3 not found)."
	fi
}

# Decode the reset/power-failure flags of each GEN_PMCON_A in a firmware log.
pmcon_flags() {
	local _l _t a _b f n=0 gbl=0
	while read -r _l _t a _b; do
		[[ $a =~ ^[0-9a-fA-F]{8}$ ]] || continue
		n=$((n + 1))
		f=
		(( (0x$a >> 24) & 1 )) && { f+=" GBL_RST_STS"; gbl=1; }
		(( (0x$a >> 16) & 1 )) && f+=" SUS_PWR_FLR"
		(( (0x$a >> 14) & 1 )) && f+=" PWR_FLR"
		(( (0x$a >> 9) & 1 )) && f+=" HOST_RST_STS"
		echo "boot $n GEN_PMCON_A $a:${f:- (no reset or power-failure flags)}"
	done < <(grep 'GEN_PMCON:' "$1")
	if [ "$gbl" = 1 ]; then
		echo "GBL_RST_STS: a global reset with power cycle happened. It clears RAM, so"
		echo "the firmware log of anything before it is gone. A Reset press while the"
		echo "CPU is hung becomes a global reset after 4 s."
	fi
}

have_tty() { { : < /dev/tty; } 2> /dev/null; }

ask() {
	local var=$1 prompt=$2 reply=
	if have_tty; then
		printf '%s ' "$prompt" > /dev/tty
		read -r reply < /dev/tty
	fi
	printf -v "$var" '%s' "$reply"
	echo "Q: $prompt" >> "$OUT/answers.txt"
	echo "A: $reply" >> "$OUT/answers.txt"
}

make_archive() {
	local tgz=$TOP/s3-debug-$TS.tar.gz
	tar -C "$BASE" -czf "$tgz" "$TS"
	chown -R "$OWNER": "$BASE" "$tgz" 2> /dev/null
	sync
	ARCHIVE=$tgz
}

# ---- run 2: after a reset, finish a test that did not come back -----------

finish_after_reset() {
	# shellcheck disable=SC1090
	. "$STATE"
	if [ ! -d "$OUT" ]; then
		echo "The unfinished test's folder $OUT is gone; starting over." >&2
		rm -f "$STATE"
		return 1
	fi
	say "Finishing the test from $TS (the board did not come back)"
	local d=$OUT/after-reset
	mkdir -p "$d"
	find_tools
	cbmem_logs "$d"
	# The boot that suspended, by its ID (the owner may have rebooted twice).
	local b=${BOOT_ID//-/}
	run_sh "$d" journal-b-1 "journalctl -b $b --no-pager -o short-monotonic || journalctl -b -1 --no-pager -o short-monotonic"
	run_sh "$d" journal-k-b-1 "journalctl -b $b -k --no-pager -o short-monotonic || journalctl -b -1 -k --no-pager -o short-monotonic"
	run "$d" dmesg dmesg
	run_fn "$d" power power_files
	[ -n "$INTELTOOL" ] && run "$d" inteltool-p "$INTELTOOL" -p
	cmos_dump "$d"
	run "$d" pmc python3 -I "$TOP/scripts/pmc_dump.py"

	echo
	echo "A few questions (press Enter to skip one):"
	: > "$OUT/answers.txt"
	ask Q1 "1. While it was asleep, did the fans and the power LED turn off? (yes/no/blinking/unsure)"
	ask Q2 "2. Did it wake by itself after ${WAIT:-30} s, or did you press the power button? (self/button/never)"
	ask Q3 "3. After waking: fans on? any picture or monitor 'no signal'? keyboard Caps Lock LED working?"
	ask Q4 "4. How did you restart it: the case Reset button, or by holding power? (reset/power)"
	ask Q5 "5. Anything else you noticed?"

	{
		echo "Test $TS, sleep mode: ${SLEEP_MODE:-?}, RTC wake after ${WAIT:-?} s"
		echo "Stage reached before the reset: $STAGE"
		case $STAGE in
		suspending)
			if grep -q RESUMED "$OUT/heartbeat.log" 2> /dev/null; then
				echo "=> Linux ran again after suspend (heartbeat), but the script did not continue."
			else
				echo "=> Linux did not come back: the firmware or the early kernel resume hung."
			fi ;;
		resumed) echo "=> Linux did come back (the script ran after resume), so the screen or input failed." ;;
		esac
		echo
		echo "--- heartbeat"
		if [ -s "$OUT/heartbeat.log" ]; then
			grep RESUMED "$OUT/heartbeat.log" || echo "no RESUMED line: Linux never ran again after suspending"
			echo "suspend started: ${SUSPEND_AT:-?}  last heartbeat: $(grep '^[0-9]' "$OUT/heartbeat.log" | tail -n 1 | cut -d' ' -f1)"
		else
			echo "(no heartbeat log)"
		fi
		echo
		s3trace_summary "$OUT/before/cmos.txt" "$d/cmos.txt"
		echo
		firmware_summary "$d/cbmem-console.txt"
		echo
		echo "--- kernel, previous boot, last 40 lines"
		tail -n 40 "$d/journal-k-b-1.txt"
		if [ "${PMTRACE:-0}" = 1 ]; then
			echo
			echo "--- pm_trace (last device the kernel was suspending or resuming)"
			grep -i -E 'magic number|hash matches|pm_trace' "$d/dmesg.txt" ||
				echo "(no pm_trace lines in dmesg)"
		fi
		echo
		echo "--- answers"
		cat "$OUT/answers.txt"
	} > "$OUT/summary.txt" 2>&1

	rm -f "$STATE"
	make_archive
	say "Done. Send this file: $ARCHIVE"
	echo "Short version of what it found:"
	sed -n '1,8p' "$OUT/summary.txt"
	return 0
}

# ---- run 1 ------------------------------------------------------------------

if [ -f "$STATE" ]; then
	if grep -q "BOOT_ID='$BOOT_ID'" "$STATE"; then
		echo "An earlier run in this boot did not finish; starting a new test."
		rm -f "$STATE"
	else
		finish_after_reset && exit 0
	fi
fi

TS=$(date +%Y%m%d-%H%M%S)
OUT=$BASE/$TS
mkdir -p "$OUT"
say "Output folder: $OUT"
find_tools
collect_baseline

if [ "$NOSUSPEND" = 1 ]; then
	{
		echo "State only (--no-suspend), $TS"
		firmware_summary "$OUT/before/cbmem-console.txt"
	} > "$OUT/summary.txt" 2>&1
	make_archive
	say "Done. Send this file: $ARCHIVE"
	exit 0
fi

if ! command -v rtcwake > /dev/null; then
	echo "rtcwake (util-linux) is missing" >&2
	exit 1
fi

OLD_MODE=$(grep -o '\[[a-z0-9]*\]' /sys/power/mem_sleep | tr -d '[]')
if [ -n "$MODE" ] && [ "$MODE" != "$OLD_MODE" ]; then
	if ! grep -qw "$MODE" /sys/power/mem_sleep; then
		echo "This kernel does not offer $MODE ($(cat /sys/power/mem_sleep))" >&2
		exit 1
	fi
	echo "$MODE" > /sys/power/mem_sleep
fi
SLEEP_MODE=$(grep -o '\[[a-z0-9]*\]' /sys/power/mem_sleep | tr -d '[]')

# More kernel output around suspend and resume.
[ -w /sys/power/pm_debug_messages ] && echo 1 > /sys/power/pm_debug_messages
[ -w /sys/power/pm_print_times ] && echo 1 > /sys/power/pm_print_times
if [ "$PMTRACE" = 1 ]; then
	if [ -w /sys/power/pm_trace ]; then
		echo 1 > /sys/power/pm_trace
	else
		echo "    note: this kernel has no pm_trace; continuing without it"
	fi
fi

start_heartbeat
SUSPEND_AT=$(date +%s)
write_state suspending
journalctl --sync 2> /dev/null
echo "SUSPEND $SUSPEND_AT mode=$SLEEP_MODE" >> "$OUT/heartbeat.log"

say "Suspending ($SLEEP_MODE) in 10 s; the RTC should wake it after $WAIT s"
cat <<EOF
    If it does not wake by itself, press the power button briefly.
    If it wakes but stays dark for a minute: press the case RESET button
    once and wait up to two minutes (it may switch itself off and on).
    Once Linux is back, run the same command:
        sudo $0
    Press Ctrl+C now to cancel.
EOF
sleep 10
sync

rtcwake -m mem -s "$WAIT" > "$OUT/rtcwake.txt" 2>&1
RTC_RC=$?

# Back in Linux. Save the most perishable things first.
d=$OUT/after-resume
mkdir -p "$d"
dmesg > "$d/dmesg.txt" 2>&1
[ -n "$CBMEM" ] && "$CBMEM" -c > "$d/cbmem-console.txt" 2>&1
write_state resumed
echo "rtcwake exit $RTC_RC" >> "$OUT/rtcwake.txt"

say "Back from suspend; recording the state after resume"
[ -n "$CBMEM" ] && run "$d" cbmem-timestamps "$CBMEM" -t
run_fn "$d" power power_files
run "$d" lspci lspci -nnvvv
[ -n "$INTELTOOL" ] && run "$d" inteltool-p "$INTELTOOL" -p
cmos_dump "$d"
run "$d" pmc python3 -I "$TOP/scripts/pmc_dump.py"
sleep 3
kill "$HB_PID" 2> /dev/null
[ -n "$MODE" ] && [ "$MODE" != "$OLD_MODE" ] && echo "$OLD_MODE" > /sys/power/mem_sleep

{
	echo "Test $TS, sleep mode: $SLEEP_MODE, RTC wake after $WAIT s"
	echo "rtcwake exit code: $RTC_RC"
	if [ "$RTC_RC" = 0 ]; then
		echo "=> Linux came back from suspend."
	else
		echo "=> rtcwake failed: the kernel refused or aborted the suspend (rtcwake.txt, dmesg)."
		cat "$OUT/rtcwake.txt"
	fi
	grep RESUMED "$OUT/heartbeat.log"
	echo
	echo "--- kernel suspend/resume messages"
	grep -E -i 'PM: |ACPI: (PM|Waking|Preparing)|failed|error' "$d/dmesg.txt" | tail -n 60
	echo
	s3trace_summary "$OUT/before/cmos.txt" "$d/cmos.txt"
	echo
	firmware_summary "$d/cbmem-console.txt"
} > "$OUT/summary.txt" 2>&1
make_archive

say "If you can read this, the screen came back: press Enter."
echo "    (If nobody answers within 5 minutes, the next run treats the screen as dark.)"
if have_tty && read -r -t 300 < /dev/tty; then
	echo "Screen came back: yes" >> "$OUT/summary.txt"
	rm -f "$STATE"
	make_archive
	say "Done. Send this file: $ARCHIVE"
	sed -n '1,4p' "$OUT/summary.txt"
else
	echo "Screen came back: no answer within 5 minutes" >> "$OUT/summary.txt"
	make_archive
fi
