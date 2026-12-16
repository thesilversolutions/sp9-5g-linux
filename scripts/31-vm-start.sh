#!/bin/bash
# Start the builder VM in the background. SSH: 127.0.0.1:22722 (loopback only). SMP (default 12) = vCPUs;
# on a shared machine run it under nice -n 19 ionice -c3.
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
cd $WORK/vm
exec qemu-system-aarch64 -M virt -cpu neoverse-n1 -accel tcg,thread=multi -smp "${SMP:-12}" -m 16G \
  -drive if=pflash,format=raw,readonly=on,file=code.fd \
  -drive if=pflash,format=raw,file=vars.fd \
  -drive if=virtio,format=qcow2,file=builder.qcow2 \
  -drive if=virtio,format=raw,file=seed.img \
  -drive if=virtio,format=raw,file=$WORK/out/target.raw,cache=unsafe \
  -virtfs local,path=$WORK,mount_tag=work,security_model=none,id=work \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:22722-:22 -device virtio-net-pci,netdev=n0 \
  -display none -chardev socket,id=s0,path=$WORK/vm/serial.sock,server=on,wait=off,logfile=$WORK/vm/serial.log -serial chardev:s0 -monitor none
