; kernel/smp.asm - Descubrimiento ACPI MADT + Arranque APs (INIT-SIPI-SIPI) + Cola SMP
[BITS 64]

MAX_CPUS        equ 16
TRAMP_ADDR      equ 0x7000
%define TRAMP(lbl) (TRAMP_ADDR + ((lbl) - ap_trampoline_start))

smp_total_cpus:  dq 1
smp_online_cpus: dq 1
smp_min_h:       dq 64          ; v6 calibrado en caliente
smp_force_par:   db 0
smp_force_ser:   db 0
smp_serial_active: db 0         ; v6: slice serie = rango entero
ia_nx_active:    db 0           ; v6 piel (kernel: APs lo leen)
piel_sealed:     db 0
smp_tramp_len:   dq ap_trampoline_end - ap_trampoline_start
lapic_base:      dq 0xFEE00000
bsp_apic_id:     db 0
ap_boot_ack:     dw 0           ; v5.1b: APIC ID+1 en word (ID 255
                                ; daba ack 0 = inicial en byte)
ap_booted:       times 256 db 0 ; v5.1: anti doble-arranque por APIC ID
smp_apic_ids:    times MAX_CPUS db 0

align 64
smp_job_seq:     dq 0
smp_job_fn:      dq 0           ; 0=noop, 1=L1, 2=L2, 3=dH, 4=W2, 5=W1
smp_job_arena:   dq 0
smp_done_cnt:    dq 0

; --- BÚSQUEDA ACPI RSDP -> MADT ---
acpi_checksum:
    push rbx
    push rcx
    xor eax, eax
    xor rbx, rbx
.sum:
    mov bl, [rsi + rcx - 1]
    add eax, ebx
    dec rcx
    jnz .sum
    and eax, 0xFF
    pop rcx
    pop rbx
    ret

find_rsdp_range:
    ; RSI = inicio, RCX = longitud (múltiplo de 16). Devuelve RAX = puntero o 0
    push rbx
    push rcx
    push rsi
    mov rbx, 0x2052545020445352   ; "RSD PTR "
.scan:
    cmp rcx, 20                 ; v5.1: checksum de 20 no lee fuera
    jb .none
    cmp qword [rsi], rbx
    jne .next
    push rcx
    mov rcx, 20
    call acpi_checksum
    pop rcx
    test eax, eax
    jz .found
.next:
    add rsi, 16
    sub rcx, 16
    ja .scan
.none:
    xor rax, rax
    jmp .out
.found:
    mov rax, rsi
.out:
    pop rsi
    pop rcx
    pop rbx
    ret

smp_parse_madt:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8

    mov qword [smp_total_cpus], 0
    mov rax, [0x0518]
    test rax, rax
    jnz .got_rsdp
    movzx rsi, word [0x040E]
    shl rsi, 4
    cmp rsi, 0x80000
    jb .try_rom
    cmp rsi, 0xA0000
    jae .try_rom
    mov rcx, 1024
    call find_rsdp_range
    test rax, rax
    jnz .got_rsdp
.try_rom:
    mov rsi, 0xE0000
    mov rcx, 0x20000
    call find_rsdp_range
    test rax, rax
    jz .madt_fallback

.got_rsdp:
    mov rbx, rax
    mov r8, 0x1000000000        ; Límite mapeado 64 GiB
    cmp byte [rbx + 15], 2
    jb .use_rsdt
    mov ecx, [rbx + 20]         ; v5.1: checksum extendido RSDP v2
    cmp ecx, 36
    jb .use_rsdt
    cmp ecx, 4096
    ja .use_rsdt
    mov rsi, rbx
    call acpi_checksum
    test eax, eax
    jnz .use_rsdt
    mov rsi, [rbx + 24]         ; XSDT 64-bit
    test rsi, rsi
    jz .use_rsdt
    cmp rsi, r8
    jae .use_rsdt
    mov eax, [rsi + 4]
    cmp eax, 36
    jb .use_rsdt
    push rsi                    ; v5.1: checksum XSDT
    mov ecx, eax
    call acpi_checksum
    pop rsi
    test eax, eax
    jnz .use_rsdt
    mov eax, [rsi + 4]
    sub eax, 36
    shr eax, 3                  ; entradas de 8 bytes
    mov rcx, rax
    add rsi, 36
.xsdt_loop:
    test rcx, rcx
    jz .madt_fallback
    mov rdi, [rsi]
    test rdi, rdi
    jz .xsdt_next
    cmp rdi, r8
    jae .xsdt_next
    cmp dword [rdi], 0x43495041 ; "APIC"
    je .found_madt
.xsdt_next:
    add rsi, 8
    dec rcx
    jmp .xsdt_loop

.use_rsdt:
    mov esi, [rbx + 16]         ; RSDT 32-bit
    test esi, esi
    jz .madt_fallback
    mov eax, [rsi + 4]
    cmp eax, 36
    jb .madt_fallback
    push rsi                    ; v5.1: checksum RSDT
    mov ecx, eax
    call acpi_checksum
    pop rsi
    test eax, eax
    jnz .madt_fallback
    mov eax, [rsi + 4]
    sub eax, 36
    shr eax, 2                  ; entradas de 4 bytes
    mov rcx, rax
    add rsi, 36
.rsdt_loop:
    test rcx, rcx
    jz .madt_fallback
    mov edi, [rsi]
    test edi, edi
    jz .rsdt_next
    cmp dword [rdi], 0x43495041 ; "APIC"
    je .found_madt
.rsdt_next:
    add rsi, 4
    dec rcx
    jmp .rsdt_loop

.found_madt:
    mov ecx, [rdi + 4]          ; longitud total MADT
    cmp ecx, 44
    jb .madt_fallback
    cmp ecx, 0x100000
    ja .madt_fallback
    push rsi                    ; v5.1: checksum MADT
    push rcx
    mov rsi, rdi
    call acpi_checksum
    pop rcx
    pop rsi
    test eax, eax
    jnz .madt_fallback
    mov eax, [rdi + 36]
    test eax, eax
    jz .lapic_ok
    mov [lapic_base], rax
.lapic_ok:
    lea rsi, [rdi + 44]
    lea rdx, [rdi + rcx]        ; fin MADT
.madt_walk:
    lea rax, [rsi + 2]          ; v5.1: entrada truncada no se lee
    cmp rax, rdx
    ja .madt_done
    movzx eax, byte [rsi + 1]   ; longitud entrada
    cmp eax, 2
    jb .madt_done
    lea rcx, [rsi + rax]
    cmp rcx, rdx
    ja .madt_done
    mov bl, [rsi + 0]           ; tipo entrada
    cmp bl, 0
    je .ent_lapic
    cmp bl, 5
    je .ent_ovrd
    jmp .madt_next
.ent_lapic:
    cmp eax, 8
    jb .madt_next
    test dword [rsi + 4], 3     ; Enabled o Online Capable
    jz .madt_next
    mov rcx, [smp_total_cpus]
    cmp rcx, MAX_CPUS
    jae .madt_next
    mov bl, [rsi + 3]           ; APIC ID
    mov [smp_apic_ids + rcx], bl
    inc qword [smp_total_cpus]
    jmp .madt_next
.ent_ovrd:
    cmp eax, 12
    jb .madt_next
    mov rbx, [rsi + 4]
    test rbx, rbx
    jz .madt_next
    cmp rbx, r8
    jae .madt_next
    mov [lapic_base], rbx
.madt_next:
    add rsi, rax
    jmp .madt_walk

.madt_done:
    cmp qword [smp_total_cpus], 0
    ja .out
.madt_fallback:
    mov qword [smp_total_cpus], 1
    mov byte [smp_apic_ids], 0
.out:
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

io_delay_cycles:
    push rcx
.d:
    out 0x80, al
    dec rcx
    jnz .d
    pop rcx
    ret

smp_init:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9

    mov qword [smp_online_cpus], 1
    call smp_parse_madt

    ; Marcar página 2 MiB del LAPIC como sin caché (PWT|PCD = 0x18) y refrescar CR3
    mov rax, [lapic_base]
    shr rax, 21
    or qword [0x20000 + rax*8], 0x18
    mov rax, cr3
    mov cr3, rax

    ; Habilitar LAPIC del BSP y leer su APIC ID
    mov rdi, [lapic_base]
    mov eax, [rdi + 0xF0]
    or eax, 0x1FF
    mov [rdi + 0xF0], eax
    mov eax, [rdi + 0x20]
    shr eax, 24
    mov [bsp_apic_id], al

    cmp qword [smp_total_cpus], 1
    jbe .smp_done

    ; Copiar trampolín a dirección física 0x7000
    cld
    mov rsi, ap_trampoline_start
    mov rdi, TRAMP_ADDR
    mov rcx, ap_trampoline_end - ap_trampoline_start
    rep movsb
    mov rax, cr3                ; v5.1: cr3 real del BSP al trampolin
    mov [TRAMP(ap_cr3)], eax    ; (antes 0x10000 a mano en ap_pm32)

    ; Arrancar cada AP con INIT + SIPI + SIPI
    xor r8, r8
.boot_ap_loop:
    cmp r8, [smp_total_cpus]
    jae .smp_done
    movzx eax, byte [smp_apic_ids + r8]
    cmp al, [bsp_apic_id]
    je .next_ap
    cmp qword [smp_online_cpus], MAX_CPUS
    jae .smp_done

    ; v5.1: ACK por APIC ID (id+1): un AP tardio del anterior ya
    ; no da falso ACK al siguiente, y las esperas llevan io_delay
    ; (5000 pause eran microsegundos: SIPI #2 caia sobre un AP ya
    ; ejecutando el trampolin y lo arrancaba dos veces).
    mov word [ap_boot_ack], 0
    movzx r9d, al
    inc r9d                     ; ack esperado = id+1
    mov rdi, [lapic_base]
    shl eax, 24

    ; 1. INIT IPI
    call .ipi_wait_idle
    mov [rdi + 0x310], eax
    mov dword [rdi + 0x300], 0x00004500
    mov rcx, 10000              ; ~10 ms
    call io_delay_cycles

    ; 2. SIPI #1 -> vector 0x07 (0x7000)
    call .ipi_wait_idle
    mov [rdi + 0x310], eax
    mov dword [rdi + 0x300], 0x00004607
    mov rcx, 20000              ; ~20 ms con io_delay
.wait1:
    cmp word [ap_boot_ack], r9w
    je .next_ap
    out 0x80, al
    dec rcx
    jnz .wait1

    ; 3. SIPI #2 si aún no respondió
    call .ipi_wait_idle
    mov [rdi + 0x310], eax
    mov dword [rdi + 0x300], 0x00004607
    mov rcx, 100000             ; ~100 ms
.wait2:
    cmp word [ap_boot_ack], r9w
    je .next_ap
    out 0x80, al
    dec rcx
    jnz .wait2
    jmp .next_ap

; Espera Delivery Status (ICR bit12) libre antes de escribir ICR.
; RDI=lapic. Preserva rax/rcx.
.ipi_wait_idle:
    push rcx
    mov rcx, 1000000
.iwi:
    test dword [rdi + 0x300], 1 << 12
    jz .iwi_ok
    pause
    dec rcx
    jnz .iwi
.iwi_ok:
    pop rcx
    ret

.next_ap:
    inc r8
    jmp .boot_ap_loop

.smp_done:
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; --- DESPACHADOR SMP (BSP = core 0, APs = cores 1..N-1) ---
; Entrada: RAX = código de trabajo (smp_job_fn)
smp_dispatch:
    push rdi
    push rsi
    push rcx
    push r8                     ; v5.1: .wait_aps usa r8 de timeout y
                                ; chat_reply/train guardan ahi el
                                ; timestamp rdtsc: ciclos corruptos
    cmp byte [smp_force_ser], 1
    je .serial
    cmp qword [smp_online_cpus], 1
    jbe .serial
    cmp byte [smp_force_par], 1
    je .parallel
    mov rsi, [r15 + 0x20]       ; H actual vs umbral calibrado
    cmp rsi, [smp_min_h]
    jae .parallel
.serial:
    mov byte [smp_serial_active], 1
    xor rdi, rdi
    mov rsi, rax
    call smp_exec_slice
    mov byte [smp_serial_active], 0
    pop r8
    pop rcx
    pop rsi
    pop rdi
    ret
.parallel:
    mov rcx, [smp_online_cpus]  ; snapshot ANTES de publicar (bug1)
    dec rcx
    push rcx
    mov [smp_job_arena], r15
    mov [smp_job_fn], rax
    mov qword [smp_done_cnt], 0
    mfence
    lock inc qword [smp_job_seq]

    xor rdi, rdi                ; BSP ejecuta slice 0 en paralelo
    mov rsi, rax
    call smp_exec_slice

    pop rcx
    mov r8, 0x40000000          ; timeout: AP muerto no cuelga al BSP
.wait_aps:
    cmp [smp_done_cnt], rcx
    jae .aps_ok                 ; >= tolera AP tardio (bug1)
    pause
    dec r8
    jnz .wait_aps
    ; v5.1: timeout no basta con bajar a serie: un AP rezagado
    ; seguiria escribiendo su slice sobre el trabajo siguiente.
    ; INIT a todos los APs (paran en wait-for-SIPI) y luego serie.
    push rax
    push rbx
    push rdx
    mov rbx, [lapic_base]
    xor rcx, rcx
.kill_aps:
    cmp rcx, [smp_total_cpus]
    jae .killed
    movzx eax, byte [smp_apic_ids + rcx]
    cmp al, [bsp_apic_id]
    je .kill_next
    shl eax, 24
    mov [rbx + 0x310], eax
    mov dword [rbx + 0x300], 0x00004500
    mov rdx, 100000
.kill_wait:
    test dword [rbx + 0x300], 1 << 12
    jz .kill_next
    pause
    dec rdx
    jnz .kill_wait
.kill_next:
    inc rcx
    jmp .kill_aps
.killed:
    pop rdx
    pop rbx
    pop rax
    mov qword [smp_online_cpus], 1 ; caido: serie desde ahora
    ; v5.1b: el trabajo actual quedaba a medias (BSP solo hizo
    ; slice 0). Con online=1, smp_calc_range da el rango entero
    ; al slice 0: relanzar en serie. En jobs aditivos (W1/W2)
    ; un slice ya hecho se aplica dos veces: paso doble acotado
    ; y con clamp, mejor que slices sin ejecutar en un camino
    ; que ya es catastrofe (AP muerto + INIT a todos).
    xor edi, edi
    mov rsi, rax
    call smp_exec_slice
.aps_ok:
    mfence
    pop r8
    pop rcx
    pop rsi
    pop rdi
    ret

; smp_exec_slice implementado en kernel/chat_core.asm

; v6 piel paso1 (kernel, antes hw_probe/smp_init): CPUID NX + NXE BSP
piel_detect_nx:
    push rax
    push rbx
    push rcx
    push rdx
    mov byte [ia_nx_active], 0
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000001
    jb .out
    mov eax, 0x80000001
    cpuid
    test edx, 1 << 20
    jz .out
    mov ecx, 0xC0000080
    rdmsr
    or eax, 1 << 11
    wrmsr
    mov byte [ia_nx_active], 1
.out:
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; --- ENTRADA 64-BIT DE CADA NÚCLEO SECUNDARIO (AP) ---
ap_long_entry:
    mov rax, cr0
    and ax, 0xFFFB
    or ax, 0x0002
    mov cr0, rax
    mov rax, cr4
    or ax, (3 << 9)
    mov cr4, rax

    cmp byte [ia_avx2_active], 1
    jne .no_ap_avx2
    mov rax, cr4
    or rax, 1 << 18
    mov cr4, rax
    xor ecx, ecx
    xgetbv
    or eax, 7
    xsetbv
.no_ap_avx2:
    cmp byte [ia_nx_active], 1  ; v6: NXE en cada AP antes de NX=1
    jne .no_ap_nx
    mov ecx, 0xC0000080
    rdmsr
    or eax, 1 << 11
    wrmsr
.no_ap_nx:
    lidt [idt_ptr]

    ; v5.1: si este AP ya arranco (SIPI duplicado), no incrementar
    ; online ni pisar stacks otra vez: quedarse parado.
    mov rdi, [lapic_base]
    mov eax, [rdi + 0x20]
    shr eax, 24                 ; mi APIC ID
    cmp byte [ap_booted + rax], 0
    jne .ap_park
    mov byte [ap_booted + rax], 1
    inc eax
    mov r14d, eax               ; ack = id+1 (word: 255->256)

    mov eax, 1
    lock xadd qword [smp_online_cpus], rax
    mov r12, rax                ; R12 = mi cpu_id (1..15)
    mov rsp, rax
    shl rsp, 11                 ; * 2 KiB (slice usa <200 B)
    add rsp, 0x72800            ; v5.1: stacks AP 0x72800..0x7A000,
                                ; bajo un EBDA en 0x80000 (antes
                                ; 4 KiB llegaban a 0x81800 y lo pisaban)

    xor r13, r13                ; R13 = último smp_job_seq ejecutado
    mfence
    mov [ap_boot_ack], r14w
    xor r14, r14                ; v6: TLB AP aun sin vaciar tras piel
    jmp .worker_loop
.ap_park:
    cli
    hlt
    jmp .ap_park

.worker_loop:
    mov rax, [smp_job_seq]
    cmp rax, r13
    jne .got_job
    pause
    jmp .worker_loop
.got_job:
    mov r13, rax
    cmp byte [piel_sealed], 1   ; v6: vaciar TLB AP (PDE0 2MiB->PT0)
    jne .job_go
    test r14, r14
    jnz .job_go
    mov r14, 1
    mov rax, cr3
    mov cr3, rax
.job_go:
    mov r15, [smp_job_arena]
    mov rdi, r12
    mov rsi, [smp_job_fn]
    call smp_exec_slice
    mfence
    lock inc qword [smp_done_cnt]
    jmp .worker_loop

; --- TRAMPOLÍN COPIADO A 0x7000 (16-bit -> 32-bit -> 64-bit) ---
align 16
ap_trampoline_start:
[BITS 16]
    cli
    cld
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    lgdt [TRAMP(tramp_gdt_ptr)]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp dword 0x08:TRAMP(ap_pm32)

[BITS 32]
ap_pm32:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov eax, cr4
    or eax, 1 << 5
    mov cr4, eax
    mov eax, [TRAMP(ap_cr3)]    ; v5.1: cr3 copiado del BSP
    mov cr3, eax
    mov ecx, 0xC0000080
    rdmsr
    or eax, 1 << 8
    wrmsr
    mov eax, cr0
    or eax, 1 << 31
    mov cr0, eax
    jmp 0x18:TRAMP(ap_long64)

[BITS 64]
ap_long64:
    mov ax, 0x20
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rax, ap_long_entry
    jmp rax

align 8
tramp_gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
    dq 0x00AF9A000000FFFF
    dq 0x00CF92000000FFFF
tramp_gdt_ptr:
    dw 39
    dd TRAMP(tramp_gdt)
ap_cr3: dd 0x10000              ; parcheado por smp_init
ap_trampoline_end:
