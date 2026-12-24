[BITS 16]
[ORG 0x8000]

stage2_start:
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov dword [0x0500], 0
    mov dword [0x0504], 0
    mov byte [0x0509], 0
    mov dword [0x0518], 0
    mov dword [0x051C], 0

    mov dword [0x0510], 0x4147454C  ; "LEGA"
    mov dword [0x0514], 0x20205943  ; "CY  "
    mov word [0x0900], 66
    mov dl, [0x0508]
    mov si, 0x0900
    mov ah, 0x48
    int 0x13
    jc .edd_done
    cmp word [0x0900], 66
    jb .edd_done
    mov eax, [0x0928]
    mov [0x0510], eax
    mov eax, [0x092C]
    mov [0x0514], eax
.edd_done:

    mov ax, 0x1800              ; tabla cruda en 0x18000 (v5.1)
    mov es, ax
    xor di, di
    xor ebx, ebx
    xor bp, bp
.e820_loop:
    mov eax, 0xE820
    mov edx, 0x534D4150
    mov ecx, 24
    mov dword [es:di + 20], 1
    int 0x15
    jc .e820_done
    cmp eax, 0x534D4150
    jne .e820_done
    test byte [es:di + 20], 1
    jz .e820_skip
    mov eax, [es:di + 8]
    or eax, [es:di + 12]
    jz .e820_skip
    inc bp
    add di, 24
    cmp bp, 256
    jae .e820_done
.e820_skip:
    test ebx, ebx
    jz .e820_done
    jmp .e820_loop
.e820_done:
    mov [0x0500], bp
    xor ax, ax
    mov es, ax

    ; v5.1: sin Long Mode no hay iaOS; parar limpio en vez de
    ; ejecutar 64-bit en una CPU de 32 (CPUID + 80000001h:EDX29).
    pushfd
    pop eax
    mov ecx, eax
    xor eax, 0x200000
    push eax
    popfd
    pushfd
    pop eax
    xor eax, ecx
    jz .no_long
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000001
    jb .no_long
    mov eax, 0x80000001
    cpuid
    test edx, 1 << 29
    jnz .long_ok
.no_long:
    mov ax, 0xB800
    mov es, ax
    mov word [es:0], 0x4F45     ; 'E' rojo: CPU sin 64-bit
    cli
.no_long_hlt:
    hlt
    jmp .no_long_hlt
.long_ok:

    mov ax, 0x2401
    int 0x15
    cli
    in al, 0x92
    test al, 2
    jnz .a20_ok
    or al, 2
    and al, 0xFE
    out 0x92, al
.a20_ok:
    lgdt [gdt_ptr]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    jmp 0x08:pm32_start

[BITS 32]
pm32_start:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x7C00

    ; Paginación identidad 64 GiB (2 MiB pages): PML4=0x10000, PDPT=0x11000, 64x PD=0x20000..0x5FFFF
    cld
    mov edi, 0x10000
    xor eax, eax
    mov ecx, 2048
    rep stosd
    mov edi, 0x20000
    mov ecx, 65536
    rep stosd

    mov dword [0x10000], 0x11003
    mov edi, 0x11000
    mov eax, 0x00020003
    mov ecx, 64
.map_pdpt:
    mov [edi], eax
    add eax, 0x1000
    add edi, 8
    dec ecx
    jnz .map_pdpt

    mov edi, 0x20000
    mov eax, 0x00000083
    xor edx, edx
    mov ecx, 32768
.map_64gb:
    mov [edi], eax
    mov [edi + 4], edx
    add eax, 0x200000
    adc edx, 0
    add edi, 8
    dec ecx
    jnz .map_64gb

    mov eax, cr4
    or eax, 1 << 5
    mov cr4, eax
    mov eax, 0x10000
    mov cr3, eax
    mov ecx, 0xC0000080
    rdmsr
    or eax, 1 << 8
    wrmsr
    mov eax, cr0
    or eax, 1 << 31
    mov cr0, eax

    jmp 0x18:long_mode_entry

[BITS 64]
long_mode_entry:
    mov ax, 0x20
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rsp, 0x80000            ; v5.1: bajo EBDA (APs acaban 0x7A000)

    mov rax, cr0
    and ax, 0xFFFB
    or ax, 0x0002
    mov cr0, rax
    mov rax, cr4
    or ax, (3 << 9)
    mov cr4, rax

    jmp iaos_main

align 8
gdt_start:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
    dq 0x00AF9A000000FFFF
    dq 0x00CF92000000FFFF
gdt_end:
gdt_ptr:
    dw gdt_end - gdt_start - 1
    dd gdt_start
