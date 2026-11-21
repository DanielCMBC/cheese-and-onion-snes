"""Write the internal checksum into a LoROM .sfc file.

Usage:  python tools/snes_checksum.py build/cheese_and_onion.sfc
"""
import sys

path = sys.argv[1]
rom = bytearray(open(path, "rb").read())
if len(rom) < 0x8000 or len(rom) & (len(rom) - 1):
    sys.exit("expected a power-of-two size of at least 32 KB, got %d" % len(rom))
HDR = 0x7FC0
rom[HDR + 0x1C:HDR + 0x20] = b"\xFF\xFF\x00\x00"   # complement + checksum placeholders
total = sum(rom) & 0xFFFF
rom[HDR + 0x1E:HDR + 0x20] = total.to_bytes(2, "little")
rom[HDR + 0x1C:HDR + 0x1E] = (total ^ 0xFFFF).to_bytes(2, "little")
open(path, "wb").write(rom)
print("%s: %d KB, checksum $%04X" % (path, len(rom) // 1024, total))
