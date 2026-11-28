#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""离线绘制模块图标：128×128 RGBA PNG，橙红渐变圆底 + 白色闪电叠温度计柱。
零第三方依赖，仅用 python3 标准库 zlib / struct / math。
输出：argv[1]（默认 ./icon.png）
"""
import sys, zlib, struct, math

SIZE = 128
CX = CY = 63.5
R = 60.0

# 主题色
ORANGE = (255, 122, 24)   # --accent #ff7a18
RED = (239, 68, 68)       # --danger #ef4444
WHITE = (255, 255, 255)

def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t + 0.5) for i in range(3))

def circle_mask(x, y, cx, cy, r, feather=1.2):
    d = math.hypot(x - cx, y - cy)
    if d <= r - feather:
        return 1.0
    if d >= r + feather:
        return 0.0
    return (r + feather - d) / (2 * feather)

def inside_poly(px, py, poly):
    """射线法判断点是否在多边形内。"""
    n = len(poly)
    inside = False
    j = n - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > py) != (yj > py):
            xin = (xj - xi) * (py - yi) / (yj - yi) + xi
            if px < xin:
                inside = not inside
        j = i
    return inside

# 闪电多边形（居中略偏左，与温度计柱叠放）
BOLT = [
    (70, 20), (44, 68), (60, 68), (50, 108),
    (86, 56), (68, 56), (80, 20),
]

# 温度计柱：竖杆 + 底部圆球（白色，描边式叠加）
THERMO_BAR = (88, 40, 96, 84)   # x0,y0,x1,y1
THERMO_BULB = (92, 92, 10.0)    # cx, cy, r

def in_thermo(x, y):
    x0, y0, x1, y1 = THERMO_BAR
    if x0 <= x <= x1 and y0 <= y <= y1:
        return True
    return math.hypot(x - THERMO_BULB[0], y - THERMO_BULB[1]) <= THERMO_BULB[2]

def build_pixels():
    rows = []
    for y in range(SIZE):
        row = bytearray()
        for x in range(SIZE):
            a = circle_mask(x + 0.5, y + 0.5, CX, CY, R)
            if a <= 0:
                row += bytes((0, 0, 0, 0))
                continue
            # 圆底：左上橙 → 右下红 渐变
            t = ((x + y) / (SIZE * 2))
            base = lerp(ORANGE, RED, t)
            # 中央白色图形：闪电 + 温度计柱
            if inside_poly(x + 0.5, y + 0.5, BOLT) or in_thermo(x + 0.5, y + 0.5):
                col = WHITE
            else:
                col = base
            row += bytes((col[0], col[1], col[2], int(a * 255 + 0.5)))
        rows.append(bytes(row))
    return rows

def png_chunk(tag, data):
    c = struct.pack('>I', len(data)) + tag + data
    c += struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
    return c

def write_png(path):
    rows = build_pixels()
    raw = b''.join(b'\x00' + r for r in rows)  # 每行 filter=0
    ihdr = struct.pack('>IIBBBBB', SIZE, SIZE, 8, 6, 0, 0, 0)  # 8-bit RGBA
    out = b'\x89PNG\r\n\x1a\n'
    out += png_chunk(b'IHDR', ihdr)
    out += png_chunk(b'IDAT', zlib.compress(raw, 9))
    out += png_chunk(b'IEND', b'')
    with open(path, 'wb') as f:
        f.write(out)
    return len(out)

if __name__ == '__main__':
    dst = sys.argv[1] if len(sys.argv) > 1 else 'icon.png'
    n = write_png(dst)
    print(f'icon.png 已生成: {dst} ({n} bytes, {SIZE}x{SIZE} RGBA)')
