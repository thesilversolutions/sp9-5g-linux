#!/bin/sh
# Install / restore the arcata-patched libcamera 0.7.0 (simple pipeline fixes) over Ubuntu's 0.7.0 packages.
# Usage: sudo ./install-libcamera-arcata.sh install DIR   (DIR = your staged build of libcamera 0.7.0 + the patches here)
#        sudo ./install-libcamera-arcata.sh restore       (put Ubuntu's files back, release the apt hold)
# Replaces only: libcamera.so.0.7.0, libcamera-base.so.0.7.0, ipa_soft_simple.so(+.sign), soft_ipa_proxy.
# libcamera.so and the IPA are built together (same signing key); Ubuntu's other IPA modules then load isolated.
# Source: upstream v0.7.0 + Ubuntu 0.7.0-1ubuntu2 debian/patches (same exported symbols, python3-libcamera works)
# + config/camera/libcamera/*.patch, built with Ubuntu's paths (--prefix=/usr, libexec/aarch64-linux-gnu) and GPU debayer.
# Patches: 0001-0002 tuning; 0003 sets the media links on every configure (cameras after a sleep); 0004 releases
# the V4L2 buffer cache entry when QBUF fails (its error path has not been hit on hardware yet).
# Afterwards, as yourself: systemctl --user restart wireplumber pipewire
# Licence: the *.patch files here change libcamera (https://libcamera.org/), so each change is under the licence
# of the libcamera file it changes (each file's SPDX line names it; the library is mostly LGPL-2.1-or-later),
# not under this repository's MIT licence. A libcamera built with them is distributed under libcamera's terms,
# with these patches as part of its source. This script itself is MIT.
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
L=/usr/lib/aarch64-linux-gnu; X=/usr/libexec/aarch64-linux-gnu/libcamera; B=/var/lib/arcata/libcamera-orig
FILES="$L/libcamera.so.0.7.0 $L/libcamera-base.so.0.7.0 $L/libcamera/ipa/ipa_soft_simple.so $L/libcamera/ipa/ipa_soft_simple.so.sign $X/soft_ipa_proxy"
case "${1:-}" in
install)
	D=${2:?staged dir}
	for f in libcamera.so.0.7.0 libcamera-base.so.0.7.0 ipa_soft_simple.so ipa_soft_simple.so.sign soft_ipa_proxy; do
		[ -f "$D/$f" ] || { echo "missing $D/$f"; exit 1; }; done
	if [ ! -d $B ]; then	# keep Ubuntu's originals once (a second install must not back up our own files)
		mkdir -p $B; for f in $FILES; do cp -a "$f" $B/; done
		dpkg-query -W -f='${Package} ${Version}\n' libcamera0.7 libcamera-ipa > $B/versions
	fi
	install -m 644 "$D/libcamera.so.0.7.0" "$D/libcamera-base.so.0.7.0" $L/
	install -m 755 "$D/ipa_soft_simple.so" $L/libcamera/ipa/
	install -m 644 "$D/ipa_soft_simple.so.sign" $L/libcamera/ipa/
	install -m 755 "$D/soft_ipa_proxy" $X/
	ldconfig
	apt-mark hold libcamera0.7 libcamera-ipa >/dev/null
	echo "installed (originals in $B, packages held). Now: systemctl --user restart wireplumber pipewire" ;;
restore)
	[ -d $B ] || { echo "no backup in $B"; exit 1; }
	cp -a $B/libcamera.so.0.7.0 $B/libcamera-base.so.0.7.0 $L/
	cp -a $B/ipa_soft_simple.so $B/ipa_soft_simple.so.sign $L/libcamera/ipa/
	cp -a $B/soft_ipa_proxy $X/
	ldconfig
	apt-mark unhold libcamera0.7 libcamera-ipa >/dev/null
	rm -rf $B
	echo "restored Ubuntu's libcamera. Now: systemctl --user restart wireplumber pipewire" ;;
*) echo "usage: $0 install DIR | restore"; exit 1 ;;
esac
