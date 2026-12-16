#!/bin/sh
# Install Howdy (face login, github.com/boltgolt/howdy 3.0 beta) for the arcata IR camera. Does NOT touch PAM:
# after this, Howdy is installed and can be enrolled and tested (sudo howdy add / sudo howdy test), but nothing
# uses it for authentication until a line is added to a file in /etc/pam.d by hand.
#
# Everything PAM would run is root-owned (a face login that runs code from a home directory would let anything
# running as that user change what sudo executes):
#   /opt/howdy/venv        Python venv (system site packages + the dlib wheel)
#   /opt/howdy/lib/howdy   Howdy's Python sources incl. recorders/libcamera_reader.py (howdy-libcamera.patch)
#   /opt/howdy/dlib-data   dlib face models
#   /etc/howdy             config.ini, models/ (enrolled faces)
#   /usr/local/lib/aarch64-linux-gnu/security/pam_howdy.so, /usr/local/bin/howdy
#
# OPTIONAL EXTRA, not part of the image. Prepared beforehand as the normal user (paths can be changed with
# HOWDY_SRC / HOWDY_OUT):
#   ~/src/howdy                       git clone https://github.com/boltgolt/howdy, checkout d3ab993,
#                                     then: git apply <repo>/extras/howdy/howdy-libcamera.patch
#   ~/build/out/howdy/wheels/dlib-*.whl   pip wheel dlib --no-deps   (builds dlib; takes a while)
#   ~/build/out/howdy/dlib-data/*.dat     the three dlib-models files (github.com/davisking/dlib-models)
# apt: pkgconf cmake python3-numpy python3-opencv python3-libcamera libpam0g-dev libinih-dev libevdev-dev
#      libopenblas-dev python3-venv meson ninja-build
#
# Usage: sudo install-howdy.sh [remove]
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
U=${SUDO_USER:?run with sudo from your own account}
H=$(getent passwd "$U" | cut -d: -f6)
SRC=${HOWDY_SRC:-$H/src/howdy}; OUT=${HOWDY_OUT:-$H/build/out/howdy}; B=$OUT/build
PAMSO=/usr/local/lib/aarch64-linux-gnu/security/pam_howdy.so
DT=/sys/firmware/devicetree/base/soc@0/cci@ac4c000/i2c-bus@1/camera@60

if [ "${1:-}" = remove ]; then
	if grep -rqs pam_howdy /etc/pam.d; then
		echo "refused: /etc/pam.d still refers to pam_howdy:"; grep -rs pam_howdy /etc/pam.d; exit 1
	fi
	rm -rf /opt/howdy /usr/local/lib/howdy-gtk /usr/local/share/howdy /usr/local/share/howdy-gtk
	rm -f $PAMSO /usr/local/bin/howdy /usr/local/bin/howdy-gtk /usr/local/share/man/man1/howdy.1 \
		/usr/local/share/bash-completion/completions/howdy
	echo "removed (kept /etc/howdy with the config and enrolled faces; delete it by hand if wanted)"; exit 0
fi

WHL=$(ls $OUT/wheels/dlib-*.whl 2>/dev/null | head -1)
[ -n "$WHL" ] || { echo "no dlib wheel in $OUT/wheels"; exit 1; }
for f in dlib_face_recognition_resnet_model_v1 mmod_human_face_detector shape_predictor_5_face_landmarks; do
	[ -s $OUT/dlib-data/$f.dat ] || { echo "missing $OUT/dlib-data/$f.dat"; exit 1; }
done
[ -f $SRC/howdy/src/recorders/libcamera_reader.py ] || { echo "$SRC lacks the libcamera reader (apply howdy-libcamera.patch)"; exit 1; }

echo "== venv /opt/howdy/venv"
mkdir -p /opt/howdy
[ -x /opt/howdy/venv/bin/python ] || python3 -m venv --system-site-packages /opt/howdy/venv
/opt/howdy/venv/bin/pip install -q --no-index --force-reinstall "$WHL"
/opt/howdy/venv/bin/python -c "import dlib, cv2, numpy, libcamera; print('  dlib', dlib.__version__, 'cv2', cv2.__version__)"

echo "== build (as $U)"
sudo -u "$U" rm -rf "$B"
sudo -u "$U" meson setup "$B" "$SRC" -Dpython_path=/opt/howdy/venv/bin/python -Dprefix=/usr/local \
	-Dconfig_dir=/etc/howdy -Ddlib_data_dir=/opt/howdy/dlib-data -Dpy_sources_dir=/opt/howdy/lib >/dev/null
sudo -u "$U" meson compile -C "$B" >/dev/null

echo "== install"
meson install -C "$B" --no-rebuild >/dev/null
chown -R "$U": "$B"
# No howdy-gtk: compare.py starts "howdy-gtk --start-auth-ui" at every authentication if it is on the PATH; here it
# only crashes (root, no gi/elevate modules) and raises an Ubuntu crash report. Without it compare.py just skips the UI.
rm -rf /usr/local/bin/howdy-gtk /opt/howdy/lib/howdy-gtk /usr/local/share/howdy-gtk
install -m 0644 $OUT/dlib-data/*.dat /opt/howdy/dlib-data/
chown -R root:root /opt/howdy /etc/howdy
chmod -R go-w /opt/howdy /etc/howdy

echo "== config /etc/howdy/config.ini"
C=/etc/howdy/config.ini
sed -i "s|^device_path = .*|device_path = $DT|; s|^recording_plugin = .*|recording_plugin = libcamera|" $C
grep -E "^(device_path|recording_plugin|certainty|timeout|dark_threshold) " $C | sed 's/^/  /'

echo
echo "Installed. This script does not edit /etc/pam.d; Howdy is used for authentication by:"
grep -ls pam_howdy /etc/pam.d/* 2>/dev/null | sed 's/^/  /' || true
grep -qs pam_howdy /etc/pam.d/* || echo "  (nothing yet)"
echo "PAM module: $PAMSO"
[ -e $DT ] || echo "note: this device tree has no IR camera node; howdy add/test need it"
echo "Next: sudo howdy add   (enrol your face; real IR frames, the encoding is stored in /etc/howdy/models)"
echo "      sudo howdy test  (live view with the match result; needs a desktop session)"
