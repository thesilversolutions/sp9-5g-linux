# shellcheck shell=bash
# EXTRAS=dev-tools: native kernel builds on the tablet (incl. bindeb-pkg, tools/kernel-build/build-arcata.sh),
# DSDT reading (acpica-tools), meson/ninja for building libcamera or iptsd, btop. Sourced by
# scripts/41-customize.sh ($ROOT, $WORK, inr). OFF by default (makes the image larger).
inr apt-get install -y --no-install-recommends flex bison bc libelf-dev gcc make libssl-dev dpkg-dev debhelper \
	acpica-tools btop gnu-coreutils meson ninja-build
# Ubuntu's uutils 'install -D' races in parallel kernel builds: build-arcata.sh puts this GNU install shim first in PATH.
install -d "$ROOT/usr/local/lib/arcata/gnu-shim"
ln -sf /usr/bin/gnuinstall "$ROOT/usr/local/lib/arcata/gnu-shim/install"
