#!/bin/bash
# Prepare the arm64 builder VM (full-system emulation; no binfmt_misc registration on the host kernel).
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
cd $WORK/vm
img=stonking-server-cloudimg-arm64.img
[ -f "$img" ] || curl -fsSLO "https://cloud-images.ubuntu.com/stonking/current/$img"
curl -fsSL https://cloud-images.ubuntu.com/stonking/current/SHA256SUMS | grep " \*$img\$" | sha256sum -c -
[ -f builder.qcow2 ] || { qemu-img create -f qcow2 -F qcow2 -b "$img" builder.qcow2 40G; }
[ -f id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f id_ed25519 -C arcata-builder
cp /usr/share/AAVMF/AAVMF_CODE.no-secboot.fd code.fd
[ -f vars.fd ] || cp /usr/share/AAVMF/AAVMF_VARS.fd vars.fd
cat > user-data <<UD
#cloud-config
hostname: arcata-builder
users:
  - name: builder
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(cat id_ed25519.pub)
package_update: false
# $WORK (9p) is mounted by hand over ssh: an fstab 9p entry hung the first boot.
UD
printf 'instance-id: arcata-builder-2\nlocal-hostname: arcata-builder\n' > meta-data
cloud-localds seed.img user-data meta-data
# Sparse target disk; the final image is cut from its front after partitioning.
[ -f $WORK/out/target.raw ] || truncate -s 16G $WORK/out/target.raw
echo prepared
