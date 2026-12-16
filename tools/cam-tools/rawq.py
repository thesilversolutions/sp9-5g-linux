import sys
# RAW10 CSI-2 packed, stride-aware: mean / percentiles above black (8-bit, black 16) and the share of pixels
# sitting exactly at black (a hard floor = black-level clipping). Usage: rawq.py file width height
W, H = int(sys.argv[2]), int(sys.argv[3]); d = open(sys.argv[1], 'rb').read(); S = len(d) // H
v = []
for y in range(0, H, 2):
    r = d[y * S: y * S + W // 4 * 5]
    v += [b for i, b in enumerate(r) if i % 5 != 4][::3]
v.sort(); n = len(v); q = lambda p: v[int(p * (n - 1))] - 16
at = sum(1 for x in v if x == 16) / n * 100
print("mean %5.1f  p1 %3d p10 %3d p50 %3d p90 %3d p99 %3d  exactly-black %4.1f%%" % (sum(v) / n - 16, q(.01), q(.1), q(.5), q(.9), q(.99), at))
