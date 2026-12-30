# Linux on the Surface Pro 9 with 5G (SQ3 / SC8280XP)

Ubuntu 26.10 (arm64) with a patched Linux 7.3 kernel for the **Surface Pro 9 with 5G**: the Arm model with the
Microsoft SQ3 chip (Qualcomm Snapdragon 8cx Gen 3, SC8280XP; codename "arcata").

**Not for the Intel Surface Pro 9.** The Intel models are a different machine; for them see the linux-surface
project.

This repository has:
- `patches/`: 68 kernel patches on Linux v7.3 (touch and pen, audio, cameras, sleep, ...). See `patches/README.md`.
- `scripts/`: the scripts that build a bootable USB stick image and a dual-boot kit for the internal disk.
- `config/`: the kernel config and the system configuration the image installs.
- `tools/`, `extras/`: helper tools, and optional extras that are off by default (`extras/README.md`).
- `extract-firmware.ps1`: copies the firmware Linux needs out of your own Windows installation.

There are **no prebuilt images** yet: you build the image from source (see INSTALL.md).

## Status

Tested on one tablet, daily use, as of December 2026.

| part | status | notes |
|---|---|---|
| Display, brightness | works | GPU acceleration needs the GPU firmware from Windows |
| Touchscreen, Slim Pen 2 | works | multi-touch and pen through iptsd |
| Type Cover keyboard and touchpad | works | |
| Auto-rotation, light sensor | works | |
| Wi-Fi | partly | works, but with the generic calibration file: slow receive and weak 5 GHz. A faster setup with the tablet's own calibration from Windows works, but is not automated yet |
| Bluetooth | works | the chip has no address of its own: the image writes one into the device tree at the first boot, which restarts once (see INSTALL.md section 5); tested on the tablet |
| Speakers | works | volume capped for safety (no speaker protection on Linux yet) |
| Microphones | works | the two front microphones |
| Front and rear cameras | works | through libcamera's software image processing; picture quality is below Windows |
| Rear autofocus | partly | the focus motor works, but only apps that drive it themselves focus (the SiteCam extra does); libcamera's software processing has no autofocus |
| Camera indicator LEDs | works | as on Windows: the front LED for the front and the IR camera, the rear LED for the rear camera |
| IR camera, face login | works, as an extra | Howdy is an optional extra (`extras/howdy/`), not in the image |
| Hardware video decoding | partly | works in GStreamer players; Firefox falls back to software decoding |
| Battery and charging | works | needs the ADSP firmware from Windows; no charge limit from Linux |
| Top USB-C port | works | also after sleep |
| Bottom USB-C port | works | also after sleep (patch 0067, since the end of December 2026) |
| Deep sleep (s2idle) | works | typically about 90-125 mW asleep overnight, below Windows in normal use (see below) |
| Occasional reset (rarely a hang) around sleep | rare, watching | earlier the tablet sometimes restarted while going to sleep or waking up; none in about 160 sleeps since mid-December 2026 |
| 5G modem | off by default | the driver blocks deep sleep; can be turned on (KNOWN-ISSUES.md); not tested with a working SIM |
| Hardware camera ISP | not used | the cameras use software processing |
| Secure Boot | must be off | the kernel is not signed |

**Sleep numbers.** Full nights with Wi-Fi on and the Type Cover attached (normal use): Linux typically about
90-125 mW (recent nights 86-122 mW, deep power state for over 99 % of the night); Windows on the same tablet about
170 mW, and about 90 mW at best in airplane mode with the cover detached. So Linux now sleeps below Windows' normal
use and close to its lowest floor. Some nights still read higher (about 170-280 mW); the cause is being looked at,
and part of it may be the battery gauge. All numbers are from the battery gauge (10 mWh steps), so sleeps shorter
than about an hour are noisy.

## Read this first

- **No warranty.** This is a hobby project. It can stop your tablet from booting, and it can lose your data, including
  Windows and everything on it if something goes wrong while partitioning. Back up first.
- **No support promise.** Issues and pull requests are welcome, but nobody is obliged to answer or fix anything.
- **Firmware is never distributed here.** Linux needs Microsoft/Qualcomm firmware files (GPU, audio/battery DSP,
  Wi-Fi, ...). You copy them from **your own** Windows installation with `extract-firmware.ps1`. Never share an
  image that has firmware inside.
- **BitLocker:** before you change the internal disk, save your BitLocker recovery key somewhere off the tablet and
  suspend BitLocker. Without the key, Windows and its data can be lost.

## Documents

- [INSTALL.md](INSTALL.md): build the image, put the firmware on it, boot from USB, dual boot next to Windows,
  update the kernel.
- [RECOVERY.md](RECOVERY.md): when something does not boot, getting back to Windows, removing Linux.
- [KNOWN-ISSUES.md](KNOWN-ISSUES.md): what does not work yet, and workarounds.
- [CONTRIBUTING.md](CONTRIBUTING.md): how to help.
- [patches/README.md](patches/README.md): the kernel patches.

## Licence

Kernel patches (`patches/`): GPL-2.0, like the Linux kernel. Everything else: MIT. Some files carry their own
licence line. Details: [LICENSE](LICENSE).
