; Cheese and Onion SNES - addresses shared by the boot ROM (main.asm)
; and the bank $7E runtime (runtime.asm).
;
; Bank $7E is the VIC-20's 64K address space: the game runs there in 6502
; emulation mode with program and data bank $7E. Areas the VIC-20 game never
; touches hold the runtime:
;
;   $7E:8000-$8FFF  runtime code and tables      (VIC-20 character ROM area)
;   $7E:9800-$9FFF  BG1 tilemap staging, 2 KB    (VIC-20 I/O expansion area)
;   $7E:C000-$C9FF  runtime variables and tables (VIC-20 BASIC ROM area)
;   $7E:D000-$DFFF  hires plane, character shadow (VIC-20 BASIC ROM area)
;   $7E:E000-$E7FF  multicolour plane 0          (VIC-20 KERNAL ROM area; the game only
;   $7E:F000-$F7FF  multicolour plane 1           uses $EB1E SCNKEY and the $EDE4 table)

; ---- runtime entry points (jump table at the start of runtime.asm)
RT_RTI          = $8000         ; RTI, executed in bank $7E
RT_WAIT_RASTER  = $8001         ; replaces the game's raster wait at $2000
RT_GET_RASTER   = $8004         ; replaces LDA $9004 at $5D5B
RT_CINT         = $8007         ; KERNAL CINT stand-in: VIC registers to PAL defaults
RT_SCNKEY       = $800A         ; KERNAL SCNKEY ($EB1E) stand-in: $C5/$CB = key from the joypad
RT_SET_COLS     = $800D         ; replaces the game's 20 "STA $9002": store, then switch window 2

; ---- staging areas
MAP_STAGE       = $9800         ; 32x32 tilemap words (only 2*rows lines used)
VAR             = $C000
HIRES_USED      = $C100         ; [code] != 0: some hires cell shows this character
MC_USED         = $C200         ; [code] != 0: some multicolour cell shows it
FORCE           = $C300         ; [code] != 0: convert even if the bytes look unchanged
RING            = $C400         ; character codes waiting for upload (ring buffer)
PAL_STAGE       = $C500         ; 8 palettes x 4 colours, BGR555
CHARBUF         = $C540         ; 16 bytes: the character being converted
WIN_HDMA        = $C580         ; window HDMA table, rebuilt by the NMI handler every frame
SH_SCR          = $C600         ; shadow of screen RAM (512)
SH_COL          = $C800         ; shadow of colour RAM (512)
MAPOFF          = $CA00         ; [cell] word: byte offset of the cell's top tile in MAP_STAGE
USED_LIST       = $CE00         ; character codes shown anywhere on screen
HOT             = $CF00         ; [code] passes left before a quiet character is only checked every 4th pass

; converted characters, codes 0-127, one byte per character line (index = code*16 + line,
; the same index as the VIC-20 character data, so one register walks all of them)
CHAR_SHADOW     = $D800         ; last converted character data (2 KB)
HI_P1           = $D000         ; hires tiles, bitplane 1 (plane 0 stays 0 in VRAM)
MC_P0           = $E000         ; multicolour tiles, bitplane 0
MC_P1           = $F000         ; multicolour tiles, bitplane 1
MAX_CODES       = 128

; ---- variables (VAR + n)
rt_target       = VAR + $00     ; raster value the game is waiting for
rt_cur          = VAR + $01
rt_vlo          = VAR + $02
st_state        = VAR + $03     ; 0 = scanning the screen, 1 = scanning characters
st_row          = VAR + $04
st_code         = VAR + $05
force_map       = VAR + $06
vis_cols        = VAR + $07     ; last non-zero column count written to $9002
cur_rows        = VAR + $08
rev             = VAR + $09     ; $FF in VIC reverse mode
ring_head       = VAR + $0A     ; written by the runtime
ring_tail       = VAR + $0B     ; written by the NMI handler
map_dirty       = VAR + $0C
pal_dirty       = VAR + $0D
cell            = VAR + $0E     ; word
cnt             = VAR + $10
tmp             = VAR + $11
changed         = VAR + $12
code_tmp        = VAR + $14     ; word (high byte kept 0)
colr_tmp        = VAR + $16
hi_tmp          = VAR + $17
cols_now        = VAR + $18
v_bg            = VAR + $19
v_border        = VAR + $1A
v_aux           = VAR + $1B
pal_p           = VAR + $1C
w16             = VAR + $1E     ; word
nmi_code        = VAR + $20     ; word, NMI handler scratch
nmi_c16         = VAR + $22     ; word
nmi_c32         = VAR + $24     ; word
nmi_budget      = VAR + $26
pad_pa          = VAR + $27
key_code        = VAR + $28     ; VIC-20 key matrix code the NMI derived from the joypad ($40 = none)
ncells          = VAR + $2A     ; word: columns * rows
cell_pos        = VAR + $2C     ; word: next cell to compare
list_len        = VAR + $2E     ; word
list_pos        = VAR + $30     ; word
lb_i            = VAR + $32     ; word: list rebuild / layout step position
mo_row          = VAR + $34     ; layout step: row and column of cell lb_i
mo_col          = VAR + $35
list_dirty      = VAR + $36     ; a character started being shown: rebuild USED_LIST
skip_start      = VAR + $37     ; the layout step already ran pass_start for this pass
slow_count      = VAR + $38
conv_count      = VAR + $39
last_cols       = VAR + $3A     ; layout signature
last_rows       = VAR + $3B
last_scr        = VAR + $3C
layout_phase    = VAR + $3D
scr_hi          = VAR + $3E
col_hi          = VAR + $3F
pass_ctr        = VAR + $40
cur_hires       = VAR + $41     ; the character being checked is shown in hires / multicolour
cur_mc          = VAR + $42
pairs           = VAR + $43
forced          = VAR + $44
last_900e       = VAR + $45     ; palettes are rebuilt only when $900E/$900F change
last_900f       = VAR + $46
d_ts            = VAR + $48     ; word: VIC raster line where text line 0 starts
d_te            = VAR + $4A     ; word: ... and where the text ends
d_tmp           = VAR + $4C     ; word
d_top           = VAR + $4E     ; word: first visible VIC line
d_bot           = VAR + $50     ; word: first VIC line no longer visible
d_left          = VAR + $52     ; word: SNES x of text column 0 (may be negative)
d_right         = VAR + $54     ; word
d_idx           = VAR + $56     ; word: write position in WIN_HDMA
irq_flag        = VAR + $58     ; set by the timer IRQ handler
t_lo            = VAR + $5A     ; SNES line (low 8 bits) for the timer IRQ
snd_seq         = VAR + $5C     ; message counter for the sound CPU
layout_hold     = VAR + $5D     ; screen layout just changed: keep the picture black until it is converted
irq_mode        = VAR + $5E     ; timer IRQ: 0 = end a raster wait, 1 = copy $9002 into window 2
irq2_pending    = VAR + $5F     ; the line-end timer IRQ is still to come
t_hi            = VAR + $60
frame_go        = VAR + $61     ; the display just opened: sweep the hot characters now
saw_open        = VAR + $62     ; the display opened since the last vblank
win2_open       = VAR + $63     ; window 2 (the raster split) is open
hot_pos         = VAR + $64     ; word: position of the hot sweep in USED_LIST

; Colour window = window 1 AND window 2. Window 2 spans the full width and is
; inverted (empty) while the game has the display closed ($9002 columns = 0).
WOBJ_OPEN       = $A0
WOBJ_CLOSED     = $E0
IRQ_DOT         = 256           ; line-end timer IRQ; with its latency the write lands in the horizontal blank



; ---- VIC-20 hardware, as RAM in bank $7E
VIC             = $9000
VIA1_PA         = $9111         ; joystick: bit2 up, bit3 down, bit4 left, bit5 fire (0 = pressed)
VIA2_PB         = $9120         ; joystick: bit7 right (0 = pressed)
COLOUR_RAM      = $9400
CINV            = $0314         ; the game keeps its raster target here
KEY_NOW         = $C5           ; KERNAL: matrix code of the key held now
KEY_LAST        = $CB           ; KERNAL: previous key
KEY_F1          = $27           ; VIC-20 matrix code for F1 ("PRESS F1 TO MENU")
KEY_NONE        = $40
KERNAL_PAL_VIC  = $EDE4         ; KERNAL table of VIC defaults; the game reads it to detect PAL/NTSC
