# Convert a libcamera cam XRGB8888 frame (.bin) to PNG and print channel means. Usage: x2png.py in.bin W H out.png
import sys
from PIL import Image
f, w, h, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
d = open(f, 'rb').read()
stride = len(d) // h
im = Image.frombuffer('RGBX', (w, h), d, 'raw', 'BGRX', stride, 1).convert('RGB')
if w > 1400: im = im.resize((w // 2, h // 2))
im.save(out)
px = list(im.resize((64, 48)).getdata())
print("mean R %.1f G %.1f B %.1f" % tuple(sum(p[i] for p in px) / len(px) for i in range(3)))
