# Known issues

Current issues, as seen on the test tablet. Most of them are being worked on; none has a date promised.

## Stability

- **Occasional reset (or, rarely, a hang) around sleep.** The tablet has sometimes restarted while going to sleep or shortly after
  waking up (a few times over several weeks of daily use). The cause is not known yet. No crash log survives:
  the firmware clears memory on the restart. Save your work before closing the lid.
  Rarely the tablet does not wake at all: the screen stays dark and nothing restarts; hold Power to switch it off.
  This was seen once, on a stick boot that had touch-controller timeouts (`spi_hid ... -110` in `dmesg`) earlier in
  the same boot. Still under investigation.
- **Bottom USB-C port stops working after the first sleep** of each boot, until the next reboot. A fix (the port's
  PHY supply in the device tree) works on the test tablet and is being checked before it goes into the series. Use the top port
  for devices you need after a sleep. The cause is the port's USB PHY, which does not lock again after the sleep
  (`phy initialization timed-out` in the kernel log); that is not fixed in this series yet. What is fixed: the kernel no longer tries
  to reset the dead port's controller on later wakes. That reset never finished, and it made every later suspend
  fail once and retry (about a second; one of the resets above happened on that path). Now the kernel logs
  `core reinit failed on resume (-110), not resetting the xHC from now on` once for the bottom port's controller
  (`a800000.usb`) and leaves it alone; later sleeps go through at the first attempt. If that line ever names the
  top port's controller (`a600000.usb`), please report it: the top port then needs a reboot to work after sleep.
- **A camera app left open across a sleep:** patches 0062-0065 (and libcamera patch 0003) make the front and rear
  cameras stream again after a lid sleep; tested on a few sleeps so far. Before them, an app that restarted the
  stream right after the wake could leave all cameras stuck until a reboot. If that still happens, please report
  it, and close camera apps before closing the lid in the meantime.
- **Speakers went silent once while awake** (the audio link to the amplifiers did not come back from power saving).
  Restarting the audio services brought them back:
  `systemctl --user restart wireplumber pipewire pipewire-pulse`

## Sleep and battery

- Asleep overnight, Linux uses about 160-250 mW. Windows uses about 170 mW with Wi-Fi on and the Type Cover attached,
  and about 90 mW in airplane mode with the cover detached. Linux stays near 190 mW there: it does not reach that
  lowest floor yet.
- An open audio stream (a browser tab playing, an open Sound settings page) would keep the audio DSP awake. The
  image closes open streams before sleep (`arcata-audio-sleep`), which adds about 6 seconds to going to sleep when
  something was playing.
- **No charge limit from Linux.** The battery firmware does not accept a charge limit from Linux. The Surface UEFI
  "battery limit" setting (fixed at 50 %) works, as it is enforced by the firmware.
- A sleep starts with a short guard: if the tablet woke up less than 30 seconds ago, it waits before sleeping
  again (a quick re-suspend once reset the tablet).

## 5G modem (off by default)

The 5G modem's driver does not suspend cleanly and blocks deep sleep, so the image turns it off
(`blacklist mhi_pci_generic` in `/etc/modprobe.d/arcata-sleep.conf`). It has not been tested with a working SIM.
To try it:

```bash
sudo sed -i '/^blacklist mhi_pci_generic$/d' /etc/modprobe.d/arcata-sleep.conf
sudo update-initramfs -u -k 7.3.0-arcata     # the file is also in the initramfs
sudo reboot
```

You may need ModemManager (`sudo apt install modemmanager`) for GNOME to see the modem. With the modem on, the tablet
does not reach deep sleep, so the battery drains much faster when the lid is closed. To undo, put the line back and
run the same `update-initramfs` command.

## Wi-Fi

- The Wi-Fi works with the generic calibration file from linux-firmware, which does not suit this tablet: receive
  is slow and 5 GHz signals are weak. Using the tablet's own calibration from Windows (together with a newer
  firmware from linux-firmware) made it much faster on the test tablet (5 GHz connects, receive rates many times
  higher), but this step is manual and not in the image yet.
- Without a time zone with a country (e.g. `Etc/UTC`), no Wi-Fi country is set and 5 GHz is limited. The first boot
  asks for the time zone; you can also set the country later with `/etc/modprobe.d/arcata-wifi.conf`
  (`options cfg80211 ieee80211_regdom=XX`).

## Bluetooth

- The Bluetooth chip has no address of its own. The image writes one into the device tree on the ESP
  (`arcata-bt-addr`, see INSTALL.md section 5); the first boot restarts once for it. If Bluetooth shows no adapter, run `sudo systemctl status arcata-bt-addr` and
  `sudo journalctl -b -u arcata-bt-addr`: they say what went wrong (include their output if you open an issue).
- After sleep, Bluetooth devices do not reconnect by themselves (the links are dropped when the tablet suspends).
  Reconnect from the device, from the Bluetooth settings, or with `bluetoothctl connect <address>`.

## Cameras

- The cameras use libcamera's software image processing (the hardware ISP is not used). Pictures are noisier and
  less accurate than in Windows, especially the rear camera in low light. Colours use correction matrices derived
  from the Windows tuning data.
- **Rear autofocus:** the focus motor (DW9800, `dw9719` driver) works and is exposed as a V4L2 subdevice with
  `focus_absolute` (0-1023). libcamera's software image processing has no autofocus, so camera apps built on it
  (GNOME Camera, browsers) keep a fixed focus. The SiteCam extra (`extras/sitecam/`) does contrast autofocus and
  tap-to-focus. The motor is powered only while an app holds a focus position, and released at position 0 or when
  that app closes the device.
- **Indicator LEDs:** as on Windows, the white LED next to the front camera lights for the front and the IR camera
  (also during a Howdy face scan; the IR light itself is invisible), the one next to the rear camera for the rear
  camera.
- Camera numbers in libcamera can change between boots (front and rear swap places).

## Audio

- No speaker protection on Linux yet, so the volume is capped below what the speakers could do. The default output
  "Speaker (tuned)" makes it louder in a safe way (bass cut and a limiter).

## Video

- Hardware video decoding works for GStreamer-based players. Firefox finds the decoder but falls back to software
  decoding for H.264 (a timestamp problem in its decoder path). For lighter software decoding in Firefox, you can
  set `media.av1.enabled` to `false` in `about:config` (YouTube then sends VP9).

## Other

- **Clock:** Linux reads the hardware clock but never writes it (Windows owns it). The clock is corrected by
  network time once online; `hwclock` or `timedatectl set-time` cannot set the hardware clock.
- **Secure Boot must be off**: the kernel is not signed.
- **UEFI variables are read-only from Linux** on purpose (protects Windows and the firmware). Boot entries are made
  from Windows (INSTALL.md section 6).
- **USB-C right after boot:** while the audio/battery DSP starts, the USB-C ports switch from USB 2 to USB 3, which
  briefly resets connected devices. The boot waits for the USB stick to come back.
