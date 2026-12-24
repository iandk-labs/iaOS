; drivers/convert.asm - conversion cerebros viejos a IAOSV70 (v7.0b)
; Constantes espejo de kernel/chat_core.asm; si cambian alli,
; cambiar aqui. El cargador lee el cerebro viejo en r15+delta para
; que su parte dinamica quede ya en DYN_OFFSET (0x26800):
;   IAOSV40: delta 0x10000 (DYN 0x16800), replay 128 x 512
;   IAOSV39: delta 0x1F200 (DYN 0x7600), replay 32 x 512 en +0x3600
;   IAOSV31: delta 0x23400 (DYN 0x3400), replay 32 x 128 en +0x2400
; Destino V70: replay 128 x 1024 (prompt256 + respuesta768).
; V40: fuente slot i en +0x16800+i*512, destino en +0x6800+i*1024.
; Solo el slot 127 se solapa consigo mismo (fuente 0x26600..0x26800,
; destino 0x26400..0x26800): copiar los 512 B ANTES de rellenar el
; alto a cero, o el relleno borra su propia fuente (v7.0b). El
; relleno tampoco alcanza la fuente del slot i+1 en ningun i.
ARENA_MAGIC     equ 0x00303756534F4149 ; "IAOSV70"
ARENA_MAGIC_V40 equ 0x303456534F414900
ARENA_MAGIC_V39 equ 0x393356534F414900
DYN_OFFSET      equ 0x26800
DYN_OFFSET_V40  equ 0x16800
DYN_OFFSET_V39  equ 0x7600
DYN_OFFSET_OLD  equ 0x3400
REPLAY_OFF      equ 0x6800
REPLAY_MAX      equ 128
KNORM_OFF       equ 0x6600

arena_convert_old:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    cld
    mov r9, DYN_OFFSET - DYN_OFFSET_V40   ; delta V40 = 0x10000
    mov rax, ARENA_MAGIC_V40
    cmp [r15 + r9], rax
    je .src_v40
    mov r9, DYN_OFFSET - DYN_OFFSET_V39   ; delta V39 = 0x1F200
    mov rax, ARENA_MAGIC_V39
    cmp [r15 + r9], rax
    je .src_old
    mov r9, DYN_OFFSET - DYN_OFFSET_OLD   ; delta V31 = 0x23400
.src_old:
    lea rsi, [r15 + r9]
    mov rdi, r15
    mov rcx, 0x1AC0 / 8         ; cabecera + K_mem[0..31]
    rep movsq
    lea rdi, [r15 + 0x1AC0]     ; K_mem[32..127] + V + normas a cero
    xor eax, eax
    mov rcx, (REPLAY_OFF - 0x1AC0) / 8
    rep stosq
    lea rsi, [r15 + 0x08C0]     ; K_norms viejas (copiadas con cabecera)
    lea rdi, [r15 + KNORM_OFF]
    mov rcx, 16                 ; 32 dwords = 16 qwords
    rep movsq
    mov r8, [r15 + 0x70]        ; replay_cnt (tope defensivo 32)
    cmp r8, 32
    jbe .cnt_ok
    mov r8, 32
    mov [r15 + 0x70], r8
.cnt_ok:
    cmp qword [r15 + 0x78], 32
    jb .cur_ok
    mov qword [r15 + 0x78], 0
.cur_ok:
    xor rbx, rbx
.slot_loop:
    cmp rbx, r8
    jae .zero_tail
    mov rdi, rbx
    shl rdi, 10
    lea rdi, [r15 + rdi + REPLAY_OFF]
    push rdi
    xor eax, eax
    mov rcx, 128
    rep stosq
    pop rdi
    cmp r9, DYN_OFFSET - DYN_OFFSET_V39
    je .slot_v39
    mov rsi, rbx                ; V31: slot 128 B en src+0x2400
    shl rsi, 7
    lea rsi, [r15 + rsi + 0x23400 + 0x2400]
    call .copy_field
    mov rsi, rbx
    shl rsi, 7
    lea rsi, [r15 + rsi + 0x23400 + 0x2440]
    mov rdi, rbx
    shl rdi, 10
    lea rdi, [r15 + rdi + REPLAY_OFF + 256]
    call .copy_field
    jmp .slot_next
.slot_v39:                      ; V39: slot 512 B en src+0x3600
    mov rsi, rbx
    shl rsi, 9
    lea rsi, [r15 + rsi + 0x1F200 + 0x3600]
    mov rcx, 64
    rep movsq
.slot_next:
    inc rbx
    jmp .slot_loop
.zero_tail:
    mov rcx, r8
    shl rcx, 10
    lea rdi, [r15 + rcx + REPLAY_OFF]
    mov rcx, REPLAY_MAX
    sub rcx, r8
    shl rcx, 7                  ; qwords por slot (1024/8)
    xor eax, eax
    rep stosq
    lea rdi, [r15 + 0x08C0]     ; config /fuente: ninguna al convertir
    xor eax, eax
    mov rcx, 24
    rep stosq
    jmp .finish
.src_v40:
    lea rsi, [r15 + r9]
    mov rdi, r15
    mov rcx, REPLAY_OFF / 8     ; cabecera+K_mem+V+normas identicos
    rep movsq
    mov r8, [r15 + 0x70]
    cmp r8, REPLAY_MAX
    jbe .v40_cnt
    mov r8, REPLAY_MAX
    mov [r15 + 0x70], r8
.v40_cnt:
    cmp qword [r15 + 0x78], REPLAY_MAX
    jb .v40_cur
    mov qword [r15 + 0x78], 0
.v40_cur:
    xor rbx, rbx
.v40_loop:
    cmp rbx, REPLAY_MAX
    jae .finish
    mov rsi, rbx
    shl rsi, 9
    lea rsi, [r15 + rsi + 0x10000 + REPLAY_OFF]
    mov rdi, rbx
    shl rdi, 10
    lea rdi, [r15 + rdi + REPLAY_OFF]
    mov rcx, 64                 ; 512 B del slot V40 PRIMERO (slot 127
    rep movsq                   ; se solapa: rellenar antes lo borra)
    xor eax, eax                ; rdi ya apunta a destino+512
    mov rcx, 64
    rep stosq
    inc rbx
    jmp .v40_loop
.finish:
    mov rax, ARENA_MAGIC
    mov [r15 + 0x00], rax
    mov byte [r15 + 0xAB1], 1   ; convertido: no consolidar tras load
    call qword [rel imp_arena_recalc]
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
.copy_field:                    ; RSI=fuente vieja, RDI=campo destino
    mov rcx, 256
.cf_loop:
    lodsb
    stosb
    test al, al
    jz .cf_pad
    dec rcx
    jnz .cf_loop
    ret
.cf_pad:
    dec rcx
    xor eax, eax
    rep stosb
    ret
