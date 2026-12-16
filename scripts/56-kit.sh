#!/bin/bash
# Runs on the build machine (not in the VM) after 50-image.sh + 60-verify-vm.sh with LAYOUT=nvme, with the image's
# partitions unmounted and synced in the VM (or the VM shut down). Cuts the dual-boot kit out of target.raw:
#   esp.tar.xz   the Linux ESP's files (GRUB at EFI/BOOT and EFI/arcata, kernel, initrd, DTBs)
#   fw.tar.xz    ARCATAFW's files (extract-firmware.ps1, README.txt, empty firmware/ and updates/)
#   root.img.xz  the root partition as an ext4 image (install-arcata.sh dd's it and grows it)
#   install-arcata.sh, arcata-ids.env, TAG, root.img.size, SHA256SUMS
# The FAT partitions travel as file archives (the installer re-creates them with the same volume ids), so the
# kit does not depend on the internal disk's sector size.
# Usage: [KIT_NOTES=file] 56-kit.sh TAG   (TAG: any label for this build, e.g. build-01)
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
TAG=${1:?usage: 56-kit.sh TAG}
. $WORK/out/ids.env
[ "${LAYOUT:-usb}" = nvme ] || { echo "out/ids.env is not LAYOUT=nvme"; exit 1; }
cd $WORK/out
K=$WORK/out/$TAG-kit
T=$WORK/out/kit-tmp
rm -rf "$K" "$T"; mkdir -p "$K" "$T/esp" "$T/fw"
part() { sgdisk -i "$1" target.raw | awk -v k="$2" -F': ' '$1==k {print $2+0}'; }
off() { echo $(( $(part "$1" "First sector") * 512 )); }
len() { echo $(( ($(part "$1" "Last sector") - $(part "$1" "First sector") + 1) * 512 )); }
for n in 1 2 3; do
	u=$(sgdisk -i $n target.raw | awk -F': ' '/^Partition unique GUID/{print tolower($2)}')
	want=$(case $n in 1) echo $ESP_PARTUUID;; 2) echo $FW_PARTUUID;; 3) echo $ROOT_PARTUUID;; esac)
	[ "$u" = "$(echo "$want" | tr A-Z a-z)" ] || { echo "target.raw partition $n is not this build's ($u)"; exit 1; }
done
[ "$(len 1)" = 1073741824 ] || { echo "ESP is not 1 GiB"; exit 1; }
mcopy -s -n -m -i "target.raw@@$(off 1)" '::/*' "$T/esp/"
mcopy -s -n -m -i "target.raw@@$(off 2)" '::/*' "$T/fw/"
tar -C "$T/esp" --owner=0 --group=0 -cf - . | nice -n 19 xz -T12 -6 > "$K/esp.tar.xz"
tar -C "$T/fw" --owner=0 --group=0 -cf - . | nice -n 19 xz -T12 -6 > "$K/fw.tar.xz"
echo "ESP files: $(cd "$T/esp" && find . -type f | sort | tr '\n' ' ')"
echo "ARCATAFW files: $(cd "$T/fw" && find . | sort | tr '\n' ' ')"
nice -n 19 ionice -c3 dd if=target.raw of="$T/root.img" bs=1M iflag=skip_bytes,count_bytes skip="$(off 3)" count="$(len 3)" conv=sparse status=none
e2fsck -fn "$T/root.img"
[ "$(blkid -s UUID -o value "$T/root.img")" = "$ROOT_UUID" ] || { echo "root image UUID mismatch"; exit 1; }
stat -c %s "$T/root.img" > "$K/root.img.size"
nice -n 19 ionice -c3 xz -T12 -6 -c "$T/root.img" > "$K/root.img.xz"
xz -t "$K/root.img.xz"
install -m 0755 $WORK/scripts/install-arcata.sh "$K/install-arcata.sh"
cp $WORK/out/ids.env "$K/arcata-ids.env"
echo "$TAG" > "$K/TAG"
[ -n "${KIT_NOTES:-}" ] && cp "$KIT_NOTES" "$K/INSTALL.txt"	# optional: KIT_NOTES=<a text file> travels with the kit
(cd "$K" && sha256sum esp.tar.xz fw.tar.xz root.img.xz install-arcata.sh arcata-ids.env root.img.size TAG > SHA256SUMS)
sha256sum "$T/root.img" | sed 's|$WORK/out/kit-tmp/||' > "$K/root.img.sha256-uncompressed"
rm -rf "$T"
ls -la "$K"; cat "$K/SHA256SUMS"
