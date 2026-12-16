; kernel/chat_core.asm - iaOS v3.1: Hopfield Tanimoto Attention + BOS Canonico + X=96
[BITS 64]

ARENA_MAGIC     equ 0x313356534F414900 ; "IAOSV31"
TOK_EOS         equ 48
TOK_BOS         equ 49
REPLAY_MAX      equ 32
MAX_WORDS       equ 16
DYN_OFFSET      equ 0x3400
MAX_H           equ 1024
IDLE_MAX_ROUNDS equ 6

tensor_arena:   dq 0
win_toks:       db 0, 0, 0, 0
grow_flag:      db 0
idle_settled:   db 1
idle_budget:    db 0
stagnation_cnt: dq 0

tok_to_ascii_tbl:
    db ' ', 'a','b','c','d','e','f','g','h','i','j','k','l','m'
    db 'n','o','p','q','r','s','t','u','v','w','x','y','z'
    db '0','1','2','3','4','5','6','7','8','9'
    db '.', ',', '!', '?', ':', '-', '/', '_', '(', ')', '+'
    db 0, '>'
    times 14 db ' '

ascii_to_tok:
    push rbx
    cmp al, 'A'
    jb .no_fold
    cmp al, 'Z'
    ja .no_fold
    add al, 32
.no_fold:
    cmp al, 'a'
    jb .chk_num
    cmp al, 'z'
    ja .chk_num
    sub al, 'a' - 1
    jmp .done
.chk_num:
    cmp al, '0'
    jb .chk_punt
    cmp al, '9'
    ja .chk_punt
    sub al, '0'
    add al, 27
    jmp .done
.chk_punt:
    mov rbx, 37
.p_loop:
    cmp al, [tok_to_ascii_tbl + rbx]
    je .found_p
    inc rbx
    cmp rbx, 48
    jb .p_loop
    xor eax, eax
    jmp .done
.found_p:
    mov rax, rbx
.done:
    movzx rax, al
    pop rbx
    ret

; Layout dinámico para X=96 (W1 row = 192 bytes)
arena_compute_layout:
    push rbx
    push rcx
    push rdx
    push r9
    push r10
    push r11

    mov rbx, rdi
    mov r9, rbx                 ; ptr_H
    lea rcx, [rax*2 + 63]
    and rcx, ~63
    add rbx, rcx
    mov r10, rbx                ; ptr_dH
    add rbx, rcx
    mov r11, rbx                ; ptr_B1
    lea rcx, [rax*4 + 63]
    and rcx, ~63
    add rbx, rcx
    mov rcx, rbx
    push rcx                    ; ptr_W1 (H*192 bytes)
    imul rdx, rax, 192
    add rdx, 63
    and rdx, ~63
    add rbx, rdx
    mov rdx, rbx
    push rdx                    ; ptr_W2 (H*128 bytes)
    mov rcx, rax
    shl rcx, 7
    add rcx, 63
    and rcx, ~63
    add rbx, rcx

    pop rdx
    pop rcx
    test r8, r8
    jz .no_store
    mov [r15 + 0x60], r9
    mov [r15 + 0x68], r10
    mov [r15 + 0x48], r11
    mov [r15 + 0x40], rcx
    mov [r15 + 0x50], rdx
    lea r9, [r15 + 0x07C0]
    mov [r15 + 0x58], r9
.no_store:
    mov rax, rbx
    sub rax, rdi

    pop r11
    pop r10
    pop r9
    pop rdx
    pop rcx
    pop rbx
    ret

arena_recalc_ptrs:
    push rax
    push rdi
    push r8
    mov rax, [r15 + 0x20]
    lea rdi, [r15 + DYN_OFFSET]
    mov r8, 1
    call arena_compute_layout
    add rax, DYN_OFFSET
    mov [r15 + 0x30], rax
    mov rax, [ia_arena_bytes]
    mov [r15 + 0x28], rax
    pop r8
    pop rdi
    pop rax
    ret

tensor_init:
    cmp byte [ia_probe_ok], 1
    jne panic_arena
    mov rax, [ia_arena_bytes]
    cmp rax, ARENA_MIN_BYTES
    jb panic_arena
    mov rax, [ia_arena_base]
    test rax, rax
    jz panic_arena
    test rax, 63
    jnz panic_arena
    mov [tensor_arena], rax
    mov r15, rax

tensor_reset:
    mov r15, [tensor_arena]
    test r15, r15
    jz panic_arena

    mov qword [stagnation_cnt], 0
    mov byte [idle_settled], 1
    mov byte [idle_budget], 0
    mov qword [r15 + 0x20], 64
    mov rax, [ia_arena_bytes]
    mov [r15 + 0x28], rax

    lea rdi, [r15 + DYN_OFFSET]
    mov rax, 64
    mov r8, 1
    call arena_compute_layout
    add rax, DYN_OFFSET
    mov rcx, rax
    cmp rcx, [ia_arena_bytes]
    ja panic_arena

    push rcx
    cld
    mov rdi, r15
    xor rax, rax
    shr rcx, 3
    rep stosq
    pop rcx

    mov rax, ARENA_MAGIC
    mov [r15 + 0x00], rax
    mov qword [r15 + 0x20], 64
    call arena_recalc_ptrs

    mov r8d, 0x13572468
    ; E[64][8] en +0x03C0 (512 words)
    lea rdi, [r15 + 0x03C0]
    mov rcx, 512
.init_e:
    imul r8d, r8d, 1664525
    add r8d, 1013904223
    test r8d, 0x80000000
    mov ax, 8
    jz .e_pos
    mov ax, -8
.e_pos:
    stosw
    dec rcx
    jnz .init_e


    ; W1[64][96] = 6144 words
    mov rdi, [r15 + 0x40]
    mov rcx, 6144
.init_w1:
    imul r8d, r8d, 1664525
    add r8d, 1013904223
    mov eax, r8d
    sar eax, 29
    stosw
    dec rcx
    jnz .init_w1

    ; W2[64][64] = 4096 words
    mov rdi, [r15 + 0x50]
    mov rcx, 4096
.init_w2:
    imul r8d, r8d, 1664525
    add r8d, 1013904223
    mov eax, r8d
    sar eax, 29
    stosw
    dec rcx
    jnz .init_w2
    ret

tensor_guard:
    push rbx
    mov rbx, [tensor_arena]
    test rbx, rbx
    jz panic_arena
    cmp r15, rbx
    jne panic_arena
    mov rbx, ARENA_MAGIC
    cmp [r15 + 0x00], rbx
    jne panic_arena
    pop rbx
    ret

panic_arena:
    cli
    mov byte [vga_attr], 0x4F
    mov rsi, str_panic_arena
    call vga_print
.halt:
    hlt
    jmp .halt

neurogenesis_grow:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13

    call tensor_guard
    cld
    mov r12, [r15 + 0x20]
    mov r13, r12
    shl r13, 1
    cmp r13, MAX_H
    ja .no_ram

    mov r9, [r15 + 0x30]
    lea rdi, [r15 + r9]
    mov rax, r13
    xor r8, r8
    call arena_compute_layout
    mov r10, rax
    lea r11, [r9 + r10]
    cmp r11, [r15 + 0x28]
    ja .no_ram

    push rdi
    mov rcx, r10
    shr rcx, 3
    xor rax, rax
    rep stosq
    pop rdi

    lea rbx, [r13*2 + 63]
    and rbx, ~63
    lea r8, [rdi + rbx]
    lea r9, [r8 + rbx]
    lea rbx, [r13*4 + 63]
    and rbx, ~63
    lea r11, [r9 + rbx]         ; staging_W1

    mov rsi, [r15 + 0x48]
    push rdi
    mov rdi, r9
    mov rcx, r12
    rep movsd
    mov rsi, [r15 + 0x48]
    mov rcx, r12
    rep movsd
    pop rdi

    ; Clonar W1 (192 bytes = 24 qwords/fila)
    mov rsi, [r15 + 0x40]
    push rdi
    mov rdi, r11
    imul rcx, r12, 24
    rep movsq
    mov rsi, [r15 + 0x40]
    imul rcx, r12, 24
    rep movsq
    pop rdi

    imul rax, r12, 192
    lea rsi, [r11 + rax]
    xor rcx, rcx
.jitter_w1:
    mov rbx, rcx
    and rbx, 63
    mov ax, [rsi + rbx*2]
    test rcx, 1
    jz .jit_p
    dec ax
    cmp ax, -128
    jge .jit_st
    mov ax, -128
    jmp .jit_st
.jit_p:
    inc ax
    cmp ax, 128
    jle .jit_st
    mov ax, 128
.jit_st:
    mov [rsi + rbx*2], ax
    add rsi, 192
    inc rcx
    cmp rcx, r12
    jb .jitter_w1

    imul rbx, r13, 192
    add rbx, 63
    and rbx, ~63
    add r11, rbx                ; staging_W2

    xor rcx, rcx
.split_w2_row:
    mov rax, rcx
    imul rax, r12
    shl rax, 1
    add rax, [r15 + 0x50]
    mov rsi, rax

    mov rax, rcx
    imul rax, r13
    shl rax, 1
    add rax, r11
    mov r8, rax
    lea r9, [r8 + r12*2]

    xor rbx, rbx
.split_w2_j:
    mov ax, [rsi + rbx*2]
    mov dx, ax
    sar dx, 1
    sub ax, dx
    mov [r8 + rbx*2], dx
    mov [r9 + rbx*2], ax
    inc rbx
    cmp rbx, r12
    jb .split_w2_j

    inc rcx
    cmp rcx, 64
    jb .split_w2_row

    mov rsi, rdi
    lea rdi, [r15 + DYN_OFFSET]
    mov rcx, r10
    shr rcx, 3
    rep movsq

    mov [r15 + 0x20], r13
    inc qword [r15 + 0x38]
    mov qword [stagnation_cnt], 0
    call arena_recalc_ptrs

    mov al, 1
    jmp .done
.no_ram:
    xor al, al
.done:
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Producto escalar SSE2 de dos vectores de 64 x INT16 (RSI, RDI -> RAX)
vec64_dot:
    push rbx
    pxor xmm4, xmm4
    xor rbx, rbx
.loop:
    movdqa xmm0, [rsi + rbx]
    movdqa xmm1, [rdi + rbx]
    pmaddwd xmm0, xmm1
    paddd xmm4, xmm0
    add rbx, 16
    cmp rbx, 128
    jb .loop
    pshufd xmm2, xmm4, 0x4E
    paddd xmm4, xmm2
    pshufd xmm2, xmm4, 0xB1
    paddd xmm4, xmm2
    movd eax, xmm4
    movsxd rax, eax
    pop rbx
    ret

add_v_bin:
    push rcx
    and rbx, 63
    movsx ecx, word [rdi + rbx*2]
    add ecx, eax
    cmp ecx, 24
    jle .ok
    mov ecx, 24
.ok:
    mov [rdi + rbx*2], cx
    pop rcx
    ret

; Codifica palabras en V[0..15] (+0x1AC0) y fija BOS canónico
chat_encode_words:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10

    ; Limpiar V[0..15] (2048 bytes = 256 qwords en +0x1AC0)
    lea rdi, [r15 + 0x1AC0]
    xor rax, rax
    mov rcx, 256
    cld
    rep stosq

    xor r8, r8                  ; word_cnt = 0
.skip_spaces:
    lodsb
    test al, al
    jz .words_done
    cmp al, ' '
    je .skip_spaces

    cmp r8, MAX_WORDS
    jae .words_done
    mov rdi, r8
    shl rdi, 7
    lea rdi, [r15 + rdi + 0x1AC0] ; V[word_cnt]
    inc r8

    mov r9, TOK_BOS             ; prev = BOS
    xor r10, r10                ; p2 = 0
    xor rcx, rcx                ; len dentro de palabra
.word_loop:
    call ascii_to_tok           ; RAX = cur

    ; 1. Unigrama (+8)
    mov rbx, rax
    imul rbx, 7
    inc rbx
    push rax
    mov eax, 8
    call add_v_bin
    pop rax

    ; 2. Bigrama (prev, cur) (+12)
    mov rbx, r9
    imul rbx, 13
    imul rdx, rax, 5
    lea rbx, [rbx + rdx + 3]
    push rax
    mov eax, 12
    call add_v_bin
    pop rax

    ; 3. Trigrama (p2, prev, cur) (+16) si len >= 1
    test rcx, rcx
    jz .skip_tri
    mov rbx, r10
    imul rbx, 19
    imul rdx, r9, 11
    add rbx, rdx
    imul rdx, rax, 3
    lea rbx, [rbx + rdx + 7]
    push rax
    mov eax, 14
    call add_v_bin
    pop rax
    ; 4. Skip-bigrama (p2, cur) (+10)
    mov rbx, r10
    imul rbx, 23
    imul rdx, rax, 7
    lea rbx, [rbx + rdx + 11]
    push rax
    mov eax, 10
    call add_v_bin
    pop rax
.skip_tri:
    mov r10, r9
    mov r9, rax
    inc rcx

    lodsb
    test al, al
    jz .end_word_eof
    cmp al, ' '
    jne .word_loop

.end_word:
    ; Marca fin de palabra (prev, EOS) (+10)
    mov rbx, r9
    imul rbx, 17
    add rbx, 29
    mov eax, 8
    call add_v_bin
    jmp .skip_spaces

.end_word_eof:
    mov rbx, r9
    imul rbx, 17
    add rbx, 29
    mov eax, 8
    call add_v_bin

.words_done:
    test r8, r8
    jnz .wc_ok
    mov r8, 1
.wc_ok:
    mov [r15 + 0x22C0], r8      ; word_cnt

    ; Inicio canónico invariante (sin fuga de sufijo del prompt)
    mov byte [win_toks + 0], 0
    mov byte [win_toks + 1], 0
    mov byte [win_toks + 2], 0
    mov byte [win_toks + 3], TOK_BOS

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

; Atención Hopfield-Tanimoto una vez por prompt -> llena C (+0x0080)
chat_encode_prompt:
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

    call chat_encode_words

    mov r8, [r15 + 0x22C0]      ; word_cnt
    mov r9, [r15 + 0x70]        ; replay_cnt
    test r9, r9
    jz .copy_v0

    ; Normas ||V[m]||^2 en +0x0940
    xor rcx, rcx
.v_norms:
    mov rdx, rcx
    shl rdx, 7
    lea rsi, [r15 + rdx + 0x1AC0]
    mov rdi, rsi
    call vec64_dot
    mov [r15 + 0x0940 + rcx*4], eax
    inc rcx
    cmp rcx, r8
    jb .v_norms

    ; Tanimoto(V[m], K_mem[p]) -> score[m] (+0x2360), best_p[0] en r12d si word_cnt==1
    xor r10d, r10d              ; max_s
    xor r11d, r11d              ; best_p para m=0
    xor rcx, rcx
.score_m:
    mov rdx, rcx
    shl rdx, 7
    lea rsi, [r15 + rdx + 0x1AC0]
    xor eax, eax
    push rax                    ; [rsp] = best_sim para m
    xor rbx, rbx
.score_p:
    mov rdx, rbx
    shl rdx, 7
    lea rdi, [r15 + rdx + 0x0AC0]
    call vec64_dot
    test rax, rax
    jle .next_p
    shl rax, 6
    mov edx, [r15 + 0x0940 + rcx*4]
    add edx, [r15 + 0x08C0 + rbx*4]
    inc edx
    push rbx
    mov ebx, edx
    xor edx, edx
    div ebx
    pop rbx
    cmp eax, [rsp]
    jle .next_p
    mov [rsp], eax
    test rcx, rcx
    jnz .next_p
    mov r11d, ebx               ; guardar best_p para m=0
.next_p:
    inc rbx
    cmp rbx, r9
    jb .score_p

    pop rax                     ; best_sim de palabra m
    mov [r15 + 0x2360 + rcx*4], eax
    cmp eax, r10d
    jle .next_m
    mov r10d, eax
.next_m:
    inc rcx
    cmp rcx, r8
    jb .score_m

    ; Caso word_cnt == 1: si es typo cercano (18 <= sim < 32), limpiar 50/50 hacia atractor K_mem[best_p]
    cmp r8, 1
    ja .multi_word
    mov eax, [r15 + 0x2360]
    cmp eax, 18
    jb .copy_v0
    cmp eax, 32
    jae .copy_v0
    mov rdx, r11
    shl rdx, 7
    lea rdi, [r15 + rdx + 0x0AC0]
    lea rsi, [r15 + 0x1AC0]
    xor rcx, rcx
.hop_clean:
    movsx eax, word [rsi + rcx*2]
    movsx edx, word [rdi + rcx*2]
    add eax, edx
    sar eax, 1
    mov [r15 + 0x0080 + rcx*2], ax
    inc rcx
    cmp rcx, 64
    jb .hop_clean
    jmp .enc_done

.multi_word:
    ; Desempate si varios prototipos fuertes (>=26) empatan en max_s: gana el primero
    cmp r10d, 26
    jb .do_sparse
    xor rbx, rbx                ; flag ya visto ganador fuerte
    xor rcx, rcx
.tie_loop:
    mov eax, [r15 + 0x2360 + rcx*4]
    cmp eax, r10d
    jne .tie_next
    test rbx, rbx
    jz .tie_first
    mov dword [r15 + 0x2360 + rcx*4], 0
    jmp .tie_next
.tie_first:
    mov rbx, 1
.tie_next:
    inc rcx
    cmp rcx, r8
    jb .tie_loop

.do_sparse:
    xor ebx, ebx
    xor rcx, rcx
.raw_loop:
    mov eax, [r15 + 0x2360 + rcx*4]
    sub eax, r10d
    add eax, 6
    test eax, eax
    jg .raw_pos
    xor eax, eax
.raw_pos:
    mov [r15 + 0x22E0 + rcx*4], eax
    add ebx, eax
    inc rcx
    cmp rcx, r8
    jb .raw_loop

    test ebx, ebx
    jnz .sum_ok
    mov ebx, 1
.sum_ok:
    xor rcx, rcx
.norm_loop:
    mov eax, [r15 + 0x22E0 + rcx*4]
    shl eax, 4
    xor edx, edx
    div ebx
    mov [r15 + 0x2320 + rcx*4], eax
    inc rcx
    cmp rcx, r8
    jb .norm_loop

    lea rdi, [r15 + 0x0080]
    xor rax, rax
    mov rcx, 16
    cld
    rep stosq

    xor rcx, rcx
.mix_m:
    mov r9d, [r15 + 0x2320 + rcx*4]
    test r9d, r9d
    jz .mix_next
    mov rdx, rcx
    shl rdx, 7
    lea rsi, [r15 + rdx + 0x1AC0]
    xor rbx, rbx
.mix_d:
    movsx eax, word [rsi + rbx*2]
    imul eax, r9d
    sar eax, 4
    add ax, [r15 + 0x0080 + rbx*2]
    cmp ax, 24
    jle .m_ok
    mov ax, 24
.m_ok:
    mov [r15 + 0x0080 + rbx*2], ax
    inc rbx
    cmp rbx, 64
    jb .mix_d
.mix_next:
    inc rcx
    cmp rcx, r8
    jb .mix_m
    jmp .enc_done

.copy_v0:
    lea rsi, [r15 + 0x1AC0]
    lea rdi, [r15 + 0x0080]
    mov rcx, 16
    cld
    rep movsq

.enc_done:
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

; Solo carga la ventana 4 tokens en X_win (+0x0100) — rápido
chat_load_state:
    push rax
    push rcx
    push rsi
    push rdi
    xor rcx, rcx
.w_load:
    movzx rax, byte [win_toks + rcx]
    shl rax, 4
    lea rsi, [r15 + rax + 0x03C0]
    mov rdi, rcx
    shl rdi, 4
    lea rdi, [r15 + rdi + 0x0100]
    movdqa xmm0, [rsi]
    movdqa [rdi], xmm0
    inc rcx
    cmp rcx, 4
    jb .w_load
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

chat_push_tok:
    push rax
    mov al, [win_toks + 1]
    mov [win_toks + 0], al
    mov al, [win_toks + 2]
    mov [win_toks + 1], al
    mov al, [win_toks + 3]
    mov [win_toks + 2], al
    pop rax
    mov [win_toks + 3], al
    ret

; Forward 96 -> H ReLU -> 64 (despacho AVX2 / SSE2)

; Calcula partición contigua para núcleo RDI sobre RAX filas totales -> RCX=start, RDX=end
smp_calc_range:
    push rax
    push rbx
    push r8
    mov r8, rax
    mov rbx, [smp_online_cpus]
    cmp rbx, 1
    ja .multi
    xor rcx, rcx
    mov rdx, r8
    jmp .out
.multi:
    mov rax, rdi
    mul r8
    div rbx
    mov rcx, rax
    lea rax, [rdi + 1]
    mul r8
    div rbx
    mov rdx, rax
.out:
    pop r8
    pop rbx
    pop rax
    ret

; Despacho ejecutado por BSP (cpu 0) y todos los APs (cpu 1..N-1)
; RDI = cpu_id, RSI = job_fn (1=L1, 2=L2, 3=dH, 4=W2, 5=W1)
smp_exec_slice:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push rbp
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push r14
    push r15

    cmp rsi, 1
    je .job_l1
    cmp rsi, 2
    je .job_l2
    cmp rsi, 3
    je .job_dh
    cmp rsi, 4
    je .job_uw2
    cmp rsi, 5
    je .job_uw1
    jmp .done

; --- JOB 1: CAPA 1 FORWARD (H[start..end-1]) ---
.job_l1:
    mov rax, [r15 + 0x20]
    call smp_calc_range         ; RCX=start, RDX=end
    cmp rcx, rdx
    jae .done
    mov r12, rdx                ; r12 = end
    mov r9, [r15 + 0x60]        ; ptr_H
    mov r10, [r15 + 0x48]       ; ptr_B1
    cmp byte [ia_avx2_active], 1
    je .l1_avx

.l1_sse:
    imul rdx, rcx, 192
    add rdx, [r15 + 0x40]
    pxor xmm4, xmm4
    xor rbx, rbx
.l1_sse_b:
    movdqa xmm0, [rdx + rbx]
    movdqa xmm1, [r15 + rbx + 0x0080]
    pmaddwd xmm0, xmm1
    paddd xmm4, xmm0
    add rbx, 16
    cmp rbx, 192
    jb .l1_sse_b
    pshufd xmm2, xmm4, 0x4E
    paddd xmm4, xmm2
    pshufd xmm2, xmm4, 0xB1
    paddd xmm4, xmm2
    movd eax, xmm4
    sar eax, 4
    add eax, [r10 + rcx*4]
    test eax, eax
    jns .l1_s_p
    xor eax, eax
    jmp .l1_s_st
.l1_s_p:
    cmp eax, 64
    jle .l1_s_st
    mov eax, 64
.l1_s_st:
    mov [r9 + rcx*2], ax
    inc rcx
    cmp rcx, r12
    jb .l1_sse
    jmp .done

.l1_avx:
    imul rdx, rcx, 192
    add rdx, [r15 + 0x40]
    vpxor ymm4, ymm4, ymm4
    xor rbx, rbx
.l1_avx_b:
    vmovdqa ymm0, [rdx + rbx]
    vmovdqa ymm1, [r15 + rbx + 0x0080]
    vpmaddwd ymm0, ymm0, ymm1
    vpaddd ymm4, ymm4, ymm0
    add rbx, 32
    cmp rbx, 192
    jb .l1_avx_b
    vextracti128 xmm2, ymm4, 1
    vpaddd xmm4, xmm4, xmm2
    vpshufd xmm2, xmm4, 0x4E
    vpaddd xmm4, xmm4, xmm2
    vpshufd xmm2, xmm4, 0xB1
    vpaddd xmm4, xmm4, xmm2
    vmovd eax, xmm4
    sar eax, 4
    add eax, [r10 + rcx*4]
    test eax, eax
    jns .l1_a_p
    xor eax, eax
    jmp .l1_a_st
.l1_a_p:
    cmp eax, 64
    jle .l1_a_st
    mov eax, 64
.l1_a_st:
    mov [r9 + rcx*2], ax
    inc rcx
    cmp rcx, r12
    jb .l1_avx
    vzeroupper
    jmp .done

; --- JOB 2: CAPA 2 FORWARD (Y[start..end-1]) ---
.job_l2:
    mov rax, 64
    call smp_calc_range
    cmp rcx, rdx
    jae .done
    mov r12, rdx                ; r12 = end
    mov r9, [r15 + 0x60]        ; ptr_H
    mov r10, [r15 + 0x20]
    shl r10, 1                  ; bytes por fila de W2 = H * 2
    cmp byte [ia_avx2_active], 1
    je .l2_avx

.l2_sse:
    mov rdx, rcx
    imul rdx, r10
    add rdx, [r15 + 0x50]
    pxor xmm4, xmm4
    xor rbx, rbx
.l2_sse_b:
    movdqa xmm0, [rdx + rbx]
    movdqa xmm1, [r9 + rbx]
    pmaddwd xmm0, xmm1
    paddd xmm4, xmm0
    add rbx, 16
    cmp rbx, r10
    jb .l2_sse_b
    pshufd xmm2, xmm4, 0x4E
    paddd xmm4, xmm2
    pshufd xmm2, xmm4, 0xB1
    paddd xmm4, xmm2
    movd eax, xmm4
    sar eax, 4
    add eax, [r15 + 0x07C0 + rcx*4]
    mov [r15 + 0x02C0 + rcx*4], eax
    inc rcx
    cmp rcx, r12
    jb .l2_sse
    jmp .done

.l2_avx:
    mov rdx, rcx
    imul rdx, r10
    add rdx, [r15 + 0x50]
    vpxor ymm4, ymm4, ymm4
    xor rbx, rbx
.l2_avx_b:
    vmovdqa ymm0, [rdx + rbx]
    vmovdqa ymm1, [r9 + rbx]
    vpmaddwd ymm0, ymm0, ymm1
    vpaddd ymm4, ymm4, ymm0
    add rbx, 32
    cmp rbx, r10
    jb .l2_avx_b
    vextracti128 xmm2, ymm4, 1
    vpaddd xmm4, xmm4, xmm2
    vpshufd xmm2, xmm4, 0x4E
    vpaddd xmm4, xmm4, xmm2
    vpshufd xmm2, xmm4, 0xB1
    vpaddd xmm4, xmm4, xmm2
    vmovd eax, xmm4
    sar eax, 4
    add eax, [r15 + 0x07C0 + rcx*4]
    mov [r15 + 0x02C0 + rcx*4], eax
    inc rcx
    cmp rcx, r12
    jb .l2_avx
    vzeroupper
    jmp .done

; --- JOB 3: BACKPROP dH[start..end-1] ---
.job_dh:
    mov rax, [r15 + 0x20]
    mov r8, rax
    call smp_calc_range
    cmp rcx, rdx
    jae .done
    mov r12, rdx
    mov r13, [r15 + 0x60]       ; ptr_H
    mov r14, [r15 + 0x68]       ; ptr_dH
.dh_j:
    movsx rax, word [r13 + rcx*2]
    test rax, rax
    jg .dh_go
    mov word [r14 + rcx*2], 0
    jmp .dh_next
.dh_go:
    xor r9, r9
    xor rbx, rbx
.dh_k:
    movsxd r10, dword [r15 + 0x01C0 + rbx*4]
    test r10, r10
    jz .dh_nk
    mov rdx, rbx
    imul rdx, r8
    shl rdx, 1
    add rdx, [r15 + 0x50]
    movsx rax, word [rdx + rcx*2]
    imul rax, r10
    add r9, rax
.dh_nk:
    inc rbx
    cmp rbx, 64
    jb .dh_k
    sar r9, 2
    cmp r9, 16
    jle .dh_lo
    mov r9, 16
.dh_lo:
    cmp r9, -16
    jge .dh_st
    mov r9, -16
.dh_st:
    mov [r14 + rcx*2], r9w
.dh_next:
    inc rcx
    cmp rcx, r12
    jb .dh_j
    jmp .done

; --- JOB 4: ACTUALIZAR W2 y B2 [start..end-1] ---
.job_uw2:
    mov rax, 64
    call smp_calc_range
    cmp rcx, rdx
    jae .done
    mov rbx, rcx                ; k = start
    mov r12, rdx                ; end
    mov r8, [r15 + 0x20]
    mov r11, [r15 + 0x60]       ; ptr_H
.uw2_k:
    movsxd r10, dword [r15 + 0x01C0 + rbx*4]
    test r10, r10
    jz .uw2_nk
    mov rax, r10
    sar rax, 5
    test rax, rax
    jnz .b2_step
    mov rax, 1
    test r10, r10
    jns .b2_step
    mov rax, -1
.b2_step:
    add eax, [r15 + 0x07C0 + rbx*4]
    cmp eax, 64
    jle .b2_lo
    mov eax, 64
.b2_lo:
    cmp eax, -64
    jge .b2_st
    mov eax, -64
.b2_st:
    mov [r15 + 0x07C0 + rbx*4], eax

    mov rsi, rbx
    imul rsi, r8
    shl rsi, 1
    add rsi, [r15 + 0x50]
    xor rcx, rcx
.uw2_j:
    movsx rax, word [r11 + rcx*2]
    test rax, rax
    jz .uw2_nj
    imul rax, r10
    mov r9, rax
    sar rax, 11
    test rax, rax
    jnz .w2_a
    mov rax, 1
    test r9, r9
    jns .w2_a
    mov rax, -1
.w2_a:
    add ax, [rsi + rcx*2]
    cmp ax, 128
    jle .w2_lo
    mov ax, 128
.w2_lo:
    cmp ax, -128
    jge .w2_s
    mov ax, -128
.w2_s:
    mov [rsi + rcx*2], ax
.uw2_nj:
    inc rcx
    cmp rcx, r8
    jb .uw2_j
.uw2_nk:
    inc rbx
    cmp rbx, r12
    jb .uw2_k
    jmp .done

; --- JOB 5: ACTUALIZAR W1 y B1 [start..end-1] ---
.job_uw1:
    mov rax, [r15 + 0x20]
    call smp_calc_range
    cmp rcx, rdx
    jae .done
    mov rbx, rcx                ; j = start
    mov r12, rdx                ; end
    mov r11, [r15 + 0x68]       ; ptr_dH
.uw1_j:
    movsx r10, word [r11 + rbx*2]
    test r10, r10
    jz .uw1_nj
    mov rax, r10
    sar rax, 3
    test rax, rax
    jnz .b1_step
    mov rax, 1
    test r10, r10
    jns .b1_step
    mov rax, -1
.b1_step:
    mov rdx, [r15 + 0x48]
    add eax, [rdx + rbx*4]
    cmp eax, 64
    jle .b1_lo
    mov eax, 64
.b1_lo:
    cmp eax, -64
    jge .b1_st
    mov eax, -64
.b1_st:
    mov [rdx + rbx*4], eax

    imul rsi, rbx, 192
    add rsi, [r15 + 0x40]
    xor rcx, rcx
.uw1_i:
    movsx rax, word [r15 + 0x0080 + rcx*2]
    test rax, rax
    jz .uw1_ni
    imul rax, r10
    mov r9, rax
    sar rax, 11
    test rax, rax
    jnz .w1_a
    mov rax, 1
    test r9, r9
    jns .w1_a
    mov rax, -1
.w1_a:
    add ax, [rsi + rcx*2]
    cmp ax, 128
    jle .w1_lo
    mov ax, 128
.w1_lo:
    cmp ax, -128
    jge .w1_s
    mov ax, -128
.w1_s:
    mov [rsi + rcx*2], ax
.uw1_ni:
    inc rcx
    cmp rcx, 96
    jb .uw1_i
.uw1_nj:
    inc rbx
    cmp rbx, r12
    jb .uw1_j

.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rbp
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

chat_forward_step:
    push rbx
    push rcx
    push rdx

    mov rax, 1                  ; Job 1: L1 paralelo
    call smp_dispatch
    mov rax, 2                  ; Job 2: L2 paralelo
    call smp_dispatch

    mov eax, [r15 + 0x02C0]
    xor rbx, rbx
    mov rcx, 1
.arg:
    mov edx, [r15 + 0x02C0 + rcx*4]
    cmp edx, eax
    jle .arg_n
    mov eax, edx
    mov rbx, rcx
.arg_n:
    inc rcx
    cmp rcx, 64
    jb .arg
    mov rax, rbx

    pop rdx
    pop rcx
    pop rbx
    ret

chat_backprop_step:
    push rbx
    push rcx
    push rdx
    push r12

    call chat_forward_step
    xor r12, r12
    cmp rax, rdi
    je .pred_ok
    mov r12, 1
.pred_ok:
    xor rcx, rcx
.dy_loop:
    mov eax, [r15 + 0x02C0 + rcx*4]
    cmp rcx, rdi
    je .dy_pos
    cmp eax, -16
    jle .dy_zero
    mov edx, -16
    sub edx, eax
    mov eax, edx
    cmp eax, -16
    jge .dy_st
    mov eax, -16
    jmp .dy_st
.dy_zero:
    xor eax, eax
    jmp .dy_st
.dy_pos:
    cmp eax, 18
    jge .dy_zero
    mov edx, 20
    sub edx, eax
    mov eax, edx
    mov r12, 1
    cmp eax, 24
    jle .dy_st
    mov eax, 24
.dy_st:
    mov [r15 + 0x01C0 + rcx*4], eax
    inc rcx
    cmp rcx, 64
    jb .dy_loop

    mov rax, 3                  ; Job 3: dH paralelo
    call smp_dispatch
    mov rax, 4                  ; Job 4: W2/B2 paralelo
    call smp_dispatch
    mov rax, 5                  ; Job 5: W1/B1 paralelo
    call smp_dispatch

    mov rax, r12
    pop r12
    pop rdx
    pop rcx
    pop rbx
    ret

chat_reply:
    push rbx
    push rcx
    push rdx
    push r8
    push rdi

    call tensor_guard
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov r8, rdx

    call chat_encode_prompt
    xor rcx, rcx
.gen_loop:
    call chat_load_state
    call chat_forward_step
    cmp rax, TOK_EOS
    je .gen_end
    cmp rax, 48
    jae .gen_end
    mov bl, [tok_to_ascii_tbl + rax]
    mov [rdi + rcx], bl
    call chat_push_tok
    inc rcx
    cmp rcx, 48
    jb .gen_loop
.gen_end:
    mov byte [rdi + rcx], 0
    mov [r15 + 0x18], rcx

    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, r8
    mov [r15 + 0x10], rdx

    pop rdi
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret

chat_train_one:
    push rbx
    push rsi
    push rdi
    push r9
    xor rax, rax
.ep:
    mov rsi, r12
    call chat_encode_prompt
    mov rsi, r13
    xor rbx, rbx
.tok:
    lodsb
    test al, al
    jz .eos
    call ascii_to_tok
    mov rdi, rax
    call chat_load_state
    call chat_backprop_step
    add rbx, rax
    mov rax, rdi
    call chat_push_tok
    jmp .tok
.eos:
    mov rdi, TOK_EOS
    call chat_load_state
    call chat_backprop_step
    add rbx, rax
    inc qword [r15 + 0x08]
    test rbx, rbx
    jz .converged
    dec r9
    jnz .ep
.converged:
    mov rax, rbx
    pop r9
    pop rdi
    pop rsi
    pop rbx
    ret

replay_upsert:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi

    mov rcx, [r15 + 0x70]
    xor rbx, rbx
.find_slot:
    cmp rbx, rcx
    jae .insert_new
    mov rdx, rbx
    shl rdx, 7
    lea rdi, [r15 + rdx + 0x2400]
    mov rsi, r12
.cmp_str:
    mov al, [rsi]
    cmp al, [rdi]
    jne .next_slot
    test al, al
    jz .write_slot
    inc rsi
    inc rdi
    jmp .cmp_str
.next_slot:
    inc rbx
    jmp .find_slot

.insert_new:
    mov rbx, [r15 + 0x78]
    cmp rcx, REPLAY_MAX
    jae .wrap_cur
    inc qword [r15 + 0x70]
.wrap_cur:
    mov rax, rbx
    inc rax
    cmp rax, REPLAY_MAX
    jb .cur_ok
    xor rax, rax
.cur_ok:
    mov [r15 + 0x78], rax

.write_slot:
    push rbx                    ; guardar índice de slot para K_mem
    mov rdx, rbx
    shl rdx, 7
    lea rdi, [r15 + rdx + 0x2400]
    mov rsi, r12
    mov rcx, 63
.cp_p:
    lodsb
    stosb
    test al, al
    jz .pad_p
    dec rcx
    jnz .cp_p
.pad_p:
    mov byte [rdi], 0

    lea rdi, [r15 + rdx + 0x2440]
    mov rsi, r13
    mov rcx, 63
.cp_r:
    lodsb
    stosb
    test al, al
    jz .pad_r
    dec rcx
    jnz .cp_r
.pad_r:
    mov byte [rdi], 0

    ; Guardar prototipo de prompt en K_mem[slot] (+0x0AC0) y su norma en K_norms[slot] (+0x08C0)
    pop rbx
    mov rsi, r12
    call chat_encode_words
    mov rdx, rbx
    shl rdx, 7
    lea rdi, [r15 + rdx + 0x0AC0]
    lea rsi, [r15 + 0x1AC0]     ; V[0] (o promedio si multi-palabra)
    mov rcx, 16
    cld
    rep movsq
    mov rsi, rdi
    sub rsi, 128
    mov rdi, rsi
    call vec64_dot
    mov [r15 + 0x08C0 + rbx*4], eax

    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

run_interleaved_replay:
    push rax
    push rbx
    push rcx
    push rdx
    push r9
    push r12
    push r13

    xor r10, r10
    mov rcx, [r15 + 0x70]
    test rcx, rcx
    jz .done
.round_loop:
    xor r10, r10
    mov rax, [r15 + 0x08]
    xor rdx, rdx
    div rcx
    xor rbx, rbx
.item_loop:
    cmp rbx, rcx
    jae .round_end
    mov rax, rdx
    shl rax, 7
    lea r12, [r15 + rax + 0x2400]
    lea r13, [r15 + rax + 0x2440]
    mov r9, 1
    push rdx
    call chat_train_one
    pop rdx
    add r10, rax
    inc rdx
    cmp rdx, rcx
    jb .idx_ok
    xor rdx, rdx
.idx_ok:
    inc rbx
    jmp .item_loop
.round_end:
    test r10, r10
    jz .done
    dec r11
    jnz .round_loop
.done:
    pop r13
    pop r12
    pop r9
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

chat_train_pair:
    push rax
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13

    call tensor_guard
    mov byte [grow_flag], 0
    mov byte [idle_settled], 0
    mov byte [idle_budget], IDLE_MAX_ROUNDS
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov r8, rdx

    mov r12, rsi
    mov r13, rdi
    call replay_upsert

    mov r9, 6
    call chat_train_one

    mov r11, 9
    call run_interleaved_replay
    test r10, r10
    jnz .not_settled
    mov qword [stagnation_cnt], 0
    mov byte [idle_settled], 1
    jmp .done_train

.not_settled:
    inc qword [stagnation_cnt]
    mov rcx, [r15 + 0x70]
    cmp rcx, 4
    jb .done_train
    cmp qword [stagnation_cnt], 3
    jb .done_train
    call neurogenesis_grow
    test al, al
    jz .done_train
    mov byte [grow_flag], 1
    mov r11, 8
    call run_interleaved_replay
    test r10, r10
    jnz .done_train
    mov byte [idle_settled], 1

.done_train:
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, r8
    mov [r15 + 0x10], rdx

    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

chat_idle_step:
    push r10
    push r11
    call tensor_guard
    cmp qword [r15 + 0x70], 0
    je .settled
    cmp byte [idle_budget], 0
    je .budget_done
    dec byte [idle_budget]
    mov r11, 1
    call run_interleaved_replay
    test r10, r10
    jz .settled
    cmp byte [idle_budget], 0
    je .budget_done
    xor al, al
    jmp .out
.budget_done:
    mov byte [idle_settled], 1
    mov al, 2
    jmp .out
.settled:
    mov byte [idle_settled], 1
    mov qword [stagnation_cnt], 0
    mov al, 1
.out:
    pop r11
    pop r10
    ret

str_panic_arena: db 10, "[PANIC] Invariante R15 / Arena v3.1 comprometida.", 10, 0