; Cheese and Onion - SNES port
; Milestone 3: run the game's own code.
;
; Boot: copy the four VIC-20 blocks into WRAM bank $7E at their VIC-20
; addresses, copy the runtime to $7E:8000, put KERNAL stand-ins where the game
; calls the KERNAL, patch the two raster reads, then jump to the cartridge cold
; start $7E:A00C in 6502 emulation mode with data bank $7E.
;
; Every frame the NMI handler uploads what the runtime converted (tiles,
; tilemap, palettes) and turns the SNES joypad into VIC-20 joystick bits.
;
;   VIC-20                          SNES (mode 0, BG1, 2bpp)
;   char code c, 8x16               tiles 2c (top) and 2c+1 (bottom)
;   hires char  (colour bit 3 = 0)  tiles 0-511:   bit 1 -> colour index 2
;   multicolour (colour bit 3 = 1)  tiles 512-1023: pair value = colour index
;   colour RAM bits 0-2 (fg)        BG palette 0-7 = [background, border, fg, aux]
;   raster split (cols on/off)      colour window + HDMA, black outside
;
; LoROM, 64 KB, PAL (312 lines, like the PAL VIC-20).
;   bank $00: boot code, NMI, runtime image, header
;   bank $01: the game, $2000-$7FFF then $A000-$BFFF
; Build: build_snes.bat

        !cpu 65816
        !source "shared.inc"
        !source "gen/vic.inc"
        !source "gen/spc.inc"

; ---- PPU / CPU registers
INIDISP = $2100
OBSEL   = $2101
BGMODE  = $2105
BG1SC   = $2107
BG12NBA = $210B
BG1HOFS = $210D
BG1VOFS = $210E
VMAIN   = $2115
VMADDL  = $2116
VMDATAL = $2118
VMDATAH = $2119
CGADD   = $2121
CGDATA  = $2122
WOBJSEL = $2125
WH0     = $2126
TM      = $212C
CGWSEL  = $2130
SETINI  = $2133
WMDATA  = $2180
WMADDL  = $2181
WMADDM  = $2182
WMADDH  = $2183
NMITIMEN = $4200
RDNMI   = $4210
JOY1L   = $4218
JOY1H   = $4219
MDMAEN  = $420B
HDMAEN  = $420C
MEMSEL  = $420D
DMAP0   = $4300
BBAD0   = $4301
A1T0L   = $4302
A1B0    = $4304
DAS0L   = $4305
DMAP1   = $4310
BBAD1   = $4311
A1T1L   = $4312
A1B1    = $4314

; ---- VRAM layout (word addresses)
VRAM_BG1_MAP   = $0000
VRAM_HIRES     = $1000          ; tiles 0-511
VRAM_MC        = $2000          ; tiles 512-1023

GAME_BANK      = $01

        * = 0
        !pseudopc $8000 {

; =============================================================== reset
reset
        sei
        clc
        xce
        rep #$38
        !al
        !rl
        ldx #$01FF              ; stack in page 1: boot restores $0000-$00FF and $0200-$1FFF
        txs
        lda #$0000
        tcd
        sep #$20
        !as
        pha
        plb                     ; data bank $00

        lda #$8F
        sta INIDISP
        stz NMITIMEN
        stz HDMAEN
        stz MEMSEL

        ; ---- clear all 128 KB of WRAM (this also wipes the stack, so no JSR yet)
        ldx #$0000
        stx WMADDL
        stz WMADDH
        lda #$08                ; fixed source, one register
        sta DMAP0
        lda #<WMDATA
        sta BBAD0
        ldx #zero
        stx A1T0L
        stz A1B0
        ldx #$0000              ; 64 KB
        stx DAS0L
        lda #$01
        sta MDMAEN              ; $7E:0000-$FFFF
        ldx #$0000
        stx DAS0L
        lda #$01
        sta MDMAEN              ; $7F:0000-$FFFF

        jsr clear_ppu

        ; ---- the game: $01:8000 -> $7E:2000 (24 KB), $01:E000 -> $7E:A000 (8 KB)
        ldx #$2000
        lda #$7E
        jsr wram_at
        ldx #game_lo
        lda #GAME_BANK
        ldy #$6000
        jsr copy_to_wram
        ldx #$A000
        lda #$7E
        jsr wram_at
        ldx #game_hi
        lda #GAME_BANK
        ldy #$2000
        jsr copy_to_wram

        ; ---- runtime: -> $7E:8000
        ldx #$8000
        lda #$7E
        jsr wram_at
        ldx #runtime_image
        lda #$00
        ldy #runtime_image_end - runtime_image
        jsr copy_to_wram

        ; ---- the state the VIC-20 KERNAL leaves (captured in VICE at $A019):
        ;      zero page, pages 2-3, screen RAM, VIC registers, colour RAM
        ldx #$0000
        lda #$7E
        jsr wram_at
        ldx #ks_low
        lda #$00
        ldy #$0100
        jsr copy_to_wram        ; $0000-$00FF
        ldx #$0200
        lda #$7E
        jsr wram_at
        ldx #ks_low + $0200
        lda #$00
        ldy #$1E00
        jsr copy_to_wram        ; $0200-$1FFF (page 1 is the live stack)
        ldx #VIC
        lda #$7E
        jsr wram_at
        ldx #ks_vic
        lda #$00
        ldy #16
        jsr copy_to_wram
        ldx #COLOUR_RAM
        lda #$7E
        jsr wram_at
        ldx #ks_colour
        lda #$00
        ldy #$0400
        jsr copy_to_wram

        ; ---- KERNAL stand-ins and the KERNAL's PAL VIC table (the game reads $EDE4).
        ;      RAMTAS/RESTOR/IOINIT/CINT are skipped by starting at $A019; the RTS
        ;      stand-ins stay as a guard. $E000-$E7FF holds a multicolour plane.
        lda #$60                ; RTS
        sta $7EFD8D             ; RAMTAS (WRAM is already clear)
        sta $7EFD52             ; RESTOR
        sta $7EFDF9             ; IOINIT
        ldx #15
-       lda kernal_pal_vic,x
        sta $7E0000 + KERNAL_PAL_VIC,x
        dex
        bpl -

        lda #$4C                ; $EB1E SCNKEY: JMP RT_SCNKEY
        sta $7EEB1E
        lda #<RT_SCNKEY
        sta $7EEB1F
        lda #>RT_SCNKEY
        sta $7EEB20
        lda #KEY_NONE
        sta $7E0000 + key_code

        ; ---- every STA $9002 -> JSR RT_SET_COLS (store + raster split on the SNES)
        ldy #$0000
-       ldx cols_sites,y
        lda #$20
        sta $7E0000,x
        lda #<RT_SET_COLS
        sta $7E0001,x
        lda #>RT_SET_COLS
        sta $7E0002,x
        iny
        iny
        cpy #COLS_SITES * 2
        bne -

        ; ---- the two raster patches
        lda #$4C                ; $2000: JMP RT_WAIT_RASTER
        sta $7E2000
        lda #<RT_WAIT_RASTER
        sta $7E2001
        lda #>RT_WAIT_RASTER
        sta $7E2002
        lda #$20                ; $5D5B: JSR RT_GET_RASTER
        sta $7E5D5B
        lda #<RT_GET_RASTER
        sta $7E5D5C
        lda #>RT_GET_RASTER
        sta $7E5D5D

        ; ---- idle joystick, first screen pass rebuilds everything
        lda #$FF
        sta $7E0000 + VIA1_PA
        sta $7E0000 + VIA2_PB
        lda #1
        sta $7E0000 + force_map

        jsr setup_display
        jsr spc_upload          ; sound driver (tools/spc_build.py)

        lda #$81
        sta NMITIMEN            ; NMI + automatic joypad reading
        lda #$0F
        sta INIDISP

        ; ---- into the game: emulation mode, data bank $7E, stack $01FF.
        ;      $A019 is the cold start right after its four KERNAL calls.
        lda #$7E
        pha
        plb
        sep #$30
        !rs
        sec
        xce
        ldx #$FF
        txs
        jml $7EA019

        !rl

; ======================================================= boot helpers
; WRAM port address = A:X
wram_at
        stx WMADDL
        sta WMADDH
        rts

; DMA Y bytes from A:X to the WRAM port
copy_to_wram
        stx A1T0L
        sta A1B0
        sty DAS0L
        stz DMAP0               ; one register, increment source
        lda #<WMDATA
        sta BBAD0
        lda #$01
        sta MDMAEN
        rts

; Upload the SPC700 sound driver through the sound CPU's boot ROM, then start it.
APUIO0  = $2140
APUIO1  = $2141
APUIO2  = $2142
spc_upload
-       lda APUIO0              ; boot ROM ready: $AA, $BB
        cmp #$AA
        bne -
        lda APUIO1
        cmp #$BB
        bne -
        ldx #SPC_LOAD
        stx APUIO2              ; destination
        lda #$01
        sta APUIO1              ; non-zero: data follows
        lda #$CC
        sta APUIO0
-       cmp APUIO0
        bne -
        ldy #$0000
.next   lda spc_image,y
        sta APUIO1
        tya                     ; byte counter (low 8 bits)
        sta APUIO0
-       cmp APUIO0
        bne -
        iny
        cpy #SPC_SIZE
        bne .next
        ldx #SPC_LOAD
        stx APUIO2              ; execution address
        stz APUIO1              ; zero: run
        tya
        clc
        adc #2
        sta APUIO0
-       cmp APUIO0
        bne -
        rts

setup_display
        stz BGMODE              ; mode 0
        lda #(VRAM_BG1_MAP >> 8) & $FC
        sta BG1SC
        lda #(VRAM_HIRES >> 12)
        sta BG12NBA
        lda #$01
        sta TM
        lda #WOBJ_CLOSED
        sta WOBJSEL             ; colour window = window 1 and window 2 ...
        lda #$04
        sta $212B               ; ... combined with AND (WOBJLOG)
        lda #$60                ; black outside the colour window, and colour math
        sta CGWSEL              ; only there (it is prevented inside the window)
        lda #$21                ; add the fixed colour to BG1 and the backdrop:
        sta $2131               ; outside the picture = the VIC border colour (CGADSUB)
        lda #$01                ; HDMA channel 1 -> WH0/WH1
        sta DMAP1
        lda #<WH0
        sta BBAD1
        ldx #WIN_HDMA           ; table in WRAM, rebuilt every vblank (empty until then)
        stx A1T1L
        lda #$7E
        sta A1B1
        lda #$FF                ; no windows yet: everything black
        sta WH0
        stz $2127
        lda #<IRQ_DOT           ; timer IRQ dot (the line is set by the raster wait)
        sta $4207
        lda #>IRQ_DOT
        sta $4208
        stz $2128               ; window 2: full width (inverted while closed)
        lda #$FF
        sta $2129
        lda #$02
        sta HDMAEN
        rts

; Zero the PPU registers we do not set explicitly, and all of VRAM/CGRAM.
clear_ppu
        ldx #OBSEL
-       stz $00,x
        inx
        cpx #SETINI + 1
        bne -
        lda #$80
        sta VMAIN
        ldx #$0000
        stx VMADDL
        lda #$09
        sta DMAP0
        lda #<VMDATAL
        sta BBAD0
        ldx #zero
        stx A1T0L
        stz A1B0
        ldx #$0000
        stx DAS0L
        lda #$01
        sta MDMAEN
        stz CGADD
        lda #$08
        sta DMAP0
        lda #<CGDATA
        sta BBAD0
        ldx #zero
        stx A1T0L
        stz A1B0
        ldx #512
        stx DAS0L
        lda #$01
        sta MDMAEN
        rts

zero    !word 0

; ======================================================= interrupts
; NMI while the game (or the runtime in emulation mode) runs: K was set to 0
; and only PC/P were pushed, so finish with RTI from bank $7E.
nmi_emu
        clc
        xce
        rep #$30
        !al
        pha
        phx
        phy
        phb
        jsr nmi_body
        rep #$30
        !al
        plb
        ply
        plx
        pla
        sep #$30
        sec
        xce
        jml $7E0000 + RT_RTI

; NMI while the runtime is in native mode: an ordinary native interrupt.
nmi_native
        rep #$30
        !al
        pha
        phx
        phy
        phb
        jsr nmi_body
        rep #$30
        !al
        plb
        ply
        plx
        pla
        rti

; Timer IRQ (armed only by the runtime's raster wait): mode 0 ends the wait,
; mode 1 copies $9002 into window 2 at the end of the line.
; Runs in 6502 emulation mode: 8-bit registers.
        !as
        !rs
vec_irq_emu
        pha
        lda $7E0000 + irq_mode
        beq +
        lda $7E0000 + VIC+2     ; mode 1: window 2 follows the game's $9002
        and #$7F
        beq ++
        lda #WOBJ_OPEN
        sta+3 $002125           ; WOBJSEL
        lda $7E0000 + win2_open ; closed -> open: start the hot sweep
        bne +++
        lda #1
        sta $7E0000 + win2_open
        sta $7E0000 + frame_go
        sta $7E0000 + saw_open
        bra +++
++      lda #WOBJ_CLOSED
        sta+3 $002125
        lda #0
        sta $7E0000 + win2_open
+++     lda #0
        sta $7E0000 + irq2_pending
+       lda+3 $004211           ; acknowledge the timer
        lda #$81                ; timer IRQ off: NMI + joypad
        sta+3 $004200
        lda #1
        sta $7E0000 + irq_flag
        pla
        jml $7E0000 + RT_RTI
        !rl
vec_irq_native
        rti

        !as
        !rl
; Upload what the runtime prepared; read the joypad.
nmi_body
        sep #$20
        rep #$10
        lda #$00
        pha
        plb                     ; data bank $00 for the PPU registers
        lda RDNMI
        jsr update_display
        jsr set_border
        lda $7E0000 + saw_open  ; screens without a raster split never "open":
        bne +                   ; sweep the hot characters from vblank instead
        lda #1
        sta $7E0000 + frame_go
+       lda #0
        sta $7E0000 + saw_open

        ; ---- palettes
        lda $7E0000 + pal_dirty
        beq +
        stz CGADD
        stz DMAP0
        lda #<CGDATA
        sta BBAD0
        ldx #PAL_STAGE
        stx A1T0L
        lda #$7E
        sta A1B0
        ldx #8 * 4 * 2          ; 8 palettes x 4 colours
        stx DAS0L
        lda #$01
        sta MDMAEN
        lda #0
        sta $7E0000 + pal_dirty
+
        ; ---- tilemap
        lda #$80
        sta VMAIN
        lda $7E0000 + map_dirty
        beq +
        lda #0
        sta $7E0000 + map_dirty
        ldx #VRAM_BG1_MAP
        stx VMADDL
        lda #$01
        sta DMAP0
        lda #<VMDATAL
        sta BBAD0
        ldx #MAP_STAGE
        stx A1T0L
        lda #$7E
        sta A1B0
        ldx #$0800
        stx DAS0L
        lda #$01
        sta MDMAEN
+
        ; ---- characters converted since the last frame
        lda #48
        sta $7E0000 + nmi_budget
.tile
        lda $7E0000 + ring_tail
        cmp $7E0000 + ring_head
        bne +
        jmp .tiles_done
+
        rep #$20
        !al
        and #$00FF
        tax
        sep #$20
        !as
        lda $7E0000 + RING,x
        rep #$20
        !al
        and #$00FF
        sta $7E0000 + nmi_code
        asl
        asl
        asl
        asl
        sta $7E0000 + nmi_c16   ; code * 16: VRAM word offset and plane offset
        lda $7E0000 + nmi_code
        tax
        sep #$20
        !as
        lda $7E0000 + HIRES_USED,x
        beq +
        lda #$80                ; hires: plane 1 only (high bytes)
        ldy #VRAM_HIRES
        jsr vram_at_code
        lda #<VMDATAH
        ldy #HI_P1
        jsr dma_plane
+       lda $7E0000 + MC_USED,x
        beq +
        lda #$00                ; multicolour plane 0 -> low bytes
        ldy #VRAM_MC
        jsr vram_at_code
        lda #<VMDATAL
        ldy #MC_P0
        jsr dma_plane
        lda #$80                ; multicolour plane 1 -> high bytes
        ldy #VRAM_MC
        jsr vram_at_code
        lda #<VMDATAH
        ldy #MC_P1
        jsr dma_plane
+       lda $7E0000 + ring_tail
        inc
        sta $7E0000 + ring_tail
        lda $7E0000 + nmi_budget
        dec
        sta $7E0000 + nmi_budget
        beq .tiles_done
        jmp .tile
.tiles_done

        ; ---- joypad -> VIC-20 joystick (VIA bits are 0 when pressed)
        lda #$FF
        sta $7E0000 + pad_pa
        lda JOY1H               ; B Y Select Start Up Down Left Right
        bit #$08
        beq +
        lda $7E0000 + pad_pa
        and #$FB                ; up    -> bit 2
        sta $7E0000 + pad_pa
+       lda JOY1H
        bit #$04
        beq +
        lda $7E0000 + pad_pa
        and #$F7                ; down  -> bit 3
        sta $7E0000 + pad_pa
+       lda JOY1H
        bit #$02
        beq +
        lda $7E0000 + pad_pa
        and #$EF                ; left  -> bit 4
        sta $7E0000 + pad_pa
+       lda JOY1H
        and #$C0                ; B, Y
        sta $7E0000 + nmi_code
        lda JOY1L
        and #$C0                ; A, X
        ora $7E0000 + nmi_code
        beq +
        lda $7E0000 + pad_pa
        and #$DF                ; fire  -> bit 5
        sta $7E0000 + pad_pa
+       lda $7E0000 + pad_pa
        sta $7E0000 + VIA1_PA
        lda JOY1H
        and #$01
        beq +
        lda #$7F                ; right -> VIA2 port B bit 7
        bra ++
+       lda #$FF
++      sta $7E0000 + VIA2_PB
        lda JOY1H               ; Start -> F1 key
        and #$10
        beq +
        lda #KEY_F1
        bra ++
+       lda #KEY_NONE
++      sta $7E0000 + key_code

        ; ---- VIC sound registers -> sound CPU (two messages, each echoed)
        lda $7E0000 + VIC+10
        sta $2141
        lda $7E0000 + VIC+11
        sta $2142
        lda $7E0000 + VIC+12
        sta $2143
        lda $7E0000 + snd_seq
        and #$7F
        sta $2140
        ldx #400                ; (bounded: never hang if the driver is not there)
-       cmp $2140
        beq +
        dex
        bne -
+       lda $7E0000 + VIC+13
        sta $2141
        lda $7E0000 + VIC+14
        sta $2142
        lda $7E0000 + snd_seq
        ora #$80
        sta $2140
        ldx #400
-       cmp $2140
        beq +
        dex
        bne -
+       lda $7E0000 + snd_seq
        inc
        sta $7E0000 + snd_seq
        rts

; ---- VIC border colour ($900F bits 0-2) -> the fixed colour that colour math
; adds outside the picture (COLDATA takes red, green and blue as 5-bit values).
        !as
set_border
        lda $7E0000 + VIC+15
        and #$07
        asl
        rep #$20
        !al
        and #$00FF
        tax
        lda border_rgb,x
        sta $7E0000 + d_tmp
        and #$001F
        ora #$0020              ; red
        sep #$20
        !as
        sta $2132
        rep #$20
        !al
        lda $7E0000 + d_tmp
        lsr
        lsr
        lsr
        lsr
        lsr
        and #$001F
        ora #$0040              ; green
        sep #$20
        !as
        sta $2132
        rep #$20
        !al
        lda $7E0000 + d_tmp
        xba
        lsr
        lsr
        and #$001F
        ora #$0080              ; blue
        sep #$20
        !as
        sta $2132
        rts

; ---- VIC position and raster split -> BG1 scroll and the window HDMA table.
; Text line 0 starts on VIC line 2*$9001-1 (calibrated against VICE on the
; title); $9000 counts 4-pixel steps, and $9000 = 4 puts column 0 at SNES x 12.
; Window 1 (this table) = the text area: its lines, and columns*8 pixels from
; column 0. Window 2 = the raster split, opened and closed by the runtime's
; raster wait on the lines where the game writes $9002. Outside both: black.
update_display
        lda $7E0000 + layout_hold   ; new layout not converted yet: keep it black
        beq +
        rep #$20
        !al
        jmp .black
        !as
+       rep #$20
        !al
        lda $7E0000 + VIC+1
        and #$00FF
        asl
        dec
        sta $7E0000 + d_ts
        lda $7E0000 + VIC+3     ; text height = rows * 8 or rows * 16
        and #$007E
        asl
        asl
        sta $7E0000 + d_tmp
        lda $7E0000 + VIC+3
        and #$0001
        beq +
        lda $7E0000 + d_tmp
        asl
        sta $7E0000 + d_tmp
+       lda $7E0000 + d_ts
        clc
        adc $7E0000 + d_tmp
        sta $7E0000 + d_te
        ; window 1 covers the text: VIC lines ts..te, clipped to what the SNES
        ; shows (VIC lines RASTER_OFFSET .. RASTER_OFFSET+224)
        lda $7E0000 + d_ts
        cmp #RASTER_OFFSET
        bcs +
        lda #RASTER_OFFSET
+       sta $7E0000 + d_top
        lda $7E0000 + d_te
        cmp #RASTER_OFFSET + 224
        bcc +
        lda #RASTER_OFFSET + 224
+       sta $7E0000 + d_bot
        ; vertical scroll: SNES line y shows VIC line y + RASTER_OFFSET
        lda #RASTER_OFFSET - 1
        sec
        sbc $7E0000 + d_ts
        and #$03FF
        sep #$20
        !as
        sta BG1VOFS
        xba
        sta BG1VOFS
        rep #$20
        !al
        ; horizontal: left = 4 * $9000 - 4
        lda $7E0000 + VIC
        and #$007F
        asl
        asl
        sec
        sbc #4
        sta $7E0000 + d_left
        eor #$FFFF              ; scroll = -left
        inc
        and #$03FF
        sep #$20
        !as
        sta BG1HOFS
        xba
        sta BG1HOFS
        rep #$20
        !al
        lda $7E0000 + vis_cols
        and #$00FF
        asl
        asl
        asl
        clc
        adc $7E0000 + d_left
        dec
        sta $7E0000 + d_right
        ; clamp the window to 0..255; an empty one means no picture
        lda $7E0000 + d_left
        bpl +
        lda #$0000
        sta $7E0000 + d_left
+       lda $7E0000 + d_right
        bmi .black
        cmp #256
        bcc +
        lda #255
        sta $7E0000 + d_right
+       lda $7E0000 + d_left
        cmp $7E0000 + d_right
        beq +
        bcs .black
+       lda $7E0000 + d_bot
        cmp $7E0000 + d_top
        beq .black
        bcc .black
        ; build the table: black above, window, black below
        lda #$0000
        sta $7E0000 + d_idx
        lda $7E0000 + d_top
        sec
        sbc #RASTER_OFFSET
        ldx #$00FF              ; black: left 255 > right 0
        jsr hdma_lines
        lda $7E0000 + d_bot
        sec
        sbc $7E0000 + d_top
        sep #$20
        !as
        lda $7E0000 + d_right
        xba
        lda $7E0000 + d_left
        tax                     ; X = right:left
        rep #$20
        !al
        lda $7E0000 + d_bot
        sec
        sbc $7E0000 + d_top
        jsr hdma_lines
        lda #1
        ldx #$00FF
        jsr hdma_lines
        bra .end
.black  lda #$0000
        sta $7E0000 + d_idx
        lda #1
        ldx #$00FF
        jsr hdma_lines
.end    lda $7E0000 + d_idx     ; terminator
        tax
        sep #$20
        !as
        lda #0
        sta $7E0000 + WIN_HDMA,x
        rts

; A (16-bit) = number of lines (0 = none), X = right:left -> HDMA entries, max 127 lines each
        !al
hdma_lines
        sta $7E0000 + d_tmp
-       lda $7E0000 + d_tmp
        beq .done
        cmp #128
        bcc +
        lda #127
+       pha
        lda $7E0000 + d_tmp
        sec
        sbc 1,s
        sta $7E0000 + d_tmp
        phx
        lda $7E0000 + d_idx
        tax
        sep #$20
        !as
        lda 3,s                 ; count
        sta $7E0000 + WIN_HDMA,x
        lda 1,s                 ; left
        sta $7E0000 + WIN_HDMA+1,x
        lda 2,s                 ; right
        sta $7E0000 + WIN_HDMA+2,x
        rep #$20
        !al
        inx
        inx
        inx
        txa
        sta $7E0000 + d_idx
        plx
        pla
        bra -
.done   rts
        !as

; VMAIN = A; VRAM address = Y + nmi_c16
vram_at_code
        sta VMAIN
        rep #$20
        !al
        tya
        clc
        adc $7E0000 + nmi_c16
        sta VMADDL
        sep #$20
        !as
        rts

; DMA 16 bytes from $7E:(Y + nmi_c16) to B-bus register A (VMDATAL or VMDATAH)
dma_plane
        sta BBAD0
        stz DMAP0               ; one register, increment source
        rep #$20
        !al
        tya
        clc
        adc $7E0000 + nmi_c16
        sta A1T0L
        lda #16
        sta DAS0L
        sep #$20
        !as
        lda #$7E
        sta A1B0
        lda #$01
        sta MDMAEN
        rts

; ============================================================== data
kernal_pal_vic
        !byte $0C, $26, $16, $2E, $00, $C0, $00, $00   ; VIC-20 PAL KERNAL, $EDE4
        !byte $00, $00, $00, $00, $00, $00, $00, $1B
cols_sites      !binary "gen/cols_sites.bin"
border_rgb      !binary "gen/vic_rgb.bin"       ; VIC-20 palette, BGR555
spc_image       !binary "gen/spc.bin"
ks_low          !binary "gen/ks_low.bin"
ks_vic          !binary "gen/ks_vic.bin"
ks_colour       !binary "gen/ks_colour.bin"

runtime_image   !binary "../build/runtime.bin"
runtime_image_end

; ============================================================ header
        !fill $FFC0 - *, $FF
        !text "CHEESE AND ONION     "   ; 21 bytes
        !byte $20               ; $FFD5 LoROM, SlowROM
        !byte $00               ; $FFD6 ROM only
        !byte $06               ; $FFD7 ROM size: 64 KB
        !byte $00               ; $FFD8 no cartridge RAM
        !byte $02               ; $FFD9 region: Europe (PAL)
        !byte $00               ; $FFDA developer
        !byte $00               ; $FFDB version
        !word $FFFF             ; $FFDC checksum complement (tools/snes_checksum.py)
        !word $0000             ; $FFDE checksum

        ; native-mode vectors
        !word 0, 0              ; $FFE0
        !word vec_irq_native    ; $FFE4 COP
        !word vec_irq_native    ; $FFE6 BRK
        !word 0                 ; $FFE8 ABORT
        !word nmi_native        ; $FFEA NMI
        !word 0                 ; $FFEC
        !word vec_irq_native    ; $FFEE IRQ
        ; emulation-mode vectors
        !word 0, 0              ; $FFF0
        !word vec_irq_emu       ; $FFF4 COP
        !word 0                 ; $FFF6
        !word 0                 ; $FFF8 ABORT
        !word nmi_emu           ; $FFFA NMI
        !word reset             ; $FFFC RESET
        !word vec_irq_emu       ; $FFFE IRQ/BRK
        }

; =============================================================== bank $01
        !pseudopc $8000 {
game_lo
        !binary "../build/2000.prg",, 2
        !binary "../build/4000.prg",, 2
        !binary "../build/6000.prg",, 2
game_hi
        !binary "../build/a000.prg",, 2
        }
