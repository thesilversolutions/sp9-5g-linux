#!/bin/sh
# Install/remove the arcata camera config: libcamera soft-ISP tuning files + the rear digital-gain udev rule +
# the WirePlumber rule that keeps the IR camera out of PipeWire (afterwards: systemctl --user restart wireplumber).
# Usage: sudo ./install-arcata-camera.sh [remove]
set -e
cd "$(dirname "$0")"; T=/usr/share/libcamera/ipa/simple; R=/etc/udev/rules.d/71-arcata-camera.rules
W=/etc/wireplumber/wireplumber.conf.d/51-arcata-hide-ir-camera.conf
M=/etc/modprobe.d/arcata-dw9719.conf
if [ "${1:-}" = remove ]; then rm -f $T/ov13858.yaml $T/ov5693.yaml $R $W $M; udevadm control --reload; echo removed; exit 0; fi
install -m 0644 simple/ov13858.yaml simple/ov5693.yaml $T/
install -m 0644 71-arcata-camera.rules $R
install -D -m 0644 51-arcata-hide-ir-camera.conf $W
install -m 0644 arcata-dw9719.conf $M
udevadm control --reload
for d in /sys/class/video4linux/v4l-subdev*; do	# apply now, no reboot needed
	grep -q "^ov13858 " $d/name 2>/dev/null && v4l2-ctl -d /dev/$(basename $d) -c digital_gain=3072
done
ls -l $T $R $W $M
echo "now run as yourself: systemctl --user restart wireplumber"
