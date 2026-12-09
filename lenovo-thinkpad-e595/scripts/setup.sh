#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Prepare ./coreboot for the ThinkPad E595 build.
#
# Run the repository's scripts/setup.sh first: it clones coreboot at the
# pinned commit, applies the ASUS patches on branch asus-prime-b360m-c and
# builds the toolchain. This script then
#   1. checks out the AMD submodules the Picasso build needs
#      (3rdparty/amd_blobs, 3rdparty/blobs);
#   2. creates branch 'ports' = asus-prime-b360m-c + patches/*.patch of this
#      folder (re-applied only when the patches changed).
#
#   FORCE=1   discard local changes in ./coreboot when (re)applying patches
set -euo pipefail

E="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOP="$(cd "$E/.." && pwd)"
CB="$TOP/coreboot"
BASE=asus-prime-b360m-c
BRANCH=ports
SUBMODULES="3rdparty/amd_blobs 3rdparty/blobs"

log() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[ -d "$CB/.git" ] || die "coreboot tree missing: run scripts/setup.sh first"
git -C "$CB" rev-parse -q --verify "$BASE" >/dev/null ||
	die "branch $BASE missing: run scripts/setup.sh first"

for s in $SUBMODULES; do
	if [ -z "$(ls -A "$CB/$s" 2>/dev/null)" ]; then
		log "submodule $s"
		git -C "$CB" submodule update --init --checkout --depth 1 "$s"
	fi
done

STAMP_FILE="$CB/.git/acoreboot-e595-patches.sha256"
STAMP="$( (git -C "$CB" rev-parse "$BASE"; cat "$E"/patches/*.patch) | sha256sum | cut -d' ' -f1)"
if [ "$(git -C "$CB" branch --show-current)" = "$BRANCH" ] &&
   [ "$(cat "$STAMP_FILE" 2>/dev/null)" = "$STAMP" ] &&
   [ -z "$(git -C "$CB" status --porcelain -uno)" ]; then
	log "E595 patches already applied ($(git -C "$CB" rev-parse --short HEAD))"
	exit 0
fi

if [ -n "$(git -C "$CB" status --porcelain -uno)" ] && [ "${FORCE:-0}" != 1 ]; then
	die "coreboot/ has local changes; commit them, or rerun with FORCE=1"
fi
log "branch $BRANCH: $BASE + lenovo-thinkpad-e595/patches/*.patch"
git -C "$CB" checkout -q -f -B "$BRANCH" "$BASE"
git -C "$CB" -c user.name="e595 setup" -c user.email="setup@localhost" \
	am -q --committer-date-is-author-date "$E"/patches/*.patch
echo "$STAMP" > "$STAMP_FILE"
log "done ($(git -C "$CB" rev-parse --short HEAD))"
