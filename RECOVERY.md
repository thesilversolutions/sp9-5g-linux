# Recovery

Linux in this project never writes UEFI variables and never touches the Windows boot partition. So in almost every
case Windows still starts normally: take out the USB stick and restart. Keep the USB stick: it is the rescue
system for the internal install too.

## Key combinations

| what | how |
|---|---|
| Boot from the USB stick | Shut down. Plug the stick in. Hold **Volume Down**, press and release **Power**, keep holding Volume Down until the stick boots |
| Surface UEFI settings | Shut down. Hold **Volume Up**, press and release **Power**, keep holding Volume Up until the UEFI screen appears |
| Force a shutdown | Hold **Power** until the screen goes off (about 20 seconds) |

## Get back to Windows

- **USB stick setup:** shut down, remove the stick, start the tablet. Windows starts.
- **Dual boot:** if Linux comes up by default, open Surface UEFI (Volume Up + Power) > **Boot configuration** and
  move Windows Boot Manager to the top.
- **Windows asks for the BitLocker recovery key:** this happens when partitions or the boot path changed while
  BitLocker was active. Enter the key you saved before the install (it is also in your Microsoft account if the
  device was linked to it). Without the key, the data on `C:` cannot be read.
- Secure Boot can be turned back on in Surface UEFI (Security > Secure Boot) when you only use Windows. Linux does
  not boot with it on.

## Linux does not boot

Each image has a GRUB menu with fallback entries (shown for a few seconds at boot):

| entry | use it when |
|---|---|
| Ubuntu 26.10 (Arcata) | normal boot |
| ... PREVIOUS device tree | a device tree change (`arcata-dt-install`) broke booting |
| ... PREVIOUS kernel | a kernel update (`arcata-update`) broke booting |
| ... verbose debug | to see every kernel message on screen (take a photo of where it stops) |
| ... no GPU/display driver | the screen goes black when the display driver loads |
| ... text console | the desktop does not start; log in on a text console |
| ... no DSPs | trouble around audio, battery or USB-C (no audio and no charging control; USB stays at USB 2) |
| ... no sound card | audio misbehaves |

If the internal install does not boot at all, boot the USB stick and pick "Arcata on the internal NVMe" (if the
installer added it) to reach the internal install's own GRUB menu, or work on the internal install from the stick
(next section).

If the stick stops while waiting for its root partition, try the other USB-C port or turn the USB-C plug around.

## Repair the internal install from the stick

Boot the stick, then mount the internal Linux partitions (the stick never mounts them by itself). Find them with:

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL
```

The internal install's root is the ext4 partition labelled `arcata-root`; its boot partition is the 1 GB FAT
partition labelled `ARCATAESP`. Be careful to pick the internal disk's partitions, not the stick's (the stick has
partitions with the same labels). Never mount or change Windows' partitions from Linux.

```bash
sudo mount /dev/nvme0n1pX /mnt                 # X = the internal arcata-root partition
sudo mount /dev/nvme0n1pY /mnt/boot/efi        # Y = the internal 1 GB boot partition
# look at logs: sudo journalctl -D /mnt/var/log/journal -b -1
sudo umount /mnt/boot/efi /mnt
```

To go back to the previous kernel or device tree without GRUB, the files are on the internal boot partition under
`arcata/prevk/` (previous kernel) and `arcata/prev/` (previous device tree).

## Restore the boot entry or the boot order

The permanent Linux boot entry is made from Windows with `bcdedit` (see INSTALL.md section 6). To remove it,
in an administrator Command Prompt in Windows:

```
bcdedit /enum firmware                       (find the "Ubuntu (Arcata)" entry and its {GUID})
bcdedit /delete {GUID}
```

The order of the entries is set in Surface UEFI > Boot configuration.

## Remove Linux from the internal disk

1. In Windows, remove the Linux boot entry (previous section), if you made one.
2. Suspend BitLocker (Control Panel > BitLocker > Suspend protection) and make sure your recovery key is saved.
3. Open Disk Management. Delete the three Linux partitions: the 1 GB `ARCATAESP` partition (Linux boot), the 256 MB
   `ARCATAFW` partition and the large Linux root partition (Windows shows no file system for it). They are the ones the installer created in the space you freed;
   do **not** delete the Windows EFI partition, the recovery partition or `C:`.
4. Extend `C:` into the free space (only possible when the free space is directly after `C:`).
5. Restart, check that Windows starts normally, then resume BitLocker.

The Linux boot partition is separate from the Windows one, so deleting it does not affect Windows.

## Start over with the USB stick

Rewrite the stick with the image (INSTALL.md section 3) and run `extract-firmware.ps1` again. Everything on the stick
is lost, the internal disk is not touched.
