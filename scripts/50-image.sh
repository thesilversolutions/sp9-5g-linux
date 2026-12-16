#!/bin/bash
# Runs INSIDE the arm64 builder VM, as root, after 41-customize.sh. Lays out the target disk
# ($WORK/out/target.raw, attached as the VM's third virtio disk) as:
#   p1  ESP       FAT32  512 MiB  EF00  GRUB (removable path EFI/BOOT/BOOTAA64.EFI), kernel, initrd, dtb
#   p2  ARCATAFW  FAT32  256 MiB  0700  visible from Windows; extract-firmware.ps1 writes firmware/ here
#   p3  root      ext4   sized to the rootfs + headroom; grown to fill the stick on first boot
# The host side (55-finish.sh) then truncates the file after p3 and relocates the backup GPT.
# LAYOUT=nvme (the dual-boot kit): the same three partitions, but the ESP is 1 GiB and GRUB is also at
# EFI/arcata/grubaa64.efi (for a firmware boot entry the user creates from Windows); 56-kit.sh cuts the three partitions out
# as separate images that install-arcata.sh writes into free space on the internal NVMe.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
. $WORK/out/ids.env
LAYOUT=${LAYOUT:-usb}
ESP_MIB=512; [ "$LAYOUT" = nvme ] && ESP_MIB=1024
KVER=7.3.0-arcata
DTB=sc8280xp-microsoft-arcata.dtb

# Find the target disk by its exact size, never by name alone. Everything on it is erased.
#   Builder VM (31-vm-start.sh): $WORK/out/target.raw is the VM's third virtio disk, /dev/vdc (16 GiB). If the only
#     16 GiB virtio disk is not /dev/vdc (or there are several), this stops: name the disk to erase explicitly with
#     TARGET_DISK=/dev/vdX.
#   Without a VM (native arm64 build, no /dev/vda): $WORK/out/target.raw is attached to a loop device here, so no
#     real disk is ever a candidate.
# In every case it refuses the disk the running system's root is on and any disk with something mounted.
SIZE=17179869184
DISK=""
if [ -e /dev/vda ]; then
	if [ -n "${TARGET_DISK:-}" ]; then
		DISK=$TARGET_DISK
	else
		found=$(for d in /dev/vd?; do if [ "$(blockdev --getsize64 "$d")" = $SIZE ]; then echo "$d"; fi; done)
		[ "$found" = /dev/vdc ] || {
			echo "the 16 GiB target disk is not exactly /dev/vdc (16 GiB virtio disks: ${found:-none})."
			echo "If you are sure which disk to ERASE, run again with TARGET_DISK=/dev/vdX."; exit 1; }
		DISK=/dev/vdc
	fi
	[ -b "$DISK" ] && [ "$(blockdev --getsize64 "$DISK")" = $SIZE ] || { echo "$DISK is not a 16 GiB disk"; exit 1; }
else
	[ -f $WORK/out/target.raw ] || truncate -s 16G $WORK/out/target.raw
	losetup -j $WORK/out/target.raw | cut -d: -f1 | xargs -r -n1 losetup -d
	DISK=$(losetup -fP --show $WORK/out/target.raw)
	[ "$(blockdev --getsize64 "$DISK")" = $SIZE ] || DISK=""
fi
[ -n "$DISK" ] || { echo "target disk (16 GiB) not found"; exit 1; }
# never the disk the running system lives on, never a disk with anything mounted (as install-arcata.sh)
rootsrc=$(findmnt -no SOURCE / || true)
rootdisks=$(lsblk -nslo NAME "$rootsrc" 2>/dev/null || true)   # the root device and every device under it
if printf '%s\n' "$rootdisks" | grep -qx "$(basename "$DISK")"; then
	echo "$DISK holds the running system's root ($rootsrc): refusing to erase it"; exit 1
fi
mounted=$(lsblk -lno NAME,MOUNTPOINTS "$DISK" | awk 'NF>1 {print $1" -> "$2}')
[ -z "$mounted" ] || { echo "something on $DISK is mounted ($mounted): refusing to erase it; unmount it first"; exit 1; }
P=$DISK; case $DISK in /dev/loop*) P=${DISK}p;; esac   # partition-name prefix
mountpoint -q /mnt/t && { echo "/mnt/t busy"; exit 1; }
echo "target: $DISK"

used=$(du -sxB1M "$ROOT" | cut -f1)
root_mib=$(( used * 115 / 100 + 400 ))
echo "rootfs ${used} MiB -> root partition ${root_mib} MiB"

wipefs -qa "$DISK"
sgdisk -Z "$DISK" >/dev/null
sgdisk -U "$DISK_GUID" \
	-n 1:1MiB:+${ESP_MIB}MiB -t 1:EF00 -c 1:"EFI system" -u 1:"$ESP_PARTUUID" \
	-n 2:0:+256MiB         -t 2:0700 -c 2:ARCATAFW     -u 2:"$FW_PARTUUID" \
	-n 3:0:+"${root_mib}"MiB -t 3:8305 -c 3:arcata-root -u 3:"$ROOT_PARTUUID" \
	"$DISK"
partprobe "$DISK"; udevadm settle

mkfs.vfat -F 32 -n ARCATAESP -i "${ESP_UUID/-/}" "${P}1" >/dev/null
mkfs.vfat -F 32 -n ARCATAFW  -i "${FW_UUID/-/}"  "${P}2" >/dev/null
mkfs.ext4 -q -L arcata-root -U "$ROOT_UUID" -m 1 "${P}3"

mkdir -p /mnt/t
mount "${P}3" /mnt/t
rsync -aHAX --numeric-ids "$ROOT"/ /mnt/t/
mount "${P}1" /mnt/t/boot/efi

ESP=/mnt/t/boot/efi
mkdir -p "$ESP/EFI/BOOT" "$ESP/arcata"
cp "/mnt/t/boot/vmlinuz-$KVER"      "$ESP/arcata/vmlinuz"
cp "/mnt/t/boot/initrd.img-$KVER"   "$ESP/arcata/initrd.img"
cp "/mnt/t/usr/lib/linux-image-$KVER/qcom/$DTB" "$ESP/arcata/$DTB"
# DT workbench fallback: GRUB's 2nd entry boots this; arcata-dt-install keeps it current.
mkdir -p "$ESP/arcata/prev"
cp "$ESP/arcata/$DTB" "$ESP/arcata/prev/$DTB"
# Previous-kernel fallback: GRUB's 3rd entry; arcata-update keeps it at the last kernel that booted OK.
mkdir -p "$ESP/arcata/prevk"
cp "$ESP/arcata/vmlinuz" "$ESP/arcata/initrd.img" "$ESP/arcata/$DTB" "$ESP/arcata/prevk/"

# Kernel command line:
#   clk_ignore_unused pd_ignore_unused  keep firmware-enabled clocks/power domains (display, USB)
#                                       alive while drivers load from the initramfs, as on the X13s
#   arm64.nopauth                       firmware on SC8280XP does not preserve pointer-auth keys
#                                       across its calls; Ubuntu's X13s cmdline carries it
#   efi=noruntime                       no UEFI runtime services: no EFI variable writes, and avoids
#                                       the known SC8280XP runtime-service faults
#   rootwait                            the root is on USB (or NVMe behind PCIe), which enumerates late
COMMON="root=PARTUUID=$ROOT_PARTUUID rootwait ro clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime"
if [ "$LAYOUT" = nvme ]; then where="on the internal NVMe (dual boot with Windows). Everything below lives on THIS install's own Linux ESP; the Windows ESP is never used"
else where="on USB. Everything below lives on THIS stick's ESP"; fi
cat > "$ESP/EFI/BOOT/grub.cfg" <<EOF
# Arcata (Surface Pro 9 5G) - Ubuntu 26.10 $where.
set timeout=10
set default=0
search --no-floppy --fs-uuid --set=root $ESP_UUID

menuentry "Ubuntu 26.10 (Arcata)" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON quiet splash
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - PREVIOUS device tree (if a DT change broke booting)" {
	devicetree /arcata/prev/$DTB
	linux /arcata/vmlinuz $COMMON arcata.prev quiet splash
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - PREVIOUS kernel (if an update broke booting)" {
	devicetree /arcata/prevk/$DTB
	linux /arcata/prevk/vmlinuz $COMMON arcata.prevkernel quiet splash
	initrd /arcata/prevk/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - verbose debug" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON loglevel=8 ignore_loglevel earlycon=efifb keep_bootcon printk.time=1 systemd.show_status=1 systemd.log_target=kmsg log_buf_len=16M
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - no GPU/display driver (EFI framebuffer only)" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON loglevel=7 systemd.show_status=1 module_blacklist=msm,panel_edp
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - text console (no desktop)" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON loglevel=7 systemd.unit=multi-user.target
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - no DSPs (no audio/charging; USB stays at USB 2)" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON loglevel=7 systemd.show_status=1 arcata.nodsp modprobe.blacklist=qcom_q6v5_pas
	initrd /arcata/initrd.img
}
menuentry "Ubuntu 26.10 (Arcata) - no sound card (if audio misbehaves)" {
	devicetree /arcata/$DTB
	linux /arcata/vmlinuz $COMMON loglevel=7 systemd.show_status=1 modprobe.blacklist=snd_soc_sc8280xp
	initrd /arcata/initrd.img
}
# No "UEFI firmware settings" (fwsetup) entry: it works by writing the OsIndications EFI variable.
EOF

# GRUB image for the removable path. Its built-in config finds THIS stick's ESP by its FAT volume
# id, so it can never pick up the Windows ESP on the internal disk. No grub-install, no NVRAM.
cat > /tmp/grub-early.cfg <<EOF
search --no-floppy --fs-uuid --set=root $ESP_UUID
set prefix=(\$root)/EFI/BOOT
configfile (\$root)/EFI/BOOT/grub.cfg
EOF
grub-mkimage -O arm64-efi -o "$ESP/EFI/BOOT/BOOTAA64.EFI" -c /tmp/grub-early.cfg -p /EFI/BOOT \
	part_gpt part_msdos fat ext2 normal linux fdt search search_fs_uuid search_label configfile \
	echo test ls cat reboot halt efi_gop all_video gfxterm font loadenv sleep true
if [ "$LAYOUT" = nvme ]; then
	# A boot entry (created by the user from Windows, never by a script) points here; EFI/BOOT/ stays as the fallback path.
	mkdir -p "$ESP/EFI/arcata"
	cp "$ESP/EFI/BOOT/BOOTAA64.EFI" "$ESP/EFI/arcata/grubaa64.efi"
fi

# ARCATAFW: the firmware extractor and an empty firmware/ folder for it to fill.
mkdir -p /mnt/fw
mount "${P}2" /mnt/fw
mkdir -p /mnt/fw/firmware
cp $WORK/extract-firmware.ps1 /mnt/fw/
mkdir -p /mnt/fw/updates
cat > /mnt/fw/README.txt <<'EOF'
Arcata firmware partition.
updates\ : drop an update here (kernel .deb, .dts, ...) and run 'sudo arcata-update' in Linux.
On the Surface, in Windows (PowerShell, no admin needed):
    powershell -ExecutionPolicy Bypass -File <this drive>:\extract-firmware.ps1
It only reads C:\Windows\System32\DriverStore and writes into this drive's firmware\ folder.
Linux copies firmware\ into /lib/firmware/updates/ at every boot.
EOF
sync
umount /mnt/fw
umount "$ESP"
umount /mnt/t
sgdisk -v "$DISK" | tail -2
sgdisk -i 3 "$DISK" | grep -E "Last sector"
echo "image: done"
