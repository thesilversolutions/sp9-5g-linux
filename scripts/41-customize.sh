#!/bin/bash
# Runs INSIDE the arm64 builder VM, as root, after 40-rootfs.sh. Installs the Arcata kernel into
# $ROOT, holds it, and adds the board glue (firmware sync, initramfs modules, first-boot grow, first-boot user).
# Partition identities come from $WORK/out/ids.env (written once by 45-ids.sh) so fstab, grub.cfg
# and the initramfs all agree with the image 50-image.sh lays out.
#
# Settings (environment variables; the defaults make a neutral image that anyone can use):
#   IMAGE_USER    empty (default): no user account in the image; the first boot asks on tty1 for a user name and
#                 a password (needs a keyboard: Type Cover or USB). Set (e.g. IMAGE_USER=me): that account is
#                 created here, locked, and the first boot only asks for its password.
#   TIMEZONE      default Etc/UTC. Only the default the first boot offers: the first boot asks for the time zone
#                 and sets the Wi-Fi regulatory domain from its country (zone.tab). Etc/UTC has no country (world
#                 domain: 5 GHz passive/no-IR).
#   LOCALE        default en_US.UTF-8
#   EXTRAS        space-separated names of optional extras to bake in (extras/<name>/image-hook.sh), e.g.
#                 "dev-tools tailscale". Default: none. See extras/README.md.
#   FIRMWARE_DIR  default empty. A copy of ARCATAFW's firmware/ folder (from extract-firmware.ps1) to bake into the
#                 rootfs and initrd. These are Microsoft/Qualcomm files: an image built with them is for YOUR tablet
#                 only and must never be shared. Without it (default) the first boot fetches them from ARCATAFW.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
ROOT=${ROOT:-/srv/rootfs}
IMAGE_USER=${IMAGE_USER:-}
TIMEZONE=${TIMEZONE:-Etc/UTC}
LOCALE=${LOCALE:-en_US.UTF-8}
EXTRAS=${EXTRAS:-}
FIRMWARE_DIR=${FIRMWARE_DIR:-}
. $WORK/out/ids.env   # LAYOUT ESP_UUID FW_UUID FW_PARTUUID ROOT_UUID ROOT_PARTUUID
LAYOUT=${LAYOUT:-usb}  # usb = the stick image; nvme = the dual-boot kit for the internal disk

KVER=7.3.0-arcata
DEB=$(ls $WORK/out/linux-image-${KVER}_*_arm64.deb)

mnt() { mountpoint -q "$ROOT$1" || mount "${@:2}" "$ROOT$1"; }
mnt /proc -t proc proc
mnt /sys -t sysfs sys
mnt /dev --bind /dev
mnt /dev/pts --bind /dev/pts
mnt /run -t tmpfs tmpfs
trap 'for m in /run /dev/pts /dev /sys /proc; do umount -l "$ROOT$m" 2>/dev/null || true; done' EXIT
inr() { chroot "$ROOT" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 "$@"; }

# Services must not start inside the chroot.
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"; chmod +x "$ROOT/usr/sbin/policy-rc.d"

# ---------------------------------------------------------------- identity
echo arcata > "$ROOT/etc/hostname"
printf '127.0.0.1 localhost\n127.0.1.1 arcata\n::1 localhost ip6-localhost ip6-loopback\n' > "$ROOT/etc/hosts"
[ -e "$ROOT/usr/share/zoneinfo/$TIMEZONE" ] || { echo "unknown TIMEZONE $TIMEZONE"; exit 1; }
inr ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
echo "$TIMEZONE" > "$ROOT/etc/timezone"
# Wi-Fi regulatory domain from the timezone's country: unset ("00", world) leaves 5 GHz passive / no-IR, which was
# half of an early Wi-Fi problem. Etc/UTC has no country, so nothing is written for it. Changing the timezone later
# in GNOME does not update this file: edit /etc/modprobe.d/arcata-wifi.conf by hand then.
cc=$(awk -v tz="$TIMEZONE" '$3 == tz { print $1; exit }' "$ROOT/usr/share/zoneinfo/zone.tab" 2>/dev/null || true)
[ -n "$cc" ] && echo "options cfg80211 ieee80211_regdom=$cc" > "$ROOT/etc/modprobe.d/arcata-wifi.conf"
sed -i "s/^# *en_US.UTF-8/en_US.UTF-8/; s/^# *${LOCALE} /${LOCALE} /" "$ROOT/etc/locale.gen"
inr locale-gen
printf 'LANG=%s\n' "$LOCALE" > "$ROOT/etc/default/locale"
cat > "$ROOT/etc/default/keyboard" <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="us"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
EOF

# ---------------------------------------------------------------- fstab (this install's own partitions, by UUID)
mkdir -p "$ROOT/boot/efi"
if [ "$LAYOUT" = nvme ]; then
	fstab_note="# Arcata on the internal NVMe, next to Windows. Every entry is by UUID/PARTUUID of THIS install's own
# partitions (Linux ESP, root). The Windows partitions (its ESP, C:, recovery) are never listed here."
else
	fstab_note="# Arcata USB stick. Every entry is by UUID/PARTUUID of THIS stick; the tablet's internal disk is
# never listed here and must never be added."
fi
cat > "$ROOT/etc/fstab" <<EOF
$fstab_note
PARTUUID=$ROOT_PARTUUID  /          ext4  errors=remount-ro,noatime  0 1
UUID=$ESP_UUID           /boot/efi  vfat  umask=0077,nofail          0 2
EOF

# ---------------------------------------------------------------- initramfs: modules + firmware
cat > "$ROOT/etc/initramfs-tools/modules" <<'EOF'
# Arcata (SC8280XP): display, USB-C plumbing and the keyboard in the initramfs, as on the X13s.
# msm itself is loaded by init-premount/arcata-firmware, after the GPU zap shader has been fetched.
panel-edp
phy-qcom-edp
pwm_bl
leds-qcom-lpg
gpio-sbu-mux
pmic_glink_altmode
ucsi_glink
qcom_battmgr
qrtr
surface_aggregator
surface_aggregator_registry
surface_aggregator_hub
surface_hid_core
surface_hid
surface_kbd
hid_multitouch
# The internal NVMe (root of the dual-boot install). pcie-qcom is built in; its PHY and nvme are modules.
phy-qcom-qmp-pcie
nvme
EOF
sed -i 's/^MODULES=.*/MODULES=most/; s/^COMPRESS=.*/COMPRESS=zstd/' "$ROOT/etc/initramfs-tools/initramfs.conf"

install -d "$ROOT/etc/arcata"
cat > "$ROOT/etc/arcata/ids" <<EOF
LAYOUT=$LAYOUT
ESP_PARTUUID=$ESP_PARTUUID
FW_PARTUUID=$FW_PARTUUID
ROOT_PARTUUID=$ROOT_PARTUUID
ESP_UUID=$ESP_UUID
EOF

cat > "$ROOT/etc/initramfs-tools/hooks/arcata-firmware" <<'EOF'
#!/bin/sh
# Put the Windows-extracted DSP/GPU blobs (if already synced into the rootfs) into the initramfs,
# keep the ADSP loader from autoloading before init-premount has had a chance to fetch them, and
# carry the stick's partition ids.
PREREQ=""
prereqs() { echo "$PREREQ"; }
case "$1" in prereqs) prereqs; exit 0;; esac
. /usr/share/initramfs-tools/hook-functions
src=/lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9
if [ -d "$src" ]; then
	mkdir -p "$DESTDIR$src"
	cp -a "$src"/. "$DESTDIR$src"/
fi
# Adreno 660 microcode (from linux-firmware): msm loads in the initramfs, and without these it
# logs "a660_sqe.fw failed with error -2" there and only gets them after switch_root.
mkdir -p "$DESTDIR/lib/firmware/qcom"
for f in /lib/firmware/qcom/a660_sqe.fw* /lib/firmware/qcom/a660_gmu.bin*; do
	[ -e "$f" ] && cp -aL "$f" "$DESTDIR/lib/firmware/qcom/"
done
mkdir -p "$DESTDIR/etc/modprobe.d" "$DESTDIR/etc/arcata"
# msm too: on a first boot the zap shader (qcdxkmsuc8280.mbn) only exists on ARCATAFW, and msm
# loaded by udev asks for it before init-premount has fetched it (the GPU init then fails).
printf 'blacklist qcom_q6v5_pas\nblacklist msm\n' > "$DESTDIR/etc/modprobe.d/arcata-initramfs.conf"
cp /etc/arcata/ids "$DESTDIR/etc/arcata/ids"
# qcom_q6v5_pas is NOT in /etc/initramfs-tools/modules: init loads that list before init-premount,
# which would start the ADSP before its firmware has been fetched. It is only added here.
manual_add_modules vfat nls_cp437 nls_iso8859_1 qcom_q6v5_pas msm
EOF
chmod +x "$ROOT/etc/initramfs-tools/hooks/arcata-firmware"

cat > "$ROOT/etc/initramfs-tools/scripts/init-premount/arcata-firmware" <<'EOF'
#!/bin/sh
# First boot: the DSP/GPU blobs are only on the stick's ARCATAFW partition (copied there from
# Windows by extract-firmware.ps1). Fetch them read-only into the initramfs, THEN load the ADSP
# loader (blacklisted for udev autoload by the hook), so USB-C/pmic_glink/battery come up.
PREREQ=""
prereqs() { echo "$PREREQ"; }
case "$1" in prereqs) prereqs; exit 0;; esac
. /scripts/functions
. /etc/arcata/ids
fw=/lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9
if [ ! -e "$fw/qcadsp8280.mbn" ]; then
	dev=/dev/disk/by-partuuid/$FW_PARTUUID
	i=0
	while [ ! -e "$dev" ] && [ $i -lt 15 ]; do sleep 1; i=$((i+1)); done
	if [ -e "$dev" ]; then
		mkdir -p /run/arcata-fw
		if mount -t vfat -o ro "$dev" /run/arcata-fw; then
			if [ -d /run/arcata-fw/firmware ]; then
				mkdir -p /lib/firmware/updates
				cp -r /run/arcata-fw/firmware/. /lib/firmware/updates/
				# Race: the remoteprocs can defer their probe past switch_root, and then
				# look for the blobs in the REAL root, which on a first boot doesn't have them yet
				# (-2). /run is moved into the real root, so point the firmware loader's first search
				# path there. arcata-firmware-sync clears it again once the rootfs has its own copy.
				mkdir -p /run/arcata-firmware
				cp -r /run/arcata-fw/firmware/. /run/arcata-firmware/
				[ -w /sys/module/firmware_class/parameters/path ] && \
					printf /run/arcata-firmware > /sys/module/firmware_class/parameters/path
				log_success_msg "arcata: firmware copied from ARCATAFW"
			else
				log_warning_msg "arcata: ARCATAFW has no firmware/ folder (run extract-firmware.ps1)"
			fi
			umount /run/arcata-fw
		fi
	else
		log_warning_msg "arcata: ARCATAFW partition not found"
	fi
fi
# Everything below logs to the kernel log (dmesg/journal, prefix "arcata:") and /run/arcata-premount.log,
# which moves into the real root. If the DSPs ever probe only after switch_root, with nothing on
# screen to say why, these lines show what happened.
klog() {
	echo "arcata: $*" > /dev/kmsg 2>/dev/null
	echo "$(cut -d' ' -f1 /proc/uptime) $*" >> /run/arcata-premount.log
}
nap() { sleep 0.5 2>/dev/null || sleep 1; }
rootspeed() {	# link speed (Mb/s) of the USB device holding the root partition
	d=$(readlink -f "/dev/disk/by-partuuid/$ROOT_PARTUUID" 2>/dev/null); [ -b "$d" ] || return 1
	p=$(readlink -f "/sys/class/block/${d##*/}")
	while [ -n "$p" ] && [ "$p" != /sys ]; do
		[ -f "$p/idVendor" ] && [ -f "$p/speed" ] && { cat "$p/speed"; return 0; }
		p=${p%/*}
	done
	return 1
}
rootdevnum() {	# USB device number of the stick holding root (changes when it re-enumerates)
	d=$(readlink -f "/dev/disk/by-partuuid/$ROOT_PARTUUID" 2>/dev/null); [ -b "$d" ] || return 1
	p=$(readlink -f "/sys/class/block/${d##*/}")
	while [ -n "$p" ] && [ "$p" != /sys ]; do
		[ -f "$p/idVendor" ] && [ -f "$p/devnum" ] && { cat "$p/devnum"; return 0; }
		p=${p%/*}
	done
	return 1
}
rprocs() { for rp in /sys/class/remoteproc/remoteproc*; do [ -e "$rp/name" ] && printf '%s=%s ' "$(cat "$rp/name")" "$(cat "$rp/state")"; done; }
adsp_up() { case " $(rprocs)" in *" adsp=running"*) return 0;; esac; return 1; }
dump_state() {
	klog "$1: remoteprocs: $(rprocs)"
	klog "$1: modules: $(grep -oE '^(qcom_q6v5_pas|qcom_q6v5|qcom_sysmon|qcom_common|qcom_glink_smem|qcom_pil_info|mdt_loader|qmi_helpers|msm|pmic_glink|pmic_glink_altmode|ucsi_glink|qcom_battmgr) ' /proc/modules | tr -d '\n')"
	mountpoint -q /sys/kernel/debug || mount -t debugfs none /sys/kernel/debug 2>/dev/null
	if [ -r /sys/kernel/debug/devices_deferred ]; then
		while IFS= read -r l; do klog "$1: deferred: $l"; done < /sys/kernel/debug/devices_deferred
	fi
	klog "$1: typec: $(ls /sys/class/typec 2>/dev/null | tr '\n' ' ') root at $(rootspeed || echo none) Mb/s"
}
# The real root must never start the DSPs (with root mounted, the ADSP's USB-C takeover resets the
# stick): if they are not running when the initramfs is done, unload the driver so a late probe
# cannot happen, and leave the system without DSPs (no audio/charging, stick at USB 2).
give_up() {
	dump_state "$1"
	if [ ! -d /sys/module/qcom_q6v5_pas ]; then klog "$1: qcom_q6v5_pas was never loaded; DSPs stay off this boot"
	elif rmmod qcom_q6v5_pas 2>/dev/null; then klog "$1: unloaded qcom_q6v5_pas; DSPs stay off this boot"
	else klog "$1: could not unload qcom_q6v5_pas"; fi
	exit 0
}
# initramfs-tools' /init exports MODPROBE_OPTIONS="-qb": -b makes even an explicit modprobe honour the
# blacklist this hook writes (to stop udev autoloading these two early), and -q hides it. Plain
# loads are silent no-ops (rc=0, nothing loaded). Override it for the two deliberate loads; -v puts
# the insmods in the log. (An EMPTY MODPROBE_OPTIONS makes kmod abort, rc=134: keep -v.)
load() {
	out=$(MODPROBE_OPTIONS=-v modprobe "$1" 2>&1); rc=$?
	klog "modprobe $1 rc=$rc loaded=$([ -d "/sys/module/$1" ] && echo yes || echo NO) $(echo "$out" | sed 's|.*/||' | tr '\n' ' ')"
}

load msm

# Starting the ADSP hands the USB-C ports to pmic_glink, which retrains (USB 2 -> 3) or resets the
# port: the stick holding root disconnects or resets (measured: disconnect ~0.3 s after the ADSP is up and back
# ~0.8 s later; or, when already SuperSpeed, a reset ~0.9 s after ADSP up). Let that happen here, and
# wait until root is back, before anything has the stick mounted.
# 'arcata.nodsp' on the kernel command line skips the DSPs (stick stays at USB 2; no audio/charging).
if grep -qw arcata.nodsp /proc/cmdline; then
	klog "arcata.nodsp set, not starting ADSP/CDSP"
	exit 0
fi
before=$(rootspeed) || before=none
devnum0=$(rootdevnum) || devnum0=none
klog "root stick at $before Mb/s; fw: $(ls /lib/firmware/updates/qcom/sc8280xp/MICROSOFT/SurfacePro9 2>/dev/null | tr '\n' ' ')"
load qcom_q6v5_pas
i=0; while ! adsp_up && [ $i -lt 40 ]; do nap; i=$((i+1)); [ $i = 6 ] && dump_state "after 3 s"; done
adsp_up || give_up "ADSP not running after 20 s"
klog "ADSP up after ~$((i / 2)) s: $(rprocs)"
# pmic_glink registers the USB-C ports once the ADSP's services are up; the port reset follows.
i=0; while [ ! -e /sys/class/typec/port0 ] && [ $i -lt 20 ]; do nap; i=$((i+1)); done
klog "typec: $(ls /sys/class/typec 2>/dev/null | tr '\n' ' ')"
# A root that is present and NOT on USB (the internal NVMe) is not affected by the USB-C switch:
# no wait for it.
root_not_usb() { d=$(readlink -f "/dev/disk/by-partuuid/$ROOT_PARTUUID" 2>/dev/null); [ -b "$d" ] && ! rootspeed >/dev/null; }
root_not_usb || sleep 2
i=0; s=none
while [ $i -lt 40 ]; do
	if root_not_usb; then s=not-usb; break; fi
	s=$(rootspeed) || s=none
	case "$s" in none|1.5|12|480) ;; *) break;; esac
	nap; i=$((i+1))
done
klog "root at $s Mb/s (was $before), usb devnum $devnum0 -> $(rootdevnum || echo none); continuing to mount root"
exit 0
EOF
chmod +x "$ROOT/etc/initramfs-tools/scripts/init-premount/arcata-firmware"

# The real root must not start the DSPs (only the initramfs does, before root is mounted): with root
# mounted, the ADSP's USB-C takeover resets the stick. An explicit modprobe still works.
echo "blacklist qcom_q6v5_pas" > "$ROOT/etc/modprobe.d/arcata-dsp.conf"
# One battery: surface_battery (SAM BAT1) duplicates qcom_battmgr's and upower summed both (GNOME showed 166 %). battmgr is the accurate gauge. surface_battery.ko is in the initrd, so this file must
# exist before the kernel install below builds it.
echo "blacklist surface_battery" > "$ROOT/etc/modprobe.d/arcata-battery.conf"
# The in-kernel PD mapper (qcom_pd_mapper, auto-loaded by qcom_common, in the initrd) serves the
# protection-domain QMI service; the userspace pd-mapper.service would compete with it (it
# fails with "no pd maps available" and hits its start limit).
inr systemctl mask pd-mapper.service >/dev/null 2>&1 || true

# Audio: the sound card loads normally. Both WSA883x speakers work; the GRUB entry
# "no sound card" blacklists the card driver if audio ever misbehaves. UCM profile for the speakers
# (config/ucm2): BOOST off (silent on this board), X13s levels. sc8280xp.conf belongs to alsa-ucm-conf,
# so divert the packaged one: package updates then can't silently drop the Surface entry.
rm -f "$ROOT/etc/modprobe.d/arcata-audio.conf" "$ROOT/etc/systemd/system/arcata-audio-test.service" \
	"$ROOT/etc/systemd/system/multi-user.target.wants/arcata-audio-test.service"
U=/usr/share/alsa/ucm2/Qualcomm/sc8280xp
inr dpkg-divert --local --rename --divert $U/sc8280xp.conf.ubuntu --add $U/sc8280xp.conf >/dev/null
install -m 0644 $WORK/config/ucm2/Qualcomm/sc8280xp/sc8280xp.conf \
	$WORK/config/ucm2/Qualcomm/sc8280xp/MICROSOFT-Surface-Pro-9.conf \
	$WORK/config/ucm2/Qualcomm/sc8280xp/Surface-Pro-9-HiFi.conf "$ROOT$U/"
# "Speaker (louder, +6 dB limiter)": optional extra output. "Speaker (tuned)": the default.
install -d "$ROOT/etc/pipewire/pipewire.conf.d"
install -m 0644 $WORK/config/pipewire/arcata-speaker-louder.conf $WORK/config/pipewire/arcata-speaker-tuned.conf \
	"$ROOT/etc/pipewire/pipewire.conf.d/"	# tuned is the default output (priority 110)

# ---------------------------------------------------------------- device-tree workbench
# Device-tree changes can be made on the tablet: edit the flattened source, arcata-dt-install compiles it
# with dtc and puts it on the ESP, then reboot. GRUB's second entry boots the previous (last booted-OK)
# DTB, so a bad change costs a reboot, not a re-flash. Everything stays on the Arcata ESP.
install -d "$ROOT/usr/local/share/arcata/dts"
dts=$WORK/linux/arch/arm64/boot/dts/qcom/.sc8280xp-microsoft-arcata.dtb.dts.tmp
install -m 0644 "$dts" "$ROOT/usr/local/share/arcata/dts/sc8280xp-microsoft-arcata.dts"
install -m 0444 "$dts" "$ROOT/usr/local/share/arcata/dts/sc8280xp-microsoft-arcata.dts.orig"
cat > "$ROOT/usr/local/share/arcata/dts/README" <<'EOF'
sc8280xp-microsoft-arcata.dts       the board's device tree, flattened (all #includes and macros expanded;
                                    labels kept). Edit this one.
sc8280xp-microsoft-arcata.dts.orig  as shipped in the image (read-only), for: diff -u *.orig *.dts
Install:  sudo arcata-dt-install            (compiles with dtc -@, checks it, copies it to the ESP)
Then reboot. If it doesn't boot: GRUB's 2nd entry "PREVIOUS device tree".
Keep every change as a kernel patch as well (diff -u *.orig *.dts), or the next kernel update replaces it.
EOF
cat > "$ROOT/usr/local/sbin/arcata-dt-install" <<'EOF'
#!/bin/bash
# arcata-dt-install [--force] [file.dts|file.dtb]: install a device tree on the Arcata ESP for the next boot.
# The DTB that last booted OK (recorded by arcata-dt-good.service) is kept as /arcata/prev/, which
# GRUB's "PREVIOUS device tree" entry uses; every replaced DTB is also kept in /arcata/history/.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
force=0; [ "${1:-}" = --force ] && { force=1; shift; }
src=${1:-/usr/local/share/arcata/dts/sc8280xp-microsoft-arcata.dts}
E=/boot/efi/arcata; DTB=sc8280xp-microsoft-arcata.dtb
# dt_shape FILE.dtb: node paths, property names and string values, no numbers (phandle numbering differs per build)
dt_shape() {
	dtc -q -I dtb -O dts "$1" 2>/dev/null | awk '
	/^[ \t]*\/dts-v1\/;/ || /^[ \t]*$/ { next }
	/{[ \t]*$/ { n = $0; sub(/^[ \t]*/, "", n); sub(/[ \t]*{[ \t]*$/, "", n); sub(/^[^:]*: /, "", n)
		path = (d == 0 ? "" : path "/" n); st[++d] = path; next }
	/^[ \t]*};[ \t]*$/ { d--; path = st[d]; next }
	path ~ /\/__(symbols|fixups|local_fixups)__/ { next }
	{ l = $0; sub(/^[ \t]*/, "", l); sub(/;[ \t]*$/, "", l)
	  p = l; sub(/ = .*/, "", p)
	  if (p == "phandle" || p == "linux,phandle") next
	  v = ""; if (l ~ / = "/) { v = l; sub(/^[^=]*= /, "", v) }
	  print path "/" p (v == "" ? "" : " = " v) }'
}
mountpoint -q /boot/efi || { echo "/boot/efi (the Arcata ESP) is not mounted"; exit 1; }
# On the internal disk a second ESP (Windows') exists. Only ever write to THIS install's ESP.
. /etc/arcata/ids
[ -n "${ESP_UUID:-}" ] || { echo "ESP_UUID missing in /etc/arcata/ids: cannot tell this install's ESP; refused"; exit 1; }
[ "$(findmnt -no UUID /boot/efi | tr a-f A-F)" = "$ESP_UUID" ] || { echo "/boot/efi is not this install's ESP ($ESP_UUID); refused"; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
case "$src" in
*.dtb) cp "$src" "$tmp/new.dtb" ;;
*) dtc -q -@ -I dts -O dtb -o "$tmp/new.dtb" "$src" ;;
esac
dtc -I dtb -O dts -o "$tmp/new.dts" "$tmp/new.dtb" 2>/dev/null
grep -q '"microsoft,arcata"' "$tmp/new.dts" || { echo "not an arcata device tree; refused"; exit 1; }
[ "$(stat -c %s "$tmp/new.dtb")" -gt 100000 ] || { echo "suspiciously small DTB; refused"; exit 1; }
# A DT source must describe the same hardware as the running kernel's own DTB: the workbench .dts can be older
# than the kernel (a stale one once made every suspend reset the tablet). Node and property names and string values
# are compared, not numbers (phandles differ between builds). A ready .dtb file is not checked; --force skips it.
ref=/usr/lib/linux-image-$(uname -r)/qcom/$DTB
if [ $force = 0 ] && [ "${src##*.}" != dtb ] && [ -f "$ref" ]; then
	dt_shape "$ref" > "$tmp/ref.shape"; dt_shape "$tmp/new.dtb" > "$tmp/new.shape"
	if ! cmp -s "$tmp/ref.shape" "$tmp/new.shape"; then
		diff "$tmp/ref.shape" "$tmp/new.shape" | grep '^[<>]' > "$tmp/shape.diff" || true
		echo "refused: $src does not match this kernel's own device tree ($ref)."
		echo "$(wc -l < "$tmp/shape.diff") lines differ (< only in the kernel's DT, > only in $src), first 20:"
		head -n 20 "$tmp/shape.diff"
		echo "If the source is older than the kernel, start from the kernel's DT instead:"
		echo "  dtc -I dtb -O dts -o my.dts $ref   (labels are lost), edit my.dts, sudo arcata-dt-install my.dts"
		echo "If all the differences are your own edits: sudo arcata-dt-install --force $src"
		exit 1
	fi
fi
# the Bluetooth address (the shipped DT has an all-zero placeholder): see arcata-bt-addr
[ -x /usr/local/sbin/arcata-bt-addr ] && /usr/local/sbin/arcata-bt-addr --patch "$tmp/new.dtb" || true
if cmp -s "$tmp/new.dtb" "$E/$DTB"; then echo "identical to the installed DTB; nothing to do"; exit 0; fi
mkdir -p "$E/prev" "$E/history"
good=$(sed -n 1p /var/lib/arcata/good-dtb.sha256 2>/dev/null || true)
cur=$(sha256sum < "$E/$DTB" | cut -d' ' -f1)
if [ -n "$good" ] && [ "$cur" = "$good" ]; then
	cp "$E/$DTB" "$E/prev/$DTB.new" && mv "$E/prev/$DTB.new" "$E/prev/$DTB"
	echo "previous (fallback) DTB = the one that booted OK"
else
	echo "note: the installed DTB has not booted OK yet; the fallback stays at the last one that did"
fi
cp "$E/$DTB" "$E/history/$DTB.$(date +%Y%m%d-%H%M%S)"
cp "$tmp/new.dtb" "$E/$DTB.new" && mv "$E/$DTB.new" "$E/$DTB"
sync
echo "installed $src -> $E/$DTB ($(sha256sum < "$E/$DTB" | cut -c1-12)). Reboot to use it."
EOF
chmod +x "$ROOT/usr/local/sbin/arcata-dt-install"
cat > "$ROOT/etc/systemd/system/arcata-dt-good.service" <<'EOF'
[Unit]
Description=Arcata: record the device tree this boot used as booted-OK (DT workbench fallback)
After=multi-user.target boot-efi.mount
RequiresMountsFor=/boot/efi
ConditionKernelCommandLine=!arcata.prev
ConditionKernelCommandLine=!arcata.prevkernel

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'mkdir -p /var/lib/arcata && { sha256sum < /boot/efi/arcata/sc8280xp-microsoft-arcata.dtb | cut -d" " -f1; sha256sum < /boot/efi/arcata/vmlinuz | cut -d" " -f1; } > /var/lib/arcata/good-dtb.sha256'

[Install]
WantedBy=multi-user.target
EOF
inr systemctl enable arcata-dt-good.service

# ---------------------------------------------------------------- in-place updates
# Kernel, DTS, UCM and tool updates are installed on the running stick (arcata-update) instead of re-flashing,
# so the user's setup survives. GRUB's 3rd entry boots the previous kernel (+ its initrd, DTB and modules).
cat > "$ROOT/etc/initramfs-tools/scripts/init-bottom/arcata-prevkernel" <<'EOF'
#!/bin/sh
# GRUB "PREVIOUS kernel" entry (arcata.prevkernel): the kernel version string never changes between builds,
# so the previous kernel's modules are kept in /lib/modules/<kver>.prev and bound over the current ones.
PREREQ=""
prereqs() { echo "$PREREQ"; }
case "$1" in prereqs) prereqs; exit 0 ;; esac
grep -qw arcata.prevkernel /proc/cmdline || exit 0
k=$(uname -r)
if [ -d "${rootmnt}/lib/modules/$k.prev" ]; then
	mount --bind "${rootmnt}/lib/modules/$k.prev" "${rootmnt}/lib/modules/$k" &&
		echo "arcata: previous kernel: modules from /lib/modules/$k.prev" > /dev/kmsg
fi
exit 0
EOF
chmod +x "$ROOT/etc/initramfs-tools/scripts/init-bottom/arcata-prevkernel"

cat > "$ROOT/usr/local/sbin/arcata-update" <<'EOF'
#!/bin/bash
# arcata-update [DIR]: install an update prepared in Windows, without re-flashing the stick.
# DIR (default: ARCATAFW's updates/ folder) may hold, each optional:
#   linux-image-7.3.0-arcata_*.deb   kernel + modules + DTB  (previous kernel kept: GRUB "PREVIOUS kernel")
#   sc8280xp-microsoft-arcata.dts    flattened DTS for the DT workbench (source + .orig)
#   ucm/*.conf                       /usr/share/alsa/ucm2/Qualcomm/sc8280xp/
#   sbin/*                           /usr/local/sbin/
#   README.txt                       shown, not installed
# Reboot afterwards. Only this install's own partitions are touched (ESP checked by UUID).
# The kernel package is held (apt-mark hold); this script unholds, installs and holds it again.
# Log: /var/log/arcata-update.log
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
K=7.3.0-arcata; E=/boot/efi/arcata; DTB=sc8280xp-microsoft-arcata.dtb
mountpoint -q /boot/efi || { echo "/boot/efi (the Arcata ESP) is not mounted"; exit 1; }
# On the internal disk a second ESP (Windows') exists. Only ever write to THIS install's ESP.
. /etc/arcata/ids
[ -n "${ESP_UUID:-}" ] || { echo "ESP_UUID missing in /etc/arcata/ids: cannot tell this install's ESP; refused"; exit 1; }
[ "$(findmnt -no UUID /boot/efi | tr a-f A-F)" = "$ESP_UUID" ] || { echo "/boot/efi is not this install's ESP ($ESP_UUID); refused"; exit 1; }
# keep a log of every update
exec > >(tee -a /var/log/arcata-update.log) 2>&1
echo "== arcata-update $(date -Is)"
dir=${1:-}
if [ -z "$dir" ]; then
	m=$(findmnt -rno TARGET "/dev/disk/by-partuuid/$FW_PARTUUID" 2>/dev/null | head -1 || true)
	if [ -z "$m" ]; then m=/run/arcata-fw-update; mkdir -p $m; mount -t vfat -o ro "/dev/disk/by-partuuid/$FW_PARTUUID" $m; trap "umount $m" EXIT; fi
	dir=$m/updates
fi
[ -d "$dir" ] || { echo "no update folder at $dir"; exit 1; }
echo "== update from $dir"; [ -f "$dir/README.txt" ] && cat "$dir/README.txt"
ts=$(date +%Y%m%d-%H%M%S); did=0

deb=$(ls "$dir"/linux-image-${K}_*_arm64.deb 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$deb" ]; then
	echo "== kernel: $(basename "$deb")"
	good=$(sed -n 2p /var/lib/arcata/good-dtb.sha256 2>/dev/null || true)
	cur=$(sha256sum < "$E/vmlinuz" | cut -d' ' -f1)
	if [ -n "$good" ] && [ "$cur" = "$good" ]; then
		mkdir -p "$E/prevk"
		for f in vmlinuz initrd.img $DTB; do cp "$E/$f" "$E/prevk/$f.new" && mv "$E/prevk/$f.new" "$E/prevk/$f"; done
		rsync -a --delete "/lib/modules/$K/" "/lib/modules/$K.prev/"
		echo "   previous kernel (GRUB 3rd entry) = the one that booted OK"
	else
		echo "   note: the installed kernel has not booted OK yet; the fallback stays at the last one that did"
	fi
	apt-mark unhold "linux-image-$K" >/dev/null
	dpkg -i "$deb"
	apt-mark hold "linux-image-$K" >/dev/null
	[ -s "/boot/initrd.img-$K" ] || update-initramfs -c -k "$K"
	cmp -s "/boot/initrd.img-$K" "$E/initrd.img" || { cp "/boot/initrd.img-$K" "$E/initrd.img.new" && mv "$E/initrd.img.new" "$E/initrd.img"; }
	cp "/boot/vmlinuz-$K" "$E/vmlinuz.new" && mv "$E/vmlinuz.new" "$E/vmlinuz"
	arcata-dt-install "/usr/lib/linux-image-$K/qcom/$DTB"
	did=1
fi
if [ -f "$dir/sc8280xp-microsoft-arcata.dts" ]; then
	echo "== DT workbench source"
	S=/usr/local/share/arcata/dts
	[ -f "$S/sc8280xp-microsoft-arcata.dts" ] && cp "$S/sc8280xp-microsoft-arcata.dts" "$S/sc8280xp-microsoft-arcata.dts.$ts"
	install -m 0644 "$dir/sc8280xp-microsoft-arcata.dts" "$S/sc8280xp-microsoft-arcata.dts"
	install -m 0444 "$dir/sc8280xp-microsoft-arcata.dts" "$S/sc8280xp-microsoft-arcata.dts.orig"
	[ -n "$deb" ] || arcata-dt-install
	did=1
fi
if ls "$dir"/ucm/*.conf >/dev/null 2>&1; then
	echo "== UCM"
	U=/usr/share/alsa/ucm2/Qualcomm/sc8280xp
	for f in "$dir"/ucm/*.conf; do
		[ -f "$U/$(basename "$f")" ] && cp "$U/$(basename "$f")" "$U/$(basename "$f").$ts"
		install -m 0644 "$f" "$U/"; echo "   $(basename "$f")"
	done
	did=1
fi
if ls "$dir"/sbin/* >/dev/null 2>&1; then
	echo "== tools"
	for f in "$dir"/sbin/*; do install -m 0755 "$f" /usr/local/sbin/; echo "   $(basename "$f")"; done
	did=1
fi
sync
[ $did = 1 ] && echo "done. Reboot to use it (GRUB 3rd entry = PREVIOUS kernel, 2nd = PREVIOUS device tree)." || echo "nothing to install"
EOF
chmod +x "$ROOT/usr/local/sbin/arcata-update"

# ---------------------------------------------------------------- sleep and panic
# The shallow s2idle hook (config/sleep/arcata-s2idle-shallow: cpuidle state1 off during suspend) is NOT installed:
# deep s2idle (~610 mW vs ~910 mW shallow) works with the kernel in patches/. It stays in config/sleep as a
# workaround if suspend resets the tablet. After a panic, reboot instead of hanging.
echo "kernel.panic = 10" > "$ROOT/etc/sysctl.d/60-arcata-panic.conf"

# Deep s2idle with CX collapse (needs the kernel in patches/: surface_aggregator pm_notif default 29, perf-state drop,
# dispcc state restore): config/sleep. modprobe: the 5G modem driver
# blacklisted (no SIM; remove the line for 5G); udev: dwc3 + PCIe root port wakeups off;
# timer 2 min after boot: force gcc/gpucc sync_state; systemd-sleep hook: quick re-suspend guard + per-sleep log
# (/var/log/arcata-sleep/sleep.log). On a running tablet: sudo config/sleep/install-arcata-sleep.sh [remove].
S=$WORK/config/sleep
install -m 0644 $S/arcata-sleep.conf "$ROOT/etc/modprobe.d/arcata-sleep.conf"
install -m 0644 $S/71-arcata-sleep.rules "$ROOT/etc/udev/rules.d/71-arcata-sleep.rules"
install -m 0755 $S/arcata-sleep-setup "$ROOT/usr/local/sbin/arcata-sleep-setup"
install -d "$ROOT/usr/lib/systemd/system-sleep"
install -m 0755 $S/arcata-sleep-hook "$ROOT/usr/lib/systemd/system-sleep/arcata-sleep-hook"
install -m 0644 $S/arcata-sleep.service $S/arcata-sleep.timer "$ROOT/etc/systemd/system/"
install -D -m 0644 $S/arcata-logind.conf "$ROOT/etc/systemd/logind.conf.d/zz-arcata.conf"	# InhibitDelayMaxSec=10
# Open audio PCMs are closed before sleep (PipeWire card profile off/back) so the ADSP can sleep.
install -m 0755 $S/arcata-audio-sleep "$ROOT/usr/local/sbin/arcata-audio-sleep"
install -m 0644 $S/arcata-audio-sleep.service "$ROOT/etc/systemd/system/"
inr systemctl enable arcata-sleep.timer arcata-audio-sleep.service

# GNOME locks without the slide-down animation at suspend (config/gnome/arcata-quick-lock@arcata): with the lid
# closed the animation may never finish, so logind waited for its inhibitor timeout before every such sleep.
# Installed system-wide and added to org.gnome.shell enabled-extensions for every user, keeping the distribution's
# defaults (read from the schemas here) in the list. A user can switch it off in the Extensions app.
QL=arcata-quick-lock@arcata
install -d "$ROOT/usr/share/gnome-shell/extensions/$QL"
install -m 0644 "$WORK/config/gnome/$QL/metadata.json" "$WORK/config/gnome/$QL/extension.js" \
	"$ROOT/usr/share/gnome-shell/extensions/$QL/"
cur=$(inr env GSETTINGS_BACKEND=memory gsettings get org.gnome.shell enabled-extensions 2>/dev/null || echo "@as []")
new=$(python3 -c 'import ast,sys; c=ast.literal_eval(sys.argv[1].removeprefix("@as ").strip()); u=sys.argv[2]; print(str(c+([u] if u not in c else [])))' "$cur" "$QL")
printf '[org.gnome.shell]\nenabled-extensions=%s\n' "$new" > "$ROOT/usr/share/glib-2.0/schemas/90_arcata-quick-lock.gschema.override"
inr glib-compile-schemas /usr/share/glib-2.0/schemas

# Bluetooth address: the controller has none of its own and the DT only has an all-zero placeholder, so a oneshot
# writes one into the DTBs on the ESP (/etc/arcata/bdaddr if present, else a stable address made from the machine-id,
# saved there) and reboots once, before GDM, on the first boot. arcata-dt-install patches every DTB it installs.
# On a running tablet: sudo config/bluetooth/install-arcata-bt-addr.sh
install -m 0755 $WORK/config/bluetooth/arcata-bt-addr "$ROOT/usr/local/sbin/arcata-bt-addr"
install -m 0644 $WORK/config/bluetooth/arcata-bt-addr.service "$ROOT/etc/systemd/system/"
inr systemctl enable arcata-bt-addr.service

# Camera tuning: libcamera soft ISP files for both sensors (colour matrices). libcamera-ipa is installed further down
# (it ships only uncalibrated.yaml there), so the folder may not exist yet.
install -d "$ROOT/usr/share/libcamera/ipa/simple"
install -m 0644 $WORK/config/camera/simple/ov13858.yaml $WORK/config/camera/simple/ov5693.yaml \
	"$ROOT/usr/share/libcamera/ipa/simple/"
install -m 0644 $WORK/config/camera/71-arcata-camera.rules "$ROOT/etc/udev/rules.d/"	# rear digital gain 3x
# Rear focus motor (dw9719 module): load its V4L2 dependencies first.
install -m 0644 $WORK/config/camera/arcata-dw9719.conf "$ROOT/etc/modprobe.d/arcata-dw9719.conf"
# IR camera (VD55G0) hidden from normal camera apps (only Howdy uses it; keeps the IR LED from being left on by an app)
install -d "$ROOT/etc/wireplumber/wireplumber.conf.d"
install -m 0644 $WORK/config/camera/51-arcata-hide-ir-camera.conf "$ROOT/etc/wireplumber/wireplumber.conf.d/"

# Power Saver that does something: PPD only has the placeholder driver here, so
# config/power/arcata-power-profile follows PPD's ActiveProfile and caps CPU (policy0/policy4) + GPU devfreq in
# power-saver. Awake-only (no suspend/resume hook). On a running tablet: sudo config/power/install-arcata-power.sh
P=$WORK/config/power
# arcata-power-log (timer, 5 min): awake energy per profile -> /var/log/arcata-power/power.log ("report" sums it).
install -m 0755 $P/arcata-power-profile $P/arcata-power-bench $P/arcata-power-log "$ROOT/usr/local/sbin/"
install -m 0644 $P/arcata-power-profile.service $P/arcata-power-log.service $P/arcata-power-log.timer \
	"$ROOT/etc/systemd/system/"
inr systemctl enable arcata-power-profile.service arcata-power-log.timer

# No Surface Pro 9 ASoC topology exists. Stand-in, for the audio test only: the X13s one (same SoC, the
# same WSA883x pair and VA macro; its WCD graphs have no backend here). A guess, until something better.
tp=$ROOT/lib/firmware/qcom/sc8280xp
[ -e "$tp/SC8280XP-LENOVO-X13S-tplg.bin.zst" ] && \
	ln -sf SC8280XP-LENOVO-X13S-tplg.bin.zst "$tp/SC8280XP-MICROSOFT-SURFACE-PRO-9-5G-tplg.bin.zst"

# Keep the ESP copy of the initrd in step whenever update-initramfs runs.
install -d "$ROOT/etc/initramfs/post-update.d"
cat > "$ROOT/etc/initramfs/post-update.d/zz-arcata-esp" <<'EOF'
#!/bin/sh
# $1 = kernel version, $2 = initrd path. Copy to this install's ESP, where GRUB reads it.
# Only ever to THIS install's ESP (on the internal disk Windows has its own): checked by UUID, and refused
# (with a warning, the /boot copy is still updated) when the ESP UUID is unknown or does not match.
[ "$1" = "7.3.0-arcata" ] || exit 0
mountpoint -q /boot/efi || exit 0
. /etc/arcata/ids 2>/dev/null
if [ -z "${ESP_UUID:-}" ] || [ "$(findmnt -no UUID /boot/efi | tr a-f A-F)" != "$ESP_UUID" ]; then
	echo "zz-arcata-esp: WARNING: /boot/efi is not this install's ESP (ESP_UUID '${ESP_UUID:-}'): initrd NOT copied" >&2
	exit 0
fi
cp "$2" /boot/efi/arcata/initrd.img.new && mv /boot/efi/arcata/initrd.img.new /boot/efi/arcata/initrd.img
EOF
chmod +x "$ROOT/etc/initramfs/post-update.d/zz-arcata-esp"

# ---------------------------------------------------------------- Windows firmware, baked in (optional, OFF by default)
# FIRMWARE_DIR (a copy of ARCATAFW's firmware/ from extract-firmware.ps1, made on YOUR tablet): put it in the
# rootfs BEFORE the kernel is installed, so the first initrd already carries it (the hook copies the SurfacePro9
# folder) and the first boot never needs ARCATAFW in the initramfs. These are Microsoft/Qualcomm files: an image
# built with them is for your own tablet only and must never be shared or published.
if [ -n "$FIRMWARE_DIR" ]; then
	[ -d "$FIRMWARE_DIR" ] || { echo "FIRMWARE_DIR $FIRMWARE_DIR is not a directory"; exit 1; }
	mkdir -p "$ROOT/lib/firmware/updates"
	cp -r "$FIRMWARE_DIR"/. "$ROOT/lib/firmware/updates/"
	echo "baked in Windows firmware (do not share this image): $(cd "$FIRMWARE_DIR" && find . -type f | sort | tr '\n' ' ')"
fi

# ---------------------------------------------------------------- the kernel, installed and held
cp "$DEB" "$ROOT/tmp/"
inr dpkg -i "/tmp/$(basename "$DEB")"
rm -f "$ROOT/tmp/$(basename "$DEB")"
inr apt-mark hold "linux-image-$KVER"
# the kernel postinst already built the initrd (with the hooks above); only build it if it did not
[ -s "$ROOT/boot/initrd.img-$KVER" ] || inr update-initramfs -c -k "$KVER"

# ---------------------------------------------------------------- boot-time services
install -d "$ROOT/usr/local/sbin"
cat > "$ROOT/usr/local/sbin/arcata-firmware-sync" <<'EOF'
#!/bin/sh
# Copy firmware/ from this install's ARCATAFW partition (read-only mount, by PARTUUID) into /lib/firmware/updates,
# and rebuild the initramfs when anything changed so the next boot has it from the start.
set -e
[ -r /run/arcata-premount.log ] && sed "s/^/initramfs: /" /run/arcata-premount.log
. /etc/arcata/ids
dev=/dev/disk/by-partuuid/$FW_PARTUUID
[ -e "$dev" ] || { echo "ARCATAFW partition not present"; exit 0; }
mkdir -p /run/arcata-fw
mount -t vfat -o ro "$dev" /run/arcata-fw
trap 'umount /run/arcata-fw' EXIT
[ -d /run/arcata-fw/firmware ] || { echo "no firmware/ on ARCATAFW yet"; exit 0; }
out=$(rsync -rc --itemize-changes /run/arcata-fw/firmware/ /lib/firmware/updates/)
# Rebuild when anything changed, and also when an earlier rebuild never finished (the marker is only
# written after a complete one: a first boot's reboot once killed it half way).
mkdir -p /var/lib/arcata
if [ -n "$out" ]; then
	echo "$out"
	rm -f /var/lib/arcata/initramfs-has-fw
fi
if [ ! -e /var/lib/arcata/initramfs-has-fw ]; then
	update-initramfs -u -k 7.3.0-arcata
	touch /var/lib/arcata/initramfs-has-fw
fi
# The blobs are in the rootfs now: drop the initramfs's temporary /run search path. A DSP that is
# not running is deliberately NOT started here: with root mounted, the ADSP's USB-C takeover drops
# the stick. Only the initramfs starts the DSPs, before root is mounted.
# (echo, not printf '': an empty write never reaches sysfs and left the path set. With a lone newline the
# kernel only tries /<name>, which does not exist, then the normal paths.)
if [ -w /sys/module/firmware_class/parameters/path ]; then echo > /sys/module/firmware_class/parameters/path; fi
rm -rf /run/arcata-firmware
EOF
cat > "$ROOT/usr/local/sbin/arcata-growroot" <<'EOF'
#!/bin/sh
# First boot only: grow the root partition (3) and filesystem to fill the USB stick.
# Refuses unless the root filesystem is on THIS image's partition AND that disk is on USB, so it can
# never touch the tablet's internal disk.
set -eu
. /etc/arcata/ids
src=$(findmnt -no SOURCE /)
real=$(readlink -f "/dev/disk/by-partuuid/$ROOT_PARTUUID")
[ "$(readlink -f "$src")" = "$real" ] || { echo "root is not on the Arcata stick; refusing"; exit 1; }
disk=/dev/$(lsblk -no PKNAME "$real")
[ "$(lsblk -dno TRAN "$disk")" = "usb" ] || { echo "$disk is not a USB disk; refusing"; exit 1; }
part=$(cat "/sys/class/block/$(basename "$real")/partition")
sgdisk -e "$disk"            # move the backup GPT header to the real end of the stick
partprobe "$disk" 2>/dev/null || true
growpart "$disk" "$part" || [ $? -eq 1 ]   # 1 = NOCHANGE
resize2fs "$real"
mkdir -p /var/lib/arcata && touch /var/lib/arcata/grown
EOF
chmod +x "$ROOT/usr/local/sbin/arcata-firmware-sync" "$ROOT/usr/local/sbin/arcata-growroot"

cat > "$ROOT/etc/systemd/system/arcata-firmware-sync.service" <<'EOF'
[Unit]
Description=Arcata: sync Windows-extracted firmware from the ARCATAFW partition
After=local-fs.target systemd-udev-settle.service
Before=display-manager.service
DefaultDependencies=no
Conflicts=shutdown.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/arcata-firmware-sync
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
cat > "$ROOT/etc/systemd/system/arcata-growroot.service" <<'EOF'
[Unit]
Description=Arcata: grow the root partition to fill the USB stick (first boot)
ConditionPathExists=!/var/lib/arcata/grown
After=local-fs.target
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/arcata-growroot
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
inr systemctl enable arcata-firmware-sync.service
# The stick's first-boot grow. The internal install's root is created at its full size by install-arcata.sh,
# and the grow script refuses a non-USB disk anyway: not enabled there.
[ "$LAYOUT" = usb ] && inr systemctl enable arcata-growroot.service
# efivarfs is readable (uefisecapp) but never writable: remount it read-only as soon as systemd
# has mounted it, before anything in sysinit can write (systemd-boot-random-seed, logind, bootctl).
cat > "$ROOT/etc/systemd/system/arcata-efivarfs-ro.service" <<'EOF2'
[Unit]
Description=Arcata: remount efivarfs read-only (Linux never writes EFI variables)
DefaultDependencies=no
After=sys-firmware-efi-efivars.mount
Before=sysinit.target systemd-boot-random-seed.service
ConditionPathIsMountPoint=/sys/firmware/efi/efivars

[Service]
Type=oneshot
ExecStart=/usr/bin/mount -o remount,ro /sys/firmware/efi/efivars
RemainAfterExit=yes

[Install]
WantedBy=sysinit.target
EOF2
echo "efivarfs  /sys/firmware/efi/efivars  efivarfs  ro,nosuid,nodev,noexec,nofail  0 0" >> "$ROOT/etc/fstab"
inr systemctl enable arcata-efivarfs-ro.service
inr systemctl mask systemd-boot-random-seed.service 2>/dev/null || true
# Qualcomm userspace helpers (in-kernel pd-mapper exists, these are harmless if unused).
inr systemctl enable rmtfs.service tqftpserv.service pd-mapper.service 2>/dev/null || true
# fwupd stages UEFI capsules/EFI vars: masked (also inert: efi=noruntime and no uefisecapp).
inr systemctl mask fwupd.service fwupd-refresh.timer fwupd-refresh.service 2>/dev/null || true
# sshd is installed but OFF by default (a laptop listening for SSH on coffee-shop Wi-Fi is a risk).
# Turn it on with `sudo systemctl enable --now ssh`; even then only keys work (no password logins, below).
inr systemctl disable ssh.service ssh.socket 2>/dev/null || true
install -d "$ROOT/etc/ssh/sshd_config.d"
printf '# arcata: keys only\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
	> "$ROOT/etc/ssh/sshd_config.d/10-arcata-keys-only.conf"
inr systemctl enable NetworkManager.service gdm3.service 2>/dev/null || true

# ---------------------------------------------------------------- clock
# Windows keeps the RTC in local time; with UTC here the clock is off by the UTC offset.
printf '0.0 0 0.0\n0\nLOCAL\n' > "$ROOT/etc/adjtime"

# ---------------------------------------------------------------- user (created at first boot, or IMAGE_USER)
# No password ships in the image. Default (IMAGE_USER empty): no regular user at all; the first boot asks on tty1,
# before GDM starts, for a user name and a password (arcata-set-password.service), and creates the account with
# sudo. This is a plain console prompt rather than gnome-initial-setup's user page so that it also works with the
# text-console GRUB entry and needs nothing from the desktop. With IMAGE_USER set, that account is created here,
# locked, and the first boot only asks for its password. Either way, a keyboard is needed for the first boot.
USER_GROUPS=sudo,adm,audio,video,plugdev,netdev,dialout
if [ -n "$IMAGE_USER" ]; then
	inr id "$IMAGE_USER" >/dev/null 2>&1 || inr useradd -m -s /bin/bash -G "$USER_GROUPS" "$IMAGE_USER"
	inr passwd -l "$IMAGE_USER" >/dev/null
	echo "$IMAGE_USER" > "$ROOT/etc/arcata/image-user"
fi
cat > "$ROOT/usr/local/sbin/arcata-set-password" <<EOF
#!/bin/bash
# First boot only (arcata-set-password.service): create the user (unless the image has one, /etc/arcata/image-user)
# and ask for its password on tty1.
GROUPS_NEW=$USER_GROUPS
EOF
cat >> "$ROOT/usr/local/sbin/arcata-set-password" <<'EOF'
# Keep kernel messages from printing over the prompts on tty1; the console level is put back
# when this script ends, however it ends.
PRINTK_OLD=$(cut -f1 /proc/sys/kernel/printk 2>/dev/null)
dmesg -n 1 2>/dev/null || true
trap '[ -n "$PRINTK_OLD" ] && echo "$PRINTK_OLD" > /proc/sys/kernel/printk' EXIT
chvt 1 2>/dev/null || true
clear
echo "Arcata first boot"
echo
# Time zone first: it also sets the Wi-Fi country (regulatory domain). The default offered is the build's TIMEZONE.
# The RTC is kept in local time (as Windows does, /etc/adjtime LOCAL), so the clock can read off by the zone's
# offset until the first network time sync after this.
echo "Time zone, as Region/City (e.g. America/Edmonton, Europe/Berlin, Asia/Tokyo). It also sets the Wi-Fi country."
cur=$(cat /etc/timezone 2>/dev/null || echo Etc/UTC)
while :; do
	read -r -p "Time zone [$cur]: " TZ_NEW
	TZ_NEW=${TZ_NEW:-$cur}
	if [[ "$TZ_NEW" != *..* && "$TZ_NEW" != /* ]] && [ -f "/usr/share/zoneinfo/$TZ_NEW" ]; then break; fi
	echo "Unknown time zone. Examples: America/Toronto, Europe/London (all: ls /usr/share/zoneinfo)."
done
ln -sf "/usr/share/zoneinfo/$TZ_NEW" /etc/localtime
echo "$TZ_NEW" > /etc/timezone
cc=$(awk -v tz="$TZ_NEW" '$3 == tz { print $1; exit }' /usr/share/zoneinfo/zone.tab 2>/dev/null || true)
if [ -n "$cc" ]; then
	echo "options cfg80211 ieee80211_regdom=$cc" > /etc/modprobe.d/arcata-wifi.conf
	iw reg set "$cc" 2>/dev/null || true
	echo "Wi-Fi country: $cc"
else
	rm -f /etc/modprobe.d/arcata-wifi.conf
	echo "No country for $TZ_NEW: Wi-Fi uses the world domain (5 GHz passive)."
fi
echo
U=$(cat /etc/arcata/image-user 2>/dev/null || true)
if [ -z "$U" ]; then
	echo "Create your user account. It is used for the desktop login and sudo."
	echo
	while :; do
		read -r -p "User name (lower case letters, digits, - and _; starts with a letter): " U
		if ! [[ "$U" =~ ^[a-z][a-z0-9_-]{0,31}$ ]]; then echo "Not a valid user name."; continue; fi
		if id "$U" >/dev/null 2>&1; then echo "'$U' already exists, pick another name."; continue; fi
		read -r -p "Full name (optional, Enter to skip): " N
		N=${N//[:,]/ }	# ':' and ',' would break the passwd GECOS field
		useradd -m -s /bin/bash -c "$N" -G "$GROUPS_NEW" "$U" && break
		echo "Could not create '$U' (see above); try again."
	done
fi
echo "Set the password for user '$U'."
echo
until passwd "$U"; do echo; echo "Not set, try again."; done
install -d /var/lib/arcata && touch /var/lib/arcata/password-set
echo "Password set. Starting the desktop..."
EOF
chmod +x "$ROOT/usr/local/sbin/arcata-set-password"
cat > "$ROOT/etc/systemd/system/arcata-set-password.service" <<'EOF'
[Unit]
Description=Arcata: create the user / set its password (first boot)
ConditionPathExists=!/var/lib/arcata/password-set
After=systemd-user-sessions.service
Before=gdm.service display-manager.service getty@tty1.service

[Service]
Type=oneshot
ExecStartPre=-/usr/bin/plymouth quit
ExecStart=/usr/local/sbin/arcata-set-password
StandardInput=tty-force
StandardOutput=tty
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
inr systemctl enable arcata-set-password.service
inr passwd -l root >/dev/null

# ---------------------------------------------------------------- packages not in the base list: Firefox, camera, iptsd
# Not from the Ubuntu mirror (or added after the cached base), so they are added here and not in
# rootfs-packages.list (the base snapshot stays cacheable). Firefox: Mozilla's APT repo (Ubuntu's 'firefox' is a
# snap stub, pinned out in config/apt-pins). The key is committed in config/keys and its fingerprint checked here.
# Optional extras (Tailscale, Claude Code, kernel build tools, ...) are NOT installed unless EXTRAS names them.
fpr() { gpg --show-keys --with-colons "$1" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}'; }
[ "$(fpr $WORK/config/keys/packages.mozilla.org.gpg)" = 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 ] || { echo "Mozilla key fingerprint mismatch"; exit 1; }
install -d -m 0755 "$ROOT/etc/apt/keyrings" "$ROOT/usr/share/keyrings"
install -m 0644 $WORK/config/keys/packages.mozilla.org.gpg "$ROOT/etc/apt/keyrings/packages.mozilla.org.gpg"
cat > "$ROOT/etc/apt/sources.list.d/mozilla.sources" <<'EOF2'
Types: deb
URIs: https://packages.mozilla.org/apt
Suites: mozilla
Components: main
Signed-By: /etc/apt/keyrings/packages.mozilla.org.gpg
EOF2
# Mozilla's repo only for Firefox (and its langpacks); everything else stays on Ubuntu.
cat > "$ROOT/etc/apt/preferences.d/mozilla" <<'EOF2'
Package: *
Pin: origin packages.mozilla.org
Pin-Priority: 100

Package: firefox*
Pin: origin packages.mozilla.org
Pin-Priority: 1000
EOF2
# resolv.conf points into /run (a fresh tmpfs here): give the chroot a resolver while apt runs.
mkdir -p "$ROOT/run/systemd/resolve"; cp -L /etc/resolv.conf "$ROOT/run/systemd/resolve/stub-resolv.conf"
inr apt-get update
# swh-plugins: the "Speaker (louder)" limiter; device-tree-compiler: the DT workbench; iio-sensor-proxy: rotation/ALS
inr apt-get install -y --no-install-recommends curl firefox swh-plugins device-tree-compiler iio-sensor-proxy git
# cameras (GNOME Snapshot over libcamera's soft ISP) and the libcamera/V4L2 tools for camera checks
inr apt-get install -y --no-install-recommends gnome-snapshot libspa-0.2-libcamera gstreamer1.0-libcamera libcamera-ipa \
	v4l-utils libcamera-tools
# libcamera's soft ISP needs /dev/dma_heap/system
echo system_heap > "$ROOT/etc/modules-load.d/arcata-camera.conf"
echo 'SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="video", MODE="0660"' > "$ROOT/etc/udev/rules.d/70-arcata-dma-heap.rules"

# iptsd: the digitizer is an IPTS-style device; multi-touch and the Slim Pen 2 come as raw frames that
# linux-surface's iptsd turns into input events. Built here from the pinned v3.1.1
# release (cache/src, fetched once), installed under /usr/local. Build-only packages are
# removed again; the libraries iptsd links against stay.
IPTSD_TGZ=$WORK/cache/src/iptsd-3.1.1.tar.gz
IPTSD_SHA=914b2618bd1019fd3d64851aa24284d49c76d7cdf9f2db8a7ddb0ab79db95b41
mkdir -p "${IPTSD_TGZ%/*}"
[ -f "$IPTSD_TGZ" ] || curl -fsSL -o "$IPTSD_TGZ" https://github.com/linux-surface/iptsd/archive/refs/tags/v3.1.1.tar.gz
echo "$IPTSD_SHA  $IPTSD_TGZ" | sha256sum -c - >/dev/null || { echo "iptsd tarball checksum mismatch"; exit 1; }
inr dpkg-query -W -f '${Package}\n' | sort > /tmp/pkgs-before
inr apt-get install -y --no-install-recommends meson ninja-build g++ pkgconf libinih-dev libspdlog-dev libfmt-dev \
	libcli11-dev libeigen3-dev libmsgsl-dev
rm -rf "$ROOT/tmp/iptsd" && mkdir -p "$ROOT/tmp/iptsd/pc"
tar -xzf "$IPTSD_TGZ" -C "$ROOT/tmp/iptsd"
# Ubuntu's GSL ships only a CMake config; iptsd looks it up with pkg-config.
printf 'Name: Microsoft.GSL\nDescription: Guidelines Support Library (header-only, libmsgsl-dev)\nVersion: %s\nCflags: -I/usr/include\n' \
	"$(inr dpkg-query -W -f '${Version}' libmsgsl-dev | cut -d- -f1)" > "$ROOT/tmp/iptsd/pc/Microsoft.GSL.pc"
inr sh -c 'cd /tmp/iptsd/iptsd-3.1.1 && PKG_CONFIG_PATH=/tmp/iptsd/pc meson setup build --prefix=/usr/local \
	--buildtype=release -Dwrap_mode=nodownload -Ddebug_tools=calibrate,dump,perf -Dservice_manager=[] >/dev/null &&
	ninja -C build >/dev/null && meson install -C build >/dev/null'
# keep what the binaries link against, then drop everything the build pulled in
libs=$(inr sh -c 'ldd /usr/local/bin/iptsd /usr/local/bin/iptsd-check-device' | awk '/=> \//{print $3}' | sort -u)
for l in $libs; do inr dpkg -S "$l" 2>/dev/null | cut -d: -f1; done | sort -u > /tmp/pkgs-keep
inr dpkg-query -W -f '${Package}\n' | sort > /tmp/pkgs-after
comm -13 /tmp/pkgs-before /tmp/pkgs-after | comm -23 - /tmp/pkgs-keep > /tmp/pkgs-drop
[ -s /tmp/pkgs-keep ] && inr apt-mark manual $(cat /tmp/pkgs-keep) >/dev/null
inr apt-get purge -y $(cat /tmp/pkgs-drop) >/dev/null
rm -rf "$ROOT/tmp/iptsd"
inr sh -c 'ldd /usr/local/bin/iptsd | grep -q "not found"' && { echo "iptsd: missing libraries after cleanup"; exit 1; }
install -m 0644 $WORK/config/iptsd/iptsd@.service "$ROOT/etc/systemd/system/"
install -m 0644 $WORK/config/iptsd/50-iptsd.rules "$ROOT/etc/udev/rules.d/"
echo "iptsd: installed; kept $(tr '\n' ' ' < /tmp/pkgs-keep); removed $(wc -l < /tmp/pkgs-drop) build packages"

# ---------------------------------------------------------------- optional extras (EXTRAS, default none)
# Each extras/<name>/image-hook.sh is sourced here (it can use $ROOT, $WORK and inr). The list of baked-in extras
# is kept in /etc/arcata/extras, which 60-verify-vm.sh reads.
: > "$ROOT/etc/arcata/extras"
for x in $EXTRAS; do
	h=$WORK/extras/$x/image-hook.sh
	[ -f "$h" ] || { echo "EXTRAS: no image hook for '$x' ($h)"; exit 1; }
	echo "extra: $x"
	# shellcheck source=/dev/null
	. "$h"
	echo "$x" >> "$ROOT/etc/arcata/extras"
done

# ---------------------------------------------------------------- tidy
rm -f "$ROOT/usr/sbin/policy-rc.d"
inr apt-get clean
# apt lists are kept: without them apt has no candidates until the first `apt update` 
rm -rf "$ROOT"/tmp/* "$ROOT"/var/tmp/*
: > "$ROOT/etc/machine-id"     # regenerated on first boot
rm -f "$ROOT"/etc/ssh/ssh_host_*   # every stick gets its own host keys on first boot
cat > "$ROOT/etc/systemd/system/arcata-ssh-hostkeys.service" <<'EOF2'
[Unit]
Description=Arcata: generate SSH host keys on first boot
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key
# Only sshd needs the keys, not the listening socket. An earlier "Before=ssh.socket" here, which with
# this unit's default After=basic.target closed a cycle (ssh.socket -> sockets.target -> basic.target)
# that systemd broke by dropping ssh.socket: nothing listened on :22.
Before=ssh.service

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
EOF2
inr systemctl enable arcata-ssh-hostkeys.service
# A socket-activated sshd must still find keys even if a connection arrives before multi-user.target.
install -d "$ROOT/etc/systemd/system/ssh.service.d"
printf '[Unit]\nWants=arcata-ssh-hostkeys.service\nAfter=arcata-ssh-hostkeys.service\n' \
	> "$ROOT/etc/systemd/system/ssh.service.d/arcata-hostkeys.conf"
# Marker for 42-snapshot-base.sh: this tree is customised and must never be cached as the base.
date -u +%Y-%m-%dT%H:%M:%SZ > "$ROOT/etc/arcata/customized"
echo "customize: done"
