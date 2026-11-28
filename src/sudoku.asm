; =============================================================================
;   UNIVERSITY PROJECT: SUDOKU IN ASSEMBLY LANGUAGE
; =============================================================================
;   A graphical Sudoku game written in x86 assembly (NASM syntax).
;
;   Platform : MS-DOS real mode, .COM program (runs in DOSBox)
;   Graphics : VGA mode 13h, 320x200 pixels, custom 18-colour palette,
;              double-buffered (drawn off-screen, copied on vertical retrace)
;   Text     : own 5x7 bitmap font (font.inc), drawn pixel by pixel
;   Puzzles  : 15 puzzles in 3 levels (puzzles.inc), each with a unique
;              solution; digits are randomly relabelled and the grid is
;              randomly transposed, so every game looks different
;
;   Build    : nasm -f bin -i src/ src/sudoku.asm -o SUDOKU.COM
;   Run      : dosbox SUDOKU.COM
;
;   Controls : arrows / WASD move, 1-9 place, 0 / Space / Del / Backspace
;              erase, H hint, N new puzzle, Esc menu (Esc again quits)
; =============================================================================

        cpu 186
        bits 16
        org 100h

; ----------------------------------------------------------------- layout
SCREEN_W     equ 320
CELL         equ 19                 ; cell pitch in pixels (18 px + 1 px line)
BOARD_X      equ 6
BOARD_Y      equ 22
BOARD_SIZE   equ 9*CELL+2           ; 173 px including the right/bottom edge
PANEL_X      equ 186
PANEL_Y      equ 22
PANEL_W      equ 130
PANEL_H      equ 173
LABEL_X      equ PANEL_X+7
VALUE_X      equ PANEL_X+67
STRIP_X      equ 80                 ; menu decoration: 9 tiles of 16 px, gap 2

; ----------------------------------------------------------------- colours
C_BG         equ 0
C_HEADER     equ 1
C_CELL       equ 2
C_PEER       equ 3                  ; same row / column / box as the cursor
C_CURSOR     equ 4
C_SAME       equ 5                  ; same digit as the selected cell
C_GIVEN      equ 6                  ; digits that came with the puzzle
C_USER       equ 7                  ; correct digits typed by the player
C_WRONG      equ 8                  ; wrong digits typed by the player
C_THIN       equ 9
C_THICK      equ 10
C_TEXT       equ 11
C_ACCENT     equ 12
C_MUTED      equ 13
C_PANEL      equ 14
C_SUCCESS    equ 15
C_WRONG_BG   equ 16
C_BAR        equ 17
PAL_COLORS   equ 18

; ----------------------------------------------------------------- keys
KEY_ESC      equ 1Bh
KEY_BACK     equ 08h
SCAN_UP      equ 48h
SCAN_DOWN    equ 50h
SCAN_LEFT    equ 4Bh
SCAN_RIGHT   equ 4Dh
SCAN_DEL     equ 53h

; ----------------------------------------------------------------- macros
; RECT x, y, w, h, colour  (constants or memory operands)
%macro RECT 5
        mov ax, %1
        mov bx, %2
        mov cx, %3
        mov dx, %4
        mov byte [color], %5
        call fill_rect
%endmacro

; TEXT x, y, scale, colour, string
%macro TEXT 5
        mov word [tx], %1
        mov word [ty], %2
        mov word [tscale], %3
        mov byte [color], %4
        mov si, %5
        call draw_string
%endmacro

; CTEXT y, scale, colour, string   (centred horizontally on the screen)
%macro CTEXT 4
        mov word [ty], %1
        mov word [tscale], %2
        mov byte [color], %3
        mov si, %4
        call draw_centered
%endmacro

; =============================================================================
;   PROGRAM START
; =============================================================================
start:
        cld
        mov ax, cs                  ; off-screen buffer = the 64 KB segment
        add ax, 1000h               ; right after this program
        mov [bufseg], ax

        mov ax, 0013h               ; BIOS: set VGA mode 13h (320x200x256)
        int 10h
        call set_palette

        mov ah, 0                   ; BIOS: read clock ticks -> random seed
        int 1Ah
        mov [seed], dx

main_menu:
        call render_menu
        call flip
.wait_key:
        mov ah, 0                   ; BIOS: wait for a key
        int 16h
        cmp al, KEY_ESC
        je quit
        cmp al, '1'
        jb .wait_key
        cmp al, '3'
        ja .wait_key
        sub al, '1'
        xor ah, ah
        mov [level], ax             ; 0 = easy, 1 = medium, 2 = hard
        call new_game

game_loop:
        call update_time
        cmp byte [dirty], 0
        je .input
        call render_game
        call flip
        mov byte [dirty], 0
.input:
        mov ah, 1                   ; BIOS: is a key waiting? (ZF = 1 if not)
        int 16h
        jz game_loop
        mov ah, 0                   ; read it: AL = ASCII, AH = scan code
        int 16h
        call handle_key
        cmp byte [to_menu], 0
        je game_loop
        mov byte [to_menu], 0
        jmp main_menu

quit:
        mov ax, 0003h               ; back to 80x25 text mode
        int 10h
        mov dx, msg_bye
        mov ah, 09h                 ; DOS: print string
        int 21h
        mov ax, 4C00h               ; DOS: exit
        int 21h

; =============================================================================
;   GAME LOGIC
; =============================================================================

; new_game: pick a random puzzle of [level], shuffle digits, maybe transpose.
new_game:
        pusha
        mov ah, 0
        int 1Ah
        add [seed], dx

        mov ax, PUZZLES_PER_LEVEL   ; puzzle = puzzle_data + (level*N + k)*162
        call rand
        mov bx, [level]
        imul bx, bx, PUZZLES_PER_LEVEL
        add ax, bx
        imul ax, ax, PUZZLE_BYTES
        add ax, puzzle_data
        mov [src_ptr], ax

        mov byte [perm], 0          ; perm[0] = 0 keeps empty cells empty
        mov bx, 1
.perm_init:
        mov [perm+bx], bl           ; perm[i] = i
        inc bx
        cmp bx, 9
        jbe .perm_init
        mov cx, 9                   ; Fisher-Yates shuffle of perm[1..9]
.shuffle:
        cmp cx, 1
        jbe .shuffled
        mov ax, cx
        call rand                   ; 0 .. i-1
        inc ax                      ; j = 1 .. i
        mov bx, ax
        mov si, cx
        mov al, [perm+bx]
        xchg al, [perm+si]
        mov [perm+bx], al
        dec cx
        jmp .shuffle
.shuffled:
        mov ax, 2
        call rand
        mov [transpose], al

        xor di, di                  ; di = destination cell 0..80
.copy:
        mov ax, di
        mov bl, 9
        div bl                      ; AL = row, AH = column
        cmp byte [transpose], 0
        je .no_transpose
        xchg al, ah
.no_transpose:
        mov bl, ah                  ; source cell = row*9 + column
        xor bh, bh
        xor ah, ah
        imul ax, ax, 9
        add ax, bx
        mov si, ax
        add si, [src_ptr]
        mov bl, [si]                ; puzzle digit (0 = empty)
        mov dl, [si+81]             ; solution digit
        xor bh, bh
        mov al, [perm+bx]
        mov [grid+di], al
        mov [given+di], al          ; non-zero = given (cannot be changed)
        mov bl, dl
        mov al, [perm+bx]
        mov [solution+di], al
        inc di
        cmp di, 81
        jb .copy

        mov byte [cur_row], 4
        mov byte [cur_col], 4
        mov word [mistakes], 0
        mov word [hints], 0
        mov word [secs], 0
        mov byte [solved], 0
        mov ah, 0
        int 1Ah
        mov [start_lo], dx
        mov [start_hi], cx
        mov byte [dirty], 1
        popa
        ret

; handle_key: AL = ASCII code, AH = scan code
handle_key:
        pusha
        mov byte [dirty], 1
        cmp al, KEY_ESC
        jne .not_esc
        mov byte [to_menu], 1
        jmp .done
.not_esc:
        mov bl, al
        or bl, 20h                  ; letters -> lower case
        cmp bl, 'n'
        jne .not_new
        call new_game
        jmp .done
.not_new:
        cmp byte [solved], 0        ; board is locked once solved
        jne .done
        cmp al, 0                   ; extended key (arrows, Del)?
        je .extended
        cmp al, 0E0h
        je .extended
        cmp bl, 'w'
        je .up
        cmp bl, 's'
        je .down
        cmp bl, 'a'
        je .left
        cmp bl, 'd'
        je .right
        cmp bl, 'h'
        je .hint
        cmp al, '1'
        jb .erase_keys
        cmp al, '9'
        ja .erase_keys
        sub al, '0'
        call place_digit
        jmp .done
.erase_keys:
        cmp al, '0'
        je .erase
        cmp al, ' '
        je .erase
        cmp al, KEY_BACK
        je .erase
        jmp .done
.extended:
        cmp ah, SCAN_UP
        je .up
        cmp ah, SCAN_DOWN
        je .down
        cmp ah, SCAN_LEFT
        je .left
        cmp ah, SCAN_RIGHT
        je .right
        cmp ah, SCAN_DEL
        je .erase
        jmp .done
.up:    mov al, [cur_row]           ; moving wraps around the edges
        add al, 8
        call mod9
        mov [cur_row], al
        jmp .done
.down:  mov al, [cur_row]
        inc al
        call mod9
        mov [cur_row], al
        jmp .done
.left:  mov al, [cur_col]
        add al, 8
        call mod9
        mov [cur_col], al
        jmp .done
.right: mov al, [cur_col]
        inc al
        call mod9
        mov [cur_col], al
        jmp .done
.hint:  call give_hint
        jmp .done
.erase: call erase_cell
.done:  popa
        ret

; mod9: AL (0..17) -> AL mod 9
mod9:
        cmp al, 9
        jb .ok
        sub al, 9
.ok:    ret

; cursor_index: BX = cur_row*9 + cur_col
cursor_index:
        push ax
        mov al, [cur_row]
        mov bl, 9
        mul bl
        add al, [cur_col]
        xor ah, ah
        mov bx, ax
        pop ax
        ret

; place_digit: AL = 1..9 into the selected cell. Wrong digits count as mistakes.
place_digit:
        pusha
        call cursor_index
        cmp byte [given+bx], 0
        jne .done
        cmp [grid+bx], al
        je .done
        mov [grid+bx], al
        cmp al, [solution+bx]
        je .correct
        inc word [mistakes]
        jmp .done
.correct:
        call check_solved
.done:  popa
        ret

erase_cell:
        pusha
        call cursor_index
        cmp byte [given+bx], 0
        jne .done
        mov byte [grid+bx], 0
.done:  popa
        ret

; give_hint: fill the selected cell with the correct digit
give_hint:
        pusha
        call cursor_index
        cmp byte [given+bx], 0
        jne .done
        mov al, [solution+bx]
        cmp [grid+bx], al
        je .done
        mov [grid+bx], al
        inc word [hints]
        call check_solved
.done:  popa
        ret

; check_solved: sets [solved] = 1 when every cell matches the solution
check_solved:
        pusha
        xor bx, bx
.loop:  mov al, [grid+bx]
        cmp al, [solution+bx]
        jne .done
        inc bx
        cmp bx, 81
        jb .loop
        call update_time            ; freeze the clock at the final time
        mov byte [solved], 1
.done:  popa
        ret

; update_time: seconds = (ticks now - ticks at start) * 10 / 182
update_time:
        pusha
        cmp byte [solved], 0
        jne .done
        mov ah, 0
        int 1Ah                     ; CX:DX = ticks since midnight
        sub dx, [start_lo]
        sbb cx, [start_hi]
        jnz .done                   ; > 1 hour or past midnight: keep last value
        mov ax, dx
        mov bx, 10
        mul bx
        mov bx, 182
        div bx
        cmp ax, 5999                ; show at most 99:59
        jbe .store
        mov ax, 5999
.store: cmp ax, [secs]
        je .done
        mov [secs], ax
        mov byte [dirty], 1
.done:  popa
        ret

; rand: AX = n  ->  AX = pseudo-random number 0 .. n-1 (16-bit LCG)
rand:
        push bx
        push dx
        mov bx, ax
        mov ax, [seed]
        mov dx, 25173
        mul dx
        add ax, 13849
        mov [seed], ax
        mov al, ah                  ; the high byte is more random
        xor ah, ah
        xor dx, dx
        div bx
        mov ax, dx
        pop dx
        pop bx
        ret

; =============================================================================
;   SCREENS
; =============================================================================

render_menu:
        pusha
        RECT 0, 0, 320, 200, C_BG
        RECT 0, 0, 320, 16, C_HEADER
        CTEXT 5, 1, C_ACCENT, s_univ
        CTEXT 26, 5, C_TEXT, s_sudoku
        CTEXT 68, 2, C_ACCENT, s_in_asm

        xor si, si                  ; decoration: tiles with the digits 1-9
.strip: mov ax, si
        imul ax, ax, 18
        add ax, STRIP_X
        push ax
        mov bx, 90
        mov cx, 16
        mov dx, 16
        mov byte [color], C_CELL
        call fill_rect
        pop ax
        add ax, 6
        mov [tx], ax
        mov word [ty], 95
        mov word [tscale], 1
        mov byte [color], C_USER
        test si, 1
        jz .even
        mov byte [color], C_GIVEN
.even:  mov ax, si
        add al, '1'
        call draw_char
        inc si
        cmp si, 9
        jb .strip

        CTEXT 116, 1, C_MUTED, s_select
        TEXT 124, 130, 1, C_TEXT, s_easy_opt
        TEXT 124, 142, 1, C_TEXT, s_medium_opt
        TEXT 124, 154, 1, C_TEXT, s_hard_opt
        TEXT 124, 168, 1, C_MUTED, s_quit_opt
        CTEXT 181, 1, C_ACCENT, s_author
        CTEXT 191, 1, C_MUTED, s_footer
        popa
        ret

render_game:
        pusha
        RECT 0, 0, 320, 200, C_BG
        RECT 0, 0, 320, 16, C_HEADER
        CTEXT 5, 1, C_TEXT, s_title
        call draw_board
        call draw_panel
        popa
        ret

; draw_board: 81 cells with highlight colours, digits, then the grid lines
draw_board:
        pusha
        RECT BOARD_X, BOARD_Y, BOARD_SIZE, BOARD_SIZE, C_THIN

        call cursor_index
        mov al, [grid+bx]
        mov [sel_digit], al

        xor di, di
.cell:  mov ax, di
        mov bl, 9
        div bl
        mov [cell_r], al
        mov [cell_c], ah

        ; --- background colour (later rules win)
        mov byte [color], C_CELL
        mov al, [cell_r]
        cmp al, [cur_row]
        je .peer
        mov al, [cell_c]
        cmp al, [cur_col]
        je .peer
        xor bh, bh                  ; same 3x3 box?
        mov bl, [cell_r]
        mov al, [div3+bx]
        mov bl, [cur_row]
        cmp al, [div3+bx]
        jne .not_peer
        mov bl, [cell_c]
        mov al, [div3+bx]
        mov bl, [cur_col]
        cmp al, [div3+bx]
        jne .not_peer
.peer:  mov byte [color], C_PEER
.not_peer:
        mov al, [grid+di]
        test al, al
        jz .not_same
        cmp al, [sel_digit]
        jne .not_same
        mov byte [color], C_SAME
.not_same:
        test al, al
        jz .not_wrong
        cmp byte [given+di], 0
        jne .not_wrong
        cmp al, [solution+di]
        je .not_wrong
        mov byte [color], C_WRONG_BG
.not_wrong:
        mov al, [cell_r]
        cmp al, [cur_row]
        jne .not_cursor
        mov al, [cell_c]
        cmp al, [cur_col]
        jne .not_cursor
        mov byte [color], C_CURSOR
.not_cursor:
        ; --- cell rectangle
        mov al, [cell_c]
        xor ah, ah
        imul ax, ax, CELL
        add ax, BOARD_X+1
        mov [cell_x], ax
        mov al, [cell_r]
        xor ah, ah
        imul ax, ax, CELL
        add ax, BOARD_Y+1
        mov [cell_y], ax
        mov ax, [cell_x]
        mov bx, [cell_y]
        mov cx, CELL-1
        mov dx, CELL-1
        call fill_rect

        ; --- digit (double-size font, 10x14 px)
        mov al, [grid+di]
        test al, al
        jz .next
        mov byte [color], C_GIVEN
        cmp byte [given+di], 0
        jne .draw_digit
        mov byte [color], C_USER
        cmp al, [solution+di]
        je .draw_digit
        mov byte [color], C_WRONG
.draw_digit:
        add al, '0'
        mov bx, [cell_x]
        add bx, 4
        mov [tx], bx
        mov bx, [cell_y]
        add bx, 2
        mov [ty], bx
        mov word [tscale], 2
        call draw_char
.next:  inc di
        cmp di, 81
        jb .cell

        ; --- thick lines around the 3x3 boxes
        xor si, si
.thick: mov ax, si
        imul ax, ax, CELL
        push ax
        add ax, BOARD_X
        mov bx, BOARD_Y
        mov cx, 2
        mov dx, BOARD_SIZE
        mov byte [color], C_THICK
        call fill_rect              ; vertical
        pop bx
        add bx, BOARD_Y
        mov ax, BOARD_X
        mov cx, BOARD_SIZE
        mov dx, 2
        call fill_rect              ; horizontal
        add si, 3
        cmp si, 9
        jbe .thick
        popa
        ret

; draw_panel: level, timer, mistakes, hints, controls and progress / win box
draw_panel:
        pusha
        RECT PANEL_X, PANEL_Y, PANEL_W, PANEL_H, C_PANEL

        TEXT LABEL_X, 30, 1, C_MUTED, s_level
        mov bx, [level]
        shl bx, 1
        TEXT VALUE_X, 30, 1, C_ACCENT, [level_names+bx]

        TEXT LABEL_X, 42, 1, C_MUTED, s_time
        mov word [tx], VALUE_X
        mov byte [color], C_TEXT
        mov ax, [secs]
        xor dx, dx
        mov bx, 60
        div bx                      ; AX = minutes, DX = seconds
        push dx
        mov cx, 2
        call fmt_num
        call draw_string
        mov si, s_colon
        call draw_string
        pop ax
        mov cx, 2
        call fmt_num
        call draw_string

        TEXT LABEL_X, 54, 1, C_MUTED, s_mistakes
        mov word [tx], VALUE_X
        mov byte [color], C_TEXT
        cmp word [mistakes], 0
        je .mistakes_ok
        mov byte [color], C_WRONG_BG
.mistakes_ok:
        mov ax, [mistakes]
        mov cx, 1
        call fmt_num
        call draw_string

        TEXT LABEL_X, 66, 1, C_MUTED, s_hints
        mov word [tx], VALUE_X
        mov byte [color], C_TEXT
        mov ax, [hints]
        mov cx, 1
        call fmt_num
        call draw_string

        RECT LABEL_X, 79, PANEL_W-14, 1, C_BAR
        TEXT LABEL_X, 86, 1, C_ACCENT, s_controls
        TEXT LABEL_X, 98, 1, C_TEXT, s_help1
        TEXT LABEL_X, 108, 1, C_TEXT, s_help2
        TEXT LABEL_X, 118, 1, C_TEXT, s_help3
        TEXT LABEL_X, 128, 1, C_TEXT, s_help4
        TEXT LABEL_X, 138, 1, C_TEXT, s_help5
        TEXT LABEL_X, 148, 1, C_TEXT, s_help6
        TEXT LABEL_X, 158, 1, C_TEXT, s_help7

        cmp byte [solved], 0
        jne .won

        ; --- progress: filled cells / 81 and a bar
        xor bx, bx
        xor cx, cx
.count: cmp byte [grid+bx], 0
        je .empty
        inc cx
.empty: inc bx
        cmp bx, 81
        jb .count
        mov [filled], cx
        TEXT LABEL_X, 173, 1, C_MUTED, s_filled
        mov word [tx], VALUE_X
        mov byte [color], C_TEXT
        mov ax, [filled]
        mov cx, 1
        call fmt_num
        call draw_string
        mov si, s_of81
        call draw_string
        RECT LABEL_X, 184, PANEL_W-14, 5, C_BAR
        mov ax, [filled]            ; bar width = filled * 116 / 81
        mov bx, PANEL_W-14
        mul bx
        mov bx, 81
        div bx
        test ax, ax
        jz .panel_done
        mov cx, ax
        mov ax, LABEL_X
        mov bx, 184
        mov dx, 5
        mov byte [color], C_ACCENT
        call fill_rect
        jmp .panel_done

.won:   RECT PANEL_X+4, 169, PANEL_W-8, 22, C_SUCCESS
        TEXT LABEL_X, 172, 1, C_TEXT, s_solved
        TEXT LABEL_X, 182, 1, C_TEXT, s_again
.panel_done:
        popa
        ret

; =============================================================================
;   GRAPHICS PRIMITIVES
; =============================================================================

; set_palette: load PAL_COLORS RGB entries (6 bits each) into the VGA DAC
set_palette:
        pusha
        mov dx, 3C8h
        xor al, al
        out dx, al                  ; start at colour 0
        inc dx                      ; 3C9h = data port
        mov si, palette
        mov cx, PAL_COLORS*3
.next:  lodsb
        out dx, al
        loop .next
        popa
        ret

; flip: wait for vertical retrace, then copy the back buffer to video memory
flip:
        pusha
        push ds
        push es
        mov dx, 3DAh
.in_retrace:
        in al, dx
        test al, 8
        jnz .in_retrace
.wait_retrace:
        in al, dx
        test al, 8
        jz .wait_retrace
        mov ax, [bufseg]
        mov ds, ax
        mov ax, 0A000h
        mov es, ax
        xor si, si
        xor di, di
        mov cx, 32000
        rep movsw
        pop es
        pop ds
        popa
        ret

; fill_rect: AX = x, BX = y, CX = width, DX = height, [color] = colour
fill_rect:
        pusha
        push es
        mov es, [bufseg]
        mov di, ax
        imul bx, bx, SCREEN_W
        add di, bx
        mov al, [color]
        mov bx, SCREEN_W
        sub bx, cx
.row:   push cx
        rep stosb
        pop cx
        add di, bx
        dec dx
        jnz .row
        pop es
        popa
        ret

; plot_block: AX = x, DX = y, draws a [tscale] x [tscale] square
plot_block:
        pusha
        mov bx, dx
        mov cx, [tscale]
        mov dx, cx
        call fill_rect
        popa
        ret

; draw_char: AL = character at [tx],[ty], size [tscale], colour [color]
draw_char:
        pusha
        cmp al, 'a'
        jb .upper
        cmp al, 'z'
        ja .upper
        sub al, 32                  ; lower case -> upper case
.upper: cmp al, FONT_FIRST
        jb .done
        cmp al, FONT_LAST
        ja .done
        sub al, FONT_FIRST
        xor ah, ah
        imul si, ax, 7
        add si, font
        mov dx, [ty]
        mov bp, 7                   ; 7 rows
.row:   mov bl, [si]
        mov ax, [tx]
        mov cx, 5                   ; 5 columns, bit 4 first
.col:   test bl, 10h
        jz .skip
        call plot_block
.skip:  shl bl, 1
        add ax, [tscale]
        loop .col
        inc si
        add dx, [tscale]
        dec bp
        jnz .row
.done:  popa
        ret

; draw_string: SI = zero-terminated string; advances [tx]
draw_string:
        pusha
.next:  lodsb
        test al, al
        jz .done
        call draw_char
        mov ax, [tscale]
        imul ax, ax, 6              ; 5 px glyph + 1 px gap
        add [tx], ax
        jmp .next
.done:  popa
        ret

; draw_centered: like draw_string, but centres the text on the screen
draw_centered:
        pusha
        mov di, si
        xor cx, cx
.len:   cmp byte [di], 0
        je .measured
        inc di
        inc cx
        jmp .len
.measured:
        mov ax, cx
        imul ax, ax, 6
        mov bx, [tscale]
        mul bx
        sub ax, [tscale]            ; no gap after the last character
        mov bx, SCREEN_W
        sub bx, ax
        shr bx, 1
        mov [tx], bx
        call draw_string
        popa
        ret

; fmt_num: AX = number, CX = minimum digits -> SI = zero-terminated string
fmt_num:
        push ax
        push bx
        push cx
        push dx
        mov si, numbuf_end
        mov byte [si], 0
        mov bx, 10
.digit: xor dx, dx
        div bx
        add dl, '0'
        dec si
        mov [si], dl
        dec cx
        test ax, ax
        jnz .digit
.pad:   cmp cx, 0
        jle .done
        dec si
        mov byte [si], '0'
        dec cx
        jmp .pad
.done:  pop dx
        pop cx
        pop bx
        pop ax
        ret

; =============================================================================
;   DATA
; =============================================================================

; ---- edit these two lines for your submission
s_author     db 'STUDENT: YOUR NAME', 0
s_footer     db 'X86 ASSEMBLY (NASM) - VGA MODE 13H', 0

s_title      db 'UNIVERSITY PROJECT: SUDOKU IN ASSEMBLY LANGUAGE', 0
s_univ       db 'UNIVERSITY PROJECT', 0
s_sudoku     db 'SUDOKU', 0
s_in_asm     db 'IN ASSEMBLY LANGUAGE', 0
s_select     db 'SELECT DIFFICULTY', 0
s_easy_opt   db '1  -  EASY', 0
s_medium_opt db '2  -  MEDIUM', 0
s_hard_opt   db '3  -  HARD', 0
s_quit_opt   db 'ESC - QUIT', 0

s_level      db 'LEVEL', 0
s_time       db 'TIME', 0
s_mistakes   db 'MISTAKES', 0
s_hints      db 'HINTS', 0
s_colon      db ':', 0
s_controls   db 'CONTROLS', 0
s_help1      db 'ARROWS/WASD  MOVE', 0
s_help2      db '1-9          PLACE', 0
s_help3      db '0/DEL        ERASE', 0
s_help4      db 'H            HINT', 0
s_help5      db 'N            NEW', 0
s_help6      db 'ESC          MENU', 0
s_help7      db 'RED = WRONG DIGIT', 0
s_filled     db 'FILLED', 0
s_of81       db '/81', 0
s_solved     db 'SOLVED! WELL DONE', 0
s_again      db 'N = NEW PUZZLE', 0

s_easy       db 'EASY', 0
s_medium     db 'MEDIUM', 0
s_hard       db 'HARD', 0
level_names  dw s_easy, s_medium, s_hard

msg_bye      db 'Thanks for playing!', 13, 10
             db 'University Project: Sudoku in Assembly Language', 13, 10, '$'

div3         db 0, 0, 0, 1, 1, 1, 2, 2, 2

; 18 colours, R G B, 0..63 each
palette      db  6,  8, 16              ; 0  background
             db 12, 18, 36              ; 1  header bar
             db 61, 61, 59              ; 2  cell
             db 52, 56, 62              ; 3  peer highlight
             db 38, 50, 63              ; 4  cursor
             db 60, 56, 36              ; 5  same digit
             db  4,  6, 12              ; 6  given digit
             db  8, 24, 52              ; 7  player digit
             db 52,  6,  6              ; 8  wrong digit
             db 34, 36, 42              ; 9  thin line
             db  6,  8, 16              ; 10 thick line
             db 58, 60, 63              ; 11 text
             db 63, 48, 12              ; 12 accent
             db 34, 38, 46              ; 13 muted text
             db 12, 16, 28              ; 14 panel
             db 14, 44, 22              ; 15 success
             db 62, 48, 48              ; 16 wrong-cell background
             db 22, 26, 38              ; 17 bar / divider

%include "font.inc"
%include "puzzles.inc"

; ---- variables
bufseg       dw 0
seed         dw 0
level        dw 0
src_ptr      dw 0
transpose    db 0
perm         times 10 db 0
grid         times 81 db 0
given        times 81 db 0
solution     times 81 db 0
cur_row      db 0
cur_col      db 0
mistakes     dw 0
hints        dw 0
secs         dw 0
start_lo     dw 0
start_hi     dw 0
solved       db 0
dirty        db 0
to_menu      db 0
filled       dw 0
tx           dw 0
ty           dw 0
tscale       dw 1
color        db 0
sel_digit    db 0
cell_r       db 0
cell_c       db 0
cell_x       dw 0
cell_y       dw 0
numbuf       times 7 db 0
numbuf_end   db 0
