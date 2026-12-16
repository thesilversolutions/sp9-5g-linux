#!/bin/sh
# Same scene with the rear, then the front camera (repo tuning files, --metadata). Waits for Enter before each.
# Output: ~/cam-snaps/<time>-{rear,front}.bin + .txt (last frame only). Usage: snap-both.sh [rear|front|both]
O=$HOME/cam-snaps; mkdir -p $O; cd $O; t=$(date +%H%M%S)
export LIBCAMERA_IPA_CONFIG_PATH=$(cd "$(dirname "$0")/../../config/camera" && pwd)
# libcamera's camera numbers change between boots (rear 1 / front 2 on one boot, the other way round on another), so look
# them up by name every time.
camidx() { cam -l 2>/dev/null | awk -v w="$1 camera" 'index($0, w) { sub(":", "", $1); print $1; exit }'; }
snap() {	# name cam-index stream-opts frames
	timeout 25 cam -c $2 --capture=$4 --metadata --stream $3 --file=tmp-#.bin > $t-$1.txt 2>&1
	mv "$(ls tmp-*.bin | tail -1)" $t-$1.bin; rm -f tmp-*.bin
	echo "$1: $(grep -E 'AnalogueGain|ExposureTime' $t-$1.txt | tail -2 | tr -d '\t' | tr '\n' ' ')"
}
case "${1:-both}" in rear|both)
	printf "REAR: point the BACK of the tablet at the scene, hold still, press Enter... "; read x
	snap rear "$(camidx back)" width=1280,height=960,pixelformat=XRGB8888 45 ;; esac
case "${1:-both}" in front|both)
	printf "FRONT: screen facing the SAME scene, press Enter... "; read x
	snap front "$(camidx front)" pixelformat=XRGB8888 35 ;; esac
echo "done ($O/$t-*)"
