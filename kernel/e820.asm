; kernel/e820.asm - Normalizador estricto de tabla E820
; Separa Usables (Type 1) y Reservadas (Type != 1), recorta solapes, ordena y fusiona.
[BITS 64]

; v5.1: tablas en RAM baja libre 0x18000..0x1A800 (tras las
; paginas extra 0x12000..0x17FFF, antes de los PD 0x20000):
; cruda 0x18000 (256x24), norm 0x19800 (128x16), resv 0x1A000
; (128x16). Antes norm/resv ocupaban 1664 B del kernel de 32 KiB
; y la cruda cabia solo 40 entradas en 0x0520 (pegada a 0x0900).
e820_raw        equ 0x18000
e820_norm       equ 0x19800         ; [base: dq, end: dq]
e820_resv       equ 0x1A000
e820_norm_cnt:  dq 0
e820_resv_cnt:  dq 0

e820_normalize:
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

    mov qword [e820_norm_cnt], 0
    mov qword [e820_resv_cnt], 0

    mov rcx, [0x0500]
    mov rsi, e820_raw
    test rcx, rcx
    jz .done_norm
    cmp rcx, 256                ; cota: el bootloader no manda
    jbe .cnt_ok
    mov rcx, 256
.cnt_ok:

    ; 1. Clasificar en e820_norm (Type 1) y e820_resv (Type != 1)
.split_loop:
    mov rax, [rsi + 0]          ; base
    mov rbx, [rsi + 8]          ; length
    test rbx, rbx
    jz .split_next
    add rbx, rax                ; end = base + length
    jc .split_next

    cmp dword [rsi + 16], 1
    jne .add_resv
    mov r8, [e820_norm_cnt]
    cmp r8, 128
    jae .split_next
    shl r8, 4
    mov [e820_norm + r8 + 0], rax
    mov [e820_norm + r8 + 8], rbx
    inc qword [e820_norm_cnt]
    jmp .split_next
.add_resv:
    mov r8, [e820_resv_cnt]
    cmp r8, 128
    jae .split_next
    shl r8, 4
    mov [e820_resv + r8 + 0], rax
    mov [e820_resv + r8 + 8], rbx
    inc qword [e820_resv_cnt]
.split_next:
    add rsi, 24
    dec rcx
    jnz .split_loop

    ; 2. Recortar cada región reservada de todas las regiones usables
    xor r8, r8                  ; j = índice reservado
.carve_resv:
    cmp r8, [e820_resv_cnt]
    jae .carve_done
    mov rax, r8
    shl rax, 4
    mov r10, [e820_resv + rax + 0] ; r0
    mov r11, [e820_resv + rax + 8] ; r1

    xor r9, r9                  ; i = índice usable
.carve_norm:
    cmp r9, [e820_norm_cnt]
    jae .next_resv
    mov rbx, r9
    shl rbx, 4
    mov rcx, [e820_norm + rbx + 0] ; u0
    mov rdx, [e820_norm + rbx + 8] ; u1
    cmp rcx, rdx
    jae .next_norm
    cmp r11, rcx                ; r1 <= u0 -> sin solape
    jbe .next_norm
    cmp r10, rdx                ; r0 >= u1 -> sin solape
    jae .next_norm

    cmp r10, rcx
    ja .left_survives
    ; r0 <= u0
    cmp r11, rdx
    jae .kill_usable            ; Cubierta entera
    mov [e820_norm + rbx + 0], r11 ; Recortar izquierda: u0 = r1
    jmp .next_norm
.kill_usable:
    mov [e820_norm + rbx + 8], rcx ; u1 = u0 (vacía)
    jmp .next_norm

.left_survives:
    ; u0 < r0
    cmp r11, rdx
    jae .trim_right
    ; Hueco en medio: [u0, r0) y nuevo [r1, u1)
    mov [e820_norm + rbx + 8], r10
    mov rsi, [e820_norm_cnt]
    cmp rsi, 128
    jae .next_norm
    shl rsi, 4
    mov [e820_norm + rsi + 0], r11
    mov [e820_norm + rsi + 8], rdx
    inc qword [e820_norm_cnt]
    jmp .next_norm
.trim_right:
    mov [e820_norm + rbx + 8], r10
.next_norm:
    inc r9
    jmp .carve_norm
.next_resv:
    inc r8
    jmp .carve_resv
.carve_done:

    ; 3. Compactar entradas vacías (u0 >= u1)
    xor r8, r8                  ; lectura
    xor r9, r9                  ; escritura
.compact:
    cmp r8, [e820_norm_cnt]
    jae .compact_done
    mov rax, r8
    shl rax, 4
    mov rcx, [e820_norm + rax + 0]
    mov rdx, [e820_norm + rax + 8]
    cmp rcx, rdx
    jae .compact_skip
    mov rbx, r9
    shl rbx, 4
    mov [e820_norm + rbx + 0], rcx
    mov [e820_norm + rbx + 8], rdx
    inc r9
.compact_skip:
    inc r8
    jmp .compact
.compact_done:
    mov [e820_norm_cnt], r9
    cmp r9, 2
    jb .done_norm

    ; 4. Ordenar por base ascendente
    xor r8, r8
.sort_i:
    mov r9, r8
    inc r9
.sort_j:
    cmp r9, [e820_norm_cnt]
    jae .sort_next_i
    mov rax, r8
    shl rax, 4
    mov rbx, r9
    shl rbx, 4
    mov rcx, [e820_norm + rax + 0]
    mov rdx, [e820_norm + rbx + 0]
    cmp rcx, rdx
    jbe .sort_next_j
    mov [e820_norm + rax + 0], rdx
    mov [e820_norm + rbx + 0], rcx
    mov rcx, [e820_norm + rax + 8]
    mov rdx, [e820_norm + rbx + 8]
    mov [e820_norm + rax + 8], rdx
    mov [e820_norm + rbx + 8], rcx
.sort_next_j:
    inc r9
    jmp .sort_j
.sort_next_i:
    inc r8
    mov rax, [e820_norm_cnt]
    dec rax
    cmp r8, rax
    jb .sort_i

    ; 5. Fusionar intervalos contiguos o solapados
    xor r8, r8                  ; índice destino
    mov r9, 1                   ; índice lectura
.merge_loop:
    cmp r9, [e820_norm_cnt]
    jae .merge_done
    mov rax, r8
    shl rax, 4
    mov rbx, r9
    shl rbx, 4
    mov rcx, [e820_norm + rax + 8] ; prev.end
    mov rdx, [e820_norm + rbx + 0] ; curr.base
    cmp rcx, rdx
    jb .merge_advance
    mov rdx, [e820_norm + rbx + 8] ; curr.end
    cmp rdx, rcx
    jbe .merge_next
    mov [e820_norm + rax + 8], rdx
    jmp .merge_next
.merge_advance:
    inc r8
    mov rax, r8
    shl rax, 4
    mov rcx, [e820_norm + rbx + 0]
    mov rdx, [e820_norm + rbx + 8]
    mov [e820_norm + rax + 0], rcx
    mov [e820_norm + rax + 8], rdx
.merge_next:
    inc r9
    jmp .merge_loop
.merge_done:
    inc r8
    mov [e820_norm_cnt], r8

.done_norm:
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
