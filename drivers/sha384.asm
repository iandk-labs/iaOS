; drivers/sha384.asm - SHA-384 (nucleo SHA-512, IV propio, salida 48 B) v6.1c
; sha384_hash: rsi=data, rcx=len, rdi=out48. Sin estado global.
; Preserva rbx, rbp, r12..r15.
[BITS 64]

sha384_iv:
    dq 0xCBBB9D5DC1059ED8, 0x629A292A367CD507
    dq 0x9159015A3070DD17, 0x152FECD8F70E5939
    dq 0x67332667FFC00B31, 0x8EB44A8768581511
    dq 0xDB0C2E0D64F98FA7, 0x47B5481DBEFA4FA4
sha512_k:
    dq 0x428A2F98D728AE22, 0x7137449123EF65CD, 0xB5C0FBCFEC4D3B2F, 0xE9B5DBA58189DBBC
    dq 0x3956C25BF348B538, 0x59F111F1B605D019, 0x923F82A4AF194F9B, 0xAB1C5ED5DA6D8118
    dq 0xD807AA98A3030242, 0x12835B0145706FBE, 0x243185BE4EE4B28C, 0x550C7DC3D5FFB4E2
    dq 0x72BE5D74F27B896F, 0x80DEB1FE3B1696B1, 0x9BDC06A725C71235, 0xC19BF174CF692694
    dq 0xE49B69C19EF14AD2, 0xEFBE4786384F25E3, 0x0FC19DC68B8CD5B5, 0x240CA1CC77AC9C65
    dq 0x2DE92C6F592B0275, 0x4A7484AA6EA6E483, 0x5CB0A9DCBD41FBD4, 0x76F988DA831153B5
    dq 0x983E5152EE66DFAB, 0xA831C66D2DB43210, 0xB00327C898FB213F, 0xBF597FC7BEEF0EE4
    dq 0xC6E00BF33DA88FC2, 0xD5A79147930AA725, 0x06CA6351E003826F, 0x142929670A0E6E70
    dq 0x27B70A8546D22FFC, 0x2E1B21385C26C926, 0x4D2C6DFC5AC42AED, 0x53380D139D95B3DF
    dq 0x650A73548BAF63DE, 0x766A0ABB3C77B2A8, 0x81C2C92E47EDAEE6, 0x92722C851482353B
    dq 0xA2BFE8A14CF10364, 0xA81A664BBC423001, 0xC24B8B70D0F89791, 0xC76C51A30654BE30
    dq 0xD192E819D6EF5218, 0xD69906245565A910, 0xF40E35855771202A, 0x106AA07032BBD1B8
    dq 0x19A4C116B8D2D0C8, 0x1E376C085141AB53, 0x2748774CDF8EEB99, 0x34B0BCB5E19B48A8
    dq 0x391C0CB3C5C95A63, 0x4ED8AA4AE3418ACB, 0x5B9CCA4F7763E373, 0x682E6FF3D6B2B8A3
    dq 0x748F82EE5DEFB2FC, 0x78A5636F43172F60, 0x84C87814A1F0AB72, 0x8CC702081A6439EC
    dq 0x90BEFFFA23631E28, 0xA4506CEBDE82BDE9, 0xBEF9A3F7B2C67915, 0xC67178F2E372532B
    dq 0xCA273ECEEA26619C, 0xD186B8C721C0C207, 0xEADA7DD6CDE0EB1E, 0xF57D4F7FEE6ED178
    dq 0x06F067AA72176FBA, 0x0A637DC5A2C898A6, 0x113F9804BEF90DAE, 0x1B710B35131C471B
    dq 0x28DB77F523047D84, 0x32CAAB7B40C72493, 0x3C9EBE0A15C9BEBC, 0x431D67C49C100D4C
    dq 0x4CC5D4BECB3E42B6, 0x597F299CFC657E2A, 0x5FCB6FAB3AD6FAEC, 0x6C44198C4A475817

; sha384_compress: rsi=bloque128, rdi=estado8q (interno)
sha384_compress:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 640
    mov rbp, rdi
    xor ecx, ecx
.w0:
    mov rax, [rsi + rcx*8]
    bswap rax
    mov [rsp + rcx*8], rax
    inc ecx
    cmp ecx, 16
    jb .w0
.w1:
    lea rdx, [rcx - 15]
    mov rax, [rsp + rdx*8]
    mov rbx, rax
    ror rbx, 1
    mov rdx, rax
    ror rdx, 8
    xor rbx, rdx
    shr rax, 7
    xor rbx, rax
    lea rdx, [rcx - 2]
    mov rax, [rsp + rdx*8]
    mov rdx, rax
    ror rdx, 19
    mov r9, rax
    ror r9, 61
    xor rdx, r9
    shr rax, 6
    xor rdx, rax
    lea rax, [rcx - 16]
    mov rax, [rsp + rax*8]
    add rax, rbx
    lea r9, [rcx - 7]
    add rax, [rsp + r9*8]
    add rax, rdx
    mov [rsp + rcx*8], rax
    inc ecx
    cmp ecx, 80
    jb .w1
    mov r8, [rbp]
    mov r9, [rbp + 8]
    mov r10, [rbp + 16]
    mov r11, [rbp + 24]
    mov r12, [rbp + 32]
    mov r13, [rbp + 40]
    mov r14, [rbp + 48]
    mov r15, [rbp + 56]
    xor ecx, ecx
.round:
    mov rax, r12
    ror rax, 14
    mov rdx, r12
    ror rdx, 18
    xor rax, rdx
    mov rdx, r12
    ror rdx, 41
    xor rax, rdx
    mov rdx, r12
    and rdx, r13
    mov rbx, r12
    not rbx
    and rbx, r14
    xor rdx, rbx
    add rax, r15
    add rax, rdx
    lea rdx, [rel sha512_k]
    add rax, [rdx + rcx*8]
    add rax, [rsp + rcx*8]
    mov rdx, r8
    ror rdx, 28
    mov rbx, r8
    ror rbx, 34
    xor rdx, rbx
    mov rbx, r8
    ror rbx, 39
    xor rdx, rbx
    mov rbx, r8
    and rbx, r9
    push rax
    mov rax, r8
    and rax, r10
    xor rbx, rax
    mov rax, r9
    and rax, r10
    xor rbx, rax
    add rdx, rbx
    pop rax
    mov r15, r14
    mov r14, r13
    mov r13, r12
    mov r12, r11
    add r12, rax
    mov r11, r10
    mov r10, r9
    mov r9, r8
    lea r8, [rax + rdx]
    inc ecx
    cmp ecx, 80
    jb .round
    add [rbp], r8
    add [rbp + 8], r9
    add [rbp + 16], r10
    add [rbp + 24], r11
    add [rbp + 32], r12
    add [rbp + 40], r13
    add [rbp + 48], r14
    add [rbp + 56], r15
    add rsp, 640
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; sha384_hash: rsi=data, rcx=len, rdi=out48
sha384_hash:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    sub rsp, 64 + 128
    mov r12, rsi
    mov r13, rcx
    mov r14, rcx
    mov rbp, rdi
    lea rsi, [rel sha384_iv]
    mov rdi, rsp
    mov rcx, 8
    cld
    rep movsq
.full:
    cmp r13, 128
    jb .tail
    mov rsi, r12
    mov rdi, rsp
    call sha384_compress
    add r12, 128
    sub r13, 128
    jmp .full
.tail:
    lea rdi, [rsp + 64]
    xor eax, eax
    mov rcx, 16
    rep stosq
    mov rsi, r12
    lea rdi, [rsp + 64]
    mov rcx, r13
    rep movsb
    lea rax, [rsp + 64]
    mov byte [rax + r13], 0x80
    cmp r13, 112
    jb .one
    lea rsi, [rsp + 64]
    mov rdi, rsp
    call sha384_compress
    lea rdi, [rsp + 64]
    xor eax, eax
    mov rcx, 16
    rep stosq
.one:
    mov rax, r14
    shl rax, 3
    bswap rax
    mov [rsp + 64 + 120], rax
    lea rsi, [rsp + 64]
    mov rdi, rsp
    call sha384_compress
    xor ecx, ecx
.out48:
    mov rax, [rsp + rcx*8]
    bswap rax
    mov [rbp + rcx*8], rax
    inc ecx
    cmp ecx, 6
    jb .out48
    add rsp, 64 + 128
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
