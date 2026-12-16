#!/bin/bash
# Runs INSIDE the builder VM, as root. Produces $ROOT either from the cached base snapshot or, when
# the package list/pins changed (or no cache exists), by running 40-rootfs.sh and caching the result.
# The cache key (scripts/rootfs-key.sh) hashes the suite, config/rootfs-packages.list and
# config/apt-pins, so any package-list change forces a full rebuild. Customisation (41) always runs on top, fresh.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
CACHE=$WORK/cache
. $WORK/scripts/rootfs-key.sh; key=$KEY
snap=$CACHE/rootfs-base-$key.tar.zst
mkdir -p "$CACHE"
if [ -f "$snap" ]; then
	echo "rootfs: reusing $snap"
	rm -rf "$ROOT"; mkdir -p "$ROOT"
	tar --numeric-owner --xattrs --xattrs-include='*' --acls -I zstd -xpf "$snap" -C "$ROOT"
else
	echo "rootfs: no snapshot for key $key, full build"
	[ -e "$ROOT" ] && rm -rf "$ROOT"
	$WORK/scripts/40-rootfs.sh
	$WORK/scripts/42-snapshot-base.sh
fi
