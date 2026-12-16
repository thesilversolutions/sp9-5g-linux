#!/opt/howdy/venv/bin/python
# SPDX-License-Identifier: MIT
# Follows Howdy's compare.py (https://github.com/boltgolt/howdy; MIT License, Copyright (c) 2018 boltgolt).
# Why does Howdy accept or time out? Replays compare.py's loop (same reader, same preprocessing, same models) for
# 4 s against the enrolled model and prints what each stage sees. REAL IR frames (heads-up), kept in memory only;
# prints numbers, no images. Needs root to read /etc/howdy/models:
#   sudo extras/howdy/howdy-diag.py [--bias-sweep]   (the enrolled user = the one running sudo)
# --bias-sweep: the same detector and match for each setting of the sensor's exposure compensation (about 20 s).
import sys, time, json, os
sys.path.insert(0, '/opt/howdy/lib/howdy')
import dlib, cv2, numpy as np
from recorders.libcamera_reader import libcamera_reader
user = os.environ.get('SUDO_USER') or sys.exit('run with sudo from the enrolled user account')
D = '/opt/howdy/dlib-data/'
models = json.load(open('/etc/howdy/models/%s.dat' % user))
enc = np.array([e for m in models for e in m['data']])
print('enrolled: %s' % ', '.join('%s (%s)' % (m['label'], time.strftime('%m-%d %H:%M', time.localtime(m['time']))) for m in models))
det = dlib.get_frontal_face_detector()
sp = dlib.shape_predictor(D + 'shape_predictor_5_face_landmarks.dat')
fe = dlib.face_recognition_model_v1(D + 'dlib_face_recognition_resnet_model_v1.dat')
CAM = '/sys/firmware/devicetree/base/soc@0/cci@ac4c000/i2c-bus@1/camera@60'
clahe = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8)); sf = 320 / 596

def subdev():
    import glob
    for n in glob.glob('/sys/class/video4linux/v4l-subdev*/name'):
        if open(n).read().startswith('vd55g0'):
            return '/dev/' + n.split('/')[-2]
    sys.exit('no vd55g0 subdev')

if '--bias-sweep' in sys.argv:
    # The sensor's auto exposure aims at a frame-average target; auto_exposure_bias moves that target in 0.5 EV
    # steps (menu index 6 = 0 EV, 0 = -3 EV). For each value: a fresh stream, 40 frames to settle, then 25 frames
    # through Howdy's preprocessing and detector.
    import subprocess
    sd = subdev()
    print('bias(EV)  frame-mean  saturated  centre-mean  frames-with-face  match min / median   (accept < 0.35)')
    try:
        for idx in (6, 5, 4, 3, 2, 1, 0):
            # The vd55g0 driver only writes the target while the sensor is streaming (a value set before the
            # stream starts is stored but never sent), so set it after the first frame; toggle to make sure the
            # control framework sees a change.
            r = libcamera_reader(CAM); r.read()
            subprocess.run(['v4l2-ctl', '-d', sd, '-c', 'auto_exposure_bias=%d' % (idx + 1 if idx < 12 else idx - 1)], check=True)
            subprocess.run(['v4l2-ctl', '-d', sd, '-c', 'auto_exposure_bias=%d' % idx], check=True)
            for _ in range(60):
                r.read()
            ms = []; ss = []; cs = []; ds = []; nf = 0
            for _ in range(25):
                ok, frame = r.read()
                if not ok:
                    break
                g = frame[:, :, 0]; h, w = g.shape
                ms.append(g.mean()); ss.append((g >= 250).mean() * 100); cs.append(g[h//3:2*h//3, w//3:2*w//3].mean())
                small = cv2.resize(frame, None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA)
                gsm = cv2.resize(clahe.apply(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)), None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA)
                fl = det(gsm, 1)
                if fl:
                    nf += 1
                    ds.append(float(np.linalg.norm(enc - np.array(fe.compute_face_descriptor(small, sp(small, fl[0]), 1)), axis=1).min()))
            r.release(); time.sleep(1.3)
            print('  %+4.1f    %6.0f     %5.0f %%     %6.0f        %2d of %2d          %s' % ((idx - 6) / 2, np.mean(ms), np.mean(ss), np.mean(cs), nf, len(ms),
                  '%.3f / %.3f' % (min(ds), float(np.median(ds))) if ds else '-'))
    finally:
        subprocess.run(['v4l2-ctl', '-d', sd, '-c', 'auto_exposure_bias=6'])
        print('auto_exposure_bias back at 6 (0 EV)')
    sys.exit(0)

t0 = time.time()
r = libcamera_reader(CAM); r.grab()
print('camera ready after %.2f s' % (time.time() - t0))
rows = []; t1 = time.time()
while time.time() - t1 < 4:
    ok, frame = r.read()
    if not ok:
        print('read failed'); break
    g0 = frame[:, :, 0]
    gs = clahe.apply(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY))
    hist = cv2.calcHist([gs], [0], None, [8], [0, 256]); dark = float(hist[0][0] / hist.sum() * 100)
    small = cv2.resize(frame, None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA)
    gsm = cv2.resize(gs, None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA)
    fl = det(gsm, 1); d = None; fm = None; sat = None; box = None
    if fl:
        f = fl[0]
        d = float(np.linalg.norm(enc - np.array(fe.compute_face_descriptor(small, sp(small, f), 1)), axis=1).min())
        x0, y0, x1, y1 = max(f.left(), 0), max(f.top(), 0), min(f.right(), small.shape[1]), min(f.bottom(), small.shape[0])
        face = small[y0:y1, x0:x1, 0]
        if face.size:
            fm = float(face.mean()); sat = float((face >= 250).mean() * 100); box = (x1 - x0, y1 - y0)
    rows.append((time.time() - t1, float(g0.mean()), float((g0 >= 250).mean() * 100), dark, len(fl), d, fm, sat, box))
r.release()
print('frames: %d in 4 s' % len(rows))
print('   t   frame-mean  frame-saturated  darkness  faces  match   face-mean  face-saturated  face-size')
step = max(1, len(rows) // 14)
for t, m, s, dark, n, d, fm, sat, box in rows[::step]:
    print(' %4.2f   %6.0f   %10.0f %%   %6.0f %%   %3d   %s   %s   %s   %s' % (t, m, s, dark, n,
          '%.3f' % d if d is not None else '  -  ', '%6.0f' % fm if fm is not None else '   -  ',
          '%8.0f %%' % sat if sat is not None else '      -   ', '%dx%d' % box if box else '-'))
# Where is the saturated part of the last frame, and does the detector find a face any other way?
g = frame[:, :, 0]; h, w = g.shape; satmask = g >= 250
if satmask.any():
    ys, xs = np.nonzero(satmask)
    print('saturated pixels (>= 250) in the last frame: %.0f %% of the image, inside x %d-%d of %d, y %d-%d of %d (centre x %.0f, y %.0f)' %
          (satmask.mean() * 100, xs.min(), xs.max(), w, ys.min(), ys.max(), h, xs.mean(), ys.mean()))
print('brightness by image thirds, top to bottom rows: ' + ' | '.join(' '.join('%3.0f' % g[i*h//3:(i+1)*h//3, j*w//3:(j+1)*w//3].mean() for j in range(3)) for i in range(3)))
plain = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
tries = [('as Howdy does (CLAHE, 320 high)', cv2.resize(clahe.apply(plain), None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA), 1),
         ('no CLAHE, 320 high', cv2.resize(plain, None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA), 1),
         ('full size, CLAHE', clahe.apply(plain), 0),
         ('full size, CLAHE, upsampled', clahe.apply(plain), 1),
         ('160 high (as if further away)', cv2.resize(clahe.apply(plain), None, fx=sf / 2, fy=sf / 2, interpolation=cv2.INTER_AREA), 1)]
for name, img, up in tries:
    print('  detector, %-32s faces %d' % (name + ':', len(det(img, up))))
base = cv2.resize(clahe.apply(plain), None, fx=sf, fy=sf, interpolation=cv2.INTER_AREA)
for name, code in (('rotated 90 left', cv2.ROTATE_90_COUNTERCLOCKWISE), ('rotated 90 right', cv2.ROTATE_90_CLOCKWISE), ('upside down', cv2.ROTATE_180)):
    print('  detector, %-32s faces %d' % (name + ':', len(det(cv2.rotate(base, code), 1))))
ds = [x[5] for x in rows if x[5] is not None]
print('frames with a face: %d of %d' % (len(ds), len(rows)))
if ds:
    print('match distance: min %.3f, median %.3f (Howdy accepts below 0.35); frames that would be accepted: %d' %
          (min(ds), float(np.median(ds)), sum(1 for x in ds if x < 0.35)))
    acc = [x[0] for x in rows if x[5] is not None and x[5] < 0.35]
    print('first frame Howdy would accept: %s' % ('%.2f s after the loop started (+ %.2f s camera start)' % (acc[0], t1 - t0) if acc else 'none in 4 s'))
