; drivers/crypto.asm - iaOS v4.6: SHA-256 + AES-128-GCM en ASM puro
; Sin referencias externas: se %include en el overlay (ORG 0x60000 ya puesto
; por net.asm) o se ensambla suelto. Solo usa stack; borra su marco al salir.
; No es tiempo constante (S-box por tabla); GHASH si es sin ramas por dato.
;
; ABI (ambas preservan rbx, rbp, r12-r15; DF debe estar a 0):
;
; sha256_hash:  rsi=data, rcx=len, rdi=out32
;   One-shot, len arbitrario (0 ok, data puede ser nulo si len=0).
;   out puede solapar data (se escribe al final, tras leer todo).
;
; aes128_gcm:   rsi=in, rcx=len, rdi=out, rdx=key16, r8=nonce12, r9=aad,
;               al=1 cifrar / al=0 descifrar
;               pila: [rsp+8]=aad_len, [rsp+16]=tag16
;               => el llamante hace: push tag / push aad_len / call /
;                  add rsp,16
;   Cifrar: escribe out y tag, devuelve al=1.
;   Descifrar: verifica el tag ANTES de escribir out; al=1 ok, al=0 fallo
;              (con fallo, out queda intacto).
;   in==out permitido (in situ). aad no debe solapar out al cifrar.
;   len=0 / aad_len=0 ok (in/out/aad pueden ser nulos en ese caso).
;   Limites: len y aad_len < 2^61 (longitud en bits en 64b); el contador
;   CTR es de 32b, o sea len < 2^36 bytes de sobra para records TLS.

[BITS 64]
global sha256_hash
global aes128_gcm

%macro CR_XTIME 1               ; %1 = byte, %1 = xtime(%1) en GF(2^8)
    add %1, %1
    jnc %%ok
    xor %1, 0x1b
%%ok:
%endmacro

; ============================ SHA-256 ============================

; cr_sha_block: rsi=bloque64, rdi=estado32, rdx=W[64] scratch
; Preserva rbx, rbp, r12-r15.
cr_sha_block:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r13, rdi                ; estado
    mov r15, rdx                ; W
    xor ecx, ecx
.w0:
    mov eax, [rsi + rcx*4]
    bswap eax
    mov [r15 + rcx*4], eax
    inc ecx
    cmp ecx, 16
    jne .w0
.w1:                            ; ecx = 16..63
    mov eax, [r15 + rcx*4 - 60] ; W[i-15]
    mov edx, eax
    ror edx, 7
    mov esi, eax
    ror esi, 18
    xor edx, esi
    shr eax, 3
    xor edx, eax                ; s0
    mov eax, [r15 + rcx*4 - 8]  ; W[i-2]
    mov esi, eax
    ror esi, 17
    mov edi, eax
    ror edi, 19
    xor esi, edi
    shr eax, 10
    xor esi, eax                ; s1
    mov eax, [r15 + rcx*4 - 64] ; W[i-16]
    add eax, edx
    add eax, [r15 + rcx*4 - 28] ; W[i-7]
    add eax, esi
    mov [r15 + rcx*4], eax
    inc ecx
    cmp ecx, 64
    jne .w1
    mov r8d, [r13]              ; a
    mov r9d, [r13 + 4]          ; b
    mov r10d, [r13 + 8]         ; c
    mov r11d, [r13 + 12]        ; d
    mov esi, [r13 + 16]         ; e
    mov edi, [r13 + 20]         ; f
    mov ebp, [r13 + 24]         ; g
    mov ebx, [r13 + 28]         ; h
    lea r12, [rel cr_sha_k]
    xor ecx, ecx
.round:
    mov eax, esi                ; S1 = rotr6^rotr11^rotr25 (e)
    ror eax, 6
    mov edx, esi
    ror edx, 11
    xor eax, edx
    mov edx, esi
    ror edx, 25
    xor eax, edx
    mov edx, edi                ; ch = g ^ (e & (f ^ g))
    xor edx, ebp
    and edx, esi
    xor edx, ebp
    add eax, ebx                ; temp1 = h + S1 + ch + K[i] + W[i]
    add eax, edx
    add eax, [r12 + rcx*4]
    add eax, [r15 + rcx*4]
    mov edx, r8d                ; S0 = rotr2^rotr13^rotr22 (a)
    ror edx, 2
    mov r14d, r8d
    ror r14d, 13
    xor edx, r14d
    mov r14d, r8d
    ror r14d, 22
    xor edx, r14d
    mov r14d, r8d               ; maj = (a&b) ^ (a&c) ^ (b&c)
    and r14d, r9d
    mov ebx, r8d                ; h ya consumido: ebx de scratch
    and ebx, r10d
    xor r14d, ebx
    mov ebx, r9d
    and ebx, r10d
    xor r14d, ebx
    add edx, r14d               ; temp2 = S0 + maj
    mov ebx, ebp                ; h = g
    mov ebp, edi                ; g = f
    mov edi, esi                ; f = e
    mov esi, r11d               ; e = d + temp1
    add esi, eax
    mov r11d, r10d              ; d = c
    mov r10d, r9d               ; c = b
    mov r9d, r8d                ; b = a
    lea r8d, [rax + rdx]        ; a = temp1 + temp2
    inc ecx
    cmp ecx, 64
    jne .round
    add [r13], r8d
    add [r13 + 4], r9d
    add [r13 + 8], r10d
    add [r13 + 12], r11d
    add [r13 + 16], esi
    add [r13 + 20], edi
    add [r13 + 24], ebp
    add [r13 + 28], ebx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; sha256_hash: rsi=data, rcx=len, rdi=out32
; Marco: estado rsp+0 (32), W rsp+32 (256), cola rsp+288 (128) = 416
sha256_hash:
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi                ; cursor
    mov r13, rcx                ; restante
    mov r14, rdi                ; out
    mov r15, rcx                ; total
    sub rsp, 416
    lea rsi, [rel cr_sha_h]
    mov rdi, rsp
    mov ecx, 8
    rep movsd
.blocks:
    cmp r13, 64
    jb .tail
    mov rsi, r12
    mov rdi, rsp
    lea rdx, [rsp + 32]
    call cr_sha_block
    add r12, 64
    sub r13, 64
    jmp .blocks
.tail:
    lea rdi, [rsp + 288]
    mov rsi, r12
    mov rcx, r13
    rep movsb                   ; rdi = cola + restante
    mov byte [rdi], 0x80
    inc rdi
    lea rax, [rsp + 288 + 56]
    cmp r13, 56
    jb .pad
    lea rax, [rsp + 288 + 120]  ; no cabe la longitud: segundo bloque
.pad:
    cmp rdi, rax
    jae .len
    mov byte [rdi], 0
    inc rdi
    jmp .pad
.len:
    mov rax, r15
    shl rax, 3                  ; bits
    bswap rax
    mov [rdi], rax
    lea rsi, [rsp + 288]
    mov rdi, rsp
    lea rdx, [rsp + 32]
    call cr_sha_block
    cmp r13, 56
    jb .out
    lea rsi, [rsp + 288 + 64]
    mov rdi, rsp
    lea rdx, [rsp + 32]
    call cr_sha_block
.out:
    xor ecx, ecx
.ol:
    mov eax, [rsp + rcx*4]
    bswap eax
    mov [r14 + rcx*4], eax
    inc ecx
    cmp ecx, 8
    jne .ol
    mov rdi, rsp                ; borra estado/W/cola
    xor eax, eax
    mov ecx, 52
    rep stosq
    add rsp, 416
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; ============================ AES-128 ============================

; cr_aes_expand: rsi=key16, rdi=rk176. Solo caller-saved.
cr_aes_expand:
    sub rsp, 8
    mov rax, [rsi]
    mov [rdi], rax
    mov rax, [rsi + 8]
    mov [rdi + 8], rax
    lea r8, [rel cr_aes_sbox]
    lea r9, [rel cr_aes_rcon]
    mov ecx, 4                  ; palabra i = 4..43
.l:
    mov eax, [rdi + rcx*4 - 4]
    test cl, 3
    jnz .x
    ror eax, 8                  ; RotWord (bytes LE: b1,b2,b3,b0)
    mov [rsp], eax
    movzx eax, byte [rsp]       ; SubWord
    mov al, [r8 + rax]
    mov [rsp], al
    movzx eax, byte [rsp + 1]
    mov al, [r8 + rax]
    mov [rsp + 1], al
    movzx eax, byte [rsp + 2]
    mov al, [r8 + rax]
    mov [rsp + 2], al
    movzx eax, byte [rsp + 3]
    mov al, [r8 + rax]
    mov [rsp + 3], al
    mov eax, [rsp]
    mov edx, ecx
    shr edx, 2
    mov dl, [r9 + rdx - 1]      ; Rcon[i/4 - 1]
    xor al, dl
.x:
    xor eax, [rdi + rcx*4 - 16]
    mov [rdi + rcx*4], eax
    inc ecx
    cmp ecx, 44
    jne .l
    mov dword [rsp], 0
    add rsp, 8
    ret

; cr_aes_block: rsi=in16, rdi=out16, rdx=rk176 (solo cifra; GCM no necesita
; descifrar bloques). Estado rsp+0 (16), tmp rsp+16 (16). Preserva
; rbx, rbp, r12-r15.
cr_aes_block:
    push rbx
    push rbp
    push r12
    push r13
    sub rsp, 32
    mov rbx, rsp                ; estado (indice = col*4 + fila)
    mov rbp, rdx                ; rk, avanza 16 por ronda
    mov r12, rdi                ; out
    mov rax, [rsi]
    mov [rbx], rax
    mov rax, [rsi + 8]
    mov [rbx + 8], rax
    call .addrk
    mov r13d, 9
.rounds:
    call .sub
    call .shift
    call .mix
    add rbp, 16
    call .addrk
    dec r13d
    jnz .rounds
    call .sub
    call .shift
    add rbp, 16
    call .addrk
    mov rax, [rbx]
    mov [r12], rax
    mov rax, [rbx + 8]
    mov [r12 + 8], rax
    xor eax, eax                ; borra estado/tmp
    mov [rbx], rax
    mov [rbx + 8], rax
    mov [rbx + 16], rax
    mov [rbx + 24], rax
    add rsp, 32
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.addrk:
    mov rax, [rbx]
    xor rax, [rbp]
    mov [rbx], rax
    mov rax, [rbx + 8]
    xor rax, [rbp + 8]
    mov [rbx + 8], rax
    ret
.sub:
    lea rdx, [rel cr_aes_sbox]
    xor ecx, ecx
.sl:
    movzx eax, byte [rbx + rcx]
    mov al, [rdx + rax]
    mov [rbx + rcx], al
    inc ecx
    cmp ecx, 16
    jne .sl
    ret
.shift:                         ; fila r rota a la izquierda r
    mov rax, [rbx]
    mov [rbx + 16], rax
    mov rax, [rbx + 8]
    mov [rbx + 24], rax
    xor ecx, ecx                ; i = col*4 + fila
.hl:
    mov eax, ecx
    and eax, 3                  ; fila
    mov edx, ecx
    shr edx, 2                  ; col
    add edx, eax
    and edx, 3
    shl edx, 2
    add edx, eax                ; src = ((col+fila)&3)*4 + fila
    mov al, [rbx + 16 + rdx]
    mov [rbx + rcx], al
    inc ecx
    cmp ecx, 16
    jne .hl
    ret
.mix:                           ; por columna: r0=a0^t^xtime(a0^a1), etc.
    xor ecx, ecx
.ml:
    movzx r8d, byte [rbx + rcx]
    movzx r9d, byte [rbx + rcx + 1]
    movzx r10d, byte [rbx + rcx + 2]
    movzx r11d, byte [rbx + rcx + 3]
    mov eax, r8d
    xor eax, r9d
    xor eax, r10d
    xor eax, r11d               ; t
    mov edx, r8d
    xor edx, r9d
    CR_XTIME dl
    xor edx, r8d
    xor edx, eax
    mov [rbx + rcx], dl
    mov edx, r9d
    xor edx, r10d
    CR_XTIME dl
    xor edx, r9d
    xor edx, eax
    mov [rbx + rcx + 1], dl
    mov edx, r10d
    xor edx, r11d
    CR_XTIME dl
    xor edx, r10d
    xor edx, eax
    mov [rbx + rcx + 2], dl
    mov edx, r11d
    xor edx, r8d
    CR_XTIME dl
    xor edx, r11d
    xor edx, eax
    mov [rbx + rcx + 3], dl
    add ecx, 4
    cmp ecx, 16
    jne .ml
    ret

; ============================ GHASH ============================

; cr_ghash_block: rsi=bloque16, rdi=Y16 (in/out), rdx=H16
; Y = (Y ^ bloque) * H en GF(2^128), algoritmo bit a bit de SP 800-38D,
; sin ramas dependientes de datos. Preserva rbx, rbp, r12-r15.
cr_ghash_block:
    push r12
    mov rax, [rsi]
    xor rax, [rdi]
    bswap rax                   ; X alto (BE)
    mov rcx, [rsi + 8]
    xor rcx, [rdi + 8]
    bswap rcx                   ; X bajo
    mov r8, [rdx]
    bswap r8                    ; V = H alto
    mov r9, [rdx + 8]
    bswap r9                    ; V bajo
    xor r10d, r10d              ; Z = 0
    xor r11d, r11d
    mov r12d, 128
.l:
    mov rsi, rax
    sar rsi, 63                 ; mascara si bit actual de X = 1
    mov rdx, rsi
    and rdx, r8
    xor r10, rdx                ; Z ^= V si toca
    and rsi, r9
    xor r11, rsi
    shl rcx, 1                  ; X <<= 1
    rcl rax, 1
    mov rsi, r9                 ; mascara de reduccion si V LSB = 1
    shl rsi, 63
    sar rsi, 63
    mov rdx, r8
    shl rdx, 63                 ; bit bajo de V alto -> bit alto de V bajo
    shr r9, 1                   ; V >>= 1
    or r9, rdx
    shr r8, 1
    mov rdx, 0xe100000000000000 ; R = 11100001 || 0^120
    and rdx, rsi
    xor r8, rdx
    dec r12d
    jnz .l
    bswap r10
    mov [rdi], r10
    bswap r11
    mov [rdi + 8], r11
    pop r12
    ret

; cr_ghash_absorb: rsi=data, rcx=len, rdi=Y16, rdx=H16
; Bloques completos + cola parcial rellenada con ceros; len=0 no absorbe.
; Preserva rbx, rbp, r12-r15.
cr_ghash_absorb:
    push rbx
    push rbp
    push r12
    push r13
    sub rsp, 16
    mov rbx, rsi
    mov rbp, rcx
    mov r12, rdi
    mov r13, rdx
.full:
    cmp rbp, 16
    jb .part
    mov rsi, rbx
    mov rdi, r12
    mov rdx, r13
    call cr_ghash_block
    add rbx, 16
    sub rbp, 16
    jmp .full
.part:
    test rbp, rbp
    jz .done
    xor eax, eax
    mov [rsp], rax
    mov [rsp + 8], rax
    mov rsi, rbx
    mov rdi, rsp
    mov rcx, rbp
    rep movsb
    mov rsi, rsp
    mov rdi, r12
    mov rdx, r13
    call cr_ghash_block
.done:
    add rsp, 16
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ============================ GCM ============================

; cr_ctr: rsi=in, rdi=out, rcx=len, rdx=rk176, r8=bloque contador (J0, se
; muta), r9=keystream scratch16. inc32 BE antes de cada bloque.
; Preserva rbx, rbp, r12-r15.
cr_ctr:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rbx, rsi
    mov rbp, rdi
    mov r12, rcx
    mov r13, rdx
    mov r14, r8
    mov r15, r9
.l:
    test r12, r12
    jz .done
    mov eax, [r14 + 12]
    bswap eax
    inc eax
    bswap eax
    mov [r14 + 12], eax
    mov rsi, r14
    mov rdi, r15
    mov rdx, r13
    call cr_aes_block
    mov rcx, r12
    cmp rcx, 16
    jbe .n
    mov ecx, 16
.n:
    xor edx, edx
.x:
    mov al, [rbx + rdx]
    xor al, [r15 + rdx]
    mov [rbp + rdx], al
    inc rdx
    cmp rdx, rcx
    jne .x
    add rbx, rcx
    add rbp, rcx
    sub r12, rcx
    jmp .l
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; aes128_gcm: ver ABI en cabecera.
; Marco (288): rk rsp+0 (176), H +176, Y +192, contador +208,
; keystream +224, bloque-longitudes +240, mascara tag +256,
; modo +272 (byte), nonce ptr +280.
aes128_gcm:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov rbx, rsi                ; in (luego: texto cifrado para GHASH)
    mov rbp, rdi                ; out
    mov r12, rcx                ; len
    mov r13, r9                 ; aad
    mov r14, [rsp + 56]         ; aad_len  ([rsp+8] al entrar)
    mov r15, [rsp + 64]         ; tag      ([rsp+16] al entrar)
    sub rsp, 288
    mov [rsp + 272], al         ; modo
    mov [rsp + 280], r8         ; nonce
    mov rsi, rdx                ; key
    mov rdi, rsp
    call cr_aes_expand
    xor eax, eax                ; H = AES_K(0^128)
    mov [rsp + 224], rax
    mov [rsp + 232], rax
    lea rsi, [rsp + 224]
    lea rdi, [rsp + 176]
    mov rdx, rsp
    call cr_aes_block
    mov rsi, [rsp + 280]        ; J0 = nonce || 0x00000001
    lea rdi, [rsp + 208]
    mov ecx, 12
    rep movsb
    mov dword [rsp + 220], 0x01000000
    lea rsi, [rsp + 208]        ; mascara = AES_K(J0)
    lea rdi, [rsp + 256]
    mov rdx, rsp
    call cr_aes_block
    xor eax, eax                ; Y = 0
    mov [rsp + 192], rax
    mov [rsp + 200], rax
    mov rax, r14                ; bloque longitudes: aad_bits || len_bits
    shl rax, 3
    bswap rax
    mov [rsp + 240], rax
    mov rax, r12
    shl rax, 3
    bswap rax
    mov [rsp + 248], rax
    cmp byte [rsp + 272], 0
    je .absorb                  ; descifrar: GHASH sobre in, verificar, CTR
    mov rsi, rbx                ; cifrar: CTR primero
    mov rdi, rbp
    mov rcx, r12
    mov rdx, rsp
    lea r8, [rsp + 208]
    lea r9, [rsp + 224]
    call cr_ctr
    mov rbx, rbp                ; GHASH sobre out
.absorb:
    mov rsi, r13
    mov rcx, r14
    lea rdi, [rsp + 192]
    lea rdx, [rsp + 176]
    call cr_ghash_absorb
    mov rsi, rbx
    mov rcx, r12
    lea rdi, [rsp + 192]
    lea rdx, [rsp + 176]
    call cr_ghash_absorb
    lea rsi, [rsp + 240]
    lea rdi, [rsp + 192]
    lea rdx, [rsp + 176]
    call cr_ghash_block
    cmp byte [rsp + 272], 0
    je .verify
    mov rax, [rsp + 192]        ; tag = Y ^ mascara
    xor rax, [rsp + 256]
    mov [r15], rax
    mov rax, [rsp + 200]
    xor rax, [rsp + 264]
    mov [r15 + 8], rax
    mov al, 1
    jmp .out
.verify:                        ; comparacion sin salida anticipada
    xor eax, eax
    xor ecx, ecx
.vl:
    movzx edx, byte [rsp + rcx + 192]
    xor dl, [rsp + rcx + 256]
    xor dl, [r15 + rcx]
    or al, dl
    inc ecx
    cmp ecx, 16
    jne .vl
    test al, al
    jnz .fail
    mov rsi, rbx                ; ok: CTR in -> out
    mov rdi, rbp
    mov rcx, r12
    mov rdx, rsp
    lea r8, [rsp + 208]
    lea r9, [rsp + 224]
    call cr_ctr
    mov al, 1
    jmp .out
.fail:
    xor eax, eax                ; out intacto
.out:
    mov bl, al                  ; borra marco (rk, H, mascara...)
    mov rdi, rsp
    xor eax, eax
    mov ecx, 36
    rep stosq
    mov al, bl
    add rsp, 288
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; ============================ Tablas ============================

cr_sha_h:
    dd 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    dd 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
cr_sha_k:
    dd 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    dd 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    dd 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    dd 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    dd 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    dd 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    dd 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    dd 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    dd 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    dd 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    dd 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    dd 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    dd 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    dd 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    dd 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    dd 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
cr_aes_rcon:
    db 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36
cr_aes_sbox:
    db 0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76
    db 0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0
    db 0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15
    db 0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75
    db 0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84
    db 0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf
    db 0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8
    db 0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2
    db 0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73
    db 0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb
    db 0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79
    db 0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08
    db 0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a
    db 0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e
    db 0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf
    db 0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
