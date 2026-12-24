; drivers/vga_text.asm - Consola dual: VGA texto 0xB8000 (Legacy) + GOP Framebuffer (UEFI)
[BITS 64]
%include "drivers/font8x8.asm"

vga_row:   db 0
vga_col:   db 0
vga_attr:  db 0x07
hex_chars: db "0123456789ABCDEF"

accent_r0_tbl: db 0, 0x18, 0x24, 0x0C, 0x18, 0x3E, 0
accent_r1_tbl: db 0, 0x0C, 0x00, 0x18, 0x24, 0x63, 0x0C
vga_pal32:
    dd 0x000000, 0x0000AA, 0x00AA00, 0x00AAAA
    dd 0xAA0000, 0xAA00AA, 0xAA5500, 0xAAAAAA
    dd 0x555555, 0x5555FF, 0x55FF55, 0x55FFFF
    dd 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF

; Convierte atributo VGA (AL baja=fg, alta=bg) a colores 32-bit en R8D (fg), R9D (bg)
gop_colors:
    push rax
    movzx eax, ah
    mov r8d, eax
    and r8d, 0x0F
    mov r8d, [vga_pal32 + r8*4]
    mov r9d, eax
    shr r9d, 4
    and r9d, 0x0F
    mov r9d, [vga_pal32 + r9*4]
    cmp dword [0x0914], 0       ; PixelFormat 0=RGBX -> intercambiar R y B
    jne .ok
    bswap r8d
    shr r8d, 8
    bswap r9d
    shr r9d, 8
.ok:
    pop rax
    ret

; Dibuja carácter AL con atributo AH en celda (row=RBX, col=RCX) sobre GOP (8x16 px)
gop_draw_cell:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11

    call gop_colors
    movzx eax, al
    test al, al
    jz .glyph_ok                ; glifo custom: RSI ya viene del overlay
    cmp al, 32
    jb .sp
    cmp al, 126
    jbe .gl
.sp:
    mov al, ' '
.gl:
    sub al, 32
    lea rsi, [font8x8_tbl + rax*8]
.glyph_ok:
    mov r10d, [0x0908]          ; ppsl
    shl r10, 2                  ; pitch en bytes
    mov rax, rbx
    shl rax, 4                  ; y = row * 16
    mul r10
    mov rdx, rcx
    shl rdx, 5                  ; x * 4 bytes (col * 8 * 4)
    add rax, rdx
    add rax, [0x0900]           ; fb_base
    mov rdi, rax

    xor rcx, rcx                ; fila glifo 0..7 (doblada verticalmente -> 16 px)
.gy:
    movzx edx, byte [rsi + rcx]
    cmp rcx, 0
    jne .acc_r1
    movzx eax, byte [0x600F8]
    or dl, [accent_r0_tbl + rax]
    jmp .acc_done
.acc_r1:
    cmp rcx, 1
    je .acc_row1
    cmp rcx, 7
    jne .acc_done
    cmp byte [0x600F8], 6
    jne .acc_done
.acc_row1:
    movzx eax, byte [0x600F8]
    or dl, [accent_r1_tbl + rax]
.acc_done:
    push rdi
    xor r11, r11
.gx1:
    test dl, 1
    jz .bg1
    mov [rdi + r11*4], r8d
    jmp .nx1
.bg1:
    mov [rdi + r11*4], r9d
.nx1:
    shr dl, 1
    inc r11
    cmp r11, 8
    jb .gx1

    pop rdi
    add rdi, r10
    ; Duplicar línea verticalmente para aspecto 8x16 nítido
    push rsi
    push rcx
    mov rsi, rdi
    sub rsi, r10
    mov eax, [rsi + 0]
    mov [rdi + 0], eax
    mov eax, [rsi + 4]
    mov [rdi + 4], eax
    mov eax, [rsi + 8]
    mov [rdi + 8], eax
    mov eax, [rsi + 12]
    mov [rdi + 12], eax
    mov eax, [rsi + 16]
    mov [rdi + 16], eax
    mov eax, [rsi + 20]
    mov [rdi + 20], eax
    mov eax, [rsi + 24]
    mov [rdi + 24], eax
    mov eax, [rsi + 28]
    mov [rdi + 28], eax
    pop rcx
    pop rsi

    add rdi, r10
    inc rcx
    cmp rcx, 8
    jb .gy

    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

vga_clear:
    push rax
    push rcx
    push rdx
    push rdi
    cmp byte [0x0509], 1
    je .gop_clear

    mov dx, 0x3D4
    mov al, 0x0A
    out dx, al
    mov dx, 0x3D5
    mov al, 0x20
    out dx, al

    cld
    mov rdi, 0xB8000
    mov rax, 0x0720072007200720
    mov rcx, 500
    rep stosq
    jmp .done

.gop_clear:
    cld
    mov rdi, [0x0900]
    mov eax, [0x0908]
    mov ecx, [0x0910]
    mul ecx                     ; total píxeles
    shr rax, 1                  ; qwords
    mov rcx, rax
    xor rax, rax
    rep stosq
.done:
    mov byte [vga_row], 0
    mov byte [vga_col], 0
    pop rdi
    pop rdx
    pop rcx
    pop rax
    ret

vga_scroll:
    push rax
    push rcx
    push rsi
    push rdi
    cld
    cmp byte [0x0509], 1
    je .gop_scroll

    mov rsi, 0xB80A0
    mov rdi, 0xB8000
    mov rcx, 480
    rep movsq
    mov rdi, 0xB8F00
    mov rax, 0x0720072007200720
    mov rcx, 20
    rep stosq
    jmp .done

.gop_scroll:
    mov eax, [0x0908]           ; ppsl
    shl rax, 2                  ; pitch bytes
    mov rcx, rax
    shl rcx, 4                  ; 16 líneas (1 fila texto)
    mov rdi, [0x0900]
    lea rsi, [rdi + rcx]
    imul rax, 24 * 16           ; copiar 24 filas de texto
    mov rcx, rax
    shr rcx, 3
    rep movsq
    ; Limpiar última fila de texto (16 líneas)
    mov eax, [0x0908]
    shl rax, 4                  ; ppsl * 16 píxeles
    shr rax, 1                  ; qwords
    mov rcx, rax
    xor rax, rax
    rep stosq
.done:
    mov byte [vga_row], 24
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

; Escribe celda (AL=char, AH=attr) en (RBX=row, RCX=col) en cualquier modo
vga_write_cell:
    cmp al, 0xA1
    jb .no_ext
    call qword [0x600F0]        ; overlay vga_ext: CP437 o base+acento
    jmp .ext_done
.no_ext:
    cmp byte [0x0509], 1
    jne .ext_done
    mov byte [0x600F8], 0
.ext_done:
    cmp byte [0x0509], 1
    je gop_draw_cell
    push rbx
    push rdi
    imul rbx, 80
    add rbx, rcx
    shl rbx, 1
    lea rdi, [0xB8000 + rbx]
    mov [rdi], ax
    pop rdi
    pop rbx
    ret

vga_putchar:
    push rax
    push rbx
    push rcx
    push rsi        ; v6.1c: vga_ext pisa RSI en glifos custom (¡ ¿ ´ ¨)
    cmp al, 10
    je .newline
    movzx rbx, byte [vga_row]
    movzx rcx, byte [vga_col]
    mov ah, [vga_attr]
    call vga_write_cell
    inc byte [vga_col]
    cmp byte [vga_col], 80
    jb .done
.newline:
    mov byte [vga_col], 0
    inc byte [vga_row]
    cmp byte [vga_row], 25
    jb .done
    call vga_scroll
.done:
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

vga_print:
    push rax
    push rsi
.loop:
    lodsb
    test al, al
    jz .end
    call vga_putchar
    jmp .loop
.end:
    pop rsi
    pop rax
    ret

vga_print_dec:
    push rax
    push rbx
    push rcx
    push rdx
    xor rbx, rbx
    mov rcx, 10
.div_loop:
    xor rdx, rdx
    div rcx
    add dl, '0'
    push rdx
    inc rbx
    test rax, rax
    jnz .div_loop
.print_loop:
    pop rax
    call vga_putchar
    dec rbx
    jnz .print_loop
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

vga_print_i64:
    push rax
    test rax, rax
    jns .pos
    push rax
    mov al, '-'
    call vga_putchar
    pop rax
    neg rax
.pos:
    call vga_print_dec
    pop rax
    ret

vga_print_hex64:
    push rax
    push rbx
    push rcx
    push rax
    mov al, '0'
    call vga_putchar
    mov al, 'x'
    call vga_putchar
    pop rax
    mov rcx, 16
.hex_loop:
    rol rax, 4
    mov rbx, rax
    and rbx, 0x0F
    push rax
    mov al, [hex_chars + rbx]
    call vga_putchar
    pop rax
    dec rcx
    jnz .hex_loop
    pop rcx
    pop rbx
    pop rax
    ret
