#!/bin/sh
# Log both WSA883x speaker amp temperatures every 10 s while you play loud music (Ctrl-C to stop).
# Output also to ~/speaker-temp-<time>.log. The driver reads the sensor only while the amp is OFF (else: last cached
# value), so readings freeze during playback: stop the music, and the reading ~5 s later is the post-playback
# temperature. Close Settings > Sound first: its level meters keep the speaker PCM (and the amps) running.
L=$HOME/speaker-temp-$(date +%H%M%S).log
H=$(for h in /sys/class/hwmon/hwmon*; do [ "$(cat $h/name)" = wsa883x ] && echo $h; done)
echo "time      left  right (C)   sink: $(wpctl inspect @DEFAULT_AUDIO_SINK@ 2>/dev/null | grep -m1 node.description | cut -d'"' -f2)" | tee $L
while :; do
	printf "%s " "$(date +%H:%M:%S)"; for h in $H; do printf "%5.1f " "$(echo "$(cat $h/temp1_input) / 1000" | bc -l)"; done; echo
	sleep 10
done | tee -a $L
