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

    mov si, dap
    mov ah, 0x42
    int 0x13
    jc disk_error

    ; Overlay de red: 32 sectores LBA 65 -> 0x60000 (16 KiB, v3.8b)
    mov word [dap + 2], 32
    mov word [dap + 4], 0x0000
    mov word [dap + 6], 0x6000
    mov dword [dap + 8], 65
    mov dword [dap + 12], 0
    mov si, dap
    mov ah, 0x42
    mov dl, [0x0508]
    int 0x13
    jc disk_error

    jmp 0x0000:0x8000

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

; Particion 1: Datos crudos iaOS (LBA 1..4095 -> kernel + persistencia)
db 0x80, 0x00, 0x02, 0x00, 0xDA, 0xFF, 0xFF, 0xFF
dd 1
dd 4095
; Particion 2: EFI System Partition FAT32 (LBA 4096..32767 -> 14 MiB)
db 0x00, 0x00, 0x02, 0x00, 0xEF, 0xFF, 0xFF, 0xFF
dd 4096
dd 28672
times 32 db 0
dw 0xAA55
