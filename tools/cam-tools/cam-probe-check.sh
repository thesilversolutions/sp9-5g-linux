#!/bin/sh
# One line per boot: did the camera sensors probe, how many cameras does libcamera list. No streaming, no sudo.
# Appends to ~/cam-probe-log.txt. Run once after each boot (a few boots per DT) to get a failure rate.
# Usage: cam-probe-check.sh [label]
L=$HOME/cam-probe-log.txt
B=/sys/firmware/devicetree/base	# /proc/device-tree is a symlink (find does not follow it)
ir=no; [ -d $B/soc@0/cci@ac4c000/i2c-bus@1/camera@60 ] && ir=yes
L3=$(find $B/soc@0 -path '*pmic@c/regulators/ldo3' 2>/dev/null | head -1)
l3on=no; [ -n "$L3" ] && [ -e "$L3/regulator-always-on" ] && l3on=yes
rst=no; [ -n "$(find $B/soc@0 -path '*cam-front-default-state' 2>/dev/null | while read n; do [ -e $n/output-low ] && echo y; done)" ] && rst=yes
f=ok; dmesg | grep -q 'ov5693.*probe with driver ov5693 failed' && f=FAIL
i=ok; dmesg | grep -q 'vd55g0.*failed\|vd55g0.*error' && i=FAIL
cci=$(dmesg | grep -c 'cci.*timeout')
retries=$(dmesg | grep -c 'ov5693.*power cycling')
n=$(cam -l 2>/dev/null | grep -c -E '^[0-9]+:')
line="$(date '+%F %T') boot=$(cut -d' ' -f1 /proc/uptime | cut -d. -f1)s ir_node=$ir l3_always_on=$l3on reset_low=$rst front_probe=$f ir_probe=$i cci_timeouts=$cci front_retries=$retries cameras=$n ${1:-}"
echo "$line" | tee -a $L
