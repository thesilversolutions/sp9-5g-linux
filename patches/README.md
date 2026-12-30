# Kernel patch series

69 patches on Linux **v7.3**, grouped by topic. With them, v7.3 runs the Surface Pro 9 5G (SC8280XP, codename
"arcata"): touch and pen, speakers and microphones, cameras (with the camera indicator LEDs and rear
autofocus), video decode, and deep sleep. `series` lists the order.

Licence: GPL-2.0-only, like the kernel (see `../LICENSE`).

## Apply

```bash
git clone --depth 1 --branch v7.3 https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git linux
cd linux
grep -v '^#' ../patches/series | grep . | sed 's|^|../patches/|' | xargs git am --keep-cr
```

(`--keep-cr` is how the series is applied and checked; no patch carries CR bytes today.)

## Check

`../verify-public-series.sh <kernel git dir>` applies the series in a temporary worktree (it changes nothing else)
and compares the result with the recorded tree:

- **Base:** the v7.3 release tarball tree `f15369adcdc94462de719fb411f04195ef8a9cac`. The git tag v7.3
  (`c03c1a145`, tree `30fd2ef8...`) differs from it by one file, `Documentation/.renames.txt`, which the tarball
  leaves out. The script handles both.
- **Result:** tree `67847393ddf4508231d431c579f0631150b23304`.

This tree is the test tablet's daily kernel (arcata82), with two
intended differences, both in the device tree: in patch 0001 the Bluetooth address is an all-zero placeholder
instead of one tablet's real address (see "Bluetooth address" below), and in patch 0049 three comment lines of the
rear focus motor node no longer carry bring-up dates. Nothing else differs.

## Topics (in series order)

| group | patches | what it does |
|---|---|---|
| board | 0001-0002 | Bluetooth BD address placeholder in the DT; volume keys are not wakeup sources (a press in a bag does not wake the tablet) |
| misc drivers | 0003-0004 | rtc-pm8xxx: Kconfig option to never write the UEFI RTC offset (Windows keeps owning the clock); gpio-keys: no wakeup for disabled keys |
| touch / spi-hid | 0005-0024 | the spi-hid series (13 patches: the v5 posting on linux-input and two follow-ups by Jizhou Tong) and Dale Whinham's Surface Pro 11 QSPI work (5), as carried in his linux-sp11 tree, unchanged except 0018, which was adapted to v7.3 by hand; a fix that makes QSPI 1-4-4 reads work on SC8280XP; the digitizer in the DT |
| audio | 0025-0026 | DT only: the two WSA883x speakers (instead of the ThinkPad X13s codec); the front microphones (DMIC0/1) |
| display | 0027-0028 | dispcc-sc8280xp restores its PLL/RCG state after a power collapse; drm/msm skips the hardware part of a commit when the display does not power up |
| cameras | 0029-0049 | PM8008 without an IRQ, CCI completion init, camcc fixes, ov13858 DT support/flips/gain range, ov5693 flip/retry, camss two sensors on one CSIPHY, DMABUF cache sync, stop a running stream at system suspend, the ST VD55G0 IR sensor driver and four fixes for it (one lights the privacy LED for the IR camera), the dw9719 focus motor driver with an optional I/O supply and power only while focusing (rear autofocus), the cameras, their indicator LEDs and the rear focus motor in the DT |
| USB | 0050 | dwc3 tells xhci-plat that the core was reset on resume (the top USB-C port works after sleep), except on a controller whose reinit failed (the bottom port after a sleep: no forced reset, so later sleeps are not disturbed) |
| USB PHY | 0066 | qmp-combo: the USB power-on error path no longer disables the pipe clock that qmp_combo_com_init() owns (double disable, or the clock switched off under a live DP PHY) |
| USB DT | 0067-0068 | the bottom USB-C port's QMP PHY gets vreg_l6b as its vdda-phy supply (listed for USB1 in the ACPI tables; before, the rail was off whenever the display was, so the port died after every sleep); the same correction for the top port's QMP PHY (vreg_l6d, as listed for USB0; it worked before only because the PCIe PHYs keep that rail on) |
| speakers | 0069 | soundwire-qcom: when the link to the speaker amplifiers does not come up again after a clock stop, it is restarted (up to three times) instead of being reported as working; before, opening the speakers again right after that failed and the sound server gave up on them (seen once) |
| video | 0051-0052 | iris: a stuck core no longer blocks system suspend; iris enabled in the DT |
| sleep / power | 0053-0061 | Ulf Hansson's CPU PM domain series (5, from linux-next, not changed here); interconnect keepalive for PCI0/SN4 (fixes a reset on wake from s2idle); genpd drops performance states in system suspend; Surface aggregator EC sleep notifications selectable (default 29); DT: vreg_l9d always on, CDSP off |
| cameras across sleep | 0062-0065 | camss: forget the VFE output buffers once returned (no double completion), stop the whole pipeline when a subdev fails to start or stop, only stop a stream at system suspend if it was started; ov5693: power the sensor off in system suspend. With them the front and rear cameras stream again after a lid sleep |

## Patches

"ours" = written for this project. Third-party patches keep their author, date, message and trailers as they
were taken, with one exception: 0018 (`spi-geni-qcom` QSPI 1-4-4) did not apply to v7.3 and was merged by hand.
Its message says what changed, in a `[adapted to v7.3: ...]` note followed by this project's `Signed-off-by:`.
All files were re-exported with `git format-patch` after applying them to v7.3, so their `index` and hunk-offset
lines differ from the originals.

| # | subject | author |
|---|---|---|
| 0001 | arm64: dts: qcom: sc8280xp-microsoft-arcata: set the Bluetooth BD address placeholder | ours |
| 0002 | arm64: dts: qcom: sc8280xp-microsoft-arcata: volume keys are not wakeup sources | ours |
| 0003 | rtc: pm8xxx: option to never write the UEFI RTC offset | ours |
| 0004 | Input: gpio-keys - do not arm wakeup for keys disabled through disabled_keys | ours |
| 0005 | Documentation: Correction in HID output_report callback description. | Jarrett Schultz |
| 0006 | HID: Add BUS_SPI support and define HID_SPI_DEVICE macro | Jarrett Schultz |
| 0007 | HID: spi-hid: add transport driver skeleton for HID over SPI bus | Angela Czubak |
| 0008 | HID: spi-hid: add spi-hid driver HID layer | Jingyuan Liang |
| 0009 | HID: spi-hid: add HID SPI protocol implementation | Jingyuan Liang |
| 0010 | HID: spi-hid: add spi_hid traces | Jingyuan Liang |
| 0011 | HID: spi-hid: add ACPI support for HID over SPI | Angela Czubak |
| 0012 | HID: spi-hid: add device tree support for HID over SPI | Jarrett Schultz |
| 0013 | dt-bindings: input: Document hid-over-spi DT schema | Jingyuan Liang |
| 0014 | HID: spi-hid: add power management implementation | Jingyuan Liang |
| 0015 | HID: spi-hid: add panel follower support | Jingyuan Liang |
| 0016 | HID: spi-hid: propagate reset assertion errors during initialization | Jizhou Tong |
| 0017 | HID: spi-hid: report a missing reset handshake on resume | Jizhou Tong |
| 0018 | spi: geni-qcom: Add QSPI 1-4-4 support | Dale Whinham (adapted to v7.3 here, see its message) |
| 0019 | dmaengine: qcom: gpi: Add QSPI protocol support | Dale Whinham |
| 0020 | HID: spi-hid: Use a single full duplex transfer | Dale Whinham |
| 0021 | HID: spi-hid: Add the device compatible to the SPI id table | Dale Whinham |
| 0022 | HID: spi-hid: Rebind the G6 digitizer after reset | Dale Whinham |
| 0023 | spi: geni-qcom: make QSPI 1-4-4 reads work on SC8280XP | ours |
| 0024 | arm64: dts: qcom: sc8280xp-microsoft-arcata: add the touch/pen digitizer | ours |
| 0025 | arm64: dts: qcom: sc8280xp-microsoft-arcata: describe the speakers | ours |
| 0026 | arm64: dts: qcom: sc8280xp-microsoft-arcata: front microphones | ours |
| 0027 | clk: qcom: dispcc-sc8280xp: restore the clock controller state after power collapse | ours |
| 0028 | drm/msm: skip the hardware part of a commit when the display does not power up | ours |
| 0029 | mfd: qcom-pm8008: allow boards without an interrupt | ours |
| 0030 | i2c: qcom-cci: initialise all masters' completions before the reset | ours |
| 0031 | clk: qcom: camcc-sc8280xp: keep titan_top_gdsc on | ours |
| 0032 | clk: qcom: camcc-sc8280xp: restore state after power collapse | ours |
| 0033 | media: i2c: ov13858: device tree support | ours |
| 0034 | media: i2c: ov13858: add HFLIP and VFLIP controls | ours |
| 0035 | media: i2c: ov13858: limit analogue gain to 15.5x (0x7c0) | ours |
| 0036 | media: i2c: ov13858: the analogue gain minimum is 1x (0x80) | ours |
| 0037 | media: i2c: ov5693: fix the horizontal flip polarity | ours |
| 0038 | media: i2c: ov5693: retry the chip ID read with a power cycle | ours |
| 0039 | media: qcom: camss: support two sensors on one CSIPHY (2+1 D-PHY combo) | ours |
| 0040 | media: qcom: camss: sync the CPU cache for DMABUF capture buffers at dequeue | ours |
| 0041 | media: qcom: camss: stop a running stream at system suspend | ours |
| 0042 | media: i2c: import the ST VD55G0 sensor driver (unmodified) | ours (ST's GPL-2.0 driver code, unchanged; its MODULE_AUTHORs and header stay) |
| 0043 | media: i2c: vd55g0: report I2C errors from vd55g0_poll_reg() | ours |
| 0044 | media: i2c: vd55g0: light an optional illuminator LED while streaming | ours |
| 0045 | media: i2c: vd55g0: system sleep support | ours |
| 0046 | media: i2c: vd55g0: register as a sensor subdev (privacy LED) | ours |
| 0047 | media: i2c: dw9719: optional vio supply | ours |
| 0048 | media: i2c: dw9719: power the motor only while a client positions the lens | ours |
| 0049 | arm64: dts: qcom: sc8280xp-microsoft-arcata: cameras | ours |
| 0050 | usb: dwc3: tell xhci-plat when the core was reinitialised on system resume | ours |
| 0051 | media: iris: do not let a stuck core block system suspend | ours |
| 0052 | arm64: dts: qcom: sc8280xp-microsoft-arcata: enable the iris video codec | ours |
| 0053 | pmdomain: core: Rename genpd_status_on() | Ulf Hansson |
| 0054 | pmdomain: core: Allow a non-CPU device in a CPU PM domain to do power on | Ulf Hansson |
| 0055 | pmdomain: core: Add a genpd config to support unknown initial status | Ulf Hansson |
| 0056 | cpuidle: psci: Initialize the PM domains in powered off state for OSI | Ulf Hansson |
| 0057 | cpuidle: psci: Move initialization a bit earlier in the boot sequence | Ulf Hansson |
| 0058 | interconnect: qcom: sc8280xp: keep PCI0 and SN4 alive | ours |
| 0059 | pmdomain: core: drop device performance states across system suspend | ours |
| 0060 | platform/surface: aggregator: make the system-suspend EC notifications selectable | ours |
| 0061 | arm64: dts: qcom: sc8280xp-microsoft-arcata: sleep fixes (vreg_l9d, CDSP) | ours |
| 0062 | media: qcom: camss: forget the VFE output buffers once they are returned | ours |
| 0063 | media: qcom: camss: stop the whole pipeline on stream errors | ours |
| 0064 | media: qcom: camss: only stop a started stream at system suspend | ours |
| 0065 | media: i2c: ov5693: power the sensor off in system suspend | ours |
| 0066 | phy: qcom: qmp-combo: do not disable the pipe clock twice | ours |
| 0067 | arm64: dts: qcom: sc8280xp-microsoft-arcata: fix the USB1 QMP PHY supply | ours |
| 0068 | arm64: dts: qcom: sc8280xp-microsoft-arcata: fix the USB0 QMP PHY supply | ours |
| 0069 | soundwire: qcom: retry when the link does not restart after a clock stop | ours |

Our patches carry `Assisted-by: Claude (Anthropic)` and a `Signed-off-by:` line (Developer Certificate of Origin).

## Bluetooth address

The WCN6855 Bluetooth controller on this tablet has no address of its own. Patch 0001 sets
`local-bd-address = [ 00 00 00 00 00 00 ];`, the usual placeholder that a boot loader can fill in. Nothing fills
it on this tablet, and the kernel ignores an all-zero address, so the controller would stay "unconfigured". The
image fills it in at boot with `config/bluetooth/arcata-bt-addr`: it writes the address into the installed DTB
files on the ESP with `fdtput` and, if the running device tree still has zeros, reboots once, after which the
kernel reads the address like any device-tree address. It uses `/etc/arcata/bdaddr` if you put an address there,
otherwise a stable address made from the machine id. A real address cannot go in a DT that every tablet shares:
two tablets would get the same one.

## Notes for upstreaming

Candidates that look ready to send, after review: 0028 (msm commit check), 0027 and 0032 (dispcc/camcc state
restore), 0050 (dwc3/xhci), 0004 (gpio-keys), 0051 (iris safety net), 0036 (ov13858 gain minimum), 0046 (vd55g0
privacy LED).

Known rough edges (they work here, but are not upstream quality yet):
- 0026: the dmic3/dmic4 pins, vreg_l12c always-on and the GPIO 97/98/106 hog are left from the microphone
  bring-up and are not known to be needed.
- 0031: titan_top_gdsc ALWAYS_ON applies to every SC8280XP; upstream needs a board opt-in or the real cause.
- 0038: the ov5693 retry path has never been exercised.
- 0004: unused since 0002 (the volume keys are no longer wakeup sources at all).
- 0047: the dongwoon,dw9719 DT binding does not list `vio-supply` yet (it has `additionalProperties: false`, so
  `dtbs_check` should flag 0049's node; not run here). 0049 also names the node `vcm@c`; the binding example uses
  `actuator@c`.
- 0048: mainline VCM drivers (dw9714, ak7375, dw9768) power up on open(); tracking the focus owner per process is a
  workaround for camera stacks that keep every subdev open. The proper fix may be in userspace (not holding idle lens
  subdevs open), or per-file-handle tracking in the subdev ioctl path.
- 0050: the "reinit failed" flag stays set for the whole boot; a passing reinit failure on a working port would
  turn the top port's fix off until a reboot (the warning names the controller). The cause on the bottom port is
  the PHY not locking after sleep, which this does not fix.
- 0023: the QSPI read fix applies to every QSPI controller in GPI mode, not only SC8280XP; upstream needs a
  per-SoC gate.
- 0060: the default (29) applies to every device the Surface aggregator binds to, also x86 Surfaces; upstream it
  should become a per-device quirk.

## How the series was made

The series is a curated, squashed form of the bring-up history (which is not published): experiments, debug
instrumentation and test-only knobs were removed, and every knob that stayed has its in-use value as the default.
`verify-public-series.sh` checks that the series applies to v7.3 and gives the expected source tree.
