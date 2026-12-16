# Contributing

Help is welcome, especially from people with the same tablet (Surface Pro 9 with 5G / SQ3).

## What is welcome

- Fixes for the items in KNOWN-ISSUES.md.
- Test reports: what works or fails on your tablet, with the kernel version and what you did.
- Kernel patches that are on their way upstream, or that make an existing patch ready for upstream.
- Fixes to the build scripts, the installer and the docs.

## How

- **One topic per pull request.** A kernel fix, a script change and a doc fix are three pull requests.
- **Say how you tested it.** Every pull request needs test notes: which kernel (`uname -v`, and the package version,
  e.g. `7.3.0-arcata5`), USB stick or internal install, what you did, and what you saw (before and after). Changes
  you could not test on the tablet are fine if you say so.
- **Kernel patches** go into `patches/` as `git format-patch` files, in the right place in `patches/series`, and
  `verify-public-series.sh` must still apply the whole series. Update the expected tree in that script and in
  `patches/README.md` in the same pull request. Keep the kernel's patch style (subject prefix of the subsystem,
  explain why in the message).
- **Signed-off-by is required** on kernel patches (the Developer Certificate of Origin, as for the Linux kernel:
  https://developercertificate.org/). Use `git commit -s`. Third-party patches keep their original author and
  sign-offs; say where you took them from (mailing list link or tree).
- Shell scripts: keep them POSIX `sh` or `bash` as they are now, and check them with `bash -n` / `sh -n` (and
  shellcheck if you have it).
- Run `tools/check-public-tree.sh` before you open a pull request: it looks for personal data and for files
  that must never be in this repository.

## Never add

- **Firmware or Windows driver files** of any kind (`.mbn`, `.elf`, `.bin`, `.jsn`, `.inf`, `.sys`, board files,
  tuning files, ...), not even "just for testing". They belong to Microsoft and Qualcomm. Users copy them from their
  own Windows installation with `extract-firmware.ps1`.
- Images that contain firmware.
- Personal data: your device's Bluetooth or Wi-Fi address, serial numbers, IMEI, network names, logs with your
  user name or home paths. Strip them from logs before you paste them.

## No support promise

This is a hobby project. Issues and pull requests are read when there is time; there is no promise of an answer, a
review or a fix. Pull requests may be declined if they do not fit the project.

## Licence

By contributing you agree that your change is under the licence of the files it touches: GPL-2.0 for kernel patches,
MIT for everything else (see LICENSE).
