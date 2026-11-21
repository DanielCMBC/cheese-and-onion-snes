"""Tracing 6502 disassembler for Cheese and Onion (VIC-20, 32K).

Reads the original .prg blocks, follows code from the cartridge entry point,
and writes ACME source to src/ that reassembles byte-for-byte.

Usage:  python tools/disasm.py
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BLOCKS = ["2000", "4000", "6000", "a000"]
SRC_DIR = os.path.join(ROOT, "src")

# ---------------------------------------------------------------- opcodes
# mode -> operand size
SIZES = {"imp": 0, "acc": 0, "imm": 1, "zp": 1, "zpx": 1, "zpy": 1, "rel": 1,
         "indx": 1, "indy": 1, "abs": 2, "absx": 2, "absy": 2, "ind": 2}

OPS = {}
def _op(mn, pairs):
    for mode, code in pairs:
        OPS[code] = (mn, mode)

_op("ADC", [("imm", 0x69), ("zp", 0x65), ("zpx", 0x75), ("abs", 0x6D), ("absx", 0x7D), ("absy", 0x79), ("indx", 0x61), ("indy", 0x71)])
_op("AND", [("imm", 0x29), ("zp", 0x25), ("zpx", 0x35), ("abs", 0x2D), ("absx", 0x3D), ("absy", 0x39), ("indx", 0x21), ("indy", 0x31)])
_op("ASL", [("acc", 0x0A), ("zp", 0x06), ("zpx", 0x16), ("abs", 0x0E), ("absx", 0x1E)])
_op("BIT", [("zp", 0x24), ("abs", 0x2C)])
for mn, c in [("BPL", 0x10), ("BMI", 0x30), ("BVC", 0x50), ("BVS", 0x70), ("BCC", 0x90), ("BCS", 0xB0), ("BNE", 0xD0), ("BEQ", 0xF0)]:
    _op(mn, [("rel", c)])
_op("BRK", [("imp", 0x00)])
_op("CMP", [("imm", 0xC9), ("zp", 0xC5), ("zpx", 0xD5), ("abs", 0xCD), ("absx", 0xDD), ("absy", 0xD9), ("indx", 0xC1), ("indy", 0xD1)])
_op("CPX", [("imm", 0xE0), ("zp", 0xE4), ("abs", 0xEC)])
_op("CPY", [("imm", 0xC0), ("zp", 0xC4), ("abs", 0xCC)])
_op("DEC", [("zp", 0xC6), ("zpx", 0xD6), ("abs", 0xCE), ("absx", 0xDE)])
_op("EOR", [("imm", 0x49), ("zp", 0x45), ("zpx", 0x55), ("abs", 0x4D), ("absx", 0x5D), ("absy", 0x59), ("indx", 0x41), ("indy", 0x51)])
for mn, c in [("CLC", 0x18), ("SEC", 0x38), ("CLI", 0x58), ("SEI", 0x78), ("CLV", 0xB8), ("CLD", 0xD8), ("SED", 0xF8),
              ("TAX", 0xAA), ("TXA", 0x8A), ("DEX", 0xCA), ("INX", 0xE8), ("TAY", 0xA8), ("TYA", 0x98), ("DEY", 0x88),
              ("INY", 0xC8), ("TXS", 0x9A), ("TSX", 0xBA), ("PHA", 0x48), ("PLA", 0x68), ("PHP", 0x08), ("PLP", 0x28),
              ("RTI", 0x40), ("RTS", 0x60), ("NOP", 0xEA)]:
    _op(mn, [("imp", c)])
_op("INC", [("zp", 0xE6), ("zpx", 0xF6), ("abs", 0xEE), ("absx", 0xFE)])
_op("JMP", [("abs", 0x4C), ("ind", 0x6C)])
_op("JSR", [("abs", 0x20)])
_op("LDA", [("imm", 0xA9), ("zp", 0xA5), ("zpx", 0xB5), ("abs", 0xAD), ("absx", 0xBD), ("absy", 0xB9), ("indx", 0xA1), ("indy", 0xB1)])
_op("LDX", [("imm", 0xA2), ("zp", 0xA6), ("zpy", 0xB6), ("abs", 0xAE), ("absy", 0xBE)])
_op("LDY", [("imm", 0xA0), ("zp", 0xA4), ("zpx", 0xB4), ("abs", 0xAC), ("absx", 0xBC)])
_op("LSR", [("acc", 0x4A), ("zp", 0x46), ("zpx", 0x56), ("abs", 0x4E), ("absx", 0x5E)])
_op("ORA", [("imm", 0x09), ("zp", 0x05), ("zpx", 0x15), ("abs", 0x0D), ("absx", 0x1D), ("absy", 0x19), ("indx", 0x01), ("indy", 0x11)])
_op("ROL", [("acc", 0x2A), ("zp", 0x26), ("zpx", 0x36), ("abs", 0x2E), ("absx", 0x3E)])
_op("ROR", [("acc", 0x6A), ("zp", 0x66), ("zpx", 0x76), ("abs", 0x6E), ("absx", 0x7E)])
_op("SBC", [("imm", 0xE9), ("zp", 0xE5), ("zpx", 0xF5), ("abs", 0xED), ("absx", 0xFD), ("absy", 0xF9), ("indx", 0xE1), ("indy", 0xF1)])
_op("STA", [("zp", 0x85), ("zpx", 0x95), ("abs", 0x8D), ("absx", 0x9D), ("absy", 0x99), ("indx", 0x81), ("indy", 0x91)])
_op("STX", [("zp", 0x86), ("zpy", 0x96), ("abs", 0x8E)])
_op("STY", [("zp", 0x84), ("zpx", 0x94), ("abs", 0x8C)])
assert len(OPS) == 151, len(OPS)

# ------------------------------------------------------- known addresses
KNOWN = {
    0x0314: "CINV", 0x0315: "CINV+1", 0x0316: "CBINV", 0x0317: "CBINV+1",
    0x0318: "NMINV", 0x0319: "NMINV+1",
    # KERNAL jump table
    0xFF81: "K_CINT", 0xFF84: "K_IOINIT", 0xFF87: "K_RAMTAS", 0xFF8A: "K_RESTOR",
    0xFF8D: "K_VECTOR", 0xFF90: "K_SETMSG", 0xFFB7: "K_READST", 0xFFBA: "K_SETLFS",
    0xFFBD: "K_SETNAM", 0xFFC0: "K_OPEN", 0xFFC3: "K_CLOSE", 0xFFC6: "K_CHKIN",
    0xFFC9: "K_CHKOUT", 0xFFCC: "K_CLRCHN", 0xFFCF: "K_CHRIN", 0xFFD2: "K_CHROUT",
    0xFFD5: "K_LOAD", 0xFFD8: "K_SAVE", 0xFFDB: "K_SETTIM", 0xFFDE: "K_RDTIM",
    0xFFE1: "K_STOP", 0xFFE4: "K_GETIN", 0xFFE7: "K_CLALL", 0xFFF0: "K_PLOT",
    # VIC-20 KERNAL internals
    0xFD52: "K_RESTOR_ROM", 0xFD8D: "K_RAMTAS_ROM", 0xFDF9: "K_IOINIT_ROM",
    0xE518: "K_CINT_ROM", 0xEABF: "K_IRQ_ROM",
}
VIC_NAMES = ["HORIZ", "VERT", "COLS", "ROWS", "RASTER", "MEMPTR", "LPENX", "LPENY",
             "POTX", "POTY", "VOICE1", "VOICE2", "VOICE3", "NOISE", "VOLUME", "COLOR"]
for i, n in enumerate(VIC_NAMES):
    KNOWN[0x9000 + i] = "VIC_" + n
VIA_NAMES = ["PB", "PA", "DDRB", "DDRA", "T1CL", "T1CH", "T1LL", "T1LH",
             "T2CL", "T2CH", "SR", "ACR", "PCR", "IFR", "IER", "PA2"]
for i, n in enumerate(VIA_NAMES):
    KNOWN[0x9110 + i] = "VIA1_" + n
    KNOWN[0x9120 + i] = "VIA2_" + n


class Image:
    def __init__(self):
        self.mem = {}
        self.block_of = {}
        self.ranges = {}
        for b in BLOCKS:
            data = open(os.path.join(ROOT, b + ".prg"), "rb").read()
            load = data[0] | (data[1] << 8)
            body = data[2:]
            self.ranges[b] = (load, load + len(body))
            for i, v in enumerate(body):
                self.mem[load + i] = v
                self.block_of[load + i] = b

    def has(self, a):
        return a in self.mem


def decode(img, pc):
    """Return (mnemonic, mode, operand_value, length) or None if not decodable."""
    op = img.mem.get(pc)
    if op is None or op not in OPS:
        return None
    mn, mode = OPS[op]
    size = SIZES[mode]
    if any(not img.has(pc + 1 + i) for i in range(size)):
        return None
    if img.block_of[pc] != img.block_of.get(pc + size):
        return None
    if size == 1:
        val = img.mem[pc + 1]
        if mode == "rel":
            val = (pc + 2 + (val - 256 if val >= 128 else val)) & 0xFFFF
    elif size == 2:
        val = img.mem[pc + 1] | (img.mem[pc + 2] << 8)
    else:
        val = None
    return mn, mode, val, 1 + size


def trace(img, seeds):
    insn = {}          # start addr -> decoded tuple
    owner = {}         # byte addr -> instruction start
    refs = {}          # target addr -> set of kinds ("jsr","jmp","br")
    pending = list(seeds)
    for s, kind in seeds:
        refs.setdefault(s, set()).add(kind)
    pending = [s for s, _ in seeds]
    while pending:
        pc = pending.pop()
        while True:
            if pc in insn:
                break
            d = decode(img, pc)
            if d is None:
                break
            mn, mode, val, ln = d
            # never treat BRK as code; it is nearly always data in this game
            if mn == "BRK":
                break
            # stop on overlap with an existing instruction
            if any((pc + i) in owner for i in range(ln)):
                break
            insn[pc] = d
            for i in range(ln):
                owner[pc + i] = pc
            if mn == "JSR":
                refs.setdefault(val, set()).add("jsr")
                if img.has(val):
                    pending.append(val)
            elif mn == "JMP" and mode == "abs":
                refs.setdefault(val, set()).add("jmp")
                if img.has(val):
                    pending.append(val)
                break
            elif mode == "rel":
                refs.setdefault(val, set()).add("br")
                if img.has(val):
                    pending.append(val)
            if mn in ("RTS", "RTI") or (mn == "JMP"):
                break
            pc += ln
    return insn, owner, refs


def find_vector_seeds(img, insn):
    """Spot LDA #lo / STA $0314 ... LDA #hi / STA $0315 style vector setups.
    Returns {target: [(addr_of_lo_insn, addr_of_hi_insn)]}."""
    found = {}
    starts = sorted(insn)
    for vec in (0x0314, 0x0316, 0x0318):
        lo_sets, hi_sets = [], []
        for i, a in enumerate(starts):
            mn, mode, val, ln = insn[a]
            if mn in ("STA", "STX", "STY") and mode == "abs" and val in (vec, vec + 1):
                reg = mn[2]
                # look back up to 4 instructions for the matching immediate load
                for b in reversed(starts[max(0, i - 4):i]):
                    bm, bmode, bval, _ = insn[b]
                    if bm == "LD" + reg and bmode == "imm":
                        (lo_sets if val == vec else hi_sets).append((a, b, bval))
                        break
                    if bm.startswith("LD" + reg) or bm in ("T%sA" % reg, "TA" + reg):
                        break
        for (sa, la, lv) in lo_sets:
            # pair with the nearest hi store
            near = [h for h in hi_sets if abs(h[0] - sa) < 16]
            if near:
                ha, hl, hv = min(near, key=lambda h: abs(h[0] - sa))
                tgt = lv | (hv << 8)
                found.setdefault(tgt, []).append((la, hl))
    return found


def build():
    img = Image()
    a000_lo, a000_hi = img.ranges["a000"]
    cold = img.mem[0xA000] | (img.mem[0xA001] << 8)
    warm = img.mem[0xA002] | (img.mem[0xA003] << 8)
    seeds = [(cold, "jmp"), (warm, "jmp")]

    # iterate: trace, then add any vector targets discovered, until stable
    vectors = {}
    while True:
        insn, owner, refs = trace(img, seeds)
        vectors = find_vector_seeds(img, insn)
        new = [(t, "jsr") for t in vectors if img.has(t) and t not in insn]
        if not new:
            break
        seeds += new

    # ---------------------------------------------------------- labelling
    data_refs = set()
    for a, (mn, mode, val, ln) in insn.items():
        if mode in ("abs", "absx", "absy", "ind", "zp", "zpx", "zpy", "indx", "indy"):
            data_refs.add(val)
    for t in vectors:
        refs.setdefault(t, set()).add("jsr")

    imm_label = {}  # insn addr -> "<label" / ">label"
    for t, pairs in vectors.items():
        for la, ha in pairs:
            imm_label[la] = ("<", t)
            imm_label[ha] = (">", t)

    names = {}
    def base_name(a):
        kinds = refs.get(a, set())
        if a in KNOWN:
            return KNOWN[a]
        if a < 0x100:
            return "z%02X" % a
        if "jsr" in kinds:
            return "s%04X" % a
        if "jmp" in kinds:
            return "j%04X" % a
        if "br" in kinds:
            return "b%04X" % a
        return "a%04X" % a

    all_targets = set(refs) | data_refs | {t for t in vectors}
    for a in all_targets:
        names[a] = base_name(a)

    # Where may a label be *placed* inside the image? At instruction starts,
    # or at data bytes that are not inside an instruction.
    def placeable(a):
        return img.has(a) and (a in insn or a not in owner)

    def ref(a):
        """Expression for address a."""
        if a in KNOWN:
            return KNOWN[a]
        if img.has(a) and a in owner and owner[a] != a:
            base = owner[a]
            names.setdefault(base, base_name(base))
            return "%s+%d" % (names[base], a - base)
        return names.setdefault(a, base_name(a))

    placed = {a for a in names if placeable(a)}
    # every instruction-start label referenced via "+k" is also placed
    for a in list(names):
        if img.has(a) and a in insn:
            placed.add(a)

    # ---------------------------------------------------------- emitting
    os.makedirs(SRC_DIR, exist_ok=True)

    common = ["; Cheese and Onion - shared equates (generated by tools/disasm.py)", ""]
    common.append("; ---- VIC-20 system addresses")
    for a in sorted(KNOWN):
        if "+" in KNOWN[a]:
            continue
        common.append("%-14s = $%04X" % (KNOWN[a], a))
    ext = sorted(a for a in names if not img.has(a) and a not in KNOWN)
    common.append("")
    common.append("; ---- RAM outside the game image (zero page, screen, colour RAM...)")
    for a in ext:
        common.append("%-14s = $%s" % (names[a], ("%02X" % a) if a < 0x100 else ("%04X" % a)))
    with open(os.path.join(SRC_DIR, "common.inc"), "w", newline="\r\n") as f:
        f.write("\n".join(common) + "\n")

    stats = {}
    for b in BLOCKS:
        lo, hi = img.ranges[b]
        out = []
        out.append("; Cheese and Onion - block $%04X-$%04X (generated by tools/disasm.py)" % (lo, hi - 1))
        out.append("; Rebuild: acme -f plain -o build\\%s.prg src\\%s.asm" % (b, b))
        out.append("")
        out.append("        !cpu 6502")
        out.append('        !source "common.inc"')
        imports = sorted(a for a in placed if img.block_of.get(a) != b and a in names
                         and _referenced_from(b, a, insn, img, imm_label))
        if imports:
            out.append("")
            out.append("; ---- labels defined in other blocks")
            for a in imports:
                out.append("%-14s = $%04X" % (names[a], a))
        out.append("")
        out.append("        * = $%04X - 2" % lo)
        out.append("        !word $%04X          ; .prg load address" % lo)
        out.append("        * = $%04X" % lo)
        out.append("")

        code_bytes = 0
        pc = lo
        while pc < hi:
            label = names[pc] if (pc in placed and pc in names) else None
            if pc in insn:
                mn, mode, val, ln = insn[pc]
                code_bytes += ln
                if label and (refs.get(pc) & {"jsr"} if refs.get(pc) else False):
                    out.append("")
                text = fmt_insn(pc, mn, mode, val, ref, imm_label)
                bytes_hex = " ".join("%02X" % img.mem[pc + i] for i in range(ln))
                out.append("%-10s%-48s; %04X  %s" % (label or "", text, pc, bytes_hex))
                pc += ln
                if mn in ("RTS", "RTI", "JMP"):
                    out.append("")
                continue
            # data run: until next instruction, next placed label, or 8 bytes
            run = [img.mem[pc]]
            start = pc
            pc += 1
            while pc < hi and pc not in insn and not (pc in placed and pc in names) and len(run) < 8:
                run.append(img.mem[pc])
                pc += 1
            txt = "".join(chr(c) if 0x20 <= c <= 0x5A else "." for c in run)
            comment = "; %04X" % start
            if sum(1 for c in run if 0x41 <= c <= 0x5A) >= 4:
                comment += '  "%s"' % txt
            out.append("%-10s%-48s%s" % (label or "", "        !byte " + ",".join("$%02X" % c for c in run), comment))
        with open(os.path.join(SRC_DIR, b + ".asm"), "w", newline="\r\n") as f:
            f.write("\n".join(out) + "\n")
        stats[b] = (code_bytes, hi - lo)

    with open(os.path.join(SRC_DIR, "README.txt"), "w", newline="\r\n") as f:
        f.write(README)
    for b, (c, t) in stats.items():
        print("block %s: %5d of %5d bytes traced as code (%d%%)" % (b, c, t, 100 * c // t))


def _referenced_from(block, a, insn, img, imm_label):
    for pc, (mn, mode, val, ln) in insn.items():
        if img.block_of[pc] != block:
            continue
        if val is not None and mode != "imm":
            tgt = val
            if tgt == a or (tgt in insn_owner_cache(insn) and insn_owner_cache(insn)[tgt] == a):
                return True
        if pc in imm_label and imm_label[pc][1] == a:
            return True
    return False


_OWNER = {}
def insn_owner_cache(insn):
    if not _OWNER:
        for s, d in insn.items():
            for i in range(d[3]):
                _OWNER[s + i] = s
    return _OWNER


def fmt_insn(pc, mn, mode, val, ref, imm_label):
    if mode == "imp":
        return "        " + mn
    if mode == "acc":
        return "        " + mn
    if mode == "imm":
        if pc in imm_label:
            hl, t = imm_label[pc]
            return "        %s #%s%s" % (mn, hl, ref(t))
        return "        %s #$%02X" % (mn, val)
    r = ref(val)
    force = "+2" if (mode in ("abs", "absx", "absy") and val < 0x100) else ""
    m = mn + force
    return "        " + {
        "zp": "%s %s", "abs": "%s %s", "rel": "%s %s",
        "zpx": "%s %s,X", "absx": "%s %s,X",
        "zpy": "%s %s,Y", "absy": "%s %s,Y",
        "indx": "%s (%s,X)", "indy": "%s (%s),Y", "ind": "%s (%s)",
    }[mode] % (m, r)


README = """Cheese and Onion - VIC-20 source (regenerated)

These files are generated by tools/disasm.py from the original .prg blocks,
which match the files on vic20_cheese_and_onion_32k.d64 exactly.

  common.inc   VIC/VIA/KERNAL names and RAM addresses outside the game
  2000.asm     main code            ($2000-$3FFF)
  4000.asm     more game code       ($4000-$5FFF)
  6000.asm     graphics and data    ($6000-$7FFF)
  a000.asm     autostart cartridge  ($A000-$BFFF), cold start at $A00C

Code is found by following execution from the cartridge entry point (plus
IRQ/BRK/NMI vectors the game installs). Anything not reached that way is
written as !byte data, so every byte is preserved even where code is not
yet recognised. Each instruction line ends with its address and raw bytes.

Label prefixes: sXXXX subroutine, jXXXX jump target, bXXXX branch target,
aXXXX data address, zXX zero page. "LDA+2" forces ACME to keep a 3-byte
absolute instruction where the original used one for a zero-page address.

Build and verify with build.bat in the project folder.
"""

if __name__ == "__main__":
    build()
