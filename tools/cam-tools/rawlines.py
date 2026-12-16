import sys
# RAW10 packed: per-row / per-column structure. Values = high byte - 16 (black)
W, H = int(sys.argv[2]), int(sys.argv[3])
d = open(sys.argv[1], 'rb').read(); S = len(d) // H
def row(y):
    o = y * S; r = []
    for g in range(W // 4): r += d[o + g * 5: o + g * 5 + 4]
    return [v - 16 for v in r]
rows = [row(y) for y in range(H)]
rm = [sum(r) / W for r in rows]
dark = sum(1 for m in rm if m < 1) / H * 100
print("stride %d, rows with mean<1: %.0f%%" % (S, dark))
print("row phase (y%%4) means: " + " ".join("%.1f" % (sum(rm[p::4]) / len(rm[p::4])) for p in range(4)))
cm = [sum(rows[y][x] for y in range(0, H, 2)) / (H // 2) for x in range(W)]
print("col phase (x%%4) means: " + " ".join("%.1f" % (sum(cm[p::4]) / len(cm[p::4])) for p in range(4)))
print("dark cols: %.0f%%" % (sum(1 for m in cm if m < 1) / W * 100))
print("rows top->bottom (16 bands): " + " ".join("%.0f" % (sum(rm[i * H // 16:(i + 1) * H // 16]) / (H // 16)) for i in range(16)))
print("cols left->right (16 bands): " + " ".join("%.0f" % (sum(cm[i * W // 16:(i + 1) * W // 16]) / (W // 16)) for i in range(16)))
