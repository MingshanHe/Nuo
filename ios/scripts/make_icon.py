"""用标准库画应用图标：绿色渐变底，白色的碗和一片叶子。输出 1024×1024、不带透明通道的 PNG。"""
import math, struct, sys, zlib

N = 1024
out = sys.argv[1]

def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else hi if v > hi else v

def sd_round_rect(x, y, cx, cy, hw, hh, r):
    qx, qy = abs(x - cx) - (hw - r), abs(y - cy) - (hh - r)
    return math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r

def sd_circle(x, y, cx, cy, r):
    return math.hypot(x - cx, y - cy) - r

# 叶子：两个圆的交集，绕中心转一个角度。
LEAF_C = (512, 318)
ANG = math.radians(-38)
CA, SA = math.cos(ANG), math.sin(ANG)
A, B = 150.0, 62.0
R = (A * A + B * B) / (2 * B)
D = R - B

def leaf_local(x, y):
    dx, dy = x - LEAF_C[0], y - LEAF_C[1]
    return dx * CA - dy * SA, dx * SA + dy * CA  # u 沿叶脉，v 垂直叶脉

def sd_leaf(x, y):
    u, v = leaf_local(x, y)
    return max(math.hypot(u, v - D) - R, math.hypot(u, v + D) - R)

def sd_vein(x, y):
    u, v = leaf_local(x, y)
    u = clamp(u, -A * 0.62, A * 0.78)
    pu, pv = leaf_local(x, y)
    return math.hypot(pu - u, pv) - 5.0

BOWL_C, BOWL_R, RIM_Y = (512, 520), 300, 520

def sd_bowl(x, y):
    body = max(sd_circle(x, y, BOWL_C[0], BOWL_C[1], BOWL_R), RIM_Y - y)
    rim = sd_round_rect(x, y, 512, RIM_Y + 4, 332, 28, 28)
    base = sd_round_rect(x, y, 512, 838, 120, 24, 22)
    return min(body, rim, base)

TOP, BOTTOM = (0.22, 0.72, 0.50), (0.09, 0.48, 0.33)
WHITE = (1.0, 1.0, 1.0)

rows = []
for j in range(N):
    y = j + 0.5
    t = j / (N - 1)
    bg = tuple(TOP[k] + (BOTTOM[k] - TOP[k]) * t for k in range(3))
    row = bytearray([0])
    for i in range(N):
        x = i + 0.5
        color = bg
        white = clamp(0.5 - min(sd_bowl(x, y), sd_leaf(x, y)))
        if white > 0:
            color = tuple(color[k] + (WHITE[k] - color[k]) * white for k in range(3))
            vein = clamp(0.5 - sd_vein(x, y)) * clamp(0.5 - (sd_leaf(x, y) + 6))
            if vein > 0:
                color = tuple(color[k] + (bg[k] - color[k]) * vein for k in range(3))
        row += bytes(int(round(clamp(c) * 255)) for c in color)
    rows.append(bytes(row))

def chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", N, N, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b"")
open(out, "wb").write(png)
print("wrote", out, len(png))
