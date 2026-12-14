#!/usr/bin/env python3
"""Generates Denote's app icon (a waveform on an indigo gradient) as 1024x1024 PNGs.

Pure standard library so it runs anywhere: `python3 scripts/make-icon.py`.
Writes AppIcon.png (light) and AppIcon-Dark.png into the asset catalog.
"""
import math
import os
import struct
import zlib

SIZE = 1024
SS = 3  # supersampling factor per axis
OUT = os.path.join(os.path.dirname(__file__), "..", "Denote", "Resources", "Assets.xcassets", "AppIcon.appiconset")

# Bar heights (fraction of icon), symmetric waveform.
BARS = [0.16, 0.30, 0.52, 0.38, 0.66, 0.44, 0.24]
BAR_W = 64
GAP = 40


def lerp(a, b, t):
    return a + (b - a) * t


def bars_geometry():
    total = len(BARS) * BAR_W + (len(BARS) - 1) * GAP
    x0 = (SIZE - total) / 2
    rects = []
    for i, h in enumerate(BARS):
        x = x0 + i * (BAR_W + GAP)
        height = h * SIZE
        y = (SIZE - height) / 2
        rects.append((x, y, BAR_W, height))
    return rects


RECTS = bars_geometry()


def in_capsule(px, py, rect):
    x, y, w, h = rect
    r = w / 2
    if px < x or px > x + w:
        return False
    cx = x + r
    if y + r <= py <= y + h - r:
        return True
    cy = y + r if py < y + r else y + h - r
    return (px - cx) ** 2 + (py - cy) ** 2 <= r * r


def render(top, bottom, bar):
    rows = []
    for j in range(SIZE):
        t = j / (SIZE - 1)
        bg = tuple(lerp(top[k], bottom[k], t) for k in range(3))
        row = bytearray([0])
        # Only pixels near bars need supersampling.
        for i in range(SIZE):
            near = any(r[0] - 2 <= i <= r[0] + r[2] + 2 and r[1] - 2 <= j <= r[1] + r[3] + 2 for r in RECTS)
            if near:
                hits = 0
                for sy in range(SS):
                    for sx in range(SS):
                        px = i + (sx + 0.5) / SS
                        py = j + (sy + 0.5) / SS
                        if any(in_capsule(px, py, r) for r in RECTS):
                            hits += 1
                a = hits / (SS * SS)
            else:
                a = 0.0
            # subtle radial glow
            dx, dy = (i - SIZE / 2) / SIZE, (j - SIZE * 0.42) / SIZE
            glow = max(0.0, 0.10 - math.hypot(dx, dy) * 0.18)
            color = [min(255, bg[k] + glow * 255) for k in range(3)]
            color = [lerp(color[k], bar[k], a) for k in range(3)]
            row.extend(int(round(c)) for c in color)
        rows.append(bytes(row))
    return b"".join(rows)


def write_png(path, raw):
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    write_png(os.path.join(OUT, "AppIcon.png"), render((96, 92, 230), (58, 48, 170), (255, 255, 255)))
    write_png(os.path.join(OUT, "AppIcon-Dark.png"), render((30, 28, 48), (12, 12, 20), (150, 146, 252)))
    print("wrote icons to", os.path.abspath(OUT))
