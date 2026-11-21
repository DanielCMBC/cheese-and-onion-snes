"""Build the SNES sound program: a small SPC700 driver that plays the VIC-20's
three square-wave voices and noise from the VIC sound registers.

Output: snes/gen/spc.bin  image loaded into sound RAM at SPC_LOAD
        snes/gen/spc.inc  SPC_LOAD, SPC_SIZE for the 65816 side

Protocol (65816 -> SPC700, every vblank, see main.asm):
  message A: port1..3 = $900A, $900B, $900C (bass, alto, soprano), port0 = seq & $7F
  message B: port1 = $900D (noise), port2 = $900E (volume, low nibble), port0 = seq | $80
  The driver echoes port0 once it has read ports 1-3.

VIC-20 (PAL, clock 1108405 Hz): voice on = bit 7, pitch N = bits 0-6,
  bass f = clock/256/(127-N), alto /128, soprano /64, noise /32.
SNES: one looping BRR block per voice holding 1, 2 or 4 square periods (16, 8,
  4 samples each), so all three voices share the pitch table
  P(N) = f * period * 4096 / 32000 = 8867 / (127 - N).
Noise uses the DSP noise generator: the nearest of its 32 fixed rates.

Usage: python tools/spc_build.py
"""
import math
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "snes", "gen")

SPC_LOAD = 0x0200
DIR_ADDR = 0x0400           # sample directory (DSP DIR = $04)
SAMPLES = 0x0410
PTAB_LO = 0x0500
PTAB_HI = 0x0580
NTAB = 0x0600
END = 0x0680

VIC_CLOCK = 1108405
VOL_SCALE = 4               # VIC volume 0-15 -> DSP voice volume 0-60

# direct-page variables
LAST, P1, P2, P3 = 0x00, 0x01, 0x02, 0x03
V0, V1, V2, V3, VOL, VV, VB, TMP = 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B
CPUIO0, CPUIO1, CPUIO2, CPUIO3 = 0xF4, 0xF5, 0xF6, 0xF7
DSPADDR, DSPDATA = 0xF2, 0xF3


class Asm:
    """Just enough SPC700 for this driver, with labels and relative branches."""

    def __init__(self, org):
        self.org, self.code, self.labels, self.fix = org, bytearray(), {}, []

    def pc(self):
        return self.org + len(self.code)

    def label(self, name):
        self.labels[name] = self.pc()

    def b(self, *bs):
        self.code += bytes(bs)

    def w(self, value):
        self.b(value & 0xFF, value >> 8)

    def branch(self, opcode, target):
        self.b(opcode, 0)
        self.fix.append((len(self.code) - 1, target, "rel"))

    def absolute(self, opcode, target):
        self.b(opcode, 0, 0)
        self.fix.append((len(self.code) - 2, target, "abs"))

    def finish(self):
        for at, target, kind in self.fix:
            addr = self.labels[target] if isinstance(target, str) else target
            if kind == "rel":
                d = addr - (self.org + at + 1)
                assert -128 <= d < 128, "branch out of range: %s" % target
                self.code[at] = d & 0xFF
            else:
                self.code[at] = addr & 0xFF
                self.code[at + 1] = addr >> 8
        return bytes(self.code)

    # instructions (SPC700 opcodes)
    def mov_a_imm(self, v): self.b(0xE8, v)
    def mov_x_imm(self, v): self.b(0xCD, v)
    def mov_y_imm(self, v): self.b(0x8D, v)
    def mov_a_dp(self, d): self.b(0xE4, d)
    def mov_dp_a(self, d): self.b(0xC4, d)
    def mov_dp_imm(self, d, v): self.b(0x8F, v, d)
    def mov_a_x(self): self.b(0x7D)
    def mov_y_a(self): self.b(0xFD)
    def mov_sp_x(self): self.b(0xBD)
    def mov_a_abs_x(self, t): self.absolute(0xF5, t)
    def mov_a_abs_y(self, t): self.absolute(0xF6, t)
    def cmp_a_dp(self, d): self.b(0x64, d)
    def cmp_a_imm(self, v): self.b(0x68, v)
    def and_a_imm(self, v): self.b(0x28, v)
    def or_a_imm(self, v): self.b(0x08, v)
    def asl_a(self): self.b(0x1C)
    def inc_x(self): self.b(0x3D)
    def mul_ya(self): self.b(0xCF)
    def clrp(self): self.b(0x20)
    def call(self, t): self.absolute(0x3F, t)
    def ret(self): self.b(0x6F)
    def bra(self, t): self.branch(0x2F, t)
    def beq(self, t): self.branch(0xF0, t)
    def bne(self, t): self.branch(0xD0, t)
    def bmi(self, t): self.branch(0x30, t)
    def bpl(self, t): self.branch(0x10, t)

    def dsp_imm(self, reg, value):
        self.mov_dp_imm(DSPADDR, reg)
        self.mov_dp_imm(DSPDATA, value)


def build_driver():
    a = Asm(SPC_LOAD)
    a.label("start")
    a.clrp()
    a.mov_x_imm(0xEF)
    a.mov_sp_x()
    # DSP set-up from a (register, value) table ending in $FF
    a.mov_x_imm(0)
    a.label("init")
    a.mov_a_abs_x("inittab")
    a.cmp_a_imm(0xFF)
    a.beq("init_done")
    a.mov_dp_a(DSPADDR)
    a.inc_x()
    a.mov_a_abs_x("inittab")
    a.mov_dp_a(DSPDATA)
    a.inc_x()
    a.bra("init")
    a.label("init_done")
    a.dsp_imm(0x4C, 0x0F)               # KON: voices 0-3 run forever; silence = volume 0
    for d in (V0, V1, V2, V3, VOL):
        a.mov_dp_imm(d, 0)
    a.mov_dp_imm(LAST, 0xFF)

    a.label("main")                     # wait for a new message
    a.mov_a_dp(CPUIO0)
    a.cmp_a_dp(LAST)
    a.beq("main")
    a.mov_dp_a(LAST)
    a.mov_a_dp(CPUIO1)
    a.mov_dp_a(P1)
    a.mov_a_dp(CPUIO2)
    a.mov_dp_a(P2)
    a.mov_a_dp(CPUIO3)
    a.mov_dp_a(P3)
    a.mov_a_dp(LAST)
    a.mov_dp_a(CPUIO0)                  # echo: ports read, the CPU may send the next one
    a.bmi("msg_b")
    a.mov_a_dp(P1)                      # message A: the three tone voices
    a.mov_dp_a(V0)
    a.mov_a_dp(P2)
    a.mov_dp_a(V1)
    a.mov_a_dp(P3)
    a.mov_dp_a(V2)
    a.bra("apply")
    a.label("msg_b")                    # message B: noise and volume
    a.mov_a_dp(P1)
    a.mov_dp_a(V3)
    a.mov_a_dp(P2)
    a.and_a_imm(0x0F)
    a.mov_dp_a(VOL)

    a.label("apply")
    a.mov_a_dp(VOL)                     # voice volume = VIC volume * VOL_SCALE
    a.mov_y_imm(VOL_SCALE)
    a.mul_ya()
    a.mov_dp_a(VV)
    for x, v in ((0, V0), (1, V1), (2, V2)):
        a.mov_x_imm(x)
        a.mov_a_dp(v)
        a.call("voice")
    # noise: voice 3 with the DSP noise generator, rate in FLG bits 0-4
    a.mov_a_dp(V3)
    a.bpl("noise_off")
    a.and_a_imm(0x7F)
    a.mov_y_a()
    a.mov_a_abs_y(NTAB)
    a.or_a_imm(0x20)                    # keep echo writes off
    a.mov_dp_imm(DSPADDR, 0x6C)
    a.mov_dp_a(DSPDATA)
    a.mov_a_dp(VV)
    a.bra("noise_vol")
    a.label("noise_off")
    a.mov_a_imm(0)
    a.label("noise_vol")
    a.mov_dp_a(TMP)
    a.mov_dp_imm(DSPADDR, 0x30)
    a.mov_a_dp(TMP)
    a.mov_dp_a(DSPDATA)
    a.mov_dp_imm(DSPADDR, 0x31)
    a.mov_dp_a(DSPDATA)
    a.bra("main")

    # X = voice 0-2, A = VIC register: set pitch and volume (0 when off)
    a.label("voice")
    a.mov_dp_a(TMP)
    a.mov_a_x()
    for _ in range(4):
        a.asl_a()
    a.mov_dp_a(VB)                      # DSP register base = voice * 16
    a.mov_a_dp(TMP)
    a.bmi("voice_on")
    a.mov_a_imm(0)
    a.bra("voice_vol")
    a.label("voice_on")
    a.and_a_imm(0x7F)
    a.mov_y_a()
    a.mov_a_dp(VB)
    a.or_a_imm(0x02)
    a.mov_dp_a(DSPADDR)
    a.mov_a_abs_y(PTAB_LO)
    a.mov_dp_a(DSPDATA)
    a.mov_a_dp(VB)
    a.or_a_imm(0x03)
    a.mov_dp_a(DSPADDR)
    a.mov_a_abs_y(PTAB_HI)
    a.mov_dp_a(DSPDATA)
    a.mov_a_dp(VV)
    a.label("voice_vol")
    a.mov_dp_a(TMP)
    a.mov_a_dp(VB)
    a.mov_dp_a(DSPADDR)                 # VOL (L)
    a.mov_a_dp(TMP)
    a.mov_dp_a(DSPDATA)
    a.mov_a_dp(VB)
    a.or_a_imm(0x01)
    a.mov_dp_a(DSPADDR)                 # VOL (R)
    a.mov_a_dp(TMP)
    a.mov_dp_a(DSPDATA)
    a.ret()

    # DSP initial values
    a.label("inittab")
    init = [
        (0x6C, 0x20),                   # FLG: no reset, not muted, echo writes off
        (0x0C, 0x7F), (0x1C, 0x7F),     # master volume
        (0x2C, 0x00), (0x3C, 0x00),     # echo volume
        (0x0D, 0x00), (0x2D, 0x00),     # echo feedback, pitch modulation
        (0x3D, 0x08),                   # NON: voice 3 plays noise
        (0x4D, 0x00),                   # EON
        (0x5D, DIR_ADDR >> 8),          # DIR
        (0x5C, 0x00),                   # KOF
        (0x7D, 0x00),                   # EDL
    ]
    for v, srcn in ((0, 0), (1, 1), (2, 2), (3, 0)):
        base = v << 4
        init += [(base + 0, 0), (base + 1, 0), (base + 2, 0x00), (base + 3, 0x10),
                 (base + 4, srcn), (base + 5, 0x00), (base + 7, 0x7F)]   # direct gain, full
    for reg, val in init:
        a.b(reg, val)
    a.b(0xFF)
    code = a.finish()
    assert SPC_LOAD + len(code) <= DIR_ADDR, "driver too long"
    return code


def brr_square(nibbles):
    """One looping BRR block: range 11, filter 0, loop + end flags."""
    data = bytearray([0xB3])
    for i in range(0, 16, 2):
        data.append(((nibbles[i] & 15) << 4) | (nibbles[i + 1] & 15))
    return bytes(data)


def square(period):
    half = period // 2
    return [7 if (i % period) < half else -7 for i in range(16)]


SNES_NOISE_HZ = [0, 16, 21, 25, 31, 42, 50, 63, 83, 100, 125, 167, 200, 250, 333, 400,
                 500, 667, 800, 1000, 1300, 1600, 2000, 2700, 3200, 4000, 5300, 6400,
                 8000, 10700, 16000, 32000]


def div(n):
    return 127 - n if n < 127 else 128


def main():
    image = bytearray(END - SPC_LOAD)
    def put(addr, data):
        image[addr - SPC_LOAD:addr - SPC_LOAD + len(data)] = data

    put(SPC_LOAD, build_driver())
    samples = [brr_square(square(p)) for p in (16, 8, 4)]   # bass, alto, soprano
    directory = bytearray()
    addr = SAMPLES
    for s in samples:
        put(addr, s)
        directory += bytes([addr & 0xFF, addr >> 8, addr & 0xFF, addr >> 8])   # start, loop
        addr += len(s)
    put(DIR_ADDR, bytes(directory))

    k = VIC_CLOCK / 256 * 16 * 4096 / 32000           # = 8867.2, same for all three voices
    pitch = [min(0x3FFF, round(k / div(n))) for n in range(128)]
    put(PTAB_LO, bytes(p & 0xFF for p in pitch))
    put(PTAB_HI, bytes(p >> 8 for p in pitch))

    noise = []
    for n in range(128):
        f = VIC_CLOCK / 32 / div(n)
        noise.append(min(range(1, 32), key=lambda r: abs(math.log(SNES_NOISE_HZ[r] / f))))
    put(NTAB, bytes(noise))

    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "spc.bin"), "wb") as f:
        f.write(image)
    with open(os.path.join(OUT, "spc.inc"), "w", newline="\r\n") as f:
        f.write("; generated by tools/spc_build.py\n")
        f.write("SPC_LOAD = $%04X\nSPC_SIZE = %d\n" % (SPC_LOAD, len(image)))
    print("SPC700 image: %d bytes at $%04X; pitch %d..%d" % (len(image), SPC_LOAD, min(pitch), max(pitch)))


if __name__ == "__main__":
    main()
