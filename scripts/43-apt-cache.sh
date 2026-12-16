#!/bin/bash
# Runs INSIDE the builder VM, as root. Fills $WORK/cache/apt-archives with the exact .debs of the base
# snapshot (mmdebstrap deletes its downloads). Kept for offline/partial rebuilds; 40-rootfs.sh does
# not consume it yet.
# Reports expected vs. downloaded and lists every package=version it could not fetch (e.g. a version
# since superseded in -updates and dropped from the archive). Exit 0 = complete, 2 = incomplete.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
CACHE=$WORK/cache
. $WORK/scripts/rootfs-key.sh; key=$KEY
list=$CACHE/rootfs-base-$key.packages
ARCH=$CACHE/apt-archives
WORK=/tmp/aptcache-root
mkdir -p "$ARCH/partial" "$WORK"
tar --numeric-owner -I zstd -xpf "$CACHE/rootfs-base-$key.tar.zst" -C "$WORK"
mount --bind "$ARCH" "$WORK/var/cache/apt/archives"
mount -t proc proc "$WORK/proc"
cp /etc/resolv.conf "$WORK/etc/resolv.conf"
cleanup() {
	umount "$WORK/proc" 2>/dev/null || true
	# Never rm -rf while the cache is still bind-mounted inside: it would delete the cache itself.
	if umount "$WORK/var/cache/apt/archives" && ! findmnt -rn -T "$WORK/var/cache/apt/archives" | grep -q "$WORK"; then
		rm -rf "$WORK"
	else
		echo "WARNING: $WORK/var/cache/apt/archives still mounted; NOT removing $WORK" >&2
	fi
}
trap cleanup EXIT

chroot "$WORK" apt-get update -qq

# .deb file name for package=version as apt stores it (epoch ':' is written as %3a).
deb_for() { local p=${1%%=*} v=${1#*=}; compgen -G "$ARCH/${p}_${v//:/%3a}_*.deb" >/dev/null; }

# One batch first (fast); apt aborts the whole batch if any single version is unavailable, so on
# failure fall back to one package at a time for whatever is still missing.
rc=0
chroot "$WORK" apt-get -qq --download-only --reinstall -y install $(cat "$list") || rc=$?
if [ $rc -ne 0 ]; then
	echo "batch download failed (rc=$rc); retrying missing packages one by one"
	while read -r pv; do
		deb_for "$pv" || chroot "$WORK" apt-get -qq --download-only --reinstall -y install "$pv" >/dev/null 2>&1 || true
	done < "$list"
fi

expected=$(wc -l < "$list")
missing=$(while read -r pv; do deb_for "$pv" || echo "$pv"; done < "$list")
nmissing=$(printf '%s' "$missing" | grep -c . || true)
echo "apt cache: expected $expected, downloaded $((expected - nmissing)), missing $nmissing  ($(du -sh "$ARCH" | cut -f1) in $ARCH)"
if [ "$nmissing" -gt 0 ]; then
	printf '%s\n' "$missing" | tee "$CACHE/apt-archives.missing" | sed 's/^/  missing: /'
	exit 2
fi
rm -f "$CACHE/apt-archives.missing"
