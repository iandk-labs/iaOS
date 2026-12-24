; boot/uefi_boot.asm - Cargador PE32+ UEFI (BOOTX64.EFI) puro en NASM
; v3.6-carne: curado para hardware real (AMI, 2026-12-16).
;  - Prints ConOut con SAFE_HEX: pila alineada a 16B en toda llamada a
;    firmware (la diag moria en con_hex64 por rsp desalineado; OVMF
;    perdonaba, AMI no). Auditadas: SetWatchdogTimer, LocateProtocol,
;    GetMemoryMap, ExitBootServices, OutputString.
;  - FB GOP >= 64 GiB (AMI real: 0x4000000000): se mapea identidad la
;    ventana de 1 GiB que lo contiene (PDPT 0x16000 si PML4>0, PD
;    0x17000); uefi_fb_base queda coherente (fisica = virtual).
%ifndef FB_MAP_MIN
%define FB_MAP_MIN 0x1000000000
%endif
[BITS 64]
[DEFAULT REL]
[ORG 0]

; === CABECERA DOS + PE32+ ===
dos_hdr:
    db 'M', 'Z'
    times 58 db 0
    dd pe_hdr - dos_hdr

pe_hdr:
    db 'P', 'E', 0, 0
    dw 0x8664                   ; AMD64
    dw 1                        ; NumberOfSections
    dd 0, 0, 0
    dw opt_end - opt_hdr
    dw 0x022E                   ; Executable, LargeAddressAware

opt_hdr:
    dw 0x020B                   ; PE32+
    db 1, 0
    dd sect_aligned_sz          ; SizeOfCode
    dd 0, 0
    dd 0x1000                   ; AddressOfEntryPoint
    dd 0x1000                   ; BaseOfCode
    dq 0x00400000               ; ImageBase
    dd 0x1000                   ; SectionAlignment
    dd 0x1000                   ; FileAlignment
    dw 0, 0, 0, 0, 0, 0
    dd 0
    dd 0x1000 + sect_aligned_sz ; SizeOfImage
    dd 0x1000                   ; SizeOfHeaders
    dd 0
    dw 10                       ; Subsystem: EFI_APPLICATION
    dw 0
    dq 0x10000, 0x1000, 0x10000, 0x1000
    dd 0
    dd 16                       ; NumberOfRvaAndSizes
    times 32 dd 0
opt_end:

    db '.text', 0, 0, 0
    dd sect_end - sect_start
    dd 0x1000
    dd sect_aligned_sz
    dd 0x1000
    dd 0, 0
    dw 0, 0
    dd 0xE0000020               ; CODE | EXECUTE | READ | WRITE

times 0x1000 - ($ - $$) db 0

; === SECCIÓN .text (RVA = 0x1000) ===
sect_start:

efi_main:
    sub rsp, 56                 ; Alineado a 16B + 32B shadow + espacio 5o argumento
    mov [efi_img_handle], rcx
    mov [efi_sys_tbl], rdx
    mov rax, [rdx + 0x60]       ; SystemTable->BootServices
    mov [efi_boot_srv], rax

    ; Desactivar Watchdog Timer de UEFI
    mov rbx, rax
    xor rcx, rcx
    xor rdx, rdx
    xor r8, r8
    xor r9, r9
    call [rbx + 0x100]

    lea rsi, [dstr_banner]
    call con_print

    ; v5.1: la copia a 0x8000/0x60000 y las tablas 0x10000..0x5FFFF
    ; pisan todo bajo 0x70000, y tras mov cr3 el fetch debe caer en
    ; la identidad de 64 GiB. Si el firmware nos cargo fuera de
    ; [0x70000, 64GiB), parar antes de destruirnos a nosotros mismos.
    lea rax, [rel efi_main]   ; direccion de carga aprox
    cmp rax, 0x70000
    jb carne_halt
    mov rcx, 0x1000000000
    cmp rax, rcx
    jae carne_halt
    ; la imagen (con ov2 embebido) no puede solapar el destino
    ; 0x100000..0x1FFFFF ni las tablas: o acaba <=0x100000 o empieza
    ; >=0x200000. Fin aprox = efi_main + sect_aligned_sz.
    lea rcx, [rax + sect_aligned_sz]
    cmp rcx, 0x100000
    jbe .load_ok
    cmp rax, 0x200000
    jae .load_ok
    jmp carne_halt
.load_ok:

    ; 1. Localizar Protocolo GOP para framebuffer lineal
    mov rbx, [efi_boot_srv]
    lea rcx, [gop_guid]
    xor rdx, rdx
    lea r8, [gop_ptr]
    call [rbx + 0x140]          ; LocateProtocol
    test rax, rax
    jnz .gop_fail
    mov rsi, [gop_ptr]
    test rsi, rsi
    jz .gop_fail
    mov rsi, [rsi + 0x18]       ; GOP->Mode
    test rsi, rsi
    jz .gop_fail
    mov rax, [rsi + 0x18]       ; FrameBufferBase
    mov [uefi_fb_base], rax
    mov rdi, [rsi + 0x08]       ; Mode->Info
    test rdi, rdi
    jz .gop_fail
    mov eax, [rdi + 0x20]       ; PixelsPerScanLine
    mov [uefi_fb_ppsl], eax
    mov eax, [rdi + 0x04]       ; Width
    mov [uefi_fb_w], eax
    mov eax, [rdi + 0x08]       ; Height
    mov [uefi_fb_h], eax
    mov eax, [rdi + 0x0C]       ; PixelFormat
    mov [uefi_fb_fmt], eax
    lea rsi, [dstr_fb]
    call con_print
    mov rax, [uefi_fb_base]
    call con_hex64
    lea rsi, [dstr_w]
    call con_print
    mov eax, [uefi_fb_w]
    call con_hex64
    lea rsi, [dstr_h]
    call con_print
    mov eax, [uefi_fb_h]
    call con_hex64
    lea rsi, [dstr_fmt]
    call con_print
    mov eax, [uefi_fb_fmt]
    call con_hex64
    lea rsi, [dstr_nl]
    call con_print
    cmp qword [uefi_fb_base], 0
    je .gop_fail
    cmp dword [uefi_fb_fmt], 3  ; PixelBltOnly: sin FB lineal
    je .gop_fail
    cmp dword [uefi_fb_ppsl], 0
    je .gop_fail
    cmp dword [uefi_fb_w], 0
    je .gop_fail
    cmp dword [uefi_fb_h], 0
    je .gop_fail
    jmp .find_acpi
.gop_fail:
    lea rsi, [dstr_gopfail]
    call con_print
    jmp carne_halt

    ; 2. Buscar ACPI RSDP en SystemTable->ConfigurationTable
.find_acpi:
    mov rsi, [efi_sys_tbl]
    mov rcx, [rsi + 0x68]       ; NumberOfTableEntries
    mov rdx, [rsi + 0x70]       ; ConfigurationTable
    test rcx, rcx
    jz .print_rsdp
.cfg_loop:
    mov rax, [rdx + 0]
    mov r8, [rdx + 8]
    cmp rax, [acpi20_guid + 0]
    jne .chk_acpi1
    cmp r8, [acpi20_guid + 8]
    jne .chk_acpi1
    mov rax, [rdx + 16]
    mov [uefi_rsdp], rax
    jmp .print_rsdp
.chk_acpi1:
    cmp rax, [acpi10_guid + 0]
    jne .cfg_next
    cmp r8, [acpi10_guid + 8]
    jne .cfg_next
    cmp qword [uefi_rsdp], 0
    jne .cfg_next
    mov rax, [rdx + 16]
    mov [uefi_rsdp], rax
.cfg_next:
    add rdx, 24
    dec rcx
    jnz .cfg_loop

.print_rsdp:
    lea rsi, [dstr_rsdp]
    call con_print
    mov rax, [uefi_rsdp]
    call con_hex64
    lea rsi, [dstr_nl]
    call con_print

    ; 3. GetMemoryMap + ExitBootServices con reintento acotado
.get_mmap:
    mov rbx, [efi_boot_srv]
    mov qword [mmap_size], 65536
    lea rcx, [mmap_size]
    lea rdx, [mmap_buf]
    lea r8, [mmap_key]
    lea r9, [mmap_desc_sz]
    lea rax, [mmap_desc_ver]
    mov [rsp + 32], rax
    call [rbx + 0x38]           ; GetMemoryMap
    test rax, rax
    jnz .mmap_fail
    cmp qword [mmap_size], 65536
    ja .mmap_fail

    mov rcx, [efi_img_handle]
    mov rdx, [mmap_key]
    call [rbx + 0xE8]           ; ExitBootServices
    test rax, rax
    jz .ebs_ok
    inc qword [ebs_tries]
    cmp qword [ebs_tries], 8
    jae .ebs_fail
    jmp .get_mmap
.mmap_fail:
    lea rsi, [dstr_mmapfail]
    call con_print
    mov rax, [mmap_size]
    call con_hex64
    lea rsi, [dstr_nl]
    call con_print
    jmp carne_halt
.ebs_fail:
    lea rsi, [dstr_ebsfail]
    call con_print
    jmp carne_halt
.ebs_ok:

    ; === RING 0 PURO TRAS EXITBOOTSERVICES ===
    cli
    cld

    ; Copiar kernel64_uefi.bin (32 KiB) a 0x8000
    lea rsi, [embedded_kernel]
    mov rdi, 0x8000
    mov rcx, 4096
    rep movsq

    ; Copiar overlay (64 KiB) a 0x60000
    lea rsi, [embedded_net]
    mov rdi, 0x60000
    mov rcx, 8192
    rep movsq

    ; copiar overlay2 (1 MiB) a 0x100000
    lea rsi, [embedded_ov2]
    mov rdi, 0x100000
    mov rcx, 131072
    rep movsq

    ; Rellenar telemetría estándar iaOS (0x0500..0x0917)
    mov byte [0x0508], 0x80
    mov byte [0x0509], 1        ; Modo UEFI GOP
    mov dword [0x0510], 0x49464555 ; "UEFI"
    mov dword [0x0514], 0x504F472D ; "-GOP"
    mov rax, [uefi_rsdp]
    mov [0x0518], rax

    mov rax, [uefi_fb_base]
    mov [0x0900], rax
    mov eax, [uefi_fb_ppsl]
    mov [0x0908], eax
    mov eax, [uefi_fb_w]
    mov [0x090C], eax
    mov eax, [uefi_fb_h]
    mov [0x0910], eax
    mov eax, [uefi_fb_fmt]
    mov [0x0914], eax

    ; Convertir MemoryMap UEFI a tabla E820 en 0x18000 (v5.1: 256
    ; entradas; en 0x0520 solo cabian 40 antes de pisar 0x0900 y en
    ; PCs AMI/Dell/HP con 60-150 descriptores se perdian regiones)
    xor r8, r8                  ; e820_count
    lea rsi, [mmap_buf]
    mov r9, [mmap_size]
    add r9, rsi                 ; fin del buffer
    mov r10, [mmap_desc_sz]
    cmp r10, 32                 ; v5.1: desc_sz 0 = bucle infinito;
    jb .mm_done                 ; <32 no cabe ni un descriptor
.mm_loop:
    lea rax, [rsi + 32]
    cmp rax, r9
    ja .mm_done
    mov eax, [rsi + 0]          ; EFI Type
    mov edx, 2                  ; Por defecto Reserved
    cmp eax, 3                  ; BootServicesCode
    je .is_usable
    cmp eax, 4                  ; BootServicesData
    je .is_usable
    cmp eax, 7                  ; ConventionalMemory
    jne .type_ok
.is_usable:
    mov edx, 1
.type_ok:
    mov rbx, [rsi + 8]          ; PhysicalStart
    mov rcx, [rsi + 24]         ; NumberOfPages
    shl rcx, 12                 ; * 4096
    test rcx, rcx
    jz .mm_next

    ; ¿Contiguo y mismo tipo que la entrada previa?
    test r8, r8
    jz .new_ent
    imul r11, r8, 24
    lea rdi, [0x18000 + r11 - 24]
    cmp dword [rdi + 16], edx
    jne .new_ent
    mov rax, [rdi + 0]
    add rax, [rdi + 8]
    cmp rax, rbx
    jne .new_ent
    add [rdi + 8], rcx
    jmp .mm_next

.new_ent:
    cmp r8, 256
    jae .mm_next
    imul r11, r8, 24
    lea rdi, [0x18000 + r11]
    mov [rdi + 0], rbx
    mov [rdi + 8], rcx
    mov [rdi + 16], edx
    mov dword [rdi + 20], 1
    inc r8
.mm_next:
    add rsi, r10
    jmp .mm_loop
.mm_done:
    mov [0x0500], r8

    ; Construir GDT propia y Paginación Identidad 64 GiB (0x10000 / 0x20000..0x5FFFF)
    ; [Variante Muse C1c] Relocalizar base GDT en runtime: con ORG 0, el
    ; `dq uefi_gdt` guardado es solo el offset en el archivo, no la
    ; dirección de carga. DEFAULT REL => lea/mov son RIP-relative.
    ; rax está libre aquí (se pone a cero justo después para rep stosq).
    lea rax, [uefi_gdt]
    mov [uefi_gdt_ptr + 2], rax
    lgdt [uefi_gdt_ptr]

    mov rdi, 0x10000
    xor rax, rax
    mov rcx, 1024
    rep stosq
    mov rdi, 0x20000
    mov rcx, 32768
    rep stosq

    mov dword [0x10000], 0x11003
    mov rdi, 0x11000
    mov eax, 0x00020003
    mov rcx, 64
.u_pdpt:
    mov [rdi], eax
    add eax, 0x1000
    add rdi, 8
    dec rcx
    jnz .u_pdpt

    mov rdi, 0x20000
    mov rax, 0x00000083
    mov rcx, 32768
.u_64gb:
    mov [rdi], rax
    add rax, 0x200000
    add rdi, 8
    dec rcx
    jnz .u_64gb

    ; FB GOP >= 64 GiB: fuera de la identidad construida. Mapear
    ; identidad la ventana de 1 GiB que contiene el FB (PD en 0x17000;
    ; PDPT existente 0x11000 si PML4[0], o nuevo en 0x16000 si el FB
    ; vive por encima de 512 GiB). uefi_fb_base no cambia: fisica =
    ; virtual, coherente para el kernel ([0x0900]).
    mov rax, [uefi_fb_base]
    mov rcx, FB_MAP_MIN
    cmp rax, rcx
    jae .fb_high
    ; v5.1: FB < 64 GiB tambien sin cache (PWT|PCD en sus PDE de
    ; 2 MiB): cacheable puede ir lento o con artefactos en carne.
    mov eax, [uefi_fb_ppsl]
    mov ecx, [uefi_fb_h]
    imul rax, rcx
    shl rax, 2                  ; bytes FB aprox (4 B/px)
    add rax, [uefi_fb_base]
    dec rax
    shr rax, 21
    lea rdi, [0x20000 + rax*8]  ; ultima PDE
    mov rax, [uefi_fb_base]
    shr rax, 21
    lea rsi, [0x20000 + rax*8]  ; primera PDE
.fb_low:
    or qword [rsi], 0x18
    add rsi, 8
    cmp rsi, rdi
    jbe .fb_low
    jmp .fb_mapped
.fb_high:
    mov rsi, rax
    and rsi, ~0x3FFFFFFF        ; base ventana 1 GiB
    or rsi, 0x9B                ; P|RW|PWT|PCD|PS (2 MiB, sin cache)
    mov rdi, 0x17000
    mov rcx, 512
.fb_pd:
    mov [rdi], rsi
    add rsi, 0x200000
    add rdi, 8
    dec rcx
    jnz .fb_pd
    mov rax, [uefi_fb_base]
    shr rax, 39                 ; indice PML4
    test rax, rax
    jnz .fb_new_pdpt
    mov rdi, 0x11000            ; PDPT de la identidad 64 GiB
    jmp .fb_pdpt_ok
.fb_new_pdpt:
    push rax
    mov rdi, 0x16000
    xor rax, rax
    mov rcx, 512
    rep stosq
    pop rax
    mov qword [0x10000 + rax*8], 0x16003
    mov rdi, 0x16000
.fb_pdpt_ok:
    mov rax, [uefi_fb_base]
    shr rax, 30
    and rax, 511                ; indice PDPT
    mov qword [rdi + rax*8], 0x17003
.fb_mapped:

    ; Activar PML4 en CR3 y recargar segmentos 64-bit
    mov rax, 0x10000
    mov cr3, rax

    mov ax, 0x20
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rsp, 0x80000            ; v5.1: bajo EBDA

    mov rax, cr0
    and ax, 0xFFFB
    or ax, 0x0002
    mov cr0, rax
    mov rax, cr4
    or ax, (3 << 9)
    mov cr4, rax

    ; Salto lejano a 0x18:0x8000 (iaos_main)
    push qword 0x18
    push qword 0x8000
    retfq

; === ConOut (antes de EBS) con pila alineada: SAFE_HEX ===
; efi_main entra con rsp%16=0 tras sub rsp,56: call con_print deja
; rsp%16=8 en con_print, como manda la ABI UEFI/Win64.
carne_halt:
    cli
.h: hlt
    jmp .h

con_print:                      ; RSI = cadena UTF-16
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    sub rsp, 40                 ; shadow 32 + realineacion: OutputString
                                ; recibe rsp%16=8 tras el call
    mov rax, [efi_sys_tbl]
    mov rax, [rax + 0x40]       ; ConOut
    test rax, rax
    jz .out
    mov rcx, rax
    mov rdx, rsi
    call qword [rax + 8]        ; OutputString
.out:
    add rsp, 40
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

con_hex64:                      ; RAX = valor, 16 digitos hex
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    lea rdi, [hexbuf + 30]
    mov rcx, 16
.dig:
    mov rdx, rax
    and rdx, 0xF
    cmp rdx, 10
    jb .num
    add rdx, 'A' - 10
    jmp .st
.num:
    add rdx, '0'
.st:
    mov [rdi], dx
    sub rdi, 2
    shr rax, 4
    dec rcx
    jnz .dig
    lea rsi, [hexbuf]
    sub rsp, 40                 ; SAFE_HEX: sin esto, con_print y
                                ; OutputString reciben rsp desalineado
                                ; (muerte en AMI real, ok en OVMF)
    call con_print
    add rsp, 40
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

dstr_banner: dw 'i','a','O','S',' ','v','5','.','1',' ','U','E','F','I',13,10,0
dstr_fb:     dw 'G','O','P',' ','f','b','=','0','x',0
dstr_w:      dw ' ','w','=','0','x',0
dstr_h:      dw ' ','h','=','0','x',0
dstr_fmt:    dw ' ','f','m','t','=','0','x',0
dstr_rsdp:   dw 'A','C','P','I',' ','r','s','d','p','=','0','x',0
dstr_nl:     dw 13,10,0
dstr_gopfail: dw 'F','A','L','L','O',':',' ','G','O','P',' ','s','i','n',' ','F','B',' ','l','i','n','e','a','l',' ','-',' ','P','A','R','A','D','O',13,10,0
dstr_mmapfail: dw 'F','A','L','L','O',':',' ','G','e','t','M','e','m','o','r','y','M','a','p',' ','s','i','z','e','=','0','x',0
dstr_ebsfail: dw 'F','A','L','L','O',':',' ','E','x','i','t','B','o','o','t','S','e','r','v','i','c','e','s',' ','-',' ','P','A','R','A','D','O',13,10,0
hexbuf: times 17 dw 0
ebs_tries: dq 0

; === DATOS Y BUFFER ===
align 8
efi_img_handle: dq 0
efi_sys_tbl:    dq 0
efi_boot_srv:   dq 0
gop_ptr:        dq 0
uefi_rsdp:      dq 0
uefi_fb_base:   dq 0
uefi_fb_ppsl:   dd 0
uefi_fb_w:      dd 0
uefi_fb_h:      dd 0
uefi_fb_fmt:    dd 0
mmap_size:      dq 32768
mmap_key:       dq 0
mmap_desc_sz:   dq 0
mmap_desc_ver:  dd 0

gop_guid:    dd 0x9042A9DE
             dw 0x23DC, 0x4A38
             db 0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A
acpi20_guid: dd 0x8868E871
             dw 0xE4F1, 0x11D3
             db 0xBC, 0x22, 0x00, 0x80, 0xC7, 0x3C, 0x88, 0x81
acpi10_guid: dd 0xEB9D2D30
             dw 0x2D88, 0x11D3
             db 0x9A, 0x16, 0x00, 0x90, 0x27, 0x3F, 0xC1, 0x4D

align 8
uefi_gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
    dq 0x00AF9A000000FFFF
    dq 0x00CF92000000FFFF
uefi_gdt_ptr:
    dw 39
    dq uefi_gdt

align 16
embedded_kernel:
    incbin "kernel64_uefi.bin"
embedded_net:
    incbin "net.bin"
embedded_ov2:
    incbin "ov2.bin"

align 16
mmap_buf: times 65536 db 0

sect_end:
times (((sect_end - sect_start) + 0xFFF) & ~0xFFF) - (sect_end - sect_start) db 0
sect_aligned_sz equ ((sect_end - sect_start) + 0xFFF) & ~0xFFF
