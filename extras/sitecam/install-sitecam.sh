#!/bin/sh
# Install the SiteCam launcher for the current user (no root). Usage: tools/sitecam/install-sitecam.sh [remove]
set -eu
D="$HOME/.local/share/applications/arcata-sitecam.desktop"
if [ "${1:-}" = remove ]; then rm -f "$D"; echo removed; exit 0; fi
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$(dirname "$D")"
sed "s|@SITECAM@|$here/sitecam.py|" "$here/arcata-sitecam.desktop" > "$D"
desktop-file-validate "$D" 2>/dev/null || true
echo "installed $D"
