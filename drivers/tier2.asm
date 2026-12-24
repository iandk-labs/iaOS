; drivers/tier2.asm - iaOS v7.0c Tier 2 (overlay2, sin estado propio:
; la piel sella overlay2, todo el estado vive en la Arena alta).
;
; Reserva: arena_recalc_ptrs recorta 32 MiB del usable si la Arena
; tiene >=96 MiB y marca [r15+0xAB2]='T' (hueco libre tras kbd
; 0xAB0/flag 0xAB1, antes de K_mem 0xAC0). [r15+0xAB3]: INT8
; 0=off 1=adoptado por tribunal (pesos movidos -> 0). AB4='A' si
; AVX2 activo. La reserva queda bajo la DMA (net_mem) y sobre el
; usable: guardia/mut/grow usan el usable recortado, no la pisan.
;
; Layout reserva (32 MiB):
;   +0x000000 cabecera 4 KiB (magic TIER2IAO, contadores, tribunal)
;   +0x001000 tabla LSH abierta 131072 x 16 B (4 bandas x 16 bits)
;   +0x201000 episodios 32768 x 800 B (simhash + prompt256 + resp512
;             + sello visita; v7.0b, el recall ya no recorta a 250)
;   +0x1B01000 W1q INT8 (H<=8192 x 96) + shifts por bloque 32
;   +0x1BD8000 W2q INT8 (64 x H) + shifts por bloque 32
;   fin 0x1C5C000 = 28.36 MiB <= 32 MiB de reserva
; Episodios append-only en anillo: actualizar = version nueva, la
; vieja sigue hasta que el anillo la pisa. Checkpoint/rollback de
; la guardia restauran cnt/cursor y reconstruyen la tabla.
; Volatil: al arrancar/cargar se reconstruye desde el replay (128);
; lo comido en sesion mas alla de 128 vive hasta apagar (limite
; honesto v7, persistirlo pide formato nuevo tipo IAOSV70).
[BITS 64]
global t2_ensure,t2_status,t2_rebuild,t2_checkpoint,t2_rollback
global t2_insert,t2_recall,t2_simhash,t2_trim,t2_quantize
global t2_forward,t2_selftest,t2_dot_wq_x,t2_dot_h_w2
global t2_l1_slice,t2_l2_slice

T2_MAGIC    equ 0x4F41493252454954 ; "TIER2IAO" LE
T2_TAB_OFF  equ 0x1000
T2_TAB_N    equ 131072
T2_EPI_OFF  equ 0x201000
T2_EPI_CAP  equ 32768
T2_EPI_SZ   equ 800
T2_W1Q_OFF  equ 0x1B01000
T2_W1S_OFF  equ 0x1BD1000
T2_W2Q_OFF  equ 0x1BD8000
T2_W2S_OFF  equ 0x1C58000
T2_EPI_MAGIC equ 0x42314950454F4149 ; "IAOEPI1B" LE
T2_CTX_OFF  equ 0x200           ; rc1f Stage 1C: 4 x 256 B
T2_CTX_CAP  equ 4               ; fin 0x600 < T3_OFF 0x800
T2_CTX_SZ   equ 256
T2_COMP_MAXW equ 32             ; rc2 Stage 2: bits mascara u32
T2_COMP_SCAN equ 512            ; barrido newest-first acotado
; cabecera: +8 cnt +16 cursor +24 hits +32 misses +40 inserts
; +48 ckpt_cnt +56 ckpt_cursor +64 int8_estado +72 base_cyc
; +80 cand_cyc +88 base_exact +96 cand_exact +104 base_fit
; +112 cand_fit +120 quant_h +128 selftest +136 rebuilds
; +144 last_ham +152 last_dice +160 query_id
; +168 latch one-shot epi_usb_loaded +176 ultimo cnt epi guardado/cargado
; +184 ctx_cnt +192 ctx_head +200 ctx_rescues +208 ctx_skips (rc1f)
; +216 comp_hits +224 comp_parts +232 comp_misses (rc2 Stage 2)
; +240 comp_cov_last +248 comp_self +256 comp_cyc_last (rc3)
; +0x200 anillo contexto 4 turnos x 256 B (prompts ancla)

; -> RAX base reserva o 0. No reconstruye (ver t2_rebuild).
t2_base:
    cmp byte [r15 + 0xAB2], 'T'
    jne .no
    mov rax, r15
    add rax, [r15 + 0x28]
    ret
.no:
    xor eax, eax
    ret

; -> RAX base o 0; inicializa cabecera+tabla si magic no casa.
t2_ensure:
    push rcx
    push rdi
    call t2_base
    test rax, rax
    jz .out
    mov rcx, T2_MAGIC
    cmp [rax], rcx
    jne .init
    cmp qword [rax + 8], T2_EPI_CAP
    ja .init
    cmp qword [rax + 16], T2_EPI_CAP
    jae .init
    jmp .out
.init:
    push rax
    mov rdi, rax
    xor eax, eax
    mov rcx, 0x1000 / 8
    cld
    rep stosq
    pop rax
    push rax
    lea rdi, [rax + T2_TAB_OFF]
    mov rcx, (T2_TAB_N * 16) / 8
    xor eax, eax
    rep stosq
    pop rax
    mov rcx, T2_MAGIC
    mov [rax], rcx
.out:
    pop rdi
    pop rcx
    ret

t2_status:                      ; -> RAX cabecera o 0
    jmp t2_ensure

; Limpia indice y lo reconstruye desde el replay vivo (<=128).
t2_rebuild:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    call t2_ensure
    test rax, rax
    jz .out
    cmp qword [rax + 168], 1    ; Stage 1B: recien cargado desde USB
    jne .do_rebuild
    mov qword [rax + 168], 0
    jmp .out
.do_rebuild:
    mov r12, rax
    mov qword [r12 + 8], 0
    mov qword [r12 + 16], 0
    lea rdi, [r12 + T2_TAB_OFF]
    xor eax, eax
    mov rcx, (T2_TAB_N * 16) / 8
    cld
    rep stosq
    inc qword [r12 + 136]
    xor rbx, rbx
    cmp qword [r15 + 0x70], 0   ; rc1f: replay vacio = /reset
    jne .slot
    call t2_ctx_clear           ; limpia Stage 1C sin tocar kernel
    jmp .out
.slot:
    cmp rbx, [r15 + 0x70]
    jae .out
    mov rax, rbx
    shl rax, 10
    lea rsi, [r15 + rax + 0x6800]
    lea rdi, [r15 + rax + 0x6800 + 256]
    cmp byte [rsi], 0
    je .next
    cmp byte [rdi], 0
    je .next
    call t2_insert
.next:
    inc rbx
    jmp .slot
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

t2_checkpoint:
    push rax
    call t2_ensure
    test rax, rax
    jz .out
    mov rcx, [rax + 8]
    mov [rax + 48], rcx
    mov rcx, [rax + 16]
    mov [rax + 56], rcx
.out:
    pop rax
    ret

; Rollback guardia: cnt/cursor al checkpoint y tabla reconstruida
; desde los episodios vivos (las versiones del intento quedan
; fuera; si el intento dio la vuelta al anillo, lo pisado se pierde).
t2_rollback:
    push rax
    push rbx
    push rcx
    push rdi
    push r12
    call t2_ensure
    test rax, rax
    jz .out
    mov r12, rax
    mov rcx, [r12 + 48]
    mov [r12 + 8], rcx
    mov rcx, [r12 + 56]
    mov [r12 + 16], rcx
    lea rdi, [r12 + T2_TAB_OFF]
    xor eax, eax
    mov rcx, (T2_TAB_N * 16) / 8
    cld
    rep stosq
    xor rbx, rbx
.epi:
    cmp rbx, [r12 + 8]
    jae .out
    mov rax, rbx
    imul rax, T2_EPI_SZ
    lea rax, [r12 + rax + T2_EPI_OFF]
    mov rsi, [rax]              ; simhash
    mov rdi, rbx
    mov rax, r12
    call t2_tab_insert
    inc rbx
    jmp .epi
.out:
    pop r12
    pop rdi
    pop rcx
    pop rbx
    pop rax
    ret

; RAX=base RSI=simhash RDI=idx episodio: 4 entradas de banda.
; Entrada: +0 simhash +8 idx32 +12 clave32 (banda<<16|valor16).
; Vacia = idx 0 y clave 0 y simhash 0 (idx0 banda0 valor0 colisiona
; con vacia: se guarda idx+1).
t2_tab_insert:
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    mov r10, rax                ; base
    mov r11, rsi                ; simhash
    lea r9, [rdi + 1]           ; idx+1
    xor r8, r8                  ; banda
.band:
    mov rcx, r8
    shl rcx, 4
    mov rdx, r11
    shr rdx, cl
    and edx, 0xFFFF
    mov eax, r8d
    shl eax, 16
    or eax, edx                 ; clave
    mov ebx, eax
    imul ebx, ebx, 2654435761
    shr ebx, 15                 ; hash -> 17 bits
    and ebx, T2_TAB_N - 1
    xor rcx, rcx                ; sondas
.probe:
    cmp rcx, 256
    jae .next_band
    mov edx, ebx
    shl rdx, 4
    lea rdx, [r10 + rdx + T2_TAB_OFF]
    cmp dword [rdx + 8], 0
    je .store
    cmp [rdx + 12], eax
    jne .probe_next
    cmp [rdx + 8], r9d
    je .next_band               ; ya estaba
.probe_next:
    inc ebx
    and ebx, T2_TAB_N - 1
    inc rcx
    jmp .probe
.store:
    mov [rdx], r11
    mov [rdx + 8], r9d
    mov [rdx + 12], eax
.next_band:
    inc r8
    cmp r8, 4
    jb .band
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret

; RSI=prompt RDI=respuesta: episodio nuevo (append-only).
t2_insert:
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdi
    cmp byte [r12], 0
    je .out
    cmp byte [r13], 0
    je .out
    call t2_ensure
    test rax, rax
    jz .out
    mov r14, rax                ; base
    mov rsi, r12
    call t2_simhash
    mov rbx, rax                ; simhash
    mov rcx, [r14 + 16]         ; cursor = idx
    mov rax, rcx
    imul rax, T2_EPI_SZ
    lea rdi, [r14 + rax + T2_EPI_OFF]
    mov [rdi], rbx
    mov qword [rdi + 776], 0    ; sello visita (tras resp512)
    push rcx
    lea rdi, [rdi + 8]
    mov rsi, r12
    mov rcx, 255
    mov r8, 256
    call t2_copy_field
    pop rcx
    mov rax, rcx
    imul rax, T2_EPI_SZ
    lea rdi, [r14 + rax + T2_EPI_OFF + 264]
    mov rsi, r13
    push rcx
    mov rcx, 511                ; v7.0b: respuesta entera
    mov r8, 512
    call t2_copy_field
    pop rcx
    mov rax, r14
    mov rsi, rbx
    mov rdi, rcx
    call t2_tab_insert
    inc rcx
    cmp rcx, T2_EPI_CAP
    jb .cur_ok
    xor ecx, ecx
.cur_ok:
    mov [r14 + 16], rcx
    cmp qword [r14 + 8], T2_EPI_CAP
    jae .cnt_ok
    inc qword [r14 + 8]
.cnt_ok:
    inc qword [r14 + 40]
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

; RSI=src RDI=dst RCX=max R8=bytes del campo: copia con NUL y
; rellena a cero el resto (sin basura de la version anterior).
t2_copy_field:
    push rax
    push rcx
    push rdx
    xor edx, edx
.cp:
    cmp rdx, rcx
    jae .pad
    mov al, [rsi + rdx]
    mov [rdi + rdx], al
    test al, al
    jz .pad_from
    inc rdx
    jmp .cp
.pad:
    mov byte [rdi + rdx], 0
    inc rdx
.pad_from:
    cmp rdx, r8
    jae .done
    mov byte [rdi + rdx], 0
    inc rdx
    jmp .pad_from
.done:
    pop rdx
    pop rcx
    pop rax
    ret

; ---------- rasgos: palabras + trigramas ----------
; Extrae rasgos de RSI a la lista en RDI (hashes u64, max RCX),
; pesos en RDX (bytes). Devuelve RAX=n. Minusculas, acentos
; plegados, stopwords definicionales fuera (si todo era stopword,
; segunda pasada incluyendolas). Rasgo palabra peso2, trigramas
; con borde ^..$ peso1, bigrama de palabras peso1.
; Marco: rsp+0..255 palabra actual, +256 prev_hash, +264 n,
; +272 lista, +280 pesos, +288 max, +296 incluir_stop, +304 src
t2_features:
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
    push r14
    sub rsp, 320
    mov [rsp + 272], rdi
    mov [rsp + 280], rdx
    mov [rsp + 288], rcx
    mov [rsp + 304], rsi
    mov qword [rsp + 296], 0
.pass:
    mov qword [rsp + 256], 0    ; prev_hash
    mov qword [rsp + 264], 0    ; n
    mov rsi, [rsp + 304]
.word_start:
    ; saltar no-alfanumericos
    movzx eax, byte [rsi]
    test al, al
    jz .pass_done
    call t2_fold
    test al, al
    jnz .word_go
    inc rsi
    jmp .word_start
.word_go:
    xor rbx, rbx                ; len palabra
.w_loop:
    movzx eax, byte [rsi]
    test al, al
    jz .w_done
    call t2_fold
    test al, al
    jz .w_done
    cmp rbx, 48
    jae .w_skip
    mov [rsp + rbx], al
    inc rbx
.w_skip:
    inc rsi
    jmp .w_loop
.w_done:
    mov byte [rsp + rbx], 0
    cmp qword [rsp + 296], 1
    je .emit_word
    ; stopword?
    lea rdi, [rel t2_stopwords]
.stop_loop:
    cmp byte [rdi], 0
    je .emit_word
    xor rcx, rcx
.stop_cmp:
    mov al, [rdi + rcx]
    cmp al, [rsp + rcx]
    jne .stop_next
    test al, al
    jz .is_stop
    inc rcx
    jmp .stop_cmp
.stop_next:
    cmp byte [rdi], 0
    je .stop_adv
    inc rdi
    jmp .stop_next
.stop_adv:
    inc rdi
    jmp .stop_loop
.is_stop:
    jmp .word_start
.emit_word:
    ; hash palabra FNV-1a 64
    mov rax, 14695981039346656037
    mov r10, 1099511628211
    xor rcx, rcx
.wh:
    movzx edx, byte [rsp + rcx]
    test dl, dl
    jz .wh_done
    xor rax, rdx
    imul rax, r10
    inc rcx
    jmp .wh
.wh_done:
    mov r12, rax                ; hash palabra
    mov rdx, 2
    call t2_feat_add
    ; bigrama con prev
    cmp qword [rsp + 256], 0
    je .no_bigram
    mov rax, [rsp + 256]
    rol rax, 27
    xor rax, r12
    imul rax, r10
    mov rdx, 1
    call t2_feat_add
.no_bigram:
    mov [rsp + 256], r12
    ; trigramas ^palabra$ : posiciones -1..len-1
    lea r13, [rbx + 1]          ; total trigramas = len+1
    xor r14, r14                ; i
.tri:
    cmp r14, r13
    jae .word_start
    mov rax, 14695981039346656037
    xor rcx, rcx                ; k=0..2, indice = i+k-1
.tri_k:
    lea rdx, [r14 + rcx - 1]
    cmp rdx, 0
    jl .tri_borde
    cmp rdx, rbx
    jae .tri_borde
    movzx edx, byte [rsp + rdx]
    jmp .tri_mix
.tri_borde:
    mov edx, '^'
    test rcx, rcx
    jz .tri_mix
    mov edx, '$'
.tri_mix:
    xor rax, rdx
    imul rax, r10
    inc rcx
    cmp rcx, 3
    jb .tri_k
    mov rdx, 1
    call t2_feat_add
    inc r14
    jmp .tri
.pass_done:
    cmp qword [rsp + 264], 0
    jne .done
    cmp qword [rsp + 296], 1
    je .done
    mov qword [rsp + 296], 1
    jmp .pass
.done:
    mov rax, [rsp + 264]
    add rsp, 320
    pop r14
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

; RAX=hash RDX=peso, marco de t2_features en RSP+... ojo: llamado
; con la pila del llamante tras pushes: el marco esta en
; [rsp+8] (ret) + 0 del sub. Se accede via rbp implicito no:
; usamos offsets desde rsp ajustados (+8 por la direccion retorno).
t2_feat_add:
    push rcx
    push rdi
    mov rcx, [rsp + 24 + 264]   ; n (8 ret + 16 pushes)
    cmp rcx, [rsp + 24 + 288]
    jae .full
    mov rdi, [rsp + 24 + 272]
    mov [rdi + rcx*8], rax
    mov rdi, [rsp + 24 + 280]
    mov [rdi + rcx], dl
    inc rcx
    mov [rsp + 24 + 264], rcx
.full:
    pop rdi
    pop rcx
    ret

; AL=byte -> AL plegado [a-z0-9] o 0 si separador
t2_fold:
    cmp al, 0xE1
    je .a
    cmp al, 0xC1
    je .a
    cmp al, 0xE9
    je .e
    cmp al, 0xC9
    je .e
    cmp al, 0xED
    je .i
    cmp al, 0xCD
    je .i
    cmp al, 0xF3
    je .o
    cmp al, 0xD3
    je .o
    cmp al, 0xFA
    je .u
    cmp al, 0xDA
    je .u
    cmp al, 0xFC
    je .u
    cmp al, 0xDC
    je .u
    cmp al, 0xF1
    je .n
    cmp al, 0xD1
    jne .ascii
.n:
    mov al, 'n'
    ret
.a:
    mov al, 'a'
    ret
.e:
    mov al, 'e'
    ret
.i:
    mov al, 'i'
    ret
.o:
    mov al, 'o'
    ret
.u:
    mov al, 'u'
    ret
.ascii:
    cmp al, 'A'
    jb .chk
    cmp al, 'Z'
    ja .chk
    add al, 32
.chk:
    cmp al, 'a'
    jb .digit
    cmp al, 'z'
    jbe .ok
.digit:
    cmp al, '0'
    jb .sep
    cmp al, '9'
    ja .sep
.ok:
    ret
.sep:
    xor eax, eax
    ret

; RSI=texto -> RAX SimHash64
t2_simhash:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    sub rsp, 256 + 256 * 8 + 256
    lea rdi, [rsp + 256]        ; lista hashes
    lea rdx, [rsp + 256 + 256 * 8] ; pesos
    mov rcx, 256
    call t2_features
    mov r8, rax                 ; n rasgos
    lea rdi, [rsp]
    xor eax, eax
    mov rcx, 32
    cld
    rep stosq                   ; acumuladores i16[64] a cero
    xor rbx, rbx                ; i rasgo
.feat:
    cmp rbx, r8
    jae .bits
    mov rax, [rsp + 256 + rbx*8]
    movzx r9d, byte [rsp + 256 + 256 * 8 + rbx]
    xor rcx, rcx                ; bit
.bit:
    bt rax, rcx
    jc .mas
    sub [rsp + rcx*2], r9w
    jmp .bit_next
.mas:
    add [rsp + rcx*2], r9w
.bit_next:
    inc rcx
    cmp rcx, 64
    jb .bit
    inc rbx
    jmp .feat
.bits:
    xor eax, eax
    xor rcx, rcx
.sign:
    cmp word [rsp + rcx*2], 0
    jle .sign_next
    bts rax, rcx
.sign_next:
    inc rcx
    cmp rcx, 64
    jb .sign
    add rsp, 256 + 256 * 8 + 256
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; RSI=consulta RDI=salida512 -> AL=1 si recall sirve respuesta.
; Candidatos por bandas LSH; verificacion: Hamming<=16 y Dice de
; rasgos >=600/1000 (o nucleo exacto). Gana el mejor Dice, desempate
; menor Hamming y version mas nueva (cursor-idx modular).
t2_recall:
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
    push r14
    sub rsp, 256 * 8 + 256 + 128
    ; rsp+0 rasgos q, +2048 pesos, +2304 simhash q, +2312 base
    ; +2320 salida, +2328 mejor idx(-1), +2336 mejor dice
    ; +2344 mejor ham, +2352 n rasgos q
    mov [rsp + 2320], rdi
    mov r12, rsi
    call t2_ensure
    test rax, rax
    jz .no
    cmp qword [rax + 8], 0
    je .no
    mov [rsp + 2312], rax
    mov rsi, r12
    call t2_simhash
    mov [rsp + 2304], rax
    mov rsi, r12
    lea rdi, [rsp]
    lea rdx, [rsp + 2048]
    mov rcx, 256
    call t2_features
    mov [rsp + 2352], rax
    test rax, rax
    jz .no
    mov rax, [rsp + 2312]
    inc qword [rax + 160]       ; query_id
    mov qword [rsp + 2328], -1
    mov qword [rsp + 2336], 0
    mov qword [rsp + 2344], 65
    xor r13, r13                ; banda
.band:
    mov rcx, r13
    shl rcx, 4
    mov rdx, [rsp + 2304]
    shr rdx, cl
    and edx, 0xFFFF
    mov eax, r13d
    shl eax, 16
    or eax, edx
    mov r14d, eax               ; clave
    imul ebx, eax, 2654435761
    shr ebx, 15
    and ebx, T2_TAB_N - 1
    xor r8, r8                  ; sondas
.probe:
    cmp r8, 512
    jae .next_band
    mov edx, ebx
    shl rdx, 4
    mov rax, [rsp + 2312]
    lea rdx, [rax + rdx + T2_TAB_OFF]
    cmp dword [rdx + 8], 0
    je .next_band               ; hueco: fin de cluster
    cmp [rdx + 12], r14d
    jne .probe_next
    ; candidato: idx = [rdx+8]-1, simhash entrada [rdx]
    mov r9d, [rdx + 8]
    dec r9                      ; idx
    cmp r9, T2_EPI_CAP
    jae .probe_next
    mov rax, [rdx]
    xor rax, [rsp + 2304]
    popcnt rax, rax             ; Hamming
    cmp rax, 16
    ja .probe_next
    mov r10, rax                ; ham
    mov rax, r9
    imul rax, T2_EPI_SZ
    mov rcx, [rsp + 2312]
    lea r11, [rcx + rax + T2_EPI_OFF] ; episodio
    mov rax, [rdx]
    cmp [r11], rax
    jne .probe_next             ; entrada vieja (slot pisado)
    mov rax, [rsp + 2312]
    mov rax, [rax + 160]
    cmp [r11 + 776], rax
    je .probe_next              ; ya evaluado en otra banda
    mov [r11 + 776], rax
    ; Dice rasgos consulta vs prompt episodio
    push r8
    push r9
    push r10
    push r11
    push r13
    push r14
    push rbx
    lea rsi, [r11 + 8]
    sub rsp, 256 * 8 + 256      ; rasgos candidato
    lea rdi, [rsp]
    lea rdx, [rsp + 2048]
    mov rcx, 256
    call t2_features
    mov rcx, rax                ; n candidato
    lea rsi, [rsp]              ; rasgos candidato
    lea rdi, [rsp + 256 * 8 + 256 + 56] ; rasgos consulta
    mov rdx, [rsp + 256 * 8 + 256 + 56 + 2352]
    call t2_dice                ; -> RAX dice x1000
    add rsp, 256 * 8 + 256
    pop rbx
    pop r14
    pop r13
    pop r11
    pop r10
    pop r9
    pop r8
    cmp rax, 600
    jb .probe_next
    cmp rax, [rsp + 2336]
    ja .take
    jb .probe_next
    cmp r10, [rsp + 2344]
    jb .take
    ja .probe_next
    ; empate Dice y Hamming: gana version mas nueva
    mov rcx, [rsp + 2312]
    mov rcx, [rcx + 16]         ; cursor
    dec rcx
    mov rdx, rcx
    sub rdx, r9
    and edx, T2_EPI_CAP - 1     ; edad candidato
    sub rcx, [rsp + 2328]
    and ecx, T2_EPI_CAP - 1     ; edad mejor actual
    cmp rdx, rcx
    jae .probe_next
.take:
    mov [rsp + 2336], rax
    mov [rsp + 2344], r10
    mov [rsp + 2328], r9
.probe_next:
    inc ebx
    and ebx, T2_TAB_N - 1
    inc r8
    jmp .probe
.next_band:
    inc r13
    cmp r13, 4
    jb .band
    cmp qword [rsp + 2328], -1
    je .miss
    mov rax, [rsp + 2328]
    imul rax, T2_EPI_SZ
    mov rcx, [rsp + 2312]
    lea rsi, [rcx + rax + T2_EPI_OFF + 264]
    mov rdi, [rsp + 2320]
    mov rcx, 511                ; v7.0b: sirve el aire entero
    xor edx, edx
.serve:
    cmp rdx, rcx
    jae .serve_done
    mov al, [rsi + rdx]
    mov [rdi + rdx], al
    test al, al
    jz .serve_done
    inc rdx
    jmp .serve
.serve_done:
    mov byte [rdi + rdx], 0
    mov rax, [rsp + 2312]
    inc qword [rax + 24]
    mov rcx, [rsp + 2344]
    mov [rax + 144], rcx
    mov rcx, [rsp + 2336]
    mov [rax + 152], rcx
    mov al, 1
    jmp .out
.miss:
    mov rax, [rsp + 2312]
    inc qword [rax + 32]
.no:
    xor eax, eax
.out:
    add rsp, 256 * 8 + 256 + 128
    pop r14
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

; RSI=rasgos A RCX=nA RDI=rasgos B RDX=nB -> RAX Dice x1000
; Conjuntos con duplicados contados una vez por lado (busqueda
; lineal, n<=256: peor 65k comparaciones por candidato).
t2_dice:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    xor r8, r8                  ; interseccion
    xor r9, r9                  ; unicos A
    xor rbx, rbx                ; i
.ia:
    cmp rbx, rcx
    jae .done_a
    mov rax, [rsi + rbx*8]
    xor r10, r10
.dup_a:
    cmp r10, rbx
    jae .uniq_a
    cmp rax, [rsi + r10*8]
    je .next_a
    inc r10
    jmp .dup_a
.uniq_a:
    inc r9
    xor r10, r10
.in_b:
    cmp r10, rdx
    jae .next_a
    cmp rax, [rdi + r10*8]
    je .hit
    inc r10
    jmp .in_b
.hit:
    inc r8
.next_a:
    inc rbx
    jmp .ia
.done_a:
    xor r11, r11                ; unicos B
    xor rbx, rbx
.ib:
    cmp rbx, rdx
    jae .calc
    mov rax, [rdi + rbx*8]
    xor r10, r10
.dup_b:
    cmp r10, rbx
    jae .uniq_b
    cmp rax, [rdi + r10*8]
    je .next_b
    inc r10
    jmp .dup_b
.uniq_b:
    inc r11
.next_b:
    inc rbx
    jmp .ib
.calc:
    lea rax, [r9 + r11]
    test rax, rax
    jz .zero
    mov rcx, rax
    lea rax, [r8 * 2]
    imul rax, 1000
    xor edx, edx
    div rcx
    jmp .out
.zero:
    xor eax, eax
.out:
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

; RDI=buf (<=511, buffer de 512) -> RAX longitud tras cortar en
; la ultima frase
; completa si la respuesta quedo a medias. Solo corta si hay un
; ". "/"! "/"? " tras >=40 chars y el final no es cierre. No toca
; respuestas cortas ni exactas de una frase (tribunal intacto:
; se aplica en la capa busca/ingesta, no en chat_reply).
t2_trim:
    push rbx
    push rcx
    push rdx
    xor ecx, ecx
.len:
    cmp byte [rdi + rcx], 0
    je .have_len
    inc rcx
    cmp rcx, 511                ; v7.0b: aire entero, no solo 255
    jb .len
.have_len:
    cmp rcx, 48
    jb .out
    mov al, [rdi + rcx - 1]
    cmp al, '.'
    je .out
    cmp al, '!'
    je .out
    cmp al, '?'
    je .out
    mov rbx, -1                 ; ultimo cierre
    xor edx, edx
.scan:
    lea rax, [rdx + 1]
    cmp rax, rcx
    jae .scan_done
    mov al, [rdi + rdx]
    cmp al, '.'
    je .chk_sp
    cmp al, '!'
    je .chk_sp
    cmp al, '?'
    jne .scan_next
.chk_sp:
    cmp byte [rdi + rdx + 1], ' '
    jne .scan_next
    cmp rdx, 40
    jb .scan_next
    mov rbx, rdx
.scan_next:
    inc rdx
    jmp .scan
.scan_done:
    cmp rbx, -1
    je .out
    lea rcx, [rbx + 1]
    mov byte [rdi + rcx], 0
.out:
    mov rax, rcx
    pop rdx
    pop rcx
    pop rbx
    ret

; ---------- INT8 AVX2 ----------
; W en [-128,128], H en [0,64]: con escala por bloque de 32
; (shift 0 si el bloque cabe en i8 [-128,127], 1 solo si hay
; un +128; v7.0c: un -128 solo ya no dispara el shift ni se
; recorta a -127) la sombra es casi exacta. L1 v7.0b: W1q i8 firmado como W2q, desempaquetado
; vpmovsxbw + vpmaddwd contra X i16 directo. La v7.0 usaba
; Wu=Wq+128 unsigned x X con vpmaddubsw asumiendo X en
; [-34,34], pero palabra de 1 caracter escala V x4 (clamp 24)
; y X=C+P llega a 106: pareja 255*106*2=54060 > 32767 y
; saturaba en silencio. Con i8 firmado la pareja vpmaddwd
; vale <=2*128*32768 en i32: sin saturacion para todo X i16,
; y sin correccion -128*sum(X). L2: H unsigned natural x
; W2q signed con vpmaddubsw (pareja en [-16384,16256], seguro).
; Almacenamiento permutado por bloque [0-7,16-23,8-15,24-31].

; Cuantiza W1/W2 vivos a la sombra. -> AL=1 ok (AVX2 y H%32=0)
t2_quantize:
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
    push r14
    cmp byte [r15 + 0xAB4], 'A'
    jne .fail
    mov rax, [r15 + 0x20]       ; H
    test rax, 31
    jnz .fail
    cmp rax, 64
    jb .fail
    cmp rax, 8192
    ja .fail
    call t2_ensure
    test rax, rax
    jz .fail
    mov r14, rax                ; base
    mov r13, [r15 + 0x20]       ; H
    ; --- W1: filas H x 96, 3 bloques ---
    xor r12, r12                ; j
.w1_row:
    cmp r12, r13
    jae .w2
    imul rsi, r12, 192
    add rsi, [r15 + 0x40]       ; fila W1
    imul rdi, r12, 96
    lea rdi, [r14 + rdi + T2_W1Q_OFF]
    lea r8, [r12 + r12 * 2]     ; j*3 shifts
    lea r8, [r14 + r8 + T2_W1S_OFF]
    xor rbx, rbx                ; bloque
.w1_blk:
    cmp rbx, 3
    jae .w1_next
    mov r9, rbx
    shl r9, 6
    add r9, rsi    ; 32 words
    xor ecx, ecx
    xor r10d, r10d              ; 1 si algun w fuera de [-128,127]
    xor r11d, r11d              ; OR de pesos (0 = todo-cero)
.w1_max2:
    movsx eax, word [r9 + rcx * 2]
    or r11d, eax
    cmp eax, 127
    jg .w1_need
    cmp eax, -128
    jge .w1_ok
.w1_need:
    mov r10d, 1
.w1_ok:
    inc rcx
    cmp rcx, 32
    jb .w1_max2
    test r11d, r11d
    jnz .w1_nz
    mov byte [r8 + rbx], 0x80   ; bit7 todo-cero, shift 0
    xor r11d, r11d
    jmp .w1_shift_ok
.w1_nz:
    mov [r8 + rbx], r10b
    mov r11d, r10d
.w1_shift_ok:
    push rdi
    mov rax, rbx
    shl rax, 5
    add rdi, rax
    call t2_quant_block_s       ; r9=src32 rdi=dst32 r11d=shift (i8)
    pop rdi
    inc rbx
    jmp .w1_blk
.w1_next:
    inc r12
    jmp .w1_row
.w2:
    ; --- W2: filas 64 x H, H/32 bloques ---
    xor r12, r12                ; k
.w2_row:
    cmp r12, 64
    jae .done
    mov rsi, r12
    imul rsi, r13
    shl rsi, 1
    add rsi, [r15 + 0x50]       ; fila W2
    mov rdi, r12
    imul rdi, r13
    lea rdi, [r14 + rdi + T2_W2Q_OFF]
    mov rax, r13
    shr rax, 5                  ; bloques por fila
    imul rax, r12
    lea r8, [r14 + rax + T2_W2S_OFF]
    xor rbx, rbx
.w2_blk:
    mov rax, r13
    shr rax, 5
    cmp rbx, rax
    jae .w2_next
    mov r9, rbx
    shl r9, 6
    add r9, rsi
    xor ecx, ecx
    xor r10d, r10d              ; 1 si algun w fuera de [-128,127]
    xor r11d, r11d              ; OR de pesos (0 = todo-cero)
.w2_max:
    movsx eax, word [r9 + rcx * 2]
    or r11d, eax
    cmp eax, 127
    jg .w2_need
    cmp eax, -128
    jge .w2_ok
.w2_need:
    mov r10d, 1
.w2_ok:
    inc rcx
    cmp rcx, 32
    jb .w2_max
    test r11d, r11d
    jnz .w2_nz
    mov byte [r8 + rbx], 0x80   ; bit7 todo-cero, shift 0
    xor r11d, r11d
    jmp .w2_shift_ok
.w2_nz:
    mov [r8 + rbx], r10b
    mov r11d, r10d
.w2_shift_ok:
    push rdi
    mov rax, rbx
    shl rax, 5
    add rdi, rax
    call t2_quant_block_s
    pop rdi
    inc rbx
    jmp .w2_blk
.w2_next:
    inc r12
    jmp .w2_row
.done:
    mov [r14 + 120], r13
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r14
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

; R9=src i16[32] RDI=dst i8[32] R11D=shift: Wq=clamp(W>>shift)
; permutado [0-7,16-23,8-15,24-31]. Preserva rbx,r12-r14,rsi,r8.
t2_quant_block_s:
    push rax
    push rcx
    push rdx
    xor ecx, ecx
.dst:
    cmp rcx, 32
    jae .done
    mov edx, ecx
    and edx, 7
    mov eax, ecx
    shr eax, 3
    cmp eax, 1
    je .g16
    cmp eax, 2
    je .g8
    cmp eax, 3
    je .g24
    jmp .idx
.g16:
    add edx, 16
    jmp .idx
.g8:
    add edx, 8
    jmp .idx
.g24:
    add edx, 24
.idx:
    movsx eax, word [r9 + rdx * 2]
    test r11d, r11d
    jz .no_shift
    inc eax
    sar eax, 1
.no_shift:
    cmp eax, 127
    jle .lo
    mov eax, 127
.lo:
    cmp eax, -128
    jge .st
    mov eax, -128
.st:
    mov [rdi + rcx], al
    inc rcx
    jmp .dst
.done:
    pop rdx
    pop rcx
    pop rax
    ret

; RSI=W1q i8 permutado[32] RDI=X i16[32] -> EAX sum(X*Wq)
; Almacen [0-7,16-23,8-15,24-31]: X se permuta igual al cargar
; (mitad baja = X[0-7]+X[16-23], mitad alta = X[8-15]+X[24-31])
; y W se desempaqueta i8->i16 en el mismo orden. vpmaddwd no
; satura: pareja <= 2*128*32768 << i32, para cualquier X i16.
t2_dot_wq_x:
    vpmovsxbw ymm0, oword [rsi]         ; Wq almacen[0..15] -> i16
    vpmovsxbw ymm1, oword [rsi + 16]    ; Wq almacen[16..31] -> i16
    vmovdqu xmm2, [rdi]                 ; X[0..7]
    vinserti128 ymm2, ymm2, oword [rdi + 32], 1  ; + X[16..23]
    vmovdqu xmm3, [rdi + 16]            ; X[8..15]
    vinserti128 ymm3, ymm3, oword [rdi + 48], 1  ; + X[24..31]
    vpmaddwd ymm0, ymm0, ymm2
    vpmaddwd ymm1, ymm1, ymm3
    vpaddd ymm0, ymm0, ymm1
    vextracti128 xmm2, ymm0, 1
    vpaddd xmm0, xmm0, xmm2
    vpshufd xmm2, xmm0, 0x4E
    vpaddd xmm0, xmm0, xmm2
    vpshufd xmm2, xmm0, 0xB1
    vpaddd xmm0, xmm0, xmm2
    vmovd eax, xmm0
    vzeroupper
    ret

; RSI=W2q permutado[32] RDI=H i16[32] (0..64) -> EAX sum(H*Wq)
t2_dot_h_w2:
    vmovdqu ymm0, [rdi]
    vmovdqu ymm1, [rdi + 32]
    vpackuswb ymm0, ymm0, ymm1
    vmovdqu ymm2, [rsi]
    vpmaddubsw ymm3, ymm0, ymm2
    vpcmpeqw ymm4, ymm4, ymm4
    vpsrlw ymm4, ymm4, 15
    vpmaddwd ymm3, ymm3, ymm4
    vextracti128 xmm2, ymm3, 1
    vpaddd xmm3, xmm3, xmm2
    vpshufd xmm2, xmm3, 0x4E
    vpaddd xmm3, xmm3, xmm2
    vpshufd xmm2, xmm3, 0xB1
    vpaddd xmm3, xmm3, xmm2
    vmovd eax, xmm3
    vzeroupper
    ret

; ---------- INT8 SMP inline ----------
; Jobs 6/7 de smp_dispatch: cada nucleo su rango contiguo de
; filas (misma particion que smp_calc_range), dots INLINE en el
; bucle de bloques y un solo vzeroupper al salir del slice
; (v7.0: BSP solo, call+vzeroupper por bloque de 32: el tribunal
; comparaba INT8 1 nucleo contra i16 SMP4). Imports kernel via
; cabecera overlay1, OJO niveles (v7.0c, auditoria Quique):
; [0x601D8]=&imp_nig_smp_dispatch y [imp]=smp_dispatch (codigo:
; doble indireccion basta, se quiere la direccion). En cambio
; [0x601E8]=&imp_nig_smp_online, [0x601F8]=&imp_nig_smp_min_h,
; [0x60200]=&imp_nig_force_par, [0x60208]=&imp_nig_force_ser,
; y cada imp guarda la DIRECCION de la variable kernel
; (&smp_online_cpus etc., net_imp_table4 en net_stub): el valor
; exige TRIPLE indireccion. v7.0b desreferenciaba solo 2 veces
; y leia direcciones kernel como si fueran 4/umbral/flags.
; RDI=cpu_id, o -1 = rango entero (serie decidido en t2_forward
; con el mismo criterio que smp_dispatch; si un AP muere y el
; dispatch relanza serie con online=1, el rango sale entero).

; RAX=filas RDI=cpu/-1 -> RCX=start RDX=end. Preserva rbx,r12-r14.
t2_range:
    push r8
    push r9
    mov r8, rax
    cmp rdi, -1
    je .full
    mov rax, [0x601E8]
    mov rax, [rax]              ; &smp_online_cpus
    mov r9, [rax]               ; online_cpus
    cmp r9, 1
    jbe .full
    mov rax, rdi
    mul r8
    div r9
    mov rcx, rax
    lea rax, [rdi + 1]
    mul r8
    div r9
    mov rdx, rax
    jmp .out
.full:
    xor ecx, ecx
    mov rdx, r8
.out:
    pop r9
    pop r8
    ret

; Slice L1 INT8: H[j] para j en rango de RDI. Dot inline.
t2_l1_slice:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r10
    push r12
    push r13
    push r14
    push rbp
    call t2_base
    mov r14, rax
    mov r13, [r15 + 0x20]       ; H
    mov rax, r13
    call t2_range               ; rdi=cpu/-1 -> rcx=start rdx=end
    mov r12, rcx
    mov rbp, rdx
.l1:
    cmp r12, rbp
    jae .done
    xor r10d, r10d              ; dot total fila
    xor ebx, ebx                ; bloque 0..2
.l1_blk:
    cmp rbx, 3
    jae .l1_done
    lea rcx, [r12 + r12 * 2]
    lea rcx, [r14 + rcx + T2_W1S_OFF]
    movzx r8d, byte [rcx + rbx] ; shift | bit7 todo-cero
    cmp byte [r14 + 0x800 + 256], 1 ; skip_zero Tier3?
    jne .l1_dense
    test r8d, 0x80
    jnz .l1_skip                ; dot exacto 0, sin cargar
.l1_dense:
    imul rsi, r12, 96
    lea rsi, [r14 + rsi + T2_W1Q_OFF]
    mov rax, rbx
    shl rax, 5
    add rsi, rax                ; W1q bloque
    lea rdi, [r15 + 0x0080]
    mov rax, rbx
    shl rax, 6
    add rdi, rax                ; X bloque
    ; dot inline firmado (ver t2_dot_wq_x, sin call/vzeroupper)
    vpmovsxbw ymm0, oword [rsi]
    vpmovsxbw ymm1, oword [rsi + 16]
    vmovdqu xmm2, [rdi]
    vinserti128 ymm2, ymm2, oword [rdi + 32], 1
    vmovdqu xmm3, [rdi + 16]
    vinserti128 ymm3, ymm3, oword [rdi + 48], 1
    vpmaddwd ymm0, ymm0, ymm2
    vpmaddwd ymm1, ymm1, ymm3
    vpaddd ymm0, ymm0, ymm1
    vextracti128 xmm2, ymm0, 1
    vpaddd xmm0, xmm0, xmm2
    vpshufd xmm2, xmm0, 0x4E
    vpaddd xmm0, xmm0, xmm2
    vpshufd xmm2, xmm0, 0xB1
    vpaddd xmm0, xmm0, xmm2
    vmovd eax, xmm0
    mov ecx, r8d
    and ecx, 1                  ; bit7 no es shift
    shl eax, cl
    add r10d, eax
.l1_skip:
    inc rbx
    jmp .l1_blk
.l1_done:
    mov eax, r10d
    sar eax, 4
    mov rdx, [r15 + 0x48]       ; B1
    add eax, [rdx + r12 * 4]
    test eax, eax
    jns .l1_hi
    xor eax, eax
.l1_hi:
    cmp eax, 64
    jle .l1_st
    mov eax, 64
.l1_st:
    mov rdx, [r15 + 0x60]       ; ptr_H
    mov [rdx + r12 * 2], ax
    inc r12
    jmp .l1
.done:
    vzeroupper                  ; uno por slice, no por bloque
    pop rbp
    pop r14
    pop r13
    pop r12
    pop r10
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Slice L2 INT8: Y[k] para k en rango de RDI. Dot inline.
t2_l2_slice:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r10
    push r12
    push r13
    push r14
    push rbp
    call t2_base
    mov r14, rax
    mov r13, [r15 + 0x20]       ; H
    mov rax, 64
    call t2_range
    mov r12, rcx
    mov rbp, rdx
.l2:
    cmp r12, rbp
    jae .done
    xor r10d, r10d
    xor ebx, ebx                ; bloque
.l2_blk:
    mov rax, r13
    shr rax, 5
    cmp rbx, rax
    jae .l2_done
    mov rcx, r13
    shr rcx, 5
    imul rcx, r12
    lea rcx, [r14 + rcx + T2_W2S_OFF]
    movzx r8d, byte [rcx + rbx]
    cmp byte [r14 + 0x800 + 256], 1
    jne .l2_dense
    test r8d, 0x80
    jnz .l2_skip
.l2_dense:
    mov rsi, r12
    imul rsi, r13
    lea rsi, [r14 + rsi + T2_W2Q_OFF]
    mov rax, rbx
    shl rax, 5
    add rsi, rax                ; W2q bloque
    mov rdi, [r15 + 0x60]       ; ptr_H
    mov rax, rbx
    shl rax, 6
    add rdi, rax                ; H bloque
    ; dot inline H u8 x W2q i8 (ver t2_dot_h_w2, sin call)
    vmovdqu ymm0, [rdi]
    vmovdqu ymm1, [rdi + 32]
    vpackuswb ymm0, ymm0, ymm1
    vmovdqu ymm2, [rsi]
    vpmaddubsw ymm3, ymm0, ymm2
    vpcmpeqw ymm4, ymm4, ymm4
    vpsrlw ymm4, ymm4, 15
    vpmaddwd ymm3, ymm3, ymm4
    vextracti128 xmm2, ymm3, 1
    vpaddd xmm3, xmm3, xmm2
    vpshufd xmm2, xmm3, 0x4E
    vpaddd xmm3, xmm3, xmm2
    vpshufd xmm2, xmm3, 0xB1
    vpaddd xmm3, xmm3, xmm2
    vmovd eax, xmm3
    mov ecx, r8d
    and ecx, 1
    shl eax, cl
    add r10d, eax
.l2_skip:
    inc rbx
    jmp .l2_blk
.l2_done:
    mov eax, r10d
    sar eax, 4
    add eax, [r15 + 0x07C0 + r12 * 4]
    mov [r15 + 0x02C0 + r12 * 4], eax
    inc r12
    jmp .l2
.done:
    vzeroupper
    pop rbp
    pop r14
    pop r13
    pop r12
    pop r10
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; RAX=job (6/7): despacha SMP si toca paralelo (mismo criterio
; que smp_dispatch), si no slice entero en este nucleo.
t2_dispatch:
    push rbx
    push rcx
    push rdi
    mov rbx, rax
    mov rax, [0x60208]
    mov rax, [rax]              ; &smp_force_ser
    cmp byte [rax], 1           ; force_ser
    je .serial
    mov rax, [0x601E8]
    mov rax, [rax]              ; &smp_online_cpus
    cmp qword [rax], 1          ; online_cpus
    jbe .serial
    mov rax, [0x60200]
    mov rax, [rax]              ; &smp_force_par
    cmp byte [rax], 1           ; force_par
    je .parallel
    mov rax, [0x601F8]
    mov rax, [rax]              ; &smp_min_h
    mov rax, [rax]              ; smp_min_h
    cmp [r15 + 0x20], rax       ; H >= umbral?
    jb .serial
.parallel:
    mov rax, [0x601D8]
    mov rax, [rax]              ; smp_dispatch
    push rax
    mov rax, rbx
    pop rcx
    call rcx
    jmp .out
.serial:
    mov rdi, -1
    cmp rbx, 6
    je .s_l1
    call t2_l2_slice
    jmp .out
.s_l1:
    call t2_l1_slice
.out:
    pop rdi
    pop rcx
    pop rbx
    ret

; Forward INT8 completo: X->H->Y SMP, -> RAX argmax.
; Solo si AB3=1 y sombra cuantizada para el H vivo.
t2_forward:
    push rbx
    push rcx
    push rdx                    ; dl = cap_next del llamante
    mov rax, 6
    call t2_dispatch            ; L1 INT8 (SMP o serie)
    mov rax, 7
    call t2_dispatch            ; L2 INT8
    mov eax, [r15 + 0x02C0]
    xor ebx, ebx
    mov rcx, 1
.arg:
    mov edx, [r15 + 0x02C0 + rcx * 4]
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

; Autotest sin Arena: SimHash (stopwords + typo cercano), trim
; corto y largo (>255) y dot INT8 firmado contra valores a mano
; (X=106: el caso que saturaba vpmaddubsw en v7.0). -> AL=1 ok.
; Sin AVX2 el dot no se ejecuta (devuelve solo SimHash+trim).
t2_selftest:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    lea rsi, [rel t2_st_a]
    call t2_simhash
    mov rbx, rax
    lea rsi, [rel t2_st_b]
    call t2_simhash
    cmp rax, rbx
    jne .fail                   ; "que es la inferencia" == "inferencia"
    lea rsi, [rel t2_st_c]
    call t2_simhash
    xor rax, rbx
    popcnt rax, rax
    cmp rax, 16
    ja .fail                    ; typo "inferensia" cerca
    lea rsi, [rel t2_st_d]
    call t2_simhash
    xor rax, rbx
    popcnt rax, rax
    cmp rax, 16
    jbe .fail                   ; "planeta" lejos
    ; trim
    sub rsp, 128
    lea rsi, [rel t2_st_trim]
    mov rdi, rsp
    xor ecx, ecx
.cp:
    mov al, [rsi + rcx]
    mov [rdi + rcx], al
    test al, al
    jz .cp_done
    inc rcx
    jmp .cp
.cp_done:
    mov rdi, rsp
    call t2_trim
    cmp rax, 52
    jne .fail_sp
    add rsp, 128
    ; trim largo: cierre en el byte 280, cola sin cierre -> 281
    ; (con el tope 255 de v7.0 devolvia 255 sin cortar)
    sub rsp, 640
    lea rsi, [rel t2_st_trim2]
    mov rdi, rsp
    xor ecx, ecx
.cp2:
    mov al, [rsi + rcx]
    mov [rdi + rcx], al
    test al, al
    jz .cp2_done
    inc rcx
    jmp .cp2
.cp2_done:
    mov rdi, rsp
    call t2_trim
    cmp rax, 281
    jne .fail_sp2
    add rsp, 640
    ; dot INT8 solo si AVX2 usable (CPUID + XCR0 ymm)
    mov eax, 1
    cpuid
    test ecx, 1 << 26           ; OSXSAVE
    jz .ok
    test ecx, 1 << 28           ; AVX
    jz .ok
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 1 << 5            ; AVX2
    jz .ok
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6
    jne .ok
    sub rsp, 128                ; W rsp+0 (32) X rsp+32 (64)
    xor ecx, ecx
.dot_fill1:                     ; W=127 X=106: 32*127*106=430784
    mov byte [rsp + rcx], 127
    mov word [rsp + 32 + rcx*2], 106
    inc ecx
    cmp ecx, 32
    jb .dot_fill1
    mov rsi, rsp
    lea rdi, [rsp + 32]
    call t2_dot_wq_x
    cmp eax, 430784
    jne .fail_sp3
    xor ecx, ecx
.dot_fill2:                     ; W almacen[j]=j-16, X[i]=i+1 -> 1952
    mov eax, ecx                ; (caza permutacion y signo)
    sub eax, 16
    mov [rsp + rcx], al
    lea eax, [rcx + 1]
    mov [rsp + 32 + rcx*2], ax
    inc ecx
    cmp ecx, 32
    jb .dot_fill2
    mov rsi, rsp
    lea rdi, [rsp + 32]
    call t2_dot_wq_x
    cmp eax, 1952
    jne .fail_sp3
    add rsp, 128
.ok:
    mov al, 1
    jmp .out
.fail_sp3:
    add rsp, 128
    jmp .fail
.fail_sp2:
    add rsp, 640
    jmp .fail
.fail_sp:
    add rsp, 128
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; --- Stage 1C: contexto multiturno (v8.0-rc1f) ---
; Anillo de 4 prompts ancla en cabecera Tier2 (+0x200).
; Seguimiento corto (<=24 B, <=3 palabras) que falla solo
; se reintenta compuesto con el ancla t-1 y luego t-2;
; consulta larga independiente no se mezcla (ctx_skips)
; y pasa a ser ancla nueva. Sin doble conteo de miss.
t2_ctx_clear:
    push rax
    push rcx
    push rdi
    call t2_ensure
    test rax, rax
    jz .out
    mov qword [rax + 184], 0
    mov qword [rax + 192], 0
    mov qword [rax + 200], 0
    mov qword [rax + 208], 0
    mov qword [rax + 216], 0    ; rc2 Stage 2: contadores comp
    mov qword [rax + 224], 0
    mov qword [rax + 232], 0
    mov qword [rax + 240], 0
    mov qword [rax + 256], 0    ; rc3 comp_cyc_last
    lea rdi, [rax + T2_CTX_OFF]
    xor eax, eax
    mov rcx, (T2_CTX_CAP * T2_CTX_SZ) / 8
    cld
    rep stosq
.out:
    pop rdi
    pop rcx
    pop rax
    ret

; RSI = prompt (NUL). Base en r9 preservado: no depender
; de que t2_copy_field conserve rax (ajuste confirmado).
t2_ctx_push:
    push rax
    push rcx
    push rdi
    push r8
    push r9
    cmp byte [rsi], 0
    je .out
    call t2_ensure
    test rax, rax
    jz .out
    mov r9, rax
    mov rcx, [r9 + 192]
    and ecx, T2_CTX_CAP - 1
    shl rcx, 8
    lea rdi, [r9 + rcx + T2_CTX_OFF]
    mov rcx, 255
    mov r8, 256
    call t2_copy_field
    mov rcx, [r9 + 192]
    inc rcx
    and ecx, T2_CTX_CAP - 1
    mov [r9 + 192], rcx
    cmp qword [r9 + 184], T2_CTX_CAP
    jae .out
    inc qword [r9 + 184]
.out:
    pop r9
    pop r8
    pop rdi
    pop rcx
    pop rax
    ret

; RSI = prompt -> AL=1 si seguimiento corto (len<=24 y <=3 palabras)
t2_ctx_is_short:
    push rcx
    push rdx
    push r8
    xor ecx, ecx
    xor edx, edx
    xor r8d, r8d
.loop:
    movzx eax, byte [rsi + rcx]
    test al, al
    jz .done
    inc rcx
    cmp rcx, 24
    ja .no
    cmp al, ' '
    je .sp
    cmp al, 9
    je .sp
    test r8d, r8d
    jnz .loop
    mov r8d, 1
    inc edx
    cmp edx, 3
    ja .no
    jmp .loop
.sp:
    xor r8d, r8d
    jmp .loop
.done:
    test edx, edx
    jz .no
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r8
    pop rdx
    pop rcx
    ret

; RSI = prev, RDX = cur, RDI = out (256 B)
t2_ctx_compose:
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    xor ecx, ecx
.cp1:
    cmp rcx, 254
    jae .done
    mov al, [rsi]
    test al, al
    jz .sep
    mov [rdi + rcx], al
    inc rsi
    inc rcx
    jmp .cp1
.sep:
    test rcx, rcx
    jz .cp2
    cmp rcx, 254
    jae .done
    mov byte [rdi + rcx], ' '
    inc rcx
.cp2:
    cmp rcx, 255
    jae .done
    mov al, [rdx]
    test al, al
    jz .done
    mov [rdi + rcx], al
    inc rdx
    inc rcx
    jmp .cp2
.done:
    mov byte [rdi + rcx], 0
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; --- Stage 2: composicion multi-episodio (v8.0-rc2) ---
; Greedy set cover k=2..3 sobre los 512 episodios mas
; nuevos: cada elegido aporta >=1 palabra de contenido
; nueva y puerta dura de cobertura (2 conceptos: 2/2;
; 3+: >=2/3). Mascara en dos niveles (ajuste C): la
; cobertura sale de prompt|respuesta. Elegibilidad
; (regla de Quique): pmask != 0 o >=2 conceptos en la
; respuesta; una mencion suelta de pasada queda fuera.
; Score = 2*new_p + new_r_only (prompt pesa doble).
; Palabras pegamento/relacionales solo para composicion
; (NO se toca t2_stopwords: SimHash64 en USB intacto).
t2_comp_stop:
    db "entre",0,"sobre",0,"relacion",0,"diferencia",0
    db "compara",0,"comparar",0,"versus",0,"vs",0
    db "hay",0,"tiene",0,"tienen",0,"son",0,"era",0,"fue",0
    db "esta",0,"estan",0,"este",0,"esto",0,"eso",0,"esa",0
    db "pero",0,"tambien",0,"mas",0,"menos",0,"muy",0
    db "algo",0,"todo",0,"todos",0,"otro",0,"otra",0
    db "otros",0,"otras",0,"sus",0,"su",0,"mis",0,"mi",0
    db "tu",0,"tus",0,"me",0,"te",0,"se",0,"le",0,"lo",0
    db "no",0,"si",0,"sin",0,"tras",0,"hacia",0,"hasta",0
    db "desde",0,"asi",0,"ya",0,"ahora",0,"dime",0,"dame",0
    db "explica",0,"cuentame",0,"habla",0,"sabes",0,"uno",0,0

; RSI = palabra plegada (NUL), RDI = tabla NUL,NUL -> AL=1 si esta
t2_in_wordlist:
    push rcx
    push rdi
.loop:
    cmp byte [rdi], 0
    je .no
    xor ecx, ecx
.cmp:
    mov al, [rdi + rcx]
    cmp al, [rsi + rcx]
    jne .next
    test al, al
    jz .yes
    inc rcx
    jmp .cmp
.next:
    cmp byte [rdi], 0
    je .adv
    inc rdi
    jmp .next
.adv:
    inc rdi
    jmp .loop
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rcx
    ret

; RSI=a, RDI=b -> AL=1 iguales exactos
t2_comp_streq:
    push rcx
    xor ecx, ecx
.l:
    mov al, [rsi + rcx]
    cmp al, [rdi + rcx]
    jne .no
    test al, al
    jz .yes
    inc rcx
    jmp .l
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rcx
    ret

; RSI=palabra plegada -> RAX=FNV-1a 64
t2_comp_hash:
    push rcx
    push rdx
    push r8
    mov rax, 14695981039346656037
    mov r8, 1099511628211
    xor ecx, ecx
.l:
    movzx edx, byte [rsi + rcx]
    test dl, dl
    jz .d
    xor rax, rdx
    imul rax, r8
    inc rcx
    jmp .l
.d:
    pop r8
    pop rdx
    pop rcx
    ret

; RSI=texto, RDI=out u64[32] -> RAX=n palabras contenido unicas
; (ajuste B: r10 libre guarda el cursor, sin truco push/+8)
t2_comp_words:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    sub rsp, 64
    mov r8, rdi                 ; out
    xor r9d, r9d                ; n
.ws:
    movzx eax, byte [rsi]
    test al, al
    jz .done
    call t2_fold
    test al, al
    jnz .wg
    inc rsi
    jmp .ws
.wg:
    xor ebx, ebx
.wl:
    movzx eax, byte [rsi]
    test al, al
    jz .wd
    call t2_fold
    test al, al
    jz .wd
    cmp rbx, 47
    jae .wsk
    mov [rsp + rbx], al
    inc rbx
.wsk:
    inc rsi
    jmp .wl
.wd:
    cmp rbx, 2
    jb .ws
    mov byte [rsp + rbx], 0
    mov r10, rsi                ; cursor a salvo en r10
    mov rsi, rsp                ; palabra plegada en [rsp]
    lea rdi, [rel t2_stopwords]
    call t2_in_wordlist
    test al, al
    jnz .skip_w
    lea rdi, [rel t2_comp_stop]
    call t2_in_wordlist
    test al, al
    jnz .skip_w
    call t2_comp_hash
    mov rsi, r10
    xor ecx, ecx
.dup:
    cmp ecx, r9d
    jae .add
    cmp [r8 + rcx*8], rax
    je .ws
    inc ecx
    jmp .dup
.add:
    cmp r9d, T2_COMP_MAXW
    jae .done
    mov [r8 + r9*8], rax
    inc r9d
    jmp .ws
.skip_w:
    mov rsi, r10
    jmp .ws
.done:
    mov rax, r9
    add rsp, 64
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; RSI=texto_ep, RDI=q_words, RCX=n_q -> EAX=mask, EDX=palabras
; Frame limpio con rbp: palabra en [rbp-64], cursor [rbp-72].
t2_comp_mask:
    push rbx
    push rcx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    push rbp
    mov rbp, rsp
    sub rsp, 80
    mov r8, rdi
    mov r9, rcx
    xor r10d, r10d
    xor r11d, r11d
.ws:
    movzx eax, byte [rsi]
    test al, al
    jz .done
    call t2_fold
    test al, al
    jnz .wg
    inc rsi
    jmp .ws
.wg:
    xor ebx, ebx
.wl:
    movzx eax, byte [rsi]
    test al, al
    jz .wd
    call t2_fold
    test al, al
    jz .wd
    cmp rbx, 47
    jae .wsk
    mov [rbp - 64 + rbx], al
    inc rbx
.wsk:
    inc rsi
    jmp .wl
.wd:
    cmp rbx, 2
    jb .ws
    mov byte [rbp - 64 + rbx], 0
    mov [rbp - 72], rsi
    lea rsi, [rbp - 64]
    lea rdi, [rel t2_stopwords]
    call t2_in_wordlist
    test al, al
    jnz .skip_w
    lea rdi, [rel t2_comp_stop]
    call t2_in_wordlist
    test al, al
    jnz .skip_w
    inc r11d
    call t2_comp_hash
    mov rsi, [rbp - 72]
    xor ecx, ecx
.chk:
    cmp rcx, r9
    jae .ws
    cmp [r8 + rcx*8], rax
    jne .chk_n
    bts r10d, ecx
    jmp .ws
.chk_n:
    inc rcx
    jmp .chk
.skip_w:
    mov rsi, [rbp - 72]
    jmp .ws
.done:
    mov eax, r10d
    mov edx, r11d
    leave
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; Elegibilidad: EAX=pmask ECX=rmask -> AL=1 entra / 0 fuera.
; Entra con >=1 concepto en prompt o >=2 en respuesta;
; mencion suelta de pasada (1 hit en respuesta) fuera.
t2_comp_elig:
    test eax, eax
    jnz .ok
    popcnt eax, ecx
    cmp eax, 2
    jb .no
.ok:
    mov al, 1
    ret
.no:
    xor eax, eax
    ret

t2_comp_gate:
    cmp eax, 2
    jb .no
    cmp ecx, 2
    jb .no
    jne .ge3
    cmp edx, 2
    jne .no
    mov al, 1
    ret
.ge3:
    imul edx, edx, 3
    lea ecx, [ecx + ecx]
    cmp edx, ecx
    jb .no
    mov al, 1
    ret
.no:
    xor eax, eax
    ret

; RSI=src RDI=dst RCX=max_len -> RAX=bytes escritos (corte limpio)
t2_comp_copy_seg:
    push rbx
    push rcx
    push rdx
    xor edx, edx
.cp:
    cmp rdx, rcx
    jae .trunc
    mov al, [rsi + rdx]
    test al, al
    jz .trim
    mov [rdi + rdx], al
    inc rdx
    jmp .cp
.trunc:
    cmp byte [rsi + rdx], 0
    je .trim
    mov rbx, rdx
.back_p:
    cmp rbx, 24
    jbe .back_sp
    dec rbx
    mov al, [rdi + rbx]
    cmp al, '.'
    je .is_p
    cmp al, '!'
    je .is_p
    cmp al, '?'
    jne .back_p
.is_p:
    cmp byte [rdi + rbx + 1], ' '
    jne .back_p
    lea rdx, [rbx + 1]
    jmp .trim
.back_sp:
    mov rbx, rdx
.bsl:
    cmp rbx, 24
    jbe .trim
    dec rbx
    cmp byte [rdi + rbx], ' '
    jne .bsl
    mov rdx, rbx
.trim:
    test rdx, rdx
    jz .term
    cmp byte [rdi + rdx - 1], ' '
    jne .term
    dec rdx
    jmp .trim
.term:
    mov byte [rdi + rdx], 0
    mov rax, rdx
    pop rdx
    pop rcx
    pop rbx
    ret

; RSI=prompt RDI=buf_reply512 -> AL=1 compuesto / 0 miss
; Preserva r8/r9/r15 (contrato de t2_chat_hook).
t2_comp_recall:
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
    push r14
    push rbp
    mov rbp, rsp
    sub rsp, 432                ; colchon + slot best_new_cov
    ; -256 q_words[32], -264 out, -272 base, -280 n_q,
    ; -288 scan_lim, -296 cursor, -304 covered_mask, -312 k,
    ; -320/-328/-336 sel_ep[0..2], -344/-352/-360 sel_idx[0..2],
    ; -368 best_ep, -376 best_score, -384 best_prec,
    ; -392 best_mask, -400 best_idx, -408 best_new_cov,
    ; -416 comp_t0, -424 retorno guardado (rc3 comp_cyc)
    mov [rbp - 264], rdi
    mov qword [rbp - 272], 0
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov [rbp - 416], rdx
    call t2_ensure
    test rax, rax
    jz .no
    mov [rbp - 272], rax
    mov rcx, [rax + 8]
    cmp rcx, 2
    jb .no
    cmp rcx, T2_COMP_SCAN
    jbe .lim_ok
    mov ecx, T2_COMP_SCAN
.lim_ok:
    mov [rbp - 288], rcx
    mov rcx, [rax + 16]
    mov [rbp - 296], rcx
    lea rdi, [rbp - 256]
    call t2_comp_words
    cmp rax, 2
    jb .no
    mov [rbp - 280], rax
    mov qword [rbp - 304], 0
    mov qword [rbp - 312], 0
.round:
    mov rax, [rbp - 312]
    cmp rax, 3
    jae .eval_gate
    mov rax, [rbp - 304]
    popcnt rax, rax
    cmp rax, [rbp - 280]
    jae .eval_gate
    mov qword [rbp - 368], 0    ; best_ep
    mov qword [rbp - 376], 0    ; best_new
    mov qword [rbp - 384], 0    ; best_prec
    mov qword [rbp - 392], 0    ; best_mask
    mov qword [rbp - 400], -1   ; best_idx
    mov qword [rbp - 408], 0    ; best_new_cov
    xor r12d, r12d              ; age 0..scan_lim-1
.scan:
    cmp r12, [rbp - 288]
    jae .round_done
    mov rcx, [rbp - 296]
    dec rcx
    sub rcx, r12
    and ecx, T2_EPI_CAP - 1     ; idx
    mov r13, rcx
    imul rax, rcx, T2_EPI_SZ
    mov rdx, [rbp - 272]
    lea r14, [rdx + rax + T2_EPI_OFF] ; ep_ptr
    cmp byte [r14 + 264], 0     ; respuesta minima >= 8 B
    je .scan_next
    xor ecx, ecx
.rlen:
    cmp byte [r14 + 264 + rcx], 0
    je .rlen_chk
    inc rcx
    cmp rcx, 8
    jb .rlen
.rlen_chk:
    cmp rcx, 8
    jb .scan_next
    xor ebx, ebx                ; antiduplicado vs elegidos
.dup_chk:
    cmp rbx, [rbp - 312]
    jae .dup_ok
    mov rax, rbx
    shl rax, 3
    neg rax
    mov r8, [rbp - 320 + rax]   ; prev_ep
    cmp r14, r8
    je .scan_next
    mov rcx, [r14]
    cmp rcx, [r8]               ; mismo simhash
    je .scan_next
    lea rsi, [r14 + 264]
    lea rdi, [r8 + 264]
    call t2_comp_streq
    test al, al
    jnz .scan_next
    inc rbx
    jmp .dup_chk
.dup_ok:
    lea rsi, [r14 + 8]          ; mascara del prompt
    lea rdi, [rbp - 256]
    mov rcx, [rbp - 280]
    call t2_comp_mask
    mov r8d, eax                ; pmask
    mov r10d, edx               ; palabras prompt
    lea rsi, [r14 + 264]        ; mascara de la respuesta
    lea rdi, [rbp - 256]
    mov rcx, [rbp - 280]
    call t2_comp_mask
    mov r9d, eax                ; rmask
    mov r11d, edx               ; palabras respuesta
    mov eax, r8d
    mov ecx, r9d
    call t2_comp_elig           ; pmask!=0 o popcnt(rmask)>=2
    test al, al
    jz .scan_next
    add r11d, r10d              ; palabras prompt+respuesta
    mov r10, [rbp - 304]
    not r10                     ; ~covered
    mov eax, r8d
    and eax, r10d
    popcnt rax, rax             ; new_p
    mov ecx, r8d
    not ecx
    and ecx, r9d
    and ecx, r10d
    popcnt rcx, rcx             ; new_r_only
    lea r10, [rax + rcx]        ; new_cov (bits reales)
    test r10, r10
    jz .scan_next
    lea rsi, [rax*2 + rcx]      ; score = 2*new_p + new_r_only
    or r8d, r9d                 ; mask_total
    popcnt rax, r8
    imul rax, rax, 1000
    test r11d, r11d
    jnz .div_ok
    mov r11d, 1
.div_ok:
    xor edx, edx
    div r11                     ; precision sobre palabras p+r
    cmp rsi, [rbp - 376]        ; best_score
    ja .take
    jb .scan_next
    cmp rax, [rbp - 384]
    jbe .scan_next
.take:
    mov [rbp - 368], r14
    mov [rbp - 376], rsi
    mov [rbp - 384], rax
    mov [rbp - 392], r8
    mov [rbp - 400], r13
    mov [rbp - 408], r10        ; best_new_cov
.scan_next:
    inc r12
    jmp .scan
.round_done:
    cmp qword [rbp - 368], 0
    je .eval_gate
    cmp qword [rbp - 312], 0   ; 1 episodio cubre todo: no compo
    jne .commit_pick
    mov rax, [rbp - 408]        ; bits reales, no score
    cmp rax, [rbp - 280]
    jae .no
.commit_pick:
    mov rbx, [rbp - 312]
    mov rax, rbx
    shl rax, 3
    neg rax
    mov rcx, [rbp - 368]
    mov [rbp - 320 + rax], rcx
    mov rcx, [rbp - 400]
    mov [rbp - 344 + rax], rcx
    mov rcx, [rbp - 392]
    or [rbp - 304], rcx
    inc qword [rbp - 312]
    jmp .round
.eval_gate:
    mov eax, [rbp - 312]        ; k
    mov ecx, [rbp - 280]        ; n_q
    mov rdx, [rbp - 304]
    popcnt rdx, rdx             ; covered
    push rdx
    call t2_comp_gate
    pop rdx
    test al, al
    jz .no
    mov rdi, [rbp - 264]        ; sintesis con " | "
    mov r8, 248                 ; tope segmento k=2
    cmp qword [rbp - 312], 3
    jb .seg_ok
    mov r8, 162                 ; k=3: 3*162+6=492 <= 511
.seg_ok:
    xor ebx, ebx
.merge:
    cmp rbx, [rbp - 312]
    jae .merge_done
    test rbx, rbx
    jz .no_sep
    mov byte [rdi], ' '
    mov byte [rdi + 1], '|'
    mov byte [rdi + 2], ' '
    add rdi, 3
.no_sep:
    mov rax, rbx
    shl rax, 3
    neg rax
    mov rsi, [rbp - 320 + rax]
    add rsi, 264
    mov rcx, r8
    call t2_comp_copy_seg
    add rdi, rax
    inc rbx
    jmp .merge
.merge_done:
    mov byte [rdi], 0
    mov rbx, [rbp - 272]        ; telemetria Stage 2
    inc qword [rbx + 216]       ; comp_hits
    mov rax, [rbp - 312]
    add [rbx + 224], rax        ; comp_parts
    mov rax, rdx                ; covered
    imul rax, rax, 100
    xor edx, edx
    div qword [rbp - 280]
    mov [rbx + 240], rax        ; comp_cov_last (%)
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    mov [rbp - 424], rax        ; AL retorno, rdtsc lo pisa
    cmp qword [rbp - 272], 0
    je .cyc_done
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, [rbp - 416]
    mov rcx, [rbp - 272]
    mov [rcx + 256], rdx        ; comp_cyc_last
.cyc_done:
    mov rax, [rbp - 424]
    leave
    pop r14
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

; Autotest puro Stage 2 (sin tocar Arena) -> AL=1 ok
t2_comp_selftest:
    push rcx
    push rdx
    push rsi
    push rdi
    sub rsp, 256
    mov eax, 2                  ; k=2 n_q=2 cov=2 -> 1
    mov ecx, 2
    mov edx, 2
    call t2_comp_gate
    cmp al, 1
    jne .fail
    mov eax, 2                  ; k=2 n_q=3 cov=2 -> 1 (66.7%)
    mov ecx, 3
    mov edx, 2
    call t2_comp_gate
    cmp al, 1
    jne .fail
    mov eax, 1                  ; k=1 -> 0 (no es composicion)
    mov ecx, 2
    mov edx, 2
    call t2_comp_gate
    test al, al
    jnz .fail
    mov eax, 2                  ; k=2 n_q=4 cov=1 -> 0 (25%)
    mov ecx, 4
    mov edx, 1
    call t2_comp_gate
    test al, al
    jnz .fail
    lea rsi, [rel t2_comp_st_q] ; filtro relacional: zorro+luna
    mov rdi, rsp
    call t2_comp_words
    cmp rax, 2
    jne .fail
    mov eax, 1                  ; elig: pmask!=0 entra
    xor ecx, ecx
    call t2_comp_elig
    cmp al, 1
    jne .fail
    xor eax, eax                ; elig: 1 hit respuesta fuera
    mov ecx, 1
    call t2_comp_elig
    test al, al
    jnz .fail
    xor eax, eax                ; elig: 2 hits respuesta entra
    mov ecx, 3
    call t2_comp_elig
    cmp al, 1
    jne .fail
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    add rsp, 256
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

t2_comp_st_q: db "que relacion hay entre el zorro y la luna", 0

; Stage 1A + 1C + 2: LSH directo -> rescate multiturno
; (t-1, t-2) -> composicion multi-episodio ->
; chat_reply + busca_hook.
; chat_reply intacta para tribunal/mutacion.
; RSI=prompt, RDI=buf_reply, R15=arena_base.
t2_chat_hook:
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push rsi
    push rdi
    push rbp
    mov rbp, rsp
    sub rsp, 296                ; -256 buf, -264 saved_miss,
                                ; -272 k, -280 prompt, -288 reply
    mov [rbp - 280], rsi
    mov [rbp - 288], rdi
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov r8, rdx                 ; t0
    call t2_recall              ; AL=1 hit directo / 0 miss
    test al, al
    jz .raw_miss
    mov rsi, [rbp - 280]
    call t2_ctx_push            ; ancla = turno acertado
    jmp .hit_finish
.raw_miss:
    call t2_ensure
    test rax, rax
    jz .miss_fallback
    mov r9, rax
    cmp qword [r9 + 184], 0     ; sin historial: primer turno
    jne .chk_short
    mov rsi, [rbp - 280]
    call t2_ctx_push
    jmp .miss_fallback
.chk_short:
    mov rsi, [rbp - 280]
    call t2_ctx_is_short
    test al, al
    jnz .try_ctx
    inc qword [r9 + 208]        ; larga independiente: no mezclar
    mov rax, [r9 + 32]          ; saved_miss (incluye +1)
    mov [rbp - 264], rax
    jmp .try_comp               ; rc2 Stage 2 sobre consulta nueva
.try_ctx:
    mov rax, [r9 + 32]          ; misses ya incluye +1 de este turno
    mov [rbp - 264], rax
    mov qword [rbp - 272], 1    ; prueba t-1, luego t-2
.ctx_loop:
    mov rax, [rbp - 272]
    cmp rax, 2
    ja .ctx_fail
    cmp rax, [r9 + 184]
    ja .ctx_fail
    mov rcx, [r9 + 192]
    sub rcx, rax
    and ecx, T2_CTX_CAP - 1
    shl rcx, 8
    lea rsi, [r9 + rcx + T2_CTX_OFF]
    mov rdx, [rbp - 280]
    lea rdi, [rbp - 256]
    call t2_ctx_compose
    lea rsi, [rbp - 256]
    mov rdi, [rbp - 288]
    call t2_recall
    test al, al
    jnz .ctx_hit
    mov rax, [rbp - 264]
    mov [r9 + 32], rax          ; sin doble/triple conteo miss
    inc qword [rbp - 272]
    jmp .ctx_loop
.ctx_hit:
    mov rax, [rbp - 264]
    test rax, rax
    jz .ctx_miss_ok
    dec rax
.ctx_miss_ok:
    mov [r9 + 32], rax          ; rescatado = hit, no miss
    inc qword [r9 + 200]        ; ctx_rescues
    jmp .hit_finish             ; no pisar ancla con el seguimiento
.ctx_fail:
    mov rax, [rbp - 264]
    mov [r9 + 32], rax
    jmp .try_comp_keep_anchor   ; rc2: no pisar ancla si falla comp
.try_comp:
    mov rsi, [rbp - 280]
    mov rdi, [rbp - 288]
    call t2_comp_recall
    test al, al
    jz .comp_miss_push
    mov rax, [rbp - 264]
    test rax, rax
    jz .comp_miss_ok
    dec rax
.comp_miss_ok:
    mov [r9 + 32], rax          ; compuesto = hit, no miss
    mov rsi, [rbp - 280]
    call t2_ctx_push            ; tema nuevo = nueva ancla
    jmp .hit_finish
.comp_miss_push:
    inc qword [r9 + 232]        ; comp_misses
    mov rsi, [rbp - 280]
    call t2_ctx_push
    jmp .miss_fallback
.try_comp_keep_anchor:
    mov rsi, [rbp - 280]
    mov rdi, [rbp - 288]
    call t2_comp_recall
    test al, al
    jz .comp_miss_keep
    mov rax, [rbp - 264]
    test rax, rax
    jz .comp_keep_ok
    dec rax
.comp_keep_ok:
    mov [r9 + 32], rax
    jmp .hit_finish
.comp_miss_keep:
    inc qword [r9 + 232]
    jmp .miss_fallback
.miss_fallback:
    leave
    pop rdi
    pop rsi
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    mov rax, [0x60148]          ; &imp_chat_reply
    call qword [rax]            ; chat_reply (red pura)
    jmp qword [0x60188]         ; busca_hook
.hit_finish:
    mov rdi, [rbp - 288]
    xor ecx, ecx
.hlen:
    cmp byte [rdi + rcx], 0
    je .hlen_ok
    inc rcx
    cmp rcx, 511
    jb .hlen
.hlen_ok:
    mov [r15 + 0x18], rcx       ; len
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, r8
    mov [r15 + 0x10], rdx       ; cyc
    leave
    pop rdi
    pop rsi
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret

; --- Stage 1B: persistencia episodica (v8.0-rc1e) ---
; RSI=buf RCX=len -> RAX=FNV-1a 64-bit
t2_fnv64:
    push rcx
    push rdx
    push rsi
    push r8
    mov rax, 0xCBF29CE484222325
    mov r8, 0x00000100000001B3
    test rcx, rcx
    jz .done
.lp:
    movzx edx, byte [rsi]
    xor rax, rdx
    imul rax, r8
    inc rsi
    dec rcx
    jnz .lp
.done:
    pop r8
    pop rsi
    pop rdx
    pop rcx
    ret

; RDI=hdr512 -> AL=1 ok / 0 sin T2; RCX=data_sec, RSI=T2_EPI_OFF
t2_epi_hdr_build:
    push rbx
    push rdx
    push rdi
    push r8
    push r12
    call t2_ensure
    test rax, rax
    jz .no_t2
    mov r12, rax
    mov rbx, rdi
    xor eax, eax
    mov rcx, 64
    cld
    rep stosq
    mov rcx, [r12 + 8]          ; cnt (<=cap: t2_ensure reinicia
                                ; si cnt>cap; recorte rc1e fuera)
    mov rdx, [r12 + 16]         ; cursor
    cmp rdx, T2_EPI_CAP
    jae .no_t2
    mov rax, rcx
    imul rax, T2_EPI_SZ         ; data_bytes
    lea rsi, [r12 + T2_EPI_OFF]
    push rax
    push rcx
    mov rcx, rax
    call t2_fnv64
    mov r8, rax
    pop rcx
    pop rdx                     ; data_bytes
    mov rax, T2_EPI_MAGIC
    mov [rbx], rax
    mov qword [rbx + 8], 1      ; version
    mov [rbx + 16], rcx         ; cnt
    mov rax, [r12 + 16]         ; cursor
    mov [rbx + 24], rax
    mov [rbx + 32], rdx         ; data_bytes
    mov [rbx + 40], r8          ; fnv64
    mov qword [rbx + 48], T2_EPI_SZ
    mov qword [rbx + 56], T2_EPI_CAP
    mov [r12 + 176], rcx
    lea rsi, [r12 + T2_EPI_OFF]
    mov rcx, rdx
    add rcx, 511
    shr rcx, 9
    mov al, 1
    jmp .out
.no_t2:
    xor eax, eax
    xor ecx, ecx
    xor esi, esi
.out:
    pop r12
    pop r8
    pop rdi
    pop rdx
    pop rbx
    ret

; RSI=hdr512 -> AL=1 valida (RDI=T2_EPI_OFF, RCX=data_sec) / 0 invalida
t2_epi_prep_load:
    push rbx
    push rdx
    push rsi
    mov rbx, rsi
    mov rax, T2_EPI_MAGIC
    cmp [rbx], rax
    jne .bad
    cmp qword [rbx + 8], 1
    jne .bad
    cmp qword [rbx + 48], T2_EPI_SZ
    jne .bad
    cmp qword [rbx + 56], T2_EPI_CAP
    jne .bad
    mov rcx, [rbx + 16]
    cmp rcx, T2_EPI_CAP
    ja .bad
    cmp qword [rbx + 24], T2_EPI_CAP
    jae .bad
    imul rcx, T2_EPI_SZ
    cmp [rbx + 32], rcx
    jne .bad
    call t2_ensure
    test rax, rax
    jz .bad
    lea rdi, [rax + T2_EPI_OFF]
    add rcx, 511
    shr rcx, 9
    mov al, 1
    jmp .out
.bad:
    xor eax, eax
    xor ecx, ecx
    xor edi, edi
.out:
    pop rsi
    pop rdx
    pop rbx
    ret

; RSI=hdr512 tras leer datos en T2_EPI_OFF -> AL=1 commit / 0 fallo FNV
t2_epi_commit_load:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov rbx, rsi
    call t2_ensure
    test rax, rax
    jz .bad
    mov r12, rax
    lea rsi, [r12 + T2_EPI_OFF]
    mov rcx, [rbx + 32]
    call t2_fnv64
    cmp rax, [rbx + 40]
    jne .bad
    mov rcx, [rbx + 16]
    mov [r12 + 8], rcx
    mov [r12 + 176], rcx
    mov rcx, [rbx + 24]
    mov [r12 + 16], rcx
    lea rdi, [r12 + T2_TAB_OFF]
    xor eax, eax
    mov rcx, (T2_TAB_N * 16) / 8
    cld
    rep stosq
    xor rbx, rbx
.epi:
    cmp rbx, [r12 + 8]
    jae .ok
    mov rax, rbx
    imul rax, T2_EPI_SZ
    lea rax, [r12 + rax + T2_EPI_OFF]
    mov rsi, [rax]
    mov rdi, rbx
    mov rax, r12
    call t2_tab_insert
    inc rbx
    jmp .epi
.ok:
    inc qword [r12 + 136]
    mov qword [r12 + 168], 1    ; consume el siguiente t2_rebuild
    mov al, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret


; CF=1 save/0 load; EBX=usb_rw10 ESI=usb_pick_chunk (overlay1,
; <0x70000) RDX=persist_lba RDI=usb_max_sec R12=xh_base.
; Logica usb_epi_save/load del solomillo, en overlay2 porque en
; overlay1 desbordaba 327 B. Op en stack: usb_bulk pisa rbx.
; Datos primero, cabecera al final; fallo -> sin commit y el
; t2_rebuild cae al replay. Preserva r12/r15; r13/r14 de trabajo
; (usb_persist_* ya los guarda). Bounce hdr en xh_mem+0xD200.
t2_epi_usb_sync:
    push rbp
    mov rbp, rsp
    mov al, 0x28
    jnc .op_ok
    mov al, 0x2A
.op_ok:
    sub rsp, 64
    mov [rbp - 40], al          ; op
    mov [rbp - 8], rbx          ; usb_rw10
    mov [rbp - 16], rsi         ; usb_pick_chunk
    mov [rbp - 24], rdx         ; persist_lba
    mov [rbp - 32], rdi         ; usb_max_sec
    cmp rdi, 12288              ; USB_EPI_DATA_OFF
    jbe .out
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0xD200]
    mov [rbp - 48], rax         ; bounce cabecera
    cmp byte [rbp - 40], 0x2A
    je .save
    mov al, 0x28                ; load: cabecera primero
    mov rsi, [rbp - 48]
    mov rdx, [rbp - 24]
    add rdx, 12287              ; USB_EPI_HDR_OFF
    mov ecx, 1
    call qword [rbp - 8]
    test al, al
    jz .out
    mov rsi, [rbp - 48]
    call t2_epi_prep_load
    test al, al
    jz .out
    mov [rbp - 56], rdi         ; buf datos
    mov [rbp - 64], rcx         ; sectores datos
    jmp .bounds
.save:
    mov rdi, [rbp - 48]
    call t2_epi_hdr_build
    test al, al
    jz .out
    mov [rbp - 56], rsi
    mov [rbp - 64], rcx
.bounds:
    mov rax, [rbp - 64]
    add rax, 12288
    cmp rax, [rbp - 32]
    ja .out
    cmp qword [rbp - 64], 0
    je .final
    mov r13, [rbp - 64]         ; total sectores
    xor r14, r14                ; hechos
    mov rsi, [rbp - 56]         ; buf (avanza por chunk)
.lp:
    cmp r14, r13
    jae .final
    mov rcx, r13
    sub rcx, r14
    call qword [rbp - 16]       ; usb_pick_chunk
    mov rdx, [rbp - 24]
    lea rdx, [rdx + r14 + 12288]
    push rcx
    mov al, [rbp - 40]
    call qword [rbp - 8]        ; usb_rw10
    pop rcx
    test al, al
    jz .out
    add r14, rcx
    shl rcx, 9
    add rsi, rcx
    jmp .lp
.final:
    cmp byte [rbp - 40], 0x2A
    jne .commit
    mov al, 0x2A                ; cabecera al final (commit)
    mov rsi, [rbp - 48]
    mov rdx, [rbp - 24]
    add rdx, 12287
    mov ecx, 1
    call qword [rbp - 8]
    jmp .out
.commit:
    mov rsi, [rbp - 48]
    call t2_epi_commit_load
.out:
    leave
    ret

t2_stopwords:
    db "que",0,"es",0,"un",0,"una",0,"unos",0,"unas",0
    db "el",0,"la",0,"los",0,"las",0,"de",0,"del",0,"en",0
    db "y",0,"o",0,"a",0,"con",0,"por",0,"para",0
    db "significa",0,"define",0,"definicion",0,"como",0
    db "cual",0,"cuales",0,"quien",0,"donde",0,"cuando",0
    db "cuanto",0,"cuanta",0,0
t2_st_a: db "inferencia", 0
t2_st_b: db "que es la inferencia", 0
t2_st_c: db "inferensia", 0
t2_st_d: db "planeta", 0
t2_st_trim:
    db "La inferencia deriva conclusiones de premisas dadas. "
    db "Cuando una conclusion se sigue de sus premisas por", 0
t2_st_trim2:
    times 280 db 'x'
    db ". cola sin cierre final", 0
