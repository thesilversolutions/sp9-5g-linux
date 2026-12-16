# Optional extras (all OFF by default)

Nothing here is installed by the image unless you ask for it.

| extra | how to turn it on | what it is |
|---|---|---|
| `dev-tools` | `EXTRAS="dev-tools"` when running `scripts/41-customize.sh` | compilers and packaging tools for native kernel builds on the tablet (`tools/kernel-build/build-arcata.sh`), acpica-tools, meson/ninja, btop, and the GNU `install` shim |
| `tailscale` | `EXTRAS="tailscale"` | Tailscale from its APT repo (key in this folder, fingerprint checked), `tailscaled` enabled, not logged in |
| `claude-code` | `EXTRAS="claude-code"` | Anthropic's Claude Code CLI, a pinned release (sha256 checked), as `/usr/local/bin/claude` |
| `howdy` | on a running tablet: `sudo extras/howdy/install-howdy.sh` (read its header first) | Howdy face login with the IR camera, via libcamera. Does not touch PAM; you add the PAM line yourself |
| `sitecam` | on a running tablet, as your user: `extras/sitecam/install-sitecam.sh` | SiteCam, a camera app for burst-averaged full-resolution photos |

Several image extras: `EXTRAS="dev-tools tailscale"`. `scripts/60-verify-vm.sh` checks the extras the image was
built with (`/etc/arcata/extras` in the image) and that the others are absent.
