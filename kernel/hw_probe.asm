[BITS 64]

ARENA_MIN_BYTES equ 0x430000 + 0x1BA00 ; reserva DMA + layout H=64 (bug2)

ia_ram_total_mb:  dq 0
ia_arena_base:    dq 0
ia_arena_bytes:   dq 0
ia_simd_flags:    dq 0
ia_probe_ok:      db 0
ia_avx2_active:   db 0
cpu_brand:        times 49 db 0

hw_probe_all:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi                    ; v5.1: cpu_brand lo pisa
    push r8
    push r9
    push r10
    push r12
    push r13
    push r14
    push r15

    mov byte [ia_probe_ok], 0
    mov qword [ia_simd_flags], 0 ; v5.1: no heredar bits

    mov byte [vga_attr], 0x0B
    mov rsi, str_cpu_hdr
    call vga_print
    mov byte [vga_attr], 0x0F

    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000004
    jb .no_brand
    mov rdi, cpu_brand
    mov eax, 0x80000002
    cpuid
    mov [rdi+0], eax
    mov [rdi+4], ebx
    mov [rdi+8], ecx
    mov [rdi+12], edx
    mov eax, 0x80000003
    cpuid
    mov [rdi+16], eax
    mov [rdi+20], ebx
    mov [rdi+24], ecx
    mov [rdi+28], edx
    mov eax, 0x80000004
    cpuid
    mov [rdi+32], eax
    mov [rdi+36], ebx
    mov [rdi+40], ecx
    mov [rdi+44], edx

    mov rsi, cpu_brand
.trim_sp:
    cmp byte [rsi], ' '
    jne .print_brand
    inc rsi
    jmp .trim_sp
.print_brand:
    call vga_print
    jmp .check_simd
.no_brand:
    mov rsi, str_unknown_cpu
    call vga_print

.check_simd:
    mov al, 10
    call vga_putchar
    mov byte [vga_attr], 0x07
    mov rsi, str_simd_hdr
    call vga_print
    mov byte [vga_attr], 0x0A

    mov eax, 1
    cpuid
    test edx, 1 << 26
    jz .chk_avx
    or qword [ia_simd_flags], 1
    mov rsi, str_sse2
    call vga_print
.chk_avx:
    test ecx, 1 << 28
    jz .chk_fma
    or qword [ia_simd_flags], 2
    mov rsi, str_avx
    call vga_print
.chk_fma:
    test ecx, 1 << 12
    jz .chk_avx2
    or qword [ia_simd_flags], 8
    mov rsi, str_fma
    call vga_print
.chk_avx2:
    xor eax, eax
    cpuid
    cmp eax, 7
    jb .simd_done
    mov eax, 7
    xor ecx, ecx
    cpuid
    test ebx, 1 << 5
    jz .simd_done
    or qword [ia_simd_flags], 4
    mov eax, 1
    cpuid
    test ecx, 1 << 26           ; XSAVE?
    jz .avx2_ro
    test ecx, 1 << 28           ; AVX?
    jz .avx2_ro
    mov rax, cr4
    or rax, 1 << 18             ; CR4.OSXSAVE
    mov cr4, rax
    xor ecx, ecx
    xgetbv
    or eax, 7                   ; x87 + SSE + AVX YMM
    xsetbv
    mov byte [ia_avx2_active], 1
    mov rsi, str_avx2_on
    call vga_print
    jmp .simd_done
.avx2_ro:
    mov rsi, str_avx2
    call vga_print
.simd_done:
    mov al, 10
    call vga_putchar

    ; Normalizar E820 antes de elegir la Arena Tensorial
    call e820_normalize

    xor r12, r12                ; Total RAM usable normalizada
    xor r13, r13                ; Mayor longitud bajo el techo
    xor r14, r14                ; Base correspondiente
    mov r8, 0x1000000000        ; Techo 64 GiB
    mov r9, 0x200000            ; Suelo 2 MiB (v6.1a: overlay2 en 1 MiB)

    mov rcx, [e820_norm_cnt]
    mov rsi, e820_norm
    test rcx, rcx
    jz .ram_done
.norm_scan:
    mov rbx, [rsi + 0]          ; base
    mov rax, [rsi + 8]          ; end
    sub rax, rbx                ; length = end - base
    add r12, rax

    cmp rbx, r9
    jae .chk_top
    add rbx, rax                ; end = base + len
    cmp rbx, r9
    jbe .next_norm
    mov rax, rbx
    sub rax, r9                 ; recortar por encima de 2 MiB
    mov rbx, r9
.chk_top:
    cmp rbx, r8
    jae .next_norm

    mov r10, r8
    sub r10, rbx
    cmp rax, r10
    jbe .len_ok
    mov rax, r10
.len_ok:
    cmp rax, r13
    jbe .next_norm
    mov r13, rax
    mov r14, rbx
.next_norm:
    add rsi, 16
    dec rcx
    jnz .norm_scan
.ram_done:
    mov rax, r12
    shr rax, 20
    mov [ia_ram_total_mb], rax

    test r14, r14
    jz .arena_fail
    mov rax, r14
    add rax, 63
    and rax, ~63
    mov r10, rax
    sub r10, r14
    cmp r13, r10
    jbe .arena_fail
    sub r13, r10
    mov r14, rax
    cmp r13, ARENA_MIN_BYTES
    jb .arena_fail

    mov [ia_arena_base], r14
    mov [ia_arena_bytes], r13
    mov byte [ia_probe_ok], 1

    mov byte [vga_attr], 0x0B
    mov rsi, str_ram_hdr
    call vga_print
    mov byte [vga_attr], 0x0F
    mov rax, [ia_ram_total_mb]
    call vga_print_dec
    mov rsi, str_ram_mid
    call vga_print
    mov rax, [ia_arena_bytes]
    shr rax, 20
    call vga_print_dec
    mov rsi, str_ram_end
    call vga_print

    mov byte [vga_attr], 0x07
    mov rsi, str_boot_if
    call vga_print
    mov rsi, 0x0510
    mov rcx, 8
.if_loop:
    lodsb
    call vga_putchar
    dec rcx
    jnz .if_loop
    mov al, 10
    call vga_putchar
    jmp .scan_pci

.arena_fail:
    mov qword [ia_arena_base], 0
    mov qword [ia_arena_bytes], 0
    mov byte [ia_probe_ok], 0
    mov byte [vga_attr], 0x0C
    mov rsi, str_arena_err
    call vga_print
    jmp .probe_exit

.scan_pci:
    call smp_init
    mov byte [vga_attr], 0x0B
    mov rsi, str_smp_hdr
    call vga_print
    mov byte [vga_attr], 0x0A
    mov rax, [smp_online_cpus]
    call vga_print_dec
    mov al, '/'
    call vga_putchar
    mov rax, [smp_total_cpus]
    call vga_print_dec
    mov rsi, str_smp_end
    call vga_print
    mov byte [vga_attr], 0x0B
    mov rsi, str_pci_hdr
    call vga_print

    xor r12, r12
.pci_bus:
    xor r13, r13
.pci_dev:
    xor r14, r14
    mov r15, 1
.pci_func:
    xor ecx, ecx
    call pci_read32
    cmp ax, 0xFFFF
    je .pci_skip_dev

    test r14, r14
    jnz .pci_read_class
    mov ecx, 0x0C
    call pci_read32
    shr eax, 16
    test al, 0x80
    jz .pci_read_class
    mov r15, 8

.pci_read_class:
    mov ecx, 0x08
    call pci_read32
    mov ebx, eax
    shr ebx, 24
    mov ecx, eax
    shr ecx, 16

    cmp bl, 0x01
    je .found_storage
    cmp bl, 0x0C
    je .chk_usb
    cmp bl, 0x03
    je .found_gpu
    cmp bl, 0x02
    je .found_net
    jmp .pci_next_func

.found_storage:
    mov byte [vga_attr], 0x0E
    cmp cl, 0x08
    je .st_nvme
    cmp cl, 0x06
    je .st_sata
    mov rsi, str_pci_ide
    call vga_print
    jmp .pci_next_func
.st_nvme:
    mov rsi, str_pci_nvme
    call vga_print
    jmp .pci_next_func
.st_sata:
    mov rsi, str_pci_sata
    call vga_print
    jmp .pci_next_func

.chk_usb:
    cmp cl, 0x03
    jne .pci_next_func
    mov byte [vga_attr], 0x0A
    mov rsi, str_pci_usb
    call vga_print
    jmp .pci_next_func

.found_gpu:
    mov byte [vga_attr], 0x07
    mov rsi, str_pci_gpu
    call vga_print
    jmp .pci_next_func

.found_net:
    mov byte [vga_attr], 0x07
    mov rsi, str_pci_net
    call vga_print
    jmp .pci_next_func

.pci_skip_dev:
    test r14, r14
    jz .pci_next_dev
.pci_next_func:
    inc r14
    cmp r14, r15
    jb .pci_func
.pci_next_dev:
    inc r13
    cmp r13, 32
    jb .pci_dev
    inc r12
    cmp r12, 256
    jb .pci_bus

.probe_exit:
    pop r15
    pop r14
    pop r13
    pop r12
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

pci_read32:
    mov eax, 0x80000000
    mov ebx, r12d
    shl ebx, 16
    or eax, ebx
    mov ebx, r13d
    shl ebx, 11
    or eax, ebx
    mov ebx, r14d
    shl ebx, 8
    or eax, ebx
    and ecx, 0xFC
    or eax, ecx
    mov dx, 0xCF8
    out dx, eax
    mov dx, 0xCFC
    in eax, dx
    ret

str_cpu_hdr:     db "CPU: ", 0
str_unknown_cpu: db "x86_64 Compatible", 0
str_simd_hdr:    db "Vectoriales: ", 0
str_sse2:        db "[SSE2] ", 0
str_avx:         db "[AVX] ", 0
str_fma:         db "[FMA] ", 0
str_avx2:        db "[AVX2] ", 0
str_avx2_on:     db "[AVX2-ON] ", 0
str_ram_hdr:     db "RAM: ", 0
str_ram_mid:     db " MiB Arena: ", 0
str_ram_end:     db " MiB", 10, 0
str_boot_if:     db "Arranque: ", 0
str_arena_err:   db 10, "[ERROR] Sin Arena E820.", 10, 0
str_pci_hdr:     db 10, "Dispositivos:", 10, 0
str_pci_nvme:    db "  [DISK] NVMe -> PROTEGIDO", 10, 0
str_pci_sata:    db "  [DISK] SATA/AHCI -> PROTEGIDO", 10, 0
str_pci_ide:     db "  [DISK] IDE/ATA -> PROTEGIDO", 10, 0
str_pci_usb:     db "  [USB ] USB -> ACTIVO", 10, 0
str_pci_gpu:     db "  [GPU ] Grafico -> DETECTADO", 10, 0
str_pci_net:     db "  [NET ] Red -> DETECTADA", 10, 0

str_smp_hdr: db "Nucleos SMP: ", 0
str_smp_end: db " [MADT]", 10, 0
