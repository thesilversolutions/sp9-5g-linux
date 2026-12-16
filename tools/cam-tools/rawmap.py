import sys
# RAW10 packed GRBG, W x H: per-region mean (8x6 grid) and per-Bayer-channel mean, above black (16, 8-bit)
W, H = int(sys.argv[2]), int(sys.argv[3])
d = open(sys.argv[1], 'rb').read(); S = len(d) // H
def px(x, y): o = y * S + (x // 4) * 5 + x % 4; return d[o] - 16
ch = {'Gr': [], 'R': [], 'B': [], 'Gb': []}
for y in range(0, H, 3):
    for x in range(0, W, 3):
        ch[[['Gr', 'R'], ['B', 'Gb']][y % 2][x % 2]].append(px(x, y))
print("stride %d  " % S + "  ".join("%s %.1f" % (k, sum(v) / len(v)) for k, v in ch.items()))
GX, GY = 8, 6
for gy in range(GY):
    row = []
    for gx in range(GX):
        v = [px(x, y) for y in range(gy * H // GY, (gy + 1) * H // GY, 4) for x in range(gx * W // GX, (gx + 1) * W // GX, 4)]
        row.append("%5.1f" % (sum(v) / len(v)))
    print(" ".join(row))
