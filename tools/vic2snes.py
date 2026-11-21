"""Package a VIC-20 screen (from a VICE memory dump) for the SNES ROM.

The SNES code converts this data itself at boot, the same way the finished
port will convert the game's live screen: it does not get pre-drawn pixels.

Input : assets/title_mem.bin  64K dump taken by tools/vic_trace.ps1 at raster
        line 250 of the title screen (same frame as build/title_shot.png)
Output: snes/gen/vic_regs.bin     16 VIC registers, as set while the screen is visible
        snes/gen/vic_chars.bin    4 KB: the 256 8x16 characters the VIC sees
        snes/gen/vic_screen.bin   cols*rows screen codes
        snes/gen/vic_colour.bin   cols*rows colour-RAM nibbles
        snes/gen/vic_rgb.bin      VIC-20 palette, 16 x BGR555
        snes/gen/mc_lo.bin/hi.bin multicolour byte -> SNES 2bpp bitplanes
        snes/gen/window_hdma.bin  HDMA table clipping the picture vertically
        snes/gen/vic.inc          constants for the assembler

Usage:  python tools/vic2snes.py [dump.bin]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vicscreen import VicScreen  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DUMP = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "assets", "title_mem.bin")
OUT = os.path.join(ROOT, "snes", "gen")

# Title-screen raster split, measured with tools/vic_trace.ps1:
# the IRQ writes $9002 = $1D (29 columns) at raster 90 and $9002 = 0 at 250.
COLS_ON_VALUE = 0x1D
SPLIT_ON, SPLIT_OFF = 90, 250
# First visible pixel line of the character screen. Measured: VICE shows text
# line 15 on raster 91 (vertical origin $26 -> text starts on raster 76).
VIS_TOP = 15

# VIC-20 colours as VICE 3.8 renders them here. Colours 0, 1, 2, 5 and 7 were
# measured from the title screenshot; the rest come from VICE's mike-pal.vpl.
VIC_RGB = [
    (0x00, 0x00, 0x00), (0xFF, 0xFF, 0xFF), (0xC1, 0x3C, 0x0E), (0x4D, 0xF0, 0xFF),
    (0xB4, 0x3F, 0xFF), (0x68, 0xFF, 0x90), (0x1A, 0x34, 0xFF), (0xFF, 0xFF, 0x4E),
    (0xCA, 0x54, 0x00), (0xE9, 0xB0, 0x72), (0xE7, 0x92, 0x93), (0x9A, 0xF7, 0xFD),
    (0xE0, 0x9F, 0xFF), (0x8F, 0xE4, 0x93), (0x82, 0x90, 0xFF), (0xE5, 0xDE, 0x85),
]
SNES_W, SNES_H = 256, 224

mem = open(DUMP, "rb").read()
if len(mem) != 0x10000:
    sys.exit("expected a 64K dump")
regs = bytearray(mem[0x9000:0x9010])
regs[2] = (regs[2] & 0x80) | COLS_ON_VALUE
v = VicScreen(mem, regs)
if v.char_h != 16:
    sys.exit("only 8x16 character mode is handled so far")

vis_h = SPLIT_OFF - SPLIT_ON
pic_w = v.cols * 8
x0 = (SNES_W - pic_w) // 2
y0 = (SNES_H - vis_h) // 2

n = v.cols * v.rows
chars = bytes(mem[(v.chars + i) & 0xFFFF] for i in range(256 * 16))
screen = bytes(mem[v.screen + i] for i in range(n))
colour = bytes(mem[v.colour_ram + i] & 0x0F for i in range(n))


def expand(bits):
    """Four 2-bit multicolour pixels -> one bitplane byte, each pixel doubled."""
    out = 0
    for i, s in enumerate((6, 4, 2, 0)):
        if (bits >> s) & 1:
            out |= 0xC0 >> (2 * i)
    return out


mc_lo = bytes(expand(b & 0x55) for b in range(256))        # plane 0 = low bit of each pair
mc_hi = bytes(expand((b >> 1) & 0x55) for b in range(256)) # plane 1 = high bit
mc_w = b"".join(bytes([mc_lo[b], mc_hi[b]]) for b in range(256))  # both planes as one word


def hdma(entries):
    """HDMA table for a 2-register target: [(lines, a, b), ...]."""
    t = bytearray()
    for lines, a, b in entries:
        while lines > 0:
            k = min(lines, 127)
            t += bytes([k, a, b])
            lines -= k
    return bytes(t + b"\x00")


EMPTY = (0xFF, 0x00)                       # left > right: no window -> black
win = (x0, x0 + pic_w - 1)
window_hdma = hdma([(y0, *EMPTY), (vis_h, *win), (1, *EMPTY)])

os.makedirs(OUT, exist_ok=True)
# The SNES runtime patches two raster reads; make sure the rebuilt game still has them.
PATCH_SITES = {0x2000: "AE 14 03 EC 04 90 D0 FB 60", 0x5D5B: "AD 04 90"}
for addr, want in PATCH_SITES.items():
    prg = open(os.path.join(ROOT, "build", "%x.prg" % (addr & 0xE000)), "rb").read()
    off = 2 + addr - (prg[0] | (prg[1] << 8))
    got = " ".join("%02X" % b for b in prg[off:off + len(want.split())])
    if got != want:
        sys.exit("patch site $%04X holds %s, expected %s" % (addr, got, want))

# Machine state the VIC-20 KERNAL leaves for the game (tools/capture_kernal_state.ps1,
# taken at $A019 right after the game's RAMTAS/RESTOR/IOINIT/CINT calls).
ks = open(os.path.join(ROOT, "assets", "kernal_state.bin"), "rb").read()
kernal_files = {
    "ks_low.bin": ks[0x0000:0x2000],                              # zero page .. screen
    "ks_vic.bin": ks[0x9000:0x9010],
    "ks_colour.bin": bytes(b & 0x0F for b in ks[0x9400:0x9800]),
}

# Every "STA $9002" in the game: the SNES boot patches them to JSR RT_SET_COLS,
# which also opens/closes the picture (the raster split) on the SNES.
import re
cols_sites = []
for blk in ("2000", "4000", "a000"):
    for line in open(os.path.join(ROOT, "src", blk + ".asm")):
        m = re.search(r"\bSTA VIC_COLS\s+;\s*([0-9A-F]{4})\s+8D 02 90", line)
        if m:
            cols_sites.append(int(m.group(1), 16))
for addr in cols_sites:
    prg = open(os.path.join(ROOT, "build", "%x.prg" % (addr & 0xE000)), "rb").read()
    off = 2 + addr - (prg[0] | (prg[1] << 8))
    if prg[off:off + 3] != bytes([0x8D, 0x02, 0x90]):
        sys.exit("$%04X is not STA $9002 in the rebuilt game" % addr)
if not cols_sites:
    sys.exit("no STA $9002 found in src/")

files = {
    **kernal_files,
    "cols_sites.bin": b"".join(a.to_bytes(2, "little") for a in cols_sites),
    "vic_regs.bin": bytes(regs), "vic_chars.bin": chars, "vic_screen.bin": screen,
    "vic_colour.bin": colour, "mc_lo.bin": mc_lo, "mc_hi.bin": mc_hi, "mc_w.bin": mc_w,
    "window_hdma.bin": window_hdma,
    "vic_rgb.bin": b"".join(((r >> 3) | ((g >> 3) << 5) | ((b >> 3) << 10)).to_bytes(2, "little")
                            for r, g, b in VIC_RGB),
}
for name, data in files.items():
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data)
with open(os.path.join(OUT, "vic.inc"), "w", newline="\r\n") as f:
    f.write("; generated by tools/vic2snes.py from %s\n" % os.path.basename(DUMP))
    f.write("VIC_CELLS  = %d\n" % n)
    f.write("BG1_HOFS   = $%03X   ; picture %d px from the left edge\n" % ((-x0) & 0x3FF, x0))
    f.write("BG1_VOFS   = $%03X   ; text line %d on screen line %d\n" % ((VIS_TOP - y0 - 1) & 0x3FF, VIS_TOP, y0))
    f.write("RASTER_OFFSET = %d   ; VIC-20 raster line = SNES line + this\n" % (SPLIT_ON - y0))
    f.write("COLS_SITES = %d   ; STA $9002 instructions patched at boot\n" % len(cols_sites))
print("VIC screen %dx%d (8x%d), screen $%04X, chars $%04X; window %dx%d at (%d,%d)"
      % (v.cols, v.rows, v.char_h, v.screen, v.chars, pic_w, vis_h, x0, y0))
