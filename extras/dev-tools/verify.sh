# shellcheck shell=bash
# Sourced by scripts/60-verify-vm.sh when the image was built with EXTRAS=dev-tools ($R, chk from there).
for p in flex bison bc libelf-dev gcc make libssl-dev dpkg-dev debhelper acpica-tools btop gnu-coreutils meson ninja-build; do
	chk "extra dev-tools: package $p installed" bash -c "chroot $R dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
chk "extra dev-tools: gnuinstall shim -> GNU install" bash -c "chroot $R /usr/local/lib/arcata/gnu-shim/install --version | grep -q GNU"
