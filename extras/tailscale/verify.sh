# shellcheck shell=bash
# Sourced by scripts/60-verify-vm.sh when the image was built with EXTRAS=tailscale ($R, chk from there).
chk "extra tailscale: package installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' tailscale | grep -q 'install ok installed'"
chk "extra tailscale: tailscaled enabled" test -L "$R/etc/systemd/system/multi-user.target.wants/tailscaled.service"
