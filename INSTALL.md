# Install

There are no prebuilt images: you build the image yourself, put your own firmware on it, and boot it from a
USB stick. From the stick you can later install Linux next to Windows on the internal disk.

Read the warnings in README.md first. This has been built and used by one person on one tablet. After the scripts
were cleaned up for publishing, the kernel and the stick image were built from this repository by following this
file natively on the tablet (Ubuntu running on the Surface Pro 9 5G itself, not WSL), and the stick booted. The
x86_64 build machine with the QEMU VM was used before the cleanup and has not been repeated from this repository,
so expect to adapt things there. The scripts themselves are the reference: each one explains itself at the top.

Overview:
1. Build the kernel (on any Linux machine).
2. Build the image (in an arm64 VM, or on an arm64 machine).
3. Write it to a USB stick and copy your firmware onto it from Windows.
4. Boot the stick.
5. Optional: install next to Windows on the internal disk.

## What you need

- A Surface Pro 9 with 5G (SQ3), with Windows on it (the firmware comes from there).
- A USB stick, 32 GB or larger (everything on it is erased), and a USB-C connection for it.
- The Type Cover or a USB keyboard: the first boot asks questions on a text screen.
- A Linux build machine. The scripts were used on an x86_64 Ubuntu 26.04 machine (cross-compiling the kernel, and
  running an arm64 VM under QEMU for the image; not repeated since the cleanup), and natively on arm64 Ubuntu
  running on the tablet itself (not WSL), which is how this repository was last built and tested. A user has also
  built it natively on the tablet under Ubuntu 27.04.
  Plan for about 40 GB of disk space. The image step under QEMU emulation is slow (hours for the first build;
  later builds reuse a cached base system).

The scripts expect the repository at `/work` (set `WORK=...` to use another path). They write to `out/`, `vm/`,
`cache/` and `linux/` inside it.

Tools on the build machine (from what the scripts call; the list was not checked on a clean machine):
`git`, `make`, `gcc-aarch64-linux-gnu`, `bc`, `bison`, `flex`, `libssl-dev`, `libelf-dev`, `dpkg-dev`,
`debhelper`, `device-tree-compiler`, `rsync`, `xz-utils`, `zstd`, `gdisk`, `mtools`, `qemu-system-arm`,
`qemu-utils`, `qemu-efi-aarch64` (AAVMF firmware), `cloud-image-utils`, `openssh-client`, `curl`.

Inside the arm64 VM (or arm64 machine) the image scripts need, at least: `mmdebstrap`, `gdisk`, `dosfstools`,
`e2fsprogs`, `grub-efi-arm64-bin` (for `grub-mkimage`), `zstd`, `rsync`. This list is also not verified; the
scripts stop with an error when a tool is missing.

## 1. Build the kernel

First get this repository to `/work` (or anywhere, with `WORK=...`), then the kernel source inside it:

```bash
sudo mkdir -p /work && sudo chown "$USER": /work
git clone https://github.com/thesilversolutions/sp9-5g-linux.git /work
cd /work
mkdir -p out vm
git clone --depth 1 --branch v7.3 https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git linux
./verify-public-series.sh linux      # optional: the patches give the expected tree (prints IDENTICAL)
cd linux
grep -v '^#' ../patches/series | grep . | sed 's|^|../patches/|' | xargs git am --keep-cr   # needs git user.name/user.email set
cd ..
scripts/10-config.sh                 # installs config/kernel.config; stops if the config does not match the tree
scripts/20-build-kernel.sh           # linux-image .deb + the device tree, into out/
```

`verify-public-series.sh` prints IDENTICAL for the recorded tree, which was made from the v7.3 release tarball. The
git tag also has `Documentation/.renames.txt`, so the tree you build from the clone differs by that one file. It
does not matter for the build.

`20-build-kernel.sh` takes `JOBS` (parallel jobs) and `KDEB_PKGVERSION` (package version, default
`7.3.0-arcata2`). Give each build a new version if you install several over time, e.g.
`KDEB_PKGVERSION=7.3.0-arcata5`. The kernel release stays `7.3.0-arcata` for every build.

## 2. Build the image

The image is a whole-disk image for a USB stick (`LAYOUT=usb`). The dual-boot kit for the internal disk is built
the same way with `LAYOUT=nvme` (section 6).

```bash
LAYOUT=usb scripts/45-ids.sh         # partition ids for this image, written once to out/ids.env
scripts/30-vm-prepare.sh             # downloads the Ubuntu arm64 cloud image, makes the VM disks
scripts/31-vm-start.sh &             # starts the builder VM in the background (SSH on 127.0.0.1:22722)
scripts/vmssh true                   # repeat until it answers (the first boot takes a while)
```

Inside the VM, mount the repository at `/work` and run the image scripts as root. The VM sees the repository over
9p with the mount tag `work`. The mount is done by hand (this is the standard 9p mount; it is not in a script):

```bash
scripts/vmssh 'sudo mkdir -p /work && sudo mount -t 9p -o trans=virtio,version=9p2000.L work /work'
scripts/vmssh 'sudo WORK=/work /work/scripts/39-rootfs-cached.sh'     # Ubuntu 26.10 base system (cached)
scripts/vmssh 'sudo WORK=/work /work/scripts/41-customize.sh'         # kernel, board files, services
scripts/vmssh 'sudo WORK=/work /work/scripts/50-image.sh'             # partitions, boot loader, firmware partition
scripts/vmssh 'sudo WORK=/work /work/scripts/60-verify-vm.sh'         # checks the result, prints PASS/FAIL
scripts/vmssh 'sudo poweroff'
scripts/55-finish.sh build-01        # cuts and compresses: out/arcata-ubuntu-<date>-build-01.img(.xz)
```

On an arm64 machine without a VM (this was tested on the tablet itself, in its own Linux), skip the VM steps and run
the same scripts directly as root. `50-image.sh` then makes `out/target.raw` (16 GiB, sparse) and attaches it to a
loop device; no real disk is touched. The base system is built in `/srv/rootfs` (set `ROOT=...` for another
place; about 4 GB, delete it afterwards). Tools: `mmdebstrap`, `mtools` and `grub-efi-arm64-bin`, the last one
with `--no-install-recommends`: its recommended `grub-efi-arm64-signed` runs `grub-install` on the machine's own
boot partition.

```bash
sudo apt-get install --no-install-recommends mmdebstrap grub-efi-arm64-bin mtools
cd /work                             # your checkout
LAYOUT=usb scripts/45-ids.sh
set -o pipefail                      # so a failing script stops the chain despite tee
sudo WORK=$PWD scripts/39-rootfs-cached.sh 2>&1 | tee out/39.log &&
sudo WORK=$PWD scripts/41-customize.sh 2>&1 | tee out/41.log &&
sudo WORK=$PWD scripts/50-image.sh 2>&1 | tee out/50.log &&
sudo WORK=$PWD scripts/60-verify-vm.sh 2>&1 | tee out/60.log
sudo WORK=$PWD scripts/55-finish.sh build-01   # needs root here: it detaches the loop device
```

If a step fails after `50-image.sh` has mounted the image, unmount it before trying again:
`sudo umount /mnt/t/boot/efi /mnt/t`, then `sudo losetup -d` the loop device of `out/target.raw` (`losetup -l`).
Run `39-rootfs-cached.sh` again before `41-customize.sh`: it restores the clean base from the cache.

### Image settings

Pass these to `41-customize.sh` (for example `sudo WORK=/work TIMEZONE=Europe/Berlin /work/scripts/41-customize.sh`).
The defaults make a neutral image that anyone can use.

| setting | default | what it does |
|---|---|---|
| `IMAGE_USER` | empty | Empty: no user in the image; the first boot asks for a user name and password. Set (e.g. `IMAGE_USER=me`): that account is created at build time, and the first boot only asks for its password. |
| `TIMEZONE` | `Etc/UTC` | Only the default that the first boot offers. The time zone also sets the Wi-Fi country. |
| `LOCALE` | `en_US.UTF-8` | System locale. |
| `EXTRAS` | empty | Optional extras to bake in, e.g. `EXTRAS="dev-tools"`. See `extras/README.md`. |
| `FIRMWARE_DIR` | empty | A copy of the `firmware/` folder made by `extract-firmware.ps1`, baked into the image. **Such an image contains Microsoft/Qualcomm files: it is for your own tablet only and must never be shared.** Without it, the first boot takes the firmware from the stick's ARCATAFW partition. |

## 3. Write the stick and add your firmware

Write the image to the stick with a raw image writer.

- Windows: Rufus, choose the `.img.xz` or `.img`, and "DD image mode" if it asks. To check the write afterwards
  (before anything else changes the stick), in PowerShell:
  `powershell -ExecutionPolicy Bypass -File tools\verify-stick.ps1 -Image C:\path\to\the.img` (needs the
  decompressed `.img`; prints MATCH when the stick is identical).
- Linux: find the stick with `lsblk` first (a wrong device name overwrites another disk; everything on the stick
  is erased). Desktops mount a stick on its own: unmount its partitions first (`sudo umount /dev/sdX?*`), then
  `xz -dc arcata-ubuntu-<date>-build-01.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress`
  Afterwards `lsblk` may still show the stick's old label for the first partition until it is replugged;
  `sudo blkid -p /dev/sdX1` shows the real one (`ARCATAESP`).

The stick gets three partitions: the boot partition, `ARCATAFW` (FAT32, visible in Windows) and the Linux root.

**Firmware, in Windows on the tablet:**
1. Plug in the stick. Windows shows the `ARCATAFW` drive. If Windows offers to format another drive of the
   stick, click **Cancel**: never format it.
2. Open PowerShell (no administrator rights needed) and run the script from the stick, with the ARCATAFW drive letter:
   `powershell -ExecutionPolicy Bypass -File E:\extract-firmware.ps1`
3. Eject the stick.

The script only reads `C:\Windows\System32\DriverStore` and writes to the ARCATAFW drive (`firmware\`, `extras\`,
`manifest.csv`). It changes nothing in Windows. Linux copies `firmware\` in at every boot, so you can re-run the
script later and reboot to refresh it. Without the firmware Linux still boots, but without GPU acceleration,
battery readings, charging control and audio.

## 4. Boot from the stick

**Turn Secure Boot off first** (the kernel is not signed):
1. Shut the tablet down.
2. Hold **Volume Up**, press and release **Power**, and keep holding Volume Up until the Surface UEFI screen appears.
3. Security > Secure Boot > change it to **None** (disabled). Leave the rest alone. Exit and restart.

**Boot the stick:** shut down, plug the stick in, hold **Volume Down**, press and release **Power**, and keep holding
Volume Down until the stick boots. The GRUB menu shows for a few seconds. The first entry is the normal boot; the
others are for trouble (see RECOVERY.md).

**First boot:** early on, the tablet reboots once by itself (to give Bluetooth its address, see section 5). It
should come back to the stick on its own; if it starts Windows or the internal disk instead, shut down and boot the
stick again with Volume Down. Then a text screen comes up before the desktop and asks for:
1. the time zone, as Region/City (e.g. `America/Edmonton`); it also sets the Wi-Fi country,
2. a user name and an optional full name (unless the image was built with `IMAGE_USER`),
3. the password.

The account can use `sudo`. The Linux root then grows to fill the stick. SSH is installed but off, and accepts keys
only when you turn it on.

To go back to Windows: shut down, remove the stick, start the tablet.

## 5. Bluetooth address

The tablet's Bluetooth chip has no address of its own, and the shipped device tree has only an all-zero placeholder.
`arcata-bt-addr` writes an address into the device-tree files on the ESP: the one in `/etc/arcata/bdaddr` if that
file exists, otherwise a stable random-looking address made from the machine id (saved to that file). On the first
boot it does this before the login screen and restarts the tablet once. To use the same address as Windows, so the
tablet looks the same to your devices in both systems, write the Windows address (format `XX:XX:XX:XX:XX:XX`) into
`/etc/arcata/bdaddr`, run `sudo arcata-bt-addr --rewrite` and reboot.

## 6. Dual boot next to Windows (internal disk)

This adds Linux next to Windows on the internal disk. Windows and its boot partition stay as they are; Linux gets
its own three partitions in free space you make. Use the USB stick (section 4) for the install, and keep the stick:
it is your rescue system. Not yet verified from this repository: the dual-boot kit was used before the scripts were
cleaned up for publishing; since then only the stick image has been rebuilt and booted.

**Build the kit** (on the build machine): the same steps as the image, with a new `out/ids.env`:
```bash
mv out/ids.env out/ids-usb.env       # the kit needs its own partition ids
LAYOUT=nvme scripts/45-ids.sh
# then in the VM again: 39-rootfs-cached.sh, 41-customize.sh, 50-image.sh, 60-verify-vm.sh (as in section 2)
scripts/vmssh 'sudo sync'
scripts/56-kit.sh kit-01             # writes the kit to out/kit-01-kit/
scripts/vmssh 'sudo WORK=/work /work/scripts/61-verify-kit.sh kit-01'   # optional: test install on a fake disk
```

**In Windows, first:**
1. Save the BitLocker recovery key **off the tablet** (Microsoft account, printout, another device).
2. Suspend BitLocker (Control Panel > BitLocker > Suspend protection).
3. Shrink `C:` in Disk Management and leave the space unallocated (the original setup used about 100 GB for
   Linux). Do not shrink or change partitions from Linux.

**From the booted USB stick:**
1. Copy the kit folder onto the stick's Linux system (for example to `~/kit-01`), and check it:
   `cd ~/kit-01 && sha256sum -c SHA256SUMS`
2. Find the internal disk with `lsblk` (normally `nvme0n1`).
3. Look first, write nothing: `sudo ./install-arcata.sh --disk /dev/nvme0n1 --dry-run`
4. Install: `sudo ./install-arcata.sh --disk /dev/nvme0n1`

The installer asks you to type `KEY-SAVED` (recovery key saved, BitLocker suspended), then shows each step and
waits for a typed word before it writes anything:
- `PARTITION-nvme0n1`: three new partitions inside the free space you pick (nothing else changes);
- `WRITE-KIT`: the kit onto those partitions;
- `FIRMWARE`: your firmware from the stick's ARCATAFW onto the new install;
- `STICK-GRUB`: optional, a menu entry "Arcata on the internal NVMe" on the stick's own GRUB menu;
- the permanent boot entry is only **printed**: commands for you to run in Windows later.

It refuses to touch an existing partition and checks after every step that the other partitions did not change.
It keeps a copy of the old partition table on the stick (`/root/arcata-install/`).

**First start of the internal install:** boot the stick (Volume Down + Power) and pick "Arcata on the internal NVMe"
in its menu. The internal install's own first-boot questions come up (time zone, user, password).

**Permanent boot entry, later, from Windows:** once the internal install works, make its boot entry from Windows, in
an administrator Command Prompt (BitLocker still suspended). The installer prints these commands with the right
partition number; in short: assign a drive letter to the 1 GB Linux boot partition with `diskpart`, then
`bcdedit /copy {bootmgr} /d "Ubuntu (Arcata)"`, `bcdedit /set {GUID} device partition=L:`,
`bcdedit /set {GUID} path \EFI\arcata\grubaa64.efi`, `bcdedit /set {fwbootmgr} displayorder {GUID} /addlast`,
and remove the drive letter again. Then pick the order in Surface UEFI (Volume Up + Power) > Boot configuration.
Resume BitLocker only after Windows has booted normally again.

Linux never writes UEFI variables itself (the image does not have `efibootmgr`, and UEFI variables are read-only),
so the boot entry is always made from Windows.

## 7. Updating the kernel

Build a new kernel package (section 1, with a new `KDEB_PKGVERSION`), then make an update bundle:

```bash
scripts/25-update-bundle.sh 7.3.0-arcata5 build-05    # out/arcata5-update/updates/ (+ arcata5-update.tar)
```

Copy the `updates/` folder to the tablet (or into the ARCATAFW partition's `updates\` folder from Windows), then on
the tablet:

```bash
sudo arcata-update ~/updates     # or just: sudo arcata-update   (reads ARCATAFW's updates folder)
```

and reboot. It keeps the previous kernel: if the new one does not boot, pick "PREVIOUS kernel" in the GRUB menu.
Device tree only changes can be tested with `arcata-dt-install`; the "PREVIOUS device tree" GRUB entry is the
fallback for those.

On the tablet itself the kernel can also be built natively with `tools/kernel-build/build-arcata.sh` (needs the
`dev-tools` extra or the same packages).
