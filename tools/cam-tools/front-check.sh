#!/bin/sh
# Front OV5693 stream check on its own TEST PATTERN (colour bars: the room is not imaged), nothing saved.
# Prints frames received, libcamera errors (ov13858 noise filtered), csiphy/csid/vfe IRQ deltas, links in use,
# new kernel messages. Usage: sudo front-check.sh   afterwards (as yourself): systemctl --user restart wireplumber
set -u
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
M=/dev/media0
S=$(media-ctl -d $M -p | sed -n 's/^- entity [0-9]*: \(ov5693 [^ ]*\) .*/\1/p' | head -1)
SD=$(media-ctl -d $M -e "$S")
C=$(cam -l 2>/dev/null | awk '/front camera|camera@36/ { sub(":", "", $1); print $1; exit }')
[ -n "$C" ] || { echo "front camera not listed"; exit 1; }
irqs() { grep -E "msm_(csiphy[0-9]|csid[0-9]|vfe[0-9])\$" /proc/interrupts | awk '{s=0; for(i=2;i<NF-2;i++) if ($i ~ /^[0-9]+$/) s+=$i; if (s) printf "%s=%d ", substr($NF, 15), s}'; echo; }
v4l2-ctl -d $SD -c test_pattern=2 || exit 1
B=$(dmesg | wc -l); echo "irqs before: $(irqs)"
T0=$(date +%s); L=$(mktemp)
timeout 20 cam -c $C --capture=5 --stream pixelformat=XRGB8888 > $L 2>&1	# processed (soft ISP): the front gives no frames in role=raw, even on stock camss
echo "frames: $(grep -c 'seq:' $L)/5 in $(( $(date +%s) - T0 )) s"
grep 'seq:' $L | head -5
grep -E 'ERROR|WARN.*(Simple|Pipeline|Camera |V4L2)' $L | grep -v -E 'ov13858|rectangle|Debayer|vd55g0' | sort -u | head -10
rm -f $L
echo "irqs after:  $(irqs)"
echo "--- links: $S -> csiphy3 -> csid -> vfe"
media-ctl -d $M -p | awk -v s="$S" '/^- entity/ {e=$0} index($0, "\""s"\"") && /->/ {print "  " $0} /msm_csiphy3/ && /^- entity/ {f=1} f && /->/ && /ENABLED/ {print "  csiphy3" $0} f && /^$/ {f=0}'
v4l2-ctl -d $SD -c test_pattern=0
echo "--- kernel"; dmesg | tail -n +$((B + 1)) | grep -v 'vd55g0.*TEST' | tail -10
echo "now run as yourself: systemctl --user restart wireplumber"
