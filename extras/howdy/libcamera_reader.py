# SPDX-License-Identifier: MIT
# A recorder for Howdy (https://github.com/boltgolt/howdy; MIT License, Copyright (c) 2018 boltgolt), added to
# Howdy's src/recorders/ by howdy-libcamera.patch and offered under Howdy's licence (the MIT text in LICENSES/MIT.txt).
# Howdy recorder plugin: read frames from a camera that only libcamera can drive (arcata: the ST VD55G0 IR
# camera behind Qualcomm CAMSS; it is not a plain V4L2 webcam, so Howdy's opencv/ffmpeg/pyv4l2 readers cannot
# open it). Looks like the small part of cv2.VideoCapture that Howdy uses: grab/read/set/get/release.
#
# config.ini [video]:
#   recording_plugin = libcamera
#   device_path = /sys/firmware/devicetree/base/soc@0/cci@ac4c000/i2c-bus@1/camera@60
# device_path is the camera's device-tree node. It only exists when the device tree has the IR camera, so
# Howdy's own "camera not found" check (exit 14 -> PAM falls back to the password) covers a missing camera.
# The libcamera camera id is that path without the /sys/firmware/devicetree prefix.
#
# Frames: 644x604 8-bit grey (R8), rows 0-7 are sensor status lines and are dropped, as are the first frames
# after the stream starts (SKIP_FRAMES). The IR illuminator is lit by the vd55g0 kernel driver while the camera
# streams; nothing to do here.

import fcntl
import glob
import mmap
import os
import selectors
import struct
import sys
import time

import numpy
from cv2 import cvtColor, COLOR_GRAY2BGR, CAP_PROP_FRAME_WIDTH, CAP_PROP_FRAME_HEIGHT

# libcamera logs every sensor quirk to stderr (file descriptor 2) while it enumerates the cameras - dozens of
# lines in front of the sudo prompt. Its LIBCAMERA_LOG_LEVELS variable is ignored under sudo/PAM (secure
# execution) and the Python binding's log_set_level does not cover it, so point fd 2 at /dev/null and keep
# Python's own stderr (tracebacks, warnings) on the original descriptor.
_orig_stderr = os.dup(2)
_devnull = os.open(os.devnull, os.O_WRONLY)
os.dup2(_devnull, 2)
os.close(_devnull)
sys.stderr = os.fdopen(_orig_stderr, "w", buffering=1)

import libcamera  # noqa: E402

DT_PREFIX = "/sys/firmware/devicetree"
WIDTH, HEIGHT, SKIP_ROWS = 644, 604, 8
# Frames to drop after the stream starts: the sensor's auto exposure and the illuminator are still settling.
# Measured: after a cold sensor start frames 0-3 are 10-40 % darker than the settled image, after a warm
# start only frame 0. 4 frames = 70 ms.
SKIP_FRAMES = 4
# How long to wait for one frame before giving up (the sensor needs a few hundred ms to boot)
FRAME_TIMEOUT = 3.0
# Exposure compensation for the sensor's own auto exposure, as the index of its auto_exposure_bias menu
# (6 = 0 EV, 5 = -0.5 EV, 4 = -1 EV ...). The auto exposure aims at a whole-frame average; with a dark background
# (at a desk indoors) it overexposes the face: at 0 EV the match distance was 0.35-0.38 (limit 0.35),
# at -0.5 EV 0.22-0.27, at -1 EV and below 0.31-0.34.
AE_BIAS_INDEX = 5
# linux/videodev2.h: VIDIOC_S_CTRL = _IOWR('V', 28, struct v4l2_control { __u32 id; __s32 value; })
VIDIOC_S_CTRL = 0xC008561C
V4L2_CID_AUTO_EXPOSURE_BIAS = 0x009A0913
# linux/dma-buf.h: DMA_BUF_IOCTL_SYNC = _IOW('b', 0, struct dma_buf_sync { __u64 flags; })
DMA_BUF_IOCTL_SYNC = 0x40086200
DMA_BUF_SYNC_READ, DMA_BUF_SYNC_START, DMA_BUF_SYNC_END = 1, 0, 4


class libcamera_reader:
	def __init__(self, device_path):
		self.cam = None
		self.started = False
		self.maps = {}
		self.width, self.height = WIDTH, HEIGHT - SKIP_ROWS

		cam_id = device_path[len(DT_PREFIX):] if device_path.startswith(DT_PREFIX) else device_path
		self.cm = libcamera.CameraManager.singleton()
		for cam in self.cm.cameras:
			if cam.id == cam_id:
				self.cam = cam
		if self.cam is None:
			print("libcamera has no camera '%s'" % cam_id)
			sys.exit(14)

		try:
			self.cam.acquire()
			cfg = self.cam.generate_configuration([libcamera.StreamRole.Raw])
			sc = cfg.at(0)
			sc.pixel_format = libcamera.PixelFormat("R8")
			sc.size = libcamera.Size(WIDTH, HEIGHT)
			cfg.validate()
			if str(sc.pixel_format) != "R8" or sc.size.width != WIDTH or sc.size.height != HEIGHT:
				raise RuntimeError("camera offers %s %s, wanted R8 %dx%d" % (sc.pixel_format, sc.size, WIDTH, HEIGHT))
			self.cam.configure(cfg)
			self.stream = sc.stream
			self.stride = sc.stride

			self.allocator = libcamera.FrameBufferAllocator(self.cam)
			if self.allocator.allocate(self.stream) < 0:
				raise RuntimeError("buffer allocation failed")
			self.requests = []
			for buf in self.allocator.buffers(self.stream):
				req = self.cam.create_request()
				req.add_buffer(self.stream, buf)
				self.requests.append(req)

			self.sel = selectors.DefaultSelector()
			self.sel.register(self.cm.event_fd, selectors.EVENT_READ)
			self.cam.start()
			self.started = True
			self._set_ae_bias()
			for req in self.requests:
				self.cam.queue_request(req)
		except Exception as err:
			print("libcamera reader: %s" % err)
			self.release()
			sys.exit(14)

	def _set_ae_bias(self):
		"""
		Apply AE_BIAS_INDEX. The vd55g0 driver only sends the value to the sensor while it is streaming (a value
		set earlier is stored but never written), and the control framework skips a value that did not change, so
		this is done after the stream has started and through a different value first. The sensor starts each
		stream at its default target and then takes about 0.7 s (40 frames) to come down to the new one; frames
		from that time are handed out as usual, Howdy simply keeps trying until one matches. Failure is not fatal:
		the stream then runs at the sensor's default exposure target.
		"""
		try:
			for name in glob.glob("/sys/class/video4linux/v4l-subdev*/name"):
				with open(name) as f:
					if not f.read().startswith("vd55g0"):
						continue
				with open("/dev/" + name.split("/")[-2], "rb+", buffering=0) as sd:
					for value in (AE_BIAS_INDEX - 1, AE_BIAS_INDEX):
						fcntl.ioctl(sd, VIDIOC_S_CTRL, struct.pack("Ii", V4L2_CID_AUTO_EXPOSURE_BIAS, value))
				return
		except OSError as err:
			print("libcamera reader: exposure compensation not set (%s)" % err)

	def set(self, prop, setting):
		""" Frame size and exposure are fixed (the sensor runs its own auto exposure) """
		return False

	def get(self, prop):
		if prop == CAP_PROP_FRAME_WIDTH:
			return self.width
		if prop == CAP_PROP_FRAME_HEIGHT:
			return self.height
		return 0

	def _frame(self, req):
		""" Copy the image out of a completed request's buffer """
		buf = req.buffers[self.stream]
		plane = buf.planes[0]
		if plane.fd not in self.maps:
			self.maps[plane.fd] = mmap.mmap(plane.fd, plane.length, mmap.MAP_SHARED, mmap.PROT_READ)
		# The capture buffers are cached pages written by the hardware: tell the kernel we are about to read
		# them, or stale cache contents can show up (kernels without the CAMSS dequeue sync).
		try:
			fcntl.ioctl(plane.fd, DMA_BUF_IOCTL_SYNC, struct.pack("Q", DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ))
			synced = True
		except OSError:
			synced = False
		raw = numpy.frombuffer(self.maps[plane.fd], numpy.uint8, self.stride * HEIGHT, plane.offset)
		img = raw.reshape(HEIGHT, self.stride)[SKIP_ROWS:, :WIDTH].copy()
		if synced:
			fcntl.ioctl(plane.fd, DMA_BUF_IOCTL_SYNC, struct.pack("Q", DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ))
		return img

	def read(self):
		""" Return (ok, BGR frame) for the newest completed frame, waiting for one if needed """
		if not self.started:
			return False, None
		deadline = time.monotonic() + FRAME_TIMEOUT
		img = None
		while img is None:
			left = deadline - time.monotonic()
			if left <= 0 or not self.sel.select(left):
				return False, None
			ready = self.cm.get_ready_requests()
			# If every buffer was waiting for us, the capture had stalled (the caller paused, e.g. Howdy's
			# 2 s sleep before enrolling) and all of them are old: hand them back and wait for a fresh one.
			stale = len(ready) >= len(self.requests)
			for req in ready:
				if (not stale and req.status == libcamera.Request.Status.Complete
						and req.buffers[self.stream].metadata.sequence >= SKIP_FRAMES):
					img = self._frame(req)
				req.reuse()
				self.cam.queue_request(req)
		return True, cvtColor(img, COLOR_GRAY2BGR)

	def grab(self):
		self.read()

	def release(self):
		if self.cam is None:
			return
		try:
			if self.started:
				self.cam.stop()
			self.started = False
			for m in self.maps.values():
				m.close()
			self.maps = {}
			self.cam.release()
		except Exception:
			pass
		self.cam = None
