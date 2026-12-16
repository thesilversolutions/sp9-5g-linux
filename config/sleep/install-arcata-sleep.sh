#!/bin/sh
# Install (or with "remove": uninstall) the arcata deep-sleep config. Run with sudo from this directory.
set -e
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
if [ "${1:-}" = remove ]; then
	systemctl disable --now arcata-sleep.timer 2>/dev/null || true
	systemctl disable arcata-audio-sleep.service 2>/dev/null || true
	rm -f /etc/modprobe.d/arcata-sleep.conf /etc/udev/rules.d/71-arcata-sleep.rules \
	      /usr/local/sbin/arcata-sleep-setup /etc/systemd/system/arcata-sleep.service /etc/systemd/system/arcata-sleep.timer \
	      /usr/local/sbin/arcata-audio-sleep /etc/systemd/system/arcata-audio-sleep.service \
	      /usr/lib/systemd/system-sleep/arcata-sleep-hook /etc/systemd/logind.conf.d/zz-arcata.conf
	update-initramfs -u -k 7.3.0-arcata	# drop the modprobe file from the initrd too
	systemctl daemon-reload; udevadm control --reload
	echo "removed (reboot to get the modem driver and the default wakeups back)"; exit 0
fi
install -m 644 arcata-sleep.conf /etc/modprobe.d/arcata-sleep.conf
# the initramfs carries /etc/modprobe.d, so rebuild it; zz-arcata-esp copies the new initrd to this install's ESP.
update-initramfs -u -k 7.3.0-arcata
install -m 644 71-arcata-sleep.rules /etc/udev/rules.d/71-arcata-sleep.rules
install -m 755 arcata-sleep-setup /usr/local/sbin/arcata-sleep-setup
install -m 755 arcata-sleep-hook /usr/lib/systemd/system-sleep/arcata-sleep-hook	# re-suspend guard + per-sleep log
install -m 644 arcata-sleep.service arcata-sleep.timer /etc/systemd/system/
install -m 755 arcata-audio-sleep /usr/local/sbin/arcata-audio-sleep	# open PCMs closed before sleep (1.4)
install -m 644 arcata-audio-sleep.service /etc/systemd/system/
rm -f /etc/systemd/logind.conf.d/arcata.conf	# old name (sorted before Ubuntu's 30 s drop-in, so it lost)
install -D -m 644 arcata-logind.conf /etc/systemd/logind.conf.d/zz-arcata.conf	# InhibitDelayMaxSec=10
systemctl kill -s HUP systemd-logind	# logind re-reads its config on SIGHUP (does not end sessions)
systemctl daemon-reload
udevadm control --reload
systemctl enable arcata-sleep.timer arcata-audio-sleep.service
/usr/local/sbin/arcata-sleep-setup
echo "installed: every boot is now in the deep-sleep state ~2 min after boot"
echo "per-sleep log: /var/log/arcata-sleep/sleep.log"
