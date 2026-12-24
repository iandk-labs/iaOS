; drivers/tier3.asm - iaOS v8.0-rc1c Tier 3: sistema vivo
; (overlay2, sin estado propio: la piel sella overlay2, el
; estado vive en la cabecera de la reserva Tier2 +0x800).
;
; Sentidos (solo lectura, fail-safe): caches CPUID hoja 4,
; TSC invariante 80000007, y en GenuineIntel con hoja 6:
; temperatura DTS (MSR 19C/1A2) y APERF/MPERF (E7/E8).
; Sin sensor: temp/perf = -1 (na), nunca se inventa.
;
; Actuadores mutables, todos bajo tribunal con suelo duro
; (rc1c: no-regresion exactos >= base y fit no peor, sin
; exigir replay entero; via C
; >3,1% mas rapido, min de 2 muestras entrelazadas contra
; el ruido rdtsc; memoria negativa por contexto e histeresis
; anti-thrashing):
;  1. Umbral SMP smp_min_h: candidatos base, base/2, base*2
;     acotados [16,8192]. Adoptado se persiste en el bloque
;     Pareto arena+0x62C8+0x20, como smp_calibrate.
;  2. Cache: calentar W1/W2 con prefetcht0 antes del ciclo
;     de mutacion en idle (t3_maybe_warm desde mut_cycle).
;     El tribunal mide calentar+eval contra eval, coste
;     incluido; si deja de ganar, se revoca.
;  3. Energia/termica: la puerta idle (t3_idle_gate sustituye
;     la llamada a mut_cycle en mut_idle_tick, mismo tamano)
;     salta ciclos de mutacion en idle si la CPU va caliente
;     (>=80C: 3 de 4; >=90C: 7 de 8). Nunca bloquea trabajo
;     del usuario ni /mut forzado. Sin IRQ de timer no hay
;     hlt seguro: pause + cooldown es el actuador honesto.
; Autonomo: cada 256 ciclos idle permitidos (1024 tras una
; adopcion) re-juzga el umbral en silencio, salvo contexto
; ya desechado (memoria negativa) o CPU caliente.
; Nucleo constitucional intacto: boot/IDT/E820-DMA/snapshot/
; watchdog/tribunal/piel no se tocan. Sin RAPL (MSR
; 606/611): idt.asm hace hlt en #GP y el modelo manda.
; rc1b (auditoria Quique): APERF 0xE8/MPERF 0xE7 sin
; invertir, tribunal autonomo sin deadlock de memoria
; negativa, sparsity exacta de bloques INT8 todo-cero y
; actuador skip-zero bajo el mismo tribunal.
; v8.0 stable (auditoria Quique sobre RC1b en carne):
; /tier3 en 5 lineas <=79 cols con cifras reales del N95
; (H=8192, ciclos de 9 digitos, temp/perf de 3), y la
; puerta idle no repite t3_sense_temp tras t3_sense.
; rc1c (parches Quique sobre stable): juez no-regresion
; (en carne exact=10/12 bloqueaba todo tribunal), skip-zero
; juzgado contra orig_ab3 aunque INT8 denso cayera (con
; recuantizado previo: AB3=0 tambien es pesos movidos y la
; sombra vieja no se adopta), mf= crudo junto a f=.
[BITS 64]

T3_MAGIC    equ 0x4F41493352454954 ; "TIER3IAO" LE
T3_OFF      equ 0x800              ; en cabecera reserva Tier2
T3_IDLE_GAP equ 6000000000         ; rc1f ~2-3s TSC silencio teclado
T2_W1S_O    equ 0x1BD1000
T2_W2S_O    equ 0x1C58000
T3_MUT_OFF    equ 0x0980           ; rc3 Stage 3
T3_PARETO_OFF equ 0x62C8
T3_REPLAY_OFF equ 0x6800
S3_MAGIC      equ 0x4F41493352455453 ; "STER3IAO" LE
S3_SCAN_WIN   equ 4096
S3_PRUNE_K    equ 32
S3_NUDGE_K    equ 16
S3_MINE_SLICE equ 4
; Stage 3 en t3_state: +368 s3_magic +376 s3_rng
; +384 s3_cycles +392 s3_wins +400 s3_rejs +408 fast_rejs
; +416 s3_turn +424 prune_thr +432 last_tool +440 hard_cnt
; +448 mine_cur +456 hard_fixed +464 w1_cur +472 w2_cur
; +480 nnz_saved +488 anch_cnt +496 tries[11] +584 twins[11]
; +672 hard_slots[16]dw +704 anch_slots[4]dw +712 hard_round
; +720 last_k +728 selftest; +0x500..+0x6FF reply_buf 512 B
; estado: +8 tribunales +16 adop_smp +24 adop_cache
; +32 desechos +40 idle_vistos +48 idle_saltados_termica
; +56 cache_warm +64 min_h +72 base_cyc +80 cand_cyc
; +88 exact +96 fit +104 contexto_neg +112 ultimo_resultado
; +120 temp_c +128 perf_pct +136 l1d_kib +144 l2_kib
; +152 l3_kib +160 tsc_inv +168 warm_base +176 warm_cand
; +184 idle_desde_tribunal +192 divisor_termico +200 selftest
; +208 exact_tmp +216 fit_tmp +224 intel +232 dts +240 aperf
; +248 sensed +256 skip_zero (leido por tier2) +264 adop_skipz
; +272 skipz_base +280 skipz_cand +288 zblk1 +296 zblk2
; +304 tot_blk1 +312 tot_blk2 +320 auto_rejudges
; +328 ctx_warm_neg +336 ctx_skipz_neg +344 diag_mf
; +352 last_mut_tsc +360 idle_kbd_skips (rc1f, fin +368)

; Importes overlay1: OJO niveles (v7.0c). Cabecera 0x60028..
; 0x600C8: valores directos rellenados por net_stub (codigo o
; &variable). Cabecera 0x601D8..: apunta a imp_nig_*/imp_mut_*,
; cada imp guarda codigo (doble) o &variable kernel (triple).
%macro T3_VAR 1                     ; -> RAX valor de variable
    mov rax, [%1]
    mov rax, [rax]
    mov rax, [rax]
%endmacro
%macro T3_VARPTR 1                  ; -> RAX &variable
    mov rax, [%1]
    mov rax, [rax]
%endmacro
%macro T3_CALLIMP 1                 ; llama codigo via imp_*
    mov rax, [%1]
    call qword [rax]
%endmacro

; -> RAX estado Tier3 o 0 (sin reserva). Inicializa si magic
; no casa (la cabecera Tier2 ya la cero t2_ensure si tocaba).
t3_state:
    push rcx
    push rdi
    call t2_ensure
    test rax, rax
    jz .out
    add rax, T3_OFF
    mov rcx, T3_MAGIC
    cmp [rax], rcx
    je .chk_s3
    push rax
    mov rdi, rax
    xor eax, eax
    mov rcx, 0x800 / 8
    cld
    rep stosq
    pop rax
    mov rcx, T3_MAGIC
    mov [rax], rcx
    mov qword [rax + 120], -1
    mov qword [rax + 128], -1
    mov qword [rax + 192], 1
.chk_s3:
    call t3_s3_ensure           ; rc3 upgrade desde rc2
.out:
    pop rdi
    pop rcx
    ret

t3_print:                           ; RSI str (preserva r12-r15)
    jmp qword [0x60050]             ; vga_print directo
t3_dec:                             ; RAX
    jmp qword [0x60060]             ; vga_print_dec directo
t3_i64:                             ; RAX con signo, via imp
    ; OJO: T3_CALLIMP pisa RAX (el argumento): f= imprimia
    ; la direccion del import (454803) desde RC1, no el fit.
    ; mf= de rc1c lo destapo. Scratch en RCX preservado.
    push rcx
    mov rcx, [0x60278]              ; &imp_nig_vga_i64
    call qword [rcx]                ; vga_print_i64(RAX)
    pop rcx
    ret
t3_attr:                            ; AL atributo
    push rcx
    mov rcx, [0x60068]              ; &vga_attr
    mov [rcx], al
    pop rcx
    ret

; R12=estado. Sentidos CPUID/MSR de solo lectura.
; Preserva rbx,rcx,rdx,rsi,rdi,r8-r11.
t3_sense:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    mov qword [r12 + 136], 0
    mov qword [r12 + 144], 0
    mov qword [r12 + 152], 0
    mov qword [r12 + 160], 0
    mov qword [r12 + 224], 0
    mov qword [r12 + 232], 0
    mov qword [r12 + 240], 0
    mov qword [r12 + 248], 1
    xor eax, eax
    cpuid
    mov r8d, eax                    ; max hoja basica
    cmp ebx, 0x756E6547             ; "Genu"
    jne .vendor_done
    cmp edx, 0x49656E69             ; "ineI"
    jne .vendor_done
    cmp ecx, 0x6C65746E             ; "ntel"
    jne .vendor_done
    mov qword [r12 + 224], 1
.vendor_done:
    cmp r8d, 4
    jb .cache_done
    xor r9, r9                      ; indice cache
.cache_loop:
    cmp r9, 8
    jae .cache_done
    mov eax, 4
    mov ecx, r9d
    cpuid
    mov r10d, eax
    and r10d, 31                    ; tipo 0=fin 1=datos 2=instr 3=unif
    jz .cache_done
    mov r11d, eax
    shr r11d, 5
    and r11d, 7                     ; nivel
    mov eax, ebx
    shr eax, 22
    inc eax                         ; vias
    mov esi, ebx
    shr esi, 12
    and esi, 0x3FF
    inc esi                         ; particiones
    imul rax, rsi
    mov esi, ebx
    and esi, 0xFFF
    inc esi                         ; linea
    imul rax, rsi
    lea rsi, [rcx + 1]              ; sets
    imul rax, rsi
    shr rax, 10                     ; KiB
    cmp r11d, 1
    jne .not_l1
    cmp r10d, 1
    jne .cache_next
    mov [r12 + 136], rax
    jmp .cache_next
.not_l1:
    cmp r11d, 2
    jne .not_l2
    mov [r12 + 144], rax
    jmp .cache_next
.not_l2:
    cmp r11d, 3
    jne .cache_next
    mov [r12 + 152], rax
.cache_next:
    inc r9
    jmp .cache_loop
.cache_done:
    mov eax, 0x80000000
    cpuid
    mov r8d, eax                    ; max hoja extendida
    cmp eax, 0x80000005
    jb .ext7
    cmp qword [r12 + 136], 0
    jne .ext6
    mov eax, 0x80000005
    cpuid
    mov eax, ecx
    shr eax, 24                     ; L1d KiB (AMD/clasico)
    mov [r12 + 136], rax
.ext6:
    cmp r8d, 0x80000006
    jb .ext7
    mov eax, 0x80000006
    cpuid
    cmp qword [r12 + 144], 0
    jne .ext6_l3
    mov eax, ecx
    shr eax, 16                     ; L2 KiB
    mov [r12 + 144], rax
.ext6_l3:
    cmp qword [r12 + 152], 0
    jne .ext7
    mov eax, edx
    shr eax, 18                     ; L3 x512 KiB (AMD)
    shl rax, 9
    mov [r12 + 152], rax
.ext7:
    cmp r8d, 0x80000007
    jb .leaf6
    mov eax, 0x80000007
    cpuid
    test edx, 1 << 8                ; TSC invariante
    jz .leaf6
    mov qword [r12 + 160], 1
.leaf6:
    ; max basica otra vez (r8 pisado por extendida)
    xor eax, eax
    cpuid
    cmp eax, 6
    jb .sense_temp
    mov eax, 6
    xor ecx, ecx
    cpuid
    test eax, 1                     ; DTS
    jz .aperf_chk
    mov qword [r12 + 232], 1
.aperf_chk:
    test ecx, 1                     ; APERF/MPERF
    jz .sense_temp
    mov qword [r12 + 240], 1
.sense_temp:
    call t3_sense_temp
    call t3_sense_zblk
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

; R12=estado. Temperatura solo GenuineIntel+DTS; si no, -1.
; Preserva rcx,rdx. MSR de solo lectura.
t3_sense_temp:
    push rcx
    push rdx
    mov qword [r12 + 120], -1
    cmp qword [r12 + 224], 1
    jne .out
    cmp qword [r12 + 232], 1
    jne .out
    mov ecx, 0x1A2                  ; IA32_TEMPERATURE_TARGET
    rdmsr
    shr eax, 16
    and eax, 0xFF                   ; TjMax
    test eax, eax
    jnz .tj_ok
    mov eax, 100
.tj_ok:
    push rax
    mov ecx, 0x19C                  ; IA32_THERM_STATUS
    rdmsr
    pop rcx
    test eax, 1 << 31               ; lectura valida
    jz .out
    shr eax, 16
    and eax, 0x7F                   ; margen hasta TjMax
    sub rcx, rax                    ; temp C
    cmp rcx, 0
    jl .out
    cmp rcx, 125
    ja .out
    mov [r12 + 120], rcx
.out:
    pop rdx
    pop rcx
    ret

; R12=estado, ECX=MSR APERF/MPERF -> RAX valor o 0 sin sensor.
t3_read_aperf:                      ; ECX=0xE7 o 0xE8
    push rcx
    push rdx
    cmp qword [r12 + 224], 1
    jne .zero
    cmp qword [r12 + 240], 1
    jne .zero
    rdmsr
    shl rdx, 32
    or rax, rdx
    jmp .out
.zero:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    ret

; R12=estado. Sparsity exacta: bloques de 32 pesos todo-cero
; marcados bit7 en W1S/W2S, solo si la sombra es del H vivo.
t3_sense_zblk:
    push rax
    push rcx
    push rsi
    push r14
    mov qword [r12 + 288], 0
    mov qword [r12 + 296], 0
    mov qword [r12 + 304], 0
    mov qword [r12 + 312], 0
    mov r14, r12
    sub r14, T3_OFF                 ; base reserva Tier2
    mov rax, [r15 + 0x20]           ; H
    cmp [r14 + 120], rax            ; quant_h == H?
    jne .out
    test rax, rax
    jz .out
    lea rcx, [rax + rax * 2]        ; W1: H*3 bloques
    mov [r12 + 304], rcx
    lea rsi, [r14 + T2_W1S_O]
    xor eax, eax
.z1:
    test rcx, rcx
    jz .do_w2
    test byte [rsi], 0x80
    jz .z1_n
    inc rax
.z1_n:
    inc rsi
    dec rcx
    jmp .z1
.do_w2:
    mov [r12 + 288], rax
    mov rcx, [r15 + 0x20]
    shl rcx, 1                      ; W2: 64*(H/32)=H*2
    mov [r12 + 312], rcx
    lea rsi, [r14 + T2_W2S_O]
    xor eax, eax
.z2:
    test rcx, rcx
    jz .z2_done
    test byte [rsi], 0x80
    jz .z2_n
    inc rax
.z2_n:
    inc rsi
    dec rcx
    jmp .z2
.z2_done:
    mov [r12 + 296], rax
.out:
    pop r14
    pop rsi
    pop rcx
    pop rax
    ret

; Logica pura APERF/MPERF: RDX=aperf0 RCX=aperf1
; R8=mperf0 R9=mperf1 -> RAX perf% [0..1000] o -1.
; IA32_APERF=0xE8 (real), IA32_MPERF=0xE7 (nominal):
; rc1 los trataba al reves e invertia el porcentaje.
t3_perf_pct:
    push r10
    push r11
    cmp rcx, rdx
    jbe .na                         ; sin avance o wrap
    cmp r9, r8
    jbe .na
    mov rax, rcx
    sub rax, rdx                    ; dAPERF
    mov r10, r9
    sub r10, r8                     ; dMPERF
    mov r11, 0x028F5C28F5C28F5C     ; 2^64/100
    cmp rax, r11
    ja .na                          ; overflow al x100
    push rdx
    imul rax, rax, 100
    xor edx, edx
    div r10
    pop rdx
    cmp rax, 1000
    ja .na
    pop r11
    pop r10
    ret
.na:
    mov rax, -1
    pop r11
    pop r10
    ret

; Juez Pareto Tier3: RSI=base_cyc RDI=cand_cyc RDX=exact
; RCX=replay (compat) R8=base_exact R9=fit R10=base_fit.
; rc1c no-regresion: exact>=base_exact y fit>=base_fit (ya
; no exact==replay: con 10/12 en carne nada podia adoptarse
; ni mutar), luego via C >3,1%. -> AL=1 adopta.
t3_judge:
    cmp rdx, r8
    jb .no
    cmp r9, r10
    jl .no
    mov rax, rdi
    shl rax, 5
    mov r11, rsi
    shl r11, 5
    sub r11, rsi
    cmp rax, r11
    jae .no
    mov al, 1
    ret
.no:
    xor eax, eax
    ret

t3_clamp_min_h:                     ; RAX -> [16,8192]
    cmp rax, 16
    jae .hi
    mov rax, 16
    ret
.hi:
    cmp rax, 8192
    jbe .ok
    mov rax, 8192
.ok:
    ret

; Autotest logica pura -> AL=1 ok. Sin tocar hardware.
t3_selftest:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    ; mas rapido y exacto: adopta
    mov rsi, 10000
    mov rdi, 9000
    mov rdx, 3
    mov rcx, 3
    mov r8, 3
    mov r9, 500
    mov r10, 500
    call t3_judge
    cmp al, 1
    jne .fail
    ; exacto roto aunque vuele: fuera (suelo)
    mov rdi, 1000
    mov rdx, 2
    call t3_judge
    test al, al
    jnz .fail
    ; fit peor: fuera
    mov rdx, 3
    mov r9, 499
    call t3_judge
    test al, al
    jnz .fail
    ; mejora dentro del ruido (<=3,1%): fuera, histeresis
    mov r9, 500
    mov rdi, 9800
    call t3_judge
    test al, al
    jnz .fail
    ; clamp
    mov rax, 1
    call t3_clamp_min_h
    cmp rax, 16
    jne .fail
    mov rax, 99999
    call t3_clamp_min_h
    cmp rax, 8192
    jne .fail
    mov rax, 64
    call t3_clamp_min_h
    cmp rax, 64
    jne .fail
    ; frontera juez 31/32 fuera, 3099/3200 adopta
    mov rsi, 3200
    mov rdi, 3100
    mov rdx, 3
    mov rcx, 3
    mov r8, 3
    mov r9, 500
    mov r10, 500
    call t3_judge
    test al, al
    jnz .fail
    mov rdi, 3099
    call t3_judge
    cmp al, 1
    jne .fail
    ; perf_pct: dAPERF=150 dMPERF=100 -> 150%
    mov rdx, 1000
    mov rcx, 1150
    mov r8, 1000
    mov r9, 1100
    call t3_perf_pct
    cmp rax, 150
    jne .fail
    mov rdx, 2000                   ; decrece/wrap -> -1
    call t3_perf_pct
    cmp rax, -1
    jne .fail
    mov rdx, 1000
    mov rcx, 1000                   ; sin avance -> -1
    call t3_perf_pct
    cmp rax, -1
    jne .fail
    mov rcx, 3000                   ; >1000% -> -1
    call t3_perf_pct
    cmp rax, -1
    jne .fail
    ; no-regresion rc1c: base_exact=10 replay=12 exact=10
    ; adopta si gana ciclos; exact=9 (regresa) fuera
    mov rsi, 10000
    mov rdi, 9000
    mov rdx, 10
    mov rcx, 12
    mov r8, 10
    mov r9, 500
    mov r10, 500
    call t3_judge
    cmp al, 1
    jne .fail
    mov rdx, 9
    call t3_judge
    test al, al
    jnz .fail
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Calentar W1/W2 en cache (prefetcht0 cada 64 B).
; Preserva rax,rcx,rsi.
t3_warm:
    push rax
    push rcx
    push rdx
    push rsi
    mov rcx, [r15 + 0x20]           ; H
    test rcx, rcx
    jz .out
    mov rsi, [r15 + 0x40]           ; W1 H*192
    imul rcx, rcx, 192
    lea rdx, [rsi + rcx]
.w1:
    cmp rsi, rdx
    jae .do_w2
    prefetcht0 [rsi]
    add rsi, 64
    jmp .w1
.do_w2:
    mov rcx, [r15 + 0x20]
    mov rsi, [r15 + 0x50]           ; W2 H*128
    shl rcx, 7
    lea rdx, [rsi + rcx]
.w2:
    cmp rsi, rdx
    jae .out
    prefetcht0 [rsi]
    add rsi, 64
    jmp .w2
.out:
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; Hook mut_cycle: calienta solo si el tribunal lo adopto.
t3_maybe_warm:
    push rax
    push r12
    call t3_state
    test rax, rax
    jz .out
    mov r12, rax
    cmp qword [r12 + 56], 1
    jne .out
    call t3_warm
.out:
    pop r12
    pop rax
    ret

; Una evaluacion del replay via mut_eval (import overlay1).
; R12=estado -> RAX ciclos; exact/fit en estado +208/+216.
t3_eval:
    push rcx
    push rdx
    T3_CALLIMP 0x60248              ; mut_eval
    T3_VAR 0x60280                  ; mut_exact
    mov [r12 + 208], rax
    T3_VAR 0x60288                  ; mut_fit
    mov [r12 + 216], rax
    T3_VAR 0x602D8                  ; mut_cyc
    pop rdx
    pop rcx
    ret

; Tribunal completo. AL=1 forzado (/tier3), 0 autonomo idle.
; Devuelve AL=1 si corrio, AL=0 si se salto (memoria
; negativa/sin replay/sin reserva): la puerta idle cae a
; mut_cycle con AL=0, sin deadlock. Silencioso.
t3_tribunal:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 256
    mov [rsp + 96], rax             ; forzado (solo al)
    mov qword [rsp + 224], 0        ; ran = 0
    call t3_state
    test rax, rax
    jz .out
    mov r12, rax
    call t3_sense
    movzx eax, byte [rsp + 96]
    mov [rsp + 96], rax
    cmp qword [r15 + 0x70], 0       ; replay
    je .out
    ; contexto memoria negativa: H|replay|online|int8
    T3_VAR 0x601E8                  ; online
    mov rcx, rax
    shl rcx, 32
    mov rax, [r15 + 0x70]
    shl rax, 16
    or rcx, rax
    or rcx, [r15 + 0x20]
    movzx eax, byte [r15 + 0xAB3]
    shl rax, 40
    or rcx, rax
    movzx eax, byte [r12 + 256]     ; skip_zero en contexto
    shl rax, 41
    or rcx, rax
    mov [rsp + 104], rcx
    cmp qword [rsp + 96], 1
    je .go
    cmp qword [r12 + 112], 2        ; ultimo desecho...
    jne .go
    cmp rcx, [r12 + 104]            ; ...en este contexto: no
    jne .go
    mov qword [r12 + 184], 0        ; reset: no deadlock
    jmp .out                        ; AL=0, gate -> mut
.go:
    mov qword [rsp + 224], 1        ; ran = 1
    inc qword [r12 + 8]             ; tribunales
    cmp qword [rsp + 96], 0
    jne .no_auto_inc
    inc qword [r12 + 320]           ; auto_rejudges
.no_auto_inc:
    mov qword [r12 + 184], 0
    mov ecx, 0xE7                   ; IA32_MPERF inicial
    call t3_read_aperf
    mov [rsp + 168], rax            ; mperf0
    mov ecx, 0xE8                   ; IA32_APERF inicial
    call t3_read_aperf
    mov [rsp + 176], rax            ; aperf0
    ; candidatos: base, base/2, base*2 (0 = duplicado)
    T3_VAR 0x601F8                  ; smp_min_h actual
    call t3_clamp_min_h
    mov r13, rax                    ; base
    mov [rsp + 0], rax
    shr rax, 1
    call t3_clamp_min_h
    cmp rax, r13
    jne .cand1_ok
    xor eax, eax
.cand1_ok:
    mov [rsp + 8], rax
    lea rax, [r13 + r13]
    call t3_clamp_min_h
    cmp rax, r13
    je .cand2_dup
    cmp rax, [rsp + 8]
    jne .cand2_ok
.cand2_dup:
    xor eax, eax
.cand2_ok:
    mov [rsp + 16], rax
    xor ecx, ecx
.init_stats:
    mov qword [rsp + 24 + rcx*8], -1
    mov rax, 0x7FFFFFFFFFFFFFFF
    mov [rsp + 48 + rcx*8], rax     ; exact_min
    mov [rsp + 72 + rcx*8], rax     ; fit_min
    inc rcx
    cmp rcx, 3
    jb .init_stats
    ; 2 rondas entrelazadas, min de 2 por candidato
    xor r14, r14                    ; ronda
.round:
    xor rbx, rbx                    ; candidato
.cand:
    cmp qword [rsp + rbx*8], 0
    je .cand_next
    T3_VARPTR 0x601F8
    mov rcx, [rsp + rbx*8]
    mov [rax], rcx                  ; smp_min_h = candidato
    call t3_eval                    ; RAX cyc
    cmp rax, [rsp + 24 + rbx*8]
    jae .cyc_ok
    mov [rsp + 24 + rbx*8], rax
.cyc_ok:
    mov rax, [r12 + 208]
    cmp rax, [rsp + 48 + rbx*8]
    jae .exact_ok
    mov [rsp + 48 + rbx*8], rax
.exact_ok:
    mov rax, [r12 + 216]
    test r14, r14                   ; diag mf: fit crudo de
    jnz .no_diag_mf                ; la 1a eval base (r0,c0),
    test rbx, rbx                   ; para cazar f= vs /tier2
    jnz .no_diag_mf
    mov [r12 + 344], rax
.no_diag_mf:
    cmp rax, [rsp + 72 + rbx*8]
    jae .cand_next
    mov [rsp + 72 + rbx*8], rax
.cand_next:
    inc rbx
    cmp rbx, 3
    jb .cand
    inc r14
    cmp r14, 2
    jb .round
    ; base stats
    mov rax, [rsp + 48]
    mov [rsp + 112], rax            ; base_exact
    mov rax, [rsp + 72]
    mov [rsp + 120], rax            ; base_fit
    mov rax, [rsp + 24]
    mov [r12 + 72], rax             ; base_cyc
    mov rax, [rsp + 112]
    mov [r12 + 88], rax
    mov rax, [rsp + 120]
    mov [r12 + 96], rax
    mov rax, [rsp + 24]
    mov [r12 + 80], rax             ; = base si nadie gana
    mov [rsp + 128], r13            ; elegido = base
    ; mejor candidato elegible que pase el juez
    mov rbx, 1
.pick:
    cmp rbx, 3
    jae .picked
    cmp qword [rsp + rbx*8], 0
    je .pick_next
    mov rsi, [rsp + 24]             ; base_cyc
    mov rdi, [rsp + 24 + rbx*8]
    mov rdx, [rsp + 48 + rbx*8]
    mov rcx, [r15 + 0x70]
    mov r8, [rsp + 112]
    mov r9, [rsp + 72 + rbx*8]
    mov r10, [rsp + 120]
    call t3_judge
    test al, al
    jz .pick_next
    mov rax, [rsp + 24 + rbx*8]
    cmp rax, [r12 + 80]
    jae .pick_next                  ; quedarse con el mas rapido
    mov [r12 + 80], rax
    mov rax, [rsp + rbx*8]
    mov [rsp + 128], rax
    mov rax, [rsp + 48 + rbx*8]
    mov [r12 + 88], rax
    mov rax, [rsp + 72 + rbx*8]
    mov [r12 + 96], rax
.pick_next:
    inc rbx
    jmp .pick
.picked:
    ; aplicar elegido (base si desecho: restauracion exacta)
    T3_VARPTR 0x601F8
    mov rcx, [rsp + 128]
    mov [rax], rcx
    mov [r12 + 64], rcx
    cmp rcx, r13
    je .smp_reject
    mov [r15 + 0x62C8 + 0x20], rcx  ; persistir bloque Pareto
    inc qword [r12 + 16]
    mov qword [r12 + 112], 1
    jmp .warm_phase
.smp_reject:
    inc qword [r12 + 32]
    mov qword [r12 + 112], 2
    mov rax, [rsp + 104]
    mov [r12 + 104], rax            ; memoria negativa
.warm_phase:
    ; Cache: eval pelada contra calentar+eval, coste incluido,
    ; min de 2 entrelazado, mismo suelo. Solo forzado: en
    ; autonomo no se gastan 4 evals mas en silencio (RC1).
    cmp qword [rsp + 96], 1
    jne .aperf_done
    mov qword [rsp + 136], -1       ; warm_base min
    mov qword [rsp + 144], -1       ; warm_cand min
    mov rax, 0x7FFFFFFFFFFFFFFF
    mov [rsp + 152], rax            ; exact_min cand
    mov [rsp + 160], rax            ; fit_min cand
    call t3_eval                    ; calentamiento sin medir
    xor r14, r14
.warm_round:
    test r14, r14
    jnz .warm_cand_first
    call .warm_base_once
    call .warm_cand_once
    jmp .warm_next
.warm_cand_first:                   ; orden alterno anti-sesgo
    call .warm_cand_once
    call .warm_base_once
.warm_next:
    inc r14
    cmp r14, 2
    jb .warm_round
    jmp .warm_done
.warm_base_once:
    call t3_eval                    ; RAX = mut_cyc
    cmp rax, [rsp + 144]            ; +8 retorno
    jae .wb_ok
    mov [rsp + 144], rax
.wb_ok:
    ret
.warm_cand_once:
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov rbx, rdx
    call t3_warm
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, rbx                    ; coste calentar
    mov rbx, rdx
    call t3_eval                    ; RAX = mut_cyc
    add rax, rbx                    ; total comparable
    cmp rax, [rsp + 152]            ; +8 retorno
    jae .wc_ok
    mov [rsp + 152], rax
.wc_ok:
    mov rax, [r12 + 208]
    cmp rax, [rsp + 160]
    jae .we_ok
    mov [rsp + 160], rax
.we_ok:
    mov rax, [r12 + 216]
    cmp rax, [rsp + 168]
    jae .wf_ok
    mov [rsp + 168], rax
.wf_ok:
    ret
.warm_done:
    mov rax, [rsp + 136]
    mov [r12 + 168], rax
    mov rax, [rsp + 144]
    mov [r12 + 176], rax
    mov rsi, [rsp + 136]
    mov rdi, [rsp + 144]
    mov rdx, [rsp + 152]
    mov rcx, [r15 + 0x70]
    mov r8, [rsp + 112]
    mov r9, [rsp + 160]
    mov r10, [rsp + 120]
    call t3_judge
    test al, al
    jz .warm_reject
    cmp qword [r12 + 56], 1
    je .skipz_phase                 ; ya estaba: sigue adoptado
    mov qword [r12 + 56], 1
    inc qword [r12 + 24]
    jmp .skipz_phase
.warm_reject:
    mov qword [r12 + 56], 0         ; revocado si no gana
    mov rax, [rsp + 104]
    mov [r12 + 328], rax            ; ctx_warm_neg
    ; --- Skip-zero bloques INT8 todo-cero (solo forzado) ---
    ; rc1c: INT8+skip_zero contra orig_ab3 (i16 o INT8 denso)
    ; aunque el tribunal /tier2 desechara el denso: en carne
    ; z=6343/40960 quedaba sin juzgar por sz tras AB3=0.
.skipz_phase:
    cmp byte [r15 + 0xAB2], 'T'     ; reserva Tier2 viva?
    jne .aperf_done
    cmp byte [r15 + 0xAB4], 'A'     ; AVX2?
    jne .aperf_done
    ; Sombra fresca siempre antes de juzgar: AB3=0 tambien
    ; significa pesos movidos (entrenar/mutar) con sombra
    ; vieja y quant_h==H; adoptarla seria usar pesos viejos
    ; en vivo. Recuantizar y recontar zblk (solo forzado).
    call qword [0x100058]           ; t2_quantize
    test al, al
    jz .aperf_done
    call t3_sense_zblk
    mov rax, [r12 + 288]
    add rax, [r12 + 296]            ; zblk1+zblk2 > 0?
    test rax, rax
    jz .aperf_done
    movzx eax, byte [r15 + 0xAB3]
    mov [rsp + 232], rax            ; orig_ab3 (0 i16/1 denso)
    mov rax, [r12 + 256]
    mov [rsp + 216], rax            ; orig_skipz
    mov qword [rsp + 184], -1       ; sz_base_min (orig, denso)
    mov qword [rsp + 192], -1       ; sz_cand_min (INT8+skipz)
    mov rax, 0x7FFFFFFFFFFFFFFF
    mov [rsp + 200], rax            ; sz_exact_min
    mov [rsp + 208], rax            ; sz_fit_min
    xor r14, r14
.sz_round:
    test r14, r14
    jnz .sz_cand_first
    call .sz_base_once
    call .sz_cand_once
    jmp .sz_next
.sz_cand_first:
    call .sz_cand_once
    call .sz_base_once
.sz_next:
    inc r14
    cmp r14, 2
    jb .sz_round
    jmp .sz_done
.sz_base_once:
    mov rax, [rsp + 240]            ; +8 ret -> orig_ab3
    mov [r15 + 0xAB3], al
    mov qword [r12 + 256], 0
    call t3_eval
    cmp rax, [rsp + 192]            ; +8 ret -> [rsp+184]
    jae .szb_ok
    mov [rsp + 192], rax
.szb_ok:
    ret
.sz_cand_once:
    mov byte [r15 + 0xAB3], 1
    mov qword [r12 + 256], 1
    call t3_eval
    cmp rax, [rsp + 200]            ; +8 ret -> [rsp+192]
    jae .szc_ok
    mov [rsp + 200], rax
.szc_ok:
    mov rax, [r12 + 208]
    cmp rax, [rsp + 208]            ; +8 ret -> [rsp+200]
    jae .sze_ok
    mov [rsp + 208], rax
.sze_ok:
    mov rax, [r12 + 216]
    cmp rax, [rsp + 216]            ; +8 ret -> [rsp+208]
    jae .szf_ok
    mov [rsp + 216], rax
.szf_ok:
    ret
.sz_done:
    mov rax, [rsp + 184]
    mov [r12 + 272], rax
    mov rax, [rsp + 192]
    mov [r12 + 280], rax
    mov rsi, [rsp + 184]
    mov rdi, [rsp + 192]
    mov rdx, [rsp + 200]
    mov rcx, [r15 + 0x70]
    mov r8, [rsp + 112]
    mov r9, [rsp + 208]
    mov r10, [rsp + 120]
    call t3_judge
    test al, al
    jz .sz_reject
    mov byte [r15 + 0xAB3], 1       ; INT8+skipz adoptado
    mov qword [r12 + 256], 1
    mov rax, r12
    sub rax, T3_OFF
    mov qword [rax + 64], 1         ; /tier2: int8=adoptado
    cmp qword [rsp + 216], 1        ; ya estaba sz+INT8?
    jne .sz_inc_adop
    cmp qword [rsp + 232], 1
    je .aperf_done
.sz_inc_adop:
    inc qword [r12 + 264]           ; adop_skipz
    jmp .aperf_done
.sz_reject:
    mov rax, [rsp + 232]            ; restaura orig_ab3
    mov [r15 + 0xAB3], al
    mov qword [r12 + 256], 0
    mov rax, [rsp + 104]
    mov [r12 + 336], rax            ; ctx_skipz_neg
.aperf_done:
    mov ecx, 0xE7                   ; IA32_MPERF final
    call t3_read_aperf
    mov r9, rax                     ; mperf1
    mov ecx, 0xE8                   ; IA32_APERF final
    call t3_read_aperf
    mov rcx, rax                    ; aperf1
    mov r8, [rsp + 168]             ; mperf0
    mov rdx, [rsp + 176]            ; aperf0
    call t3_perf_pct
    cmp rax, 0
    jl .out
    mov [r12 + 128], rax            ; perf % real
.out:
    mov rax, [rsp + 224]            ; AL=1 corrio, 0 saltado
    add rsp, 256
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Puerta idle: sustituye a mut_cycle en mut_idle_tick.
; Termica salta ciclos; autonomo re-juzga de vez en cuando;
; resto, mut_cycle de siempre. Sin estado: mut_cycle.
t3_idle_gate:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    call t3_state
    test rax, rax
    jz .run_legacy              ; sin estado: r12 no vale
    mov r12, rax
    ; rc1f teclado fluido: silencio real RDTSC desde la
    ; ultima tecla y pausa con linea a medias (ed_len != 0),
    ; replicando busca_idle_tick. Punteros importados por
    ; net_init a 0x1000E8/0x1000F0; 0 = sin ov2, no bloquea.
    mov rax, [0x1000F0]
    test rax, rax
    jz .chk_key_tsc
    cmp qword [rax], 0
    jne .kbd_skip
.chk_key_tsc:
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov rcx, rdx                ; rcx = now_tsc
    mov rax, [0x1000E8]
    test rax, rax
    jz .chk_gap
    mov rax, [rax]
    test rax, rax
    jz .chk_gap
    mov rdx, rcx
    sub rdx, rax
    mov rax, T3_IDLE_GAP        ; >2^31: cmp imm32 truncaria
    cmp rdx, rax
    jb .kbd_skip
.chk_gap:
    mov rax, [r12 + 352]        ; last_mut_tsc
    test rax, rax
    jz .allow_idle
    mov rdx, rcx
    sub rdx, rax
    mov rax, T3_IDLE_GAP        ; idem, gap 64-bit real
    cmp rdx, rax
    jb .kbd_skip
.allow_idle:
    mov [r12 + 352], rcx
    inc qword [r12 + 40]            ; idle vistos
    inc qword [r12 + 184]
    jmp .sense_idle
.kbd_skip:
    inc qword [r12 + 360]           ; saltado por teclado/pausa
    jmp .skip
.sense_idle:
    ; sentidos baratos para la puerta: vendor/dts si aun no
    cmp qword [r12 + 248], 0
    jne .temp
    call t3_sense                   ; ya siente temperatura
    jmp .div_set
.temp:
    call t3_sense_temp
.div_set:
    mov qword [r12 + 192], 1
    cmp qword [r12 + 120], 80
    jl .div_ok
    mov qword [r12 + 192], 4
    cmp qword [r12 + 120], 90
    jl .div_ok
    mov qword [r12 + 192], 8
.div_ok:
    cmp qword [r12 + 192], 1
    je .auto_chk
    mov rax, [r12 + 40]
    xor edx, edx
    div qword [r12 + 192]
    test rdx, rdx
    jz .auto_chk                    ; 1 de cada div pasa
    inc qword [r12 + 48]            ; saltado por termica
    jmp .skip
.auto_chk:
    cmp qword [r15 + 0x70], 3
    jb .mut
    cmp qword [r12 + 192], 1
    jne .mut                        ; caliente: no tribunal
    mov rax, 256
    cmp qword [r12 + 112], 1
    jne .auto_thr
    mov rax, 1024                   ; tras adoptar, mas calma
.auto_thr:
    cmp [r12 + 184], rax
    jb .mut
    xor eax, eax                    ; autonomo silencioso
    call t3_tribunal
    test al, al
    jz .mut                         ; saltado: no bloquear mut
    jmp .skip
.mut:
    cmp qword [r15 + 0x70], 3
    jb .run_legacy
    call t3_s3_pick_sched       ; AL=1 macro Stage3, 0 legacy
    inc qword [r12 + 416]       ; s3_turn
    test al, al
    jz .run_legacy
    call t3_macro_cycle
    jmp .skip
.run_legacy:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    call qword [0x601C8]        ; mut_cycle -> AL=0/1/2
    jmp t3_s3_record_legacy     ; tail: tries/twins 0..6
.skip:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    xor eax, eax
    ret

; --- Stage 3: Automejora (rc3, puro x86_64, overlay2) ---
; Bandit entero (Laplace + bonus exploracion + 25% epsilon)
; sobre herramientas legacy 0..6 y macro 7..10; planificador
; macro/legacy 1:1, 3:1 si una familia domina >200 permille
; tras >=4 intentos cada una. Macro-mutaciones bajo el mismo
; snapshot y tribunal Pareto (no-regresion exact>=base,
; fit>=base; via A fit mejor con cyc<=base+base/16, via B
; nnz menor, via C nnz igual y cyc >3,1% mejor). Mining
; incremental de ejemplos duros (4 slots/turno) y fast-reject
; si una macro rompe 2 anclas exactas a la vez. Estado en
; t3_state +368..+735, reply buf +0x500..+0x6FF.

t3_s3_ensure:                       ; RAX=t3_state (preserva rax)
    push rcx
    push rdx
    push rdi
    mov rcx, S3_MAGIC
    cmp [rax + 368], rcx
    je .ok
    push rax
    lea rdi, [rax + 368]
    xor eax, eax
    mov rcx, (736 - 368) / 8
    cld
    rep stosq
    pop rax
    mov rcx, S3_MAGIC
    mov [rax + 368], rcx
    mov qword [rax + 424], 1        ; s3_prune_thr = 1
    push rax                        ; rdtsc pisa rax: guardar base
    rdtsc
    shl rdx, 32
    or rdx, rax
    xor rdx, [r15 + 0x08]
    or rdx, 1
    pop rax
    mov [rax + 376], rdx            ; s3_rng
.ok:
    pop rdi
    pop rdx
    pop rcx
    ret

t3_s3_rng:                          ; R12=t3_state -> RAX u31
    push rcx
    mov rax, [r12 + 376]
    mov rcx, 6364136223846793005
    imul rax, rcx
    mov rcx, 1442695040888963407
    add rax, rcx
    mov [r12 + 376], rax
    shr rax, 33
    pop rcx
    ret

t3_s3_streq:                        ; RSI,RDI -> AL=1 igual
    push rsi
    push rdi
.lp:
    mov al, [rsi]
    cmp al, [rdi]
    jne .no
    test al, al
    jz .yes
    inc rsi
    inc rdi
    jmp .lp
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    ret

t3_s3_rate:                         ; RAX=wins RCX=tries -> RAX permille
    push rcx
    push rdx
    inc rax
    imul rax, rax, 1000
    add rcx, 2
    xor edx, edx
    div rcx
    pop rdx
    pop rcx
    ret

t3_s3_score:                        ; RAX=wins RCX=tries -> RAX rate+bonus
    push rcx
    push rdx
    push r8
    push rcx
    call t3_s3_rate
    mov r8, rax
    pop rcx
    inc rcx
    mov eax, 400
    xor edx, edx
    div rcx
    add rax, r8
    pop r8
    pop rdx
    pop rcx
    ret

t3_s3_thr_up:                       ; RAX=thr -> 1->2->4->8->8
    cmp rax, 8
    jae .cap
    shl rax, 1
    ret
.cap:
    mov rax, 8
    ret

t3_s3_thr_dn:                       ; RAX=thr -> 8->4->2->1->1
    cmp rax, 1
    jbe .flr
    shr rax, 1
    ret
.flr:
    mov rax, 1
    ret

; R12=t3_state -> RAX macro tool (7..10)
t3_s3_pick_macro:
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    call t3_s3_rng
    test al, 3                      ; 25% epsilon-explore
    jnz .ucb
    call t3_s3_rng
    and eax, 3
    add eax, 7
    jmp .out
.ucb:
    xor r8d, r8d                    ; best_score
    mov r9, 7                       ; best_tool
    mov rbx, 7
.lp:
    mov rax, [r12 + 584 + rbx*8]    ; wins
    mov rcx, [r12 + 496 + rbx*8]    ; tries
    call t3_s3_score
    cmp rax, r8
    jbe .nxt
    mov r8, rax
    mov r9, rbx
.nxt:
    inc rbx
    cmp rbx, 11
    jb .lp
    mov rax, r9
.out:
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret

; R8=best_mac R9=best_leg R10=mac_tot R11=leg_tot RCX=turn
; -> AL=1 macro / 0 legacy
t3_s3_sched_decide:
    cmp r10, 4
    jb .alt
    cmp r11, 4
    jb .alt
    mov rax, r9
    add rax, 200
    cmp r8, rax
    ja .mac31
    mov rax, r8
    add rax, 200
    cmp r9, rax
    ja .leg31
.alt:
    mov rax, rcx
    and eax, 1
    xor al, 1
    ret
.mac31:
    mov rax, rcx
    and eax, 3
    cmp al, 3
    setne al
    ret
.leg31:
    mov rax, rcx
    and eax, 3
    test al, al
    setz al
    ret

; R12=t3_state -> AL=1 macro, 0 legacy
t3_s3_pick_sched:
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    xor r9d, r9d                    ; best_leg
    xor r11d, r11d                  ; leg_tot
    xor ebx, ebx
.leg_lp:
    mov rcx, [r12 + 496 + rbx*8]
    add r11, rcx
    test rcx, rcx
    jz .leg_n
    mov rax, [r12 + 584 + rbx*8]
    call t3_s3_rate
    cmp rax, r9
    jbe .leg_n
    mov r9, rax
.leg_n:
    inc rbx
    cmp rbx, 7
    jb .leg_lp
    xor r8d, r8d                    ; best_mac
    xor r10d, r10d                  ; mac_tot
    mov rbx, 7
.mac_lp:
    mov rcx, [r12 + 496 + rbx*8]
    add r10, rcx
    test rcx, rcx
    jz .mac_n
    mov rax, [r12 + 584 + rbx*8]
    call t3_s3_rate
    cmp rax, r8
    jbe .mac_n
    mov r8, rax
.mac_n:
    inc rbx
    cmp rbx, 11
    jb .mac_lp
    mov rcx, [r12 + 416]
    call t3_s3_sched_decide
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret

t3_s3_record_legacy:                ; AL=retorno mut_cycle (0/1/2)
    cmp al, 1
    je .val
    cmp al, 2
    jne .ok
.val:
    push rax
    push rcx
    push r12
    movzx ecx, al
    call t3_state
    test rax, rax
    jz .pop
    mov r12, rax
    T3_VAR 0x602A0                  ; mut_tool (0..6)
    cmp rax, 7
    jae .pop
    inc qword [r12 + 496 + rax*8]
    cmp cl, 1
    jne .pop
    inc qword [r12 + 584 + rax*8]
.pop:
    pop r12
    pop rcx
    pop rax
.ok:
    ret

; Eval exacta de 1 slot replay via 0x60148 chat_reply.
; R12=t3_state RAX=slot -> AL=1 exacto, 0 falla.
; Preserva rbx/rcx (mining y anclas cuentan con ellos).
t3_s3_eval_slot:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push qword [r15 + 0x10]
    push qword [r15 + 0x18]
    mov rcx, rax
    shl rcx, 10
    lea rsi, [r15 + rcx + T3_REPLAY_OFF]
    lea rdi, [r12 + 0x500]
    push rcx
    T3_CALLIMP 0x60148              ; chat_reply(rsi, rdi)
    pop rcx
    lea rsi, [r12 + 0x500]
    lea rdi, [r15 + rcx + T3_REPLAY_OFF + 256]
    call t3_s3_streq
    pop qword [r15 + 0x18]
    pop qword [r15 + 0x10]
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Hard-example mining incremental: <=4 slots por ciclo idle.
t3_s3_mine_step:
    push rax
    push rbx
    push rcx
    push rdx
    mov rbx, [r15 + 0x70]           ; replay
    test rbx, rbx
    jz .out
    cmp qword [r12 + 448], 0
    jne .go
    mov qword [r12 + 712], 0        ; nuevo barrido: hard_round=0
    mov qword [r12 + 488], 0        ; reconstruir anclas frescas
.go:
    mov rcx, S3_MINE_SLICE
.lp:
    test rcx, rcx
    jz .out
    mov rax, [r12 + 448]            ; cur
    cmp rax, rbx
    jb .eval
    mov rdx, [r12 + 712]
    mov [r12 + 440], rdx            ; s3_hard_cnt = hard_round
    mov qword [r12 + 448], 0
    jmp .out
.eval:
    push rax
    call t3_s3_eval_slot
    pop rdx                         ; rdx = slot
    test al, al
    jnz .exact
    mov rax, [r12 + 712]
    cmp rax, 16
    jae .inc_hard
    mov [r12 + 672 + rax*2], dx     ; s3_hard_slots[i]
.inc_hard:
    inc qword [r12 + 712]
    jmp .next
.exact:
    mov rax, [r12 + 488]
    cmp rax, 4
    jae .next
    mov [r12 + 704 + rax*2], dx     ; s3_anch_slots[i]
    inc qword [r12 + 488]
.next:
    inc qword [r12 + 448]
    dec rcx
    jmp .lp
.out:
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Cribado rapido con hasta 2 anclas exactas -> AL=1 pasa,
; 0 fast-reject (rompe las 2).
t3_s3_anchor_check:
    push rbx
    push rcx
    push rdx
    cmp qword [r12 + 488], 2
    jb .pass
    xor ebx, ebx                    ; broken
    xor ecx, ecx                    ; i
.lp:
    movzx eax, word [r12 + 704 + rcx*2]
    cmp rax, [r15 + 0x70]
    jae .nxt
    call t3_s3_eval_slot
    test al, al
    jnz .nxt
    inc ebx
.nxt:
    inc ecx
    cmp ecx, 2
    jb .lp
    cmp ebx, 2
    jae .fail
.pass:
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    pop rbx
    ret

; Poda por lotes W1/W2. RDI=base R10=total R11=&cursor
; R8D=thr -> R9=editados (ventana deslizante 4096).
t3_s3_prune_buf:
    push rax
    push rcx
    push rdx
    xor r9d, r9d
    test r10, r10
    jz .out
    mov rcx, [r11]
    cmp rcx, r10
    jb .cur_ok
    xor ecx, ecx
.cur_ok:
    mov rdx, S3_SCAN_WIN
    cmp rdx, r10
    jbe .lp
    mov rdx, r10
.lp:
    test rdx, rdx
    jz .save
    cmp r9, S3_PRUNE_K
    jae .save
    movsx eax, word [rdi + rcx*2]
    test eax, eax
    jz .nxt
    jns .abs
    neg eax
.abs:
    cmp eax, r8d
    ja .nxt
    mov word [rdi + rcx*2], 0
    inc r9
.nxt:
    inc rcx
    cmp rcx, r10
    jb .wrap_ok
    xor ecx, ecx
.wrap_ok:
    dec rdx
    jmp .lp
.save:
    mov [r11], rcx
.out:
    pop rdx
    pop rcx
    pop rax
    ret

; Aplica macro-herramienta RAX=7..10, R12=t3_state
; -> R9=pesos editados.
t3_s3_apply_macro:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r10
    push r11
    cmp rax, 7
    je .p1
    cmp rax, 8
    je .p2
    cmp rax, 9
    je .sgrp
    jmp .nudge
.p1:
    mov rdi, [r15 + 0x40]
    mov r10, [r15 + 0x20]
    imul r10, r10, 96
    lea r11, [r12 + 464]
    mov r8d, [r12 + 424]
    call t3_s3_prune_buf
    jmp .out
.p2:
    mov rdi, [r15 + 0x50]
    mov r10, [r15 + 0x20]
    shl r10, 6
    lea r11, [r12 + 472]
    mov r8d, [r12 + 424]
    call t3_s3_prune_buf
    jmp .out
.sgrp:
    xor r9d, r9d
    mov r10, [r15 + 0x20]           ; H
    test r10, r10
    jz .out
    call t3_s3_rng
    xor edx, edx
    div r10
    mov rbx, rdx                    ; fila inicial
    call t3_s3_rng
    mov r8, rax                     ; bit0=0 *9/8, 1 *7/8
    mov r11, 4                      ; K=4 filas
.sg_row:
    mov rdi, [r15 + 0x40]
    mov rax, rbx
    imul rax, rax, 192
    add rdi, rax
    xor ecx, ecx
.sg_col:
    movsx rax, word [rdi + rcx*2]   ; 64-bit: eax zero-extendia
    test r8b, 1
    jnz .sg_dn
    imul rax, rax, 9
    sar rax, 3
    jmp .sg_cl
.sg_dn:
    imul rax, rax, 7
    sar rax, 3
.sg_cl:
    cmp rax, 128
    jle .sg_lo
    mov rax, 128
.sg_lo:
    cmp rax, -128
    jge .sg_st
    mov rax, -128
.sg_st:
    mov [rdi + rcx*2], ax
    inc r9
    inc rcx
    cmp rcx, 96
    jb .sg_col
    inc rbx
    cmp rbx, r10
    jb .sg_wr
    xor ebx, ebx
.sg_wr:
    dec r11
    jnz .sg_row
    jmp .out
.nudge:
    xor r9d, r9d
    mov r10, [r15 + 0x20]
    shl r10, 6                      ; H*64
    test r10, r10
    jz .out
    mov rdi, [r15 + 0x50]
    mov r11, S3_NUDGE_K
.ng_lp:
    call t3_s3_rng
    xor edx, edx
    div r10
    mov rbx, rdx                    ; idx
    call t3_s3_rng
    mov r8, rax
    and r8d, 1
    inc r8                          ; 1 o 2
    test al, 2
    jz .ng_pos
    neg r8
.ng_pos:
    movsx rax, word [rdi + rbx*2]
    add rax, r8
    cmp rax, 128
    jle .ng_lo
    mov rax, 128
.ng_lo:
    cmp rax, -128
    jge .ng_st
    mov rax, -128
.ng_st:
    mov [rdi + rbx*2], ax
    inc r9
    dec r11
    jnz .ng_lp
.out:
    pop r11
    pop r10
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Ciclo completo Stage 3 (desde t3_idle_gate).
; -> AL=0 sin ciclo, 1 adoptada, 2 desechada.
; Determinista: rng/cursores guardados antes de la 1a
; aplicacion y restaurados antes de la 2a, el tribunal
; juzga exactamente los pesos contados en k.
t3_macro_cycle:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 128
    T3_CALLIMP 0x60238              ; tensor_guard (doble ind.)
    T3_CALLIMP 0x60240              ; mut_ensure
    call t3_state
    test rax, rax
    jz .none
    mov r12, rax
    cmp qword [r15 + 0x70], 3
    jb .none
    cmp qword [r12 + 56], 1
    jne .no_warm
    call t3_warm
.no_warm:
    call t3_s3_mine_step            ; mining incremental (<=4)
    call t3_s3_pick_macro
    mov [rsp + 80], rax             ; tool 7..10
    mov [r12 + 432], rax
    movzx eax, byte [r15 + 0xAB3]
    mov [rsp + 64], rax             ; orig_ab3
    mov rax, [r12 + 256]
    mov [rsp + 72], rax             ; orig_skipz
    T3_CALLIMP 0x60258              ; mut_snapshot
    test al, al
    jz .none
    mov rax, [r12 + 376]
    mov [rsp + 88], rax             ; saved_rng
    mov rax, [r12 + 464]
    mov [rsp + 96], rax             ; saved_w1_cur
    mov rax, [r12 + 472]
    mov [rsp + 104], rax            ; saved_w2_cur
    mov rax, [rsp + 80]
    call t3_s3_apply_macro
    mov [r12 + 720], r9
    test r9, r9
    jnz .have_edit
    mov rax, [r12 + 424]
    cmp rax, 8
    jb .bump_thr
    ; thr=8 sin candidatos: registrar intento (rota bandit)
    mov rcx, [rsp + 80]
    inc qword [r12 + 496 + rcx*8]
    jmp .none
.bump_thr:
    call t3_s3_thr_up
    mov [r12 + 424], rax
    jmp .none
.have_edit:
    T3_CALLIMP 0x60268              ; volver a base, medir limpio
    mov byte [r15 + 0xAB3], 0       ; base y cand en i16 puro
    mov qword [r12 + 256], 0
    call t3_eval                    ; base: min de 2 evals
    mov [rsp + 0], rax
    mov rax, [r12 + 208]
    mov [rsp + 8], rax
    mov rax, [r12 + 216]
    mov [rsp + 16], rax
    call t3_eval
    cmp rax, [rsp + 0]
    jae .b_ok
    mov [rsp + 0], rax
.b_ok:
    mov rax, [r12 + 208]
    cmp rax, [rsp + 8]
    jae .be_ok
    mov [rsp + 8], rax
.be_ok:
    mov rax, [r12 + 216]
    cmp rax, [rsp + 16]
    jge .bf_ok
    mov [rsp + 16], rax
.bf_ok:
    call qword [0x601C0]            ; mut_count_nnz
    mov [rsp + 24], rax
    mov rax, [rsp + 88]             ; re-aplicar identica
    mov [r12 + 376], rax
    mov rax, [rsp + 96]
    mov [r12 + 464], rax
    mov rax, [rsp + 104]
    mov [r12 + 472], rax
    mov rax, [rsp + 80]
    call t3_s3_apply_macro
    test r9, r9
    jz .restore_none
    mov [r12 + 720], r9
.cand_screen:
    inc qword [r12 + 384]           ; s3_cycles
    mov rcx, [rsp + 80]
    inc qword [r12 + 496 + rcx*8]   ; s3_tries[tool]
    call t3_s3_anchor_check         ; fast-reject por anclas
    test al, al
    jnz .cand_eval
    inc qword [r12 + 408]           ; s3_fast_rejs
    jmp .reject
.cand_eval:
    call t3_eval
    mov [rsp + 32], rax
    mov rax, [r12 + 208]
    mov [rsp + 40], rax
    mov rax, [r12 + 216]
    mov [rsp + 48], rax
    mov rax, [rsp + 40]
    cmp rax, [rsp + 8]
    jb .cand_nnz
    call t3_eval
    cmp rax, [rsp + 32]
    jae .cand_nnz
    mov [rsp + 32], rax
.cand_nnz:
    call qword [0x601C0]
    mov [rsp + 56], rax
    ; Tribunal Pareto (mismo suelo que nigromante)
    mov rax, [rsp + 40]
    cmp rax, [rsp + 8]              ; exact >= base_exact
    jb .reject
    mov rax, [rsp + 48]
    mov rcx, [rsp + 16]
    cmp rax, rcx                    ; fit < base_fit -> fuera
    jl .reject
    je .via_bc
    mov rcx, [rsp + 0]              ; via A: fit mejor y
    mov rdx, rcx                    ; cyc <= base + base/16
    shr rdx, 4
    add rcx, rdx
    cmp [rsp + 32], rcx
    jbe .adopt
.via_bc:
    mov rax, [rsp + 56]             ; via B: nnz < base_nnz
    cmp rax, [rsp + 24]
    jb .adopt
    ja .reject
    mov rcx, [rsp + 0]              ; via C: nnz igual y
    mov rdx, rcx                    ; cyc + base/32 < base
    shr rdx, 5
    mov rax, [rsp + 32]
    add rax, rdx
    cmp rax, rcx
    jb .adopt
    jmp .reject
.adopt:
    inc qword [r12 + 392]           ; s3_wins
    mov rcx, [rsp + 80]
    inc qword [r12 + 584 + rcx*8]   ; s3_twins[tool]
    inc qword [r15 + T3_MUT_OFF + 0x08]
    inc qword [r15 + T3_MUT_OFF + 0x10]
    mov rax, [rsp + 24]
    cmp rax, [rsp + 56]
    jbe .no_save
    sub rax, [rsp + 56]
    add [r12 + 480], rax            ; s3_nnz_saved
.no_save:
    mov rax, [rsp + 56]
    mov [r15 + T3_PARETO_OFF + 0x08], rax
    mov rax, [rsp + 32]
    mov [r15 + T3_PARETO_OFF + 0x10], rax
    cmp qword [r12 + 440], 0        ; slot hard reparado?
    je .ad_ok
    movzx eax, word [r12 + 672]
    cmp rax, [r15 + 0x70]
    jae .ad_ok
    call t3_s3_eval_slot
    test al, al
    jz .ad_ok
    inc qword [r12 + 456]           ; s3_hard_fixed
.ad_ok:
    mov al, 1
    jmp .out
.reject:
    inc qword [r12 + 400]           ; s3_rejs
    inc qword [r15 + T3_MUT_OFF + 0x08]
    inc qword [r15 + T3_MUT_OFF + 0x18]
    T3_CALLIMP 0x60268              ; mut_restore exacto
    mov rax, [rsp + 64]
    mov [r15 + 0xAB3], al           ; INT8 vivo si estaba
    mov rax, [rsp + 72]
    mov [r12 + 256], rax
    mov rax, [rsp + 80]
    cmp rax, 7
    je .dn_thr
    cmp rax, 8
    jne .rej_ret
.dn_thr:
    mov rax, [r12 + 424]
    call t3_s3_thr_dn
    mov [r12 + 424], rax
.rej_ret:
    mov al, 2
    jmp .out
.restore_none:
    T3_CALLIMP 0x60268
    mov rax, [rsp + 64]
    mov [r15 + 0xAB3], al
    mov rax, [rsp + 72]
    mov [r12 + 256], rax
.none:
    xor eax, eax
.out:
    add rsp, 128
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Autotest logica pura Stage 3 -> AL=1 ok.
t3_s3_selftest:
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    xor eax, eax                    ; Laplace: (0,0)->500
    xor ecx, ecx
    call t3_s3_rate
    cmp rax, 500
    jne .fail
    mov eax, 1                      ; (1,1)->666
    mov ecx, 1
    call t3_s3_rate
    cmp rax, 666
    jne .fail
    xor eax, eax                    ; (0,4)->166
    mov ecx, 4
    call t3_s3_rate
    cmp rax, 166
    jne .fail
    mov eax, 4                      ; (4,4)->833
    mov ecx, 4
    call t3_s3_rate
    cmp rax, 833
    jne .fail
    xor eax, eax                    ; UCB: sin probar > perdedor
    xor ecx, ecx
    call t3_s3_score
    mov r8, rax
    xor eax, eax
    mov ecx, 4
    call t3_s3_score
    cmp r8, rax
    jbe .fail
    mov eax, 1                      ; thr clamp
    call t3_s3_thr_up
    cmp rax, 2
    jne .fail
    mov eax, 8
    call t3_s3_thr_up
    cmp rax, 8
    jne .fail
    mov eax, 8
    call t3_s3_thr_dn
    cmp rax, 4
    jne .fail
    mov eax, 1
    call t3_s3_thr_dn
    cmp rax, 1
    jne .fail
    mov r8, 800                     ; scheduler macro 3:1
    mov r9, 300
    mov r10, 8
    mov r11, 8
    mov ecx, 2
    call t3_s3_sched_decide
    cmp al, 1
    jne .fail
    mov ecx, 3
    call t3_s3_sched_decide
    test al, al
    jnz .fail
    mov r8, 200                     ; scheduler legacy 3:1
    mov r9, 800
    mov ecx, 1
    call t3_s3_sched_decide
    test al, al
    jnz .fail
    mov ecx, 0
    call t3_s3_sched_decide
    cmp al, 1
    jne .fail
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    ret

; /tier3: selftest + tribunal forzado + parte en 8 lineas
; (<=79 cols con cifras reales: ver cabecera).
t3_cmd:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    call t3_state
    test rax, rax
    jz .sin_reserva
    mov r12, rax
    call t3_selftest
    movzx eax, al
    mov [r12 + 200], rax
    call t3_s3_selftest         ; rc3 Stage 3
    movzx eax, al
    mov [r12 + 728], rax
    mov eax, 1
    call t3_tribunal
    call t3_state                   ; estado tras tribunal
    mov r12, rax
    mov r14, r12
    sub r14, T3_OFF                 ; base Tier2: stats LSH
    mov al, 0x0D
    call t3_attr
    lea rsi, [rel t3_str_hdr]
    call t3_print
    mov rax, [r12 + 136]
    call t3_dec
    lea rsi, [rel t3_str_l2]
    call t3_print
    mov rax, [r12 + 144]
    call t3_dec
    lea rsi, [rel t3_str_l3]
    call t3_print
    mov rax, [r12 + 152]
    call t3_dec
    lea rsi, [rel t3_str_tsc]
    call t3_print
    mov rax, [r12 + 160]
    call t3_dec
    lea rsi, [rel t3_str_temp]
    call t3_print
    cmp qword [r12 + 120], 0
    jl .temp_na
    mov rax, [r12 + 120]
    call t3_dec
    lea rsi, [rel t3_str_c]
    call t3_print
    jmp .perf
.temp_na:
    lea rsi, [rel t3_str_na]
    call t3_print
.perf:
    lea rsi, [rel t3_str_perf]
    call t3_print
    cmp qword [r12 + 128], 0
    jl .perf_na
    mov rax, [r12 + 128]
    call t3_dec
    lea rsi, [rel t3_str_pct]
    call t3_print
    jmp .h
.perf_na:
    lea rsi, [rel t3_str_na]
    call t3_print
.h:
    mov al, 10
    call qword [0x60058]
    lea rsi, [rel t3_str_h]
    call t3_print
    mov rax, [r15 + 0x20]
    call t3_dec
    lea rsi, [rel t3_str_w]
    call t3_print
    mov rax, [r15 + 0x20]
    imul rax, rax, 320              ; W1+W2 bytes por H
    shr rax, 10
    call t3_dec
    lea rsi, [rel t3_str_online]
    call t3_print
    T3_VAR 0x601E8
    call t3_dec
    lea rsi, [rel t3_str_self]
    call t3_print
    mov rax, [r12 + 200]
    call t3_dec
    cmp qword [r15 + 0x70], 0
    je .sin_replay
    lea rsi, [rel t3_str_hdr2]
    call t3_print
    T3_VAR 0x601F8
    call t3_dec
    lea rsi, [rel t3_str_exact]
    call t3_print
    mov rax, [r12 + 88]
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r15 + 0x70]
    call t3_dec
    lea rsi, [rel t3_str_fit]
    call t3_print
    mov rax, [r12 + 96]
    call t3_i64
    lea rsi, [rel t3_str_mf]        ; mf crudo 1a eval base
    call t3_print
    mov rax, [r12 + 344]
    call t3_i64
    mov al, 10
    call qword [0x60058]
    lea rsi, [rel t3_str_cyc]
    call t3_print
    mov rax, [r12 + 72]
    call t3_dec
    lea rsi, [rel t3_str_flecha]
    call t3_print
    mov rax, [r12 + 80]
    call t3_dec
    lea rsi, [rel t3_str_cache]
    call t3_print
    cmp qword [r12 + 56], 1
    je .cache_warm
    lea rsi, [rel t3_str_off]
    jmp .cache_print
.cache_warm:
    lea rsi, [rel t3_str_warm]
.cache_print:
    call t3_print
    lea rsi, [rel t3_str_wcyc]
    call t3_print
    mov rax, [r12 + 168]
    call t3_dec
    lea rsi, [rel t3_str_flecha]
    call t3_print
    mov rax, [r12 + 176]
    call t3_dec
    mov al, 10
    call qword [0x60058]
    ; Linea 4: sparsity + skip-zero
    lea rsi, [rel t3_str_z]
    call t3_print
    mov rax, [r12 + 288]
    add rax, [r12 + 296]
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r12 + 304]
    add rax, [r12 + 312]
    call t3_dec
    lea rsi, [rel t3_str_scyc]
    call t3_print
    mov rax, [r12 + 272]
    call t3_dec
    lea rsi, [rel t3_str_flecha]
    call t3_print
    mov rax, [r12 + 280]
    call t3_dec
    lea rsi, [rel t3_str_skipz]
    call t3_print
    cmp qword [r12 + 256], 1
    je .sz_on
    lea rsi, [rel t3_str_off]
    jmp .sz_p
.sz_on:
    lea rsi, [rel t3_str_on]
.sz_p:
    call t3_print
    mov al, 10
    call qword [0x60058]
    ; Linea 5: LSH + contadores
    lea rsi, [rel t3_str_lsh]
    call t3_print
    mov rax, [r14 + 24]             ; hits
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r14 + 32]             ; misses
    call t3_dec
    lea rsi, [rel t3_str_trib]
    call t3_print
    mov rax, [r12 + 8]
    call t3_dec
    lea rsi, [rel t3_str_ad]
    call t3_print
    mov rax, [r12 + 16]
    call t3_dec
    lea rsi, [rel t3_str_des]
    call t3_print
    mov rax, [r12 + 32]
    call t3_dec
    lea rsi, [rel t3_str_auto]
    call t3_print
    mov rax, [r12 + 320]
    call t3_dec
    lea rsi, [rel t3_str_idle]
    call t3_print
    mov rax, [r12 + 40]
    call t3_dec
    lea rsi, [rel t3_str_skip]
    call t3_print
    mov rax, [r12 + 48]
    call t3_dec
    lea rsi, [rel t3_str_ctx]       ; rc1f Stage 1C + teclado
    call t3_print
    mov rax, [r14 + 184]            ; ctx_cnt (r14=base Tier2)
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r14 + 200]            ; ctx_rescues
    call t3_dec
    lea rsi, [rel t3_str_ksk]
    call t3_print
    mov rax, [r12 + 360]            ; idle_kbd_skips
    call t3_dec
    mov al, 10
    call qword [0x60058]
    ; Linea 6: rc2 Stage 2 composicion multi-episodio
    call qword [0x1000F8]       ; t2_comp_selftest
    movzx eax, al
    mov [r14 + 248], rax        ; comp_self
    lea rsi, [rel t3_str_cmp]
    call t3_print
    mov rax, [r14 + 216]        ; comp_hits
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r14 + 224]        ; comp_parts
    call t3_dec
    lea rsi, [rel t3_str_cmiss]
    call t3_print
    mov rax, [r14 + 232]        ; comp_misses
    call t3_dec
    lea rsi, [rel t3_str_cov]
    call t3_print
    mov rax, [r14 + 240]        ; comp_cov_last (%)
    call t3_dec
    lea rsi, [rel t3_str_pct]
    call t3_print
    lea rsi, [rel t3_str_cs]
    call t3_print
    mov rax, [r14 + 248]        ; comp_self
    call t3_dec
    lea rsi, [rel t3_str_cy]    ; rc3 comp_cyc_last
    call t3_print
    mov rax, [r14 + 256]
    call t3_dec
    mov al, 10
    call qword [0x60058]
    ; Linea 7: rc3 Stage 3 automejora
    lea rsi, [rel t3_str_s3]
    call t3_print
    mov rax, [r12 + 392]        ; s3_wins
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r12 + 384]        ; s3_cycles
    call t3_dec
    lea rsi, [rel t3_str_fr]
    call t3_print
    mov rax, [r12 + 408]        ; s3_fast_rejs
    call t3_dec
    lea rsi, [rel t3_str_th]
    call t3_print
    mov rax, [r12 + 424]        ; s3_prune_thr
    call t3_dec
    lea rsi, [rel t3_str_hd]
    call t3_print
    mov rax, [r12 + 440]        ; s3_hard_cnt
    call t3_dec
    lea rsi, [rel t3_str_hf]
    call t3_print
    mov rax, [r12 + 456]        ; s3_hard_fixed
    call t3_dec
    lea rsi, [rel t3_str_ns]
    call t3_print
    mov rax, [r12 + 480]        ; s3_nnz_saved
    call t3_dec
    lea rsi, [rel t3_str_ss]
    call t3_print
    mov rax, [r12 + 728]        ; s3_selftest
    call t3_dec
    mov al, 10
    call qword [0x60058]
    ; Linea 8: bandit macro tools 7..10 (wins/tries)
    lea rsi, [rel t3_str_m7]
    call t3_print
    mov rbx, 7
    call .print_mt
    lea rsi, [rel t3_str_m8]
    call t3_print
    mov rbx, 8
    call .print_mt
    lea rsi, [rel t3_str_m9]
    call t3_print
    mov rbx, 9
    call .print_mt
    lea rsi, [rel t3_str_m10]
    call t3_print
    mov rbx, 10
    call .print_mt
    mov al, 10
    call qword [0x60058]
    jmp .out
.sin_replay:
    mov al, 10
    call qword [0x60058]
    lea rsi, [rel t3_str_sinrep]
    call t3_print
    jmp .out
.sin_reserva:
    mov al, 0x0D
    call t3_attr
    lea rsi, [rel t3_str_sin]
    call t3_print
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
.print_mt:                      ; RBX=tool 7..10
    mov rax, [r12 + 584 + rbx*8]
    call t3_dec
    lea rsi, [rel t3_str_barra]
    call t3_print
    mov rax, [r12 + 496 + rbx*8]
    jmp t3_dec

t3_str_sin:    db "[T3] sin reserva (Arena <96MiB)", 10, 0
t3_str_hdr:    db "[T3] l1d=", 0
t3_str_l2:     db "K l2=", 0
t3_str_l3:     db "K l3=", 0
t3_str_tsc:    db "K tscinv=", 0
t3_str_temp:   db " temp=", 0
t3_str_c:      db "C", 0
t3_str_na:     db "na", 0
t3_str_perf:   db " perf=", 0
t3_str_pct:    db "%", 0
t3_str_h:      db "[T3] H=", 0
t3_str_w:      db " W=", 0
t3_str_online: db "K online=", 0
t3_str_self:   db " st=", 0
t3_str_hdr2:   db " mh=", 0
t3_str_cyc:    db "[T3] cyc=", 0
t3_str_flecha: db "->", 0
t3_str_exact:  db " ex=", 0
t3_str_barra:  db "/", 0
t3_str_fit:    db " f=", 0
t3_str_mf:     db " mf=", 0
t3_str_cache:  db " cache=", 0
t3_str_warm:   db "warm", 0
t3_str_off:    db "off", 0
t3_str_wcyc:   db " w=", 0
t3_str_trib:   db " tr=", 0
t3_str_ad:     db " ad=", 0
t3_str_des:    db " de=", 0
t3_str_idle:   db " id=", 0
t3_str_skip:   db " sk=", 0
t3_str_on:     db "on", 0
t3_str_skipz:  db " sz=", 0
t3_str_z:      db "[T3] z=", 0
t3_str_scyc:   db " sc=", 0
t3_str_lsh:    db "[T3] lsh=", 0
t3_str_auto:   db " au=", 0
t3_str_sinrep: db "[T3] sin replay: tribunal en espera", 10, 0
t3_str_ctx:    db " ctx=", 0
t3_str_ksk:    db " ksk=", 0
t3_str_cmp:    db "[T3] cmp=", 0
t3_str_cmiss:  db " miss=", 0
t3_str_cov:    db " cov=", 0
t3_str_cs:     db " cs=", 0
t3_str_cy:     db " cy=", 0
t3_str_s3:     db "[T3] s3=", 0
t3_str_fr:     db " fr=", 0
t3_str_th:     db " th=", 0
t3_str_hd:     db " hd=", 0
t3_str_hf:     db " hf=", 0
t3_str_ns:     db " ns=", 0
t3_str_ss:     db " ss=", 0
t3_str_m7:     db "[T3] m7=", 0
t3_str_m8:     db " m8=", 0
t3_str_m9:     db " m9=", 0
t3_str_m10:    db " m10=", 0
