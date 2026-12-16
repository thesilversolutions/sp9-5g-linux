#!/bin/bash
# Runs INSIDE the builder VM, as root, on a freshly mmdebstrapped (not yet customised) $ROOT:
# saves it as the base snapshot keyed by 40-rootfs.sh, for 39-rootfs-cached.sh to reuse.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
CACHE=$WORK/cache
. $WORK/scripts/rootfs-key.sh; key=$KEY
snap=$CACHE/rootfs-base-$key.tar.zst
mkdir -p "$CACHE"
# Only an un-customised rootfs may become the base. 41-customize.sh writes the marker; the glob also
# catches a tree customised before the marker existed (any arcata kernel, whatever its release string).
if [ -e "$ROOT/etc/arcata/customized" ] || compgen -G "$ROOT/boot/vmlinuz-*arcata*" >/dev/null; then
	echo "refusing: $ROOT is already customised"; exit 1
fi
tar --numeric-owner --xattrs --xattrs-include='*' --acls -I 'zstd -T0 -3' -cpf "$snap.tmp" -C "$ROOT" .
mv "$snap.tmp" "$snap"
chroot "$ROOT" dpkg-query -W -f='${Package}=${Version}\n' | sort > "$CACHE/rootfs-base-$key.packages"
ls -la "$snap"; wc -l < "$CACHE/rootfs-base-$key.packages"
