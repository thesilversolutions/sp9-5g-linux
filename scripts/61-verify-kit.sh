#!/bin/bash
# Runs INSIDE the builder VM, as root, after 56-kit.sh. Tests the dual-boot kit end to end on a FAKE
# internal disk (a sparse file on a loop device, laid out like the tablet's Windows disk with a gap after C:):
#   - install-arcata.sh refuses the VM's own root disk; --dry-run and a declined confirmation write nothing
#   - a full run (typed confirmations fed on stdin) creates the three partitions in the gap only, and every
#     "Windows" partition is byte-identical before and after (whole fake ESP, first/last 16 MiB of the others)
#   - then 60-verify-vm.sh runs against the INSTALLED partitions (by PARTUUID)
# target.raw's GPT (vdc) is wiped first: it carries the same PARTUUIDs as the kit, and both the installer's
# duplicate check and 60-verify need them unique. 56-kit.sh must have finished before this runs.
# Usage: 61-verify-kit.sh build-NN
set -uo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
TAG=${1:?usage: 61-verify-kit.sh build-NN}
K=$WORK/out/$TAG-kit
. $WORK/out/ids.env
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }
[ -s "$K/SHA256SUMS" ] || { echo "no kit at $K"; exit 1; }

for d in /dev/vd?; do
	if sgdisk -i 1 "$d" 2>/dev/null | grep -qi "$ESP_PARTUUID"; then echo "wiping the GPT of $d (target.raw, already cut into the kit)"; sgdisk -Z "$d" >/dev/null; partprobe "$d" 2>/dev/null; fi
done
udevadm settle

F=/var/tmp/fake-nvme.raw
rm -f $F; truncate -s 160G $F
L=$(losetup -fP --show $F); LN=$(basename $L)
trap 'umount -R /mnt/kv 2>/dev/null; losetup -d $L; rm -f $F' EXIT
# Windows-like: ESP 260 MiB, MSR 16 MiB, C: 60 GiB, [gap ~98 GiB], recovery 1.1 GiB at the end
sgdisk -n 1:2048:+260M -t 1:EF00 -c 1:"EFI system partition" \
	-n 2:0:+16M -t 2:0C01 -c 2:"Microsoft reserved partition" \
	-n 3:0:+60G -t 3:0700 -c 3:"Basic data partition" \
	-n 4:-1100M:0 -t 4:2700 -c 4:"" $L >/dev/null
partx -u $L 2>/dev/null; udevadm settle
mkfs.vfat -F 32 -n SYSTEM ${L}p1 >/dev/null
mkdir -p /mnt/kv; mount ${L}p1 /mnt/kv; mkdir -p /mnt/kv/EFI/Microsoft/Boot; head -c 2M /dev/urandom > /mnt/kv/EFI/Microsoft/Boot/bootmgfw.efi; umount /mnt/kv
for n in 2 3 4; do head -c 16M /dev/urandom | dd of=${L}p$n bs=1M conv=notrunc status=none; done
head -c 16M /dev/urandom | dd of=${L}p3 bs=1M seek=$(( 60 * 1024 - 16 )) conv=notrunc status=none
winhash() { { sha256sum < ${L}p1; for n in 2 3 4; do s=$(( $(blockdev --getsize64 ${L}p$n) / 1048576 ));
	dd if=${L}p$n bs=1M count=16 status=none | sha256sum; dd if=${L}p$n bs=1M skip=$((s - 16)) status=none | sha256sum; done;
	sgdisk -p $L | awk '/^ +[1-4] /'; for n in 1 2 3 4; do sgdisk -i $n $L | grep -v 'Partition size'; done; } | sha256sum; }
W0=$(winhash)
sgdisk -p $L | sed -n '/^Number/,$p'

I=$K/install-arcata.sh
FW=/var/tmp/fakefw; rm -rf $FW; mkdir -p $FW/firmware/qcom/sc8280xp/MICROSOFT/SurfacePro9 $FW/extras/venus/x
echo fake > $FW/firmware/qcom/sc8280xp/MICROSOFT/SurfacePro9/qcadsp8280.mbn
echo fake > $FW/extras/venus/x/qcvss8280.mbn; echo "a,b" > $FW/manifest.csv

out=$($I --disk /dev/vda --kit $K 2>&1); echo "$out" | tail -1
echo "$out" | grep -q 'holds the running system' && ok "refuses the disk holding the running root" || bad "did not refuse the root disk"
out=$($I --disk $L --kit $K --dry-run --fw-src $FW 2>&1); r=$?
echo "$out" | sed -n '/PLAN/,/command:/p'
[ $r = 0 ] && [ "$(winhash)" = "$W0" ] && ! sgdisk -p $L | grep -q arcata && ok "--dry-run: plan printed, nothing written" || bad "--dry-run wrote something or failed (rc=$r)"
echo "$out" | grep -q -- "-n 5:" && ok "plan uses the next free partition numbers (5,6,7)" || bad "plan partition numbers"
printf 'no\n' | $I --disk $L --kit $K --gap 1 --fw-src $FW > /dev/null 2>&1
[ "$(winhash)" = "$W0" ] && ! sgdisk -p $L | grep -q arcata && ok "declined confirmation: nothing written" || bad "declined confirmation wrote something"

printf 'PARTITION-%s\nWRITE-KIT\nFIRMWARE\n' $LN | $I --disk $L --kit $K --gap 1 --fw-src $FW > $WORK/out/$TAG-kit-test-install.log 2>&1; r=$?
tail -25 $WORK/out/$TAG-kit-test-install.log
[ $r = 0 ] && ok "install-arcata.sh full run rc=0" || bad "install-arcata.sh rc=$r (log out/$TAG-kit-test-install.log)"
grep -q 'REFUSED\|ABORTED' $WORK/out/$TAG-kit-test-install.log && bad "installer printed REFUSED/ABORTED"
[ "$(winhash)" = "$W0" ] && ok "Windows partitions + their GPT entries byte-identical after the install" || bad "a Windows partition or GPT entry changed"
sgdisk -v $L | grep -q 'No problems found' && ok "sgdisk -v clean" || bad "sgdisk -v"
sgdisk -p $L | sed -n '/^Number/,$p'
e3=$(sgdisk -i 7 $L | awk -F': ' '/^Last sector/{print $2+0}'); s4=$(sgdisk -i 4 $L | awk -F': ' '/^First sector/{print $2+0}')
s5=$(sgdisk -i 5 $L | awk -F': ' '/^First sector/{print $2+0}'); e3w=$(sgdisk -i 3 $L | awk -F': ' '/^Last sector/{print $2+0}')
[ $s5 -gt $e3w ] && [ $e3 -lt $s4 ] && ok "new partitions lie inside the gap (after C:, before recovery)" || bad "new partitions outside the gap"
udevadm settle
for u in $ESP_PARTUUID $FW_PARTUUID $ROOT_PARTUUID; do [ -b /dev/disk/by-partuuid/$u ] || bad "by-partuuid $u missing"; done
rs=$(blockdev --getsize64 ${L}p7); fs=$(dumpe2fs -h ${L}p7 2>/dev/null | awk -F: '/^Block count/{c=$2} /^Block size/{b=$2} END{print c*b}')
[ $(( rs - fs )) -lt 4194304 ] && ok "root filesystem grown to its partition ($((fs / 1073741824)) GiB)" || bad "root not grown ($fs of $rs)"
mount -o ro ${L}p7 /mnt/kv && mount -o ro ${L}p5 /mnt/kv/boot/efi
cmp -s /mnt/kv/boot/initrd.img-7.3.0-arcata /mnt/kv/boot/efi/arcata/initrd.img && ok "firmware step: ESP initrd = rebuilt initrd" || bad "ESP initrd differs"
chroot /mnt/kv lsinitramfs /boot/initrd.img-7.3.0-arcata | grep -q SurfacePro9/qcadsp8280.mbn && ok "firmware step: firmware in the new initrd" || bad "firmware not in the initrd"
umount -R /mnt/kv
mkdir -p /mnt/kf; mount -o ro ${L}p6 /mnt/kf
test -s /mnt/kf/firmware/qcom/sc8280xp/MICROSOFT/SurfacePro9/qcadsp8280.mbn && test -s /mnt/kf/extras/venus/x/qcvss8280.mbn && test -s /mnt/kf/extract-firmware.ps1 && ok "ARCATAFW: firmware + extras + extractor" || bad "ARCATAFW contents"
umount /mnt/kf
echo "--- 60-verify-vm.sh on the installed partitions"
$WORK/scripts/60-verify-vm.sh > $WORK/out/$TAG-kit-test-verify.txt 2>&1; r=$?
grep -c '^PASS' $WORK/out/$TAG-kit-test-verify.txt | sed 's/^/installed: PASS lines: /'; grep '^FAIL' $WORK/out/$TAG-kit-test-verify.txt
[ $r = 0 ] && ok "60-verify-vm.sh on the installed disk: all pass" || bad "60-verify-vm.sh on the installed disk"
[ $fail = 0 ] && echo "KIT VERIFY: ALL PASS" || echo "KIT VERIFY: FAILURES"
exit $fail
