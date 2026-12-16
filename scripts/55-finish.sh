#!/bin/bash
# Runs on the build machine (not in the VM) after the VM has been shut down cleanly (the target disk uses cache=unsafe).
# Cuts the image after partition 3, moves the backup GPT to the new end, verifies, compresses.
# Usage: 55-finish.sh build-NN
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
TAG=${1:?usage: 55-finish.sh build-NN}
cd $WORK/out
pgrep -f "[q]emu-system-aarch64" >/dev/null && { echo "VM still running; shut it down first"; exit 1; }
# Native builds (no VM) attach target.raw to a loop device (50-image.sh): nothing may still have it mounted.
if losetup -j target.raw | grep -q .; then
	findmnt -rno SOURCE | grep -q "^$(losetup -j target.raw | cut -d: -f1)" && { echo "target.raw still mounted"; exit 1; }
	sync; losetup -j target.raw | cut -d: -f1 | xargs -r -n1 losetup -d
fi
last=$(sgdisk -i 3 target.raw | awk '/^Last sector:/{print $3}')
bytes=$(( (last + 1 + 33) * 512 ))
bytes=$(( (bytes + 1048575) / 1048576 * 1048576 ))
IMG=arcata-ubuntu-$(date +%Y%m%d)-$TAG.img
cp --sparse=always target.raw "$IMG"
truncate -s "$bytes" "$IMG"
sgdisk -e "$IMG" >/dev/null
sgdisk -v "$IMG"
sgdisk -p "$IMG"
# ESP contents straight from the image file (mtools at the partition offset; no loop device)
off=$(( $(sgdisk -i 1 "$IMG" | awk '/^First sector:/{print $3}') * 512 ))
mdir -/ -i "$IMG@@$off" ::/EFI ::/arcata
echo "--- grub.cfg (from the image)"; mtype -i "$IMG@@$off" ::/EFI/BOOT/grub.cfg
fwoff=$(( $(sgdisk -i 2 "$IMG" | awk '/^First sector:/{print $3}') * 512 ))
echo "--- ARCATAFW"; mdir -i "$IMG@@$fwoff" ::/
xz -T0 -6 -k -f "$IMG"
sha256sum "$IMG" "$IMG.xz" | tee "$IMG.xz.sha256"
ls -la "$IMG" "$IMG.xz"
