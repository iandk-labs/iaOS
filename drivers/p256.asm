; drivers/p256.asm - NIST P-256 ECDSA verify (LE 4x qword interno, BE 32 B ABI)
; p256_verify_ecdsa: rsi=hash32(BE), rdi=pub64(X||Y BE), rdx=sig64(r||s BE) -> al=1/0
[BITS 64]

p256_p:  dq 0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001
p256_n:  dq 0xF3B9CAC2FC632551, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000
p256_n2: dq 0xF3B9CAC2FC63254F, 0xBCE6FAADA7179E84, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF00000000
p256_p2: dq 0xFFFFFFFFFFFFFFFD, 0x00000000FFFFFFFF, 0x0000000000000000, 0xFFFFFFFF00000001
p256_b:  dq 0x3BCE3C3E27D2604B, 0x651D06B0CC53B0F6, 0xB3EBBD55769886BC, 0x5AC635D8AA3A93E7
p256_gx: dq 0xF4A13945D898C296, 0x77037D812DEB33A0, 0xF8BCE6E563A440F2, 0x6B17D1F2E12C4247
p256_gy: dq 0xCBB6406837BF51F5, 0x2BCE33576B315ECE, 0x8EE7EB4A7C0F9E16, 0x4FE342E2FE1A7F9B

; rsi=src32(BE), rdi=dst32(LE)
p256_be_to_le:
    push rax
    push rcx
    push r8
    xor ecx, ecx
.l:
    mov al, [rsi + rcx]
    lea r8, [rdi + 31]          ; v6.1a: [rdi+31-rcx] no ensambla
    sub r8, rcx
    mov [r8], al
    inc ecx
    cmp ecx, 32
    jb .l
    pop r8
    pop rcx
    pop rax
    ret

; rsi=a, rdi=b -> CF=1 si a<b, ZF=1 si a==b (sin signo, 4 qwords LE)
fe_cmp:
    push rax
    mov rax, [rsi + 24]
    cmp rax, [rdi + 24]
    jne .out
    mov rax, [rsi + 16]
    cmp rax, [rdi + 16]
    jne .out
    mov rax, [rsi + 8]
    cmp rax, [rdi + 8]
    jne .out
    mov rax, [rsi]
    cmp rax, [rdi]
.out:
    pop rax
    ret

; rsi=a -> ZF=1 si a==0
fe_is_zero:
    push rax
    mov rax, [rsi]
    or rax, [rsi + 8]
    or rax, [rsi + 16]
    or rax, [rsi + 24]
    pop rax
    ret

; rdi=dst, rsi=src (32 B)
fe_copy:
    push rax
    mov rax, [rsi]
    mov [rdi], rax
    mov rax, [rsi + 8]
    mov [rdi + 8], rax
    mov rax, [rsi + 16]
    mov [rdi + 16], rax
    mov rax, [rsi + 24]
    mov [rdi + 24], rax
    pop rax
    ret

; rdi=dst
fe_zero:
    xor eax, eax
    mov [rdi], rax
    mov [rdi + 8], rax
    mov [rdi + 16], rax
    mov [rdi + 24], rax
    ret

; rdi=out, rsi=a, rdx=b, r8=mod (out puede solapar a o b)
fe_add:
    push rax
    push rcx
    push r9
    push r10
    push r11
    mov rax, [rsi]
    add rax, [rdx]
    mov r9, [rsi + 8]
    adc r9, [rdx + 8]
    mov r10, [rsi + 16]
    adc r10, [rdx + 16]
    mov r11, [rsi + 24]
    adc r11, [rdx + 24]
    setc cl
    mov [rdi], rax
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    test cl, cl
    jnz .sub
    push rsi
    mov rsi, rdi
    push rdi
    mov rdi, r8
    call fe_cmp
    pop rdi
    pop rsi
    jb .done
.sub:
    mov rax, [rdi]
    sub rax, [r8]
    mov [rdi], rax
    mov rax, [rdi + 8]
    sbb rax, [r8 + 8]
    mov [rdi + 8], rax
    mov rax, [rdi + 16]
    sbb rax, [r8 + 16]
    mov [rdi + 16], rax
    mov rax, [rdi + 24]
    sbb rax, [r8 + 24]
    mov [rdi + 24], rax
.done:
    pop r11
    pop r10
    pop r9
    pop rcx
    pop rax
    ret

; rdi=out, rsi=a, rdx=b, r8=mod
fe_sub:
    push rax
    push rcx
    push r9
    push r10
    push r11
    mov rax, [rsi]
    sub rax, [rdx]
    mov r9, [rsi + 8]
    sbb r9, [rdx + 8]
    mov r10, [rsi + 16]
    sbb r10, [rdx + 16]
    mov r11, [rsi + 24]
    sbb r11, [rdx + 24]
    setc cl
    mov [rdi], rax
    mov [rdi + 8], r9
    mov [rdi + 16], r10
    mov [rdi + 24], r11
    test cl, cl
    jz .done
    mov rax, [rdi]
    add rax, [r8]
    mov [rdi], rax
    mov rax, [rdi + 8]
    adc rax, [r8 + 8]
    mov [rdi + 8], rax
    mov rax, [rdi + 16]
    adc rax, [r8 + 16]
    mov [rdi + 16], rax
    mov rax, [rdi + 24]
    adc rax, [r8 + 24]
    mov [rdi + 24], rax
.done:
    pop r11
    pop r10
    pop r9
    pop rcx
    pop rax
    ret

; rdi=out, rsi=a, rdx=b, r8=mod (seguro aunque out==a o out==b)
fe_mul:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    sub rsp, 96                 ; +0: r, +32: a_cp, +64: b_cp
    mov rbx, rdi
    lea rdi, [rsp + 32]
    call fe_copy
    lea rdi, [rsp + 64]
    mov rsi, rdx
    call fe_copy
    lea rdi, [rsp]
    call fe_zero
    mov ecx, 255
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe_add
    mov eax, ecx
    shr eax, 6
    mov rsi, [rsp + 64 + rax*8]
    bt rsi, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp + 32]
    call fe_add
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe_copy
    add rsp, 96
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; rdi=out, rsi=a, rdx=exp(m-2), r8=mod
fe_pow:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    sub rsp, 96                 ; +0: r, +32: a_cp, +64: e_cp
    mov rbx, rdi
    lea rdi, [rsp + 32]
    call fe_copy
    lea rdi, [rsp + 64]
    mov rsi, rdx
    call fe_copy
    lea rdi, [rsp]
    call fe_zero
    mov qword [rsp], 1
    mov ecx, 255
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe_mul
    mov eax, ecx
    shr eax, 6
    mov rsi, [rsp + 64 + rax*8]
    bt rsi, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp + 32]
    call fe_mul
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe_copy
    add rsp, 96
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Punto Jacobiano = 96 B: +0 X, +32 Y, +64 Z
; pt_dbl: rdi=out, rsi=P (a=-3 mod p)
pt_dbl:
    push rbx
    push r12
    push r8
    sub rsp, 224                ; +0:X +32:Y +64:Z +96:T1 +128:T2 +160:M +192:S
    mov rbx, rdi
    lea r8, [rel p256_p]
    lea rdi, [rsp]
    call fe_copy
    lea rdi, [rsp + 32]
    add rsi, 32
    call fe_copy
    lea rdi, [rsp + 64]
    add rsi, 32
    call fe_copy
    lea rsi, [rsp + 64]
    call fe_is_zero
    jz .inf
    lea rsi, [rsp + 32]
    call fe_is_zero
    jz .inf
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 64]
    lea rdx, [rsp + 64]
    call fe_mul
    lea rdi, [rsp + 128]
    lea rsi, [rsp]
    lea rdx, [rsp + 96]
    call fe_sub
    lea rdi, [rsp + 160]
    lea rsi, [rsp]
    lea rdx, [rsp + 96]
    call fe_add
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 160]
    call fe_add
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 160]
    call fe_add
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 32]
    lea rdx, [rsp + 32]
    call fe_mul
    lea rdi, [rsp + 192]
    lea rsi, [rsp]
    lea rdx, [rsp + 96]
    call fe_mul
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe_add
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe_add
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rbx]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe_add
    lea rdi, [rbx]
    lea rsi, [rsp + 128]
    mov rdx, rbx
    call fe_sub
    lea rdi, [rbx + 64]
    lea rsi, [rsp + 32]
    lea rdx, [rsp + 64]
    call fe_mul
    lea rdi, [rbx + 64]
    lea rsi, [rbx + 64]
    lea rdx, [rbx + 64]
    call fe_add
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 96]
    call fe_mul
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 128]
    call fe_add
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 128]
    call fe_add
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 128]
    call fe_add
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 192]
    mov rdx, rbx
    call fe_sub
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 96]
    call fe_mul
    lea rdi, [rbx + 32]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 128]
    call fe_sub
    jmp .out
.inf:
    mov rdi, rbx
    call fe_zero
    lea rdi, [rbx + 32]
    call fe_zero
    mov qword [rbx + 32], 1
    lea rdi, [rbx + 64]
    call fe_zero
.out:
    add rsp, 224
    pop r8
    pop r12
    pop rbx
    ret

; pt_add: rdi=out, rsi=P, rdx=Q (maneja O, P==Q, P==-Q)
pt_add:
    push rbx
    push r12
    push r13
    push r8
    sub rsp, 448
    mov rbx, rdi
    lea r8, [rel p256_p]
    mov r12, rdx
    lea rdi, [rsp]
    call fe_copy
    lea rdi, [rsp + 32]
    add rsi, 32
    call fe_copy
    lea rdi, [rsp + 64]
    add rsi, 32
    call fe_copy
    mov rsi, r12
    lea rdi, [rsp + 96]
    call fe_copy
    lea rdi, [rsp + 128]
    add rsi, 32
    call fe_copy
    lea rdi, [rsp + 160]
    add rsi, 32
    call fe_copy
    lea rsi, [rsp + 64]
    call fe_is_zero
    jz .ret_q
    lea rsi, [rsp + 160]
    call fe_is_zero
    jz .ret_p
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 64]
    lea rdx, [rsp + 64]
    call fe_mul
    lea rdi, [rsp + 224]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rsp + 256]
    lea rsi, [rsp]
    lea rdx, [rsp + 224]
    call fe_mul
    lea rdi, [rsp + 288]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 192]
    call fe_mul
    lea rdi, [rsp + 320]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 224]
    call fe_mul
    lea rdi, [rsp + 320]
    lea rsi, [rsp + 32]
    lea rdx, [rsp + 320]
    call fe_mul
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 64]
    lea rdx, [rsp + 192]
    call fe_mul
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 352]
    call fe_mul
    lea rsi, [rsp + 256]
    lea rdi, [rsp + 288]
    call fe_cmp
    jne .diff
    lea rsi, [rsp + 320]
    lea rdi, [rsp + 352]
    call fe_cmp
    jne .inf
    mov rdi, rbx
    lea rsi, [rsp]
    call pt_dbl
    jmp .out
.diff:
    lea rdi, [rsp + 384]
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 256]
    call fe_sub
    lea rdi, [rsp + 416]
    lea rsi, [rsp + 352]
    lea rdx, [rsp + 320]
    call fe_sub
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 384]
    lea rdx, [rsp + 384]
    call fe_mul
    lea rdi, [rsp + 224]
    lea rsi, [rsp + 384]
    lea rdx, [rsp + 192]
    call fe_mul
    lea rdi, [rsp + 288]
    lea rsi, [rsp + 256]
    lea rdx, [rsp + 192]
    call fe_mul
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 416]
    lea rdx, [rsp + 416]
    call fe_mul
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 352]
    lea rdx, [rsp + 224]
    call fe_sub
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 288]
    call fe_add
    lea rdi, [rbx]
    lea rsi, [rsp + 352]
    lea rdx, [rsp + 192]
    call fe_sub
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 288]
    mov rdx, rbx
    call fe_sub
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 416]
    lea rdx, [rsp + 352]
    call fe_mul
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 320]
    lea rdx, [rsp + 224]
    call fe_mul
    lea rdi, [rbx + 32]
    lea rsi, [rsp + 352]
    lea rdx, [rsp + 192]
    call fe_sub
    lea rdi, [rbx + 64]
    lea rsi, [rsp + 64]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rbx + 64]
    lea rsi, [rbx + 64]
    lea rdx, [rsp + 384]
    call fe_mul
    jmp .out
.ret_q:
    mov rdi, rbx
    lea rsi, [rsp + 96]
    call fe_copy
    lea rdi, [rbx + 32]
    lea rsi, [rsp + 128]
    call fe_copy
    lea rdi, [rbx + 64]
    lea rsi, [rsp + 160]
    call fe_copy
    jmp .out
.ret_p:
    mov rdi, rbx
    lea rsi, [rsp]
    call fe_copy
    lea rdi, [rbx + 32]
    lea rsi, [rsp + 32]
    call fe_copy
    lea rdi, [rbx + 64]
    lea rsi, [rsp + 64]
    call fe_copy
    jmp .out
.inf:
    mov rdi, rbx
    call fe_zero
    lea rdi, [rbx + 32]
    call fe_zero
    mov qword [rbx + 32], 1
    lea rdi, [rbx + 64]
    call fe_zero
.out:
    add rsp, 448
    pop r8
    pop r13
    pop r12
    pop rbx
    ret

; pt_mul: rdi=out(96), rsi=k(32), rdx=P(96)
pt_mul:
    push rbx
    push rcx
    push r12
    push r13
    sub rsp, 128
    mov rbx, rdi
    mov r12, rdx
    lea rdi, [rsp + 96]
    call fe_copy
    lea rdi, [rsp]
    call fe_zero
    lea rdi, [rsp + 32]
    call fe_zero
    mov qword [rsp + 32], 1
    lea rdi, [rsp + 64]
    call fe_zero
    mov ecx, 255
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    call pt_dbl
    mov eax, ecx
    shr eax, 6
    mov r13, [rsp + 96 + rax*8]
    bt r13, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    mov rdx, r12
    call pt_add
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe_copy
    lea rdi, [rbx + 32]
    lea rsi, [rsp + 32]
    call fe_copy
    lea rdi, [rbx + 64]
    lea rsi, [rsp + 64]
    call fe_copy
    add rsp, 128
    pop r13
    pop r12
    pop rcx
    pop rbx
    ret

; rsi=Qx(LE), rdi=Qy(LE) -> al=1 si en curva y^2 = x^3 - 3x + b (mod p)
p256_on_curve:
    push rbx
    push r8
    sub rsp, 160
    lea r8, [rel p256_p]
    push rdi
    lea rdi, [rsp + 8]
    call fe_copy
    pop rsi
    lea rdi, [rsp + 32]
    call fe_copy
    lea rsi, [rsp]
    mov rdi, r8
    call fe_cmp
    jae .no
    lea rsi, [rsp + 32]
    mov rdi, r8
    call fe_cmp
    jae .no
    lea rdi, [rsp + 64]
    lea rsi, [rsp + 32]
    lea rdx, [rsp + 32]
    call fe_mul
    lea rdi, [rsp + 96]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe_mul
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 96]
    lea rdx, [rsp]
    call fe_mul
    lea rdi, [rsp + 96]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe_add
    lea rdi, [rsp + 96]
    lea rsi, [rsp + 96]
    lea rdx, [rsp]
    call fe_add
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 128]
    lea rdx, [rsp + 96]
    call fe_sub
    lea rdi, [rsp + 128]
    lea rsi, [rsp + 128]
    lea rdx, [rel p256_b]
    call fe_add
    lea rsi, [rsp + 64]
    lea rdi, [rsp + 128]
    call fe_cmp
    sete al
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 160
    pop r8
    pop rbx
    ret

; p256_verify_ecdsa: rsi=hash32(BE), rdi=pub64(X||Y BE), rdx=sig64(r||s BE) -> al=1/0
p256_verify_ecdsa:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 640
    mov r12, rdi
    mov r13, rdx
    lea rdi, [rsp + 0]
    call p256_be_to_le
    mov rsi, r12
    lea rdi, [rsp + 32]
    call p256_be_to_le
    lea rsi, [r12 + 32]
    lea rdi, [rsp + 64]
    call p256_be_to_le
    mov rsi, r13
    lea rdi, [rsp + 96]
    call p256_be_to_le
    lea rsi, [r13 + 32]
    lea rdi, [rsp + 128]
    call p256_be_to_le
    lea rsi, [rsp + 96]
    call fe_is_zero
    jz .fail
    lea rsi, [rsp + 128]
    call fe_is_zero
    jz .fail
    lea rdi, [rel p256_n]
    lea rsi, [rsp + 96]
    call fe_cmp
    jae .fail
    lea rsi, [rsp + 128]
    call fe_cmp
    jae .fail
    lea rsi, [rsp + 32]
    lea rdi, [rsp + 64]
    call p256_on_curve
    test al, al
    jz .fail
    lea rsi, [rsp]
    lea rdi, [rel p256_n]
    call fe_cmp
    jb .z_ok
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rel p256_n]
    lea r8, [rel p256_n]
    call fe_sub
.z_ok:
    lea r8, [rel p256_n]
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 128]
    lea rdx, [rel p256_n2]
    call fe_pow
    lea rdi, [rsp + 192]
    lea rsi, [rsp]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rsp + 224]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rsp + 256]
    lea rsi, [rel p256_gx]
    call fe_copy
    lea rdi, [rsp + 288]
    lea rsi, [rel p256_gy]
    call fe_copy
    lea rdi, [rsp + 320]
    call fe_zero
    mov qword [rsp + 320], 1
    lea rdi, [rsp + 352]
    lea rsi, [rsp + 32]
    call fe_copy
    lea rdi, [rsp + 384]
    lea rsi, [rsp + 64]
    call fe_copy
    lea rdi, [rsp + 416]
    call fe_zero
    mov qword [rsp + 416], 1
    lea rdi, [rsp + 448]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 256]
    call pt_mul
    lea rdi, [rsp + 544]
    lea rsi, [rsp + 224]
    lea rdx, [rsp + 352]
    call pt_mul
    lea rdi, [rsp + 448]
    lea rsi, [rsp + 448]
    lea rdx, [rsp + 544]
    call pt_add
    lea rsi, [rsp + 448 + 64]
    call fe_is_zero
    jz .fail
    lea r8, [rel p256_p]
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 448 + 64]
    lea rdx, [rel p256_p2]
    call fe_pow
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 448]
    lea rdx, [rsp + 160]
    call fe_mul
    lea rsi, [rsp + 160]
    lea rdi, [rel p256_n]
    call fe_cmp
    jb .x_ok
    lea rdi, [rsp + 160]
    lea rsi, [rsp + 160]
    lea rdx, [rel p256_n]
    lea r8, [rel p256_n]
    call fe_sub
.x_ok:
    lea rsi, [rsp + 160]
    lea rdi, [rsp + 96]
    call fe_cmp
    sete al
    jmp .out
.fail:
    xor eax, eax
.out:
    add rsp, 640
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; Autotest vector P-256 (d=7, k=42, SHA256("iaOS-v6.1"))
p256_selftest:
    lea rsi, [rel st_z]
    lea rdi, [rel st_pub]
    lea rdx, [rel st_sig]
    jmp p256_verify_ecdsa

st_z:   db 0x9E,0x78,0xEA,0x65,0x52,0x71,0x48,0x5A,0xCE,0xF6,0x68,0x9D,0x95,0x88,0xFE,0xA0,0x38,0x0B,0xC1,0x20,0x4C,0xCC,0x42,0x84,0x3F,0x38,0xC5,0x5E,0xF1,0xFE,0x4C,0xF7
st_pub: db 0x8E,0x53,0x3B,0x6F,0xA0,0xBF,0x7B,0x46,0x25,0xBB,0x30,0x66,0x7C,0x01,0xFB,0x60,0x7E,0xF9,0xF8,0xB8,0xA8,0x0F,0xEF,0x5B,0x30,0x06,0x28,0x70,0x31,0x87,0xB2,0xA3
        db 0x73,0xEB,0x1D,0xBD,0xE0,0x33,0x18,0x36,0x6D,0x06,0x9F,0x83,0xA6,0xF5,0x90,0x00,0x53,0xC7,0x36,0x33,0xCB,0x04,0x1B,0x21,0xC5,0x5E,0x1A,0x86,0xC1,0xF4,0x00,0xB4
st_sig: db 0x67,0x80,0xC5,0xFC,0x70,0x27,0x5E,0x2C,0x70,0x61,0xA0,0xE7,0x87,0x7B,0xB1,0x74,0xDE,0xAD,0xEB,0x98,0x87,0x02,0x7F,0x3F,0xA8,0x36,0x54,0x15,0x8B,0xA7,0xF5,0x0C
        db 0xDE,0x2A,0xA0,0x7A,0xF0,0x15,0x72,0xF1,0xF9,0x2E,0x84,0xED,0x63,0x48,0xA3,0xA3,0x47,0x0F,0xB3,0xDF,0x95,0x85,0x8D,0x3F,0x5D,0x0A,0x19,0xA5,0x26,0x63,0xC1,0xE6
