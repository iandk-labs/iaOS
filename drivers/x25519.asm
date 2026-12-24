; drivers/x25519.asm - iaOS v4.6: X25519 (RFC 7748) en ASM puro
; Incluido en el overlay (ORG 0x60000); sin ORG propio, sin datos y sin
; referencias externas: todo el estado vive en la pila, codigo
; independiente de la posicion.
;
; ABI:
;   x25519_compute: rsi = scalar (32 B), rdx = u-coordinate (32 B),
;                   rdi = out (32 B)
;   Clamp interno sobre copia en pila: las entradas no se modifican.
;   Preserva rbx, rbp, r12-r15. Machaca rax, rcx, rdx, rsi, rdi,
;   r8-r11 y flags; deja DF a 0. Pila: ~920 B en el punto mas hondo.
;   out puede coincidir con scalar/u (se copian antes de escribir).
;   OJO llamante: si out sale todo ceros hay que rechazarlo (punto de
;   orden pequeno); RFC 7748 / TLS lo exigen y aqui no se comprueba.
;
; Campo p = 2^255-19, radix 2^51 x 5 limbs u64. Escalera de
; Montgomery con cswap sin ramas segun el bit; inversion por Fermat
; (p-2 = 2^255-21: bits 2 y 4 a cero, el resto a uno).
[BITS 64]
global x25519_compute

; Desplazamientos de los fe (40 B) desde rbp en el marco principal
X25_X1     equ 40
X25_X2     equ 80
X25_Z2     equ 120
X25_X3     equ 160
X25_Z3     equ 200
X25_A      equ 240
X25_B      equ 280
X25_C      equ 320
X25_D      equ 360
X25_E      equ 400
X25_DA     equ 440
X25_CB     equ 480
X25_AA     equ 520
X25_BB     equ 560
X25_TMP    equ 600
X25_SCALAR equ 632              ; 32 B: [rbp-632, rbp-600)
X25_FRAME  equ 640

%macro X25_OP 4                 ; func, destino, a, b (offsets X25_*)
    lea rdi, [rbp-%2]
    lea rsi, [rbp-%3]
    lea rdx, [rbp-%4]
    call %1
%endmacro

x25519_compute:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rbp, rsp
    sub rsp, X25_FRAME
    cld
    mov r12, rdi                ; out
    mov r13, rdx                ; u
    lea rdi, [rbp-X25_SCALAR]
    mov ecx, 4
    rep movsq                   ; copia del scalar (rsi); entrada intacta
    and byte [rbp-X25_SCALAR], 0F8h
    and byte [rbp-X25_SCALAR+31], 7Fh
    or  byte [rbp-X25_SCALAR+31], 40h
    lea rdi, [rbp-X25_X1]
    mov rsi, r13
    call x25_frombytes          ; x1 = u (bit 255 enmascarado)
    lea rdi, [rbp-X25_X3]
    lea rsi, [rbp-X25_X1]
    call x25_copy               ; x3 = u
    lea rdi, [rbp-X25_X2]
    mov esi, 1
    call x25_set                ; x2 = 1
    lea rdi, [rbp-X25_Z2]
    xor esi, esi
    call x25_set                ; z2 = 0
    lea rdi, [rbp-X25_Z3]
    mov esi, 1
    call x25_set                ; z3 = 1
    xor r15d, r15d              ; swap = 0
    mov r14d, 254
.ladder:
    mov eax, r14d
    shr eax, 3
    movzx eax, byte [rbp-X25_SCALAR+rax]
    mov ecx, r14d
    and ecx, 7
    shr eax, cl
    and eax, 1                  ; k_t
    mov ebx, eax
    xor r15d, ebx               ; swap ^= k_t
    lea rdi, [rbp-X25_X2]
    lea rsi, [rbp-X25_X3]
    mov edx, r15d
    call x25_cswap
    lea rdi, [rbp-X25_Z2]
    lea rsi, [rbp-X25_Z3]
    mov edx, r15d
    call x25_cswap
    mov r15d, ebx               ; swap = k_t
    X25_OP x25_add, X25_A,   X25_X2,  X25_Z2   ; A  = x2+z2
    X25_OP x25_mul, X25_AA,  X25_A,   X25_A    ; AA = A^2
    X25_OP x25_sub, X25_B,   X25_X2,  X25_Z2   ; B  = x2-z2
    X25_OP x25_mul, X25_BB,  X25_B,   X25_B    ; BB = B^2
    X25_OP x25_sub, X25_E,   X25_AA,  X25_BB   ; E  = AA-BB
    X25_OP x25_add, X25_C,   X25_X3,  X25_Z3   ; C  = x3+z3
    X25_OP x25_sub, X25_D,   X25_X3,  X25_Z3   ; D  = x3-z3
    X25_OP x25_mul, X25_DA,  X25_D,   X25_A    ; DA = D*A
    X25_OP x25_mul, X25_CB,  X25_C,   X25_B    ; CB = C*B
    X25_OP x25_add, X25_TMP, X25_DA,  X25_CB
    X25_OP x25_mul, X25_X3,  X25_TMP, X25_TMP  ; x3 = (DA+CB)^2
    X25_OP x25_sub, X25_TMP, X25_DA,  X25_CB
    X25_OP x25_mul, X25_TMP, X25_TMP, X25_TMP
    X25_OP x25_mul, X25_Z3,  X25_TMP, X25_X1   ; z3 = x1*(DA-CB)^2
    X25_OP x25_mul, X25_X2,  X25_AA,  X25_BB   ; x2 = AA*BB
    lea rdi, [rbp-X25_TMP]
    lea rsi, [rbp-X25_E]
    mov edx, 121665                             ; a24 = (486662-2)/4
    call x25_mul_small                          ; tmp = a24*E
    X25_OP x25_add, X25_TMP, X25_TMP, X25_AA   ; tmp = AA+a24*E
    X25_OP x25_mul, X25_Z2,  X25_E,   X25_TMP  ; z2 = E*tmp
    dec r14d
    jns .ladder
    lea rdi, [rbp-X25_X2]
    lea rsi, [rbp-X25_X3]
    mov edx, r15d
    call x25_cswap
    lea rdi, [rbp-X25_Z2]
    lea rsi, [rbp-X25_Z3]
    mov edx, r15d
    call x25_cswap
    lea rdi, [rbp-X25_TMP]
    lea rsi, [rbp-X25_Z2]
    call x25_inv                ; tmp = z2^(p-2)
    X25_OP x25_mul, X25_X2,  X25_X2,  X25_TMP  ; x2 = x2/z2
    mov rdi, r12
    lea rsi, [rbp-X25_X2]
    call x25_tobytes
    mov rsp, rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; --- fe: 5 limbs radix 2^51. Los ayudantes solo usan regs volatiles
; --- (rax,rcx,rdx,rsi,rdi,r8-r11), salvo x25_inv que guarda los suyos.

; x25_copy: rdi=dst, rsi=src
x25_copy:
    mov ecx, 5
    rep movsq
    ret

; x25_set: rdi=dst, esi=0/1 (esi ya viene con la parte alta a cero)
x25_set:
    mov [rdi], rsi
    xor eax, eax
    mov [rdi+8], rax
    mov [rdi+16], rax
    mov [rdi+24], rax
    mov [rdi+32], rax
    ret

; x25_cswap: rdi=a, rsi=b, edx=0/1; intercambio sin ramas
x25_cswap:
    mov eax, edx
    neg rax                     ; mascara 0 o -1
    xor r8d, r8d
.loop:
    mov rcx, [rdi+r8*8]
    xor rcx, [rsi+r8*8]
    and rcx, rax
    xor [rdi+r8*8], rcx
    xor [rsi+r8*8], rcx
    inc r8
    cmp r8, 5
    jb .loop
    ret

; x25_carry: rdi=fe; propaga carries, limbs quedan < 2^51 + epsilon
; (solo el limb1 puede pasarse un pelo; el siguiente carry lo cierra)
x25_carry:
    mov r8, 0x0007FFFFFFFFFFFF
    xor ecx, ecx
.loop:
    mov rax, [rdi+rcx*8]
    mov rdx, rax
    shr rdx, 51
    and rax, r8
    mov [rdi+rcx*8], rax
    add [rdi+rcx*8+8], rdx
    inc ecx
    cmp ecx, 4
    jb .loop
    mov rax, [rdi+32]
    mov rdx, rax
    shr rdx, 51
    and rax, r8
    mov [rdi+32], rax
    imul rdx, rdx, 19           ; 2^255 = 19 (mod p)
    add [rdi], rdx
    mov rax, [rdi]
    mov rdx, rax
    shr rdx, 51
    and rax, r8
    mov [rdi], rax
    add [rdi+8], rdx
    ret

; x25_add: rdi=out, rsi=a, rdx=b (out puede aliasar a/b)
x25_add:
    xor ecx, ecx
.loop:
    mov rax, [rsi+rcx*8]
    add rax, [rdx+rcx*8]
    mov [rdi+rcx*8], rax
    inc ecx
    cmp ecx, 5
    jb .loop
    jmp x25_carry

; x25_sub: rdi=out, rsi=a, rdx=b; out = a + 2p - b (nunca negativo)
x25_sub:
    mov r8, 0x0007FFFFFFFFFFFF
    xor ecx, ecx
.loop:
    lea rax, [r8+r8]           ; 2^52-2 = limb de 2p (i>0)
    test ecx, ecx
    jnz .nz
    sub rax, 36                 ; limb0 de 2p: 2^52-38
.nz:
    add rax, [rsi+rcx*8]
    sub rax, [rdx+rcx*8]
    mov [rdi+rcx*8], rax
    inc ecx
    cmp ecx, 5
    jb .loop
    jmp x25_carry

; x25_mul_small: rdi=out, rsi=a, edx=constante pequena (a24)
; Construye s[0..4] de 128 bits y salta a la reduccion de x25_mul.
x25_mul_small:
    mov r8, rdi
    mov r9, rsi
    mov r10d, edx
    sub rsp, 160
    xor eax, eax
    mov ecx, 20
    mov rdi, rsp
    rep stosq                   ; s[0..9] = 0
    xor r11d, r11d
.loop:
    mov rax, [r9+r11*8]
    mul r10
    lea rcx, [r11+r11]
    mov [rsp+rcx*8], rax
    mov [rsp+rcx*8+8], rdx
    inc r11
    cmp r11, 5
    jb .loop
    jmp x25_mul.fold

; x25_mul: rdi=out, rsi=a, rdx=b (out puede aliasar a/b: s se
; calcula entero antes de escribir out)
x25_mul:
    mov r8, rdi                 ; out
    mov r9, rsi                 ; a
    mov r10, rdx                ; b
    sub rsp, 160                ; s[0..9], 128 bits cada uno
    xor eax, eax
    mov ecx, 20
    mov rdi, rsp
    rep stosq
    xor r11d, r11d              ; i
.iloop:
    xor ecx, ecx                ; j
.jloop:
    mov rax, [r9+r11*8]
    mul qword [r10+rcx*8]
    lea rdi, [r11+rcx]
    shl rdi, 4
    add [rsp+rdi], rax
    adc [rsp+rdi+8], rdx
    inc ecx
    cmp ecx, 5
    jb .jloop
    inc r11
    cmp r11, 5
    jb .iloop
.fold:                          ; s[i] += 19*s[i+5]; r8=out, s en [rsp]
    xor r11d, r11d
.foldloop:
    lea rcx, [r11+r11]
    mov rax, [rsp+80+rcx*8]
    mov rsi, [rsp+88+rcx*8]
    mov ecx, 19
    mul rcx                     ; rdx:rax = bajo*19
    imul rsi, rsi, 19
    add rsi, rdx                ; rsi:rax = 19*s[i+5]
    lea rcx, [r11+r11]
    add [rsp+rcx*8], rax
    adc [rsp+rcx*8+8], rsi
    inc r11
    cmp r11, 5
    jb .foldloop
    mov r10, 0x0007FFFFFFFFFFFF
    xor r11d, r11d
.carryloop:                     ; carry 128 -> radix 2^51, i=0..3
    lea rcx, [r11+r11]
    mov rax, [rsp+rcx*8]
    mov rdx, [rsp+rcx*8+8]
    mov rsi, rax
    shr rsi, 51
    mov rdi, rdx
    shl rdi, 13
    or rsi, rdi                 ; carry = s[i] >> 51
    and rax, r10
    mov [r8+r11*8], rax
    add [rsp+rcx*8+16], rsi
    adc qword [rsp+rcx*8+24], 0
    inc r11
    cmp r11, 4
    jb .carryloop
    mov rax, [rsp+64]           ; s[4]
    mov rdx, [rsp+72]
    mov rsi, rax
    shr rsi, 51
    mov rdi, rdx
    shl rdi, 13
    or rsi, rdi
    and rax, r10
    mov [r8+32], rax
    imul rsi, rsi, 19
    add [r8], rsi
    mov rax, [r8]
    mov rdx, rax
    shr rdx, 51
    and rax, r10
    mov [r8], rax
    add [r8+8], rdx
    add rsp, 160
    ret

; x25_frombytes: rdi=fe, rsi=32 B little-endian (bit 255 enmascarado)
x25_frombytes:
    mov rax, [rsi]
    mov rcx, [rsi+8]
    mov rdx, [rsi+16]
    mov r8, [rsi+24]
    btr r8, 63
    mov r9, 0x0007FFFFFFFFFFFF
    mov r10, rax
    and r10, r9
    mov [rdi], r10
    shr rax, 51
    mov r10, rcx
    shl r10, 13
    or rax, r10
    and rax, r9
    mov [rdi+8], rax
    shr rcx, 38
    mov r10, rdx
    shl r10, 26
    or rcx, r10
    and rcx, r9
    mov [rdi+16], rcx
    shr rdx, 25
    mov r10, r8
    shl r10, 39
    or rdx, r10
    and rdx, r9
    mov [rdi+24], rdx
    shr r8, 12
    mov [rdi+32], r8
    ret

; x25_tobytes: rdi=out 32 B, rsi=fe (se normaliza en el sitio)
x25_tobytes:
    push rdi
    push rsi
    mov rdi, rsi
    call x25_carry              ; x25_carry no toca rdi
    call x25_carry
    call x25_carry
    pop rsi
    pop rdi
    sub rsp, 40                 ; t = fe - p
    mov r8, 0x0007FFFFFFFFFFFF
    mov rax, [rsi]
    lea rcx, [r8-18]            ; p0 = 2^51-19
    sub rax, rcx
    mov [rsp], rax
    mov ecx, 4
    mov r9d, 1
.subloop:                       ; inc/dec no tocan CF: el borrow vive
    mov rax, [rsi+r9*8]
    sbb rax, r8                 ; p_i = 2^51-1 (i>0)
    mov [rsp+r9*8], rax
    inc r9
    dec ecx
    jnz .subloop
    sbb rax, rax                ; rax = -1 si fe<p (quedarse fe), 0 si no
    xor r9d, r9d
    mov ecx, 5
.selloop:
    mov rdx, [rsp+r9*8]
    mov r10, [rsi+r9*8]
    xor r10, rdx
    and r10, rax
    xor r10, rdx
    mov [rsi+r9*8], r10
    inc r9
    dec ecx
    jnz .selloop
    add rsp, 40
    mov rax, [rsi]
    mov rcx, [rsi+8]
    mov rdx, [rsi+16]
    mov r8, [rsi+24]
    mov r9, [rsi+32]
    mov r10, rcx
    shl r10, 51
    or r10, rax
    mov [rdi], r10
    mov r10, rdx
    shl r10, 38
    shr rcx, 13
    or r10, rcx
    mov [rdi+8], r10
    mov r10, r8
    shl r10, 25
    shr rdx, 26
    or r10, rdx
    mov [rdi+16], r10
    mov r10, r9
    shl r10, 12
    shr r8, 39
    or r10, r8
    mov [rdi+24], r10
    ret

; x25_inv: rdi=out, rsi=a (out puede aliasar a); out = a^(p-2)
; p-2 = 2^255-21: de 254 a 0 todo unos salvo bits 2 y 4.
x25_inv:
    push r12
    push r14
    sub rsp, 40                 ; copia de a
    mov r12, rdi
    mov rdi, rsp
    mov ecx, 5
    rep movsq
    mov rdi, r12
    mov esi, 1
    call x25_set
    mov r14d, 254
.loop:
    mov rdi, r12
    mov rsi, r12
    mov rdx, r12
    call x25_mul                ; cuadrado
    cmp r14d, 2
    je .skip
    cmp r14d, 4
    je .skip
    mov rdi, r12
    mov rsi, r12
    mov rdx, rsp
    call x25_mul                ; por a si el bit es 1
.skip:
    dec r14d
    jns .loop
    add rsp, 40
    pop r14
    pop r12
    ret
