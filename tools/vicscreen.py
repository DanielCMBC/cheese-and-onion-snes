"""Decode a VIC-20 character screen from a 64K memory dump.

The game's title (and, likely, its other screens) uses one character screen
whose visible part is windowed by a raster split: the IRQ sets $9002 (columns)
to 29 at raster line 90 and to 0 at line 250. Everything else is static:

    $9000 = $04   horizontal origin
    $9001 = $26   vertical origin (first text line = 2 * $26 = raster 76)
    $9002 = $1D   29 columns, screen address bit 9 = 0, colour RAM $9400
    $9003 = $17   11 rows, 8x16 characters
    $9005 = $EC   screen $1800, characters $1000
    $900E = $1x   auxiliary colour 1 (white)
    $900F = $70   background 7 (yellow), border 0 (black), not reversed

So the visible picture is pixel lines 15..174 of the 11-row screen (160 lines;
measured against a same-frame VICE screenshot, see tools/vic_trace.ps1).
"""

VIC_BLOCK = lambda n: (0x0000 if n & 8 else 0x8000) + (n & 7) * 0x400


class VicScreen:
    def __init__(self, mem, regs=None):
        self.mem = mem
        r = regs if regs is not None else mem[0x9000:0x9010]
        self.cols = r[2] & 0x7F
        self.rows = (r[3] >> 1) & 0x3F
        self.char_h = 16 if r[3] & 1 else 8
        self.screen = VIC_BLOCK(r[5] >> 4) + ((r[2] & 0x80) << 2)
        self.chars = VIC_BLOCK(r[5] & 0x0F)
        self.colour_ram = 0x9400 + ((r[2] & 0x80) << 2)
        self.bg = r[15] >> 4
        self.border = r[15] & 7
        self.aux = r[14] >> 4
        self.reverse = not (r[15] & 8)

    def cell(self, row, col):
        """(char code, colour nibble) at a screen position."""
        i = row * self.cols + col
        return self.mem[self.screen + i], self.mem[self.colour_ram + i] & 0x0F

    def char_line(self, code, line):
        a = self.chars + code * self.char_h + line
        return self.mem[a & 0xFFFF]

    def cell_pixels(self, code, colour):
        """8 x char_h list of VIC colour indices for one character cell."""
        fg = colour & 7
        out = []
        for line in range(self.char_h):
            b = self.char_line(code, line)
            row = []
            if colour & 8:                       # multicolour: 4 double-wide pixels
                lut = (self.bg, self.border, fg, self.aux)
                for s in (6, 4, 2, 0):
                    v = lut[(b >> s) & 3]
                    row += [v, v]
            else:                                # hires: 1 = foreground
                for s in range(7, -1, -1):
                    on = (b >> s) & 1
                    if self.reverse:
                        on ^= 1
                    row.append(fg if on else self.bg)
            out.append(row)
        return out

    def render(self):
        """Whole screen as rows of VIC colour indices (cols*8 x rows*char_h)."""
        img = [[0] * (self.cols * 8) for _ in range(self.rows * self.char_h)]
        for r in range(self.rows):
            for c in range(self.cols):
                px = self.cell_pixels(*self.cell(r, c))
                for y in range(self.char_h):
                    img[r * self.char_h + y][c * 8:c * 8 + 8] = px[y]
        return img
