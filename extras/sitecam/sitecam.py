#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# arcata SiteCam: a camera app for site photos on the Surface Pro 9 5G (arcata).
#
# - live preview (rear by default, flip to front)
# - shutter: switches to the sensor's full resolution, takes a burst, aligns the frames
#   (global shift, phase correlation) and averages them: noise drops ~sqrt(N)
# - saves JPEGs to ~/Pictures/SiteCam
#
# Needs the arcata libcamera build (python3-libcamera must load against it), GTK 4, numpy, Pillow.
# Only one program can use the cameras at a time (libcamera locks the camss pipeline): close the
# GNOME Camera app first, and SiteCam releases the camera when its window closes.

import fcntl
import glob
import mmap
import os
import struct
import sys
import threading
import time
from datetime import datetime

import numpy as np
from PIL import Image, ImageFilter

import gi
gi.require_version('Gtk', '4.0')
gi.require_version('Adw', '1')
gi.require_version('Graphene', '1.0')
from gi.repository import Adw, Gdk, Gio, GLib, Graphene, Gtk  # noqa: E402

import libcamera as lc  # noqa: E402

PREVIEW_SIZE = (1280, 960)        # 4:3 like the full sensor, cheap enough to show from Python
SAVE_DIR = os.path.expanduser('~/Pictures/SiteCam')
SETTLE_FRAMES = 4                 # frames dropped after switching to full resolution (AE settles)
# The rear lens's image circle does not reach the sensor corners (dark rounded corners at 4224x3136).
# Windows' largest 4:3 rear output is 3736x2802: keep that centre fraction, in the photo and the preview.
CROP = {'rear': (3736 / 4224, 2802 / 3136)}
FOCUS_BOX_PX = 60                 # on-screen focus marker size (the shutter is 44)


def centre_crop(img, frac):
    h, w = img.shape[:2]
    cw, ch = int(round(w * frac[0])) // 2 * 2, int(round(h * frac[1])) // 2 * 2
    x0, y0 = (w - cw) // 2, (h - ch) // 2
    return img[y0:y0 + ch, x0:x0 + cw], x0, y0


VIDIOC_S_CTRL = 0xc008561c        # _IOWR('V', 28, struct v4l2_control)
V4L2_CID_FOCUS_ABSOLUTE = 0x009a090a


class Lens:
    """The rear focus motor (DW9800 via the dw9719 driver), driven directly through its V4L2
    subdevice: libcamera's simple pipeline has no lens support. The driver (patch 0122) powers
    the motor on the first position > 0 and releases it at 0 or when this handle closes."""

    def __init__(self):
        self.fd = None
        self.pos = 0
        for name in glob.glob('/sys/class/video4linux/v4l-subdev*/name'):
            with open(name) as f:
                if f.read().startswith('dw9'):
                    self.fd = os.open('/dev/' + name.split('/')[-2], os.O_RDWR)
                    break

    RAMP_STEP = 8               # codes per step: each step is a small mechanical tap (audible
    RAMP_DELAY = 0.001          # at 24); 8 codes every 1 ms = a glide, 0 -> 1023 in ~130 ms

    def _write(self, pos):
        fcntl.ioctl(self.fd, VIDIOC_S_CTRL, struct.pack('Ii', V4L2_CID_FOCUS_ABSOLUTE, pos))

    def set(self, pos):
        if self.fd is None:
            return
        target = max(0, min(1023, int(pos)))
        cur = self.pos
        while abs(target - cur) > self.RAMP_STEP:
            cur += self.RAMP_STEP if target > cur else -self.RAMP_STEP
            self._write(cur)
            time.sleep(self.RAMP_DELAY)
        self._write(target)
        self.pos = target

    def close(self):
        if self.fd is None:
            return
        try:
            self.set(0)             # land the lens softly before the motor powers off
            time.sleep(0.02)
        finally:
            os.close(self.fd)       # closing also releases the motor in the driver (0122)
            self.fd = None


def sharpness(img, cx, cy, half_w=160, half_h=120):
    """Contrast-AF score of a region: 2x2 average + [1 2 1] blur (sensor noise down), then mean
    squared gradient normalised by brightness. Peaks where the region is in focus."""
    h, w = img.shape[:2]
    x0 = int(max(0, min(w - 2 * half_w, cx - half_w))) // 2 * 2
    y0 = int(max(0, min(h - 2 * half_h, cy - half_h))) // 2 * 2
    g = img[y0:y0 + 2 * half_h, x0:x0 + 2 * half_w].astype(np.float32).mean(axis=2)
    g = g.reshape(half_h, 2, half_w, 2).mean(axis=(1, 3))
    g = (g[:-2] + 2 * g[1:-1] + g[2:]) / 4
    g = (g[:, :-2] + 2 * g[:, 1:-1] + g[:, 2:]) / 4
    gx = g[1:-1, 2:] - g[1:-1, :-2]
    gy = g[2:, 1:-1] - g[:-2, 1:-1]
    return float((gx * gx + gy * gy).mean() / (g.mean() ** 2 + 1) * 1e4)


def square_thumb(pil_img, size=80):
    """Centre-square thumbnail (2x the 40 px button for HiDPI) as (w, h, RGB bytes)."""
    w, h = pil_img.size
    m = min(w, h)
    th = pil_img.crop(((w - m) // 2, (h - m) // 2, (w + m) // 2, (h + m) // 2)).resize((size, size))
    return size, size, th.convert('RGB').tobytes()


def latest_photo():
    try:
        files = [os.path.join(SAVE_DIR, f) for f in os.listdir(SAVE_DIR)
                 if f.lower().endswith(('.jpg', '.jpeg', '.png'))]
    except FileNotFoundError:
        return None
    return max(files, key=os.path.getmtime) if files else None


class FocusOverlay(Gtk.Widget):
    """Draws the autofocus corner brackets with GTK snapshots (no cairo / python3-gi-cairo needed).
    Geometry comes from the app: focus_geometry(w, h) -> (x0, y0, bw, bh, (r, g, b)) or None."""

    def __init__(self, app):
        super().__init__(can_target=False, hexpand=True, vexpand=True)
        self.app = app

    def do_snapshot(self, snap):
        g = self.app.focus_geometry(self.get_width(), self.get_height())
        if not g:
            return
        x0, y0, bw, bh, rgb = g
        L = min(bw, bh) * 0.3
        shadow, colour = Gdk.RGBA(), Gdk.RGBA()
        shadow.parse('rgba(0,0,0,0.5)')
        colour.red, colour.green, colour.blue, colour.alpha = rgb[0], rgb[1], rgb[2], 1.0
        for t, col, grow in ((4, shadow, 1), (2, colour, 0)):
            for (px, py, dx, dy) in ((x0, y0, 1, 1), (x0 + bw, y0, -1, 1), (x0, y0 + bh, 1, -1), (x0 + bw, y0 + bh, -1, -1)):
                hx = px if dx > 0 else px - L                          # horizontal arm
                vy = py if dy > 0 else py - L                          # vertical arm
                hy = py - t / 2
                vx = px - t / 2
                snap.append_color(col, Graphene.Rect().init(hx - grow, hy, L + 2 * grow, t))
                snap.append_color(col, Graphene.Rect().init(vx, vy - grow, t, L + 2 * grow))


def camera_label(cam):
    loc = cam.properties.get(lc.properties.Location)
    if loc == lc.properties.LocationEnum.Back:
        return 'rear'
    if loc == lc.properties.LocationEnum.Front:
        return 'front'
    return None                   # the IR camera (face login) has no location: not offered


class CameraSession:
    """One configured, streaming libcamera camera (format picked by libcamera, read back per frame).
    Runs on the GTK main thread only."""

    def __init__(self, cm, cam, size, nbuf, on_frame):
        self.cm, self.cam, self.on_frame = cm, cam, on_frame
        cfg = cam.generate_configuration([lc.StreamRole.Viewfinder])
        sc = cfg.at(0)
        # DRM BGR888 = bytes R, G, B in memory (what GTK's R8G8B8 and numpy RGB expect)
        sc.pixel_format = lc.PixelFormat('BGR888')
        sc.size = lc.Size(*size)
        sc.buffer_count = nbuf
        if cfg.validate() == lc.CameraConfiguration.Status.Invalid:
            raise RuntimeError('camera configuration invalid')
        # libcamera may pick another format for some sizes: byte order of R, G, B in memory
        self.fmt = str(sc.pixel_format)
        order = {'BGR888': (3, (0, 1, 2)), 'RGB888': (3, (2, 1, 0)),
                 'XBGR8888': (4, (0, 1, 2)), 'ABGR8888': (4, (0, 1, 2)),
                 'XRGB8888': (4, (2, 1, 0)), 'ARGB8888': (4, (2, 1, 0))}
        if self.fmt not in order:
            raise RuntimeError(f'unsupported pixel format {self.fmt}')
        self.bpp, self.chan = order[self.fmt]
        cam.configure(cfg)
        self.stream = sc.stream
        self.size = (sc.size.width, sc.size.height)
        self.stride = sc.stride
        self.alloc = lc.FrameBufferAllocator(cam)
        self.alloc.allocate(self.stream)
        self.maps = {}
        self.requests = []
        for buf in self.alloc.buffers(self.stream):
            plane = buf.planes[0]
            self.maps[id(buf)] = mmap.mmap(plane.fd, plane.offset + plane.length,
                                           mmap.MAP_SHARED, mmap.PROT_READ)
            req = cam.create_request()
            req.add_buffer(self.stream, buf)
            self.requests.append(req)
        self.running = True
        cam.start()
        for req in self.requests:
            cam.queue_request(req)

    def frame_array(self, req):
        """Copy the request's frame out as an (H, W, 3) uint8 RGB array."""
        buf = req.buffers[self.stream]
        plane = buf.planes[0]
        w, h = self.size
        m = self.maps[id(buf)]
        raw = np.frombuffer(m, dtype=np.uint8, count=self.stride * h, offset=plane.offset)
        px = raw.reshape(h, self.stride)[:, :w * self.bpp].reshape(h, w, self.bpp)
        return np.ascontiguousarray(px[:, :, list(self.chan)])

    def handle_ready(self):
        for req in self.cm.get_ready_requests():
            if req.status == lc.Request.Status.Complete and self.running:
                self.on_frame(self, req)
            if self.running:
                req.reuse()
                self.cam.queue_request(req)

    def stop(self):
        self.running = False
        self.cam.stop()
        self.cm.get_ready_requests()      # drain cancelled requests
        for m in self.maps.values():
            m.close()
        self.maps.clear()
        self.requests.clear()
        self.alloc = None


def align_and_average(frames):
    """Average a burst after removing the global shift between frames (phase correlation).
    frames: list of (H, W, 3) uint8. Returns uint8. Hand shake within a burst is mostly a
    translation of a few pixels; rotation/local motion are not handled (they soften, not ghost
    much, for the short bursts used here)."""
    ref = frames[0]
    h, w = ref.shape[:2]
    f = 4                                               # correlate on a 4x smaller grey image

    def small_grey(img):
        g = img[:h // f * f, :w // f * f].astype(np.float32).mean(axis=2)
        g = g.reshape(h // f, f, w // f, f).mean(axis=(1, 3))
        g -= g.mean()
        win = np.outer(np.hanning(g.shape[0]), np.hanning(g.shape[1]))
        return np.fft.rfft2(g * win)

    ref_f = small_grey(ref)
    acc = np.zeros((h, w, 3), np.float32)
    cnt = np.zeros((h, w, 1), np.float32)
    for img in frames:
        cross = ref_f * np.conj(small_grey(img))
        cross /= np.abs(cross) + 1e-6
        corr = np.fft.irfft2(cross)
        dy, dx = np.unravel_index(np.argmax(corr), corr.shape)
        sh, sw = corr.shape
        dy = (dy - sh if dy > sh // 2 else dy) * f
        dx = (dx - sw if dx > sw // 2 else dx) * f
        # place img shifted by (dy, dx) onto the reference grid
        ys, yd = (slice(0, h - dy), slice(dy, h)) if dy >= 0 else (slice(-dy, h), slice(0, h + dy))
        xs, xd = (slice(0, w - dx), slice(dx, w)) if dx >= 0 else (slice(-dx, w), slice(0, w + dx))
        acc[yd, xd] += img[ys, xs]
        cnt[yd, xd] += 1
    out = acc / np.maximum(cnt, 1)
    # crop the border that not every frame covered
    full = cnt[:, :, 0] >= len(frames)
    rows, cols = np.where(full.any(axis=1))[0], np.where(full.any(axis=0))[0]
    if len(rows) and len(cols):
        out = out[rows[0]:rows[-1] + 1, cols[0]:cols[-1] + 1]
    return np.clip(out + 0.5, 0, 255).astype(np.uint8)


def chroma_denoise(img, radius=7.0):
    """Blur only the colour (Cb/Cr) channels: removes the purple/green speckle of high-gain
    shots without softening edges, which live in brightness (Y)."""
    y, cb, cr = Image.fromarray(img).convert('YCbCr').split()
    cb = cb.filter(ImageFilter.GaussianBlur(radius))
    cr = cr.filter(ImageFilter.GaussianBlur(radius))
    return Image.merge('YCbCr', (y, cb, cr)).convert('RGB')


class SiteCam(Adw.Application):
    def __init__(self):
        super().__init__(application_id='ca.arcata.SiteCam')
        self.cm = None
        self.cams = []
        self.cam_index = 0
        self.session = None
        self.burst = 8
        self.capture = None             # list of frames while a burst is being taken
        self.busy = False
        self.cam = None
        self.sleep_fd = None            # logind delay inhibitor: we stop the camera before suspend
        self.lens = None
        self.af = None                  # autofocus sweep state while running

    # ---- UI ----
    CSS = b"""
    .sitecam-preview { background: black; }
    .sitecam-rail { margin: 12px 14px; }
    .sitecam-rail button { background: alpha(black, 0.35); color: white; box-shadow: none; }
    .sitecam-rail button:hover { background: alpha(black, 0.5); }
    .sitecam-rail button:checked { background: alpha(white, 0.85); color: black; }
    .sitecam-rail button.circular { min-width: 36px; min-height: 36px; padding: 0; }
    .sitecam-burst button { min-width: 36px; min-height: 26px; padding: 0 4px; font-size: 0.85em; font-weight: bold; }
    .sitecam-shutter, .sitecam-rail .sitecam-shutter { min-width: 44px; min-height: 44px; padding: 0;
                       border-radius: 9999px; background: white; box-shadow: 0 0 0 3px alpha(white, 0.55); }
    .sitecam-rail .sitecam-shutter:hover { background: #ececec; }
    .sitecam-rail .sitecam-shutter:active { background: #c8c8c8; }
    .sitecam-rail .sitecam-shutter:disabled { background: alpha(white, 0.35); }
    .sitecam-thumb, .sitecam-rail .sitecam-thumb { min-width: 40px; min-height: 40px; padding: 0;
                       border-radius: 8px; background: alpha(black, 0.35); }
    headerbar.sitecam-header { background: transparent; box-shadow: none; color: white; }
    """

    def do_activate(self):
        css = Gtk.CssProvider()
        css.load_from_data(self.CSS)
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css,
                                                  Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.win = Adw.ApplicationWindow(application=self, title='SiteCam')
        self.win.set_default_size(1280, 860)
        self.win.connect('close-request', self.on_close)

        # preview: fills the whole window (cropped to fit); taps focus
        self.picture = Gtk.Picture(content_fit=Gtk.ContentFit.COVER, hexpand=True, vexpand=True,
                                   css_classes=['sitecam-preview'])
        tap = Gtk.GestureClick()
        tap.connect('pressed', self.on_tap)
        self.picture.add_controller(tap)
        self.status = Gtk.Label(halign=Gtk.Align.CENTER, valign=Gtk.Align.START, margin_top=48,
                                css_classes=['osd', 'title-4'], visible=False)
        overlay = Gtk.Overlay(child=self.picture)
        overlay.add_overlay(self.status)
        self.focus_area = FocusOverlay(self)
        overlay.add_overlay(self.focus_area)
        self.focus_box = None           # (cx, cy, state) in uncropped preview coordinates

        # controls float over the preview on the right (tablet grip: under the right thumb)
        rail = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14, css_classes=['sitecam-rail'],
                       halign=Gtk.Align.END, valign=Gtk.Align.FILL, margin_top=40)
        self.flip_btn = Gtk.Button(icon_name='camera-switch-symbolic', tooltip_text='Switch camera',
                                   css_classes=['circular'], halign=Gtk.Align.CENTER)
        self.flip_btn.connect('clicked', self.on_flip)
        rail.append(self.flip_btn)

        burst_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, css_classes=['linked', 'sitecam-burst'],
                            halign=Gtk.Align.CENTER)
        first = None
        for n in (1, 4, 8):
            b = Gtk.ToggleButton(label=f'{n}x', tooltip_text=f'Burst of {n} frames (more = less noise, hold still)')
            if first:
                b.set_group(first)
            else:
                first = b
            b.set_active(n == self.burst)
            b.connect('toggled', lambda btn, n=n: btn.get_active() and setattr(self, 'burst', n))
            burst_box.append(b)
        rail.append(burst_box)

        rail.append(Gtk.Box(vexpand=True))
        self.shutter = Gtk.Button(css_classes=['sitecam-shutter'], halign=Gtk.Align.CENTER,
                                  tooltip_text='Capture')
        self.shutter.connect('clicked', self.on_shutter)
        rail.append(self.shutter)
        rail.append(Gtk.Box(vexpand=True))

        self.thumb_img = Gtk.Image(pixel_size=40, icon_name='image-x-generic-symbolic')
        self.thumb = Gtk.Button(child=self.thumb_img, css_classes=['sitecam-thumb'], halign=Gtk.Align.CENTER,
                                tooltip_text='Photos', sensitive=False)
        self.thumb.connect('clicked', self.on_thumb)
        rail.append(self.thumb)
        self.last_path = None
        threading.Thread(target=self.load_latest_thumb, daemon=True).start()
        overlay.add_overlay(rail)

        header = Adw.HeaderBar(show_title=False, css_classes=['sitecam-header'])
        view = Adw.ToolbarView(content=overlay, extend_content_to_top_edge=True)
        view.add_top_bar(header)
        self.win.set_content(view)
        self.win.present()

        try:
            self.cm = lc.CameraManager.singleton()
        except Exception as e:
            self.show_status(f'libcamera: {e}')
            return
        self.cams = [c for c in self.cm.cameras if camera_label(c)]
        self.cams.sort(key=lambda c: camera_label(c) != 'rear')
        if not self.cams:
            self.show_status('No camera found')
            return
        GLib.io_add_watch(self.cm.event_fd, GLib.PRIORITY_DEFAULT, GLib.IO_IN, self.on_event)
        self.setup_sleep_handling()
        self.open_camera()

    # ---- system sleep ----
    # A camera left streaming across a suspend is stopped by the kernel (camss, patch 0041), but the
    # app keeps going, the restart after resume wedges the VFE until reboot and blocks every camera
    # (Howdy too), and the sleep did not collapse CX. So: stop and release the camera
    # before logind suspends, reopen after resume.
    def setup_sleep_handling(self):
        try:
            self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        except Exception as e:
            print(f'sitecam: no system bus, sleep handling off: {e}', file=sys.stderr)
            return
        self.bus.signal_subscribe('org.freedesktop.login1', 'org.freedesktop.login1.Manager',
                                  'PrepareForSleep', '/org/freedesktop/login1', None,
                                  Gio.DBusSignalFlags.NONE, self.on_prepare_for_sleep)
        self.take_sleep_inhibitor()

    def take_sleep_inhibitor(self):
        if self.sleep_fd is not None or not getattr(self, 'bus', None):
            return
        try:
            res, fds = self.bus.call_with_unix_fd_list_sync(
                'org.freedesktop.login1', '/org/freedesktop/login1', 'org.freedesktop.login1.Manager',
                'Inhibit', GLib.Variant('(ssss)', ('sleep', 'SiteCam', 'Release the camera before suspend', 'delay')),
                GLib.VariantType('(h)'), Gio.DBusCallFlags.NONE, -1, None, None)
            self.sleep_fd = fds.get(res.unpack()[0])
        except Exception as e:
            print(f'sitecam: sleep inhibitor failed: {e}', file=sys.stderr)

    def release_sleep_inhibitor(self):
        if self.sleep_fd is not None:
            os.close(self.sleep_fd)
            self.sleep_fd = None

    def on_prepare_for_sleep(self, conn, sender, path, iface, signal, params):
        going_to_sleep = params.unpack()[0]
        if going_to_sleep:
            self.capture = None             # abandon a burst in progress
            self.close_camera()
            self.release_sleep_inhibitor()  # now logind may suspend
        else:
            self.take_sleep_inhibitor()
            self.busy = False
            self.shutter.set_sensitive(True)
            self.flip_btn.set_sensitive(True)
            # give the camera stack a moment after resume before streaming again
            GLib.timeout_add(1500, lambda: (self.cam is None and self.open_camera(), False)[1])

    def show_status(self, text, timeout=0):
        self.status.set_label(text)
        self.status.set_visible(bool(text))
        if timeout:
            GLib.timeout_add_seconds(timeout, lambda: (self.status.set_visible(False), False)[1])

    # ---- camera ----
    def open_camera(self):
        cam = self.cams[self.cam_index]
        try:
            cam.acquire()
        except Exception:
            self.show_status('Camera busy - close the other camera app')
            return
        self.cam = cam
        if camera_label(cam) == 'rear':
            try:
                self.lens = Lens()
                if self.lens.fd is None:
                    self.lens = None
            except OSError as e:
                print(f'sitecam: no lens control: {e}', file=sys.stderr)
                self.lens = None
        try:
            self.start_preview()
        except Exception as e:                  # never keep the camera acquired without a session
            print(f'sitecam: preview failed: {e}', file=sys.stderr)
            self.close_camera()
            self.show_status(f'Camera error: {e}')
            return
        if self.lens:
            GLib.timeout_add(1200, lambda: (self.start_af(PREVIEW_SIZE[0] / 2, PREVIEW_SIZE[1] / 2), False)[1])
        self.win.set_title(f'SiteCam - {camera_label(cam)}')

    def start_preview(self):
        self.session = CameraSession(self.cm, self.cam, PREVIEW_SIZE, 4, self.on_preview_frame)

    def close_camera(self):
        # Every step runs even if an earlier one fails: a camera left streaming or a lens/inhibitor
        # left held across a suspend is the path that wedged the camera pipeline.
        self.af = None
        if getattr(self, 'focus_area', None):
            self.focus_box = None
            self.focus_area.queue_draw()
        lens, session, cam = self.lens, self.session, getattr(self, 'cam', None)
        self.lens = self.session = self.cam = None
        for step in (lens and lens.close, session and session.stop, cam and cam.release):
            if step:
                try:
                    step()
                except Exception as e:
                    print(f'sitecam: close step failed: {e}', file=sys.stderr)
        if lens and lens.fd is not None:          # close() failed before releasing the fd
            try:
                os.close(lens.fd)
            except OSError:
                pass
            lens.fd = None

    def on_event(self, *_):
        if self.session:
            self.session.handle_ready()
        else:
            self.cm.get_ready_requests()
        return True

    def on_preview_frame(self, session, req):
        if self.capture is not None:
            return
        img = session.frame_array(req)
        if self.af:
            self.af_step(img)
        frac = CROP.get(camera_label(self.cam) or '')
        self.view_off = (0, 0)
        if frac:
            img, x0, y0 = centre_crop(img, frac)
            img = np.ascontiguousarray(img)
            self.view_off = (x0, y0)
        h, w = img.shape[:2]
        self.view_size = (w, h)
        tex = Gdk.MemoryTexture.new(w, h, Gdk.MemoryFormat.R8G8B8, GLib.Bytes.new(img.tobytes()), w * 3)
        self.picture.set_paintable(tex)

    def on_flip(self, *_):
        if self.busy or len(self.cams) < 2:
            return
        self.close_camera()
        self.cam_index = (self.cam_index + 1) % len(self.cams)
        self.open_camera()

    def on_tap(self, gesture, n, x, y):
        if not self.lens:
            self.show_status('No focus control on this camera', 2)
            return
        if self.busy:
            return
        # widget coordinates -> preview image coordinates
        pw, ph = self.picture.get_width(), self.picture.get_height()
        iw, ih = getattr(self, 'view_size', PREVIEW_SIZE)
        scale = max(pw / iw, ph / ih)      # ContentFit.COVER: the image overflows, centred
        ix = (x - (pw - iw * scale) / 2) / scale
        iy = (y - (ph - ih * scale) / 2) / scale
        if 0 <= ix < iw and 0 <= iy < ih:
            ox, oy = getattr(self, 'view_off', (0, 0))
            self.start_af(ix + ox, iy + oy)       # AF scores the uncropped preview frame

    # ---- autofocus (contrast, two-pass sweep) ----
    AF_SETTLE = 2                   # frames dropped after each lens move (motor + exposure pipeline)

    def start_af(self, cx, cy):
        if not self.lens or not self.session or self.capture is not None:
            return
        coarse = list(range(0, 1024, 128)) + [1023]
        if self.lens.pos > 511:         # start at the nearer end: no long trip before the sweep
            coarse.reverse()
        self.af = {'cx': cx, 'cy': cy, 'todo': coarse, 'scores': {}, 'phase': 'coarse',
                   'skip': self.AF_SETTLE}
        self.lens.set(coarse[0])
        self.set_focus_box(cx, cy, 'busy')
        self.show_status('Focusing...')

    def af_step(self, img):
        af = self.af
        if af['skip'] > 0:
            af['skip'] -= 1
            return
        af['scores'][self.lens.pos] = sharpness(img, af['cx'], af['cy'])
        af['todo'].pop(0)
        if not af['todo']:
            best = max(af['scores'], key=af['scores'].get)
            if af['phase'] == 'coarse':
                af['phase'] = 'fine'
                fine = [p for p in range(best - 64, best + 65, 16) if 0 <= p <= 1023 and p not in af['scores']]
                # walk the fine points from the end nearest the lens (it sits at the coarse end)
                af['todo'] = sorted(fine, key=lambda p: p if self.lens.pos < best else -p)
            if not af['todo']:
                best = max(af['scores'], key=af['scores'].get)
                self.lens.set(best)
                scores = af['scores']
                peak, low = scores[best], min(scores.values())
                # a flat curve (blank wall, darkness) means no reliable focus: show it amber
                self.set_focus_box(af['cx'], af['cy'], 'ok' if peak > 1.3 * low else 'weak')
                self.af = None
                self.show_status('', 0)
                return
        self.lens.set(af['todo'][0])
        af['skip'] = self.AF_SETTLE

    # ---- capture ----
    def on_shutter(self, *_):
        if self.busy or not self.session:
            return
        self.af = None
        self.busy = True
        self.focus_area.queue_draw()            # hide the focus box while capturing
        self.shutter.set_sensitive(False)
        self.flip_btn.set_sensitive(False)
        self.show_status(f'Hold still... ({self.burst} frame{"s" if self.burst > 1 else ""})')
        self.session.stop()
        full = self.full_size()
        self.capture = []
        self.capture_label = camera_label(self.cam) or 'cam'
        frac = CROP.get(self.capture_label)
        self.capture_crop = (int(round(full[0] * frac[0])) // 2 * 2, int(round(full[1] * frac[1])) // 2 * 2) if frac else None
        self.skip = SETTLE_FRAMES
        self.session = CameraSession(self.cm, self.cam, full, 4, self.on_capture_frame)

    def full_size(self):
        size = self.cam.properties.get(lc.properties.PixelArraySize)
        w, h = (size.width, size.height) if size else (4224, 3136)
        return (w // 8 * 8, h // 2 * 2)

    def on_capture_frame(self, session, req):
        if self.capture is None:
            return
        if self.skip > 0:
            self.skip -= 1
            return
        self.capture.append(session.frame_array(req))
        if len(self.capture) < self.burst:
            return
        frames, self.capture = self.capture, None
        session.running = False
        GLib.idle_add(self.after_capture, frames)

    def after_capture(self, frames):
        if not self.session or not self.cam:      # the system went to sleep meanwhile
            return False
        self.session.stop()
        self.start_preview()
        self.show_status('Saving...')
        threading.Thread(target=self.merge_and_save, args=(frames,), daemon=True).start()
        return False

    def merge_and_save(self, frames):
        t0 = time.time()
        try:
            img = frames[0] if len(frames) == 1 else align_and_average(frames)
            if self.capture_crop:
                cw = min(img.shape[1], self.capture_crop[0])
                ch = min(img.shape[0], self.capture_crop[1])
                x0, y0 = (img.shape[1] - cw) // 2, (img.shape[0] - ch) // 2
                img = np.ascontiguousarray(img[y0:y0 + ch, x0:x0 + cw])
            os.makedirs(SAVE_DIR, exist_ok=True)
            name = datetime.now().strftime('SiteCam %Y-%m-%d %H-%M-%S') + f' {self.capture_label}.jpg'
            path = os.path.join(SAVE_DIR, name)
            final = chroma_denoise(img)
            final.save(path, quality=93, subsampling=0)
            self.last_thumb = square_thumb(final)
            msg = f'Saved {img.shape[1]}x{img.shape[0]} ({len(frames)} frames, {time.time() - t0:.1f} s)'
            self.last_path = path
        except Exception as e:
            msg = f'Save failed: {e}'
        GLib.idle_add(self.capture_done, msg)

    def capture_done(self, msg):
        if getattr(self, 'last_thumb', None):
            self.set_thumb(self.last_thumb)
            self.last_thumb = None
        self.busy = False
        self.shutter.set_sensitive(True)
        self.flip_btn.set_sensitive(True)
        self.focus_area.queue_draw()
        self.show_status(msg, 3)
        return False

    def set_thumb(self, thumb):
        w, h, data = thumb
        self.thumb_img.set_from_paintable(Gdk.MemoryTexture.new(w, h, Gdk.MemoryFormat.R8G8B8,
                                                                GLib.Bytes.new(data), w * 3))
        self.thumb.set_sensitive(True)

    def load_latest_thumb(self):
        path = latest_photo()
        if not path:
            return
        try:
            im = Image.open(path)
            im.draft('RGB', (320, 320))          # fast JPEG decode at reduced size
            thumb = square_thumb(im)
        except Exception:
            return

        def apply():
            if not self.last_path:             # a capture in this session wins
                self.last_path = path
                self.set_thumb(thumb)
            return False
        GLib.idle_add(apply)

    def on_thumb(self, *_):
        # open the newest photo in the image viewer: it browses the whole folder from there
        path = latest_photo() or self.last_path
        if path:
            Gtk.FileLauncher.new(Gio.File.new_for_path(path)).launch(self.win, None, None, None)

    # ---- focus box ----
    def focus_geometry(self, pw, ph):
        if not self.focus_box or self.busy:
            return None
        cx, cy, state = self.focus_box
        iw, ih = getattr(self, 'view_size', PREVIEW_SIZE)
        ox, oy = getattr(self, 'view_off', (0, 0))
        scale = max(pw / iw, ph / ih)
        x = (cx - ox) * scale + (pw - iw * scale) / 2
        y = (cy - oy) * scale + (ph - ih * scale) / 2
        bw = bh = FOCUS_BOX_PX      # a marker; sharpness() still measures a larger area around it
        rgb = {'busy': (1, 1, 1), 'ok': (0.35, 0.9, 0.35), 'weak': (1, 0.8, 0.2)}[state]
        return x - bw / 2, y - bh / 2, bw, bh, rgb

    def set_focus_box(self, cx, cy, state):
        self.focus_box = (cx, cy, state)
        self.focus_area.queue_draw()

    def on_close(self, *_):
        try:
            self.close_camera()
        finally:
            self.release_sleep_inhibitor()
        return False


if __name__ == '__main__':
    sys.exit(SiteCam().run(sys.argv))
