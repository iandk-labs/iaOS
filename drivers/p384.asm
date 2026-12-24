; drivers/p384.asm - NIST P-384 ECDSA verify (LE 6x qword, BE 48 B ABI) v6.1c
; p384_verify_ecdsa: rsi=hash48(BE), rdi=pub96(X||Y BE), rdx=sig96(r||s BE)
;   -> al=1/0. Preserva rbx, rbp, r12..r15. Sin estado global.
; Mismo esquema que p256.asm (doble-y-suma, Jacobiano a=-3), 6 limbs.
[BITS 64]

p384_p:  dq 0x00000000FFFFFFFF, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFE
         dq 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
p384_n:  dq 0xECEC196ACCC52973, 0x581A0DB248B0A77A, 0xC7634D81F4372DDF
         dq 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
p384_n2: dq 0xECEC196ACCC52971, 0x581A0DB248B0A77A, 0xC7634D81F4372DDF
         dq 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
p384_p2: dq 0x00000000FFFFFFFD, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFE
         dq 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
p384_b:  dq 0x2A85C8EDD3EC2AEF, 0xC656398D8A2ED19D, 0x0314088F5013875A
         dq 0x181D9C6EFE814112, 0x988E056BE3F82D19, 0xB3312FA7E23EE7E4
p384_gx: dq 0x3A545E3872760AB7, 0x5502F25DBF55296C, 0x59F741E082542A38
         dq 0x6E1D3B628BA79B98, 0x8EB1C71EF320AD74, 0xAA87CA22BE8B0537
p384_gy: dq 0x7A431D7C90EA0E5F, 0x0A60B1CE1D7E819D, 0xE9DA3113B5F0B8C0
         dq 0xF8F41DBD289A147C, 0x5D9E98BF9292DC29, 0x3617DE4A96262C6F

; rsi=src48(BE), rdi=dst48(LE)
p384_be_to_le:
    push rax
    push rcx
    push r8
    xor ecx, ecx
.l:
    mov al, [rsi + rcx]
    lea r8, [rdi + 47]
    sub r8, rcx
    mov [r8], al
    inc ecx
    cmp ecx, 48
    jb .l
    pop r8
    pop rcx
    pop rax
    ret

; fe6_cmp: rsi=a, rdi=b -> CF=1 si a<b, ZF=1 si a==b
fe6_cmp:
    push rcx
    mov ecx, 5
.l:
    mov rax, [rsi + rcx*8]
    cmp rax, [rdi + rcx*8]
    jne .out
    dec ecx
    jns .l
    xor eax, eax
.out:
    pop rcx
    ret

fe6_is_zero:                    ; rsi=a -> ZF=1 si cero
    mov rax, [rsi]
    or rax, [rsi + 8]
    or rax, [rsi + 16]
    or rax, [rsi + 24]
    or rax, [rsi + 32]
    or rax, [rsi + 40]
    ret

fe6_copy:                       ; rdi=dst, rsi=src (preserva rsi/rdi/rcx)
    push rcx
    push rsi
    push rdi
    mov rcx, 6
    cld
    rep movsq
    pop rdi
    pop rsi
    pop rcx
    ret

fe6_zero:                       ; rdi=dst
    push rax
    push rcx
    push rdi
    xor eax, eax
    mov rcx, 6
    cld
    rep stosq
    pop rdi
    pop rcx
    pop rax
    ret

; fe6_add: rdi=out, rsi=a, rdx=b, r8=mod (out puede solapar)
fe6_add:
    push rcx                    ; el bucle de bits de fe6_mul vive en rcx
    push r9
    push r10
    mov r10, rdi
    xor ecx, ecx
    mov r9, 6
    clc
.add:
    mov rax, [rsi + rcx*8]
    adc rax, [rdx + rcx*8]
    mov [rdi + rcx*8], rax
    lea rcx, [rcx + 1]
    dec r9
    jnz .add
    setc r9b
    test r9b, r9b
    jnz .sub
    mov rsi, r10
    mov rdi, r8
    call fe6_cmp
    jb .done
.sub:
    xor ecx, ecx
    mov r9, 6
    clc
.subl:
    mov rax, [r10 + rcx*8]
    sbb rax, [r8 + rcx*8]
    mov [r10 + rcx*8], rax
    lea rcx, [rcx + 1]
    dec r9
    jnz .subl
.done:
    pop r10
    pop r9
    pop rcx
    ret

; fe6_sub: rdi=out, rsi=a, rdx=b, r8=mod
fe6_sub:
    push rcx
    push r9
    push r10
    mov r10, rdi
    xor ecx, ecx
    mov r9, 6
    clc
.sub:
    mov rax, [rsi + rcx*8]
    sbb rax, [rdx + rcx*8]
    mov [rdi + rcx*8], rax
    lea rcx, [rcx + 1]
    dec r9
    jnz .sub
    jnc .done
    xor ecx, ecx
    mov r9, 6
    clc
.addl:
    mov rax, [r10 + rcx*8]
    adc rax, [r8 + rcx*8]
    mov [r10 + rcx*8], rax
    lea rcx, [rcx + 1]
    dec r9
    jnz .addl
.done:
    pop r10
    pop r9
    pop rcx
    ret

; fe6_mul: rdi=out, rsi=a, rdx=b, r8=mod (doble-y-suma, 384 bits)
fe6_mul:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    sub rsp, 144                ; +0 res, +48 a_cp, +96 b_cp
    mov rbx, rdi
    lea rdi, [rsp + 48]
    call fe6_copy
    lea rdi, [rsp + 96]
    mov rsi, rdx
    call fe6_copy
    lea rdi, [rsp]
    call fe6_zero
    mov ecx, 383
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe6_add
    mov eax, ecx
    shr eax, 6
    mov rsi, [rsp + 96 + rax*8]
    bt rsi, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp + 48]
    call fe6_add
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe6_copy
    add rsp, 144
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; fe6_pow: rdi=out, rsi=a, rdx=exp, r8=mod
fe6_pow:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    sub rsp, 144
    mov rbx, rdi
    lea rdi, [rsp + 48]
    call fe6_copy
    lea rdi, [rsp + 96]
    mov rsi, rdx
    call fe6_copy
    lea rdi, [rsp]
    call fe6_zero
    mov qword [rsp], 1
    mov ecx, 383
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe6_mul
    mov eax, ecx
    shr eax, 6
    mov rsi, [rsp + 96 + rax*8]
    bt rsi, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rsp + 48]
    call fe6_mul
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe6_copy
    add rsp, 144
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Punto Jacobiano 144 B: +0 X, +48 Y, +96 Z
pt6_dbl:                        ; rdi=out, rsi=P
    push rbx
    push r8
    sub rsp, 336                ; X0 Y48 Z96 T1 144 T2 192 M240 S288
    mov rbx, rdi
    lea r8, [rel p384_p]
    lea rdi, [rsp]
    call fe6_copy
    lea rdi, [rsp + 48]
    add rsi, 48
    call fe6_copy
    lea rdi, [rsp + 96]
    add rsi, 48
    call fe6_copy
    lea rsi, [rsp + 96]
    call fe6_is_zero
    jz .inf
    lea rsi, [rsp + 48]
    call fe6_is_zero
    jz .inf
    lea rdi, [rsp + 144]        ; T1=Z^2
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 96]
    call fe6_mul
    lea rdi, [rsp + 192]        ; T2=X-T1
    lea rsi, [rsp]
    lea rdx, [rsp + 144]
    call fe6_sub
    lea rdi, [rsp + 240]        ; M=X+T1
    lea rsi, [rsp]
    lea rdx, [rsp + 144]
    call fe6_add
    lea rdi, [rsp + 240]        ; M=T2*M
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rsp + 144]        ; T1=2M
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 240]
    call fe6_add
    lea rdi, [rsp + 240]        ; M=3M
    lea rsi, [rsp + 144]
    lea rdx, [rsp + 240]
    call fe6_add
    lea rdi, [rsp + 144]        ; T1=Y^2
    lea rsi, [rsp + 48]
    lea rdx, [rsp + 48]
    call fe6_mul
    lea rdi, [rsp + 288]        ; S=X*Y^2
    lea rsi, [rsp]
    lea rdx, [rsp + 144]
    call fe6_mul
    lea rdi, [rsp + 288]
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 288]
    call fe6_add
    lea rdi, [rsp + 288]        ; S=4*X*Y^2
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 288]
    call fe6_add
    lea rdi, [rsp + 192]        ; T2=M^2
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rbx]              ; X3=M^2-2S
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 288]
    call fe6_add
    lea rdi, [rbx]
    lea rsi, [rsp + 192]
    mov rdx, rbx
    call fe6_sub
    lea rdi, [rbx + 96]         ; Z3=2*Y*Z
    lea rsi, [rsp + 48]
    lea rdx, [rsp + 96]
    call fe6_mul
    lea rdi, [rbx + 96]
    lea rsi, [rbx + 96]
    lea rdx, [rbx + 96]
    call fe6_add
    lea rdi, [rsp + 192]        ; T2=8*Y^4
    lea rsi, [rsp + 144]
    lea rdx, [rsp + 144]
    call fe6_mul
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe6_add
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe6_add
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 192]
    call fe6_add
    lea rdi, [rsp + 144]        ; T1=M*(S-X3)
    lea rsi, [rsp + 288]
    mov rdx, rbx
    call fe6_sub
    lea rdi, [rsp + 144]
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 144]
    call fe6_mul
    lea rdi, [rbx + 48]         ; Y3=T1-T2
    lea rsi, [rsp + 144]
    lea rdx, [rsp + 192]
    call fe6_sub
    jmp .out
.inf:
    mov rdi, rbx
    call fe6_zero
    lea rdi, [rbx + 48]
    call fe6_zero
    mov qword [rbx + 48], 1
    lea rdi, [rbx + 96]
    call fe6_zero
.out:
    add rsp, 336
    pop r8
    pop rbx
    ret

pt6_add:                        ; rdi=out, rsi=P, rdx=Q
    push rbx
    push r12
    push r8
    sub rsp, 672
    ; P0 Q144 Z1Z1 288 Z2Z2 336 U1 384 U2 432 S1 480 S2 528 H576 R624
    mov rbx, rdi
    lea r8, [rel p384_p]
    mov r12, rdx
    lea rdi, [rsp]
    call fe6_copy
    lea rdi, [rsp + 48]
    add rsi, 48
    call fe6_copy
    lea rdi, [rsp + 96]
    add rsi, 48
    call fe6_copy
    mov rsi, r12
    lea rdi, [rsp + 144]
    call fe6_copy
    lea rdi, [rsp + 192]
    add rsi, 48
    call fe6_copy
    lea rdi, [rsp + 240]
    add rsi, 48
    call fe6_copy
    lea rsi, [rsp + 96]
    call fe6_is_zero
    jz .ret_q
    lea rsi, [rsp + 240]
    call fe6_is_zero
    jz .ret_p
    lea rdi, [rsp + 288]
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 96]
    call fe6_mul
    lea rdi, [rsp + 336]
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rsp + 384]        ; U1=X1*Z2Z2
    lea rsi, [rsp]
    lea rdx, [rsp + 336]
    call fe6_mul
    lea rdi, [rsp + 432]        ; U2=X2*Z1Z1
    lea rsi, [rsp + 144]
    lea rdx, [rsp + 288]
    call fe6_mul
    lea rdi, [rsp + 480]        ; S1=Y1*Z2*Z2Z2
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 336]
    call fe6_mul
    lea rdi, [rsp + 480]
    lea rsi, [rsp + 48]
    lea rdx, [rsp + 480]
    call fe6_mul
    lea rdi, [rsp + 528]        ; S2=Y2*Z1*Z1Z1
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 288]
    call fe6_mul
    lea rdi, [rsp + 528]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 528]
    call fe6_mul
    lea rsi, [rsp + 384]
    lea rdi, [rsp + 432]
    call fe6_cmp
    jne .diff
    lea rsi, [rsp + 480]
    lea rdi, [rsp + 528]
    call fe6_cmp
    jne .inf
    mov rdi, rbx
    lea rsi, [rsp]
    call pt6_dbl
    jmp .out
.diff:
    lea rdi, [rsp + 576]        ; H=U2-U1
    lea rsi, [rsp + 432]
    lea rdx, [rsp + 384]
    call fe6_sub
    lea rdi, [rsp + 624]        ; R=S2-S1
    lea rsi, [rsp + 528]
    lea rdx, [rsp + 480]
    call fe6_sub
    lea rdi, [rsp + 288]        ; HH
    lea rsi, [rsp + 576]
    lea rdx, [rsp + 576]
    call fe6_mul
    lea rdi, [rsp + 336]        ; HHH
    lea rsi, [rsp + 576]
    lea rdx, [rsp + 288]
    call fe6_mul
    lea rdi, [rsp + 432]        ; V=U1*HH
    lea rsi, [rsp + 384]
    lea rdx, [rsp + 288]
    call fe6_mul
    lea rdi, [rsp + 528]        ; R^2-HHH
    lea rsi, [rsp + 624]
    lea rdx, [rsp + 624]
    call fe6_mul
    lea rdi, [rsp + 528]
    lea rsi, [rsp + 528]
    lea rdx, [rsp + 336]
    call fe6_sub
    lea rdi, [rsp + 288]        ; 2V
    lea rsi, [rsp + 432]
    lea rdx, [rsp + 432]
    call fe6_add
    lea rdi, [rbx]              ; X3
    lea rsi, [rsp + 528]
    lea rdx, [rsp + 288]
    call fe6_sub
    lea rdi, [rsp + 528]        ; R*(V-X3)
    lea rsi, [rsp + 432]
    mov rdx, rbx
    call fe6_sub
    lea rdi, [rsp + 528]
    lea rsi, [rsp + 624]
    lea rdx, [rsp + 528]
    call fe6_mul
    lea rdi, [rsp + 288]        ; S1*HHH
    lea rsi, [rsp + 480]
    lea rdx, [rsp + 336]
    call fe6_mul
    lea rdi, [rbx + 48]         ; Y3
    lea rsi, [rsp + 528]
    lea rdx, [rsp + 288]
    call fe6_sub
    lea rdi, [rbx + 96]         ; Z3=Z1*Z2*H
    lea rsi, [rsp + 96]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rbx + 96]
    lea rsi, [rbx + 96]
    lea rdx, [rsp + 576]
    call fe6_mul
    jmp .out
.ret_q:
    lea rsi, [rsp + 144]
    jmp .copy3
.ret_p:
    lea rsi, [rsp]
.copy3:
    mov rdi, rbx
    push rsi
    call fe6_copy
    pop rsi
    lea rdi, [rbx + 48]
    add rsi, 48
    push rsi
    call fe6_copy
    pop rsi
    lea rdi, [rbx + 96]
    add rsi, 48
    call fe6_copy
    jmp .out
.inf:
    mov rdi, rbx
    call fe6_zero
    lea rdi, [rbx + 48]
    call fe6_zero
    mov qword [rbx + 48], 1
    lea rdi, [rbx + 96]
    call fe6_zero
.out:
    add rsp, 672
    pop r8
    pop r12
    pop rbx
    ret

pt6_mul:                        ; rdi=out144, rsi=k48, rdx=P144
    push rbx
    push rcx
    push r12
    push r13
    sub rsp, 192                ; R0(144) k144(48)
    mov rbx, rdi
    mov r12, rdx
    lea rdi, [rsp + 144]
    call fe6_copy
    lea rdi, [rsp]
    call fe6_zero
    lea rdi, [rsp + 48]
    call fe6_zero
    mov qword [rsp + 48], 1
    lea rdi, [rsp + 96]
    call fe6_zero
    mov ecx, 383
.bit:
    lea rdi, [rsp]
    lea rsi, [rsp]
    call pt6_dbl
    mov eax, ecx
    shr eax, 6
    mov r13, [rsp + 144 + rax*8]
    bt r13, rcx
    jnc .next
    lea rdi, [rsp]
    lea rsi, [rsp]
    mov rdx, r12
    call pt6_add
.next:
    dec ecx
    jns .bit
    mov rdi, rbx
    lea rsi, [rsp]
    call fe6_copy
    lea rdi, [rbx + 48]
    lea rsi, [rsp + 48]
    call fe6_copy
    lea rdi, [rbx + 96]
    lea rsi, [rsp + 96]
    call fe6_copy
    add rsp, 192
    pop r13
    pop r12
    pop rcx
    pop rbx
    ret

p384_on_curve:                  ; rsi=Qx LE, rdi=Qy LE -> al
    push rbx
    push r8
    sub rsp, 240                ; Qx0 Qy48 lhs96 t144 rhs192
    lea r8, [rel p384_p]
    mov rbx, rdi
    lea rdi, [rsp]
    call fe6_copy
    mov rsi, rbx
    lea rdi, [rsp + 48]
    call fe6_copy
    lea rsi, [rsp]
    mov rdi, r8
    call fe6_cmp
    jae .no
    lea rsi, [rsp + 48]
    mov rdi, r8
    call fe6_cmp
    jae .no
    lea rdi, [rsp + 96]         ; lhs=Y^2
    lea rsi, [rsp + 48]
    lea rdx, [rsp + 48]
    call fe6_mul
    lea rdi, [rsp + 144]        ; t=X^2
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe6_mul
    lea rdi, [rsp + 192]        ; rhs=X^3
    lea rsi, [rsp + 144]
    lea rdx, [rsp]
    call fe6_mul
    lea rdi, [rsp + 144]        ; t=3X
    lea rsi, [rsp]
    lea rdx, [rsp]
    call fe6_add
    lea rdi, [rsp + 144]
    lea rsi, [rsp + 144]
    lea rdx, [rsp]
    call fe6_add
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rsp + 144]
    call fe6_sub
    lea rdi, [rsp + 192]
    lea rsi, [rsp + 192]
    lea rdx, [rel p384_b]
    call fe6_add
    lea rsi, [rsp + 96]
    lea rdi, [rsp + 192]
    call fe6_cmp
    sete al
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 240
    pop r8
    pop rbx
    ret

p384_verify_ecdsa:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 960
    ; z0 Qx48 Qy96 r144 s192 w240 u1 288 u2 336 G384 Q528 P1 672 P2 816
    mov r12, rdi
    mov r13, rdx
    lea rdi, [rsp]
    call p384_be_to_le
    mov rsi, r12
    lea rdi, [rsp + 48]
    call p384_be_to_le
    lea rsi, [r12 + 48]
    lea rdi, [rsp + 96]
    call p384_be_to_le
    mov rsi, r13
    lea rdi, [rsp + 144]
    call p384_be_to_le
    lea rsi, [r13 + 48]
    lea rdi, [rsp + 192]
    call p384_be_to_le
    lea rsi, [rsp + 144]
    call fe6_is_zero
    jz .fail
    lea rsi, [rsp + 192]
    call fe6_is_zero
    jz .fail
    lea rdi, [rel p384_n]
    lea rsi, [rsp + 144]
    call fe6_cmp
    jae .fail
    lea rsi, [rsp + 192]
    call fe6_cmp
    jae .fail
    lea rsi, [rsp + 48]
    lea rdi, [rsp + 96]
    call p384_on_curve
    test al, al
    jz .fail
    lea rsi, [rsp]              ; z mod n (una resta basta: z<2^384<2n)
    lea rdi, [rel p384_n]
    call fe6_cmp
    jb .z_ok
    lea rdi, [rsp]
    lea rsi, [rsp]
    lea rdx, [rel p384_n]
    lea r8, [rel p384_n]
    call fe6_sub
.z_ok:
    lea r8, [rel p384_n]
    lea rdi, [rsp + 240]        ; w=s^-1
    lea rsi, [rsp + 192]
    lea rdx, [rel p384_n2]
    call fe6_pow
    lea rdi, [rsp + 288]        ; u1=z*w
    lea rsi, [rsp]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rsp + 336]        ; u2=r*w
    lea rsi, [rsp + 144]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rsp + 384]
    lea rsi, [rel p384_gx]
    call fe6_copy
    lea rdi, [rsp + 432]
    lea rsi, [rel p384_gy]
    call fe6_copy
    lea rdi, [rsp + 480]
    call fe6_zero
    mov qword [rsp + 480], 1
    lea rdi, [rsp + 528]
    lea rsi, [rsp + 48]
    call fe6_copy
    lea rdi, [rsp + 576]
    lea rsi, [rsp + 96]
    call fe6_copy
    lea rdi, [rsp + 624]
    call fe6_zero
    mov qword [rsp + 624], 1
    lea rdi, [rsp + 672]
    lea rsi, [rsp + 288]
    lea rdx, [rsp + 384]
    call pt6_mul
    lea rdi, [rsp + 816]
    lea rsi, [rsp + 336]
    lea rdx, [rsp + 528]
    call pt6_mul
    lea rdi, [rsp + 672]
    lea rsi, [rsp + 672]
    lea rdx, [rsp + 816]
    call pt6_add
    lea rsi, [rsp + 672 + 96]
    call fe6_is_zero
    jz .fail
    lea r8, [rel p384_p]
    lea rdi, [rsp + 240]        ; zin=Z^-1, luego ^2, x=X*zin^2
    lea rsi, [rsp + 672 + 96]
    lea rdx, [rel p384_p2]
    call fe6_pow
    lea rdi, [rsp + 240]
    lea rsi, [rsp + 240]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rdi, [rsp + 240]
    lea rsi, [rsp + 672]
    lea rdx, [rsp + 240]
    call fe6_mul
    lea rsi, [rsp + 240]        ; x mod n (x<p<2n)
    lea rdi, [rel p384_n]
    call fe6_cmp
    jb .x_ok
    lea rdi, [rsp + 240]
    lea rsi, [rsp + 240]
    lea rdx, [rel p384_n]
    lea r8, [rel p384_n]
    call fe6_sub
.x_ok:
    lea rsi, [rsp + 240]
    lea rdi, [rsp + 144]
    call fe6_cmp
    sete al
    jmp .out
.fail:
    xor eax, eax
.out:
    add rsp, 960
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; Autotest: SHA384("abc") + SHA384("iaOS-v6.1c") y ECDSA d=7,k=42
p384_selftest:
    push rbx
    sub rsp, 96
    lea rsi, [rel st384_abc]
    mov rcx, 3
    mov rdi, rsp
    call sha384_hash
    lea rsi, [rsp]
    lea rdi, [rel st384_abc_h]
    mov rcx, 48
    call x509_memeq
    mov bl, al
    lea rsi, [rel st384_msg]
    mov rcx, 10
    lea rdi, [rsp + 48]
    call sha384_hash
    lea rsi, [rsp + 48]
    lea rdi, [rel st384_pub]
    lea rdx, [rel st384_sig]
    call p384_verify_ecdsa
    and al, bl
    add rsp, 96
    pop rbx
    ret

st384_abc: db "abc"
st384_msg: db "iaOS-v6.1c"
st384_abc_h:
    db 0xCB,0x00,0x75,0x3F,0x45,0xA3,0x5E,0x8B,0xB5,0xA0,0x3D,0x69,0x9A,0xC6,0x50,0x07
    db 0x27,0x2C,0x32,0xAB,0x0E,0xDE,0xD1,0x63,0x1A,0x8B,0x60,0x5A,0x43,0xFF,0x5B,0xED
    db 0x80,0x86,0x07,0x2B,0xA1,0xE7,0xCC,0x23,0x58,0xBA,0xEC,0xA1,0x34,0xC8,0x25,0xA7
st384_pub:
    db 0x28, 0x3C, 0x1D, 0x73, 0x65, 0xCE, 0x47, 0x88, 0xF2, 0x9F, 0x8E, 0xBF, 0x23, 0x4E, 0xDF, 0xFE
    db 0xAD, 0x6F, 0xE9, 0x97, 0xFB, 0xEA, 0x5F, 0xFA, 0x2D, 0x58, 0xCC, 0x9D, 0xFA, 0x7B, 0x1C, 0x50
    db 0x8B, 0x05, 0x52, 0x6F, 0x55, 0xB9, 0xEB, 0xB2, 0x04, 0x0F, 0x05, 0xB4, 0x8F, 0xB6, 0xD0, 0xE1
    db 0x94, 0x75, 0xC9, 0x90, 0x61, 0xE4, 0x1B, 0x88, 0xBA, 0x52, 0xEF, 0xDB, 0x8C, 0x16, 0x90, 0x47
    db 0x1A, 0x61, 0xD8, 0x67, 0xED, 0x79, 0x97, 0x29, 0xD9, 0xC9, 0x2C, 0xD0, 0x1D, 0xBD, 0x22, 0x56
    db 0x30, 0xD8, 0x4E, 0xDE, 0x32, 0xA7, 0x8F, 0x9E, 0x64, 0x66, 0x4C, 0xDA, 0xC5, 0x12, 0xEF, 0x8C
st384_sig:
    db 0xE0, 0x35, 0xE8, 0xB3, 0x3E, 0xFA, 0xE0, 0x98, 0x7F, 0x6B, 0x99, 0x45, 0x29, 0x28, 0x5B, 0xE4
    db 0xA9, 0xD5, 0x50, 0x93, 0xD2, 0xB9, 0xC1, 0x55, 0xC0, 0x86, 0xE2, 0xB3, 0xC0, 0x25, 0xA8, 0xC1
    db 0xC8, 0x60, 0x09, 0x7B, 0xB5, 0x29, 0xB2, 0x68, 0xB7, 0xFF, 0x95, 0x71, 0x95, 0x18, 0xAC, 0x0A
    db 0x59, 0x04, 0x65, 0xAE, 0xC3, 0x80, 0xBB, 0x67, 0x51, 0xE8, 0x5A, 0xBF, 0x04, 0xCD, 0x87, 0x25
    db 0x82, 0x64, 0xEE, 0xED, 0xC6, 0x17, 0x2F, 0x5F, 0xA4, 0x1A, 0x64, 0x5B, 0x6E, 0x01, 0x6A, 0x6A
    db 0x35, 0xAC, 0x90, 0x20, 0xB7, 0x5B, 0x6C, 0xD7, 0x9B, 0x24, 0x91, 0x3E, 0x4F, 0xD4, 0xD0, 0x87
