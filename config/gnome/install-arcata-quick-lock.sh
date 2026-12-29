#!/bin/bash
# Installs the arcata-quick-lock GNOME Shell extension for the current user (no sudo).
# Takes effect after logging out and in. Usage: install-arcata-quick-lock.sh [install|remove]
set -euo pipefail
U=arcata-quick-lock@arcata
SRC="$(cd "$(dirname "$0")" && pwd)/$U"
DST="$HOME/.local/share/gnome-shell/extensions/$U"
[ "$(id -u)" != 0 ] || { echo "run this as your own user, without sudo" >&2; exit 1; }

set_enabled() { # add|del
	python3 - "$1" "$U" <<'PY'
import ast, subprocess, sys
op, u = sys.argv[1:]
key = ["org.gnome.shell", "enabled-extensions"]
s = subprocess.check_output(["gsettings", "get", *key], text=True).strip()
cur = ast.literal_eval(s.removeprefix("@as "))
new = [x for x in cur if x != u] + ([u] if op == "add" else [])
if new != cur:
    subprocess.check_call(["gsettings", "set", *key, str(new)])
PY
}

case "${1:-install}" in
install)
	install -d "$DST"
	install -m 644 "$SRC/metadata.json" "$SRC/extension.js" "$DST/"
	set_enabled add
	echo "installed; log out and back in to start it" ;;
remove)
	set_enabled del
	rm -f "$DST/metadata.json" "$DST/extension.js"
	[ ! -d "$DST" ] || rmdir "$DST"
	echo "removed" ;;
*) echo "usage: $0 [install|remove]" >&2; exit 1 ;;
esac
