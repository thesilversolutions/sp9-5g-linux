# sourced: rootfs inputs and the base-snapshot cache key derived from them
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
SUITE=stonking
MIRROR=http://ports.ubuntu.com/ubuntu-ports
KEY=$( { echo "$SUITE $MIRROR"; cat $WORK/config/rootfs-packages.list $WORK/config/apt-pins; } | sha256sum | cut -c1-16)
