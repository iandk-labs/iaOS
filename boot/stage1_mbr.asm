[BITS 16]
[ORG 0x7C00]

start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00

    mov [0x0508], dl
    sti

    ; v5.1: sin EDD (AH=41h) el AH=42h no existe: parar limpio.
    mov ah, 0x41
    mov bx, 0x55AA
    int 0x13
    jc disk_error
    cmp bx, 0xAA55
    jne disk_error
    test cx, 1                  ; bit0: acceso por paquetes
    jz disk_error

    call read_dap               ; kernel: 64 sectores LBA 1 -> 0x8000

    ; Overlay 64 KiB en dos lecturas de 64 sectores (v5.1: 128 de
    ; golpe falla en BIOS legacy/USB-HDD reales): LBA 65 -> 0x60000
    ; y LBA 129 -> 0x68000, ninguna cruza frontera DMA de 64 KiB.
    mov word [dap + 4], 0x0000
    mov word [dap + 6], 0x6000
    mov dword [dap + 8], 65
    call read_dap
    mov word [dap + 6], 0x6800
    mov dword [dap + 8], 129
    call read_dap

    ; overlay2 1 MiB LBA 193..2240 -> 0x100000. CHIRRID de la
    ; salchicha: el DAP real-mode no direcciona >=1 MiB (segmento:
    ; offset). Se lee en 32 trozos de 32 KiB a scratch 0x70000 y se
    ; copia con DS/ES planos (unreal mode, rearmado tras cada int13
    ; porque la BIOS puede pisar los limites cacheados).
    mov ax, 0x2401              ; A20 por BIOS (si existe)
    int 0x15
    in al, 0x92                 ; y por puerto 92h
    or al, 2
    and al, 0xFE
    out 0x92, al
.ov2_loop:
    mov word [dap + 4], 0x0000
    mov word [dap + 6], 0x7000
    mov eax, [ov2_lba]
    mov [dap + 8], eax
    call read_dap
    cli
    lgdt [ov2_gdt_ptr]
    mov eax, cr0
    or al, 1
    mov cr0, eax
    jmp short $ + 2
    mov ax, 0x08                ; data plano 4 GiB
    mov ds, ax
    mov es, ax
    mov eax, cr0
    and al, 0xFE
    mov cr0, eax
    jmp short $ + 2
    movzx edi, byte [ov2_i]     ; DS plano: disp16 = direccion fisica
    shl edi, 15
    add edi, 0x100000
    mov esi, 0x70000
    mov ecx, 32768
    cld
    rep a32 movsb
    xor ax, ax
    mov ds, ax
    mov es, ax
    sti
    inc byte [ov2_i]
    add dword [ov2_lba], 64
    dec byte [ov2_n]
    jnz .ov2_loop

    jmp 0x0000:0x8000

ov2_lba: dd 193
ov2_i:   db 0
ov2_n:   db 32                  ; 32 x 32 KiB = 1 MiB (LBA 193..2240 < 4096)
align 8
ov2_gdt:
    dq 0x0000000000000000
    dq 0x00CF92000000FFFF       ; data plano
ov2_gdt_ptr:
    dw 15
    dd ov2_gdt

; Lee el DAP actual con 3 intentos (reset entre ellos).
read_dap:
    mov byte [dap_tries], 3
.try:
    mov si, dap
    mov ah, 0x42
    mov dl, [0x0508]
    int 0x13
    jnc .ok
    xor ah, ah                  ; reset del disco
    mov dl, [0x0508]
    int 0x13
    dec byte [dap_tries]
    jnz .try
    jmp disk_error
.ok:
    ret
dap_tries: db 0

disk_error:
    mov ax, 0xB800
    mov es, ax
    mov word [es:0], 0x4F45
    cli
.halt:
    hlt
    jmp .halt

align 4
dap:
    db 0x10
    db 0x00
    dw 64
    dw 0x8000
    dw 0x0000
    dq 1

times 446 - ($ - $$) db 0

; Layout v4.4 explorador (imagen 112 MiB):
;  LBA 1..64 kernel, 65..192 overlay1, 193..2240 overlay2 (1 MiB)
;  Particion 2 ESP FAT16 LBA 4096..32767 (14 MiB, como siempre)
;  Particion 1 cerebro 0xDA LBA 32768..98303 (32 MiB fijos; el cerebro
;  maximo ocupa ~2,8 MiB desde LBA 34816). Ya NO se auto-expande: la
;  expansion v4.0 pisaria la particion de datos.
;  Particion 3 datos FAT16 tipo 0x0E LBA 98304..229375 (64 MiB),
;  visible en Windows/Linux para copiar .txt del corpus.
;  En un pendrive de 14 GB el resto queda sin asignar (reserva futura);
;  cerebro, ESP y datos no se pisan entre si.
db 0x80, 0x00, 0x02, 0x00, 0xDA, 0xFF, 0xFF, 0xFF
dd 32768
dd 65536
; Particion 2: EFI System Partition FAT16 (LBA 4096..32767 -> 14 MiB)
db 0x00, 0x00, 0x02, 0x00, 0xEF, 0xFF, 0xFF, 0xFF
dd 4096
dd 28672
; Particion 3: datos FAT16 (LBA 98304, 64 MiB) para /ls /cat /corpus
db 0x00, 0x00, 0x02, 0x00, 0x0E, 0xFF, 0xFF, 0xFF   ; FAT16 LBA (v5.1: era 0x0C FAT32)
dd 98304
dd 131072
times 16 db 0
dw 0xAA55
