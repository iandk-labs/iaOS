; kernel/mutacion.asm - iaOS v3.5: mutacion estructural con tribunal
; Bucle desecho<>incorporo: snapshot -> mutar copia viva -> tribunal -> keep/restore.
; Estado persistido en arena +0x0980 (hueco libre entre V_norms +0x0940 y K_mem +0x0AC0):
;   +0x00 magic, +0x08 intentos, +0x10 incorporadas, +0x18 desechadas,
;   +0x20 rng, +0x28 neg_count, +0x30 memoria negativa 32 x {hash u32, packed u32}
[BITS 64]

MUT_OFF       equ 0x0980
MUT_NEG_MAX   equ 32
MUT_MAGIC     equ 0x4F4149353354554D ; "MUT35IAO" LE

mut_buf:        times 64 db 0
mut_probe:      times 64 db 0
mut_tmp_row:    times 192 db 0
mut_slot:       dq 0
mut_exact:      dq 0
mut_fit:        dq 0
mut_base_exact: dq 0
mut_base_fit:   dq 0
mut_tool:       dq 0
mut_a:          dq 0
mut_b:          dq 0
mut_val:        dq 0
mut_hash:       dq 0
mut_last_delta: dq 0
mut_last_fit:   dq 0
mut_stage:      dq 0
mut_dyn_size:   dq 0
mut_fit_sum:    dq 0
mut_fit_idx:    dq 0
mut_fit_resp:   dq 0
mut_cooldown:   dq 300000
mut_skipped:    dq 0

mut_ensure:
    push rax
    push rcx
    push rdi
    mov rax, MUT_MAGIC
    cmp [r15 + MUT_OFF], rax
    je .ok
    lea rdi, [r15 + MUT_OFF]
    xor rax, rax
    mov rcx, 38                 ; 304 bytes / 8
    cld
    rep stosq
    mov rax, MUT_MAGIC
    mov [r15 + MUT_OFF], rax
    rdtsc
    shl rdx, 32
    or rax, rdx
    xor rax, [r15 + 0x08]       ; epocas
    or rax, 1
    mov [r15 + MUT_OFF + 0x20], rax
.ok:
    pop rdi
    pop rcx
    pop rax
    ret

; -> RAX aleatorio 64-bit (LCG persistido)
mut_rng_next:
    push rcx
    mov rax, [r15 + MUT_OFF + 0x20]
    mov rcx, 6364136223846793005
    imul rax, rcx
    mov rcx, 1442695040888963407
    add rax, rcx
    mov [r15 + MUT_OFF + 0x20], rax
    shr rax, 33
    pop rcx
    ret

; RCX = modulo -> RAX en [0,RCX)
mut_rand_mod:
    push rdx
    call mut_rng_next
    xor rdx, rdx
    div rcx
    mov rax, rdx
    pop rdx
    ret

mut_hash_candidate:
    push rbx
    push rcx
    mov rax, 1469598103934665603
    mov rbx, 1099511628211
    mov rcx, [mut_tool]
    xor rax, rcx
    imul rax, rbx
    mov rcx, [mut_a]
    xor rax, rcx
    imul rax, rbx
    mov rcx, [mut_b]
    xor rax, rcx
    imul rax, rbx
    mov rcx, [mut_val]
    xor rax, rcx
    imul rax, rbx
    mov rcx, [r15 + 0x20]       ; H contexto
    xor rax, rcx
    imul rax, rbx
    mov rcx, [r15 + 0x70]       ; replay contexto
    xor rax, rcx
    imul rax, rbx
    pop rcx
    pop rbx
    ret

; RAX=hash -> AL=1 si esta en memoria negativa
mut_neg_contains:
    push rcx
    push rdx
    xor rcx, rcx
.loop:
    cmp rcx, MUT_NEG_MAX
    jae .no
    mov rdx, rcx
    shl rdx, 3
    cmp eax, [r15 + rdx + MUT_OFF + 0x30]
    je .yes
    inc rcx
    jmp .loop
.no:
    xor al, al
    jmp .out
.yes:
    mov al, 1
.out:
    pop rdx
    pop rcx
    ret

; RAX=hash, RDX=packed(tool|causa<<8|delta<<16)
mut_neg_add:
    push rcx
    mov rcx, [r15 + MUT_OFF + 0x28]
    push rcx
    and rcx, MUT_NEG_MAX - 1
    shl rcx, 3
    mov [r15 + rcx + MUT_OFF + 0x30], eax
    mov [r15 + rcx + MUT_OFF + 0x34], edx
    pop rcx
    inc rcx
    mov [r15 + MUT_OFF + 0x28], rcx
    pop rcx
    ret

; Snapshot dinamico+B2 a staging tras arena usada. AL=1 ok.
mut_snapshot:
    push rbx
    push rcx
    push rsi
    push rdi
    mov rax, [r15 + 0x30]
    sub rax, DYN_OFFSET
    mov [mut_dyn_size], rax
    mov rdi, r15
    add rdi, [r15 + 0x30]
    add rdi, 64
    and rdi, ~63
    mov [mut_stage], rdi
    mov rax, rdi
    add rax, [mut_dyn_size]
    add rax, 256
    mov rbx, r15
    add rbx, [r15 + 0x28]
    sub rbx, 0x420000           ; reserva xHCI+red DMA en cola arena
    cmp rax, rbx
    ja .fail
    lea rsi, [r15 + DYN_OFFSET]
    mov rcx, [mut_dyn_size]
    shr rcx, 3
    cld
    rep movsq
    lea rsi, [r15 + 0x07C0]     ; B2
    mov rcx, 32
    rep movsq
    mov al, 1
    jmp .out
.fail:
    xor al, al
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; Respawn: restaurar snapshot exacto
mut_restore:
    push rcx
    push rsi
    push rdi
    mov rsi, [mut_stage]
    lea rdi, [r15 + DYN_OFFSET]
    mov rcx, [mut_dyn_size]
    shr rcx, 3
    cld
    rep movsq
    lea rdi, [r15 + 0x07C0]
    mov rcx, 32
    rep movsq
    call arena_recalc_ptrs
    pop rdi
    pop rsi
    pop rcx
    ret

; RSI,RDI -> AL=1 si iguales
mut_streq:
    push rax
    push rsi
    push rdi
.loop:
    mov al, [rsi]
    cmp al, [rdi]
    jne .no
    test al, al
    jz .yes
    inc rsi
    inc rdi
    jmp .loop
.yes:
    pop rdi
    pop rsi
    pop rax
    mov al, 1
    ret
.no:
    pop rdi
    pop rsi
    pop rax
    xor al, al
    ret

; RSI=prompt, RDI=respuesta -> RAX fitness (margen teacher-forcing, clamp +-128/token)
mut_fitness:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    mov [mut_fit_resp], rdi
    mov qword [mut_fit_sum], 0
    mov qword [mut_fit_idx], 0
    call chat_encode_prompt
.tok_loop:
    mov rax, [mut_fit_idx]
    mov rsi, [mut_fit_resp]
    movzx rax, byte [rsi + rax]
    test al, al
    jz .eos_tok
    call ascii_to_tok
    jmp .have_tok
.eos_tok:
    mov rax, TOK_EOS
.have_tok:
    mov r8, rax                 ; target
    call chat_load_state
    call chat_forward_step
    ; margen Y[target] - max_{k!=target} Y[k]
    mov eax, [r15 + 0x02C0 + r8*4]
    mov r9d, -1000000
    xor rcx, rcx
.max_loop:
    cmp rcx, r8
    je .max_next
    mov edx, [r15 + 0x02C0 + rcx*4]
    cmp edx, r9d
    jle .max_next
    mov r9d, edx
.max_next:
    inc rcx
    cmp rcx, 64
    jb .max_loop
    sub eax, r9d
    cmp eax, 128
    jle .cl_lo
    mov eax, 128
.cl_lo:
    cmp eax, -128
    jge .cl_ok
    mov eax, -128
.cl_ok:
    movsxd rax, eax
    add [mut_fit_sum], rax
    cmp r8, TOK_EOS
    je .done
    mov rax, r8
    call chat_push_tok
    inc qword [mut_fit_idx]
    cmp qword [mut_fit_idx], 48
    jb .tok_loop
.done:
    mov rax, [mut_fit_sum]
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Evalua replay: mut_exact (generacion exacta), mut_fit (replay + sondeo "+ kike")
mut_eval:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov qword [mut_exact], 0
    mov qword [mut_fit], 0
    mov qword [mut_slot], 0
.slot_loop:
    mov rax, [mut_slot]
    cmp rax, [r15 + 0x70]
    jae .done
    shl rax, 7
    lea rsi, [r15 + rax + 0x2400]
    mov rdi, mut_buf
    call chat_reply
    mov rax, [mut_slot]
    shl rax, 7
    lea rsi, [mut_buf]
    lea rdi, [r15 + rax + 0x2440]
    call mut_streq
    test al, al
    jz .no_exact
    inc qword [mut_exact]
.no_exact:
    mov rax, [mut_slot]
    shl rax, 7
    lea rsi, [r15 + rax + 0x2400]
    lea rdi, [r15 + rax + 0x2440]
    call mut_fitness
    add [mut_fit], rax
    ; sondeo: prompt + " kike", misma respuesta esperada
    mov rax, [mut_slot]
    shl rax, 7
    lea rsi, [r15 + rax + 0x2400]
    mov rdi, mut_probe
    xor rcx, rcx
.cp:
    mov al, [rsi + rcx]
    test al, al
    jz .cp_done
    mov [rdi + rcx], al
    inc rcx
    cmp rcx, 40
    jb .cp
.cp_done:
    mov dword [rdi + rcx], 0x6B696B20     ; " kik"
    mov word [rdi + rcx + 4], 0x0065      ; "e",0
    mov rax, [mut_slot]
    shl rax, 7
    mov rsi, mut_probe
    lea rdi, [r15 + rax + 0x2440]
    call mut_fitness
    add [mut_fit], rax
    inc qword [mut_slot]
    jmp .slot_loop
.done:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Genera candidato no-tabu. AL=1 si hay candidato.
mut_gen_candidate:
    push rbx
    push rcx
    push rdx
    mov qword [mut_skipped], 0
.try:
    cmp qword [mut_skipped], 16
    jae .none
    mov rcx, 6
    call mut_rand_mod
    mov [mut_tool], rax
    mov rcx, [r15 + 0x20]
    call mut_rand_mod
    mov [mut_a], rax
    mov rcx, 96
    call mut_rand_mod
    mov [mut_b], rax
    mov rcx, 2
    call mut_rand_mod
    mov rbx, rax                ; signo
    mov rcx, 9
    call mut_rand_mod
    add rax, 8                  ; magnitud 8..16
    test rbx, rbx
    jz .val_ok
    neg rax
.val_ok:
    mov [mut_val], rax
    ; ajustar indices por herramienta
    mov rax, [mut_tool]
    cmp rax, 2
    je .w2_idx
    cmp rax, 3
    je .w2_idx
    cmp rax, 5
    je .swap_idx
    jmp .hash
.w2_idx:
    mov rcx, 64
    call mut_rand_mod
    mov [mut_a], rax            ; k salida
    mov rcx, [r15 + 0x20]
    call mut_rand_mod
    mov [mut_b], rax            ; j oculta
    jmp .hash
.swap_idx:
    mov rcx, [r15 + 0x20]
    call mut_rand_mod
    mov [mut_b], rax
    mov rax, [mut_a]
    cmp rax, [mut_b]
    jne .hash
    inc qword [mut_b]
    mov rax, [mut_b]
    cmp rax, [r15 + 0x20]
    jb .hash
    mov qword [mut_b], 0
.hash:
    call mut_hash_candidate
    mov [mut_hash], rax
    call mut_neg_contains
    test al, al
    jz .got
    inc qword [mut_skipped]
    jmp .try
.got:
    mov al, 1
    jmp .out
.none:
    xor al, al
.out:
    pop rdx
    pop rcx
    pop rbx
    ret

; Aplica mutacion estructural segun mut_tool/a/b/val
mut_apply:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rax, [mut_tool]
    cmp rax, 0
    je .prune_w1
    cmp rax, 1
    je .add_w1
    cmp rax, 2
    je .prune_w2
    cmp rax, 3
    je .add_w2
    cmp rax, 4
    je .scale_row
    ; 5: swap neuronas a<->b (W1 filas, B1, W2 columnas)
    mov rsi, [r15 + 0x40]
    mov rax, [mut_a]
    imul rax, 192
    add rsi, rax
    mov rdi, mut_tmp_row
    mov rcx, 24
    cld
    rep movsq
    mov rsi, [r15 + 0x40]
    mov rax, [mut_b]
    imul rax, 192
    add rsi, rax
    mov rdi, [r15 + 0x40]
    mov rax, [mut_a]
    imul rax, 192
    add rdi, rax
    mov rcx, 24
    rep movsq
    mov rsi, mut_tmp_row
    mov rdi, [r15 + 0x40]
    mov rax, [mut_b]
    imul rax, 192
    add rdi, rax
    mov rcx, 24
    rep movsq
    mov rsi, [r15 + 0x48]
    mov rax, [mut_a]
    mov edx, [rsi + rax*4]
    mov rax, [mut_b]
    mov ecx, [rsi + rax*4]
    mov [rsi + rax*4], edx
    mov rax, [mut_a]
    mov [rsi + rax*4], ecx
    xor rcx, rcx                ; k=0..63 columnas W2
.swap_col:
    mov rsi, [r15 + 0x50]
    mov rax, rcx
    imul rax, [r15 + 0x20]
    shl rax, 1
    add rsi, rax
    mov rax, [mut_a]
    mov dx, [rsi + rax*2]
    mov rax, [mut_b]
    mov bx, [rsi + rax*2]
    mov [rsi + rax*2], dx
    mov rax, [mut_a]
    mov [rsi + rax*2], bx
    inc rcx
    cmp rcx, 64
    jb .swap_col
    jmp .out
.prune_w1:
    mov rdi, [r15 + 0x40]
    mov rax, [mut_a]
    imul rax, 192
    add rdi, rax
    mov rax, [mut_b]
    mov word [rdi + rax*2], 0
    jmp .out
.add_w1:
    mov rdi, [r15 + 0x40]
    mov rax, [mut_a]
    imul rax, 192
    add rdi, rax
    mov rax, [mut_b]
    mov rdx, [mut_val]
    mov [rdi + rax*2], dx
    jmp .out
.prune_w2:
    mov rdi, [r15 + 0x50]
    mov rax, [mut_a]
    imul rax, [r15 + 0x20]
    shl rax, 1
    add rdi, rax
    mov rax, [mut_b]
    mov word [rdi + rax*2], 0
    jmp .out
.add_w2:
    mov rdi, [r15 + 0x50]
    mov rax, [mut_a]
    imul rax, [r15 + 0x20]
    shl rax, 1
    add rdi, rax
    mov rax, [mut_b]
    mov rdx, [mut_val]
    mov [rdi + rax*2], dx
    jmp .out
.scale_row:
    mov rdi, [r15 + 0x40]
    mov rax, [mut_a]
    imul rax, 192
    add rdi, rax
    xor rcx, rcx
.scale_loop:
    movsx rax, word [rdi + rcx*2]
    cmp qword [mut_val], 0
    jl .scale_down
    imul rax, 9
    sar rax, 3                  ; *9/8
    jmp .scale_clamp
.scale_down:
    imul rax, 7
    sar rax, 3                  ; *7/8
.scale_clamp:
    cmp rax, 128
    jle .sc_lo
    mov rax, 128
.sc_lo:
    cmp rax, -128
    jge .sc_st
    mov rax, -128
.sc_st:
    mov [rdi + rcx*2], ax
    inc rcx
    cmp rcx, 96
    jb .scale_loop
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Un ciclo completo. AL: 0 sin ciclo, 1 incorporada, 2 desechada.
mut_cycle:
    push rbx
    push rcx
    push rdx
    call tensor_guard
    call mut_ensure
    cmp qword [r15 + 0x70], 0
    je .none
    call mut_eval
    mov rax, [mut_exact]
    mov [mut_base_exact], rax
    mov rax, [mut_fit]
    mov [mut_base_fit], rax
    call mut_gen_candidate
    test al, al
    jz .none
    call mut_snapshot
    test al, al
    jz .none
    call mut_apply
    call mut_eval
    inc qword [r15 + MUT_OFF + 0x08]
    mov rax, [mut_fit]
    sub rax, [mut_base_fit]
    mov [mut_last_delta], rax
    mov rax, [mut_fit]
    mov [mut_last_fit], rax
    mov rax, [mut_exact]
    cmp rax, [mut_base_exact]
    jb .desecho_rompe
    cmp qword [mut_last_delta], 0
    jle .desecho_empate
    inc qword [r15 + MUT_OFF + 0x10]
    mov al, 1
    jmp .out
.desecho_rompe:
    mov rdx, 1                  ; causa 1 rompe replay
    jmp .desecho
.desecho_empate:
    mov rdx, 2                  ; causa 2 empate/peor fitness
.desecho:
    shl rdx, 8
    or rdx, [mut_tool]
    mov rax, [mut_last_delta]
    shl rax, 16
    or rdx, rax
    call mut_restore            ; respawn exacto
    inc qword [r15 + MUT_OFF + 0x18]
    mov rax, [mut_hash]
    call mut_neg_add
    mov al, 2
    jmp .out
.none:
    xor al, al
.out:
    pop rdx
    pop rcx
    pop rbx
    ret

mut_print_status:
    push rax
    push rsi
    call mut_ensure
    mov byte [vga_attr], 0x0D
    mov rsi, str_mut_hdr
    call vga_print
    mov rax, [r15 + MUT_OFF + 0x08]
    call vga_print_dec
    mov rsi, str_mut_inc
    call vga_print
    mov rax, [r15 + MUT_OFF + 0x10]
    call vga_print_dec
    mov rsi, str_mut_des
    call vga_print
    mov rax, [r15 + MUT_OFF + 0x18]
    call vga_print_dec
    mov rsi, str_mut_neg
    call vga_print
    mov rax, [r15 + MUT_OFF + 0x28]
    call vga_print_dec
    mov rsi, str_mut_tool
    call vga_print
    mov rax, [mut_tool]
    call vga_print_dec
    mov rsi, str_mut_delta
    call vga_print
    mov rax, [mut_last_delta]
    call vga_print_i64
    mov rsi, str_mut_fit
    call vga_print
    mov rax, [mut_last_fit]
    call vga_print_i64
    mov al, 10
    call vga_putchar
    pop rsi
    pop rax
    ret

; RCX = ciclos forzados (/mut)
mut_run_cycles:
    push rcx
.loop:
    test rcx, rcx
    jz .done
    push rcx
    call mut_cycle
    pop rcx
    dec rcx
    jmp .loop
.done:
    call mut_print_status
    pop rcx
    ret

; Tick idle acotado: 1 ciclo cada mut_cooldown vueltas de poll.
mut_idle_tick:
    cmp qword [r15 + 0x70], 3
    jb .no
    dec qword [mut_cooldown]
    jnz .no
    mov qword [mut_cooldown], 30000
    push rsi
    mov rsi, str_mut_badge
    mov ah, 0x0D
    call draw_badge
    call mut_cycle
    mov rsi, str_bg_ok
    mov ah, 0x0A
    call draw_badge
    pop rsi
    mov al, 1
    ret
.no:
    xor al, al
    ret

str_mut_hdr:   db "[MUT] intentos=", 0
str_mut_inc:   db " incorp=", 0
str_mut_des:   db " desecho=", 0
str_mut_neg:   db " neg=", 0
str_mut_tool:  db " tool=", 0
str_mut_delta: db " delta=", 0
str_mut_fit:   db " fit=", 0
str_mut_badge: db "[IA: MUTANDO     ]", 0
