; drivers/x509.asm - Verificador X.509 ECDSA P-256 + SHA-256 (sin recursion)
; ABI:
;   x509_verify_chain: rsi=cert_msg(TLS 1.3), ecx=len, rdi=host_z, r8=out_pub64
;                      -> al=1 ok, al=0 error (ah=1..9)
;   tls_verify_cv:     rsi=cv_body(alg2+len2+DER), eax=len, rdi=leaf_pub64, rdx=hash32
;                      -> al=1 ok, al=0 fallo
; v6.1a ajustes sobre la salchicha: dec2 ya no pisa r10 (acumulador de
; fecha en x509_parse_time), certificate_list acotada al mensaje,
; algoritmo externo comprobado, EKU serverAuth si viene, caducidad de
; la raiz del store (entrada 104 B: hash32+pub64+expira64).
[BITS 64]

X509_MAX_DEPTH  equ 4
X509_SZ         equ 0x468
; +0x00 tbs_ptr +0x08 tbs_len +0x10 iss_ptr +0x18 iss_len
; +0x20 sub_ptr +0x28 sub_len +0x30 keydesc(536, ver rsa.asm)
; +0x248 sig_mode(1 PKCS1,2 PSS,3 ECDSA) +0x250 saltlen
; +0x258 siglen +0x260 sig(512) +0x460 is_ca +0x461 host_ok +0x462 eku_bad

oid_ec_pub:   db 0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01
oid_p256:     db 0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07
oid_p384:     db 0x2B,0x81,0x04,0x00,0x22
oid_ecdsa256: db 0x2A,0x86,0x48,0xCE,0x3D,0x04,0x03,0x02
oid_ecdsa384: db 0x2A,0x86,0x48,0xCE,0x3D,0x04,0x03,0x03
oid_bc:       db 0x55,0x1D,0x13
oid_san:      db 0x55,0x1D,0x11
oid_eku:      db 0x55,0x1D,0x25
oid_srv_auth: db 0x2B,0x06,0x01,0x05,0x05,0x07,0x03,0x01
oid_rsa:      db 0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x01
oid_pkcs1_256: db 0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x0B
oid_pss:      db 0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x0A
oid_sha256:   db 0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01
oid_mgf1:     db 0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x08

tls_cv_prefix: db "TLS 1.3, server CertificateVerify", 0

x509_memeq:                     ; rsi, rdi, rcx -> al=1 iguales
    push rcx
    push rsi
    push rdi
.l:
    test rcx, rcx
    jz .yes
    mov al, [rsi]
    cmp al, [rdi]
    jne .no
    inc rsi
    inc rdi
    dec rcx
    jmp .l
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    ret

; CMOS RTC -> rax = YYYYMMDDHHMMSS (0 si <2024). OJO: se asume RTC en
; UTC; si el PC lo lleva en hora local, la validez se juzga con ese
; desfase (chirrid documentado, REVISION-V61A.md).

; parse_sig_alg: rdi=struct, rdx=valor SEQ algoritmo, rcx=len
; -> al=1/0, ah=2 si no. Fija/compara sig_mode+saltlen del struct.
; ECDSA-SHA256, PKCS1-SHA256 o PSS(SHA256,MGF1-SHA256,salt,trailer1).
parse_sig_alg:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov rsi, rdx
    lea r12, [rdx + rcx]        ; fin
    call der_tlv                ; OID
    cmp al, 0x06
    jne .bad
    cmp rsi, r12
    ja .bad
    mov r13, rsi                ; tras OID (params o fin)
    mov r14, rcx                ; oid len
    cmp rcx, 8
    jne .try_rsa
    mov rsi, rdx
    lea rdi, [rel oid_ecdsa256]
    call x509_memeq
    test al, al
    jnz .ecdsa256_ok
    mov rsi, rdx
    lea rdi, [rel oid_ecdsa384]
    call x509_memeq
    test al, al
    jz .try_rsa
    mov rax, 4                  ; v6.1c ECDSA-SHA384
    mov rcx, -1
    jmp .store
.ecdsa256_ok:
    mov rax, 3
    mov rcx, -1
    jmp .store
.try_rsa:
    cmp r14, 9
    jne .bad
    push rdx
    mov rsi, rdx
    lea rdi, [rel oid_pkcs1_256]
    mov rcx, 9
    call x509_memeq
    pop rdx
    test al, al
    jz .try_pss
    mov rax, 1
    mov rcx, -1
    jmp .store
.try_pss:
    mov rsi, rdx
    lea rdi, [rel oid_pss]
    mov rcx, 9
    call x509_memeq
    test al, al
    jz .bad
    ; params: SEQ obligatoria en la practica (defectos SHA1 no valen)
    cmp r13, r12
    jae .bad
    mov rsi, r13
    call der_tlv
    cmp al, 0x30
    jne .bad
    cmp rsi, r12
    jne .bad
    mov rsi, rdx
    lea r12, [rdx + rcx]        ; fin params
    xor r13d, r13d              ; flags hash|mgf, salt en pila
    push 20                     ; saltlen defecto RFC
    push 0                      ; flags
.pl:
    cmp rsi, r12
    jae .pdone
    call der_tlv                ; [n] EXPLICIT
    cmp rsi, r12
    ja .pbad
    push rsi                    ; siguiente
    cmp al, 0xA0
    je .phash
    cmp al, 0xA1
    je .pmgf
    cmp al, 0xA2
    je .psalt
    cmp al, 0xA3
    je .ptrailer
    jmp .pbad2
.phash:
    mov rsi, rdx
    lea r8, [rdx + rcx]
    call der_tlv
    cmp al, 0x30
    jne .pbad2
    cmp rsi, r8
    jne .pbad2
    mov rsi, rdx
    call der_tlv
    cmp al, 0x06
    jne .pbad2
    cmp rcx, 9
    jne .pbad2
    mov rsi, rdx
    lea rdi, [rel oid_sha256]
    call x509_memeq
    test al, al
    jz .pbad2
    or qword [rsp + 8], 1
    jmp .pnext
.pmgf:
    mov rsi, rdx
    lea r8, [rdx + rcx]
    call der_tlv
    cmp al, 0x30
    jne .pbad2
    cmp rsi, r8
    jne .pbad2
    mov rsi, rdx
    lea r8, [rdx + rcx]
    call der_tlv
    cmp al, 0x06
    jne .pbad2
    cmp rcx, 9
    jne .pbad2
    push rsi
    mov rsi, rdx
    lea rdi, [rel oid_mgf1]
    call x509_memeq
    pop rsi
    test al, al
    jz .pbad2
    call der_tlv                ; SEQ hash MGF
    cmp al, 0x30
    jne .pbad2
    cmp rsi, r8
    jne .pbad2
    mov rsi, rdx
    call der_tlv
    cmp al, 0x06
    jne .pbad2
    cmp rcx, 9
    jne .pbad2
    mov rsi, rdx
    lea rdi, [rel oid_sha256]
    call x509_memeq
    test al, al
    jz .pbad2
    or qword [rsp + 8], 2
    jmp .pnext
.psalt:
    mov rsi, rdx
    call der_tlv
    cmp al, 0x02
    jne .pbad2
    cmp rcx, 2
    ja .pbad2
    xor eax, eax
    xor r8d, r8d
.sl:
    cmp r8, rcx
    jae .sdone
    shl eax, 8
    movzx r9d, byte [rdx + r8]
    or eax, r9d
    inc r8
    jmp .sl
.sdone:
    cmp eax, 512
    ja .pbad2
    mov [rsp + 16], rax
    jmp .pnext
.ptrailer:
    mov rsi, rdx
    call der_tlv
    cmp al, 0x02
    jne .pbad2
    cmp rcx, 1
    jne .pbad2
    cmp byte [rdx], 1
    jne .pbad2
.pnext:
    pop rsi
    jmp .pl
.pdone:
    pop rax                     ; flags
    pop rcx                     ; saltlen
    cmp rax, 3
    jne .bad
    mov rax, 2
    jmp .store
.pbad2:
    pop rsi
.pbad:
    add rsp, 16
.bad:
    mov ah, 2
    xor eax, eax
    mov ah, 2
    jmp .out
.store:
    cmp qword [rbx + 0x248], 0
    je .set
    cmp [rbx + 0x248], rax
    jne .bad
    cmp [rbx + 0x250], rcx
    jne .bad
    jmp .ok
.set:
    mov [rbx + 0x248], rax
    mov [rbx + 0x250], rcx
.ok:
    mov eax, 1
.out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; x509_verify_sig: rsi=tbs, rcx=tbs_len, rdi=keydesc emisor,
; rdx=struct cert -> al=1/0. v6.1c: hashea segun sig_mode
; (1 PKCS1-SHA256, 2 PSS-SHA256, 3 ECDSA-SHA256, 4 ECDSA-SHA384)
; y despacha por kind de clave (1 P-256, 2 RSA, 3 P-384).
x509_verify_sig:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 160                ; hash64 + sig P-256 compacta96
    mov rbx, rdx                ; struct
    mov r12, rdi                ; keydesc
    mov r13, rsi
    mov r14, rcx
    cmp qword [rbx + 0x248], 4
    je .sha384
    ; SHA256 a rsp+16 (deja 16 B de cero delante para P-384)
    xor eax, eax
    mov [rsp], rax
    mov [rsp + 8], rax
    mov rsi, r13
    mov rcx, r14
    lea rdi, [rsp + 16]
    call qword [rel imp_ov2_sha256]
    cmp qword [rbx + 0x248], 3
    je .ecdsa256
    cmp qword [r12], 2
    jne .no
    lea rsi, [rsp + 16]
    mov rdi, r12
    lea rdx, [rbx + 0x260]
    mov rcx, [rbx + 0x258]
    mov r8, [rbx + 0x248]
    mov r9, [rbx + 0x250]
    call rsa_verify
    jmp .out
.ecdsa256:
    cmp qword [r12], 1
    je .p256_256
    cmp qword [r12], 3
    jne .no
    mov rsi, rsp                ; hash48 = 16 ceros || SHA256
    lea rdi, [r12 + 24]
    lea rdx, [rbx + 0x260]
    call p384_verify_ecdsa
    jmp .out
.p256_256:
    call .compact_p256
    lea rsi, [rsp + 16]
    lea rdi, [r12 + 24]
    lea rdx, [rsp + 64]
    call p256_verify_ecdsa
    jmp .out
.sha384:
    mov rsi, r13
    mov rcx, r14
    mov rdi, rsp
    call sha384_hash
    cmp qword [r12], 3
    je .p384_384
    cmp qword [r12], 1
    jne .no
    call .compact_p256
    mov rsi, rsp                ; z = 32 B izquierdos del SHA384
    lea rdi, [r12 + 24]
    lea rdx, [rsp + 64]
    call p256_verify_ecdsa
    jmp .out
.p384_384:
    mov rsi, rsp
    lea rdi, [r12 + 24]
    lea rdx, [rbx + 0x260]
    call p384_verify_ecdsa
    jmp .out
.compact_p256:                  ; sig slots48 -> rsp+64+8 (ret addr)
    lea rsi, [rbx + 0x260 + 16]
    lea rdi, [rsp + 72]
    mov rcx, 32
    cld
    rep movsb
    lea rsi, [rbx + 0x260 + 64]
    lea rdi, [rsp + 104]
    mov rcx, 32
    rep movsb
    ret
.no:
    xor eax, eax
.out:
    add rsp, 160
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

x509_rtc_now:
    push rbx
    push rcx
    push rdx
    mov ecx, 100000
.uip:
    mov al, 0x0A
    out 0x70, al
    in al, 0x71
    test al, 0x80
    jz .rd
    pause
    dec ecx
    jnz .uip
.rd:
    mov al, 0x0B
    out 0x70, al
    in al, 0x71
    mov bl, al
    mov al, 0x09
    call .reg
    add eax, 2000
    cmp eax, 2024
    jb .bad
    imul rax, 100
    mov ecx, eax
    push rcx
    mov al, 0x08
    call .reg
    pop rcx
    add rcx, rax
    imul rcx, 100
    push rcx
    mov al, 0x07
    call .reg
    pop rcx
    add rcx, rax
    imul rcx, 100
    push rcx
    mov al, 0x04
    call .reg
    pop rcx
    add rcx, rax
    imul rcx, 100
    push rcx
    mov al, 0x02
    call .reg
    pop rcx
    add rcx, rax
    imul rcx, 100
    push rcx
    mov al, 0x00
    call .reg
    pop rcx
    add rax, rcx
    jmp .out
.reg:
    out 0x70, al
    in al, 0x71
    movzx eax, al
    test bl, 4
    jnz .r_ok
    mov edx, eax
    shr edx, 4
    imul edx, 10
    and eax, 15
    add eax, edx
.r_ok:
    ret
.bad:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    pop rbx
    ret

; der_tlv: rsi=ptr, r12=end -> al=tag, rdx=val_ptr, rcx=val_len, rsi=next (CF=1 error)
der_tlv:
    cmp rsi, r12
    jae .err
    movzx eax, byte [rsi]
    inc rsi
    cmp rsi, r12
    jae .err
    movzx ecx, byte [rsi]
    inc rsi
    test cl, 0x80
    jz .got_len
    and cl, 0x7F
    jz .err
    cmp cl, 3
    ja .err
    push rbx
    xor ebx, ebx
.lbyte:
    cmp rsi, r12
    jae .err_p
    movzx edx, byte [rsi]
    inc rsi
    shl ebx, 8
    or ebx, edx
    dec cl
    jnz .lbyte
    mov ecx, ebx
    pop rbx
.got_len:
    mov rdx, rsi
    lea r11, [rsi + rcx]
    cmp r11, r12
    ja .err
    mov rsi, r11
    clc
    ret
.err_p:
    pop rbx
.err:
    stc
    ret

; INTEGER positivo DER (rdx=val, rcx=len) -> rdi=out32(BE) (CF=1 error)
der_int32:
    test rcx, rcx
    jz .err
    test byte [rdx], 0x80
    jnz .err
    cmp byte [rdx], 0
    jne .chk
    cmp rcx, 1
    je .chk
    inc rdx
    dec rcx
    test byte [rdx], 0x80
    jz .err
.chk:
    cmp rcx, 32
    ja .err
    push rcx
    push rsi
    push rdi
    xor eax, eax
    mov r8, 32
    sub r8, rcx
    mov rcx, r8
    rep stosb
    pop rdi
    pop rsi
    pop rcx
    push rdi
    add rdi, r8
    push rsi
    mov rsi, rdx
    rep movsb
    pop rsi
    pop rdi
    clc
    ret
.err:
    stc
    ret

; SEQUENCE { INTEGER r, INTEGER s } (rsi=ptr, rcx=len) -> rdi=out64 (CF=1 error)
der_ecdsa_sig:
    push r12
    push rdx
    push rcx
    push rdi
    lea r12, [rsi + rcx]
    call der_tlv
    jc .err
    cmp al, 0x30
    jne .err
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .err
    cmp al, 0x02
    jne .err
    push rsi
    push r12
    mov rdi, [rsp + 16]
    call der_int32
    pop r12
    pop rsi
    jc .err
    call der_tlv
    jc .err
    cmp al, 0x02
    jne .err
    mov rdi, [rsp]
    add rdi, 32
    call der_int32
    jc .err
    cmp rsi, r12
    jne .err
    clc
    jmp .out
.err:
    stc
.out:
    pop rdi
    pop rcx
    pop rdx
    pop r12
    ret

; INTEGER positivo DER -> rdi=out48(BE) (CF=1 error) v6.1c
der_int48:
    test rcx, rcx
    jz .err
    test byte [rdx], 0x80
    jnz .err
    cmp byte [rdx], 0
    jne .chk
    cmp rcx, 1
    je .chk
    inc rdx
    dec rcx
    test byte [rdx], 0x80
    jz .err
.chk:
    cmp rcx, 48
    ja .err
    push rcx
    push rsi
    push rdi
    xor eax, eax
    mov r8, 48
    sub r8, rcx
    mov rcx, r8
    cld
    rep stosb
    pop rdi
    pop rsi
    pop rcx
    push rdi
    add rdi, r8
    push rsi
    mov rsi, rdx
    rep movsb
    pop rsi
    pop rdi
    clc
    ret
.err:
    stc
    ret

; SEQUENCE { INTEGER r, INTEGER s } -> rdi=out96 (CF=1 error) v6.1c
der_ecdsa_sig48:
    push r12
    push rdx
    push rcx
    push rdi
    lea r12, [rsi + rcx]
    call der_tlv
    jc .err
    cmp al, 0x30
    jne .err
    cmp rsi, r12
    jne .err
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .err
    cmp al, 0x02
    jne .err
    push rsi
    push r12
    mov rdi, [rsp + 16]
    call der_int48
    pop r12
    pop rsi
    jc .err
    call der_tlv
    jc .err
    cmp al, 0x02
    jne .err
    mov rdi, [rsp]
    add rdi, 48
    call der_int48
    jc .err
    cmp rsi, r12
    jne .err
    clc
    jmp .out
.err:
    stc
.out:
    pop rdi
    pop rcx
    pop rdx
    pop r12
    ret

; digito ASCII par [rsi..rsi+1] -> al=0..99 (CF=1 error)
; v6.1a: usa edx (literal de Quique), NO r10d: r10 es el
; acumulador de fecha en x509_parse_time y dec2 lo pisaba
dec2:
    movzx eax, byte [rsi]
    sub al, '0'
    cmp al, 9
    ja .err
    imul eax, 10
    movzx edx, byte [rsi + 1]
    sub dl, '0'
    cmp dl, 9
    ja .err
    add eax, edx
    add rsi, 2
    clc
    ret
.err:
    stc
    ret

; UTCTime/GeneralizedTime: al=tag, rdx=ptr, rcx=len -> rax=YYYYMMDDHHMMSS
x509_parse_time:
    push rsi
    push rbx
    mov rsi, rdx
    cmp al, 0x17
    je .utc
    cmp al, 0x18
    jne .err
    cmp rcx, 15
    jb .err
    call dec2
    jc .err
    imul ebx, eax, 100
    call dec2
    jc .err
    add ebx, eax
    jmp .rest
.utc:
    cmp rcx, 13
    jb .err
    call dec2
    jc .err
    mov ebx, eax
    cmp ebx, 50
    jae .c19
    add ebx, 2000
    jmp .rest
.c19:
    add ebx, 1900
.rest:
    mov r10, rbx
    mov r11d, 5
.pair:
    call dec2
    jc .err
    imul r10, 100
    add r10, rax
    dec r11d
    jnz .pair
    cmp byte [rsi], 'Z'
    jne .err
    mov rax, r10
    clc
    jmp .out
.err:
    stc
.out:
    pop rbx
    pop rsi
    ret

; Hostname exacto o wildcard *.dom (una etiqueta), sin caso ASCII
; rsi=pattern, rcx=pat_len, rdi=host_z -> al=1 match
x509_host_match:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    xor edx, edx
.hl:
    cmp byte [rdi + rdx], 0
    je .hd
    inc edx
    jmp .hl
.hd:
    cmp rcx, 3
    jb .exact
    cmp word [rsi], '*.'
    jne .exact
    xor r8d, r8d
.dot:
    cmp r8d, edx
    jae .no
    cmp byte [rdi + r8], '.'
    je .got_dot
    inc r8d
    jmp .dot
.got_dot:
    test r8d, r8d
    jz .no
    add rsi, 1
    dec rcx
    add rdi, r8
    sub edx, r8d
.exact:
    cmp rcx, rdx
    jne .no
    xor r8d, r8d
.cmp:
    cmp r8d, ecx
    jae .yes
    mov al, [rsi + r8]
    mov bl, [rdi + r8]
    cmp al, 'A'
    jb .a1
    cmp al, 'Z'
    ja .a1
    add al, 32
.a1:
    cmp bl, 'A'
    jb .b1
    cmp bl, 'Z'
    ja .b1
    add bl, 32
.b1:
    cmp al, bl
    jne .no
    inc r8d
    jmp .cmp
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Parsea 1 cert DER [rsi..rsi+rcx) -> rbx=struct, r14=rtc_now, r15=host_z
; al=1 ok, al=0 (ah=err: 1 DER, 2 algo, 3 tiempo)
x509_parse_one:
    push r12
    push r13
    push rdi
    push rsi
    push rcx
    lea r12, [rsi + rcx]
    xor eax, eax
    mov rdi, rbx
    mov rcx, X509_SZ
    cld
    rep stosb
    call der_tlv
    jc .e_der
    cmp al, 0x30
    jne .e_der
    cmp rsi, r12                ; v6.1a: sin basura tras el cert
    jne .e_der
    mov rsi, rdx
    lea r12, [rdx + rcx]
    mov [rbx + 0x00], rsi
    call der_tlv
    jc .e_der
    cmp al, 0x30
    jne .e_der
    mov rax, rsi
    sub rax, [rbx + 0x00]
    mov [rbx + 0x08], rax
    push rsi
    push r12
    mov rsi, rdx
    lea r12, [rdx + rcx]
    cmp rsi, r12
    jae .e_der_p
    cmp byte [rsi], 0xA0
    jne .no_ver
    call der_tlv
    jc .e_der_p
.no_ver:
    call der_tlv                ; serial
    jc .e_der_p
    cmp al, 0x02
    jne .e_der_p
    call der_tlv                ; signature alg (dentro tbs)
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    push rsi
    push r12
    mov rdi, rbx
    call parse_sig_alg
    pop r12
    pop rsi
    test al, al
    jz .e_algo_inner
    mov [rbx + 0x10], rsi       ; issuer raw
    call der_tlv
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    mov rax, rsi
    sub rax, [rbx + 0x10]
    mov [rbx + 0x18], rax
    call der_tlv                ; validity
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    push rsi
    push r12
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .e_der_p2
    call x509_parse_time
    jc .e_der_p2
    cmp r14, rax
    jb .e_time_p2
    call der_tlv
    jc .e_der_p2
    call x509_parse_time
    jc .e_der_p2
    cmp r14, rax
    ja .e_time_p2
    pop r12
    pop rsi
    mov [rbx + 0x20], rsi       ; subject raw
    call der_tlv
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    mov rax, rsi
    sub rax, [rbx + 0x20]
    mov [rbx + 0x28], rax
    call der_tlv                ; SPKI
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    push rsi
    push r12
    mov rsi, rdx
    lea r12, [rdx + rcx]        ; fin SPKI
    call der_tlv                ; alg SEQ
    jc .e_algo_p2
    cmp al, 0x30
    jne .e_algo_p2
    push rsi                    ; BIT STRING pos
    mov rsi, rdx
    lea r8, [rdx + rcx]         ; fin alg
    call der_tlv                ; OID clave
    jc .e_algo_p3
    cmp al, 0x06
    jne .e_algo_p3
    cmp rcx, 7
    je .spki_ec_try
    cmp rcx, 9
    jne .e_algo_p3
    push rsi
    push rdx
    mov rsi, rdx
    lea rdi, [rel oid_rsa]
    mov rcx, 9
    call x509_memeq
    pop rdx
    pop rsi
    test al, al
    jnz .spki_rsa
    push rsi
    mov rsi, rdx
    lea rdi, [rel oid_pss]
    mov rcx, 9
    call x509_memeq
    pop rsi
    test al, al
    jz .e_algo_p3
    jmp .spki_rsa
.spki_ec_try:
    push rsi
    mov rsi, rdx
    lea rdi, [rel oid_ec_pub]
    mov rcx, 7
    call x509_memeq
    pop rsi
    test al, al
    jz .e_algo_p3
    call der_tlv                ; curva P-256 (OID 8 B) o P-384 (5 B)
    jc .e_algo_p3
    cmp al, 0x06
    jne .e_algo_p3
    cmp rsi, r8
    jne .e_algo_p3
    cmp rcx, 5
    je .spki_p384_curve
    cmp rcx, 8
    jne .e_algo_p3
    mov rsi, rdx
    lea rdi, [rel oid_p256]
    call x509_memeq
    test al, al
    jz .e_algo_p3
    pop rsi
    call der_tlv                ; BIT STRING pubkey EC
    jc .e_der_p2
    cmp al, 0x03
    jne .e_der_p2
    cmp rsi, r12
    jne .e_der_p2
    cmp rcx, 66
    jne .e_algo_p2
    cmp byte [rdx], 0x00
    jne .e_algo_p2
    cmp byte [rdx + 1], 0x04
    jne .e_algo_p2
    mov qword [rbx + 0x30], 1
    mov qword [rbx + 0x38], 256
    lea rsi, [rdx + 2]
    lea rdi, [rbx + 0x48]
    mov rcx, 64
    cld
    rep movsb
    pop r12
    pop rsi
    jmp .ext_scan
.spki_p384_curve:
    mov rsi, rdx
    lea rdi, [rel oid_p384]
    call x509_memeq
    test al, al
    jz .e_algo_p3
    pop rsi
    call der_tlv                ; BIT STRING pubkey P-384
    jc .e_der_p2
    cmp al, 0x03
    jne .e_der_p2
    cmp rsi, r12
    jne .e_der_p2
    cmp rcx, 98                 ; 0x00 + 0x04 + XY96
    jne .e_algo_p2
    cmp byte [rdx], 0x00
    jne .e_algo_p2
    cmp byte [rdx + 1], 0x04
    jne .e_algo_p2
    mov qword [rbx + 0x30], 3   ; kind P-384
    mov qword [rbx + 0x38], 384
    lea rsi, [rdx + 2]
    lea rdi, [rbx + 0x48]
    mov rcx, 96
    cld
    rep movsb
    pop r12
    pop rsi
    jmp .ext_scan
.spki_rsa:
    ; params NULL o PSS-params: no se imponen (la firma manda);
    ; solo se exige no salir de la SEQ algoritmo
    cmp rsi, r8
    ja .e_algo_p3
    pop rsi
    call der_tlv                ; BIT STRING RSAPublicKey
    jc .e_der_p2
    cmp al, 0x03
    jne .e_der_p2
    cmp rsi, r12
    jne .e_der_p2
    cmp rcx, 16
    jb .e_algo_p2
    cmp byte [rdx], 0
    jne .e_algo_p2
    lea rsi, [rdx + 1]
    lea r12, [rdx + rcx]        ; fin bitstring (r12 ya no es SPKI)
    call der_tlv                ; SEQ { n, e }
    jc .e_algo_p2
    cmp al, 0x30
    jne .e_algo_p2
    cmp rsi, r12
    jne .e_algo_p2
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv                ; modulus INTEGER
    jc .e_algo_p2
    cmp al, 0x02
    jne .e_algo_p2
    test rcx, rcx
    jz .e_algo_p2
    cmp byte [rdx], 0           ; pelar cero de signo
    jne .mod_ok
    inc rdx
    dec rcx
.mod_ok:
    cmp rcx, 256
    jb .e_algo_p2
    cmp rcx, 512
    ja .e_algo_p2
    test byte [rdx + rcx - 1], 1
    jz .e_algo_p2               ; modulo par
    push rsi
    push rdx
    push rcx
    lea rdi, [rbx + 0x48]
    mov rsi, rdx
    cld
    rep movsb
    pop rcx
    pop rdx
    pop rsi
    ; modbits = (k-1)*8 + bitlen(byte alto)
    movzx eax, byte [rdx]
    xor r8d, r8d
.bitlen:
    test al, al
    jz .bitlen_done
    shr al, 1
    inc r8d
    jmp .bitlen
.bitlen_done:
    lea rax, [rcx - 1]
    shl rax, 3
    add rax, r8
    cmp rax, 2048
    jb .e_algo_p2
    cmp rax, 4096
    ja .e_algo_p2
    mov qword [rbx + 0x30], 2
    mov [rbx + 0x38], rax
    call der_tlv                ; exponent INTEGER
    jc .e_algo_p2
    cmp al, 0x02
    jne .e_algo_p2
    cmp rsi, r12
    jne .e_algo_p2
    test rcx, rcx
    jz .e_algo_p2
    cmp byte [rdx], 0
    jne .exp_ok
    inc rdx
    dec rcx
.exp_ok:
    cmp rcx, 4
    ja .e_algo_p2
    xor eax, eax
    xor r8d, r8d
.exp_l:
    cmp r8, rcx
    jae .exp_done
    shl rax, 8
    movzx r9d, byte [rdx + r8]
    or rax, r9
    inc r8
    jmp .exp_l
.exp_done:
    cmp rax, 3
    jb .e_algo_p2
    test al, 1
    jz .e_algo_p2
    mov [rbx + 0x40], rax
    pop r12
    pop rsi
.ext_scan:
    cmp rsi, r12
    jae .tbs_done
    call der_tlv
    jc .e_der_p
    cmp al, 0xA3
    jne .ext_scan
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    mov rsi, rdx
    lea r12, [rdx + rcx]
.one_ext:
    cmp rsi, r12
    jae .tbs_done
    call der_tlv
    jc .e_der_p
    cmp al, 0x30
    jne .e_der_p
    push rsi
    push r12
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .e_der_p2
    cmp al, 0x06
    jne .e_der_p2
    mov r8, rdx
    mov r9, rcx
    call der_tlv
    jc .e_der_p2
    cmp al, 0x01
    jne .ext_val
    call der_tlv
    jc .e_der_p2
.ext_val:
    cmp al, 0x04
    jne .ext_next
    cmp r9, 3
    jne .ext_next
    push rsi
    push rdi
    push rcx
    push rdx
    mov rsi, r8
    lea rdi, [rel oid_bc]
    mov rcx, 3
    call x509_memeq
    pop rdx
    pop rcx
    pop rdi
    pop rsi
    test al, al
    jnz .parse_bc
    push rsi
    push rdi
    push rcx
    push rdx
    mov rsi, r8
    lea rdi, [rel oid_san]
    mov rcx, 3
    call x509_memeq
    pop rdx
    pop rcx
    pop rdi
    pop rsi
    test al, al
    jnz .parse_san
    push rsi
    push rdi
    push rcx
    push rdx
    mov rsi, r8
    lea rdi, [rel oid_eku]
    mov rcx, 3
    call x509_memeq
    pop rdx
    pop rcx
    pop rdi
    pop rsi
    test al, al
    jnz .parse_eku
    jmp .ext_next
.parse_bc:
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .ext_next
    cmp al, 0x30
    jne .ext_next
    mov rsi, rdx
    lea r12, [rdx + rcx]
    cmp rsi, r12
    jae .ext_next
    call der_tlv
    jc .ext_next
    cmp al, 0x01
    jne .ext_next
    test rcx, rcx
    jz .ext_next
    cmp byte [rdx], 0
    je .ext_next
    mov byte [rbx + 0x460], 1
    jmp .ext_next
.parse_san:
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .ext_next
    cmp al, 0x30
    jne .ext_next
    mov rsi, rdx
    lea r12, [rdx + rcx]
.san_l:
    cmp rsi, r12
    jae .ext_next
    call der_tlv
    jc .ext_next
    cmp al, 0x82
    jne .san_l
    push rsi
    mov rsi, rdx
    mov rdi, r15
    call x509_host_match
    pop rsi
    test al, al
    jz .san_l
    mov byte [rbx + 0x461], 1
    jmp .san_l
.parse_eku:
    ; v6.1a: si hay EKU y no trae serverAuth, eku_bad (un cert de
    ; cliente no sirve para suplantar un servidor)
    mov byte [rbx + 0x462], 1
    mov rsi, rdx
    lea r12, [rdx + rcx]
    call der_tlv
    jc .ext_next
    cmp al, 0x30
    jne .ext_next
    mov rsi, rdx
    lea r12, [rdx + rcx]
.eku_l:
    cmp rsi, r12
    jae .ext_next
    call der_tlv
    jc .ext_next
    cmp al, 0x06
    jne .eku_l
    cmp rcx, 8
    jne .eku_l
    push rsi
    mov rsi, rdx
    lea rdi, [rel oid_srv_auth]
    call x509_memeq
    pop rsi
    test al, al
    jz .eku_l
    mov byte [rbx + 0x462], 0
    jmp .eku_l
.ext_next:
    pop r12
    pop rsi
    jmp .one_ext
.tbs_done:
    pop r12
    pop rsi
    call der_tlv                ; signatureAlgorithm externo
    jc .e_der
    cmp al, 0x30
    jne .e_der
    push rsi
    push r12
    mov rdi, rbx
    call parse_sig_alg
    pop r12
    pop rsi
    test al, al
    jz .e_algo_outer
    call der_tlv                ; signatureValue
    jc .e_der
    cmp al, 0x03
    jne .e_der
    cmp rcx, 9
    jb .e_der
    cmp byte [rdx], 0
    jne .e_der
    cmp rsi, r12
    jne .e_der
    cmp qword [rbx + 0x248], 3
    je .sig_ecdsa
    cmp qword [rbx + 0x248], 4
    je .sig_ecdsa
    dec rcx
    cmp rcx, 256
    jb .e_der
    cmp rcx, 512
    ja .e_der
    mov [rbx + 0x258], rcx
    lea rsi, [rdx + 1]
    lea rdi, [rbx + 0x260]
    cld
    rep movsb
    jmp .sig_done
.sig_ecdsa:
    lea rsi, [rdx + 1]
    dec rcx
    lea rdi, [rbx + 0x260]
    call der_ecdsa_sig48        ; slots48 (P-256 compacta al verificar)
    jc .e_der
    mov qword [rbx + 0x258], 96
.sig_done:
    mov al, 1
    jmp .out
.e_algo_inner:
    add rsp, 16
    mov ax, 0x0200
    jmp .out
.e_algo_outer:
    mov ax, 0x0200
    jmp .out
.e_algo_ext:
    add rsp, 16
    mov ax, 0x0200
    jmp .out
.e_algo_p3:
    add rsp, 8
.e_algo_p2:
    add rsp, 16
    add rsp, 16
    mov ax, 0x0200
    jmp .out
.e_time_p2:
    add rsp, 16
    add rsp, 16
    mov ax, 0x0300
    jmp .out
.e_der_p2:
    add rsp, 16
.e_der_p:
    add rsp, 16
.e_der:
    mov ax, 0x0100
.out:
    pop rcx
    pop rsi
    pop rdi
    pop r13
    pop r12
    ret

; x509_verify_chain: rsi=cert_msg, ecx=len, rdi=host_z, r8=out_keydesc536
; al=1 ok / 0 error (ah: 1 DER 2 algo 3 tiempo 4 host 5 CA 6 issuer
; 7 raiz 8 firma 9 sin raices)
x509_verify_chain:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, X509_SZ * X509_MAX_DEPTH + 48
    mov [rsp + X509_SZ*4 + 32], r8
    mov qword [rsp + X509_SZ*4 + 40], 0
    mov r15, rdi
    cmp qword [rel x509_root_cnt], 0
    je .e_noroots
    call x509_rtc_now
    test rax, rax
    jz .e_time
    mov r14, rax
    lea r12, [rsi + rcx]       ; fin del mensaje (cota dura)
    cmp rsi, r12
    jae .e_der
    movzx eax, byte [rsi]
    inc rsi
    add rsi, rax
    cmp rsi, r12
    ja .e_der
    lea rax, [rsi + 3]
    cmp rax, r12
    ja .e_der
    movzx eax, byte [rsi]
    shl eax, 16
    movzx ebx, byte [rsi + 1]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [rsi + 2]
    or eax, ebx
    add rsi, 3
    lea rax, [rsi + rax]
    cmp rax, r12                ; v6.1a: lista dentro del mensaje
    ja .e_der
    mov r12, rax
    xor ebp, ebp
.cert_loop:
    cmp rsi, r12
    jae .chain_go
    cmp ebp, X509_MAX_DEPTH
    jae .e_der
    lea rax, [rsi + 3]
    cmp rax, r12
    ja .e_der
    movzx ecx, byte [rsi]
    shl ecx, 16
    movzx eax, byte [rsi + 1]
    shl eax, 8
    or ecx, eax
    movzx eax, byte [rsi + 2]
    or ecx, eax
    add rsi, 3
    lea rax, [rsi + rcx]
    cmp rax, r12
    ja .e_der
    push rsi
    push rcx
    imul rbx, rbp, X509_SZ
    lea rbx, [rsp + 16 + rbx]
    call x509_parse_one
    pop rcx
    pop rsi
    test al, al
    jz .out
    add rsi, rcx
    lea rax, [rsi + 2]
    cmp rax, r12
    ja .e_der
    movzx ecx, byte [rsi]
    shl ecx, 8
    movzx eax, byte [rsi + 1]
    or ecx, eax
    lea rsi, [rsi + 2 + rcx]
    cmp rsi, r12
    ja .e_der
    inc ebp
    jmp .cert_loop
.chain_go:
    cmp rsi, r12
    jne .e_der
    test ebp, ebp
    jz .e_der
    cmp byte [rsp + 0x461], 1
    jne .e_host
    xor r13d, r13d
.eku_l:
    cmp r13d, ebp
    jae .eku_ok
    imul rbx, r13, X509_SZ
    cmp byte [rsp + rbx + 0x462], 0
    jne .e_ca
    inc r13d
    jmp .eku_l
.eku_ok:
    xor r13d, r13d
.chk_i:
    lea eax, [r13d + 1]
    cmp eax, ebp
    jae .chk_root
    imul rbx, r13, X509_SZ
    lea rbx, [rsp + rbx]
    lea r12, [rbx + X509_SZ]
    cmp byte [r12 + 0x460], 1
    jne .e_ca
    mov rsi, [rbx + 0x10]
    mov rdi, [r12 + 0x20]
    mov rcx, [rbx + 0x18]
    cmp rcx, [r12 + 0x28]
    jne .e_iss
    call x509_memeq
    test al, al
    jz .e_iss
    mov rsi, [rbx + 0x00]
    mov rcx, [rbx + 0x08]
    lea rdi, [r12 + 0x30]
    mov rdx, rbx
    call x509_verify_sig
    test al, al
    jz .e_sig
    inc r13d
    jmp .chk_i
.chk_root:
    imul rbx, r13, X509_SZ
    lea rbx, [rsp + rbx]
    mov rsi, [rbx + 0x10]
    mov rcx, [rbx + 0x18]
    lea rdi, [rsp + X509_SZ*4]
    call qword [rel imp_ov2_sha256]
    mov rcx, [rel x509_root_cnt]
    lea r12, [rel x509_roots]
.root_l:
    test rcx, rcx
    jz .e_root
    push rcx
    lea rsi, [rsp + 8 + X509_SZ*4]
    mov rdi, r12
    mov rcx, 32
    call x509_memeq
    pop rcx
    test al, al
    jnz .root_hit
    add r12, 576                ; v6.1b hibrido: hash32+expira64+keydesc536
    dec rcx
    jmp .root_l
.root_hit:
    cmp r14, [r12 + 32]         ; raiz caducada no firma
    ja .e_time
    mov rsi, [rbx + 0x00]
    mov rcx, [rbx + 0x08]
    lea rdi, [r12 + 40]
    mov rdx, rbx
    call x509_verify_sig
    test al, al
    jz .e_sig
    lea rsi, [rsp + 0x30]
    mov rdi, [rsp + X509_SZ*4 + 32]
    mov rcx, 536
    cld
    rep movsb
    mov al, 1
    jmp .out
.e_der:     mov ax, 0x0100
    jmp .out
.e_time:    mov ax, 0x0300
    jmp .out
.e_host:    mov ax, 0x0400
    jmp .out
.e_ca:      mov ax, 0x0500
    jmp .out
.e_iss:     mov ax, 0x0600
    jmp .out
.e_root:    mov ax, 0x0700
    jmp .out
.e_sig:     mov ax, 0x0800
    jmp .out
.e_noroots: mov ax, 0x0900
.out:
    add rsp, X509_SZ * X509_MAX_DEPTH + 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; tls_verify_cv: rsi=cv_body, eax=len, rdi=leaf_keydesc, rdx=hash32 -> al
; 0x0403 ECDSA P-256 o 0x0804 RSA-PSS salt32 MGF1-SHA256
tls_verify_cv:
    push rbx
    push rcx
    push rsi
    push rdi
    sub rsp, 832                ; +0 msg130 +160 hash48 +208 sig512 +720 alg
    cmp eax, 8
    jb .fail
    movzx ebx, word [rsi]
    mov [rsp + 720], rbx
    cmp bx, 0x0304              ; 0403 ECDSA P-256/SHA256
    je .alg_ok
    cmp bx, 0x0305              ; 0503 ECDSA P-384/SHA384 (v6.1c)
    je .alg_ok
    cmp bx, 0x0408              ; 0804 RSA-PSS
    jne .fail
.alg_ok:
    movzx ecx, byte [rsi + 2]
    shl ecx, 8
    movzx ebx, byte [rsi + 3]
    or ecx, ebx
    lea ebx, [ecx + 4]
    cmp ebx, eax
    jne .fail                   ; sin bytes de sobra
    mov [rsp + 728], rcx        ; siglen
    cmp word [rsp + 720], 0x0304
    je .ecdsa_sig
    cmp word [rsp + 720], 0x0305
    je .ecdsa384_sig
    cmp rcx, 256
    jb .fail
    cmp rcx, 512
    ja .fail
    push rdi
    push rdx
    lea rsi, [rsi + 4]
    lea rdi, [rsp + 16 + 208]
    cld
    rep movsb
    pop rdx
    pop rdi
    jmp .hash
.ecdsa_sig:
    push rdi
    push rdx
    add rsi, 4
    lea rdi, [rsp + 16 + 208]
    call der_ecdsa_sig
    pop rdx
    pop rdi
    jc .fail
    jmp .hash
.ecdsa384_sig:
    push rdi
    push rdx
    add rsi, 4
    lea rdi, [rsp + 16 + 208]
    call der_ecdsa_sig48
    pop rdx
    pop rdi
    jc .fail
.hash:
    push rdi
    lea rdi, [rsp + 8]
    mov al, 0x20
    mov rcx, 64
    cld
    rep stosb
    lea rsi, [rel tls_cv_prefix]
    mov rcx, 34
    rep movsb
    mov rsi, rdx
    mov rcx, 32
    rep movsb
    lea rsi, [rsp + 8]
    mov rcx, 130
    lea rdi, [rsp + 8 + 160]
    cmp word [rsp + 8 + 720], 0x0305
    je .hash384
    call qword [rel imp_ov2_sha256]
    jmp .hashed
.hash384:
    call sha384_hash
.hashed:
    pop rdi
    cmp word [rsp + 720], 0x0304
    je .ecdsa
    cmp word [rsp + 720], 0x0305
    je .ecdsa384
    lea rsi, [rsp + 160]
    lea rdx, [rsp + 208]
    mov rcx, [rsp + 728]
    mov r8d, 2
    mov r9, 32
    call rsa_verify
    jmp .out
.ecdsa:
    cmp qword [rdi], 1
    jne .fail
    lea rsi, [rsp + 160]
    lea rdi, [rdi + 24]
    lea rdx, [rsp + 208]
    call p256_verify_ecdsa
    jmp .out
.ecdsa384:
    cmp qword [rdi], 3
    jne .fail
    lea rsi, [rsp + 160]
    lea rdi, [rdi + 24]
    lea rdx, [rsp + 208]
    call p384_verify_ecdsa
    jmp .out
.fail:
    xor eax, eax
.out:
    add rsp, 832
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret
