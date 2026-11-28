; ====================================================================
;  SUPER MARIO ENGINE  --  EL2003 COAL Semester Project
;  16-bit real mode .COM program.  NASM + DOSBox, VGA mode 13h.
;  Build:  nasm -f bin mario.asm -o MARIO.COM      (see build.bat)
;
;  Conventions used everywhere:
;   * parameters are pushed on the stack (first argument pushed first),
;     the callee removes them with RET n;
;   * every procedure preserves all registers it does not return
;     (results come back in AX);
;   * Mario's x/y use whole pixels + a separate fraction word, i.e.
;     8.8 fixed point (the whole part needs more than 8 bits because
;     the level is 960 pixels wide); velocities are plain 8.8 words.
; ====================================================================
        bits 16
        cpu  186
        org  100h
        jmp  main

; ------------------------------------------------------------ constants
LEVELPX equ 960             ; level width in pixels (60 tiles)
MAXCAM  equ 640             ; last camera position (960 - 320)
MAPW    equ 60              ; tiles per map row
NENT    equ 10              ; entity records: 6 enemies + 4 mushroom slots
REC     equ 16              ; bytes per entity record
E_STATE equ 0               ; 0 gone,1 waiting,2 walking,3 flat Goomba,4 still shell,5 sliding shell
E_TYPE  equ 2               ; 0 Goomba, 1 Koopa, 2 Mushroom
E_X     equ 4               ; world x (whole pixels)
E_XF    equ 6               ; x fraction (must follow E_X)
E_Y     equ 8               ; feet y
E_VX    equ 10              ; signed 8.8 speed
E_T     equ 12              ; timer: flat Goomba / kick grace

K_ESC   equ 01h             ; scan codes (Appendix A.3)
K_P     equ 19h
K_ENTER equ 1Ch
K_SHIFT equ 2Ah
K_SPACE equ 39h
K_LEFT  equ 4Bh
K_RIGHT equ 4Dh
K_UP    equ 48h
K_DOWN  equ 50h
K_F1    equ 3Bh             ; debug: time = 5
K_F2    equ 3Ch             ; debug: coins = 99

ACC     equ 0020h           ; physics constants (Appendix A.5)
FRIC    equ 0010h
WALKMAX equ 0180h
RUNMAX  equ 0280h
GRAV    equ 0040h
JUMPV   equ 0FA80h
CUTOFF  equ 0FE00h
MAXFALL equ 0400h
BOUNCE  equ 0FD00h
BOUNCEH equ 0FB00h          ; bounce while jump key held
SHELLSPD equ 0300h
MUSHV   equ 0100h
DEATHV  equ 0FB00h          ; hop at death (about 48 px)
INVULN  equ 60              ; 2 s of invulnerability at 30 fps
PITDIV  equ 39773           ; PIT divisor: 1193182 / 39773 = 30 Hz

C_BLACK equ 0               ; palette indexes (see 'palette' below)
C_SKY   equ 1
C_GREEN equ 2
C_DIRT  equ 3
C_RED   equ 4
C_BRICK equ 6
C_YEL   equ 9
C_WHITE equ 10
C_GRAY  equ 11
C_LGRN  equ 12

S_TITLE equ 0               ; game states (Section 5.12)
S_PLAY  equ 1
S_PAUSE equ 2
S_DYING equ 3
S_LIFE  equ 4
S_WIN   equ 5
S_COMPL equ 6
S_OVER  equ 7
S_EXIT  equ 8

; ------------------------------------------------------------ macros
%macro PROC 0
        push bp
        mov  bp,sp
        pusha
%endmacro
%macro ENDP 1
        popa
        pop  bp
        ret  %1
%endmacro
%macro CONSUME 1            ; ZF=0 if key %1 was newly pressed (and clears it)
        mov  al,[pressed+%1]
        mov  byte [pressed+%1],0
        or   al,al
%endmacro
%macro STR 5                ; DrawStr(x,y,label,colour,scale)
        push word %1
        push word %2
        push word %3
        push word %4
        push word %5
        call DrawStr
%endmacro
%macro FILL 5               ; FillRect(x,y,w,h,colour)
        push word %1
        push word %2
        push word %3
        push word %4
        push word %5
        call FillRect
%endmacro
%macro SPR 4                ; DrawSprite(x,y,addr,flags)
        push word %1
        push word %2
        push word %3
        push word %4
        call DrawSprite
%endmacro
%macro R 1                  ; one 16-pixel sprite row (length is checked)
 %strlen _rl %1
 %if _rl != 16
  %error bad sprite row length
 %endif
        db %1
%endmacro

; ====================================================================
;  MODULE 1 : program start, memory, hooks, main loop, exit
; ====================================================================
main:   cld
        mov  ax,cs
        mov  ds,ax
        mov  es,ax
        mov  bx,1000h               ; shrink our block to 64 KB ...
        mov  ah,4Ah
        int  21h
        mov  bx,0FA0h               ; ... and allocate 64000 bytes for the frame buffer
        mov  ah,48h
        int  21h
        jc   .nomem
        mov  [fbseg],ax
        mov  ax,1130h               ; BIOS: pointer to the ROM 8x8 font
        mov  bh,3
        int  10h
        mov  [fontoff],bp
        mov  [fontseg],es
        mov  ax,cs
        mov  es,ax
        mov  ax,13h                 ; VGA mode 13h
        int  10h
        mov  ax,1012h               ; load our 16 colours
        xor  bx,bx
        mov  cx,16
        mov  dx,palette
        int  10h
        mov  ax,3509h               ; save and replace keyboard vector
        int  21h
        mov  [old09],bx
        mov  [old09+2],es
        mov  ax,3508h               ; save and replace timer vector
        int  21h
        mov  [old08],bx
        mov  [old08+2],es
        mov  ax,cs
        mov  es,ax
        mov  dx,kb_isr
        mov  ax,2509h
        int  21h
        mov  dx,timer_isr
        mov  ax,2508h
        int  21h
        cli                         ; timer to 30 Hz
        mov  al,36h
        out  43h,al
        mov  ax,PITDIV
        out  40h,al
        mov  al,ah
        out  40h,al
        sti
        mov  word [state],S_TITLE
        mov  ax,[ticks]
        mov  [lastticks],ax
.loop:  hlt                         ; wait for the next timer tick (no delay loop)
        mov  ax,[ticks]
        mov  bx,ax
        sub  ax,[lastticks]
        jz   .loop
        mov  [lastticks],bx
        mov  [dtk],ax                ; ticks elapsed since last frame
        mov  bx,[state]
        shl  bx,1
        call [statetab+bx]          ; jump table indexed by state
        cmp  word [state],S_EXIT
        jne  .loop
        jmp  ExitGame
.nomem: mov  dx,msg_mem
        mov  ah,9
        int  21h
        mov  ax,4C01h
        int  21h

; ExitGame: the only exit path. Restores timer rate + both vectors,
; text mode, then returns to DOS.
ExitGame:
        cli
        mov  al,36h
        out  43h,al
        xor  al,al
        out  40h,al
        out  40h,al
        mov  dx,[old08]
        mov  ds,[old08+2]
        mov  ax,2508h
        int  21h
        mov  ax,cs
        mov  ds,ax
        mov  dx,[old09]
        mov  ds,[old09+2]
        mov  ax,2509h
        int  21h
        mov  ax,cs
        mov  ds,ax
        sti
        mov  ax,3
        int  10h
        mov  ax,4C00h
        int  21h


; ====================================================================
;  MODULES 7, 8 : interrupt handlers
; ====================================================================
; kb_isr: INT 09h. Updates keys[] (1 = held) and pressed[] (new press).

kb_isr: push ax         ; Read keyboard scan code
        push bx
        push ds
        mov  ax,cs
        mov  ds,ax
        in   al,60h
        cmp  al,0E0h                ; extended prefix
        jne  .norm
        mov  byte [ext],1
        jmp  .eoi
.norm:  mov  bl,al
        xor  bh,bh
        and  bl,7Fh
        cmp  byte [ext],0
        je   .go
        mov  byte [ext],0
        cmp  bl,2Ah                 ; fake shift sent with arrows (NumLock) - ignore
        je   .eoi
.go:    test al,80h
        jnz  .rel
        cmp  byte [keys+bx],0
        jne  .eoi                   ; auto-repeat
        mov  byte [keys+bx],1
        mov  byte [pressed+bx],1
        jmp  .eoi
.rel:   mov  byte [keys+bx],0              ; Handle new key press
.eoi:   mov  al,20h
        out  20h,al
        pop  ds
        pop  bx
        pop  ax
        iret

; timer_isr: INT 08h at 30 Hz. Counts ticks; every ~1.65th tick chains to
; the old BIOS handler so the DOS clock keeps its 18.2 Hz rate.
timer_isr:
        push ax
        push ds
        mov  ax,cs
        mov  ds,ax
        inc  word [ticks]
        add  word [acc],PITDIV
        jc   .chain
        mov  al,20h
        out  20h,al
        pop  ds
        pop  ax
        iret
.chain: pop  ds
        pop  ax
        jmp  far [cs:old08]


; ====================================================================
;  MODULE 2 : drawing primitives (all draw into the frame buffer)
; ====================================================================
; PutPixel(x,y,colour)                           regs: none changed
PutPixel:
        PROC
        push es
        mov  es,[fbseg]
        mov  ax,[bp+6]
        mov  di,ax
        shl  ax,8                   ; y*320 = y*256 + y*64
        shl  di,6
        add  di,ax
        add  di,[bp+8]
        mov  al,[bp+4]
        mov  [es:di],al
        pop  es
        ENDP 6

; FillRect(x,y,w,h,colour)  no clipping, h >= 1   regs: none changed
FillRect:
        PROC
        push es
        mov  es,[fbseg]
        mov  ax,[bp+10]
        mov  di,ax
        shl  ax,8
        shl  di,6
        add  di,ax
        add  di,[bp+12]
        mov  al,[bp+4]
        mov  dx,[bp+6]
        mov  bx,320
        sub  bx,[bp+8]
.row:   mov  cx,[bp+8]
        rep  stosb
        add  di,bx
        dec  dx
        jnz  .row
        pop  es
        ENDP 10

; ClearFB(colour): fill whole frame buffer with REP STOSW   regs: none
ClearFB:
        PROC
        push es
        mov  es,[fbseg]
        mov  al,[bp+4]
        mov  ah,al
        xor  di,di
        mov  cx,32000
        rep  stosw
        pop  es
        ENDP 2

; Present: copy frame buffer to video memory with REP MOVSW   regs: none
Present:
        PROC
        push ds
        push es
        mov  ax,0A000h
        mov  es,ax
        mov  ds,[fbseg]
        xor  si,si
        xor  di,di
        mov  cx,32000
        rep  movsw
        pop  es
        pop  ds
        ENDP 0

; ====================================================================
;  MODULE 4 : sprites and text
; ====================================================================
; DrawSprite(x,y,addr,flags)  16x16, colour chars '0'..'F', '0' = clear.
; flags bit0 = mirror. Clipped on all four screen edges.   regs: none
DrawSprite:
        PROC
        push es
        mov  es,[fbseg]
        mov  si,[bp+6]
        mov  dx,16                  ; rows left
.row:   push si
        mov  ax,16
        sub  ax,dx
        add  ax,[bp+8]              ; screen y of this row
        cmp  ax,200
        jae  .skip                  ; also catches negative y
        mov  di,ax
        shl  ax,8
        shl  di,6
        add  di,ax                  ; di = y*320
        test byte [bp+4],1
        jz   .nm
        add  si,15                  ; mirrored: read the row backwards
        std
.nm:    mov  cx,16
.col:   lodsb
        cmp  al,'0'
        je   .next
        mov  bx,[bp+10]
        add  bx,16
        sub  bx,cx
        cmp  bx,0
        jl   .next                   ; skip pixels left of screen
        cmp  bx,320
        jae  .next                   ; skip pixels right of screen

        sub  al,'0'
        cmp  al,9
        jbe  .put
        cmp  al,17
        jb   .next
        cmp  al,22
        ja   .next
        sub  al,7
.put:   mov  [es:bx+di],al
.next:  loop .col
.skip:  cld
        pop  si
        add  si,16
        dec  dx
        jnz  .row
        pop  es
        ENDP 8

; DrawChar(x,y,ch,colour,scale): one ROM-font 8x8 glyph   regs: none
DrawChar:
        PROC
        push es
        mov  es,[fontseg]
        mov  bx,[bp+8]
        shl  bx,3
        add  bx,[fontoff]
        xor  si,si                  ; glyph row
.row:   mov  al,[es:bx+si]
        xor  ah,ah
        mov  di,ax                  ; di = row bits
        mov  cx,8
.bit:   test di,80h
        jz   .no
        mov  ax,8
        sub  ax,cx
        mul  word [bp+4]
        add  ax,[bp+12]
        push ax                     ; pixel x
        mov  ax,si
        mul  word [bp+4]
        add  ax,[bp+10]
        push ax                     ; pixel y
        cmp  word [bp+4],1
        jne  .big
        push word [bp+6]
        call PutPixel
        jmp  .no
.big:   push word [bp+4]
        push word [bp+4]
        push word [bp+6]
        call FillRect
.no:    shl  di,1
        loop .bit
        inc  si
        cmp  si,8
        jb   .row
        pop  es
        ENDP 10

; DrawStr(x,y,ptr,colour,scale): zero-terminated string   regs: none
DrawStr:
        PROC
        mov  si,[bp+8]
        mov  di,[bp+12]
.l:     lodsb
        or   al,al
        jz   .out
        xor  ah,ah
        push di
        push word [bp+10]
        push ax
        push word [bp+6]
        push word [bp+4]
        call DrawChar
        mov  ax,8
        mul  word [bp+4]
        add  di,ax
        jmp  .l
.out:   ENDP 10

; DrawNum(x,y,lo,hi,digits): 32-bit value hi:lo as zero padded decimal.
; Divides by 10 repeatedly, pushes remainders, pops them in reverse.
DrawNum:
        PROC
        mov  si,[bp+6]              ; hi word
        mov  di,[bp+8]              ; lo word
        mov  cx,[bp+4]
        mov  bx,10
.div:   xor  dx,dx
        mov  ax,si
        div  bx                     ; hi / 10
        mov  si,ax
        mov  ax,di
        div  bx                     ; (remainder:lo) / 10
        mov  di,ax
        push dx                     ; digit
        loop .div
        mov  cx,[bp+4]
        mov  si,[bp+12]
.out:   pop  ax
        add  al,'0'
        xor  ah,ah
        push si
        push word [bp+10]
        push ax
        push word C_WHITE
        push word 1
        call DrawChar
        add  si,8
        loop .out
        ENDP 10

; ====================================================================
;  MODULE 3 : level map access
; ====================================================================
; GetTile(px,py) -> AL = tile code (0..13) at world pixel position.
; Outside the level on the left/right counts as solid, above/below as sky.
GetTile:
        push bp
        mov  bp,sp
        push bx
        push dx
        mov  ax,[bp+4]
        mov  bx,[bp+6]
        cmp  bx,LEVELPX
        jae  .wall
        cmp  ax,192
        jae  .sky
        shr  ax,4                   ; row
        mov  dl,MAPW
        mul  dl                     ; row * 60
        shr  bx,4                   ; column
        add  bx,ax
        mov  al,[wmap+bx]
        sub  al,'0'
        jmp  .out
.wall:  mov  al,1
        jmp  .out
.sky:   xor  al,al
.out:   xor  ah,ah
        pop  dx
        pop  bx
        pop  bp
        ret  4

; SolidAt(px,py) -> AX = 1 if tile there is solid (codes 1..10)
SolidAt:
        push bp
        mov  bp,sp
        push word [bp+6]
        push word [bp+4]
        call GetTile
        dec  al
        cmp  al,10
        mov  ax,0
        adc  ax,0
        pop  bp
        ret  4

; SolidCol(x,ytop,h) -> AX = 1 if any solid tile on that vertical line
SolidCol:
        push bp
        mov  bp,sp
        push bx
        push cx
        mov  cx,[bp+6]
        mov  bx,cx
        add  bx,[bp+4]
        dec  bx                     ; last y
.lp:    push word [bp+8]
        push cx
        call SolidAt
        or   ax,ax
        jnz  .out
        add  cx,8
        cmp  cx,bx
        jl   .lp
        push word [bp+8]
        push bx
        call SolidAt
.out:   pop  cx
        pop  bx
        pop  bp
        ret  6

; SolidRow(x,y) -> AX = 1 if a solid tile at x, x+6 or x+11 on row y
SolidRow:
        push bp
        mov  bp,sp
        push word [bp+6]
        push word [bp+4]
        call SolidAt
        or   ax,ax
        jnz  .out
        mov  ax,[bp+6]
        add  ax,6
        push ax
        push word [bp+4]
        call SolidAt
        or   ax,ax
        jnz  .out
        mov  ax,[bp+6]
        add  ax,11
        push ax
        push word [bp+4]
        call SolidAt
.out:   pop  bp
        ret  4

; SetTile(col,row,char): write one byte of the working map
SetTile:
        PROC
        mov  ax,[bp+6]
        shl  ax,6
        mov  bx,[bp+6]
        shl  bx,2
        sub  ax,bx                  ; row*64 - row*4 = row*60
        add  ax,[bp+8]
        mov  bx,ax
        mov  al,[bp+4]
        mov  [wmap+bx],al
        ENDP 6

; ResetMap: copy the original map over the working map (REP MOVSW)
ResetMap:
        PROC
        mov  si,levelmap
        mov  di,wmap
        mov  cx,MAPW*12/2
        rep  movsw
        ENDP 0

; DrawMap: draw the visible tile columns (scrolls one pixel at a time)
DrawMap:
        PROC
        mov  si,[camx]
        shr  si,4                   ; first column
        mov  cx,21
.col:   mov  di,1                   ; rows 1..11 (row 0 is the HUD)
.row:   mov  ax,si
        shl  ax,4
        push ax
        mov  ax,di
        shl  ax,4
        push ax
        call GetTile
        or   al,al
        jz   .nx
        mov  bl,al
        xor  bh,bh
        shl  bx,2                   ; 4 bytes per tiletab entry
        mov  ax,si
        shl  ax,4
        sub  ax,[camx]              ; screen x = world x - camera x
        push ax
        mov  ax,di
        shl  ax,4
        push ax
        push word [tiletab+bx]
        push word [tiletab+bx+2]
        call DrawSprite
.nx:    inc  di
        cmp  di,12
        jb   .row
        inc  si
        loop .col
        ENDP 0

; ====================================================================
;  Arithmetic helpers
; ====================================================================
; AddVel(ptr,vel): [ptr]:[ptr+2] += signed 8.8 vel (whole pixels + fraction)
AddVel:
        PROC
        mov  si,[bp+6]
        mov  ax,[bp+4]
        mov  bx,ax
        sar  bx,8                   ; whole part (signed)
        xor  ah,ah                  ; fraction of velocity
        add  ax,[si+2]
        mov  dl,ah                  ; carry out of the fraction
        xor  dh,dh
        xor  ah,ah
        mov  [si+2],ax
        add  bx,dx
        add  [si],bx
        ENDP 4

; Approach(value,target,step) -> AX: move value toward target by step
Approach:
        push bp
        mov  bp,sp
        push bx
        mov  ax,[bp+8]
        mov  bx,[bp+6]
        cmp  ax,bx
        jl   .up
        jg   .dn
        jmp  .out
.up:    add  ax,[bp+4]
        cmp  ax,bx
        jle  .out
        mov  ax,bx
        jmp  .out
.dn:    sub  ax,[bp+4]
        cmp  ax,bx
        jge  .out
        mov  ax,bx
.out:   pop  bx
        pop  bp
        ret  6

; Overlap(ax,ay,aw,ah,bx,by,bw,bh) -> AX = 1 if the rectangles overlap
Overlap:
        push bp
        mov  bp,sp
        push bx
        mov  ax,[bp+18]
        mov  bx,[bp+10]
        add  bx,[bp+6]
        cmp  ax,bx
        jge  .no
        mov  ax,[bp+10]
        mov  bx,[bp+18]
        add  bx,[bp+14]
        cmp  ax,bx
        jge  .no
        mov  ax,[bp+16]
        mov  bx,[bp+8]
        add  bx,[bp+4]
        cmp  ax,bx
        jge  .no
        mov  ax,[bp+8]
        mov  bx,[bp+16]
        add  bx,[bp+12]
        cmp  ax,bx
        jge  .no
        mov  ax,1
        jmp  .out
.no:    xor  ax,ax
.out:   pop  bx
        pop  bp
        ret  16

; ClearPressed: forget all new-key events
ClearPressed:
        PROC
        mov  di,pressed
        mov  cx,64
        xor  ax,ax
        rep  stosw
        ENDP 0

; ====================================================================
;  MODULE 13 : score, coins, lives
; ====================================================================
; AddScore(points): 32-bit ADD/ADC, clamped to 999999
AddScore:
        PROC
        mov  ax,[bp+4]
        add  [score],ax
        adc  word [score+2],0
        cmp  word [score+2],0Fh
        jb   .ok
        ja   .clamp
        cmp  word [score],423Fh
        jbe  .ok
.clamp: mov  word [score+2],0Fh
        mov  word [score],423Fh
.ok:    ENDP 2

AddLife:                            ; lives + 1 (max 99)
        cmp  word [lives],99
        jae  .o
        inc  word [lives]
.o:     ret

AddCoin:                            ; coins + 1; 100 coins = extra life
        inc  word [coins]
        cmp  word [coins],100
        jb   .o
        mov  word [coins],0
        call AddLife
.o:     ret

; ====================================================================
;  Level reset / new game
; ====================================================================
ResetLevel:
        PROC
        call ResetMap
        mov  si,enemy_init
        mov  di,enemies
        mov  cx,NENT*REC/2
        rep  movsw
        xor  ax,ax
        mov  [hx],ax
        mov  [hxf],ax
        mov  [hyf],ax
        mov  [hvx],ax
        mov  [hvy],ax
        mov  [hdir],ax
        mov  [hform],ax
        mov  [hinv],ax
        mov  [hchain],ax
        mov  [camx],ax
        mov  [clkacc],ax
        mov  [popt],ax
        mov  [winstep],ax
        mov  word [hx],32           ; Mario starts at world x = 32
        mov  word [hy],160          ; feet on top of row 10
        mov  word [hhp],1
        mov  word [hh],16
        mov  word [time],300
        call ClearPressed
        ENDP 0

NewGame:
        mov  word [score],0
        mov  word [score+2],0
        mov  word [coins],0
        mov  word [lives],3
        call ResetLevel
        ret

; ====================================================================
;  MODULE 9 : Mario physics
; ====================================================================
; UpdateMario: horizontal speed, jump, gravity, move one axis at a time
UpdateMario:
        PROC
        mov  ax,[hy]
        mov  [prevfy],ax
        mov  bx,WALKMAX
        cmp  byte [keys+K_SHIFT],0
        je   .dir
        mov  bx,RUNMAX
.dir:   mov  al,[keys+K_RIGHT]
        mov  ah,[keys+K_LEFT]
        cmp  al,ah
        je   .fric
        or   al,al
        jz   .left
        mov  word [hdir],0
        mov  cx,ACC
        cmp  word [hvx],0
        jge  .acc
        shl  cx,1                   ; braking is faster
        jmp  .acc
.left:  mov  word [hdir],1
        neg  bx
        mov  cx,ACC
        cmp  word [hvx],0
        jle  .acc
        shl  cx,1
.acc:   push word [hvx]
        push bx
        push cx
        jmp  .appr
.fric:  push word [hvx]
        push word 0
        push word FRIC
.appr:  call Approach
        mov  [hvx],ax
        cmp  byte [pressed+K_SPACE],0
        je   .vj
        mov  byte [pressed+K_SPACE],0
        cmp  word [honground],0
        je   .vj                    ; no double jump
        mov  word [hvy],JUMPV
.vj:    cmp  word [hvy],0           ; variable jump height
        jge  .grav
        cmp  byte [keys+K_SPACE],0
        jne  .grav
        cmp  word [hvy],CUTOFF
        jge  .grav
        mov  word [hvy],CUTOFF
.grav:  add  word [hvy],GRAV
        cmp  word [hvy],MAXFALL
        jle  .movex
        mov  word [hvy],MAXFALL
.movex: push word hx
        push word [hvx]
        call AddVel
        mov  ax,[hvx]
        or   ax,ax
        jz   .clampx
        jl   .mleft
        mov  bx,[hx]                ; moving right: test right edge
        add  bx,13
        push bx
        mov  ax,[hy]
        sub  ax,[hh]
        push ax
        push word [hh]
        call SolidCol
        or   ax,ax
        jz   .clampx
        mov  ax,[hx]
        add  ax,13
        and  ax,0FFF0h
        sub  ax,14
        mov  [hx],ax
        jmp  .stopx
.mleft: mov  bx,[hx]                ; moving left: test left edge
        add  bx,2
        push bx
        mov  ax,[hy]
        sub  ax,[hh]
        push ax
        push word [hh]
        call SolidCol
        or   ax,ax
        jz   .clampx
        mov  ax,[hx]
        add  ax,2
        and  ax,0FFF0h
        add  ax,14
        mov  [hx],ax
.stopx: mov  word [hxf],0
        mov  word [hvx],0
.clampx:cmp  word [hx],944          ; right end of the level
        jle  .movey
        mov  word [hx],944
        mov  word [hvx],0
.movey: mov  word [honground],0
        push word hy
        push word [hvy]
        call AddVel
        mov  ax,[hvy]
        or   ax,ax
        jl   .rise
        mov  ax,[hx]                ; falling: tile under the feet?
        add  ax,2
        push ax
        push word [hy]
        call SolidRow
        or   ax,ax
        jz   .done
        mov  ax,[hy]
        and  ax,0FFF0h
        mov  [hy],ax
        mov  word [hyf],0
        mov  word [hvy],0
        mov  word [honground],1
        mov  word [hchain],0
        jmp  .done
.rise:  mov  ax,[hx]                ; rising: tile above the head?
        add  ax,2
        push ax
        mov  ax,[hy]
        sub  ax,[hh]
        push ax
        call SolidRow
        or   ax,ax
        jz   .done
        mov  ax,[hx]
        add  ax,8
        shr  ax,4
        push ax                     ; column under head centre
        mov  ax,[hy]
        sub  ax,[hh]
        shr  ax,4
        push ax                     ; row of the block
        call HitBlock
        mov  ax,[hy]
        sub  ax,[hh]
        and  ax,0FFF0h
        add  ax,16
        add  ax,[hh]
        mov  [hy],ax
        mov  word [hyf],0
        mov  word [hvy],0
.done:  ENDP 0

; UpdateCamera: Section 5.3 rules (never scrolls back, clamps, left wall)
UpdateCamera:
        PROC
        mov  ax,[hx]
        sub  ax,160
        cmp  ax,MAXCAM
        jle  .a
        mov  ax,MAXCAM
.a:     cmp  ax,[camx]
        jle  .b
        mov  [camx],ax
.b:     mov  ax,[camx]
        cmp  [hx],ax
        jge  .out
        mov  [hx],ax                ; invisible wall at the left screen edge
        mov  word [hxf],0
        mov  word [hvx],0
.out:   ENDP 0

; ====================================================================
;  MODULE 12 : blocks, coins, mushrooms
; ====================================================================
; HitBlock(col,row): Mario's head hit this tile from below
HitBlock:
        PROC
        mov  ax,[bp+6]
        shl  ax,4
        push ax
        mov  ax,[bp+4]
        shl  ax,4
        push ax
        call GetTile
        cmp  al,2
        je   .brick
        cmp  al,3
        je   .coin
        cmp  al,4
        je   .mush
        jmp  .out
.brick: cmp  word [hform],0
        je   .out                   ; Small Mario: nothing
        push word [bp+6]
        push word [bp+4]
        push word '0'
        call SetTile
        push word 50
        call AddScore
        jmp  .out
.coin:  push word [bp+6]
        push word [bp+4]
        push word '5'
        call SetTile
        push word 200
        call AddScore
        call AddCoin
        mov  ax,[bp+6]
        shl  ax,4
        mov  [popx],ax
        mov  ax,[bp+4]
        shl  ax,4
        sub  ax,16
        mov  [popy],ax
        mov  word [popt],14
        jmp  .out
.mush:  push word [bp+6]
        push word [bp+4]
        push word '5'
        call SetTile
        mov  ax,[bp+6]
        shl  ax,4
        push ax
        mov  ax,[bp+4]
        shl  ax,4
        push ax
        call SpawnMushroom
.out:   ENDP 4

; SpawnMushroom(x,y): y = feet position (top of the block)
SpawnMushroom:
        PROC
        mov  bx,enemies+6*REC
        mov  cx,4
.l:     cmp  word [bx+E_STATE],0
        je   .f
        add  bx,REC
        loop .l
        jmp  .out
.f:     mov  word [bx+E_STATE],2
        mov  word [bx+E_TYPE],2
        mov  ax,[bp+6]
        mov  [bx+E_X],ax
        mov  word [bx+E_XF],0
        mov  ax,[bp+4]
        mov  [bx+E_Y],ax
        mov  word [bx+E_VX],MUSHV
        mov  word [bx+E_T],0
.out:   ENDP 4

; TileScan: coins and the flag pole inside Mario's rectangle
TileScan:
        PROC
        mov  ax,[hx]
        add  ax,2
        shr  ax,4
        mov  bx,ax                  ; first column
        mov  ax,[hx]
        add  ax,13
        shr  ax,4
        mov  dx,ax                  ; last column
        mov  ax,[hy]
        sub  ax,[hh]
        sar  ax,4
        jns  .p
        xor  ax,ax
.p:     mov  si,ax                  ; first row
        mov  ax,[hy]
        dec  ax
        sar  ax,4
        mov  cx,ax                  ; last row
.row:   mov  di,bx
.col:   mov  ax,di
        shl  ax,4
        push ax
        mov  ax,si
        shl  ax,4
        push ax
        call GetTile
        cmp  al,11
        je   .coin
        cmp  al,12
        jb   .nx
        cmp  al,13
        ja   .nx
        call WinTouch
        jmp  .out
.coin:  push di
        push si
        push word '0'
        call SetTile
        push word 200
        call AddScore
        call AddCoin
.nx:    inc  di
        cmp  di,dx
        jle  .col
        inc  si
        cmp  si,cx
        jle  .row
.out:   ENDP 0

; WinTouch: flag pole touched - score by height, start the win sequence
WinTouch:
        PROC
        mov  ax,[hy]
        dec  ax
        shr  ax,4                   ; map row of Mario's feet
        mov  bx,5000
        cmp  ax,3
        jbe  .add
        mov  bx,2000
        cmp  ax,4
        je   .add
        mov  bx,800
        cmp  ax,5
        je   .add
        mov  bx,400
        cmp  ax,7
        jbe  .add
        mov  bx,100
.add:   push bx
        call AddScore
        mov  word [state],S_WIN
        mov  word [hvx],0
        mov  word [hvy],0
        mov  word [honground],0
        mov  word [hinv],0
        mov  word [hdir],0
        mov  word [hx],908
        mov  word [winstep],0
        call ClearPressed
        ENDP 0

; ====================================================================
;  MODULE 11 : enemies, shells, mushrooms
; ====================================================================
; UpdateEnemy(rec): activation, gravity, turning, removal
UpdateEnemy:
        PROC
        mov  si,[bp+4]
        mov  ax,[si+E_STATE]
        or   ax,ax
        jz   .out
        mov  dx,[camx]
        sub  dx,48
        cmp  [si+E_X],dx            ; far left of the screen: remove
        jl   .remove
        cmp  word [si+E_Y],208      ; fell below the map: remove
        jg   .remove
        cmp  ax,1
        je   .wait
        cmp  ax,3
        je   .flat
        mov  ax,[si+E_X]            ; gravity: solid tile under the centre?
        add  ax,8
        push ax
        push word [si+E_Y]
        call SolidAt
        mov  bx,ax                  ; bx = standing on ground
        or   bx,bx
        jz   .fall
        and  word [si+E_Y],0FFF0h
        jmp  .timer
.fall:  add  word [si+E_Y],3
.timer: cmp  word [si+E_STATE],5
        jne  .horiz
        cmp  word [si+E_T],0
        je   .horiz
        dec  word [si+E_T]          ; kick grace time
.horiz: cmp  word [si+E_VX],0
        je   .out
        cmp  word [si+E_TYPE],1     ; Koopa turns at platform edges
        jne  .move
        cmp  word [si+E_STATE],2
        jne  .move
        or   bx,bx
        jz   .move
        mov  ax,[si+E_X]
        cmp  word [si+E_VX],0
        jg   .ahead
        dec  ax
        jmp  .probe
.ahead: add  ax,16
.probe: push ax
        push word [si+E_Y]
        call SolidAt
        or   ax,ax
        jnz  .move
        neg  word [si+E_VX]
        jmp  .out
.move:  push word [si+E_X]          ; remember old position
        push word [si+E_XF]
        lea  ax,[si+E_X]
        push ax
        push word [si+E_VX]
        call AddVel
        mov  ax,[si+E_X]
        cmp  word [si+E_VX],0
        jl   .edge
        add  ax,15
.edge:  push ax
        mov  ax,[si+E_Y]
        sub  ax,8
        push ax
        call SolidAt
        pop  dx
        pop  cx
        or   ax,ax
        jz   .out
        mov  [si+E_X],cx            ; wall: undo move and turn around
        mov  [si+E_XF],dx
        neg  word [si+E_VX]
        jmp  .out
.wait:  mov  ax,[si+E_X]            ; start when within one tile of the screen
        sub  ax,[camx]
        cmp  ax,336
        jge  .out
        mov  word [si+E_STATE],2
        mov  bx,[si+E_TYPE]
        shl  bx,1
        mov  ax,[spdtab+bx]
        cmp  word [si+E_TYPE],2
        je   .setv
        neg  ax
.setv:  mov  [si+E_VX],ax
        jmp  .out
.flat:  dec  word [si+E_T]
        jnz  .out
.remove:mov  word [si+E_STATE],0
.out:   ENDP 2

; EnemyPair(rec): walking enemies turn at each other; sliding shell kills (+500)
EnemyPair:
        PROC
        mov  si,[bp+4]
        mov  ax,[si+E_STATE]
        cmp  ax,2
        je   .go
        cmp  ax,5
        jne  .out
.go:    cmp  word [si+E_TYPE],2
        je   .out
        mov  di,enemies
        mov  cx,NENT
.lp:    cmp  di,si
        je   .next
        cmp  word [di+E_TYPE],2
        je   .next
        mov  ax,[di+E_STATE]
        cmp  ax,2
        je   .chk
        cmp  ax,4
        jne  .next
.chk:   mov  ax,[si+E_X]
        sub  ax,[di+E_X]
        jns  .a1
        neg  ax
.a1:    cmp  ax,14
        jge  .next
        mov  ax,[si+E_Y]
        sub  ax,[di+E_Y]
        jns  .a2
        neg  ax
.a2:    cmp  ax,10
        jge  .next
        cmp  word [si+E_STATE],5
        jne  .rev
        cmp  word [di+E_STATE],2
        jne  .next
        mov  word [di+E_STATE],0    ; shell kills it
        push word 500
        call AddScore
        jmp  .next
.rev:   neg  word [si+E_VX]
        cmp  word [si+E_VX],0
        jg   .r1
        dec  word [si+E_X]
        jmp  .next
.r1:    inc  word [si+E_X]
.next:  add  di,REC
        loop .lp
.out:   ENDP 2

UpdateEnemies:
        PROC
        mov  bx,enemies
        mov  cx,NENT
.l:     push bx
        call UpdateEnemy
        push bx
        call EnemyPair
        add  bx,REC
        loop .l
        ENDP 0

; ====================================================================
;  MODULE 10 : Mario against enemies and items
; ====================================================================
; MarioHits(rec) -> AX = 1 if Mario's hitbox overlaps the record
MarioHits:
        push bp
        mov  bp,sp
        push si
        mov  si,[bp+4]
        mov  ax,[hx]
        add  ax,2
        push ax
        mov  ax,[hy]
        sub  ax,[hh]
        push ax
        push word 12
        push word [hh]
        push word [si+E_X]
        mov  ax,[si+E_Y]
        sub  ax,16
        push ax
        push word 16
        push word 16
        call Overlap
        pop  si
        pop  bp
        ret  2

; StompScore: stomp chain points (word table), 1-UP after the 10th
StompScore:
        PROC
        mov  bx,[hchain]
        cmp  bx,10
        jae  .life
        shl  bx,1
        push word [stomptab+bx]
        call AddScore
        jmp  .inc
.life:  call AddLife
.inc:   cmp  word [hchain],20
        jae  .o
        inc  word [hchain]
.o:     ENDP 0

; Hurt: damage from an enemy (Section 5.7)
Hurt:
        PROC
        cmp  word [hinv],0
        jne  .out
        cmp  word [hform],0
        je   .die
        mov  word [hform],0         ; Super -> Small, feet stay fixed
        mov  word [hhp],1
        mov  word [hh],16
        mov  word [hinv],INVULN
        jmp  .out
.die:   push word 0
        call KillMario
.out:   ENDP 0

; KillMario(pit): start the DYING state (pit = 1 skips the upward hop)
KillMario:
        PROC
        mov  word [state],S_DYING
        mov  word [hvx],0
        mov  word [hvy],0
        cmp  word [bp+4],0
        jne  .set
        mov  word [hvy],DEATHV
.set:   mov  word [honground],0
        mov  word [hinv],0
        ENDP 2

; MarioVsEntity(rec): stomp / hurt / kick / collect
MarioVsEntity:
        PROC
        mov  si,[bp+4]
        mov  ax,[si+E_STATE]
        cmp  ax,2
        jb   .out
        cmp  ax,3
        je   .out
        cmp  ax,5
        jne  .test
        cmp  word [si+E_T],0        ; kicked shell ignores Mario for 8 frames
        jne  .out
.test:  push si
        call MarioHits
        or   ax,ax
        jz   .out
        cmp  word [si+E_TYPE],2
        je   .mush
        xor  bx,bx                  ; bx = 1 when this is a stomp
        cmp  word [hvy],0
        jle  .st2
        mov  ax,[si+E_Y]
        sub  ax,8
        cmp  [prevfy],ax            ; feet were above the upper half
        jg   .st2
        inc  bx
.st2:   cmp  word [si+E_STATE],4
        je   .kick
        or   bx,bx
        jnz  .stomp
        call Hurt
        jmp  .out
.stomp: call StompScore
        cmp  word [si+E_STATE],5
        je   .stop
        cmp  word [si+E_TYPE],1
        je   .stop
        mov  word [si+E_STATE],3    ; Goomba flattened for 1 s
        mov  word [si+E_T],30
        mov  word [si+E_VX],0
        jmp  .bounce
.stop:  mov  word [si+E_STATE],4    ; Koopa -> shell / sliding shell stops
        mov  word [si+E_VX],0
.bounce:mov  word [hvy],BOUNCE
        cmp  byte [keys+K_SPACE],0
        je   .nb
        mov  word [hvy],BOUNCEH
.nb:    mov  ax,[si+E_Y]
        sub  ax,16
        mov  [hy],ax
        mov  word [hyf],0
        jmp  .out
.kick:  push word 400
        call AddScore
        mov  word [si+E_STATE],5
        mov  word [si+E_T],8
        mov  word [si+E_VX],SHELLSPD
        mov  ax,[hx]
        add  ax,8
        mov  dx,[si+E_X]
        add  dx,8
        cmp  ax,dx
        jl   .kd
        neg  word [si+E_VX]         ; slide away from Mario
.kd:    or   bx,bx
        jnz  .bounce
        jmp  .out
.mush:  mov  word [si+E_STATE],0
        push word 1000
        call AddScore
        cmp  word [hform],0
        jne  .out
        mov  word [hform],1         ; Small -> Super, feet fixed
        mov  word [hhp],2
        mov  word [hh],32
.out:   ENDP 2

ResolveEntities:
        PROC
        mov  bx,enemies
        mov  cx,NENT
.l:     cmp  word [state],S_PLAY
        jne  .out
        push bx
        call MarioVsEntity
        add  bx,REC
        loop .l
.out:   ENDP 0

; UpdateClock: one second = 30 ticks; also invulnerability and coin pop-up
UpdateClock:
        PROC
        mov  ax,[dtk]
        add  [clkacc],ax
        cmp  word [clkacc],30
        jb   .inv
        sub  word [clkacc],30
        cmp  word [time],0
        je   .inv
        dec  word [time]
.inv:   cmp  word [hinv],0
        je   .pop
        dec  word [hinv]
.pop:   cmp  word [popt],0
        je   .out
        dec  word [popt]
.out:   ENDP 0

; ====================================================================
;  Drawing the game world and HUD
; ====================================================================
; DrawEntity(rec): enemy / shell / mushroom sprite
DrawEntity:
        PROC
        mov  si,[bp+4]
        cmp  word [si+E_STATE],0
        je   .out
        mov  ax,[si+E_X]
        sub  ax,[camx]              ; screen x
        cmp  ax,320
        jge  .out
        cmp  ax,-16
        jle  .out
        xor  cx,cx                  ; flags
        mov  bx,spr_goomba
        cmp  word [si+E_TYPE],2
        je   .mush
        cmp  word [si+E_TYPE],1
        je   .koopa
        cmp  word [si+E_STATE],3
        jne  .gw
        mov  bx,spr_flat
        jmp  .draw
.gw:    test word [si+E_X],8        ; walking animation: flip every 8 px
        jz   .draw
        mov  cx,1
        jmp  .draw
.koopa: mov  bx,spr_koopa
        cmp  word [si+E_STATE],2
        je   .kdir
        mov  bx,spr_shell
        jmp  .draw
.kdir:  cmp  word [si+E_VX],0
        jle  .draw
        mov  cx,1
        jmp  .draw
.mush:  mov  bx,spr_mush
.draw:  push ax
        mov  ax,[si+E_Y]
        sub  ax,16
        push ax
        push bx
        push cx
        call DrawSprite
.out:   ENDP 2

; DrawMario: pose from state (stand / run / jump), mirrored when facing left
DrawMario:
        PROC
        cmp  word [hinv],0
        je   .show
        test word [hinv],1          ; blink: skip every second frame
        jnz  .out
.show:  cmp  word [state],S_WIN
        jne  .ok
        cmp  word [winstep],0
        jne  .out
.ok:    mov  di,[hx]
        sub  di,[camx]
        mov  ax,2                   ; jump pose in the air
        cmp  word [honground],0
        je   .pose
        xor  ax,ax                  ; stand
        cmp  word [hvx],0
        je   .pose
        mov  ax,1                   ; run
.pose:  mov  ah,al
        xor  al,al                  ; ax = pose * 256
        mov  bx,[hdir]
        cmp  word [hform],0
        jne  .super
        add  ax,spr_msmall
        mov  cx,[hy]
        sub  cx,16
        SPR  di,cx,ax,bx
        jmp  .out
.super: mov  cx,[hy]
        sub  cx,32
        SPR  di,cx,spr_shead,bx
        add  ax,spr_sbody
        mov  cx,[hy]
        sub  cx,16
        SPR  di,cx,ax,bx
.out:   ENDP 0

DrawPopup:                          ; coin that pops out of a "?" block
        PROC
        cmp  word [popt],0
        je   .out
        mov  ax,[popx]
        sub  ax,[camx]
        push ax
        mov  bx,14
        sub  bx,[popt]
        shl  bx,1
        mov  ax,[popy]
        sub  ax,bx
        push ax
        push word spr_coin
        push word 0
        call DrawSprite
.out:   ENDP 0

; DrawHUD: top 16 pixel strip (SCORE COINS WORLD TIME LIVES HEALTH)
DrawHUD:
        PROC
        FILL 0,0,320,16,C_BLACK
        STR  4,0,s_score,C_YEL,1
        STR  64,0,s_coins,C_YEL,1
        STR  116,0,s_world,C_YEL,1
        STR  176,0,s_time,C_YEL,1
        STR  224,0,s_lives,C_YEL,1
        STR  272,0,s_health,C_YEL,1
        push word 4
        push word 8
        push word [score]
        push word [score+2]
        push word 6
        call DrawNum
        push word 64
        push word 8
        push word 'x'
        push word C_WHITE
        push word 1
        call DrawChar
        push word 72
        push word 8
        push word [coins]
        push word 0
        push word 2
        call DrawNum
        STR  116,8,s_w11,C_WHITE,1
        push word 176
        push word 8
        push word [time]
        push word 0
        push word 3
        call DrawNum
        push word 224
        push word 8
        push word 'x'
        push word C_WHITE
        push word 1
        call DrawChar
        mov  ax,1
        cmp  word [lives],10
        jb   .l1
        inc  ax
.l1:    push word 232
        push word 8
        push word [lives]
        push word 0
        push ax
        call DrawNum
        push word 272               ; two hearts: red = filled, grey = empty
        push word 8
        push word 3
        push word C_RED
        push word 1
        call DrawChar
        mov  ax,C_GRAY
        cmp  word [hhp],2
        jb   .h2
        mov  ax,C_RED
.h2:    push word 284
        push word 8
        push word 3
        push ax
        push word 1
        call DrawChar
        ENDP 0

; DrawFrame: Section 5.13 steps 9 and 10
DrawFrame:
        PROC
        push word C_SKY
        call ClearFB
        call DrawMap
        call DrawPopup
        mov  bx,enemies
        mov  cx,NENT
.e:     push bx
        call DrawEntity
        add  bx,REC
        loop .e
        call DrawMario
        FILL 0,192,320,8,C_BLACK
        call DrawHUD
        call Present
        ENDP 0

; ====================================================================
;  MODULE 14 : game states and screens
; ====================================================================
; ---- TITLE
st_title:
        PROC
        CONSUME K_UP
        jnz  .tog
        CONSUME K_DOWN
        jz   .ent
.tog:   xor  word [sel],1
.ent:   CONSUME K_ENTER
        jz   .esc
        cmp  word [sel],0
        jne  .exit
        call NewGame
        mov  word [state],S_PLAY
        jmp  .out
.esc:   CONSUME K_ESC
        jz   .draw
.exit:  mov  word [state],S_EXIT
        jmp  .out
.draw:  call DrawTitle
.out:   ENDP 0

DrawTitle:
        PROC
        push word C_SKY
        call ClearFB
        xor  si,si
.top:   SPR  si,0,spr_brick,0
        SPR  si,176,spr_brick,0
        add  si,16
        cmp  si,320
        jb   .top
        mov  si,16
.side:  SPR  0,si,spr_brick,0
        SPR  304,si,spr_brick,0
        add  si,16
        cmp  si,176
        jb   .side
        mov  si,16
.gr:    SPR  si,160,spr_ground,0
        add  si,16
        cmp  si,304
        jb   .gr
        STR  30,34,s_title,C_DIRT,3
        STR  28,32,s_title,C_RED,3
        STR  116,66,s_engine,C_WHITE,1
        FILL 90,84,140,60,C_WHITE
        FILL 92,86,136,56,C_BLACK
        mov  ax,C_WHITE
        cmp  word [sel],0
        jne  .c1
        mov  ax,C_YEL
.c1:    push word 128
        push word 96
        push word s_start
        push ax
        push word 1
        call DrawStr
        mov  ax,C_WHITE
        cmp  word [sel],1
        jne  .c2
        mov  ax,C_YEL
.c2:    push word 128
        push word 118
        push word s_exit
        push ax
        push word 1
        call DrawStr
        mov  ax,[sel]
        mov  bx,22
        mul  bx
        add  ax,96
        push word 108
        push ax
        push word s_arrow
        push word C_YEL
        push word 1
        call DrawStr
        SPR  32,144,spr_msmall,0
        SPR  256,144,spr_goomba,0
        STR  44,166,s_team,C_WHITE,1
        FILL 0,192,320,8,C_BLACK
        call Present
        ENDP 0

; ---- PLAYING (the ten steps of Section 5.13)
st_play:
        PROC
        CONSUME K_ESC
        jnz  .title
        CONSUME K_P
        jnz  .pause
        CONSUME K_F1                ; debug keys (listed in README)
        jz   .f2
        mov  word [time],5
.f2:    CONSUME K_F2
        jz   .upd
        mov  word [coins],99
.upd:   call UpdateMario
        call UpdateEnemies
        call ResolveEntities
        cmp  word [state],S_PLAY
        jne  .draw
        call UpdateClock
        mov  ax,[hy]                ; pit: top of Mario below the map
        sub  ax,[hh]
        cmp  ax,192
        jl   .tm
        push word 1
        call KillMario
        jmp  .draw
.tm:    cmp  word [time],0
        jne  .tile
        push word 0
        call KillMario
        jmp  .draw
.tile:  call TileScan
        cmp  word [state],S_PLAY
        jne  .draw
        call UpdateCamera
.draw:  call DrawFrame
        jmp  .out
.title: mov  word [state],S_TITLE
        mov  word [sel],0
        call ClearPressed
        jmp  .out
.pause: mov  word [state],S_PAUSE
        FILL 84,76,152,56,C_WHITE
        FILL 86,78,148,52,C_BLACK
        STR  112,84,s_paused,C_YEL,2
        STR  92,110,s_resume,C_WHITE,1
        call Present
.out:   ENDP 0

; ---- PAUSED
st_pause:
        PROC
        CONSUME K_P
        jz   .esc
        mov  word [state],S_PLAY
        jmp  .out
.esc:   CONSUME K_ESC
        jz   .out
        mov  word [state],S_TITLE
        mov  word [sel],0
.out:   ENDP 0

; ---- DYING: hop, then fall through the bottom of the screen
st_dying:
        PROC
        add  word [hvy],GRAV
        cmp  word [hvy],MAXFALL
        jle  .m
        mov  word [hvy],MAXFALL
.m:     push word hy
        push word [hvy]
        call AddVel
        mov  ax,[hy]
        sub  ax,[hh]
        cmp  ax,200
        jl   .draw
        dec  word [lives]
        mov  word [scrtimer],0
        mov  word [state],S_LIFE
        cmp  word [lives],0
        jg   .out
        mov  word [state],S_OVER
        call ClearPressed
        jmp  .out
.draw:  call DrawFrame
.out:   ENDP 0

; ---- LIFE LOST screen (2 s), then the level restarts
st_life:
        PROC
        mov  ax,[dtk]
        add  [scrtimer],ax
        push word C_BLACK
        call ClearFB
        STR  88,40,s_lw,C_WHITE,2
        SPR  100,84,spr_msmall,0
        push word 136
        push word 88
        push word 'x'
        push word C_WHITE
        push word 2
        call DrawChar
        mov  ax,[lives]
        xor  dx,dx
        mov  bx,10
        div  bx                     ; ax = tens, dx = ones
        mov  si,160
        or   ax,ax
        jz   .ones
        add  ax,'0'
        push si
        push word 88
        push ax
        push word C_WHITE
        push word 2
        call DrawChar
        add  si,16
.ones:  add  dx,'0'
        push si
        push word 88
        push dx
        push word C_WHITE
        push word 2
        call DrawChar
        STR  80,140,s_ll,C_YEL,2
        call Present
        cmp  word [scrtimer],60
        jb   .out
        call ResetLevel
        mov  word [state],S_PLAY
.out:   ENDP 0

; ---- WIN SEQUENCE: slide down the pole, vanish, then LEVEL COMPLETE
st_win:
        PROC
        cmp  word [winstep],0
        jne  .hide
        add  word [hy],3
        cmp  word [hy],144
        jl   .draw
        mov  word [hy],144
        mov  word [winstep],1
        jmp  .draw
.hide:  inc  word [winstep]
        cmp  word [winstep],32
        jb   .draw
        mov  ax,[score]             ; keep the pre-bonus score for the screen
        mov  [prescore],ax
        mov  ax,[score+2]
        mov  [prescore+2],ax
        mov  ax,[time]
        mov  bx,50
        mul  bx                     ; bonus = time * 50
        mov  [bonus],ax
        push ax
        call AddScore
        mov  word [state],S_COMPL
        call ClearPressed
        jmp  .out
.draw:  call DrawFrame
.out:   ENDP 0

; ---- LEVEL COMPLETE
st_compl:
        PROC
        push word C_BLACK
        call ClearFB
        FILL 24,16,272,168,C_YEL
        FILL 28,20,264,160,C_BLACK
        STR  40,32,s_lc,C_YEL,2
        STR  44,72,s_score,C_WHITE,1
        STR  44,88,s_coins,C_WHITE,1
        STR  44,104,s_tl,C_WHITE,1
        STR  44,120,s_tb,C_WHITE,1
        STR  44,136,s_fin,C_YEL,1
        push word 148
        push word 72
        push word [prescore]
        push word [prescore+2]
        push word 6
        call DrawNum
        push word 148
        push word 88
        push word 'x'
        push word C_WHITE
        push word 1
        call DrawChar
        push word 156
        push word 88
        push word [coins]
        push word 0
        push word 2
        call DrawNum
        push word 148
        push word 104
        push word [time]
        push word 0
        push word 3
        call DrawNum
        STR  172,104,s_x50,C_WHITE,1
        push word 232
        push word 104
        push word [bonus]
        push word 0
        push word 5
        call DrawNum
        push word 148
        push word 120
        push word '+'
        push word C_WHITE
        push word 1
        call DrawChar
        push word 156
        push word 120
        push word [bonus]
        push word 0
        push word 5
        call DrawNum
        push word 148
        push word 136
        push word [score]
        push word [score+2]
        push word 6
        call DrawNum
        STR  68,164,s_cont,C_LGRN,1
        call Present
        CONSUME K_ENTER
        jz   .out
        mov  word [state],S_TITLE
        mov  word [sel],0
        call ClearPressed
.out:   ENDP 0

; ---- GAME OVER
st_over:
        PROC
        push word C_BLACK
        call ClearFB
        FILL 40,24,240,152,C_RED
        FILL 44,28,232,144,C_BLACK
        STR  52,52,s_go,C_RED,3
        STR  84,100,s_fs,C_WHITE,1
        push word 184
        push word 100
        push word [score]
        push word [score+2]
        push word 6
        call DrawNum
        STR  84,120,s_coinsc,C_YEL,1
        push word 140
        push word 120
        push word [coins]
        push word 0
        push word 2
        call DrawNum
        STR  172,120,s_timec,C_YEL,1
        push word 212
        push word 120
        push word [time]
        push word 0
        push word 3
        call DrawNum
        STR  60,150,s_enter,C_LGRN,1
        call Present
        CONSUME K_ENTER
        jz   .out
        mov  word [state],S_TITLE
        mov  word [sel],0
        call ClearPressed
.out:   ENDP 0

st_exit:
        ret

; ====================================================================
;  DATA
; ====================================================================
statetab dw st_title,st_play,st_pause,st_dying,st_life,st_win,st_compl,st_over,st_exit
spdtab   dw 0080h,00C0h,0100h           ; Goomba 0.5, Koopa 0.75, mushroom 1.0
stomptab dw 100,200,400,500,800,1000,2000,4000,5000,8000

palette:                                ; 16 colours, 6-bit R,G,B
        db 0,0,0,      23,37,63,   0,40,0,     24,10,0
        db 56,6,6,     8,8,56,     48,22,6,    63,48,32
        db 52,40,20,   63,56,6,    63,63,63,   28,28,28
        db 24,56,24,   63,40,8,    36,8,8,     52,52,52

s_title  db 'SUPER MARIO',0
s_engine db 'E N G I N E',0
s_start  db 'START GAME',0
s_exit   db 'EXIT',0
s_arrow  db '>',0
s_team   db 'EL2003 COAL  |  Group #XX',0
s_score  db 'SCORE',0
s_coins  db 'COINS',0
s_world  db 'WORLD',0
s_w11    db '1-1',0
s_time   db 'TIME',0
s_lives  db 'LIVES',0
s_health db 'HEALTH',0
s_paused db 'PAUSED',0
s_resume db 'Press P to resume',0
s_lw     db 'WORLD 1-1',0
s_ll     db 'LIVES LEFT',0
s_go     db 'GAME OVER',0
s_fs     db 'Final Score:',0
s_coinsc db 'Coins:',0
s_timec  db 'Time:',0
s_enter  db 'Press ENTER for the title',0
s_lc     db 'LEVEL COMPLETE!',0
s_tl     db 'TIME LEFT',0
s_tb     db 'TIME BONUS',0
s_fin    db 'FINAL SCORE',0
s_x50    db ' x 50 =',0
s_cont   db 'Press ENTER to continue',0
msg_mem  db 'Not enough memory.',13,10,'$'

; tile code -> sprite address, flags (0 = sky, nothing drawn)
tiletab dw 0,0, spr_ground,0, spr_brick,0, spr_q,0, spr_q,0, spr_empty,0
        dw spr_pipet,0, spr_pipet,1, spr_pipeb,0, spr_pipeb,1, spr_stair,0
        dw spr_coin,0, spr_pole,0, spr_poletop,0

; Level 60 x 12: 0 sky 1 ground 2 brick 3 ?coin 4 ?mushroom 5 empty
; 6-9 pipe 10(:) stair 11(;) coin 12(<) pole 13(=) pole top
levelmap:
        times 60 db '0'
        times 60 db '0'
        times 57 db '0'
        db '=00'
        times 57 db '0'
        db '<00'
        times 57 db '0'
        db '<00'
        times 57 db '0'
        db '<00'
        db '00000','3','0000','4','000','23232'
        times 12 db '0'
        db ';;;'
        times 10 db '0'
        db '22422','000',':','0000','<00'
        times 21 db '0'
        db ';;;;'
        times 9 db '0'
        db '67','0000',';;;'
        times 8 db '0'
        db '::','0000','<00'
        times 28 db '0'
        db '67','0000','89'
        times 14 db '0'
        db ':::','0000','<00'
        times 28 db '0'
        db '89','0000','89'
        times 13 db '0'
        db '::::','0000',':00'
        times 22 db '1'
        db '00'
        times 16 db '1'
        db '000'
        times 17 db '1'
        times 22 db '1'
        db '00'
        times 16 db '1'
        db '000'
        times 17 db '1'
%if ($-levelmap) != 720
 %error level map must be 720 bytes
%endif

; enemy start table: state, type, x, xfrac, feet y, vx, timer, spare
enemy_init:
        dw 1,0,304,0,160,0,0,0          ; Goomba
        dw 1,0,416,0,160,0,0,0          ; Goomba
        dw 1,0,496,0,160,0,0,0          ; Goomba
        dw 1,1,592,0,160,0,0,0          ; Koopa
        dw 1,0,736,0,160,0,0,0          ; Goomba
        dw 1,1,864,0,160,0,0,0          ; Koopa
        times 32 dw 0                   ; four free slots (mushrooms)

; ---------------------------------------------------------------- sprites
; colour chars: 0 clear 2 green 3 dark brown 4 red 5 blue 6 brick 7 skin
; 8 tan 9 yellow A white B gray C light green D orange
spr_msmall:                             ; small Mario: stand, run, jump
        R "0000044444000000"
        R "0000444444444000"
        R "0000333777030000"
        R "0003737777730000"
        R "0003733777773000"
        R "0003337777733000"
        R "0000007777777000"
        R "0000445444000000"
        R "0004445445444000"
        R "0044445555444400"
        R "0077455555547700"
        R "0077555555557700"
        R "0077555555557700"
        R "0000555005550000"
        R "0003330000333000"
        R "0033330000333300"
        R "0000044444000000"
        R "0000444444444000"
        R "0000333777030000"
        R "0003737777730000"
        R "0003733777773000"
        R "0003337777733000"
        R "0000007777777000"
        R "0000445444000000"
        R "0004445445444000"
        R "0044445555444400"
        R "0007455555547700"
        R "0077755555557000"
        R "0007755555577000"
        R "0033555555500000"
        R "0333500055333000"
        R "0330000000033300"
        R "0000044444000000"
        R "0000444444444000"
        R "0000333777030000"
        R "0003737777730000"
        R "0003733777773000"
        R "0003337777733000"
        R "0000007777777000"
        R "0000445444007700"
        R "0004445445444770"
        R "0044445555444477"
        R "0074455555544700"
        R "0000555555550000"
        R "0003555555553300"
        R "0333300000033300"
        R "3333000000003330"
        R "0000000000000000"
        times ($-spr_msmall-768) db 0
        times (768-($-spr_msmall)) db 0
spr_shead:                              ; Super Mario upper half (16x16)
        R "0000044444000000"
        R "0000444444444000"
        R "0000333777030000"
        R "0003737777730000"
        R "0003733777773000"
        R "0003337777733000"
        R "0000007777777000"
        R "0000445444000000"
        R "0004445445444000"
        R "0044445555444400"
        R "0077455555547700"
        R "0077555555557700"
        R "0077555555557700"
        R "0000555555550000"
        R "0000555555550000"
        R "0000555555550000"
        times ($-spr_shead-256) db 0
        times (256-($-spr_shead)) db 0
spr_sbody:                              ; Super Mario lower half: stand, run, jump
        R "0000555555550000"
        R "0000555555550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0000555005550000"
        R "0003335005333000"
        R "0003330000333000"
        R "0003330000333000"
        R "0033330000333300"
        R "0033330000333300"
        R "0033330000333300"
        R "0033330000333300"
        R "0000555555550000"
        R "0000555555500000"
        R "0000555555500000"
        R "0005555005550000"
        R "0055550000555000"
        R "0555500000055500"
        R "0333500000033300"
        R "3333000000003330"
        R "3330000000000333"
        R "3330000000000333"
        R "0300000000000030"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000555555550000"
        R "0000555555550000"
        R "0000555555550000"
        R "0000555555550000"
        R "0003355005533000"
        R "0033350000533300"
        R "0333500000053330"
        R "3333000000003333"
        R "3330000000000333"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        R "0000000000000000"
        times ($-spr_sbody-768) db 0
        times (768-($-spr_sbody)) db 0
spr_goomba:
        R "0000000000000000"
        R "0000006666000000"
        R "0000066666600000"
        R "0000666666660000"
        R "0006666666666000"
        R "0066AA6666AA6600"
        R "0666A3A66A3A6660"
        R "0666AAA66AAA6660"
        R "0666666666666660"
        R "0066666666666600"
        R "0000088888800000"
        R "0000088888800000"
        R "0000388888830000"
        R "0033333003333300"
        R "0333333003333330"
        R "0033330000333300"
spr_flat:
        %rep 8
        R "0000000000000000"
        %endrep
        R "0006666666666000"
        R "0066AA6666AA6600"
        R "0666666666666660"
        R "0666666666666660"
        R "0066888888886600"
        R "0033333333333300"
        R "0333333333333330"
        R "0033333333333300"
spr_koopa:
        R "0000000999000000"
        R "0000009999900000"
        R "000000A9A9900000"
        R "0000009999900000"
        R "0000000990000000"
        R "0000CCCCCC000000"
        R "000CC2C2CCC00000"
        R "00CC2C2C2CCC0000"
        R "00CCC2C2C2CC0000"
        R "00CC2C2C2CCC0000"
        R "000CCC2C2CC00000"
        R "0000CCCCCC000000"
        R "0009999999900000"
        R "0009900009900000"
        R "0099900009990000"
        R "0099000000990000"
spr_shell:
        %rep 8
        R "0000000000000000"
        %endrep
        R "0000CCCCCC000000"
        R "000CC2C2CCC00000"
        R "00CC2C2C2CCC0000"
        R "00CCC2C2C2CC0000"
        R "00CC2C2C2CCC0000"
        R "000CCC2C2CC00000"
        R "0000AAAAAAAA0000"
        R "0000AAAAAAAA0000"
spr_mush:
        R "0000000000000000"
        R "0000000000000000"
        R "0000044444400000"
        R "0004444444444000"
        R "0044AA4444AA4400"
        R "0444AA4444AA4440"
        R "0444444AA4444440"
        R "4444444AA4444444"
        R "44AA44444444AA44"
        R "0444444444444440"
        R "0000077777700000"
        R "0000073773700000"
        R "0000077777700000"
        R "0000077777700000"
        R "0000077777700000"
        R "0000077777700000"
spr_coin:
        R "0000000000000000"
        R "0000009999000000"
        R "0000099999900000"
        R "00000999D9900000"
        %rep 8
        R "0000099D99900000"
        %endrep
        R "0000099999900000"
        R "0000009999000000"
        R "0000000000000000"
        R "0000000000000000"
spr_ground:
        R "CCCCCCCCCCCCCCCC"
        R "2222222222222222"
        R "2222222222222222"
        %rep 5
        R "6666666666666666"
        R "6663666666666636"
        %endrep
        R "6666666666666666"
        R "6666666636666666"
        R "6666666666666666"
spr_brick:
        R "3333333333333333"
        %rep 3
        R "6666666366666663"
        %endrep
        R "3333333333333333"
        %rep 3
        R "6663666666636666"
        %endrep
        R "3333333333333333"
        %rep 3
        R "6666666366666663"
        %endrep
        R "3333333333333333"
        %rep 2
        R "6663666666636666"
        %endrep
        R "3333333333333333"
spr_q:
        R "3333333333333333"
        R "3DDDDDDDDDDDDDD3"
        R "3DDDD99999DDDDD3"
        R "3DDD99DDDD99DDD3"
        R "3DDD99DDDD99DDD3"
        R "3DDDDDDDD99DDDD3"
        R "3DDDDDDD99DDDDD3"
        R "3DDDDDD99DDDDDD3"
        R "3DDDDDD99DDDDDD3"
        R "3DDDDDDDDDDDDDD3"
        R "3DDDDDD99DDDDDD3"
        R "3DDDDDD99DDDDDD3"
        R "3DDDDDDDDDDDDDD3"
        R "3DDDDDDDDDDDDDD3"
        R "3DDDDDDDDDDDDDD3"
        R "3333333333333333"
spr_empty:
        R "3333333333333333"
        %rep 14
        R "3666666666666663"
        %endrep
        R "3333333333333333"
spr_stair:
        R "3333333333333333"
        %rep 14
        R "3888888888888883"
        %endrep
        R "3333333333333333"
spr_pipet:
        R "3333333333333333"
        %rep 14
        R "3CCCCCC222222222"
        %endrep
        R "3333333333333333"
spr_pipeb:
        %rep 16
        R "003CCCCC22222222"
        %endrep
spr_pole:
        %rep 16
        R "0000000C20000000"
        %endrep
spr_poletop:
        R "0000000CC0000000"
        R "0000000C20000000"
        R "00000444C2000000"
        R "00004444C2000000"
        R "000444444C200000"
        R "00004444C2000000"
        R "00000444C2000000"
        R "0000000C20000000"
        %rep 8
        R "0000000C20000000"
        %endrep
; ---------------------------------------------------------------- variables
fbseg   dw 0                ; segment of the off-screen frame buffer
fontseg dw 0
fontoff dw 0
old08   dw 0,0
old09   dw 0,0
ticks   dw 0
lastticks dw 0
acc     dw 0
dtk     dw 1
state   dw 0
sel     dw 0
ext     db 0
; hero
hx      dw 0                ; world x (whole) , fraction must follow
hxf     dw 0
hy      dw 0                ; feet y (whole), fraction follows
hyf     dw 0
hvx     dw 0
hvy     dw 0
hdir    dw 0                ; 0 right, 1 left
honground dw 0
hform   dw 0                ; 0 Small, 1 Super
hhp     dw 1
hh      dw 16               ; hitbox height
hinv    dw 0
hchain  dw 0
prevfy  dw 0
; world / game
camx    dw 0
score   dw 0,0              ; 32-bit
coins   dw 0
lives   dw 3
time    dw 300
clkacc  dw 0
popx    dw 0
popy    dw 0
popt    dw 0
winstep dw 0
scrtimer dw 0
prescore dw 0,0
bonus   dw 0
keys    times 128 db 0
pressed times 128 db 0
enemies times NENT*REC db 0
wmap    times MAPW*12 db 0
