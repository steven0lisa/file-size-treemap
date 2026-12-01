#!/usr/bin/env python3
"""Generate a treemap-style 1024x1024 PNG icon without third-party packages."""
import struct
import sys
import zlib

SIZE = 1024
BG = (24, 36, 56, 255)
COLORS = [
    (42, 157, 143, 255), (231, 111, 81, 255), (233, 196, 106, 255),
    (69, 123, 157, 255), (244, 162, 97, 255), (155, 93, 229, 255),
    (76, 201, 240, 255), (144, 190, 109, 255),
]
# (x, y, w, h, color index, weight) in 1024-space; nested blocks hint at a treemap.
BLOCKS = [
    (48, 48, 560, 560, 0),
    (48, 628, 350, 348, 1),
    (418, 628, 190, 348, 2),
    (628, 48, 348, 260, 3),
    (628, 328, 348, 190, 4),
    (628, 538, 348, 438, 5),
    (78, 78, 300, 300, 6),
    (398, 78, 190, 300, 7),
    (78, 398, 500, 190, 3),
]

pixels = bytearray(SIZE * SIZE * 4)
for y in range(SIZE):
    for x in range(SIZE):
        i = (y * SIZE + x) * 4
        pixels[i:i + 4] = bytes(BG)

for x, y, w, h, color in BLOCKS:
    c = bytes(COLORS[color])
    for yy in range(y, min(y + h, SIZE)):
        base = yy * SIZE * 4
        for xx in range(x, min(x + w, SIZE)):
            i = base + xx * 4
            pixels[i:i + 4] = c

# White gutters between blocks (drawn as 4px borders inside each block).
for x, y, w, h, _ in BLOCKS:
    for xx in range(x, min(x + w, SIZE)):
        for yy in (y, min(y + h - 1, SIZE - 1)):
            i = (yy * SIZE + xx) * 4
            pixels[i:i + 4] = bytes((255, 255, 255, 255))
    for yy in range(y, min(y + h, SIZE)):
        for xx in (x, min(x + w - 1, SIZE - 1)):
            i = (yy * SIZE + xx) * 4
            pixels[i:i + 4] = bytes((255, 255, 255, 255))

raw = bytearray()
for y in range(SIZE):
    raw.append(0)  # PNG filter: none
    raw.extend(pixels[y * SIZE * 4:(y + 1) * SIZE * 4])

def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
       + chunk(b"IEND", b""))

out = sys.argv[1] if len(sys.argv) > 1 else "icon.png"
with open(out, "wb") as f:
    f.write(png)
print(out)
