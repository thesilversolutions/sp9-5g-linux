#!/bin/bash
# Generate the image's partition identities ONCE; every later script reads them. (No password: the first
# boot asks for it.)
# LAYOUT:          usb  = the USB stick image (one whole-disk image, root grown on first boot)
#                   nvme = the dual-boot kit for the internal NVMe next to Windows (partition images that
#                          install-arcata.sh writes into free space; 1 GiB Linux ESP, no growroot)
# Usage: LAYOUT=nvme 45-ids.sh   (default nvme; a stick image needs LAYOUT=usb)
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
f=$WORK/out/ids.env
[ -f "$f" ] && { echo "$f exists, keeping it"; exit 0; }
hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F; }
esp=$(hex 4); fw=$(hex 4)
cat > "$f" <<EOT
LAYOUT=${LAYOUT:-nvme}
ESP_UUID=${esp:0:4}-${esp:4:4}
ESP_PARTUUID=$(cat /proc/sys/kernel/random/uuid)
FW_UUID=${fw:0:4}-${fw:4:4}
FW_PARTUUID=$(cat /proc/sys/kernel/random/uuid)
ROOT_UUID=$(cat /proc/sys/kernel/random/uuid)
ROOT_PARTUUID=$(cat /proc/sys/kernel/random/uuid)
DISK_GUID=$(cat /proc/sys/kernel/random/uuid)
EOT
cat "$f"
