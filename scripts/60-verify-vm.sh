#!/bin/bash
# Runs INSIDE the builder VM after 50-image.sh: mounts the IMAGE's own partitions (not the build
# rootfs) and checks what the brief asks for. Prints PASS/FAIL lines; exit 1 on any FAIL.
set -uo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
. $WORK/out/ids.env
LAYOUT=${LAYOUT:-usb}
KVER=7.3.0-arcata
fail=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fail=1; }
chk() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

R=/mnt/v; mkdir -p $R
# The rw mount from 50-image can still be releasing for a moment ("would change RO state"):
# retry for up to 10 s.
for i in 1 2 3 4 5 6 7 8 9 10; do mount -o ro "/dev/disk/by-partuuid/$ROOT_PARTUUID" $R 2>/dev/null && break; sleep 1; done
mountpoint -q $R || { echo "FAIL mount root"; exit 1; }
mount -o ro "/dev/disk/by-partuuid/$ESP_PARTUUID" $R/boot/efi || bad "mount ESP"
mount -t proc proc $R/proc; mount --bind /dev $R/dev
trap 'umount $R/dev $R/proc $R/boot/efi $R 2>/dev/null' EXIT
inr() { chroot $R /usr/bin/env LC_ALL=C "$@"; }

# --- ESP
for f in EFI/BOOT/BOOTAA64.EFI EFI/BOOT/grub.cfg arcata/vmlinuz arcata/initrd.img arcata/sc8280xp-microsoft-arcata.dtb; do
	chk "ESP has $f" test -s "$R/boot/efi/$f"
done
# every path grub.cfg names must exist on the ESP
for p in $(grep -oE '/arcata/[^ ]+' $R/boot/efi/EFI/BOOT/grub.cfg | sort -u); do
	chk "grub.cfg path $p exists" test -s "$R/boot/efi$p"
done
chk "grub.cfg: devicetree line in every Linux entry" bash -c "[ \$(grep -c '^\s*linux ' $R/boot/efi/EFI/BOOT/grub.cfg) = \$(grep -c '^\s*devicetree ' $R/boot/efi/EFI/BOOT/grub.cfg) ]"
chk "grub.cfg: root=PARTUUID matches image" grep -q "root=PARTUUID=$ROOT_PARTUUID" $R/boot/efi/EFI/BOOT/grub.cfg
chk "grub.cfg: searches this ESP's UUID" grep -q "fs-uuid --set=root $ESP_UUID" $R/boot/efi/EFI/BOOT/grub.cfg
chk "grub.cfg: no fwsetup (EFI var write)" bash -c "! grep -q '^\s*fwsetup' $R/boot/efi/EFI/BOOT/grub.cfg"
chk "BOOTAA64.EFI embeds the ESP UUID search" grep -qa "$ESP_UUID" $R/boot/efi/EFI/BOOT/BOOTAA64.EFI
chk "BOOTAA64.EFI is an arm64 PE" bash -c "file $R/boot/efi/EFI/BOOT/BOOTAA64.EFI | grep -q 'Aarch64\|ARM64'"
chk "ESP kernel == installed kernel" cmp $R/boot/efi/arcata/vmlinuz $R/boot/vmlinuz-$KVER
chk "ESP initrd == installed initrd" cmp $R/boot/efi/arcata/initrd.img $R/boot/initrd.img-$KVER
chk "ESP dtb == packaged dtb" cmp $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb $R/usr/lib/linux-image-$KVER/qcom/sc8280xp-microsoft-arcata.dtb
chk "ESP has no NVRAM-writing tools' output (no EFI/ubuntu)" test ! -e $R/boot/efi/EFI/ubuntu

# --- kernel package, held, Ubuntu kernels pinned out
chk "linux-image-$KVER installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' linux-image-$KVER | grep -qE '(install|hold) ok installed'"
chk "linux-image-$KVER held" bash -c "chroot $R dpkg-query -W -f='\${Status}' linux-image-$KVER | grep -q '^hold '"	# apt-mark needs a writable root
chk "no Ubuntu kernel image installed" bash -c "! chroot $R dpkg-query -W -f='\${Package} \${Status}\n' 'linux-image-*' 2>/dev/null | grep 'installed' | grep -v arcata"
chk "apt pins: linux-generic priority -1" bash -c "grep -q 'linux-generic\*' $R/etc/apt/preferences.d/arcata-pins"
chk "modules dir present" test -d $R/lib/modules/$KVER/kernel
chk "initrd contains msm + q6v5_pas + firmware hook" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'msm.ko' && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'qcom_q6v5_pas.ko' && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'init-premount/arcata-firmware'"
chk "grub-efi-arm64 / shim / efibootmgr NOT installed" bash -c "! chroot $R dpkg-query -W -f='\${Status}\n' grub-efi-arm64 shim-signed efibootmgr 2>/dev/null | grep -q 'install ok installed'"
chk "kernel config: uefisecapp on (read), RTC UEFI write-back off, no SYSTOHC, no efi-pstore" bash -c "grep -qx 'CONFIG_QCOM_QSEECOM_UEFISECAPP=y' $R/boot/config-$KVER && grep -qx 'CONFIG_RTC_DRV_PM8XXX_UEFI_READ_ONLY=y' $R/boot/config-$KVER && grep -qx '# CONFIG_RTC_SYSTOHC is not set' $R/boot/config-$KVER && grep -qx '# CONFIG_EFI_VARS_PSTORE is not set' $R/boot/config-$KVER"
chk "efivarfs read-only: fstab ro + remount service enabled" bash -c "grep -qE '^efivarfs .* ro,' $R/etc/fstab && test -L $R/etc/systemd/system/sysinit.target.wants/arcata-efivarfs-ro.service"

# --- user, packages, firmware layout
IU=$(cat $R/etc/arcata/image-user 2>/dev/null || true)
if [ -n "$IU" ]; then
	chk "image user $IU exists" inr id "$IU"
	chk "$IU in sudo" bash -c "chroot $R id -nG $IU | grep -qw sudo"
	chk "$IU: locked (no password in the image)" bash -c "chroot $R getent shadow $IU | cut -d: -f2 | grep -q '^!'"
else
	chk "no regular user in the image (created at first boot)" bash -c "! chroot $R getent passwd | awk -F: '\$3 >= 1000 && \$3 < 60000' | grep -q ."
fi
chk "first-boot user/password prompt enabled, not yet done" bash -c "test -L $R/etc/systemd/system/multi-user.target.wants/arcata-set-password.service && ! test -e $R/var/lib/arcata/password-set && bash -n $R/usr/local/sbin/arcata-set-password"
chk "first-boot prompts: kernel messages kept off tty1 (dmesg -n 1, restored on exit)" bash -c "grep -q '^dmesg -n 1' $R/usr/local/sbin/arcata-set-password && grep -q '^trap .*PRINTK_OLD' $R/usr/local/sbin/arcata-set-password"
chk "root locked" bash -c "chroot $R getent shadow root | cut -d: -f2 | grep -q '^!'"
for p in ubuntu-desktop-minimal linux-firmware libgl1-mesa-dri mesa-vulkan-drivers alsa-ucm-conf gdm3 cloud-guest-utils; do
	chk "package $p installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
chk "linux-firmware: GPU microcode (a660_sqe/gmu) present" bash -c "ls $R/lib/firmware/qcom/a660_sqe.fw* $R/lib/firmware/qcom/a660_gmu.bin* >/dev/null"
chk "linux-firmware: ath11k WCN6855 present" test -d $R/lib/firmware/ath11k/WCN6855
chk "firmware sync + initramfs fetch scripts installed" bash -c "test -x $R/usr/local/sbin/arcata-firmware-sync && test -x $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && test -x $R/etc/initramfs-tools/hooks/arcata-firmware"
chk "initramfs carries the stick's FW PARTUUID" bash -c "grep -q $FW_PARTUUID $R/etc/arcata/ids"
chk "fstab root by PARTUUID" grep -q "^PARTUUID=$ROOT_PARTUUID" $R/etc/fstab
chk "fstab ESP by UUID" grep -q "^UUID=$ESP_UUID" $R/etc/fstab
chk "fstab names no internal disk" bash -c "! grep -qE '^/dev/(nvme|sd|mmc|ufs)' $R/etc/fstab"
if [ "$LAYOUT" = usb ]; then
	chk "growroot service enabled (stick)" test -L $R/etc/systemd/system/multi-user.target.wants/arcata-growroot.service
else
	chk "growroot service NOT enabled (internal install: the installer sizes the root)" test ! -e $R/etc/systemd/system/multi-user.target.wants/arcata-growroot.service
fi
chk "firmware-sync service enabled" test -L $R/etc/systemd/system/multi-user.target.wants/arcata-firmware-sync.service
chk "fwupd masked" bash -c "[ \$(readlink $R/etc/systemd/system/fwupd.service) = /dev/null ]"

# --- boot path, ssh and initramfs
# Bluetooth address: the DT has only the all-zero placeholder (no device's address); the setter (it writes the address
# into the ESP DTBs and reboots once, before GDM) is installed, and arcata-dt-install patches what it installs
chk "DTB Bluetooth local-bd-address is the all-zero placeholder" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null | grep 'local-bd-address' | grep -qE '= .[ ]?00( 00){5}[ ]?.;'"
chk "Bluetooth address setter installed + enabled, before GDM, fdtput present, hooked into arcata-dt-install" bash -c "test -x $R/usr/local/sbin/arcata-bt-addr && test -L $R/etc/systemd/system/multi-user.target.wants/arcata-bt-addr.service && grep -q '^Before=.*display-manager.service' $R/etc/systemd/system/arcata-bt-addr.service && test -x $R/usr/bin/fdtput && grep -q 'arcata-bt-addr --patch' $R/usr/local/sbin/arcata-dt-install && ! grep -q btmgmt $R/usr/local/sbin/arcata-bt-addr"
chk "first-boot BT reboot waits for firmware sync + growroot; sync retries an unfinished initramfs rebuild" bash -c "grep -q '^After=.*arcata-firmware-sync.service.*arcata-growroot.service' $R/etc/systemd/system/arcata-bt-addr.service && grep -q initramfs-has-fw $R/usr/local/sbin/arcata-firmware-sync"
chk "no Bluetooth address baked into the image" test ! -e $R/etc/arcata/bdaddr
chk "kernel config: nf_tables + nft_compat/nat/masq + xt conntrack/mark/comment" bash -c "for s in NF_TABLES NFT_COMPAT NFT_NAT NFT_MASQ NFT_CT NF_NAT NETFILTER_XT_CONNMARK NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_TARGET_MASQUERADE; do grep -qx \"CONFIG_\$s=m\" $R/boot/config-$KVER || exit 1; done; grep -qx CONFIG_TUN=y $R/boot/config-$KVER"
chk "nf_tables.ko + nft_compat.ko shipped" bash -c "find $R/lib/modules/$KVER -name 'nf_tables.ko*' | grep -q . && find $R/lib/modules/$KVER -name 'nft_compat.ko*' | grep -q ."
for p in iptables nftables; do
	chk "package $p installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
chk "ssh: hostkeys unit not ordered against ssh.socket (ordering cycle)" bash -c "! grep -E '^(Before|After)=.*ssh\.socket' $R/etc/systemd/system/arcata-ssh-hostkeys.service"
chk "ssh: ssh.service pulls in host-key generation" grep -q 'After=arcata-ssh-hostkeys.service' $R/etc/systemd/system/ssh.service.d/arcata-hostkeys.conf
chk "ssh: installed but off by default (no ssh.socket/ssh.service enabled)" bash -c "test -e $R/usr/lib/systemd/system/ssh.service && ! ls $R/etc/systemd/system/*.wants/ssh.socket $R/etc/systemd/system/*.wants/ssh.service 2>/dev/null | grep -q ."
chk "initrd carries a660 GPU microcode" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'qcom/a660_sqe.fw' && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'qcom/a660_gmu.bin'"
chk "initramfs hands ARCATAFW firmware to the real root (firmware_class.path)" grep -q 'firmware_class/parameters/path' $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware
chk "firmware-sync does NOT start DSPs after root is mounted" bash -c "! grep -q 'echo start' $R/usr/local/sbin/arcata-firmware-sync"

# --- firmware and DSP start
chk "initramfs: DSPs started and USB-C switch awaited before root mount" bash -c "grep -qx 'load qcom_q6v5_pas' $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && grep -q rootspeed $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && grep -q arcata.nodsp $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware"
chk "initramfs: logs to kmsg, unloads PAS driver if the ADSP is not up" bash -c "grep -q '/dev/kmsg' $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && grep -q 'rmmod qcom_q6v5_pas' $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && grep -q devices_deferred $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware"
if [ -n "${FIRMWARE_DIR:-}" ]; then
	chk "baked-in firmware in rootfs (ADSP/CDSP/zap)" bash -c "for f in qcadsp8280.mbn qccdsp8280.mbn qcdxkmsuc8280.mbn; do test -s $R/lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9/\$f || exit 1; done"
	chk "baked-in firmware in the initrd" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'SurfacePro9/qcadsp8280.mbn' && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'SurfacePro9/qcdxkmsuc8280.mbn'"
fi
PM=$R/etc/initramfs-tools/scripts/init-premount/arcata-firmware
chk "initramfs: deliberate modprobes override MODPROBE_OPTIONS=-qb (else a silent no-op)" bash -c "grep -q 'MODPROBE_OPTIONS=-v modprobe' $PM && grep -qx 'load msm' $PM && grep -qx 'load qcom_q6v5_pas' $PM"
# Dry run inside the real initrd, under the same MODPROBE_OPTIONS its /init exports: the override must
# produce the insmod of qcom_q6v5_pas (a plain modprobe produces nothing and returns 0).
initrd_override_loads() {
	# the image is mounted read-only here: unpack into a tmpfs over its /tmp (changes nothing on disk)
	local d=/tmp/arcata-verify-initrd m r
	mount -t tmpfs tmpfs "$R/tmp" || return 1
	chroot $R unmkinitramfs /boot/initrd.img-$KVER $d >/dev/null 2>&1
	m=$R$d; [ -d $m/main ] && m=$m/main
	grep -q 'export MODPROBE_OPTIONS="-qb"' $m/init &&
		chroot $m /bin/sh -c "export MODPROBE_OPTIONS=-qb; MODPROBE_OPTIONS=-v /usr/sbin/modprobe -n -S $KVER qcom_q6v5_pas" 2>&1 | grep -q 'insmod .*qcom_q6v5_pas'
	r=$?; umount "$R/tmp"; return $r
}
chk "initrd: under /init's -qb, the override really loads qcom_q6v5_pas (dry run)" initrd_override_loads
chk "userspace pd-mapper.service masked (in-kernel qcom_pd_mapper instead)" bash -c "[ \"\$(readlink $R/etc/systemd/system/pd-mapper.service)\" = /dev/null ]"
chk "kernel config: SND_SEQUENCER (alsa-base install hook), BT_RFCOMM, BT_BNEP" bash -c "grep -qx CONFIG_SND_SEQUENCER=m $R/boot/config-$KVER && grep -qx CONFIG_BT_RFCOMM=m $R/boot/config-$KVER && grep -qx CONFIG_BT_BNEP=m $R/boot/config-$KVER"
chk "snd-seq and rfcomm modules shipped" bash -c "find $R/lib/modules/$KVER -name 'snd-seq.ko*' | grep -q . && find $R/lib/modules/$KVER -name 'rfcomm.ko*' | grep -q ."
chk "sound card loads by default (no blacklist), GRUB has a no-sound-card entry" bash -c "! test -e $R/etc/modprobe.d/arcata-audio.conf && grep -q 'modprobe.blacklist=snd_soc_sc8280xp' $R/boot/efi/EFI/BOOT/grub.cfg"
chk "UCM: Surface Pro 9 profile installed, packaged sc8280xp.conf diverted" bash -c "U=$R/usr/share/alsa/ucm2/Qualcomm/sc8280xp; grep -q 'Surface Pro 9' \$U/sc8280xp.conf && test -s \$U/sc8280xp.conf.ubuntu && test -s \$U/MICROSOFT-Surface-Pro-9.conf && grep -q \"BOOST Switch' 0\" \$U/Surface-Pro-9-HiFi.conf && chroot $R dpkg-divert --list | grep -q sc8280xp.conf"
chk "Surface topology name resolves (X13s stand-in)" test -s $R/lib/firmware/qcom/sc8280xp/SC8280XP-MICROSOFT-SURFACE-PRO-9-5G-tplg.bin.zst
chk "DTB: two WSA883x speakers on soundwire@3250000, no WCD938x" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null > /tmp/v.dts; [ \$(grep -c 'sdw10217020200' /tmp/v.dts) = 2 ] && grep -q 'speaker@0,1' /tmp/v.dts && grep -q 'speaker@0,2' /tmp/v.dts && ! grep -q 'wcd9380' /tmp/v.dts"
chk "kernel config: HID over SPI (SPI_HID_OF) for the digitizer" bash -c "grep -qx CONFIG_SPI_HID_OF=m $R/boot/config-$KVER && grep -qx CONFIG_SPI_QCOM_GENI=m $R/boot/config-$KVER && grep -qx CONFIG_QCOM_GPI_DMA=m $R/boot/config-$KVER"
chk "spi-hid modules shipped" bash -c "find $R/lib/modules/$KVER -name 'spi-hid-of.ko*' | grep -q . && find $R/lib/modules/$KVER -name 'spi-hid.ko*' | grep -q ."
chk "DTB: touch digitizer on spi20 (QSPI, hid-over-spi, DSDT addresses/opcodes)" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null > /tmp/t.dts; awk '/spi@890000 \\{/,/^\\t\\t\\t\\};/' /tmp/t.dts > /tmp/spi20.dts; grep -q 'qcom,geni-spi-qspi' /tmp/spi20.dts && grep -q 'compatible = .*hid-over-spi' /tmp/spi20.dts && grep -q 'status = \"okay\"' /tmp/spi20.dts && grep -q 'read-opcode = \[eb\]' /tmp/spi20.dts && grep -q 'input-report-header-address = <0x1000>' /tmp/spi20.dts"
chk "DTB: VA macro has dmic3/dmic4 pin states" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null | grep -q dmic67-default-state"
chk "DTB: vreg_l12c always on (mic power experiment)" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null | awk '/ldo12 \\{/,/\\};/' | grep -q regulator-always-on"
chk "DTB: vreg_l2c 1.8 V always on, and the VA macro's vdd-micb (mic power)" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null > /tmp/b13.dts; l2=\$(grep -A6 'regulator-name = \"vreg_l2c\"' /tmp/b13.dts); echo \"\$l2\" | grep -q 'regulator-min-microvolt = <0x1b7740>' && echo \"\$l2\" | grep -q regulator-always-on && ph=\$(echo \"\$l2\" | sed -n 's/.*phandle = <\(0x[0-9a-f]*\)>.*/\1/p') && awk '/codec@3370000 \{/,/^\t\t\};/' /tmp/b13.dts | grep -q \"vdd-micb-supply = <\$ph>\""
chk "DT workbench: dtc, flattened DTS rebuilds the shipped DTB, arcata-dt-install, good-DTB service" bash -c "test -x $R/usr/bin/dtc && dtc -q -@ -I dts -O dtb -o /tmp/wb.dtb $R/usr/local/share/arcata/dts/sc8280xp-microsoft-arcata.dts && cmp /tmp/wb.dtb $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb && bash -n $R/usr/local/sbin/arcata-dt-install && test -L $R/etc/systemd/system/multi-user.target.wants/arcata-dt-good.service"
chk "grub.cfg: PREVIOUS device tree entry (2nd), prev DTB on the ESP" bash -c "sed -n '/^menuentry/p' $R/boot/efi/EFI/BOOT/grub.cfg | sed -n 2p | grep -q PREVIOUS && cmp $R/boot/efi/arcata/prev/sc8280xp-microsoft-arcata.dtb $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb"
chk "sensors: HID sensor hub + accel/ALS modules, iio-sensor-proxy" bash -c "for m in hid-sensor-hub hid-sensor-accel-3d hid-sensor-als; do find $R/lib/modules/$KVER -name \"\$m.ko*\" | grep -q . || exit 1; done; test -x $R/usr/libexec/iio-sensor-proxy || test -x $R/usr/sbin/iio-sensor-proxy"
chk "camera sensor drivers ov5693/ov13858 built" bash -c "for m in ov5693 ov13858; do find $R/lib/modules/$KVER -name \"\$m.ko*\" | grep -q . || exit 1; done"
chk "in-place updates: arcata-update, prev-kernel initramfs hook, GRUB 3rd entry" bash -c "bash -n $R/usr/local/sbin/arcata-update && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q init-bottom/arcata-prevkernel && sed -n '/^menuentry/p' $R/boot/efi/EFI/BOOT/grub.cfg | sed -n 3p | grep -q 'PREVIOUS kernel' && cmp $R/boot/efi/arcata/prevk/vmlinuz $R/boot/efi/arcata/vmlinuz"
chk "no personal state tools in the image" bash -c "! test -e $R/usr/local/sbin/arcata-save-state && ! test -e $R/usr/local/sbin/arcata-restore-state"
chk "git installed" test -x $R/usr/bin/git
chk "sleep: no shallow hook, panic reboot" bash -c "! test -e $R/usr/lib/systemd/system-sleep/arcata-s2idle-shallow && grep -qx 'kernel.panic = 10' $R/etc/sysctl.d/60-arcata-panic.conf"
chk "sleep: no pm_notif option (the kernel's default is used)" bash -c "! grep -qE '^[[:space:]]*options[^#]*pm_notif' $R/etc/modprobe.d/arcata-sleep.conf"
# The DT describes one rear camera (OV13858) and one front camera (OV5693).
# Each sensor node (a property block before its port subnode) must carry rotation = <180>.
cam_rot180() {	# $1 = compatible; exactly one node, and its properties include rotation = <0xb4>
	local d=/tmp/b17.dts
	[ "$(grep -c "compatible = \"ovti,$1\"" $d)" = 1 ] || return 1
	awk -v c="\"ovti,$1\"" 'index($0, c) {f=1} f && /rotation = <0xb4>;/ {ok=1; exit} f && /[{}]/ {exit} END {exit !ok}' $d
}
cams_ok() {
	dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null > /tmp/b17.dts &&
	grep -q 'compatible = "qcom,pm8008"' /tmp/b17.dts && cam_rot180 ov13858 && cam_rot180 ov5693 &&
	modinfo -F alias $(find $R/lib/modules/$KVER -name 'ov13858.ko*') | grep -q 'of:.*ovti,ov13858' &&
	modinfo -F alias $(find $R/lib/modules/$KVER -name 'ov5693.ko*') | grep -q 'of:.*ovti,ov5693'
}
chk "cameras: PM8008, one OV13858 (rear) + one OV5693 (front), both rotation 180, OF aliases" cams_ok
chk "kernel config: dynamic debug + PM sleep debug" bash -c "grep -qx CONFIG_DYNAMIC_DEBUG=y $R/boot/config-$KVER && grep -qx CONFIG_PM_SLEEP_DEBUG=y $R/boot/config-$KVER"
chk "iptsd: binaries link, service + udev rule installed" bash -c "test -x $R/usr/local/bin/iptsd && test -x $R/usr/local/bin/iptsd-check-device && ! chroot $R ldd /usr/local/bin/iptsd | grep -q 'not found' && test -s $R/etc/systemd/system/iptsd@.service && test -s $R/etc/udev/rules.d/50-iptsd.rules"
chk "UCM: WSA mix-input volumes capped at 81" bash -c "grep -c \"_MIX Digital Volume' 81\" $R/usr/share/alsa/ucm2/Qualcomm/sc8280xp/Surface-Pro-9-HiFi.conf | grep -qx 2"
chk "DTB: DMIC clock 2.4 MHz" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null | grep -q 'qcom,dmic-sample-rate = <0x249f00>'"
chk "UCM: internal stereo Mic device, MultiMedia4 route in the verb" bash -c "f=$R/usr/share/alsa/ucm2/Qualcomm/sc8280xp/Surface-Pro-9-HiFi.conf; grep -q 'SectionDevice.\"Mic\"' \$f && grep -q \"VA DMIC MUX1' DMIC1\" \$f && sed -n '/^SectionVerb/,/^}/p' \$f | grep -q 'MultiMedia4 Mixer VA_CODEC_DMA_TX_0'"
chk "UCM: speaker PA Volume 15" bash -c "grep -c \"PA Volume' 15\" $R/usr/share/alsa/ucm2/Qualcomm/sc8280xp/Surface-Pro-9-HiFi.conf | grep -qx 2"
chk "DTB: static SoundWire port map for both speakers" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null | grep -c 'qcom,port-mapping' | grep -qx 2"
chk "DTB: G6 digitizer compatible, audio-enable GPIO hog (97/98/106)" bash -c "dtc -I dtb -O dts $R/boot/efi/arcata/sc8280xp-microsoft-arcata.dtb 2>/dev/null > /tmp/b12.dts; grep -q 'microsoft,g6-touch-digitizer' /tmp/b12.dts && grep -A3 'audio-en-hog' /tmp/b12.dts | grep -q 'gpios = <0x61 0x00 0x62 0x00 0x6a 0x00>'"
chk "speaker louder output: swh-plugins + PipeWire filter-chain config" bash -c "test -s $R/usr/lib/ladspa/fast_lookahead_limiter_1913.so && grep -q fastLookaheadLimiter $R/etc/pipewire/pipewire.conf.d/arcata-speaker-louder.conf"
chk "initramfs logs the root stick's USB devnum around the ADSP start" grep -q rootdevnum $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware
chk "real root never autoloads qcom_q6v5_pas" grep -qx 'blacklist qcom_q6v5_pas' $R/etc/modprobe.d/arcata-dsp.conf
chk "initrd carries rmmod" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -qE '(^|/)s?bin/rmmod$'"
chk "initramfs: msm loaded after the firmware fetch (not by udev)" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'msm.ko' && ! grep -qx msm $R/etc/initramfs-tools/modules && grep -qx 'load msm' $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware"
chk "initramfs premount script parses (sh -n)" chroot $R sh -n /etc/initramfs-tools/scripts/init-premount/arcata-firmware
chk "grub.cfg: no-DSP fallback entry" grep -q 'arcata.nodsp modprobe.blacklist=qcom_q6v5_pas' $R/boot/efi/EFI/BOOT/grub.cfg
chk "RTC in local time (/etc/adjtime LOCAL)" bash -c "sed -n 3p $R/etc/adjtime | grep -qx LOCAL"

# --- packages outside the base list
for p in firefox curl; do
	chk "package $p installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
chk "firefox is Mozilla's deb, not the snap stub" bash -c "chroot $R dpkg-query -W -f='\${Version}' firefox | grep -qv snap"

# --- camera packages and files, ESP guard, internal disk (dual boot)
for p in gnome-snapshot libspa-0.2-libcamera gstreamer1.0-libcamera v4l-utils libcamera-tools; do
	chk "package $p installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
chk "camera: system_heap modules-load + dma_heap udev rule" bash -c "grep -qx system_heap $R/etc/modules-load.d/arcata-camera.conf && grep -q 'KERNEL==\"system\", GROUP=\"video\", MODE=\"0660\"' $R/etc/udev/rules.d/70-arcata-dma-heap.rules"
chk "arcata-update / arcata-dt-install refuse an ESP that is not this install's" bash -c "grep -q 'is not this install' $R/usr/local/sbin/arcata-update && grep -q 'is not this install' $R/usr/local/sbin/arcata-dt-install && grep -q arcata-update.log $R/usr/local/sbin/arcata-update"
chk "ids: LAYOUT=$LAYOUT and ESP UUID for the guard" bash -c "grep -qx LAYOUT=$LAYOUT $R/etc/arcata/ids && grep -qx ESP_UUID=$ESP_UUID $R/etc/arcata/ids"
chk "initrd: nvme + PCIe PHY modules (internal root)" bash -c "chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q '/nvme.ko' && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q 'phy-qcom-qmp-pcie.ko'"
chk "initramfs: no USB-C wait when root is not on USB" bash -c "grep -q root_not_usb $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware && chroot $R lsinitramfs /boot/initrd.img-$KVER | grep -q init-premount/arcata-firmware"
chk "no script in the image names /dev/sda or another fixed disk" bash -c "! grep -lE '/dev/(sd[a-z]|nvme[0-9]|vd[a-z])' $R/usr/local/sbin/arcata-* $R/etc/initramfs-tools/scripts/init-premount/arcata-firmware $R/etc/fstab"
chk "GNOME quick-lock extension installed and enabled by default" bash -c "test -f $R/usr/share/gnome-shell/extensions/arcata-quick-lock@arcata/extension.js && chroot $R env GSETTINGS_BACKEND=memory gsettings get org.gnome.shell enabled-extensions | grep -q arcata-quick-lock@arcata"
chk "grub.cfg: default entry cmdline as specified" bash -c "sed -n '/^menuentry \"Ubuntu 26.10 (Arcata)\" {/,/}/p' $R/boot/efi/EFI/BOOT/grub.cfg | grep -q 'linux /arcata/vmlinuz root=PARTUUID=$ROOT_PARTUUID rootwait ro clk_ignore_unused pd_ignore_unused arm64.nopauth efi=noruntime quiet splash'"
if [ "$LAYOUT" = nvme ]; then
	chk "nvme: GRUB also at EFI/arcata/grubaa64.efi (== BOOTAA64.EFI)" cmp $R/boot/efi/EFI/arcata/grubaa64.efi $R/boot/efi/EFI/BOOT/BOOTAA64.EFI
	chk "nvme: Linux ESP is 1 GiB" bash -c "[ \$(blockdev --getsize64 \$(readlink -f /dev/disk/by-partuuid/$ESP_PARTUUID)) = 1073741824 ]"
	chk "nvme: fstab says internal install, names no Windows partition" bash -c "grep -q 'internal NVMe' $R/etc/fstab && ! grep -qiE 'ntfs|bitlocker|/dev/' $R/etc/fstab"
	chk "nvme: ARCATAFW has updates/ and the firmware extractor" bash -c "mkdir -p /mnt/fwv2 && mount -o ro /dev/disk/by-partuuid/$FW_PARTUUID /mnt/fwv2 && test -d /mnt/fwv2/updates && test -s /mnt/fwv2/extract-firmware.ps1; r=\$?; umount /mnt/fwv2; exit \$r"
fi

# --- optional extras: only what EXTRAS baked in (/etc/arcata/extras); each extras/<name>/verify.sh is sourced
EXTRAS_IN=$(tr '\n' ' ' < $R/etc/arcata/extras 2>/dev/null || true)
echo "INFO  extras baked in: ${EXTRAS_IN:-none}"
for x in $EXTRAS_IN; do
	# shellcheck source=/dev/null
	[ -f $WORK/extras/$x/verify.sh ] && . $WORK/extras/$x/verify.sh
done
# and none of them sneaks in when not asked for
case " $EXTRAS_IN " in *" tailscale "*) ;; *) chk "tailscale not installed (not in EXTRAS)" bash -c "! chroot $R dpkg-query -W -f='\${Status}' tailscale 2>/dev/null | grep -q 'install ok installed'";; esac
case " $EXTRAS_IN " in *" claude-code "*) ;; *) chk "Claude Code not installed (not in EXTRAS)" test ! -e $R/usr/local/bin/claude;; esac
case " $EXTRAS_IN " in *" dev-tools "*) ;; *) chk "dev-tools not installed (not in EXTRAS)" test ! -e $R/usr/local/lib/arcata/gnu-shim/install;; esac

echo "ath11k MS_SP9_5G variant in board-2.bin: $( (zstdcat $R/lib/firmware/ath11k/WCN6855/hw2.*/board-2.bin.zst 2>/dev/null || cat $R/lib/firmware/ath11k/WCN6855/hw2.*/board-2.bin 2>/dev/null) | grep -ac MS_SP9_5G)"
echo "Surface Pro 9 UCM / topology: $(ls -d $R/usr/share/alsa/ucm2/conf.d/*urface* $R/lib/firmware/qcom/sc8280xp/*SURFACE* 2>/dev/null | tr '\n' ' ')"
echo "root partition usage: $(df -h $R | tail -1)"
[ $fail = 0 ] && echo "VERIFY: ALL PASS" || echo "VERIFY: FAILURES"
exit $fail
