## SPDX-License-Identifier: GPL-2.0-only

# Debug only: record S3 resume POST codes in CMOS (see s3trace.c).
# coreboot builds per-stage objects only for sources under src/, so
# scripts/build.sh puts s3trace.c in src/s3trace-debug/.
bootblock-y += ../src/s3trace-debug/s3trace.c
romstage-y += ../src/s3trace-debug/s3trace.c
postcar-y += ../src/s3trace-debug/s3trace.c
ramstage-y += ../src/s3trace-debug/s3trace.c
