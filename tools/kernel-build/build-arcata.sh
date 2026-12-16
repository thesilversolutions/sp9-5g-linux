#!/bin/bash
# Native build of the arcata kernel package on the tablet (same commands as scripts/20-build-kernel.sh, minus the
# cross compile). Needs the dev-tools extra (or the same packages installed by hand).
# Usage: build-arcata.sh NN [BRANCH] [CONFIG]
#   NN      package number -> package version 7.3.0-arcataNN, output $OUTBASE/arcataNN (linux-image .deb + DTB).
#           The kernel release stays 7.3.0-arcata for every build (arcata-update keeps the previous one as fallback).
#   BRANCH  branch of $KDIR to build (default: the current checkout)
#   CONFIG  kernel config to install as .config first (default: keep the tree's .config); normally config/kernel.config
# Settings (environment):
#   KDIR     kernel git tree: v7.3 with patches/series applied (default ~/build/linux-7.3; verify-public-series.sh
#            checks it)
#   OUTBASE  output folder (default ~/build/out)
#   JOBS     parallel jobs (default 8; the tablet has 8 cores)
#   SHIM     a folder whose 'install' is GNU install (Ubuntu's uutils install lacks options kbuild uses); default
#            /usr/local/lib/arcata/gnu-shim from the dev-tools extra
# The tree must be clean.
set -euo pipefail
NN=${1:?usage: build-arcata.sh NN [BRANCH] [CONFIG]}; BRANCH=${2:-}; CONFIG=${3:-}
KDIR=${KDIR:-$HOME/build/linux-7.3}; OUTBASE=${OUTBASE:-$HOME/build/out}; JOBS=${JOBS:-8}
SHIM=${SHIM:-/usr/local/lib/arcata/gnu-shim}
OUT=$OUTBASE/arcata$NN; DEBDIR=$(dirname "$KDIR")   # bindeb-pkg writes the .debs next to the tree
[ -n "$CONFIG" ] && CONFIG=$(realpath "$CONFIG")
"$SHIM/install" --version 2>/dev/null | grep -q GNU || { echo "$SHIM/install is not GNU install (install the dev-tools extra or set SHIM)"; exit 1; }
cd "$KDIR"
[ -n "$BRANCH" ] && git checkout -q "$BRANCH"
if git status --short | grep -v "^??"; then echo "tree not clean"; exit 1; fi
[ -n "$CONFIG" ] && { cp "$CONFIG" .config; make -s olddefconfig; }
mkdir -p "$OUT"
export LOCALVERSION= KBUILD_BUILD_USER=arcata KBUILD_BUILD_HOST=arcata-tablet PATH=$SHIM:$PATH
date; git log --oneline -4
nice -n 15 make -j"$JOBS" KDEB_PKGVERSION=7.3.0-arcata"$NN" DPKG_FLAGS="-d" DEB_BUILD_PROFILES=pkg.linux-upstream.nokernelheaders bindeb-pkg
nice -n 15 make -j"$JOBS" qcom/sc8280xp-microsoft-arcata.dtb
mv -f "$DEBDIR/linux-image-7.3.0-arcata_7.3.0-arcata${NN}_arm64.deb" "$OUT/"
rm -f "$DEBDIR/linux-libc-dev_7.3.0-arcata${NN}_arm64.deb"
cp arch/arm64/boot/dts/qcom/sc8280xp-microsoft-arcata.dtb "$OUT/"
ls -la "$OUT"; date; echo BUILD-DONE
echo "install: sudo arcata-update $OUT   (then reboot; GRUB's 3rd entry boots the previous kernel)"
