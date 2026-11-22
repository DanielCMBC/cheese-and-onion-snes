"""Does the SNES picture show one complete game frame? For each dumped frame,
decode BG1 from VRAM/CGRAM and compare it with the VIC-20 picture rendered from
game memory of that frame and the few before it.
Usage: python tools/frame_consistency.py build/run/lag 720 732
(reads <prefix>_<frame>.vram/.cgram/.wram written by build/run/lag3.lua)"""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vicscreen import VicScreen  # noqa: E402

prefix, first, last = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
rgb = open(os.path.join(ROOT, "snes", "gen", "vic_rgb.bin"), "rb").read()
col = lambda c: rgb[2 * c] | rgb[2 * c + 1] << 8


def snes(f, cols, rows):
    vr = open("%s_%d.vram" % (prefix, f), "rb").read()
    cg = open("%s_%d.cgram" % (prefix, f), "rb").read()
    pal = [cg[2 * i] | cg[2 * i + 1] << 8 for i in range(32)]
    img = []
    for ty in range(rows * 2):
        for r in range(8):
            row = []
            for tx in range(cols):
                e = vr[(ty * 32 + tx) * 2] | vr[(ty * 32 + tx) * 2 + 1] << 8
                t, p = e & 0x3FF, (e >> 10) & 7
                base = 0x2000 + t * 16
                p0, p1 = vr[base + 2 * r], vr[base + 2 * r + 1]
                for c in range(8):
                    v = ((p0 >> (7 - c)) & 1) | (((p1 >> (7 - c)) & 1) << 1)
                    row.append(pal[0] if v == 0 else pal[p * 4 + v])
            img.append(row)
    return img


def vic(g):
    m = open("%s_%d.wram" % (prefix, g), "rb").read()
    regs = bytearray(m[0x9000:0x9010])
    cols = m[0xC007]
    regs[2] = (regs[2] & 0x80) | cols
    v = VicScreen(m, regs)
    return v.render(), v.cols, v.rows


partial = 0
for f in range(first + 1, last + 1):
    _, cols, rows = vic(f)
    s = snes(f, cols, rows)
    match = None
    for g in range(f, max(first, f - 3) - 1, -1):
        im = vic(g)[0]
        if all(s[y][x] == col(im[y][x]) for y in range(len(im)) for x in range(cols * 8)):
            match = g
            break
    print("VRAM at the end of frame %d shows game frame %s" % (f, match if match is not None else "none (mixed)"))
    partial += match is None
print("mixed frames: %d of %d" % (partial, last - first))
