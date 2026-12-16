#!/bin/bash
# Runs on the build machine (not in the VM) after 20-build-kernel.sh. Makes the in-place update bundle that
# arcata-update consumes (ARCATAFW/updates/ or any folder: sudo arcata-update DIR):
#   linux-image-7.3.0-arcata_<ver>_arm64.deb   kernel + modules + DTB
#   sc8280xp-microsoft-arcata.dts              the flattened DTS for the DT workbench
#   README.txt                                 shown by arcata-update (optional: the README argument)
# plus, outside updates/: the DTB, its decompiled source and SHA256SUMS.
# Usage: 25-update-bundle.sh 7.3.0-arcataNN TAG [README]   (TAG: any label for this build; README: a text file)
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
VER=${1:?usage: 25-update-bundle.sh 7.3.0-arcataNN TAG [README]}; TAG=${2:?TAG}; README=${3:-}
N=${VER##*-}                      # arcataNN
B=$WORK/out/$N-update
rm -rf "$B"; mkdir -p "$B/updates"
cp "$WORK/out/linux-image-7.3.0-arcata_${VER}_arm64.deb" "$B/updates/"
cp $WORK/linux/arch/arm64/boot/dts/qcom/.sc8280xp-microsoft-arcata.dtb.dts.tmp "$B/updates/sc8280xp-microsoft-arcata.dts"
if [ -n "$README" ]; then cp "$README" "$B/updates/README.txt"; fi
echo "bundle $N for $TAG"
# the DTB inside the package must be the one built here
tmp=$(mktemp -d); dpkg-deb -x "$B/updates/linux-image-7.3.0-arcata_${VER}_arm64.deb" "$tmp"
cmp "$tmp/usr/lib/linux-image-7.3.0-arcata/qcom/sc8280xp-microsoft-arcata.dtb" $WORK/linux/arch/arm64/boot/dts/qcom/sc8280xp-microsoft-arcata.dtb
cp $WORK/linux/arch/arm64/boot/dts/qcom/sc8280xp-microsoft-arcata.dtb "$B/"
dtc -I dtb -O dts -o "$B/sc8280xp-microsoft-arcata.decompiled.dts" "$B/sc8280xp-microsoft-arcata.dtb" 2>/dev/null
rm -rf "$tmp"
tar -C "$B" -cf "$WORK/out/$N-update.tar" updates
(cd "$B" && sha256sum updates/* sc8280xp-microsoft-arcata.dtb sc8280xp-microsoft-arcata.decompiled.dts > SHA256SUMS)
sha256sum "$WORK/out/$N-update.tar"
cat "$B/SHA256SUMS"
