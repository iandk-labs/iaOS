; drivers/nigromante.asm - iaOS v6.0b Nigromante 67 (overlay)
; Fase1 Pareto/poda + Fase2 piel NX/SHA. En overlay por presupuesto
; kernel 32 KiB (libre v5.1b ~548 B legacy): el kernel llama por
; vectores 0x60198..0x601C0; imports kernel en imp_nig_* (net_stub).
[BITS 64]

PARETO_OFF      equ 0x62C8
MUT_OFF         equ 0x0980
DYN_OFFSET_N    equ 0x26800
PIEL_PT0        equ 0x1D000
PIEL_NX_BIT     equ 0x8000000000000000

imp_nig_smp_dispatch: dq 0
imp_nig_smp_exec:     dq 0
imp_nig_smp_online:   dq 0
imp_nig_smp_total:    dq 0
imp_nig_smp_min_h:    dq 0
imp_nig_force_par:    dq 0
imp_nig_force_ser:    dq 0
imp_nig_mut_stage:    dq 0
imp_nig_mut_dyn:      dq 0
imp_nig_piel_sealed:  dq 0
imp_nig_ia_nx:        dq 0
imp_nig_tramp_len:    dq 0
imp_nig_tensor_guard: dq 0
imp_nig_mut_ensure: dq 0
imp_nig_mut_eval: dq 0
imp_nig_mut_gen: dq 0
imp_nig_mut_snapshot: dq 0
imp_nig_mut_apply: dq 0
imp_nig_mut_restore: dq 0
imp_nig_mut_neg_add: dq 0
imp_nig_vga_i64: dq 0
imp_mut_exact: dq 0
imp_mut_fit: dq 0
imp_mut_base_exact: dq 0
imp_mut_base_fit: dq 0
imp_mut_tool: dq 0
imp_mut_hash: dq 0
imp_mut_last_delta: dq 0
imp_mut_last_fit: dq 0
imp_mut_base_cyc: dq 0
imp_mut_base_nnz: dq 0
imp_mut_nnz: dq 0
imp_mut_cyc: dq 0

piel_hash_vec:  times 32 db 0
piel_hash_idt:  times 32 db 0
piel_hash_trp:  times 32 db 0
piel_hash_ov2:  times 32 db 0   ; v6.1a overlay2 usado
piel_hash_tmp:  times 32 db 0
piel_idtr_tmp:  times 10 db 0

; ---- sensores: nnz determinista W1+W2 -> RAX (r15=arena) ----
mut_count_nnz:
    push rbx
    push rcx
    push rsi
    xor rbx, rbx
    mov rsi, [r15 + 0x40]
    imul rcx, [r15 + 0x20], 96
.w1:
    test rcx, rcx
    jz .do_w2
    cmp word [rsi], 0
    je .w1_z
    inc rbx
.w1_z:
    add rsi, 2
    dec rcx
    jmp .w1
.do_w2:
    mov rsi, [r15 + 0x50]
    mov rcx, [r15 + 0x20]
    shl rcx, 6
.w2:
    test rcx, rcx
    jz .out
    cmp word [rsi], 0
    je .w2_z
    inc rbx
.w2_z:
    add rsi, 2
    dec rcx
    jmp .w2
.out:
    mov rax, rbx
    pop rsi
    pop rcx
    pop rbx
    ret

; ---- poda/compactacion real H -> H/2 por energia (tool=6) ----
; Lee fuente intacta de mut_stage (snapshot). AL=1 compacto, 0 no.
; Falla ANTES de tocar nada si no cabe scratch energia+kept.
mut_shrink_half:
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
    mov r12, [r15 + 0x20]
    cmp r12, 128
    jb .fail
    mov r13, r12
    shr r13, 1
    mov rax, [rel imp_nig_mut_stage]
    mov r14, [rax]
    mov rax, [rel imp_nig_mut_dyn]
    add r14, [rax]
    add r14, 256                ; tras B2 del snapshot
    lea rax, [r14 + r12*4]
    add rax, r12
    mov rbx, r15
    add rbx, [r15 + 0x28]       ; usable sin DMA
    cmp rax, rbx
    ja .fail
    lea rbp, [r14 + r12*4]      ; kept[]
    mov rdi, rbp
    mov rcx, r12
    xor eax, eax
    cld
    rep stosb
    mov r8, [r15 + 0x40]
    sub r8, r15
    sub r8, DYN_OFFSET_N
    mov rax, [rel imp_nig_mut_stage]
    add r8, [rax]               ; src_W1 en stage
    mov r9, [r15 + 0x48]
    sub r9, r15
    sub r9, DYN_OFFSET_N
    add r9, [rax]               ; src_B1
    mov r10, [r15 + 0x50]
    sub r10, r15
    sub r10, DYN_OFFSET_N
    add r10, [rax]              ; src_W2
    xor rbx, rbx
.e_j:
    cmp rbx, r12
    jae .e_done
    xor r11d, r11d
    imul rsi, rbx, 192
    add rsi, r8
    xor rcx, rcx
.e_w1:
    movsx eax, word [rsi + rcx*2]
    cdq
    xor eax, edx
    sub eax, edx
    add r11d, eax
    inc rcx
    cmp rcx, 96
    jb .e_w1
    xor rcx, rcx
.e_w2:
    mov rax, rcx
    imul rax, r12
    shl rax, 1
    add rax, r10
    movsx eax, word [rax + rbx*2]
    cdq
    xor eax, edx
    sub eax, edx
    add r11d, eax
    inc rcx
    cmp rcx, 64
    jb .e_w2
    mov [r14 + rbx*4], r11d
    inc rbx
    jmp .e_j
.e_done:
    mov [r15 + 0x20], r13
    call qword [rel imp_arena_recalc]
    mov rcx, [r15 + 0x30]
    sub rcx, DYN_OFFSET_N
    shr rcx, 3
    lea rdi, [r15 + DYN_OFFSET_N]
    xor eax, eax
    cld
    rep stosq
    xor rbx, rbx
.sel_loop:
    cmp rbx, r13
    jae .ok
    mov r11, -1
    xor edx, edx
    xor rcx, rcx
.scan_j:
    cmp rcx, r12
    jae .got_best
    cmp byte [rbp + rcx], 0
    jne .scan_next
    cmp r11, -1
    je .take
    cmp [r14 + rcx*4], edx
    jbe .scan_next
.take:
    mov r11, rcx
    mov edx, [r14 + rcx*4]
.scan_next:
    inc rcx
    jmp .scan_j
.got_best:
    mov byte [rbp + r11], 1
    imul rsi, r11, 192
    add rsi, r8
    imul rdi, rbx, 192
    add rdi, [r15 + 0x40]
    mov rcx, 24
    rep movsq
    mov eax, [r9 + r11*4]
    mov rdi, [r15 + 0x48]
    mov [rdi + rbx*4], eax
    xor rcx, rcx
.cp_w2:
    mov rax, rcx
    imul rax, r12
    shl rax, 1
    add rax, r10
    mov dx, [rax + r11*2]
    mov rax, rcx
    imul rax, r13
    shl rax, 1
    add rax, [r15 + 0x50]
    mov [rax + rbx*2], dx
    inc rcx
    cmp rcx, 64
    jb .cp_w2
    inc rbx
    jmp .sel_loop
.ok:
    mov al, 1
    jmp .out
.fail:
    xor al, al
.out:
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
    ret

; ---- auto-umbral SMP: serie completa vs paralelo, min de 4 ----
; Ajuste vs pegado: serie via smp_dispatch+force_ser (rango entero),
; no smp_exec_slice suelto (con online>1 solo haria slice 0 parcial).
smp_calibrate:
    push rax
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    call qword [rel imp_nig_mut_ensure] ; v6.0b auditoria 1: bloque
                                ; Pareto inicializado (magic) antes
                                ; de escribir smp_min_h en el; si no,
                                ; mut_ensure lo ceraba despues y el
                                ; umbral calibrado se perdia
    mov rax, [rel imp_nig_smp_online]
    cmp qword [rax], 1
    jbe .out
    mov r9, -1
    mov rax, [rel imp_nig_force_ser]
    mov byte [rax], 1
    mov rcx, 4
.ser:
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov r8, rdx
    mov rax, 1
    call qword [rel imp_nig_smp_dispatch]
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, r8
    cmp rdx, r9
    jae .ser_n
    mov r9, rdx
.ser_n:
    dec rcx
    jnz .ser
    mov rax, [rel imp_nig_force_ser]
    mov byte [rax], 0
    mov rbx, -1
    mov rax, [rel imp_nig_force_par]
    mov byte [rax], 1
    mov rcx, 4
.par:
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov r8, rdx
    mov rax, 1
    call qword [rel imp_nig_smp_dispatch]
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, r8
    cmp rdx, rbx
    jae .par_n
    mov rbx, rdx
.par_n:
    dec rcx
    jnz .par
    mov rax, [rel imp_nig_force_par]
    mov byte [rax], 0
    mov rax, [r15 + 0x20]
    cmp rbx, r9
    jb .store
    shl rax, 1
    cmp rax, 8192
    jbe .store
    mov rax, 8192
.store:
    mov rcx, [rel imp_nig_smp_min_h]
    mov [rcx], rax
    mov [r15 + PARETO_OFF + 0x20], rax
.out:
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; ---- piel: NX real PT0 4 KiB + PDE>=2MiB ----
; Tras hw_probe/smp_init (EFER.NXE ya en BSP y APs). Exec solo
; trampolin 0x7000, kernel 0x8000..0xFFFF, overlay 0x60000..0x6FFFF.
piel_lock_pages:
    push rax
    push rcx
    push rdi
    mov rax, [rel imp_nig_ia_nx]
    cmp byte [rax], 1
    jne .out
    mov rdi, PIEL_PT0
    mov rax, PIEL_NX_BIT | 3
    xor ecx, ecx
.pt_fill:
    mov [rdi + rcx*8], rax
    add rax, 0x1000
    inc ecx
    cmp ecx, 512
    jb .pt_fill
    mov rax, ~PIEL_NX_BIT
    and [PIEL_PT0 + 7*8], rax
    mov ecx, 8
.exec_k:
    and [PIEL_PT0 + rcx*8], rax
    inc ecx
    cmp ecx, 16
    jb .exec_k
    mov ecx, 0x60
.exec_ov:
    and [PIEL_PT0 + rcx*8], rax
    inc ecx
    cmp ecx, 0x70
    jb .exec_ov
    mov ecx, 0x100              ; overlay2 0x100000..0x1FFFFF (1 MiB)
.exec_ov2:
    and [PIEL_PT0 + rcx*8], rax
    inc ecx
    cmp ecx, 0x200
    jb .exec_ov2
    mov qword [0x20000], PIEL_PT0 | 3
    mov rax, PIEL_NX_BIT
    mov rdi, 0x20008
    mov ecx, 32767
.nx_pde:
    or [rdi], rax
    add rdi, 8
    dec ecx
    jnz .nx_pde
    mov rax, cr3
    mov cr3, rax
.out:
    pop rdi
    pop rcx
    pop rax
    ret

; Sella SHA-256 zonas inmutables: cabecera overlay 0x60100..0x602DF
; (vectores + tabla de imports nigromante, 0x1E0 B), IDT, trampolin AP.
piel_boot_seal:
    push rax
    push rcx
    push rsi
    push rdi
    mov rsi, 0x60100
    mov rcx, 0x1E0   ; v6.0b auditoria 3: vectores + 33 imports
    lea rdi, [rel piel_hash_vec]
    call sha256_hash
    sidt [rel piel_idtr_tmp]
    movzx rcx, word [rel piel_idtr_tmp]
    inc rcx
    mov rsi, [rel piel_idtr_tmp + 2]
    lea rdi, [rel piel_hash_idt]
    call sha256_hash
    mov rsi, 0x7000
    mov rax, [rel imp_nig_tramp_len]
    mov rcx, [rax]
    lea rdi, [rel piel_hash_trp]
    call sha256_hash
    ; v6.1a: sellar TODO el overlay2 usado (codigo+raices), no solo
    ; la cabecera de 0x40 que proponia la salchicha. imp sha ya
    ; rellenado por net_init (antes del sello) e inmutable despues.
    mov rsi, 0x100000
    mov rcx, [0x100030]
    cmp rcx, 0x40
    jb .ov2_bad
    cmp rcx, 1048576
    ja .ov2_bad
    lea rdi, [rel piel_hash_ov2]
    call sha256_hash
    jmp .ov2_ok
.ov2_bad:
    lea rdi, [rel piel_hash_ov2]
    xor eax, eax
    mov [rdi], rax
    mov [rdi + 8], rax
    mov [rdi + 16], rax
    mov [rdi + 24], rax
.ov2_ok:
    mov rax, [rel imp_nig_piel_sealed]
    mov byte [rax], 1
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

piel_guard:
    push rax
    push rcx
    push rsi
    push rdi
    mov rax, [rel imp_nig_piel_sealed]
    cmp byte [rax], 1
    jne .ok
    mov rsi, 0x60100
    mov rcx, 0x1E0   ; v6.0b auditoria 3: vectores + 33 imports
    lea rdi, [rel piel_hash_tmp]
    call sha256_hash
    lea rsi, [rel piel_hash_tmp]
    lea rdi, [rel piel_hash_vec]
    call .eq32
    test al, al
    jz .tamper
    sidt [rel piel_idtr_tmp]
    movzx rcx, word [rel piel_idtr_tmp]
    inc rcx
    mov rsi, [rel piel_idtr_tmp + 2]
    lea rdi, [rel piel_hash_tmp]
    call sha256_hash
    lea rsi, [rel piel_hash_tmp]
    lea rdi, [rel piel_hash_idt]
    call .eq32
    test al, al
    jz .tamper
    mov rax, [rel imp_nig_smp_total]
    cmp qword [rax], 1
    jbe .ov2_chk
    mov rsi, 0x7000
    mov rax, [rel imp_nig_tramp_len]
    mov rcx, [rax]
    lea rdi, [rel piel_hash_tmp]
    call sha256_hash
    lea rsi, [rel piel_hash_tmp]
    lea rdi, [rel piel_hash_trp]
    call .eq32
    test al, al
    jz .tamper
.ov2_chk:
    mov rsi, 0x100000
    mov rcx, [0x100030]
    cmp rcx, 0x40
    jb .tamper
    cmp rcx, 1048576
    ja .tamper
    lea rdi, [rel piel_hash_tmp]
    call sha256_hash
    lea rsi, [rel piel_hash_tmp]
    lea rdi, [rel piel_hash_ov2]
    call .eq32
    test al, al
    jz .tamper
.ok:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret
.eq32:
    mov rcx, 4
.el:
    mov rax, [rsi]
    cmp rax, [rdi]
    jne .no
    add rsi, 8
    add rdi, 8
    dec rcx
    jnz .el
    mov al, 1
    ret
.no:
    xor al, al
    ret
.tamper:
    cli
    mov rax, [rel imp_vga_attr]
    mov byte [rax], 0x4F
    lea rsi, [rel str_piel_fail]
    call qword [rel imp_vga_print]
.halt:
    hlt
    jmp .halt

str_piel_fail: db 10, "[PIEL] INTEGRIDAD ROTA", 10, 0

; ---- tribunal Pareto + status (overlay por presupuesto) ----
; Un ciclo Pareto v6. AL: 0 sin ciclo, 1 incorporada, 2 desechada.
; Ajuste vs pegado: base y candidata min de 2 pasadas (simetrico,
; sin sesgo cache caliente de la candidata ni min solo en ella).
mut_cycle:
    push rbx
    push rcx
    push rdx
    call qword [rel imp_nig_tensor_guard]
    call qword [rel imp_nig_mut_ensure]
    call qword [0x1000B0]       ; v8 Tier3 cache warm si adoptado
    cmp qword [r15 + 0x70], 0
    je .none
    cmp qword [r15 + PARETO_OFF + 0x30], 0
    je .cd_ok
    dec qword [r15 + PARETO_OFF + 0x30]
.cd_ok:
    call qword [rel imp_nig_mut_eval]
    mov rax, [rel imp_mut_exact]
    mov rax, [rax]              ; rc1c no-regresion: base
                                ; puede ser < replay (10/12)
    mov rbx, [rel imp_mut_cyc]
    mov rbx, [rbx]
    call qword [rel imp_nig_mut_eval]               ; 2a muestra base (min)
    mov rax, [rel imp_mut_cyc]
    cmp qword [rax], rbx
    jae .base_cyc_ok
    mov rbx, [rel imp_mut_cyc]
    mov rbx, [rbx]
.base_cyc_ok:
    mov rcx, [rel imp_mut_base_cyc]
    mov [rcx], rbx
    mov rax, [rel imp_mut_exact]
    mov rax, [rax]
    mov rcx, [rel imp_mut_base_exact]
    mov [rcx], rax
    mov rax, [rel imp_mut_fit]
    mov rax, [rax]
    mov rcx, [rel imp_mut_base_fit]
    mov [rcx], rax
    call mut_count_nnz
    mov rcx, [rel imp_mut_base_nnz]
    mov [rcx], rax
    mov [r15 + PARETO_OFF + 0x08], rax
    call qword [rel imp_nig_mut_gen]
    test al, al
    jz .none
    call qword [rel imp_nig_mut_snapshot]
    test al, al
    jz .none
    mov rax, [rel imp_mut_tool]
    cmp qword [rax], 6
    jne .do_apply
    call mut_shrink_half
    test al, al
    jnz .do_eval
    mov qword [r15 + PARETO_OFF + 0x30], 64 ; no cabe: histeresis,
    jmp .none                   ; sin tocar nada (falla previa)
.do_apply:
    call qword [rel imp_nig_mut_apply]
.do_eval:
    call qword [rel imp_nig_mut_eval]
    mov rbx, [rel imp_mut_cyc]
    mov rbx, [rbx]
    mov rax, [rel imp_mut_exact]
    mov rax, [rax]
    mov rcx, [rel imp_mut_base_exact]
    cmp rax, [rcx]              ; doble muestra si no regresa
    jb .eval2
    call qword [rel imp_nig_mut_eval]               ; 2a muestra candidata
    mov rax, [rel imp_mut_cyc]
    cmp qword [rax], rbx
    jae .eval2
    mov rbx, [rel imp_mut_cyc]
    mov rbx, [rbx]
.eval2:
    mov rcx, [rel imp_mut_cyc]
    mov [rcx], rbx
    call mut_count_nnz
    mov rcx, [rel imp_mut_nnz]
    mov [rcx], rax
    inc qword [r15 + MUT_OFF + 0x08]
    mov rax, [rel imp_mut_fit]
    mov rax, [rax]
    mov rcx, [rel imp_mut_base_fit]
    sub rax, [rcx]
    mov rcx, [rel imp_mut_last_delta]
    mov [rcx], rax
    mov rax, [rel imp_mut_fit]
    mov rax, [rax]
    mov rcx, [rel imp_mut_last_fit]
    mov [rcx], rax
    mov rax, [rel imp_mut_exact]
    mov rax, [rax] ; rc1c suelo no-regresion exact>=base
    mov rcx, [rel imp_mut_base_exact]
    cmp rax, [rcx]
    jb .desecho_rompe
    mov rax, [rel imp_mut_last_delta]
    cmp qword [rax], 0
    jle .chk_pareto
    mov rcx, [rel imp_mut_base_cyc]
    mov rcx, [rcx]
    mov rdx, rcx
    shr rdx, 4
    add rcx, rdx
    mov rax, [rel imp_mut_cyc]
    cmp [rax], rcx
    jbe .incorp_std
.chk_pareto:
    mov rax, [rel imp_mut_last_delta]
    cmp qword [rax], 0
    jl .desecho_empate
    mov rax, [rel imp_mut_nnz]
    mov rax, [rax]
    mov rcx, [rel imp_mut_base_nnz]
    cmp rax, [rcx]
    jb .incorp_pareto
    ja .desecho_empate          ; via C aceleracion >3.1%
    mov rcx, [rel imp_mut_base_cyc]
    mov rcx, [rcx]
    mov rdx, rcx
    shr rdx, 5
    mov rax, [rel imp_mut_cyc]
    mov rax, [rax]
    add rax, rdx
    cmp rax, rcx
    jb .incorp_pareto
    jmp .desecho_empate
.incorp_std:
    inc qword [r15 + MUT_OFF + 0x10]
    jmp .incorp_meta
.incorp_pareto:
    inc qword [r15 + MUT_OFF + 0x10]
    inc qword [r15 + PARETO_OFF + 0x28]
    mov rax, [rel imp_mut_tool]
    cmp qword [rax], 6
    jne .incorp_meta
    inc qword [r15 + PARETO_OFF + 0x18]
    mov qword [r15 + PARETO_OFF + 0x30], 32
.incorp_meta:
    mov rax, [rel imp_mut_nnz]
    mov rax, [rax]
    mov [r15 + PARETO_OFF + 0x08], rax
    mov rax, [rel imp_mut_cyc]
    mov rax, [rax]
    mov [r15 + PARETO_OFF + 0x10], rax
    mov al, 1
    jmp .out
.desecho_rompe:
    mov rdx, 1
    jmp .desecho
.desecho_empate:
    mov rdx, 2
.desecho:
    mov rax, [rel imp_mut_tool]
    cmp qword [rax], 6
    jne .desecho_go
    mov qword [r15 + PARETO_OFF + 0x30], 64
.desecho_go:
    shl rdx, 8
    mov rax, [rel imp_mut_tool]
    or rdx, [rax]
    mov rax, [rel imp_mut_last_delta]
    mov rax, [rax]
    shl rax, 16
    or rdx, rax
    call qword [rel imp_nig_mut_restore]
    inc qword [r15 + MUT_OFF + 0x18]
    mov rax, [rel imp_mut_hash]
    mov rax, [rax]
    call qword [rel imp_nig_mut_neg_add]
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
    call qword [rel imp_nig_mut_ensure]
    mov rax, [rel imp_vga_attr]
    mov byte [rax], 0x0D
    lea rsi, [rel str_mut_hdr]
    call qword [rel imp_vga_print]
    mov rax, [r15 + MUT_OFF + 0x08]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_inc]
    call qword [rel imp_vga_print]
    mov rax, [r15 + MUT_OFF + 0x10]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_des]
    call qword [rel imp_vga_print]
    mov rax, [r15 + MUT_OFF + 0x18]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_neg]
    call qword [rel imp_vga_print]
    mov rax, [r15 + MUT_OFF + 0x28]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_tool]
    call qword [rel imp_vga_print]
    mov rax, [rel imp_mut_tool]
    mov rax, [rax]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_delta]
    call qword [rel imp_vga_print]
    mov rax, [rel imp_mut_last_delta]
    mov rax, [rax]
    call qword [rel imp_nig_vga_i64]
    lea rsi, [rel str_mut_fit]
    call qword [rel imp_vga_print]
    mov rax, [rel imp_mut_last_fit]
    mov rax, [rax]
    call qword [rel imp_nig_vga_i64]
    lea rsi, [rel str_mut_nnz]
    call qword [rel imp_vga_print]
    mov rax, [r15 + PARETO_OFF + 0x08]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_cyc]
    call qword [rel imp_vga_print]
    mov rax, [r15 + PARETO_OFF + 0x10]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_shr]
    call qword [rel imp_vga_print]
    mov rax, [r15 + PARETO_OFF + 0x18]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_mut_par]
    call qword [rel imp_vga_print]
    mov rax, [r15 + PARETO_OFF + 0x28]
    call qword [rel imp_vga_print_dec]
    mov al, 10
    call qword [rel imp_vga_putchar]
    pop rsi
    pop rax
    ret

str_mut_hdr:   db "[MUT] intentos=", 0
str_mut_inc:   db " incorp=", 0
str_mut_des:   db " desecho=", 0
str_mut_neg:   db " neg=", 0
str_mut_tool:  db " tool=", 0
str_mut_delta: db " delta=", 0
str_mut_fit:   db " fit=", 0
str_mut_nnz:   db " nnz=", 0
str_mut_cyc:   db " cyc=", 0
str_mut_shr:   db " shr=", 0
str_mut_par:   db " par=", 0

; ---- v7 Tier2: /tier2 status + tribunal Pareto INT8 ----
; Base int16 SMP vs candidata INT8 AVX2 (sombra en Arena alta).
; Suelo rc1c: exactos >= base (no-regresion) y fit no peor.
; si >3.1% mas rapida (via C) o fit mejor con ciclos <=+6.25%
; (via A), como el tribunal de mutacion. Sin AVX2/reserva/replay
; solo informa. El flag vivo es [r15+0xAB3] (0 off / 1 adoptado):
; entrenar, mutar o recalcular layout lo apaga (v7.0b: pesos
; nuevos, tribunal nuevo); nunca se usa sombra vieja ni se
; recuantiza sin juzgar.
t2_cmd:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    call qword [0x100090]       ; t2_status (sin rebuild: sesion vive)
    test rax, rax
    jz .sin_reserva
    mov r14, rax                ; cabecera Tier2
    cmp qword [r15 + 0x70], 0
    je .print
    cmp byte [r15 + 0xAB4], 'A'
    jne .print
    ; --- base int16, min de 2 ---
    mov byte [r15 + 0xAB3], 0
    call qword [rel imp_nig_mut_eval]
    mov rax, [rel imp_mut_exact]
    mov rax, [rax]
    mov [r14 + 88], rax
    mov rax, [rel imp_mut_fit]
    mov rax, [rax]
    mov [r14 + 104], rax
    mov rax, [rel imp_mut_cyc]
    mov r12, [rax]
    call qword [rel imp_nig_mut_eval]
    mov rax, [rel imp_mut_cyc]
    cmp [rax], r12
    jae .base_cyc
    mov r12, [rax]
.base_cyc:
    mov [r14 + 72], r12
    ; --- candidata INT8 ---
    call qword [0x100058]       ; t2_quantize
    test al, al
    jz .print
    mov byte [r15 + 0xAB3], 1
    call qword [rel imp_nig_mut_eval]
    mov rax, [rel imp_mut_exact]
    mov rax, [rax]
    mov [r14 + 96], rax
    mov rax, [rel imp_mut_fit]
    mov rax, [rax]
    mov [r14 + 112], rax
    mov rax, [rel imp_mut_cyc]
    mov r13, [rax]
    call qword [rel imp_nig_mut_eval]
    mov rax, [rel imp_mut_cyc]
    cmp [rax], r13
    jae .cand_cyc
    mov r13, [rax]
.cand_cyc:
    mov [r14 + 80], r13
    ; --- tribunal ---
    mov rax, [r14 + 96]
    cmp rax, [r14 + 88]         ; rc1c no-regresion vs base
    jb .desecho
    mov rax, [r14 + 112]
    cmp rax, [r14 + 104]
    jl .desecho                 ; fit peor: fuera
    ; via C: cand*32 < base*31
    mov rax, r13
    shl rax, 5
    mov rcx, r12
    shl rcx, 5
    sub rcx, r12
    cmp rax, rcx
    jb .incorpora
    ; via A: fit mejor y cand <= base + base/16
    mov rax, [r14 + 112]
    cmp rax, [r14 + 104]
    jle .desecho
    mov rax, r12
    shr rax, 4
    add rax, r12
    cmp r13, rax
    ja .desecho
.incorpora:
    mov byte [r15 + 0xAB3], 1
    mov qword [r14 + 64], 1
    jmp .print
.desecho:
    mov byte [r15 + 0xAB3], 0
    mov qword [r14 + 64], 2
    jmp .print
.sin_reserva:
    mov rax, [rel imp_vga_attr]
    mov byte [rax], 0x0D
    lea rsi, [rel str_t2_sin]
    call qword [rel imp_vga_print]
    jmp .out
.print:
    mov rax, [rel imp_vga_attr]
    mov byte [rax], 0x0D
    lea rsi, [rel str_t2_hdr]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 8]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_hit]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 24]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_miss]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 32]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_self]
    call qword [rel imp_vga_print]
    movzx eax, byte [rel t2_self_ok]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_int8]
    call qword [rel imp_vga_print]
    cmp byte [r15 + 0xAB3], 1   ; vivo manda sobre cabecera vieja
    je .st_ad
    mov rax, [r14 + 64]
    cmp rax, 2
    je .st_des
    lea rsi, [rel str_t2_off]
    jmp .st_print
.st_ad:
    lea rsi, [rel str_t2_ad]
    jmp .st_print
.st_des:
    lea rsi, [rel str_t2_des]
.st_print:
    call qword [rel imp_vga_print]
    lea rsi, [rel str_t2_cyc]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 72]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_flecha]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 80]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_exact]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 96]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_barra]
    call qword [rel imp_vga_print]
    mov rax, [r15 + 0x70]
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_fit]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 104]
    call qword [rel imp_nig_vga_i64]
    lea rsi, [rel str_t2_flecha]
    call qword [rel imp_vga_print]
    mov rax, [r14 + 112]
    call qword [rel imp_nig_vga_i64]
    ; Pareto multicapa: nnz W1 y W2 por separado
    lea rsi, [rel str_t2_nnz1]
    call qword [rel imp_vga_print]
    mov rsi, [r15 + 0x40]
    mov rcx, [r15 + 0x20]
    imul rcx, 96
    call t2_count_nnz
    call qword [rel imp_vga_print_dec]
    lea rsi, [rel str_t2_nnz2]
    call qword [rel imp_vga_print]
    mov rsi, [r15 + 0x50]
    mov rcx, [r15 + 0x20]
    shl rcx, 6
    call t2_count_nnz
    call qword [rel imp_vga_print_dec]
    mov al, 10
    call qword [rel imp_vga_putchar]
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

str_t2_sin:   db "[T2] sin reserva (Arena <96MiB)", 10, 0
str_t2_hdr:   db "[T2] epi=", 0
str_t2_hit:   db "/32768 hit=", 0
str_t2_miss:  db " miss=", 0
str_t2_self:  db " self=", 0
str_t2_int8:  db " int8=", 0
str_t2_off:   db "off", 0
str_t2_ad:    db "adoptado", 0
str_t2_des:   db "desecho", 0
str_t2_cyc:   db " cyc=", 0
str_t2_flecha: db "->", 0
str_t2_exact: db " exact=", 0
str_t2_barra: db "/", 0
str_t2_fit:   db " fit=", 0
str_t2_nnz1:  db " nnz1=", 0
str_t2_nnz2:  db " nnz2=", 0
; RSI=pesos i16 RCX=n -> RAX nnz (Pareto por capa)
t2_count_nnz:
    push rcx
    push rsi
    xor eax, eax
.loop:
    test rcx, rcx
    jz .done
    cmp word [rsi], 0
    je .next
    inc rax
.next:
    add rsi, 2
    dec rcx
    jmp .loop
.done:
    pop rsi
    pop rcx
    ret
