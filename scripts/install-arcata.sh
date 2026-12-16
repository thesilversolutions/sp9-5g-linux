#!/bin/bash
# install-arcata.sh: install the Arcata dual-boot kit into FREE SPACE on the internal disk, next to Windows.
# Run it as root from the Arcata USB rescue stick (never from the internal install itself).
#
#   sudo ./install-arcata.sh --disk /dev/nvme0n1 [--dry-run] [--kit DIR] [--fw-src DIR]
#
# What it does, one step at a time. Every step first prints exactly what it will write and waits for a TYPED
# confirmation; typing anything else skips (or aborts) that step. Nothing is written before the first one.
#   1. partitions   three NEW partitions inside a free-space gap you pick: Linux ESP (1 GiB, FAT32, ARCATAESP),
#                   ARCATAFW (256 MiB, FAT32) and the root (ext4, arcata-root, the rest of the gap or --root-gib)
#   2. images       the kit's ESP and ARCATAFW contents, and the root image (grown to fill its partition)
#   3. firmware     the Windows firmware from the stick's ARCATAFW (extract-firmware.ps1) onto the new ARCATAFW
#                   and into the new root, then the new root's initrd is rebuilt with it (chroot, same arch)
#   4. stick GRUB   (optional) a menu entry on THIS stick's GRUB that boots the internal install
#   5. boot entry   PRINTED ONLY: the bcdedit commands for you to run from Windows. This script never writes EFI
#                   variables and never calls efibootmgr.
# Nothing is copied from the stick's own system (users, Wi-Fi, keys): the internal install's first boot asks for
# a user name and password on tty1, as the stick's did (a keyboard is needed for that).
# It refuses to: touch an existing partition (it checks all of them before and after), write to a partition
# whose GPT entry is not one of the kit's own PARTUUIDs, use a disk that holds anything mounted, or run from
# the disk it installs to.
set -euo pipefail
export LC_ALL=C

KIT=$(cd "$(dirname "$0")" && pwd)
DISK= DRY=0 FWSRC= ROOTGIB= GAP=
while [ $# -gt 0 ]; do
	case "$1" in
	--disk) DISK=$2; shift ;;
	--dry-run) DRY=1 ;;
	--kit) KIT=$2; shift ;;
	--fw-src) FWSRC=$2; shift ;;
	--root-gib) ROOTGIB=$2; shift ;;
	--gap) GAP=$2; shift ;;
	-h|--help) sed -n '2,21p' "$0"; exit 0 ;;
	*) echo "unknown option $1"; exit 1 ;;
	esac; shift
done

say()  { printf '%s\n' "$*"; }
hdr()  { printf '\n==================== %s\n' "$*"; }
die()  { printf 'REFUSED/ABORTED: %s\n' "$*" >&2; exit 1; }
# confirm WORD: the user must type WORD exactly. Returns 1 (skip) otherwise. --dry-run never confirms.
confirm() {
	if [ $DRY = 1 ]; then say "(dry run: not writing; would ask you to type: $1)"; return 1; fi
	local a; read -r -p "Type $1 to do this (anything else skips it): " a
	[ "$a" = "$1" ]
}

[ "$(id -u)" = 0 ] || die "run with sudo"
[ -n "$DISK" ] || die "name the disk: --disk /dev/nvme0n1 (lsblk shows it)"
[ -b "$DISK" ] || die "$DISK is not a block device"
case "$(lsblk -dno TYPE "$DISK")" in disk|loop) ;; *) die "$DISK is not a whole disk" ;; esac   # loop: the build VM's kit test
for t in sgdisk sfdisk blkid lsblk findmnt xz dd e2fsck resize2fs mkfs.vfat fsck.vfat tar sha256sum partx udevadm; do
	command -v $t >/dev/null || die "missing tool: $t"
done

# ---------------------------------------------------------------- kit
. "$KIT/arcata-ids.env"   # LAYOUT ESP_UUID ESP_PARTUUID FW_UUID FW_PARTUUID ROOT_UUID ROOT_PARTUUID
[ "${LAYOUT:-}" = nvme ] || die "$KIT/arcata-ids.env is not an nvme (dual-boot) kit"
TAG=$(cat "$KIT/TAG" 2>/dev/null || echo build-NN)
for f in esp.tar.xz fw.tar.xz root.img.xz SHA256SUMS; do [ -s "$KIT/$f" ] || die "kit file missing: $KIT/$f"; done
hdr "checking the kit ($KIT, $TAG)"
(cd "$KIT" && sha256sum -c --quiet SHA256SUMS) || die "kit checksum mismatch (SHA256SUMS)"
say "kit sha256 OK"
ROOT_IMG_BYTES=$(cat "$KIT/root.img.size")

# ---------------------------------------------------------------- the disk
DN=$(basename "$DISK")
case "$DN" in *[0-9]) PP=${DISK}p ;; *) PP=$DISK ;; esac   # nvme0n1 -> nvme0n1p5, sda -> sda5
# never the disk this system runs from, never a disk with anything mounted
rootdisk=$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" 2>/dev/null | head -1 || true)
[ "$rootdisk" != "$DN" ] || die "$DISK holds the running system's root; run this from the USB stick"
mounted=$(lsblk -lno NAME,MOUNTPOINTS "$DISK" | awk 'NF>1 {print $1" -> "$2}')
[ -z "$mounted" ] || die "something on $DISK is mounted ($mounted); unmount it first"
SS=$(blockdev --getss "$DISK")
ALIGN=$((1048576 / SS))
mib() { echo $(( $1 * 1048576 / SS )); }  # MiB -> sectors
hdr "disk $DISK: $(lsblk -dno SIZE,MODEL "$DISK" | xargs), logical sector $SS bytes"
sgdisk -p "$DISK" | sed -n '/^Number/,$p'
[ "$SS" = 512 ] || say "NOTE: $SS-byte sectors; the FAT partitions are created fresh, the root image is ext4 (sector-size independent)."
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,PARTTYPENAME "$DISK"

# snapshot of every existing partition: number start end type guid name. Re-checked after every write.
snapshot() { sgdisk -p "$1" | awk '/^ +[0-9]+ /{print $1}' | while read -r n; do
	sgdisk -i "$n" "$1" | awk -v n="$n" -F': ' '/^Partition GUID code|^Partition unique GUID|^First sector|^Last sector|^Attribute flags|^Partition name/{printf "%s|", $2} END{print n}'
	done; }
ours_out() { grep -viE "\|($ESP_PARTUUID|$FW_PARTUUID|$ROOT_PARTUUID)\|" || true; }
BEFORE=$(snapshot "$DISK" | ours_out)
STATE_DIR=/root/arcata-install
mkdir -p "$STATE_DIR"
TS=$(date +%Y%m%d-%H%M%S)
sgdisk --backup="$STATE_DIR/gpt-$DN-$TS.bin" "$DISK" >/dev/null
printf '%s\n' "$BEFORE" > "$STATE_DIR/partitions-$DN-$TS.txt"
say "GPT backup (read-only copy, on this stick): $STATE_DIR/gpt-$DN-$TS.bin"

esps=$(sgdisk -p "$DISK" | awk '$6=="EF00"{print $1}')
for n in $esps; do say "existing EFI system partition ${PP}$n ($(blkid -s LABEL -o value "${PP}$n" 2>/dev/null || true)): Windows' ESP. NOT touched."; done

# our partitions already there? (re-run after an interrupted install)
num_of() { local u n; for n in $(sgdisk -p "$DISK" | awk '/^ +[0-9]+ /{print $1}'); do
	u=$(sgdisk -i "$n" "$DISK" | awk -F': ' '/^Partition unique GUID/{print tolower($2)}')
	[ "$u" = "$(echo "$1" | tr A-Z a-z)" ] && { echo "$n"; return 0; }; done; return 1; }
EN=$(num_of "$ESP_PARTUUID" || true); FN=$(num_of "$FW_PARTUUID" || true); RN=$(num_of "$ROOT_PARTUUID" || true)
for u in $ESP_PARTUUID $FW_PARTUUID $ROOT_PARTUUID; do
	for d in $(lsblk -dno NAME | grep -vx "$DN"); do
		blkid -p -s PART_ENTRY_UUID -o value /dev/$d* 2>/dev/null | grep -qix "$u" && die "PARTUUID $u already exists on /dev/$d; is this kit already installed somewhere?"
	done
done

# ---------------------------------------------------------------- step 0: BitLocker (first)
hdr "before anything: BitLocker"
say "Changing the partition table and the boot path makes Windows ask for the BitLocker RECOVERY KEY at its next"
say "boot. Without that key, Windows and everything on C: are gone. So, in Windows, BEFORE this installer:"
say "  1. Save the recovery key OFF this tablet (Microsoft account, printout, another device)."
say "  2. Suspend BitLocker (Control Panel > BitLocker > Suspend protection)."
say "  3. Shrink C: in Windows Disk Management (never from Linux)."
say "Resume BitLocker only after Windows has booted normally again."
if [ $DRY = 0 ]; then
	read -r -p "Type KEY-SAVED if the recovery key is saved off the tablet and BitLocker is suspended: " a
	[ "$a" = KEY-SAVED ] || die "save the BitLocker recovery key and suspend BitLocker first"
fi

# ---------------------------------------------------------------- step 1: partitions
hdr "step 1/5: partitions"
if [ -n "$EN" ] && [ -n "$FN" ] && [ -n "$RN" ]; then
	say "the kit's three partitions already exist: ${PP}$EN (ESP) ${PP}$FN (ARCATAFW) ${PP}$RN (root). Not re-created."
elif [ -n "$EN$FN$RN" ]; then
	die "only some of the kit's partitions exist (ESP=$EN FW=$FN root=$RN); fix by hand (sgdisk -p $DISK)"
else
	# free-space gaps of at least 2 GiB, from the partition table itself
	first=$(sgdisk -p "$DISK" | sed -n 's/.*First usable sector is \([0-9]*\), last usable sector is \([0-9]*\).*/\1 \2/p')
	fu=${first% *}; lu=${first#* }
	gaps=$( { sgdisk -p "$DISK" | awk '/^ +[0-9]+ /{print $2, $3}'; } | sort -n | awk -v fu="$fu" -v lu="$lu" -v min=$(mib 2048) '
		BEGIN{c=fu} { if ($1 > c && $1 - c >= min) print c, $1-1; if ($2+1 > c) c=$2+1 }
		END{ if (lu - c + 1 >= min) print c, lu }')
	[ -n "$gaps" ] || die "no free space of 2 GiB or more on $DISK (shrink C: in Windows Disk Management first)"
	say "free space on $DISK:"
	i=0; while read -r s e; do i=$((i+1)); printf '  gap %d: sectors %s-%s  (%d MiB)\n' $i "$s" "$e" $(( (e - s + 1) * SS / 1048576 )); done <<< "$gaps"
	ngaps=$(wc -l <<< "$gaps")
	if [ -z "$GAP" ]; then
		# one gap: nothing to choose (and the real run and the dry run behave the same)
		if [ "$ngaps" = 1 ]; then GAP=1; say "only one gap: using gap 1"
		elif [ $DRY = 1 ]; then GAP=1; say "(dry run: planning in gap 1)"
		else read -r -p "Which gap number should Linux go into (1-$ngaps)? " GAP; fi
	fi
	# a number only: GAP goes into a sed expression below
	case "$GAP" in ''|*[!0-9]*) die "gap must be a number from 1 to $ngaps (got '$GAP')" ;; esac
	[ "$GAP" -ge 1 ] && [ "$GAP" -le "$ngaps" ] || die "no gap number $GAP (1-$ngaps)"
	line=$(sed -n "${GAP}p" <<< "$gaps"); [ -n "$line" ] || die "no gap number $GAP"
	gs=${line% *}; ge=${line#* }
	a=$(( (gs + ALIGN - 1) / ALIGN * ALIGN ))
	e1=$(( a + $(mib 1024) - 1 ))
	s2=$(( e1 + 1 )); e2=$(( s2 + $(mib 256) - 1 ))
	s3=$(( e2 + 1 ))
	if [ -n "$ROOTGIB" ]; then e3=$(( s3 + $(mib $((ROOTGIB * 1024))) - 1 )); else e3=$(( (ge + 1) / ALIGN * ALIGN - 1 )); fi
	[ $e3 -le $ge ] || die "root of ${ROOTGIB} GiB does not fit in gap $GAP"
	rootbytes=$(( (e3 - s3 + 1) * SS ))
	[ $rootbytes -ge $(( ROOT_IMG_BYTES + 2 * 1073741824 )) ] || die "root partition $((rootbytes / 1048576)) MiB is too small (image $((ROOT_IMG_BYTES / 1048576)) MiB + 2 GiB)"
	[ $rootbytes -ge $(( 64 * 1073741824 )) ] || say "WARNING: root is under 64 GiB ($((rootbytes / 1073741824)) GiB); native kernel builds need room. 100 GB recommended."
	# the first three unused partition numbers
	used=" $(sgdisk -p "$DISK" | awk '/^ +[0-9]+ /{printf "%s ", $1}')"
	nums=(); for n in $(seq 1 128); do case "$used" in *" $n "*) ;; *) nums+=($n) ;; esac; [ ${#nums[@]} = 3 ] && break; done
	EN=${nums[0]}; FN=${nums[1]}; RN=${nums[2]}
	CMD=(sgdisk
		-n "$EN:$a:$e1" -t "$EN:EF00" -c "$EN:Arcata EFI" -u "$EN:$ESP_PARTUUID"
		-n "$FN:$s2:$e2" -t "$FN:0700" -c "$FN:ARCATAFW" -u "$FN:$FW_PARTUUID"
		-n "$RN:$s3:$e3" -t "$RN:8305" -c "$RN:arcata-root" -u "$RN:$ROOT_PARTUUID"
		"$DISK")
	say ""
	say "PLAN (writes only the partition table; every existing partition stays exactly as it is):"
	printf '  %s%s  sectors %s-%s  %6d MiB  Linux ESP  (FAT32 ARCATAESP)\n' "$PP" "$EN" "$a" "$e1" 1024
	printf '  %s%s  sectors %s-%s  %6d MiB  ARCATAFW   (FAT32, visible in Windows)\n' "$PP" "$FN" "$s2" "$e2" 256
	printf '  %s%s  sectors %s-%s  %6d MiB  root       (ext4 arcata-root)\n' "$PP" "$RN" "$s3" "$e3" $(( rootbytes / 1048576 ))
	say "  command: ${CMD[*]}"
	say ""
	say "the table as it would look (sgdisk --pretend, nothing written):"
	sgdisk --pretend "${CMD[@]:1:24}" -p "$DISK" | sed -n '/^Number/,$p'
	say ""
	say "BitLocker must be SUSPENDED and the recovery key saved off the tablet before this step."
	if confirm "PARTITION-$DN"; then
		"${CMD[@]}"
		partx -a "$DISK" 2>/dev/null || true; partx -u "$DISK" 2>/dev/null || true; udevadm settle
		sgdisk -v "$DISK" | tail -2
	else
		say "step 1 skipped: nothing written. The later steps need the partitions; stopping here."
		[ $DRY = 1 ] || exit 0
	fi
fi
check_untouched() {
	local now; now=$(snapshot "$DISK" | ours_out)
	[ "$now" = "$BEFORE" ] || { say "!!! an existing partition changed:"; diff <(echo "$BEFORE") <(echo "$now") || true
		die "STOP. The GPT backup is $STATE_DIR/gpt-$DN-$TS.bin (sgdisk --load-backup restores it). Ask before doing anything else."; }
	say "check: every existing partition entry unchanged ($(echo "$BEFORE" | grep -c .) partitions: sectors, types, GUIDs, attributes, names)"
}
if [ $DRY = 1 ] && [ -z "$(num_of "$ROOT_PARTUUID" || true)" ]; then
	hdr "dry run: steps 2-5 need the partitions; their plans:"
	say "  2: mkfs.vfat + kit files on ${PP}$EN and ${PP}$FN; xz -dc root.img.xz | dd of=${PP}$RN; e2fsck -f; resize2fs"
	say "  3: copy the stick's ARCATAFW firmware/ and extras/ to ${PP}$FN and firmware/ to the root's /lib/firmware/updates; chroot update-initramfs"
	say "  4: optional menu entry in this stick's grub.cfg"
	say "  5: print the boot-entry commands"
	exit 0
fi
check_untouched

# a partition we may write to: on $DISK, number N, GPT unique GUID = ours, nothing mounted
ourpart() { local dev=$PP$1 u; [ -b "$dev" ] || die "$dev missing"
	u=$(sgdisk -i "$1" "$DISK" | awk -F': ' '/^Partition unique GUID/{print toupper($2)}')
	[ "$u" = "$(echo "$2" | tr a-z A-Z)" ] || die "$dev is not the kit's partition ($u != $2)"
	findmnt -rno TARGET "$dev" >/dev/null && die "$dev is mounted"
	echo "$dev"; }
ESPDEV=$(ourpart "$EN" "$ESP_PARTUUID"); FWDEV=$(ourpart "$FN" "$FW_PARTUUID"); ROOTDEV=$(ourpart "$RN" "$ROOT_PARTUUID")
MNT=/run/arcata-install; mkdir -p "$MNT"
cleanup() { for m in "$MNT/root/boot/efi" "$MNT/root/dev/pts" "$MNT/root/dev" "$MNT/root/proc" "$MNT/root/sys" "$MNT/root/run" "$MNT/root" "$MNT/esp" "$MNT/fw" "$MNT/stickfw"; do mountpoint -q "$m" && umount "$m"; done; true; }
trap cleanup EXIT

# ---------------------------------------------------------------- step 2: images
hdr "step 2/5: write the kit"
rb=$(blockdev --getsize64 "$ROOTDEV")
say "PLAN:"
say "  $ESPDEV  ($(( $(blockdev --getsize64 "$ESPDEV") / 1048576 )) MiB): mkfs.vfat -F 32 -n ARCATAESP -i ${ESP_UUID/-/}, then the kit's ESP files (GRUB, kernel, initrd, DTB)"
say "  $FWDEV  ($(( $(blockdev --getsize64 "$FWDEV") / 1048576 )) MiB): mkfs.vfat -F 32 -n ARCATAFW -i ${FW_UUID/-/}, then the kit's ARCATAFW files"
say "  $ROOTDEV ($(( rb / 1048576 )) MiB): xz -dc root.img.xz | dd of=$ROOTDEV  ($(( ROOT_IMG_BYTES / 1048576 )) MiB image), e2fsck -f, resize2fs to fill"
say "  These three are the kit's own partitions (GPT unique GUIDs checked). Everything on them is overwritten."
[ "$rb" -ge "$ROOT_IMG_BYTES" ] || die "root partition smaller than the image"
if confirm "WRITE-KIT"; then
	mkfs.vfat -F 32 -n ARCATAESP -i "${ESP_UUID/-/}" "$ESPDEV" >/dev/null
	mkfs.vfat -F 32 -n ARCATAFW -i "${FW_UUID/-/}" "$FWDEV" >/dev/null
	mkdir -p "$MNT/esp" "$MNT/fw"
	mount -t vfat "$ESPDEV" "$MNT/esp"; xz -dc "$KIT/esp.tar.xz" | tar -C "$MNT/esp" --no-same-owner --no-same-permissions -xf -; sync; umount "$MNT/esp"
	mount -t vfat "$FWDEV" "$MNT/fw"; xz -dc "$KIT/fw.tar.xz" | tar -C "$MNT/fw" --no-same-owner --no-same-permissions -xf -; sync; umount "$MNT/fw"
	say "writing the root image (a few minutes)..."
	xz -dc "$KIT/root.img.xz" | dd of="$ROOTDEV" bs=4M conv=fsync status=progress
	e2fsck -fy "$ROOTDEV" || [ $? -le 1 ]
	resize2fs "$ROOTDEV"
	fsck.vfat -n "$ESPDEV" >/dev/null && fsck.vfat -n "$FWDEV" >/dev/null
	[ "$(blkid -s UUID -o value "$ROOTDEV")" = "$ROOT_UUID" ] || die "root filesystem UUID mismatch after the write"
	[ "$(blkid -s UUID -o value "$ESPDEV")" = "$ESP_UUID" ] || die "ESP UUID mismatch after the write"
	say "step 2 done."
else
	say "step 2 skipped."
fi
check_untouched

mount_root() { mkdir -p "$MNT/root"; mountpoint -q "$MNT/root" || mount "$ROOTDEV" "$MNT/root"
	mountpoint -q "$MNT/root/boot/efi" || mount -t vfat -o umask=0077 "$ESPDEV" "$MNT/root/boot/efi"; }

# ---------------------------------------------------------------- step 3: firmware
hdr "step 3/5: Windows firmware"
if [ -z "$FWSRC" ] && [ -r /etc/arcata/ids ]; then
	sfw=$(. /etc/arcata/ids; echo "/dev/disk/by-partuuid/$FW_PARTUUID")
	if [ -e "$sfw" ] && [ "$(readlink -f "$sfw")" != "$(readlink -f "$FWDEV")" ]; then
		FWSRC=$(findmnt -rno TARGET "$(readlink -f "$sfw")" | head -1 || true)   # already mounted (Files)?
		if [ -z "$FWSRC" ]; then mkdir -p "$MNT/stickfw"; mount -t vfat -o ro "$sfw" "$MNT/stickfw"; FWSRC=$MNT/stickfw; fi
	fi
fi
if [ -z "$FWSRC" ] || [ ! -d "$FWSRC/firmware" ]; then
	say "no firmware source (the stick's ARCATAFW with firmware/ from extract-firmware.ps1, or --fw-src DIR)."
	say "Without it the first boot has no GPU acceleration, battery, charging or sound until you run extract-firmware.ps1"
	say "in Windows onto the internal ARCATAFW (pass -Destination if the stick is plugged in too) and reboot."
else
	say "source: $FWSRC"
	say "  firmware: $(cd "$FWSRC/firmware" && find . -type f | sed 's|.*/||' | sort | tr '\n' ' ')"
	say "  extras:   $(cd "$FWSRC" && find extras -type f 2>/dev/null | wc -l) file(s) (e.g. venus/qcvss8280.mbn, slpi)"
	say "PLAN: copy firmware/, extras/, manifest.csv, machine-info.txt to $FWDEV; firmware/ also into the new root's"
	say "      /lib/firmware/updates/; then 'update-initramfs -u -k 7.3.0-arcata' inside the new root (chroot), which"
	say "      also refreshes the initrd on the new ESP. Writes only to the kit's partitions."
	if confirm "FIRMWARE"; then
		mkdir -p "$MNT/fw"; mount -t vfat "$FWDEV" "$MNT/fw"
		cp -r "$FWSRC/firmware" "$MNT/fw/"
		[ -d "$FWSRC/extras" ] && cp -r "$FWSRC/extras" "$MNT/fw/"
		for f in manifest.csv machine-info.txt; do [ -f "$FWSRC/$f" ] && cp "$FWSRC/$f" "$MNT/fw/"; done
		sync; umount "$MNT/fw"
		mount_root
		mkdir -p "$MNT/root/lib/firmware/updates"; cp -r "$FWSRC/firmware/." "$MNT/root/lib/firmware/updates/"
		for m in proc sys dev dev/pts run; do mkdir -p "$MNT/root/$m"; done
		mount -t proc proc "$MNT/root/proc"; mount -t sysfs sys "$MNT/root/sys"; mount --bind /dev "$MNT/root/dev"
		mount --bind /dev/pts "$MNT/root/dev/pts"; mount -t tmpfs tmpfs "$MNT/root/run"
		chroot "$MNT/root" update-initramfs -u -k 7.3.0-arcata
		cmp "$MNT/root/boot/initrd.img-7.3.0-arcata" "$MNT/root/boot/efi/arcata/initrd.img" || die "ESP initrd not refreshed"
		chroot "$MNT/root" lsinitramfs /boot/initrd.img-7.3.0-arcata | { grep -c 'SurfacePro9/' || true; } | sed 's/^/  firmware files in the new initrd: /'
		for m in run dev/pts dev sys proc; do umount "$MNT/root/$m"; done
		say "step 3 done."
	else
		say "step 3 skipped."
	fi
	mountpoint -q "$MNT/stickfw" && umount "$MNT/stickfw"
fi

cleanup

# ---------------------------------------------------------------- step 4: stick GRUB entry
hdr "step 4/5 (optional): boot the internal install from THIS stick's GRUB menu"
SG=/boot/efi/EFI/BOOT/grub.cfg
entry="menuentry \"Arcata on the internal NVMe ($TAG)\" {
	search --no-floppy --fs-uuid --set=root $ESP_UUID
	configfile /EFI/BOOT/grub.cfg
}"
if [ -f "$SG" ] && grep -q 'Arcata' "$SG"; then
	if grep -q "$ESP_UUID" "$SG"; then say "this stick's grub.cfg already has the entry."
	else
		say "PLAN: append to $SG (this stick's ESP; a copy is kept as $SG.bak-$TS):"
		say "$entry"
		say "It loads the internal install's own GRUB menu. No EFI variables are involved."
		if confirm "STICK-GRUB"; then cp "$SG" "$SG.bak-$TS"; printf '\n%s\n' "$entry" >> "$SG"; sync; say "step 4 done."; else say "step 4 skipped."; fi
	fi
else
	say "no Arcata stick grub.cfg at $SG; skipped."
fi
check_untouched

# ---------------------------------------------------------------- step 5: boot entry (printed only)
hdr "step 5/5: the permanent boot entry: made LATER, by you, from Windows (this script never writes EFI variables)"
cat <<EOT
The internal install's GRUB is at \\EFI\\arcata\\grubaa64.efi (and \\EFI\\BOOT\\BOOTAA64.EFI) on ${PP}$EN.
For now: NO EFI change. Boot this stick (Volume Down + Power) and pick "Arcata on the internal NVMe ($TAG)"
(step 4 added it). That loads the internal install's own GRUB menu.

Later, once the internal install is proven, the permanent entry is made from WINDOWS (administrator Command
Prompt, BitLocker still suspended); Windows writes the firmware variable itself:
     diskpart
       list disk                      (the internal disk, normally disk 0)
       select disk 0
       list partition                 (the 1 GB "Arcata EFI" one: partition $EN here)
       select partition $EN
       assign letter=L
       exit
     bcdedit /copy {bootmgr} /d "Ubuntu (Arcata)"          (prints the new entry's {GUID})
     bcdedit /set {GUID} device partition=L:
     bcdedit /set {GUID} path \\EFI\\arcata\\grubaa64.efi
     bcdedit /set {fwbootmgr} displayorder {GUID} /addlast
     mountvol L: /D
Then Surface UEFI (Volume Up + Power) > Boot configuration: order the entries (Windows first or Linux first).
Resume BitLocker only after Windows boots normally.
(No Linux route: efibootmgr is not installed, efivarfs is read-only and efi=noruntime is set, on purpose.)
EOT
say ""
say "install-arcata.sh finished. GPT backup: $STATE_DIR/gpt-$DN-$TS.bin"
