; kernel/mutacion.asm - iaOS v3.5: mutacion estructural con tribunal
; Bucle desecho<>incorporo: snapshot -> mutar copia viva -> tribunal -> keep/restore.
; Estado persistido en arena +0x0980 (hueco libre antes de K_mem +0x0AC0; v3.9 mueve V_norms a +0x3300):
;   +0x00 magic, +0x08 intentos, +0x10 incorporadas, +0x18 desechadas,
;   +0x20 rng, +0x28 neg_count, +0x30 memoria negativa 32 x {hash u32, packed u32}
[BITS 64]

MUT_OFF       equ 0x0980
PARETO_OFF    equ 0x62C8        ; v6: 56 B tras word_cnt 0x62C0,
                                ; antes VNORM 0x6300 (verificado)
PARETO_MAGIC  equ 0x4F4149373647494E ; "NIG67IAO" LE
; +0 magic +8 best_nnz +10 best_cyc +18 shrink_cnt
; +20 smp_min_h +28 incorp_pareto +30 shrink_cd (histeresis)
MUT_NEG_MAX   equ 32
MUT_MAGIC     equ 0x4F4149353354554D ; "MUT35IAO" LE

; Buffers grandes en scratch RAM 0x70000 (ver iaos_main): fuera del kernel.
mut_buf         equ 0x70600     ; 512 B (respuesta generada, tope 511)
mut_probe       equ 0x72600     ; 512 B (prompt 255 + sondeo)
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
mut_cooldown:   dq 30000
mut_skipped:    dq 0
mut_base_h:     dq 0
mut_base_nnz:   dq 0
mut_base_cyc:   dq 0
mut_nnz:        dq 0
mut_cyc:        dq 0
mut_cyc_tmp:    dq 0

mut_ensure:
    push rax
    push rcx
    push rdx                    ; v5.1: rdtsc lo pisa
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
    mov rax, PARETO_MAGIC       ; v6: bloque Pareto persistente
    cmp [r15 + PARETO_OFF], rax
    je .pareto_ok
    lea rdi, [r15 + PARETO_OFF]
    xor eax, eax
    mov rcx, 7
    cld
    rep stosq
    mov rax, PARETO_MAGIC
    mov [r15 + PARETO_OFF], rax
.pareto_ok:
    pop rdi
    pop rdx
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
    mov rax, 14695981039346656037 ; v5.1: offset basis FNV-1a (faltaba el 7;
                                ; hashes tabu viejos dejan de casar: se reaprenden)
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
    cmp qword [mut_tool], 0     ; v6: prune ignora mut_val (tabu
    je .zero_val                ; no reintenta podar el mismo peso)
    cmp qword [mut_tool], 2
    je .zero_val
    cmp qword [mut_tool], 4     ; v5.1: scale_row solo usa el signo
    jne .hash_val
    mov rcx, 1
    cmp qword [mut_val], 0
    jns .hash_val
    mov rcx, -1
    jmp .hash_val
.zero_val:
    xor ecx, ecx
.hash_val:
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
    mov rax, [r15 + 0x20]       ; v6: H para respawn tras shrink
    mov [mut_base_h], rax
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
    add rbx, [r15 + 0x28]       ; usable: ya descuenta reserva DMA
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
    mov rax, [mut_base_h]       ; v6: H antes de recalc ptrs
    mov [r15 + 0x20], rax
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
    mov byte [cap_pend], 0
    call chat_encode_prompt
.tok_loop:
    mov rax, [mut_fit_idx]
    mov rsi, [mut_fit_resp]
    movzx rax, byte [rsi + rax]
    test al, al
    jz .eos_tok
    mov dl, al
    call ascii_to_tok
    call cap_needed
    jnc .have_tok
    cmp byte [cap_pend], 0      ; mayuscula: 1er paso CAP, 2o la letra
    je .cap_first
    mov byte [cap_pend], 0
    jmp .have_tok
.cap_first:
    mov byte [cap_pend], 1
    mov eax, TOK_CAP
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
    cmp r8, TOK_CAP
    je .tok_loop                ; CAP no avanza el indice
    inc qword [mut_fit_idx]
    cmp qword [mut_fit_idx], 512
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
    push qword [r15 + 0x10]     ; v5.1: chat_reply pisa ciclos/longitud
    push qword [r15 + 0x18]     ; del ultimo turno: guardar y restaurar
    lfence                      ; v6: ciclos de la pasada (Pareto)
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov [mut_cyc_tmp], rdx
    mov qword [mut_exact], 0
    mov qword [mut_fit], 0
    mov qword [mut_slot], 0
.slot_loop:
    mov rax, [mut_slot]
    cmp rax, [r15 + 0x70]
    jae .done
    shl rax, 10
    lea rsi, [r15 + rax + REPLAY_OFF]
    mov rdi, mut_buf
    call chat_reply
    mov rax, [mut_slot]
    shl rax, 10
    lea rsi, [mut_buf]
    lea rdi, [r15 + rax + REPLAY_OFF + 256]
    call mut_streq
    test al, al
    jz .no_exact
    inc qword [mut_exact]
.no_exact:
    mov rax, [mut_slot]
    shl rax, 10
    lea rsi, [r15 + rax + REPLAY_OFF]
    lea rdi, [r15 + rax + REPLAY_OFF + 256]
    call mut_fitness
    add [mut_fit], rax
    ; sondeo: prompt + " kike", misma respuesta esperada
    mov rax, [mut_slot]
    shl rax, 10
    lea rsi, [r15 + rax + REPLAY_OFF]
    mov rdi, mut_probe
    xor rcx, rcx
.cp:
    mov al, [rsi + rcx]
    test al, al
    jz .cp_done
    mov [rdi + rcx], al
    inc rcx
    cmp rcx, 255
    jb .cp
.cp_done:
    mov dword [rdi + rcx], 0x6B696B20     ; " kik"
    mov word [rdi + rcx + 4], 0x0065      ; "e",0
    mov rax, [mut_slot]
    shl rax, 10
    mov rsi, mut_probe
    lea rdi, [r15 + rax + REPLAY_OFF + 256]
    call mut_fitness
    add [mut_fit], rax
    inc qword [mut_slot]
    jmp .slot_loop
.done:
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, [mut_cyc_tmp]
    mov [mut_cyc], rdx
    pop qword [r15 + 0x18]
    pop qword [r15 + 0x10]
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
    cmp qword [r15 + 0x20], 128 ; v6: shrink H/2 prob 1/8 sin cd
    jb .gen_norm
    cmp qword [r15 + PARETO_OFF + 0x30], 0
    jne .gen_norm
    mov rcx, 8
    call mut_rand_mod
    test rax, rax
    jnz .gen_norm
    mov qword [mut_tool], 6
    mov qword [mut_a], 0
    mov qword [mut_b], 0
    mov qword [mut_val], 0
    jmp .hash
.gen_norm:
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
    call t2_dirty_flag          ; v7: mutar apaga INT8 (tribunal nuevo)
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

; RCX = ciclos forzados (/mut)
mut_run_cycles:
    push rcx
.loop:
    test rcx, rcx
    jz .done
    push rcx
    call qword [0x601C8]
    pop rcx
    dec rcx
    jmp .loop
.done:
    call qword [0x601D0]
    pop rcx
    ret

; Tick idle acotado: 1 ciclo cada mut_cooldown vueltas de poll.
mut_idle_tick:
    cmp qword [r15 + 0x70], 3
    jb .no
    dec qword [mut_cooldown]
    jnz .no
    mov qword [mut_cooldown], 30000
    call qword [0x1000B8]       ; v8 Tier3 puerta idle (termica/auto)
    mov al, 1
    ret
.no:
    xor al, al
    ret

