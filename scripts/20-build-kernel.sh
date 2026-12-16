#!/bin/bash
# Build the kernel as .debs (bindeb-pkg) plus the Arcata DTB, then sanity-decompile the DTB.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
cd $WORK/linux
# patches/series must already be applied (git am) on top of v7.3 (verify-public-series.sh checks the result):
git log --oneline v7.3..HEAD 2>/dev/null || git log --oneline -5
# LOCALVERSION set (empty) so setlocalversion does not append '+' for the local patch commit
export LOCALVERSION=
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- KBUILD_BUILD_USER=arcata KBUILD_BUILD_HOST=arcata-build
# Ubuntu 26.x ships uutils 'install', whose 'install -D' fails when parallel jobs create the same
# missing parent dirs (dtbs_install: "cannot create directory"). Use GNU install for the build.
if install --version 2>/dev/null | grep -q uutils && [ -x /usr/bin/gnuinstall ]; then
	mkdir -p $WORK/out/gnu-shim; ln -sf /usr/bin/gnuinstall $WORK/out/gnu-shim/install
	export PATH=$WORK/out/gnu-shim:$PATH
fi
# No linux-headers .deb: it needs arm64 libssl-dev for a cross build, and nothing here uses DKMS.
make -j"${JOBS:-$(nproc)}" KDEB_PKGVERSION=${KDEB_PKGVERSION:-7.3.0-arcata2} DPKG_FLAGS="-d" DEB_BUILD_PROFILES=pkg.linux-upstream.nokernelheaders bindeb-pkg
make -j"${JOBS:-$(nproc)}" qcom/sc8280xp-microsoft-arcata.dtb
dtb=arch/arm64/boot/dts/qcom/sc8280xp-microsoft-arcata.dtb
cp "$dtb" $WORK/out/
mv -f $WORK/linux-*.deb $WORK/linux-upstream*.buildinfo $WORK/linux-upstream*.changes $WORK/out/ 2>/dev/null || true
dtc -I dtb -O dts -o $WORK/out/sc8280xp-microsoft-arcata.decompiled.dts "$dtb" 2> $WORK/out/dtc-decompile.warnings
echo "DTB OK: $(stat -c%s "$dtb") bytes; model=$(grep -m1 'model =' $WORK/out/sc8280xp-microsoft-arcata.decompiled.dts)"
ls -la $WORK/out/
