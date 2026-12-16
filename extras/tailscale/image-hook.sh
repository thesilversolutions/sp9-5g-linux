# shellcheck shell=bash
# EXTRAS=tailscale: Tailscale from its own APT repo, tailscaled enabled (not logged in: run `sudo tailscale up`).
# Sourced by scripts/41-customize.sh inside the builder VM ($ROOT, $WORK and inr come from there). OFF by default.
TS_KEY=$WORK/extras/tailscale/tailscale-archive-keyring.gpg
[ "$(gpg --show-keys --with-colons "$TS_KEY" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')" = 2596A99EAAB33821893C0A79458CA832957F5868 ] ||
	{ echo "Tailscale key fingerprint mismatch"; exit 1; }
install -d -m 0755 "$ROOT/usr/share/keyrings"
install -m 0644 "$TS_KEY" "$ROOT/usr/share/keyrings/tailscale-archive-keyring.gpg"
cat > "$ROOT/etc/apt/sources.list.d/tailscale.sources" <<'EOF2'
Types: deb
URIs: https://pkgs.tailscale.com/stable/ubuntu
Suites: stonking
Components: main
Signed-By: /usr/share/keyrings/tailscale-archive-keyring.gpg
EOF2
inr apt-get update
inr apt-get install -y --no-install-recommends tailscale
inr systemctl enable tailscaled.service
