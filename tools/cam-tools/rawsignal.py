import sys
# Mean signal above black (8-bit high bytes, black 16) of a RAW10 CSI-2 packed frame.
# Usage: rawsignal.py file width height. Rows are padded (stride = size / height); the old version ignored
# the padding and from row 2 on read low-bits bytes as pixels (inflated values; fixed).
d = open(sys.argv[1], 'rb').read(); W, H = int(sys.argv[2]), int(sys.argv[3]); S = len(d) // H
tot = 0
for y in range(H):
    r = d[y * S: y * S + W // 4 * 5]
    tot += sum(r) - sum(r[4::5])
print("signal above black %.2f (8-bit)" % (tot / (W * H) - 16))
