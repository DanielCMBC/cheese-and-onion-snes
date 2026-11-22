; Cheese and Onion SNES - runtime, copied to $7E:8000 at boot.
;
; Runs in bank $7E next to the game. The game calls it through two patches:
;   $2000  JMP RT_WAIT_RASTER   (was: LDX $0314 / CPX $9004 / BNE / RTS)
;   $5D5B  JSR RT_GET_RASTER    (was: LDA $9004)
; While the game waits for a raster line, the runtime converts whatever the
; game changed on screen into SNES tiles and tilemap entries, in chunks short
; enough never to miss the line. The NMI handler (main.asm) uploads them.
;
; Entered in 6502 emulation mode with data bank $7E. Code that needs 16-bit
; index registers switches to native mode and back. It never touches the
; game's zero page.

        !cpu 65816
        !source "shared.inc"
        !source "gen/vic.inc"

WORK_MARGIN = 24                ; raster units (2 lines each) left before the target

        * = $8000

; ------------------------------------------------------------ jump table
        rti                     ; $8000 RT_RTI
        jmp wait_raster         ; $8001 RT_WAIT_RASTER
        jmp vic_raster          ; $8004 RT_GET_RASTER
        jmp cint                ; $8007 RT_CINT
        jmp scnkey              ; $800A RT_SCNKEY
        jmp set_cols            ; $800D RT_SET_COLS

        !as
        !rs

; ------------------------------------------------------------ raster
; A = the VIC-20 raster register ($9004 = line / 2) for the current SNES line.
; SNES PAL has 312 lines like a PAL VIC-20: VIC line = SNES line + RASTER_OFFSET.
!zone vic_raster
vic_raster
        lda+3 $00213F           ; reset the counter read flip-flop
        lda+3 $002137           ; latch the H/V counters
        lda+3 $00213D           ; V counter, low 8 bits
        clc
        adc #RASTER_OFFSET
        sta rt_vlo
        lda+3 $00213D           ; V counter bit 8 (other bits are open bus)
        and #$01
        adc #$00                ; A:rt_vlo = VIC line, 0..369
        beq .below256
        lda rt_vlo
        cmp #<312               ; 312 = $138
        bcc .below312
        sbc #<312               ; wrapped into the next VIC frame
        lsr
        rts
.below312
        lsr
        ora #$80
        rts
.below256
        lda rt_vlo
        lsr
        rts

; Replacement for the game's raster wait (JSR $2000): returns when the raster
; register equals the value in $0314, with X = that value and Z/C set like
; the original CPX. A and Y are preserved.
;
; The last stretch is timed by hardware: a V-timer IRQ ends the wait at the very
; start of SNES line t = 2*target - RASTER_OFFSET, and an H/V-timer IRQ at
; IRQ_DOT of that same line copies the game's $9002 (which it writes right
; after the wait, if at all) into window 2 - the VIC shows a $9002 change from
; the next line. The wait returns with interrupts enabled so that second IRQ can
; be taken; the game has no other interrupt sources.
!zone wait_raster
wait_raster
        pha
        phy
        lda CINV
        sta rt_target
        asl                     ; t = 2*target - RASTER_OFFSET (mod 312)
        sta t_lo
        lda #0
        rol
        sta t_hi
        lda t_lo
        sec
        sbc #RASTER_OFFSET
        sta t_lo
        lda t_hi
        sbc #0
        sta t_hi
        bpl .loop
        lda t_lo
        clc
        adc #<312
        sta t_lo
        lda #>312
        sta t_hi
.loop
        jsr vic_raster
        cmp rt_target
        beq .late               ; already there (arrived late): no line-end IRQ
        sta rt_cur
        lda rt_target           ; distance = (target - now) mod 156
        sec
        sbc rt_cur
        bcs +
        adc #156
+       cmp #WORK_MARGIN
        bcc .close
        jsr work_chunk
        bra .loop
.close                          ; line t is still ahead: let the V timer end the wait
        lda t_lo
        sta+3 $004209           ; VTIME
        lda t_hi
        sta+3 $00420A
        stz irq_mode            ; 0: just end the wait
        stz irq_flag
        lda+3 $004211           ; clear a stale timer flag
        lda #$A1                ; NMI + V timer + joypad
        sta+3 $004200
        cli
-       lda irq_flag
        beq -
        sei
        lda #$B1                ; NMI + H/V timer + joypad: IRQ_DOT on line t
        sta+3 $004200           ; (VTIME still t, HTIME = IRQ_DOT from boot)
        lda #1
        sta irq_mode            ; 1: copy $9002 into window 2
        sta irq2_pending
        ply
        pla
        ldx rt_target
        cpx rt_target
        cli                     ; (CPX flags are unaffected by CLI)
        rts
.late   ply
        pla
        ldx rt_target
        cpx rt_target
        rts

; KERNAL CINT stand-in: the VIC registers the KERNAL would set on a PAL machine.
!zone cint
cint
        ldx #15
-       lda KERNAL_PAL_VIC,x
        sta VIC,x
        dex
        bpl -
        rts

; KERNAL SCNKEY stand-in (the game calls $EB1E from its joystick routine at
; $B167, then checks $C5 for F1). The NMI handler turns the joypad into a key.
scnkey
        lda key_code
        sta KEY_NOW
        sta KEY_LAST
        rts

; The game's 20 "STA $9002" instructions are patched to JSR here (A = value).
; Store it. Straight after a raster wait, the timer IRQ at the end of this line
; applies it to window 2; otherwise apply it now. Registers and flags preserved.
!zone set_cols
set_cols
        php
        sta VIC+2
        pha
        lda irq2_pending
        bne +
        lda VIC+2
        and #$7F
        beq ++
        lda #WOBJ_OPEN
        sta+3 $002125
        lda win2_open           ; closed -> open: start the hot sweep
        bne +
        lda #1
        sta win2_open
        sta frame_go
        sta saw_open
        bra +
++      lda #WOBJ_CLOSED
        sta+3 $002125
        stz win2_open
+       pla
        plp
        rts

; ------------------------------------------------------------ work
; The work is a state machine, one short chunk per call:
;   0  compare screen/colour RAM with shadows, rewrite changed cells
;   3  layout changed (columns, rows or screen address): clear the staging
;      map and the used flags, rebuild the cell -> tilemap offset table
;   2  rebuild the list of characters shown on screen
;   1  compare those characters with their shadows, convert changed ones
; A chunk stays well under WORK_MARGIN raster units.
CELLS_PER_CHUNK = 48
SLOW_PER_CHUNK  = 12            ; changed cells per chunk
CODES_PER_CHUNK = 10
CONV_PER_CHUNK  = 2

!zone work_chunk
work_chunk
        clc
        xce                     ; native mode
        rep #$10
        !rl
        lda frame_go            ; hot sweep first (once the screen layout is settled)
        beq +
        lda st_state
        cmp #2
        bcs +                   ; 2 = list rebuild, 3 = layout step
        lda list_dirty
        bne +
        jsr hot_chunk
        bra .out
+       lda st_state
        beq .map
        cmp #1
        beq .chars
        cmp #2
        beq .list
        jsr layout_step
        bra .out
.map    jsr map_chunk
        bra .out
.chars  jsr char_chunk
        bra .out
.list   jsr list_chunk
.out    sep #$30
        !rs
        sec
        xce                     ; back to emulation mode
        rts

        !rl

; ---------------------------------------------------------------- pass start
; Read the VIC registers the game has set; note a layout change.
!zone pass_start
pass_start
        lda VIC+2               ; columns; the game sets 0 to blank, keep the last real value
        and #$7F
        beq +
        cmp #33
        bcc ++
        lda #32                 ; the staging map is 32 wide
++      sta vis_cols
+       lda vis_cols
        sta cols_now
        lda VIC+3
        lsr
        and #$3F
        cmp #17
        bcc +
        lda #16                 ; ... and 16 VIC rows high
+       sta cur_rows
        lda VIC+5               ; screen address high byte
        lsr
        lsr
        lsr
        lsr
        jsr vic_block_hi
        sta scr_hi
        lda VIC+2
        and #$80
        beq +
        inc scr_hi
        inc scr_hi              ; screen address bit 9
        lda #>(COLOUR_RAM + $200)
        bra ++
+       lda #>COLOUR_RAM
++      sta col_hi
        lda scr_hi
        sta smc_scr+2
        sta smc_scr16+2
        stz smc_scr+1
        stz smc_scr16+1
        lda col_hi
        sta smc_col+2
        sta smc_col16+2
        stz smc_col+1
        stz smc_col16+1
        lda VIC+5
        and #$0F
        jsr vic_block_hi
        sta smc_chr+2
        stz smc_chr+1
        sta cc_g0+2
        sta cc_g1+2
        sta cc_g2+2
        sta cc_g3+2
        sta cc_g4+2
        sta cc_g5+2
        sta cc_g6+2
        sta cc_g7+2
        ; reverse mode: bit 3 of $900F clear
        lda VIC+15
        and #$08
        beq +
        lda #$00
        bra ++
+       lda #$FF
++      cmp rev
        beq +
        sta rev
        jsr force_all_chars
+       lda VIC+14              ; palettes depend on the aux colour ($900E high nibble;
        and #$F0                ; the low nibble is the sound volume) and on $900F
        cmp last_900e
        bne +
        lda VIC+15
        cmp last_900f
        beq ++
+       lda VIC+14
        and #$F0
        sta last_900e
        lda VIC+15
        sta last_900f
        jsr build_palettes
++      ; layout change?
        lda cols_now
        cmp last_cols
        bne .changed
        lda cur_rows
        cmp last_rows
        bne .changed
        lda scr_hi
        cmp last_scr
        bne .changed
        rts
.changed
        lda cols_now
        sta last_cols
        lda cur_rows
        sta last_rows
        lda scr_hi
        sta last_scr
        ; ncells = cols * rows
        rep #$20
        !al
        stz ncells
        sep #$20
        !as
        lda cur_rows
        beq +
        sta tmp
-       rep #$20
        !al
        lda cols_now
        and #$00FF
        clc
        adc ncells
        sta ncells
        sep #$20
        !as
        dec tmp
        bne -
+       lda #1
        sta force_map
        sta list_dirty
        sta layout_hold         ; black until the first full pass is converted
        stz layout_phase
        ldx #$0000
        stx lb_i
        stz mo_row
        stz mo_col
        lda #3
        sta st_state
        rts

; A = VIC 4-bit block number -> A = high byte of the CPU address it maps to
!zone vic_block_hi
vic_block_hi
        pha
        and #$07
        asl
        asl
        sta tmp
        pla
        and #$08
        bne +
        lda tmp
        ora #$80                ; blocks 0-7: $8000-$9FFF
        rts
+       lda tmp                 ; blocks 8-15: $0000-$1FFF
        rts

!zone force_all_chars
force_all_chars
        ldx #$00FF
        lda #1
-       sta FORCE,x
        dex
        bpl -
        rts

; Palette p (0-7) = background, border, p, auxiliary.
!zone build_palettes
build_palettes
        lda VIC+15
        lsr
        lsr
        lsr
        lsr
        sta v_bg
        lda VIC+15
        and #$07
        sta v_border
        lda VIC+14
        lsr
        lsr
        lsr
        lsr
        sta v_aux
        ldy #$0000
        stz pal_p
-       lda v_bg
        jsr pal_entry
        lda v_border
        jsr pal_entry
        lda pal_p
        jsr pal_entry
        lda v_aux
        jsr pal_entry
        inc pal_p
        lda pal_p
        cmp #8
        bne -
        rts

; A = VIC colour, Y = byte offset in PAL_STAGE (advanced by 2)
!zone pal_entry
pal_entry
        and #$0F
        asl
        rep #$20
        !al
        and #$00FF
        tax
        lda vic_rgb,x
        cmp PAL_STAGE,y
        beq +
        sta PAL_STAGE,y
        sep #$20
        !as
        lda #1
        sta pal_dirty
+       sep #$20
        !as
        iny
        iny
        rts

; ---------------------------------------------------------------- state 3
; Layout change: clear 2 KB of staging map and the 512 bytes of used flags
; (256 bytes per chunk), then build MAPOFF, 64 cells per chunk.
!zone layout_step
layout_step
        lda layout_phase
        cmp #10
        bcs .mapoff
        rep #$20
        !al
        and #$00FF
        xba                     ; phase * 256
        tax
        ldy #128
-       cpx #$0800
        bcs +
        stz MAP_STAGE,x         ; phases 0-7: the staging map
        bra ++
+       stz HIRES_USED - $0800,x ; phases 8-9: HIRES_USED, MC_USED
++      inx
        inx
        dey
        bne -
        sep #$20
        !as
        inc layout_phase
        lda #1
        sta map_dirty
        rts
.mapoff
        ldx lb_i
        lda #64
        sta cnt
-       cpx ncells
        bcs .done
        rep #$20
        !al
        lda mo_row
        and #$00FF
        xba
        lsr                     ; row * 128
        sta w16
        lda mo_col
        and #$00FF
        asl                     ; + col * 2
        clc
        adc w16
        pha
        txa
        asl
        tay
        pla
        sta MAPOFF,y
        sep #$20
        !as
        inc mo_col
        lda mo_col
        cmp cols_now
        bne +
        stz mo_col
        inc mo_row
+       inx
        dec cnt
        bne -
        stx lb_i
        rts
.done   lda #1
        sta skip_start          ; pass_start already ran for this pass
        ldx #$0000
        stx cell_pos
        stz st_state
        rts

; ---------------------------------------------------------------- state 0
; Compare cells two at a time (screen code and colour); rewrite changed ones.
!zone map_chunk
map_chunk
        ldx cell_pos
        bne .go
        lda skip_start
        beq +
        stz skip_start
        bra .go
+       jsr pass_start          ; may switch to the layout step
        lda st_state
        beq .go
        rts
.go     lda cols_now
        bne +
        jmp .done
+       lda cur_rows
        bne +
        jmp .done
+       lda #SLOW_PER_CHUNK
        sta slow_count
        lda force_map
        bne .forced
        ; pairs for this chunk = min(CELLS_PER_CHUNK/2, (ncells - X + 1) / 2)
        rep #$20
        !al
        lda ncells
        sec
        sbc cell_pos
        inc
        lsr
        cmp #CELLS_PER_CHUNK / 2
        bcc +
        lda #CELLS_PER_CHUNK / 2
+       tay
.pair
smc_scr16
        lda $1800,x             ; two screen codes   (operand set by pass_start)
        cmp SH_SCR,x
        bne .diff
smc_col16
        lda COLOUR_RAM,x        ; two colour nibbles (operand set by pass_start)
        and #$0F0F
        cmp SH_COL,x
        bne .diff
        inx
        inx
        dey
        bne .pair
.chunk_end
        sep #$20
        !as
        cpx ncells
        bcs .done
        stx cell_pos
        rts
        !al
.diff   sep #$20
        !as
        phy
        jsr update_cell
        inx
        cpx ncells
        bcs +
        jsr update_cell
+       inx
        ply
        dec slow_count
        beq +
        rep #$20
        !al
        dey
        bne .pair
        bra .chunk_end
        !as
+       cpx ncells
        bcs .done
        stx cell_pos
        rts
.forced                         ; first pass after a layout change: every cell, slowly
        lda #SLOW_PER_CHUNK
        sta cnt
-       cpx ncells
        bcs .done
        jsr update_cell
        inx
        dec cnt
        bne -
        stx cell_pos
        rts
.done   ldx #$0000              ; pass over: on to the characters
        stx cell_pos
        stz force_map
        stx list_pos
        lda list_dirty
        beq +
        ldx #$0000
        stx lb_i
        stx list_len
        lda #2
        sta st_state
        rts
+       lda #1
        sta st_state
        rts

; Rewrite cell X (preserved) from screen and colour RAM.
!zone update_cell
update_cell
smc_scr lda $1800,x             ; screen code   (operand set by pass_start)
        sta code_tmp
        sta SH_SCR,x
smc_col lda COLOUR_RAM,x        ; colour nibble (operand set by pass_start)
        and #$0F
        sta colr_tmp
        sta SH_COL,x
        rep #$20                ; Y = MAPOFF[X]
        !al
        txa
        asl
        tay
        lda MAPOFF,y
        tay
        sep #$20
        !as
        lda colr_tmp
        and #$07                ; foreground colour -> palette bits 10-12
        asl
        asl
        sta hi_tmp
        lda code_tmp
        asl                     ; tile = code*2 (+1 for the bottom half); C = tile bit 8
        sta MAP_STAGE,y
        ora #$01
        sta MAP_STAGE+64,y
        lda hi_tmp
        adc #$00
        sta hi_tmp
        lda colr_tmp
        and #$08
        beq +
        lda hi_tmp
        ora #$02                ; multicolour tile set: +512
        sta hi_tmp
+       lda hi_tmp
        sta MAP_STAGE+1,y
        sta MAP_STAGE+65,y
        phx                     ; note which version of the character is shown
        rep #$20
        !al
        lda code_tmp
        and #$00FF
        tax
        sep #$20
        !as
        lda code_tmp
        bmi .marked             ; codes 128+ would read screen memory: not converted
        lda colr_tmp
        and #$08
        beq .hires
        lda MC_USED,x
        bne .marked
        inc MC_USED,x
        bra .newly
.hires  lda HIRES_USED,x
        bne .marked
        inc HIRES_USED,x
.newly  lda #1
        sta FORCE,x
        sta list_dirty
.marked plx
        lda #1
        sta map_dirty
        rts

; ---------------------------------------------------------------- state 2
; USED_LIST = every code with a used flag, 128 codes per chunk.
!zone list_chunk
list_chunk
        ldx lb_i
        lda #128
        sta cnt
-       lda HIRES_USED,x
        ora MC_USED,x
        beq +
        txa
        phx
        ldx list_len
        sta USED_LIST,x
        inx
        stx list_len
        plx
+       inx
        dec cnt
        bne -
        stx lb_i
        cpx #256
        bcc +
        stz list_dirty
        ldx #$0000
        stx list_pos
        lda #1
        sta st_state
+       rts

; ---------------------------------------------------------------- state 1
; Check the listed characters two bytes at a time against their shadows and
; convert only the bytes that changed. Shadow and output planes use the same
; index as the character data (code*16 + line), so Y walks all of them and X
; is free for the multicolour lookup.
; Characters that have not changed for a while are checked every 8th pass.
CHUNK_BUDGET = 16               ; a check costs 2, each converted line pair 1
HOT_PASSES   = 4

!zone char_chunk
char_chunk
        lda #CHUNK_BUDGET
        sta cnt
.next
        ldx list_pos
        cpx list_len
        bcc +
        ldx #$0000              ; list done: the next pass starts with the screen
        stx list_pos
        stz st_state
        stz layout_hold         ; the whole screen is converted now
        inc pass_ctr
        rts
+       lda USED_LIST,x
        inx
        stx list_pos
        sta code_tmp
        rep #$20
        !al
        and #$00FF
        tax                     ; X = code
        sep #$20
        !as
        lda FORCE,x
        bne .check
        lda HOT,x               ; hot characters belong to the hot sweep, which reads
        bne .counted            ; them while the display is open (never mid-update)
        lda pass_ctr            ; a quiet character: only every 8th pass
        and #$07
        bne .counted
.check  jsr check_char
.counted
        lda cnt
        sec
        sbc #2
        sta cnt
        beq +
        bpl .next
+       rts

; Hot sweep: right after the game opens the display (or at vblank on screens
; without a split), check every character that changed recently. While the
; display is open the game is not rewriting characters, so they all come from
; one game frame and the next upload shows that frame without mixing.
!zone hot_chunk
hot_chunk
        lda #CHUNK_BUDGET
        sta cnt
.next
        ldx hot_pos
        cpx list_len
        bcc +
        ldx #$0000              ; sweep done
        stx hot_pos
        stz frame_go
        rts
+       lda USED_LIST,x
        inx
        stx hot_pos
        sta code_tmp
        rep #$20
        !al
        and #$00FF
        tax
        sep #$20
        !as
        lda HOT,x
        beq .skip
        jsr check_char
        lda cnt
        sec
        sbc #2
        sta cnt
        beq +
        bpl .next
+       rts
.skip   dec cnt
        bne .next
        rts

; X = code. Compare 8 words with the shadow (unrolled), convert changed line
; pairs, queue the code if anything changed.
!zone check_char
check_char
        lda HIRES_USED,x
        sta cur_hires
        lda MC_USED,x
        sta cur_mc
        stz changed
        lda FORCE,x
        rep #$20
        !al
        php                     ; Z clear = forced (saved with A already 16-bit)
        txa
        asl
        asl
        asl
        asl
        tay                     ; Y = code * 16
        plp
        beq cc_g0
        jmp .forced
cc_g0   lda $1000 + 0,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 0,y
        bne .c0
cc_g1   lda $1000 + 2,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 2,y
        bne .c1
cc_g2   lda $1000 + 4,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 4,y
        bne .c2
cc_g3   lda $1000 + 6,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 6,y
        bne .c3
cc_g4   lda $1000 + 8,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 8,y
        bne .c4
cc_g5   lda $1000 + 10,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 10,y
        bne .c5
cc_g6   lda $1000 + 12,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 12,y
        bne .c6
cc_g7   lda $1000 + 14,y         ; (high byte set by pass_start)
        cmp CHAR_SHADOW + 14,y
        bne .c7
.finish
        sep #$20
        !as
        ldx code_tmp
        lda changed
        beq .quiet
        lda #HOT_PASSES
        sta HOT,x
        stz FORCE,x
        rep #$20                ; queue the code for upload
        !al
        lda ring_head
        and #$00FF
        tax
        sep #$20
        !as
        lda code_tmp
        sta RING,x
        inc ring_head
        rts
.quiet  lda HOT,x
        beq +
        dec HOT,x
+       rts
        !al
.c0     lda #0
        jsr convert_at
        jmp cc_g1
.c1     lda #2
        jsr convert_at
        jmp cc_g2
.c2     lda #4
        jsr convert_at
        jmp cc_g3
.c3     lda #6
        jsr convert_at
        jmp cc_g4
.c4     lda #8
        jsr convert_at
        jmp cc_g5
.c5     lda #10
        jsr convert_at
        jmp cc_g6
.c6     lda #12
        jsr convert_at
        jmp cc_g7
.c7     lda #14
        jsr convert_at
        bra .finish
.forced                         ; new on screen or reverse mode changed: all 8 pairs
        lda #0
-       pha
        jsr convert_at
        pla
        inc
        inc
        cmp #16
        bne -
        jmp .finish

; A (16-bit) = line offset 0,2,..14 in the character at Y. Convert that line
; pair into the shadow and the planes in use, mark the character changed.
; Keeps Y; returns with A 16-bit.
!zone convert_at
convert_at
        sty cv_y
        clc
        adc cv_y
        tay
        lda #$0000              ; B = 0 so that TAX gives X = byte
        sep #$20
        !as
        jsr .byte
        iny
        jsr .byte
        lda #1
        sta changed
        dec cnt
        rep #$20
        !al
        ldy cv_y
        rts
        !as
.byte
smc_chr lda $1000,y             ; character data (address set by pass_start)
        sta CHAR_SHADOW,y
        tax                     ; X = byte (B is 0)
        lda cur_hires
        beq +
        txa
        eor rev                 ; hires: plane 1 = pixels (colour index 2)
        sta HI_P1,y
+       lda cur_mc
        beq +
        lda mc_lo,x             ; multicolour: both planes from lookup tables
        sta MC_P0,y
        lda mc_hi,x
        sta MC_P1,y
+       rts

cv_y    !word 0

; ------------------------------------------------------------ tables
vic_rgb !binary "gen/vic_rgb.bin"
mc_lo   !binary "gen/mc_lo.bin"    ; byte -> multicolour bitplane 0
mc_hi   !binary "gen/mc_hi.bin"    ; byte -> multicolour bitplane 1
runtime_end
        !if runtime_end > $9000 { !error "runtime does not fit in $8000-$8FFF" }
