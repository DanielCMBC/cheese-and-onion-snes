# Cheese and Onion — VIC-20 to SNES

The VIC-20 game (32K expansion) and its SNES port. The SNES ROM runs the
original 6502 code unchanged in WRAM bank `$7E` (65816 in 6502 emulation mode,
PAL timing), with a small runtime that turns the VIC-20's screen, character
set, colour RAM, raster split and sound registers into SNES graphics and audio.

## Build

```
build.bat        rebuild the VIC-20 game from src\ and check it is byte-identical
build_snes.bat   build build\cheese_and_onion.sfc (runs build.bat first)
```

Needs Python 3 with Pillow. `acme.exe` (ACME 0.97) is included. For the VICE
tools, unpack VICE 3.8 (GTK3, win64) into `GTK3VICE-3.8-win64\`.

## Layout

| Path | What |
|---|---|
| `2000.prg` … `a000.prg`, `loader.prg.prg`, `vic20_cheese_and_onion_32k.d64` | the original game |
| `src/` | regenerated VIC-20 source (`tools/disasm.py`), rebuilds byte-for-byte |
| `snes/main.asm` | SNES boot, vblank uploads, joypad, sound handoff, IRQ handler |
| `snes/runtime.asm` | runtime in bank `$7E`: raster wait, `$9002` hook, screen/character conversion |
| `snes/shared.inc` | memory map shared by both |
| `tools/vic2snes.py` | tables and patch lists for the ROM |
| `tools/spc_build.py` | SPC700 sound driver (assembled in Python) |
| `tools/*.ps1`, `*.lua` | VICE/Mesen capture and comparison tools |
| `assets/` | captured reference data (memory dumps, VICE screenshots) |
| `*.tas` | the older disassembly (does not rebuild the game; kept for reference) |

## Controls (SNES)

D-pad = joystick, B / Y / A / X = fire, Start = F1.
