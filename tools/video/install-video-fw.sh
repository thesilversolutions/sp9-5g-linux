#!/bin/sh
# Install the Surface-signed video codec firmware (qcvss8280.mbn) (the iris video codec, enabled in the DT).
# Source: the ARCATAFW partition's firmware/ or extras/venus/ (from extract-firmware.ps1 run on YOUR tablet), mounted
# read-only. Target: /lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9/, next to the DSP images.
# Harmless on kernels whose DT has iris disabled (nothing requests the file). Run with sudo.
set -eu
DST=/lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
if [ -s $DST/qcvss8280.mbn ]; then echo "already installed: $(ls -la $DST/qcvss8280.mbn)"; exit 0; fi

DEV=$(blkid -L ARCATAFW) || { echo "no ARCATAFW partition"; exit 1; }
MNT=$(mktemp -d)
trap 'umount $MNT 2>/dev/null; rmdir $MNT' EXIT
mount -o ro "$DEV" $MNT
echo "ARCATAFW ($DEV), copies found:"
find $MNT/extras/venus $MNT/firmware -iname qcvss8280.mbn -exec ls -la {} \; 2>/dev/null
SRC=$(find $MNT/firmware $MNT/extras/venus -iname qcvss8280.mbn 2>/dev/null | head -1)
[ -n "$SRC" ] || { echo "qcvss8280.mbn not on ARCATAFW (re-run extract-firmware.ps1 in Windows)"; exit 1; }
if [ "$(find $MNT/extras/venus -iname qcvss8280.mbn 2>/dev/null | xargs -r sha256sum | awk '{ print $1 }' | sort -u | wc -l)" -gt 1 ]; then
	echo "NOTE: the copies differ; using $SRC (please report this)"
fi
install -D -m 644 "$SRC" $DST/qcvss8280.mbn
echo "installed: $(sha256sum $DST/qcvss8280.mbn)"
