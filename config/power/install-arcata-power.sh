#!/bin/sh
# Install/remove the arcata power-profile service on a running tablet. Usage: sudo ./install-arcata-power.sh [remove]
set -e
D=$(dirname "$0")
if [ "$1" = remove ]; then
	systemctl disable --now arcata-power-profile.service arcata-power-log.timer || true
	rm -f /etc/systemd/system/arcata-power-profile.service /usr/local/sbin/arcata-power-profile \
		/etc/systemd/system/arcata-power-log.service /etc/systemd/system/arcata-power-log.timer \
		/usr/local/sbin/arcata-power-log
	systemctl daemon-reload
	echo removed; exit 0
fi
install -m 0755 "$D/arcata-power-profile" /usr/local/sbin/arcata-power-profile
install -m 0755 "$D/arcata-power-log" /usr/local/sbin/arcata-power-log
install -m 0644 "$D/arcata-power-profile.service" "$D/arcata-power-log.service" "$D/arcata-power-log.timer" \
	/etc/systemd/system/
systemctl daemon-reload
systemctl reenable arcata-power-profile.service	# reenable: drops the old multi-user.target.wants link (boot cycle)
systemctl enable --now arcata-power-log.timer
systemctl restart arcata-power-profile.service
sleep 1
journalctl -u arcata-power-profile -n 3 --no-pager -o cat
