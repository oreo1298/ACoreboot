/* SPDX-License-Identifier: GPL-2.0-only */

/*
 * Debug aid for the PRIME B360M-C S3 resume investigation; not part of the
 * board port. For variant S only, scripts/build.sh copies this file to
 * src/s3trace-debug/ and Makefile.mk to site-local/ in the coreboot tree, and
 * removes both after the build.
 *
 * During an S3 resume, every coreboot POST code is also written to CMOS,
 * which keeps its contents across the global reset that follows a hang:
 *   0x7d  number of traced S3 resume attempts (wraps at 256)
 *   0x7e  last POST code of the latest attempt
 *   0x7f  stage of that code: 1 bootblock, 2 romstage, 3 postcar, 4 ramstage
 * These bytes are outside the board's CMOS option table and its checksum.
 *
 * At the first traced point in romstage (before FSP-M) it also stores, in the
 * upper CMOS bank, the power-management state the wake started with:
 *   0x80  GEN_PMCON_A as read at the start of romstage (MEM_SR, power failures)
 *   0x84  GEN_PMCON_B
 *   0x88  PM_CFG      (PWRMBASE + 0x1818)
 *   0x8c  PM_CFG2     (PWRMBASE + 0x183c; bit 26 DRAM_RESET_CTL)
 *   0x90  S3_PWRGATE_POL
 *   0x94  DSX_CFG
 *   0x98  attempt number this snapshot belongs to
 *
 * Normal boots do not touch any of these. Read them with "nvramtool -x"
 * (scripts/s3-debug.sh does this).
 */

#include <acpi/acpi.h>
#include <arch/io.h>
#include <console/console.h>
#include <pc80/mc146818rtc.h>
#include <device/mmio.h>
#include <intelblocks/pmclib.h>
#include <soc/iomap.h>
#include <soc/pm.h>
#include <soc/pmc.h>
#include <stdint.h>

#define S3T_COUNT	0x7d
#define S3T_CODE	0x7e
#define S3T_STAGE	0x7f

#define S3T_SNAP	0x80

static bool counted;

static void snapshot_pmc(void)
{
	const struct chipset_power_state *ps = pmc_get_power_state();
	const uintptr_t pwrm = PCH_PWRM_BASE_ADDRESS;

	cmos_write32(ps ? ps->gen_pmcon_a : 0xffffffff, S3T_SNAP + 0x00);
	cmos_write32(ps ? ps->gen_pmcon_b : 0xffffffff, S3T_SNAP + 0x04);
	cmos_write32(read32p(pwrm + 0x1818), S3T_SNAP + 0x08);
	cmos_write32(read32p(pwrm + 0x183c), S3T_SNAP + 0x0c);
	cmos_write32(read32p(pwrm + S3_PWRGATE_POL), S3T_SNAP + 0x10);
	cmos_write32(read32p(pwrm + DSX_CFG), S3T_SNAP + 0x14);
	cmos_write(cmos_read(S3T_COUNT), S3T_SNAP + 0x18);
}

static uint8_t stage(void)
{
	if (ENV_BOOTBLOCK)
		return 1;
	if (ENV_SEPARATE_ROMSTAGE)
		return 2;
	if (ENV_POSTCAR)
		return 3;
	if (ENV_RAMSTAGE)
		return 4;
	return 0;
}

static bool s3_resume(void)
{
	/* The bootblock has not read the power state yet: look at SLP_TYP. */
	if (ENV_BOOTBLOCK)
		return ((inl(ACPI_BASE_ADDRESS + PM1_CNT) & SLP_TYP) >> SLP_TYP_SHIFT)
			== SLP_TYP_S3;
	return acpi_is_wakeup_s3();
}

void mainboard_post(uint8_t value)
{
	const uint8_t st = stage();

	if (!st || !s3_resume())
		return;

	/*
	 * Count each attempt once: in the bootblock if it saw the resume,
	 * otherwise in romstage (a bootblock that counted leaves stage 1).
	 */
	if (!counted && st <= 2) {
		counted = true;
		if (st == 1 || cmos_read(S3T_STAGE) != 1)
			cmos_write(cmos_read(S3T_COUNT) + 1, S3T_COUNT);
	}
	if (ENV_SEPARATE_ROMSTAGE) {
		static bool snapped;

		if (!snapped) {
			snapped = true;
			snapshot_pmc();
		}
	}
	cmos_write(value, S3T_CODE);
	cmos_write(st, S3T_STAGE);
}
