#!/bin/sh
# Real core clock per cluster (dependent-add loop, ~1 add/cycle), plus uptime, suspend count and LMh IRQ totals.
D=$(dirname "$0"); [ -x $D/cpu-mhz ] || gcc -O2 -o $D/cpu-mhz $D/mhz.c
echo "up since $(uptime -s), suspends this boot: $(journalctl -b -q --no-pager 2>/dev/null | grep -c 'PM: suspend exit')," \
	"battery $(cat /sys/class/power_supply/qcom-battmgr-bat/status)"
grep dcvsh /proc/interrupts | awk '{ s = 0; for (i = 2; i <= 9; i++) s += $i; print $NF, s }'
for c in 0 4; do printf "cpu%s " $c; taskset -c $c $D/cpu-mhz; done
