#!/bin/sh
# SPDX-License-Identifier: MIT
# Install (or with "remove": uninstall) the Bluetooth address setter on a running tablet. Run with sudo from
# this directory. It puts the address into the DTBs on the ESP now (no reboot); reboot to use it.
# "remove" keeps /etc/arcata/bdaddr and the DTBs as they are.
set -e
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
if [ "${1:-}" = remove ]; then
	systemctl disable arcata-bt-addr.service 2>/dev/null || true
	rm -f /usr/local/sbin/arcata-bt-addr /etc/systemd/system/arcata-bt-addr.service
	systemctl daemon-reload
	echo "removed"
	exit 0
fi
install -m 755 arcata-bt-addr /usr/local/sbin/arcata-bt-addr
install -m 644 arcata-bt-addr.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable arcata-bt-addr.service
/usr/local/sbin/arcata-bt-addr --no-reboot
grep -q 'arcata-bt-addr --patch' /usr/local/sbin/arcata-dt-install 2>/dev/null ||
	echo "note: this arcata-dt-install does not patch the address itself; a DTB it installs gets it at the next boot (one extra reboot)"
echo "installed; address: $(cat /etc/arcata/bdaddr 2>/dev/null)"
