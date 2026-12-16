#!/bin/bash
# Runs INSIDE the arm64 builder VM, as root. Builds an installed Ubuntu 26.10 (stonking) arm64
# desktop-minimal system into $ROOT with mmdebstrap (native: the VM is arm64, so no qemu-user).
# Package list: config/rootfs-packages.list. apt pins: config/apt-pins (installed by --setup-hook,
# BEFORE the first package, so no Recommends can drag in an Ubuntu kernel, grub-efi, shim, ...).
# Normally called through 39-rootfs-cached.sh, which reuses a cached base snapshot when it can.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
. $WORK/scripts/rootfs-key.sh   # SUITE MIRROR KEY

[ -e "$ROOT" ] && { echo "$ROOT exists; remove it first"; exit 1; }
INCLUDE=$(grep -vE '^\s*(#|$)' $WORK/config/rootfs-packages.list | paste -sd,)

mmdebstrap --arch=arm64 --variant=apt \
  --components="main restricted universe multiverse" \
  --aptopt='APT::Install-Recommends "true"' \
  --aptopt='Acquire::Retries "5"' \
  --setup-hook="mkdir -p \"\$1/etc/apt/preferences.d\" && cp $WORK/config/apt-pins \"\$1/etc/apt/preferences.d/arcata-pins\"" \
  --include="$INCLUDE" \
  "$SUITE" "$ROOT" \
  "deb $MIRROR $SUITE main restricted universe multiverse" \
  "deb $MIRROR $SUITE-updates main restricted universe multiverse" \
  "deb $MIRROR $SUITE-security main restricted universe multiverse"

du -sh "$ROOT"
