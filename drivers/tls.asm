; drivers/tls.asm - iaOS v4.6: TLS 1.3 cliente en ASM puro
; Etapa 1: X25519 + TLS_AES_128_GCM_SHA256 + HKDF-SHA256, SNI/ALPN
; http/1.1, Finished del servidor verificado, certificado AUN SIN
; verificar (se dice en pantalla). Sin TLS 1.2, sin HelloRetryRequest,
; sin reanudacion, sin KeyUpdate: eso es etapa 2/3 (REVISION-V46.md).
; Buffers en net_mem: +0xF800 peticion HTTP, +0x10000 stream TCP crudo
; 32 KiB, +0x18000 transcript handshake 16 KiB, +0x1C000 record plano
; 16 KiB. Justo hasta +0x20000, donde empieza la reserva xHCI.

tls_raw_head:   dd 0
tls_raw_tail:   dd 0
tls_trans_len:  dd 0
tls_parse_off:  dd 0
tls_rec_len:    dd 0
tls_rec_ptr:    dq 0
tls_rec_type:   db 0
tls_rec_enc:    db 0            ; 0 record plano, 1 descifrar
tls_stage:      db 0
tls_err:        db 0
tls_alert:      db 0
tls_cert_seen:  db 0
tls_verify_seen: db 0
tls_cert_ok:    db 0            ; v6.1a X509 cadena+SAN+caducidad
tls_verify_ok:  db 0            ; v6.1a CertificateVerify P-256
tls_p256_ok:    db 0            ; v6.1a autotest overlay2 en net_init
tls_rsa_ok:     db 0            ; v6.1b autotest RSA PSS+PKCS1
tls_p384_ok:    db 0            ; v6.1c autotest P-384+SHA384
tls_x509_err:   db 0            ; ah de x509_verify_chain
tls_leaf_pub:   times 536 db 0  ; keydesc hibrido v6.1b
tls_srv_fin:    db 0
tls_tcp_fin:    db 0
tls_rec_ver:    dw 0x0303
tls_sseq:       dq 0
tls_rseq:       dq 0
tls_priv:       times 32 db 0
tls_pub:        times 32 db 0
tls_peer:       times 32 db 0
tls_shared:     times 32 db 0
tls_random32:   times 32 db 0
tls_session:    times 32 db 0
tls_hash:       times 32 db 0
tls_hash_fin:   times 32 db 0
tls_secret:     times 32 db 0   ; early/master temporal
tls_derived:    times 32 db 0
tls_hs_secret:  times 32 db 0
tls_c_hs:       times 32 db 0
tls_s_hs:       times 32 db 0
tls_c_app:      times 32 db 0
tls_s_app:      times 32 db 0
tls_skey:       times 16 db 0
tls_siv:        times 12 db 0
tls_rkey:       times 16 db 0
tls_riv:        times 12 db 0
tls_rand_ctr:   dq 0x49414F53544C5331
tls_ccs_byte:   db 1
tls_alert_close: db 1, 0, 0     ; +1 guarda: tipo interno al cifrar

; ---------- utilidades ----------
tls_zero:                           ; rdi=ptr rcx=len
    push rax
    push rcx
    push rdi
    xor eax, eax
    cld
    rep stosb
    pop rdi
    pop rcx
    pop rax
    ret
tls_copy:                           ; rdi=dst rsi=src rcx=len -> rdi fin
    push rcx
    push rsi
    cld
    rep movsb
    pop rsi
    pop rcx
    ret
tls_be16:                           ; rsi -> eax
    movzx eax, word [rsi]
    xchg ah, al
    ret
tls_put16:                          ; rdi, eax -> rdi+2
    xchg ah, al
    mov [rdi], ax
    add rdi, 2
    ret
tls_strlen:                         ; rsi -> rcx
    xor ecx, ecx
.loop:
    cmp byte [rsi + rcx], 0
    je .done
    inc rcx
    jmp .loop
.done:
    ret
tls_random:                         ; rdi=dst rcx=len
    push r8                     ; v5.1b: acumulador del fallback
    push rax
    push rbx
    push rcx
    push rdx
    push rdi
    push r12
    mov r12, rcx
    mov eax, 1
    cpuid
    test ecx, 1 << 30               ; RDRAND
    jz .try_rdseed
    xor ebx, ebx
.rdrand_loop:
    cmp rbx, r12
    jae .done
    mov edx, 16
.retry:
    rdrand rax
    jc .got
    dec edx
    jnz .retry
    jmp .fallback
.got:
    mov [rdi + rbx], rax
    add rbx, 8
    jmp .rdrand_loop
.try_rdseed:                    ; v5.1: RDSEED si no hay RDRAND
    xor eax, eax
    cpuid
    cmp eax, 7
    jb .fallback
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 1 << 18           ; RDSEED
    jz .fallback
    xor ebx, ebx
.rdseed_loop:
    cmp rbx, r12
    jae .done
    mov edx, 64
.rdseed_retry:
    rdseed rax
    jc .rdseed_got
    dec edx
    jnz .rdseed_retry
    jmp .fallback
.rdseed_got:
    mov [rdi + rbx], rax
    add rbx, 8
    jmp .rdseed_loop
.fallback:
    ; v5.1: sin RDRAND/RDSEED no hay fuente fuerte en bare-metal;
    ; se mezcla rdtsc muestreado con pausas + MAC entera + contador
    ; (sigue siendo predecible en teoria: limite documentado).
    rdtsc
    shl rdx, 32
    or rax, rdx
    xor rax, [tls_rand_ctr]
    mov rdx, [net_mac]
    xor rax, rdx
    mov r8, rax                 ; v5.1b: acumulador fuera de rax/rdx:
    mov ecx, 4                  ; rdtsc los sobrescribe en cada vuelta
.fb_mix:                        ; y se perdia la mezcla inicial
    mov edx, 1000               ; (ctr ^ MAC), quedando solo el TSC
.fb_pause:
    pause
    dec edx
    jnz .fb_pause
    rdtsc
    shl rdx, 32
    or rdx, rax
    rol r8, 17
    xor r8, rdx
    dec ecx
    jnz .fb_mix
    mov rax, r8
    xor ebx, ebx
.fb_loop:
    cmp rbx, r12
    jae .done
    mov rdx, rax
    shl rdx, 13
    xor rax, rdx
    mov rdx, rax
    shr rdx, 7
    xor rax, rdx
    mov rdx, rax
    shl rdx, 17
    xor rax, rdx
    mov [rdi + rbx], rax
    add rbx, 8
    jmp .fb_loop
.done:
    mov rax, 0x9E3779B97F4A7C15
    add [tls_rand_ctr], rax
    pop r12
    pop rdi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    pop r8
    ret

tls_fail_print:
    mov byte [web_err_shown], 1
    mov al, 0x0C
    call net_attr
    mov rsi, tls_str_fail
    call fs_print
    movzx eax, byte [tls_stage]
    call fs_dec
    mov rsi, tls_str_err
    call fs_print
    movzx eax, byte [tls_err]
    call fs_dec
    cmp byte [tls_alert], 0
    je .nl
    mov rsi, tls_str_alert
    call fs_print
    movzx eax, byte [tls_alert]
    call fs_dec
.nl:
    call fs_nl
    xor eax, eax
    ret

; ---------- HMAC / HKDF ----------
; hmac_sha256: rsi=key rdx=keylen(<=64) r8=data r9=datalen(<=512)
; rdi=out32. Preserva rbx,rbp,r12-r14 (r15 nunca se toca).
hmac_sha256:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 640
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, r8
    mov [rsp + 608], r9
    mov rdi, rsp
    mov rcx, 64
    call tls_zero
    xor ecx, ecx
.ipad:
    cmp rcx, r13
    jae .ipad_done
    mov al, [r12 + rcx]
    xor al, 0x36
    mov [rsp + rcx], al
    inc rcx
    jmp .ipad
.ipad_done:
    ; resto del pad: 0 xor 0x36
.pad_rest:
    cmp rcx, 64
    jae .inner_data
    mov byte [rsp + rcx], 0x36
    inc rcx
    jmp .pad_rest
.inner_data:
    lea rdi, [rsp + 64]
    mov rsi, r14
    mov rcx, [rsp + 608]
    call tls_copy
    mov rsi, rsp
    mov rcx, [rsp + 608]
    add rcx, 64
    lea rdi, [rsp + 576]
    call sha256_hash
    mov rdi, rsp
    mov rcx, 64
    call tls_zero
    xor ecx, ecx
.opad:
    cmp rcx, r13
    jae .opad_done
    mov al, [r12 + rcx]
    xor al, 0x5C
    mov [rsp + rcx], al
    inc rcx
    jmp .opad
.opad_done:
.opad_rest:
    cmp rcx, 64
    jae .outer
    mov byte [rsp + rcx], 0x5C
    inc rcx
    jmp .opad_rest
.outer:
    lea rdi, [rsp + 64]
    lea rsi, [rsp + 576]
    mov rcx, 32
    call tls_copy
    mov rsi, rsp
    mov rcx, 96
    mov rdi, rbx
    call sha256_hash
    add rsp, 640
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; hkdf_extract: rsi=salt32 rdx=ikm rcx=ikm_len rdi=out32
hkdf_extract:
    push r8
    push r9
    mov r8, rdx
    mov r9, rcx
    mov rdx, 32
    call hmac_sha256
    pop r9
    pop r8
    ret

; hkdf_expand_label: rsi=secret32 rdx=label rcx=label_len
; r8=context r9=context_len rdi=out, qword [rsp+8]=out_len (<=32)
hkdf_expand_label:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 160
    mov rbx, rdi                    ; out
    mov r12, rsi                    ; secret
    mov rax, [rsp + 160 + 32 + 8]   ; out_len tras pushes+frame+ret
    mov [rsp + 128], rax
    mov rdi, rsp                    ; info
    call tls_put16                  ; longitud
    mov rax, rcx
    add rax, 6
    mov [rdi], al
    inc rdi
    push rcx
    push rdx
    mov rsi, tls_str_tls13
    mov rcx, 6
    call tls_copy
    pop rsi
    pop rcx
    call tls_copy                   ; label
    mov rax, r9
    mov [rdi], al
    inc rdi
    mov rsi, r8
    mov rcx, r9
    call tls_copy                   ; context
    mov byte [rdi], 1               ; contador expand
    inc rdi
    mov r9, rdi
    sub r9, rsp                     ; info len
    mov r8, rsp
    mov rsi, r12
    mov rdx, 32
    mov rdi, rsp
    add rdi, 96                     ; T1 temporal
    call hmac_sha256
    mov rdi, rbx
    lea rsi, [rsp + 96]
    mov rcx, [rsp + 128]
    call tls_copy
    add rsp, 160
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; derive_secret: rsi=secret rdx=label rcx=len r8=hash32 rdi=out
derive_secret:
    push qword 32
    mov r9, 32
    call hkdf_expand_label
    add rsp, 8
    ret

; traffic_keys: rsi=secret rdi=key16 rdx=iv12
traffic_keys:
    push rbx
    push r12
    push r13
    mov rbx, rsi
    mov r12, rdi
    mov r13, rdx
    push qword 16
    mov rsi, rbx
    mov rdx, tls_lbl_key
    mov rcx, 3
    xor r8d, r8d
    xor r9d, r9d
    mov rdi, r12
    call hkdf_expand_label
    add rsp, 8
    push qword 12
    mov rsi, rbx
    mov rdx, tls_lbl_iv
    mov rcx, 2
    xor r8d, r8d
    xor r9d, r9d
    mov rdi, r13
    call hkdf_expand_label
    add rsp, 8
    pop r13
    pop r12
    pop rbx
    ret

tls_hash_transcript:                ; rdi=out, ecx=len (0=todo)
    push rsi
    push rcx
    test ecx, ecx
    jnz .len_ok
    mov ecx, [tls_trans_len]
.len_ok:
    mov rsi, [net_mem]
    add rsi, 0x18000
    call sha256_hash
    pop rcx
    pop rsi
    ret
tls_append_transcript:              ; rsi,rcx -> al ok
    push rcx
    push rdi
    mov eax, [tls_trans_len]
    add rax, rcx
    cmp rax, 16384
    ja .fail
    mov rdi, [net_mem]
    add rdi, 0x18000
    mov eax, [tls_trans_len]
    add rdi, rax
    call tls_copy
    add [tls_trans_len], ecx
    mov al, 1
    jmp .out
.fail:
    mov byte [tls_err], 8
    xor eax, eax
.out:
    pop rdi
    pop rcx
    ret

; ---------- records ----------
; tls_send_record: al=tipo rsi=plain rcx=len dl=1 cifrar con skey
; El byte tras el plaintext debe ser escribible (tipo interno);
; v5.1 se guarda y se restaura: antes quedaba a 0 y al trocear
; tls_send_app (>1200 B) corrompia el primer byte del trozo 2.
tls_send_record:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 32                     ; nonce en rsp
    movzx r12d, al                  ; tipo
    mov r13, rsi
    mov r14, rcx
    movzx ebx, dl
    mov rdi, [net_mem]
    add rdi, 0xA036                 ; payload TCP
    test ebx, ebx
    jz .plain_hdr
    mov byte [rdi], 23
    jmp .ver
.plain_hdr:
    mov eax, r12d
    mov [rdi], al
.ver:
    mov ax, [tls_rec_ver]
    xchg ah, al
    mov [rdi + 1], ax
    mov rax, r14
    test ebx, ebx
    jz .len
    add rax, 17                     ; tipo interno + tag
.len:
    xchg ah, al
    mov [rdi + 3], ax
    test ebx, ebx
    jnz .encrypt
    lea rdi, [rdi + 5]
    mov rsi, r13
    mov rcx, r14
    call tls_copy
    lea rcx, [r14 + 5]
    jmp .send
.encrypt:
    mov al, [r13 + r14]
    mov [rsp + 16], al              ; guardar byte siguiente
    mov rax, r12
    mov [r13 + r14], al             ; tipo interno tras plaintext
    mov rdi, rsp
    mov rsi, tls_siv
    mov rcx, 12
    call tls_copy
    mov rax, [tls_sseq]
    bswap rax
    xor [rsp + 4], rax              ; nonce = iv xor seq BE
    mov rdi, [net_mem]
    add rdi, 0xA036 + 5
    lea rax, [rdi + r14 + 1]        ; tag
    push rax
    push qword 5                    ; aad_len
    mov rsi, r13
    lea rcx, [r14 + 1]
    mov rdx, tls_skey
    mov r8, rsp
    add r8, 16                      ; nonce tras los dos pushes
    mov r9, [net_mem]
    add r9, 0xA036                  ; aad = cabecera record
    mov al, 1
    call aes128_gcm
    add rsp, 16
    mov al, [rsp + 16]
    mov [r13 + r14], al             ; restaurar byte siguiente
    inc qword [tls_sseq]
    lea rcx, [r14 + 5 + 17]
.send:
    mov r12, rcx
    mov al, 0x18
    call tcp_send
    add [tcp_seq], r12d
    mov al, 1
    add rsp, 32
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

tls_compact_raw:
    push rax
    push rcx
    push rsi
    push rdi
    mov eax, [tls_raw_head]
    test eax, eax
    jz .done
    cmp eax, [tls_raw_tail]
    jae .reset
    mov rsi, [net_mem]
    add rsi, 0x10000
    add rsi, rax
    mov rdi, [net_mem]
    add rdi, 0x10000
    mov ecx, [tls_raw_tail]
    sub ecx, eax
    cld
    rep movsb
    mov eax, [tls_raw_tail]
    sub eax, [tls_raw_head]
    mov [tls_raw_tail], eax
    mov dword [tls_raw_head], 0
    jmp .done
.reset:
    mov dword [tls_raw_head], 0
    mov dword [tls_raw_tail], 0
.done:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

; tls_ensure_raw: ecx=bytes necesarios -> al ok
tls_ensure_raw:
    push rbx
    push rcx
    push r12
    mov r12d, ecx
    mov ebx, 64                     ; intentos de segmento
.loop:
    mov eax, [tls_raw_tail]
    sub eax, [tls_raw_head]
    cmp eax, r12d
    jae .ok
    call tls_compact_raw
    cmp byte [tls_tcp_fin], 1
    je .fail
    mov byte [tcp_raw_mode], 1
    mov ecx, 16
    call tcp_wait_seg
    mov byte [tcp_raw_mode], 0
    test al, 1
    jz .no_fin
    mov byte [tls_tcp_fin], 1
.no_fin:
    test al, 4
    jnz .fail
    dec ebx
    jnz .loop
.fail:
    cmp byte [tls_err], 0
    jne .out
    mov byte [tls_err], 9
.out:
    xor eax, eax
    jmp .ret
.ok:
    mov al, 1
.ret:
    pop r12
    pop rcx
    pop rbx
    ret

tls_consume_record:
    push rax
    mov eax, [tls_rec_len]
    add eax, 5
    add [tls_raw_head], eax
    call tls_compact_raw
    pop rax
    ret

; tls_read_record: tls_rec_enc manda. -> al=tipo o 0.
; Plano: tls_rec_ptr apunta al stream (consumir tras usar).
; Cifrado: plaintext en net_mem+0x1C000, record ya consumido.
tls_read_record:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    sub rsp, 32
    mov ecx, 5
    call tls_ensure_raw
    test al, al
    jz .fail
    mov rsi, [net_mem]
    add rsi, 0x10000
    mov eax, [tls_raw_head]
    add rsi, rax
    mov al, [rsi]
    mov [tls_rec_type], al
    lea rsi, [rsi + 3]
    call tls_be16
    cmp eax, 16640
    ja .bad_len
    mov [tls_rec_len], eax
    lea ecx, [rax + 5]
    call tls_ensure_raw
    test al, al
    jz .fail
    mov rsi, [net_mem]
    add rsi, 0x10000
    mov eax, [tls_raw_head]
    lea r12, [rsi + rax]            ; cabecera record
    cmp byte [tls_rec_type], 20
    je .plain                   ; CCS siempre plano, tambien en vuelo
    cmp byte [tls_rec_enc], 1
    je .decrypt
.plain:
    lea rax, [r12 + 5]
    mov [tls_rec_ptr], rax
    movzx eax, byte [tls_rec_type]
    jmp .out
.decrypt:
    cmp byte [tls_rec_type], 23
    jne .bad_type
    mov eax, [tls_rec_len]
    cmp eax, 17
    jb .bad_len
    mov rdi, rsp
    mov rsi, tls_riv
    mov rcx, 12
    call tls_copy
    mov rax, [tls_rseq]
    bswap rax
    xor [rsp + 4], rax
    mov eax, [tls_rec_len]
    lea rax, [r12 + rax - 11]       ; tag = fin - 16
    push rax
    push qword 5
    lea rsi, [r12 + 5]
    mov ecx, [tls_rec_len]
    sub ecx, 16                     ; plaintext + tipo interno (sin tag)
    mov rdi, [net_mem]
    add rdi, 0x1C000
    mov rdx, tls_rkey
    mov r8, rsp
    add r8, 16
    mov r9, r12
    xor eax, eax                    ; decrypt
    call aes128_gcm
    add rsp, 16
    test al, al
    jz .bad_tag
    inc qword [tls_rseq]
    mov eax, [tls_rec_len]
    sub eax, 16
    mov [tls_rec_len], eax          ; provisional: con tipo interno
    call tls_consume_record_len     ; consume usando longitud guardada
    ; quitar padding cero y tipo interno
    mov rsi, [net_mem]
    add rsi, 0x1C000
    mov ecx, [tls_rec_len]
.strip:
    test ecx, ecx
    jz .bad_type
    dec ecx
    cmp byte [rsi + rcx], 0
    je .strip
    mov al, [rsi + rcx]
    mov [tls_rec_type], al
    mov [tls_rec_len], ecx
    mov [tls_rec_ptr], rsi
    movzx eax, al
    jmp .out
.bad_len:
    mov byte [tls_err], 2
    jmp .fail
.bad_type:
    mov byte [tls_err], 4
    jmp .fail
.bad_tag:
    mov byte [tls_err], 6
.fail:
    xor eax, eax
.out:
    add rsp, 32
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret
; consume con la longitud de record guardada antes de descifrar:
; tls_rec_len ya es plaintext+tipo, asi que el record era +16 de tag.
tls_consume_record_len:
    push rax
    mov eax, [tls_rec_len]
    add eax, 16 + 5
    add [tls_raw_head], eax
    call tls_compact_raw
    pop rax
    ret

; ---------- key schedule ----------
tls_derive_handshake:
    push rbx
    push rcx
    push rsi
    push rdi
    sub rsp, 64                     ; ceros en rsp
    mov rdi, rsp
    mov rcx, 64
    call tls_zero
    mov rsi, rsp                    ; salt cero
    mov rdx, rsp                    ; ikm cero
    mov rcx, 32
    mov rdi, tls_secret             ; early
    call hkdf_extract
    mov rsi, rsp
    xor ecx, ecx
    mov rdi, tls_hash               ; hash vacio temporal
    call sha256_hash
    mov rsi, tls_secret
    mov rdx, tls_lbl_derived
    mov rcx, 7
    mov r8, tls_hash
    mov rdi, tls_derived
    call derive_secret
    mov rsi, tls_derived
    mov rdx, tls_shared
    mov rcx, 32
    mov rdi, tls_hs_secret
    call hkdf_extract
    mov rdi, tls_hash
    xor ecx, ecx
    call tls_hash_transcript
    mov rsi, tls_hs_secret
    mov rdx, tls_lbl_chs
    mov rcx, 12
    mov r8, tls_hash
    mov rdi, tls_c_hs
    call derive_secret
    mov rsi, tls_hs_secret
    mov rdx, tls_lbl_shs
    mov rcx, 12
    mov r8, tls_hash
    mov rdi, tls_s_hs
    call derive_secret
    mov rsi, tls_c_hs
    mov rdi, tls_skey
    mov rdx, tls_siv
    call traffic_keys
    mov rsi, tls_s_hs
    mov rdi, tls_rkey
    mov rdx, tls_riv
    call traffic_keys
    mov qword [tls_sseq], 0
    mov qword [tls_rseq], 0
    add rsp, 64
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

tls_derive_app:
    push rcx
    push rsi
    push rdi
    sub rsp, 64
    mov rdi, rsp
    mov rcx, 64
    call tls_zero
    mov rsi, rsp
    xor ecx, ecx
    mov rdi, tls_hash
    call sha256_hash
    mov rsi, tls_hs_secret
    mov rdx, tls_lbl_derived
    mov rcx, 7
    mov r8, tls_hash
    mov rdi, tls_derived
    call derive_secret
    mov rsi, tls_derived
    mov rdx, rsp
    mov rcx, 32
    mov rdi, tls_secret             ; master
    call hkdf_extract
    mov rsi, tls_secret
    mov rdx, tls_lbl_cap
    mov rcx, 12
    mov r8, tls_hash_fin
    mov rdi, tls_c_app
    call derive_secret
    mov rsi, tls_secret
    mov rdx, tls_lbl_sap
    mov rcx, 12
    mov r8, tls_hash_fin
    mov rdi, tls_s_app
    call derive_secret
    add rsp, 64
    pop rdi
    pop rsi
    pop rcx
    ret

; finished_verify: rsi=secret r8=hash rdi=out verify_data
tls_finished_data:
    push rbx
    push r12
    sub rsp, 48                     ; finished key en rsp
    mov rbx, rdi
    mov r12, r8
    push qword 32
    mov rdx, tls_lbl_finished
    mov rcx, 8
    xor r8d, r8d
    xor r9d, r9d
    mov rdi, rsp
    add rdi, 8                      ; tras el push del out_len
    call hkdf_expand_label
    add rsp, 8
    mov rsi, rsp
    mov rdx, 32
    mov r8, r12
    mov r9, 32
    mov rdi, rbx
    call hmac_sha256
    add rsp, 48
    pop r12
    pop rbx
    ret

; ---------- handshake ----------
tls_build_client_hello:             ; -> rcx=len en TLS_PLAIN
    push rbx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov rdi, [net_mem]
    add rdi, 0x1C000
    mov r12, rdi                    ; inicio
    mov byte [rdi], 1
    add rdi, 4                      ; longitud luego
    mov word [rdi], 0x0303
    add rdi, 2
    mov rsi, tls_random32
    mov rcx, 32
    call tls_copy
    mov byte [rdi], 32
    inc rdi
    mov rsi, tls_session
    mov rcx, 32
    call tls_copy
    mov eax, 2
    call tls_put16
    mov eax, 0x1301
    call tls_put16
    mov byte [rdi], 1
    mov byte [rdi + 1], 0
    add rdi, 2
    mov r13, rdi                    ; hueco longitud extensiones
    add rdi, 2
    ; SNI solo si no es IP literal
    mov rsi, web_host
    call net_parse_ip
    test edx, edx
    jnz .no_sni
    mov rsi, web_host
    call tls_strlen
    mov r14, rcx                    ; host len
    xor eax, eax
    call tls_put16                  ; tipo 0
    lea rax, [r14 + 5]
    call tls_put16                  ; ext len
    lea rax, [r14 + 3]
    call tls_put16                  ; list len
    mov byte [rdi], 0
    inc rdi
    mov rax, r14
    call tls_put16
    mov rsi, web_host
    mov rcx, r14
    call tls_copy
.no_sni:
    mov rsi, tls_ext_static
    mov rcx, tls_ext_static_len
    call tls_copy
    mov rsi, tls_pub
    mov rcx, 32
    call tls_copy
    mov rsi, tls_ext_tail
    mov rcx, tls_ext_tail_len
    call tls_copy
    ; longitudes
    mov rax, rdi
    sub rax, r13
    sub rax, 2
    xchg ah, al
    mov [r13], ax
    mov byte [r12 + 1], 0           ; len24, byte alto cero
    mov rax, rdi
    sub rax, r12
    sub rax, 4
    xchg ah, al
    mov [r12 + 2], ax
    mov rcx, rdi
    sub rcx, r12
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rbx
    ret

tls_parse_server_hello:             ; tls_rec_ptr/len -> al ok
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    mov rsi, [tls_rec_ptr]
    mov r13d, [tls_rec_len]
    cmp r13d, 40
    jb .bad
    cmp byte [rsi], 2
    jne .bad
    ; HelloRetryRequest: random magico -> etapa 2, sin soporte aun
    mov rax, [rsi + 6]
    mov rbx, 0x11619AE574AD21CF
    cmp rax, rbx
    je .hrr
    lea r12, [rsi + r13]            ; fin
    ; v5.1: longitud handshake declarada dentro del record
    movzx eax, byte [rsi + 1]
    shl eax, 16
    movzx ebx, byte [rsi + 2]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [rsi + 3]
    or eax, ebx
    add eax, 4
    cmp eax, r13d
    ja .bad
    add rsi, 38                     ; tipo+len+ver+random
    movzx eax, byte [rsi]
    inc rsi
    add rsi, rax                    ; session id
    lea rax, [rsi + 3]              ; v5.1: cipher+compression dentro
    cmp rax, r12
    ja .bad
    call tls_be16
    cmp eax, 0x1301
    jne .bad_cipher
    add rsi, 3                      ; cipher + compression
    lea rax, [rsi + 2]              ; longitud extensiones dentro
    cmp rax, r12
    ja .bad
    call tls_be16
    add rsi, 2
    lea rax, [rsi + rax]
    cmp rax, r12
    ja .bad
    mov r12, rax                    ; fin extensiones
    xor ebx, ebx                    ; flags: 1 version, 2 keyshare
.ext_loop:
    lea rax, [rsi + 4]
    cmp rax, r12
    ja .ext_done
    call tls_be16
    mov r13d, eax                   ; tipo ext
    add rsi, 2
    call tls_be16
    mov ecx, eax                    ; ext len
    add rsi, 2
    lea rax, [rsi + rcx]
    cmp rax, r12
    ja .bad
    cmp r13d, 0x002B
    je .ext_version
    cmp r13d, 0x0033
    je .ext_keyshare
    jmp .ext_next
.ext_version:
    cmp ecx, 2
    jne .bad
    cmp word [rsi], 0x0403
    jne .bad
    or ebx, 1
    jmp .ext_next
.ext_keyshare:
    cmp ecx, 36
    jne .bad
    call tls_be16
    cmp eax, 0x001D
    jne .bad_cipher
    cmp word [rsi + 2], 0x2000
    jne .bad
    push rsi
    push rcx
    lea rsi, [rsi + 4]
    mov rdi, tls_peer
    mov rcx, 32
    call tls_copy
    pop rcx
    pop rsi
    or ebx, 2
.ext_next:
    add rsi, rcx
    jmp .ext_loop
.ext_done:
    cmp ebx, 3
    jne .bad
    mov al, 1
    jmp .out
.hrr:
    mov byte [tls_err], 10
    jmp .fail
.bad_cipher:
    mov byte [tls_err], 5
    jmp .fail
.bad:
    mov byte [tls_err], 4
.fail:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; parsea mensajes handshake completos del transcript
tls_parse_hs_messages:              ; -> al ok
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 64                     ; verify esperado en rsp
.loop:
    mov eax, [tls_trans_len]
    sub eax, [tls_parse_off]
    cmp eax, 4
    jb .ok
    mov rsi, [net_mem]
    add rsi, 0x18000
    mov eax, [tls_parse_off]
    add rsi, rax
    movzx eax, byte [rsi + 1]
    shl eax, 16
    movzx ebx, byte [rsi + 2]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [rsi + 3]
    or eax, ebx                     ; longitud mensaje
    lea r13d, [rax + 4]
    mov eax, [tls_parse_off]
    add eax, r13d
    cmp eax, [tls_trans_len]
    ja .ok                          ; incompleto: esperar mas records
    mov r12, rsi
    movzx eax, byte [rsi]
    cmp al, 8
    je .next
    cmp al, 11
    je .cert
    cmp al, 15
    je .verify
    cmp al, 20
    je .finished
    cmp al, 4
    je .next
    cmp al, 24
    je .keyupdate
    jmp .next
.cert:
    cmp byte [tls_cert_seen], 0
    jne .bad
    mov byte [tls_cert_seen], 1
    lea rsi, [r12 + 4]
    lea ecx, [r13 - 4]
    mov rdi, web_host
    mov r8, tls_leaf_pub
    call qword [0x100008]       ; x509_verify_chain (overlay2)
    mov [tls_x509_err], ah
    mov [tls_cert_ok], al
    test al, al
    jz .bad_cert
    jmp .next
.verify:
    cmp byte [tls_verify_seen], 0
    jne .bad
    cmp byte [tls_cert_ok], 1
    jne .bad_cert
    mov byte [tls_verify_seen], 1
    mov rdi, tls_hash
    mov ecx, [tls_parse_off]    ; transcript hasta antes del CV
    call tls_hash_transcript
    lea rsi, [r12 + 4]
    lea eax, [r13 - 4]
    mov rdi, tls_leaf_pub
    mov rdx, tls_hash
    call qword [0x100018]       ; tls_verify_cv (overlay2)
    mov [tls_verify_ok], al
    test al, al
    jz .bad_verify
    jmp .next
.keyupdate:
    mov byte [tls_err], 11
    jmp .fail
.finished:
    cmp byte [tls_cert_ok], 1   ; v6.1a: sin X509+CV no hay Finished
    jne .bad_cert
    cmp byte [tls_verify_ok], 1
    jne .bad_verify
    cmp r13d, 36
    jne .bad
    mov rdi, tls_hash
    mov ecx, [tls_parse_off]
    call tls_hash_transcript        ; hash sin el Finished
    mov rsi, tls_s_hs
    mov r8, tls_hash
    mov rdi, rsp
    call tls_finished_data
    xor ecx, ecx
    xor ebx, ebx
.cmp:
    mov al, [rsp + rcx]
    xor al, [r12 + 4 + rcx]
    or bl, al
    inc rcx
    cmp rcx, 32
    jb .cmp
    test bl, bl
    jnz .bad_fin
    mov byte [tls_srv_fin], 1
    mov eax, [tls_parse_off]
    add eax, r13d
    mov rdi, tls_hash_fin
    mov ecx, eax
    call tls_hash_transcript        ; hash con Finished servidor
.next:
    add [tls_parse_off], r13d
    jmp .loop
.ok:
    mov al, 1
    jmp .out
.bad_fin:
    mov byte [tls_err], 7
    jmp .fail
.bad_cert:
    mov byte [tls_err], 12
    jmp .fail
.bad_verify:
    mov byte [tls_err], 13
    jmp .fail
.bad:
    mov byte [tls_err], 4
.fail:
    xor eax, eax
.out:
    add rsp, 64
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

tls_handshake:                      ; -> al ok (TCP ya conectado)
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    sub rsp, 64
    mov byte [tls_stage], 1
    mov byte [tls_err], 0
    mov byte [tls_alert], 0
    mov byte [tls_cert_seen], 0
    mov byte [tls_verify_seen], 0
    mov byte [tls_cert_ok], 0
    mov byte [tls_verify_ok], 0
    mov byte [tls_x509_err], 0
    mov byte [tls_srv_fin], 0
    mov byte [tls_tcp_fin], 0
    mov dword [tls_raw_head], 0
    mov dword [tls_raw_tail], 0
    mov dword [tls_trans_len], 0
    mov dword [tls_parse_off], 0
    mov qword [tls_sseq], 0
    mov qword [tls_rseq], 0
    mov rdi, tls_priv
    mov rcx, 32
    call tls_random
    mov rdi, tls_random32
    mov rcx, 32
    call tls_random
    mov rdi, tls_session
    mov rcx, 32
    call tls_random
    ; clave publica: X25519(priv, basepoint 9)
    mov rdi, rsp
    mov rcx, 32
    call tls_zero
    mov byte [rsp], 9
    mov rsi, tls_priv
    mov rdx, rsp
    mov rdi, tls_pub
    call x25519_compute
    call tls_build_client_hello
    mov r12, rcx
    mov rsi, [net_mem]
    add rsi, 0x1C000
    call tls_append_transcript
    test al, al
    jz .fail
    mov word [tls_rec_ver], 0x0301
    mov al, 22
    mov rsi, [net_mem]
    add rsi, 0x1C000
    mov rcx, r12
    xor edx, edx
    call tls_send_record
    mov word [tls_rec_ver], 0x0303
    mov al, 20                      ; CCS compatibilidad middlebox
    mov rsi, tls_ccs_byte
    mov rcx, 1
    xor edx, edx
    call tls_send_record
    ; ServerHello
    mov byte [tls_stage], 2
    mov ebx, 16
.sh_loop:
    mov byte [tls_rec_enc], 0
    call tls_read_record
    test al, al
    jz .fail
    cmp al, 20
    je .sh_ccs
    cmp al, 21
    je .alert_plain
    cmp al, 22
    jne .bad_rec
    mov rsi, [tls_rec_ptr]
    mov ecx, [tls_rec_len]
    call tls_append_transcript
    test al, al
    jz .fail
    call tls_parse_server_hello
    test al, al
    jz .fail
    call tls_consume_record
    jmp .ecdhe
.sh_ccs:
    call tls_consume_record
    dec ebx
    jnz .sh_loop
    jmp .bad_rec
.alert_plain:
    mov rsi, [tls_rec_ptr]
    cmp dword [tls_rec_len], 2
    jb .alert_done
    mov al, [rsi + 1]
    mov [tls_alert], al
.alert_done:
    mov byte [tls_err], 3
    jmp .fail
.bad_rec:
    mov byte [tls_err], 2
    jmp .fail
.ecdhe:
    mov byte [tls_stage], 3
    mov rsi, tls_priv
    mov rdx, tls_peer
    mov rdi, tls_shared
    call x25519_compute
    xor ecx, ecx                ; v5.1: shared todo ceros = abortar
    xor eax, eax                ; (RFC 7748/TLS1.3: peer de orden
.shared_chk:                    ; pequeno, secreto conocido)
    or al, [tls_shared + rcx]
    inc ecx
    cmp ecx, 32
    jb .shared_chk
    test al, al
    jnz .shared_ok
    mov byte [tls_err], 12
    jmp .fail
.shared_ok:
    mov rdi, tls_priv
    mov rcx, 32
    call tls_zero
    call tls_derive_handshake
    mov rdi, tls_shared
    mov rcx, 32
    call tls_zero
    ; vuelo cifrado hasta Finished del servidor
    mov byte [tls_stage], 4
    mov ebx, 32
.flight:
    cmp byte [tls_srv_fin], 1
    je .fin_done
    mov byte [tls_rec_enc], 1
    call tls_read_record
    test al, al
    jz .fail
    cmp al, 20
    je .flight_ccs
    cmp al, 21
    je .alert_enc
    cmp al, 22
    jne .bad_rec
    mov rsi, [tls_rec_ptr]
    mov ecx, [tls_rec_len]
    call tls_append_transcript
    test al, al
    jz .fail
    call tls_parse_hs_messages
    test al, al
    jz .fail
    dec ebx
    jnz .flight
    mov byte [tls_err], 9
    jmp .fail
.flight_ccs:
    call tls_consume_record
    dec ebx
    jnz .flight
    mov byte [tls_err], 9
    jmp .fail
.alert_enc:
    mov rsi, [tls_rec_ptr]
    cmp dword [tls_rec_len], 2
    jb .alert_done
    mov al, [rsi + 1]
    mov [tls_alert], al
    jmp .alert_done
.fin_done:
    mov byte [tls_stage], 5
    call tls_derive_app
    ; Finished cliente con clave handshake
    mov rdi, [net_mem]
    add rdi, 0x1C000
    mov byte [rdi], 20              ; tipo 20, len 0x20 BE en bytes
    mov byte [rdi + 1], 0
    mov byte [rdi + 2], 0
    mov byte [rdi + 3], 32
    mov rsi, tls_c_hs
    mov r8, tls_hash_fin
    lea rdi, [rdi + 4]
    call tls_finished_data
    mov al, 22
    mov rsi, [net_mem]
    add rsi, 0x1C000
    mov rcx, 36
    mov dl, 1
    call tls_send_record
    ; claves de aplicacion
    mov rsi, tls_c_app
    mov rdi, tls_skey
    mov rdx, tls_siv
    call traffic_keys
    mov rsi, tls_s_app
    mov rdi, tls_rkey
    mov rdx, tls_riv
    call traffic_keys
    mov qword [tls_sseq], 0
    mov qword [tls_rseq], 0
    mov byte [tls_stage], 6
    mov al, 0x0B
    call net_attr
    mov rsi, tls_str_ok
    call fs_print
    mov al, 1
    jmp .out
.fail:
    call tls_fail_print
.out:
    add rsp, 64
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

tls_send_app:                       ; rsi=datos rcx=len -> al ok
    push rbx
    push rcx
    push rsi
    push r12
    push r13
    mov r12, rsi
    mov r13, rcx
.loop:
    test r13, r13
    jz .ok
    mov rcx, r13
    cmp rcx, 1200
    jbe .chunk
    mov rcx, 1200
.chunk:
    mov rbx, rcx
    mov al, 23
    mov rsi, r12
    mov dl, 1
    call tls_send_record
    add r12, rbx
    sub r13, rbx
    jmp .loop
.ok:
    mov al, 1
    pop r13
    pop r12
    pop rsi
    pop rcx
    pop rbx
    ret

tls_recv_http:                      ; -> al ok, app data a WEB_BUF
    push rbx
    push rcx
    push rsi
    push rdi
    mov ebx, 512
.loop:
    mov byte [tls_rec_enc], 1
    call tls_read_record
    test al, al
    jz .maybe_ok
    cmp al, 23
    je .app
    cmp al, 22
    je .next                    ; NewSessionTicket etc: ignorar
    cmp al, 21
    je .alert
    jmp .next
.app:
    mov rsi, [tls_rec_ptr]
    mov ecx, [tls_rec_len]
    mov rdi, [net_mem]
    add rdi, 0xC000
    add rdi, [web_len]
    mov rax, 14335              ; v5.1: hueco menos NUL
    sub rax, [web_len]
    cmp rcx, rax
    jbe .copy
    mov rcx, rax
.copy:
    mov eax, ecx
    call tls_copy
    add [web_len], rax
    cmp qword [web_len], 14335
    jae .ok
.next:
    dec ebx
    jnz .loop
    jmp .maybe_ok
.alert:
    mov rsi, [tls_rec_ptr]
    cmp dword [tls_rec_len], 2
    jb .maybe_ok
    mov al, [rsi + 1]
    mov [tls_alert], al
    cmp al, 0
    je .maybe_ok                ; close_notify
    mov byte [tls_err], 3
    jmp .fail
.maybe_ok:
    cmp qword [web_len], 0
    je .fail
.ok:
    mov al, 1
    jmp .out
.fail:
    call tls_fail_print
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

tls_close:
    push rax
    push rcx
    push rsi
    cmp byte [tls_stage], 6
    jne .fin
    mov al, 21
    mov rsi, tls_alert_close
    mov rcx, 2
    mov dl, 1
    call tls_send_record
.fin:
    mov al, 0x11
    xor ecx, ecx
    call tcp_send
    pop rsi
    pop rcx
    pop rax
    ret

; ---------- /tlsdiag: autotest cripto + ultima etapa ----------
tls_diag:
    push rbx
    push rcx
    push rsi
    push rdi
    sub rsp, 128
    xor ebx, ebx                    ; bits sha/gcm/x25519
    mov rsi, tls_test_abc
    mov rcx, 3
    mov rdi, rsp
    call sha256_hash
    mov rsi, rsp
    mov rdi, tls_test_sha
    mov rcx, 32
    call tls_memcmp
    test al, al
    jz .gcm
    or ebx, 1
.gcm:
    mov rdi, rsp
    mov rcx, 64
    call tls_zero                   ; clave/nonce/plain a cero
    lea rax, [rsp + 48]             ; tag
    push rax
    push qword 0
    lea rsi, [rsp + 16 + 32]        ; plain cero (tras pushes)
    mov rcx, 16
    lea rdi, [rsp + 16 + 16]        ; salida
    lea rdx, [rsp + 16]             ; clave
    lea r8, [rsp + 16]              ; nonce (12 de los ceros)
    xor r9d, r9d
    mov al, 1
    call aes128_gcm
    add rsp, 16
    lea rsi, [rsp + 16]
    mov rdi, tls_test_gcm
    mov rcx, 16
    call tls_memcmp
    test al, al
    jz .x25519
    lea rsi, [rsp + 48]
    mov rdi, tls_test_gcm_tag
    mov rcx, 16
    call tls_memcmp
    test al, al
    jz .x25519
    or ebx, 2
.x25519:
    mov rsi, tls_test_x_scalar
    mov rdx, tls_test_x_u
    mov rdi, rsp
    call x25519_compute
    mov rsi, rsp
    mov rdi, tls_test_x_out
    mov rcx, 32
    call tls_memcmp
    test al, al
    jz .print
    or ebx, 4
.print:
    mov al, 0x0B
    call net_attr
    mov rsi, tls_str_diag
    call fs_print
    mov eax, ebx
    and eax, 1
    call fs_dec
    mov rsi, tls_str_diag_gcm
    call fs_print
    mov eax, ebx
    shr eax, 1
    and eax, 1
    call fs_dec
    mov rsi, tls_str_diag_x
    call fs_print
    mov eax, ebx
    shr eax, 2
    and eax, 1
    call fs_dec
    mov rsi, tls_str_diag_stage
    call fs_print
    movzx eax, byte [tls_stage]
    call fs_dec
    mov rsi, tls_str_err
    call fs_print
    movzx eax, byte [tls_err]
    call fs_dec
    mov rsi, tls_str_p256
    call fs_print
    movzx eax, byte [tls_p256_ok]
    call fs_dec
    mov rsi, tls_str_rsa
    call fs_print
    movzx eax, byte [tls_rsa_ok]
    call fs_dec
    mov rsi, tls_str_p384
    call fs_print
    movzx eax, byte [tls_p384_ok]
    call fs_dec
    mov rsi, tls_str_xerr
    call fs_print
    movzx eax, byte [tls_x509_err]
    call fs_dec
    call fs_nl
    add rsp, 128
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret
tls_memcmp:                         ; rsi,rdi,rcx -> al=1 iguales
    push rcx
    push rsi
    push rdi
.loop:
    test rcx, rcx
    jz .eq
    mov al, [rsi]
    cmp al, [rdi]
    jne .ne
    inc rsi
    inc rdi
    dec rcx
    jmp .loop
.eq:
    mov al, 1
    jmp .out
.ne:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    ret

tls_str_tls13:  db "tls13 "
tls_lbl_derived: db "derived"
tls_lbl_chs:    db "c hs traffic"
tls_lbl_shs:    db "s hs traffic"
tls_lbl_cap:    db "c ap traffic"
tls_lbl_sap:    db "s ap traffic"
tls_lbl_key:    db "key"
tls_lbl_iv:     db "iv"
tls_lbl_finished: db "finished"
; extensiones estaticas: supported_groups, sig_algs, key_share(cabecera)
tls_ext_static:
    db 0x00,0x0A, 0x00,0x04, 0x00,0x02, 0x00,0x1D
    db 0x00,0x0D, 0x00,0x08, 0x00,0x06, 0x04,0x03, 0x05,0x03, 0x08,0x04
    db 0x00,0x32, 0x00,0x0A, 0x00,0x08, 0x04,0x03, 0x05,0x03, 0x08,0x04, 0x04,0x01
    db 0x00,0x33, 0x00,0x26, 0x00,0x24, 0x00,0x1D, 0x00,0x20
tls_ext_static_len equ $ - tls_ext_static
; supported_versions + ALPN http/1.1
tls_ext_tail:
    db 0x00,0x2B, 0x00,0x03, 0x02, 0x03,0x04
    db 0x00,0x10, 0x00,0x0B, 0x00,0x09, 0x08, "http/1.1"
tls_ext_tail_len equ $ - tls_ext_tail
tls_str_ok:     db "[TLS] 1.3 X25519 AES128GCM X509-OK", 10, 0
tls_str_fail:   db "[TLS] fallo etapa=", 0
tls_str_err:    db " err=", 0
tls_str_alert:  db " alert=", 0
tls_str_diag:   db "[TLS] diag sha=", 0
tls_str_diag_gcm: db " gcm=", 0
tls_str_diag_x: db " x25519=", 0
tls_str_diag_stage: db " etapa=", 0
tls_str_p256:   db " p256=", 0
tls_str_rsa:    db " rsa=", 0
tls_str_p384:   db " p384=", 0
tls_str_xerr:   db " xerr=", 0
tls_test_abc:   db "abc"
tls_test_sha:   db 0xBA,0x78,0x16,0xBF,0x8F,0x01,0xCF,0xEA,0x41,0x41,0x40,0xDE,0x5D,0xAE,0x22,0x23,0xB0,0x03,0x61,0xA3,0x96,0x17,0x7A,0x9C,0xB4,0x10,0xFF,0x61,0xF2,0x00,0x15,0xAD
tls_test_gcm:   db 0x03,0x88,0xDA,0xCE,0x60,0xB6,0xA3,0x92,0xF3,0x28,0xC2,0xB9,0x71,0xB2,0xFE,0x78
tls_test_gcm_tag: db 0xAB,0x6E,0x47,0xD4,0x2C,0xEC,0x13,0xBD,0xF5,0x3A,0x67,0xB2,0x12,0x57,0xBD,0xDF
tls_test_x_scalar: db 0xA5,0x46,0xE3,0x6B,0xF0,0x52,0x7C,0x9D,0x3B,0x16,0x15,0x4B,0x82,0x46,0x5E,0xDD,0x62,0x14,0x4C,0x0A,0xC1,0xFC,0x5A,0x18,0x50,0x6A,0x22,0x44,0xBA,0x44,0x9A,0xC4
tls_test_x_u:   db 0xE6,0xDB,0x68,0x67,0x58,0x30,0x30,0xDB,0x35,0x94,0xC1,0xA4,0x24,0xB1,0x5F,0x7C,0x72,0x66,0x24,0xEC,0x26,0xB3,0x35,0x3B,0x10,0xA9,0x03,0xA6,0xD0,0xAB,0x1C,0x4C
tls_test_x_out: db 0xC3,0xDA,0x55,0x37,0x9D,0xE9,0xC6,0x90,0x8E,0x94,0xEA,0x4D,0xF2,0x8D,0x08,0x4F,0x32,0xEC,0xCF,0x03,0x49,0x1C,0x71,0xF7,0x54,0xB4,0x07,0x55,0x77,0xA2,0x85,0x52
