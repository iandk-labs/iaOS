[BITS 64]

PERSIST_LBA     equ 2048
PERSIST_MAX_SEC equ 14336       ; Hasta 7 MiB dentro de iaos.img (8 MiB)
sector_tmp: times 512 db 0

ata_wait_ready:
    push rcx
    mov rcx, 2000000
.w:
    mov dx, 0x1F7
    in al, dx
    test al, 0x80
    jz .ok
    dec rcx
    jnz .w
    stc
    pop rcx
    ret
.ok:
    clc
    pop rcx
    ret

ata_wait_drq:
    push rcx
    mov rcx, 2000000
.wait_bsy:
    mov dx, 0x1F7
    in al, dx
    test al, 0x80
    jz .chk_err
    dec rcx
    jnz .wait_bsy
    stc
    jmp .out
.chk_err:
    test al, 0x21
    jnz .fail
    test al, 0x08
    jnz .ok
    dec rcx
    jnz .wait_bsy
.fail:
    stc
    jmp .out
.ok:
    clc
.out:
    pop rcx
    ret

ata_read1:
    push rax
    push rbx
    push rcx
    push rdx
    push rdi
    mov ebx, eax
    call ata_wait_ready
    jc .err
    mov eax, ebx
    mov dx, 0x1F6
    shr eax, 24
    and al, 0x0F
    or al, 0xE0
    out dx, al
    mov dx, 0x1F2
    mov al, 1
    out dx, al
    mov dx, 0x1F3
    mov al, bl
    out dx, al
    mov dx, 0x1F4
    mov al, bh
    out dx, al
    mov dx, 0x1F5
    mov eax, ebx
    shr eax, 16
    out dx, al
    mov dx, 0x1F7
    mov al, 0x20
    out dx, al
    call ata_wait_drq
    jc .err
    mov dx, 0x1F0
    mov rcx, 256
    cld
    rep insw
    clc
.err:
    pop rdi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

ata_write1:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    mov ebx, eax
    call ata_wait_ready
    jc .err
    mov eax, ebx
    mov dx, 0x1F6
    shr eax, 24
    and al, 0x0F
    or al, 0xE0
    out dx, al
    mov dx, 0x1F2
    mov al, 1
    out dx, al
    mov dx, 0x1F3
    mov al, bl
    out dx, al
    mov dx, 0x1F4
    mov al, bh
    out dx, al
    mov dx, 0x1F5
    mov eax, ebx
    shr eax, 16
    out dx, al
    mov dx, 0x1F7
    mov al, 0x30
    out dx, al
    call ata_wait_drq
    jc .err
    mov dx, 0x1F0
    mov rcx, 256
    cld
    rep outsw
    mov dx, 0x1F7
    mov al, 0xE7
    out dx, al
    call ata_wait_ready
.err:
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

persist_verify_iaos_disk:
    push rdi
    xor eax, eax
    mov rdi, sector_tmp
    call ata_read1
    jc .bad
    cmp word [sector_tmp + 510], 0xAA55
    jne .bad
    cmp byte [sector_tmp + 446 + 4], 0xDA
    jne .bad
    clc
    pop rdi
    ret
.bad:
    stc
    pop rdi
    ret

; Guarda dinámicamente los bytes [r15 + 0x30] (arena_used) en LBA 2048+
persist_save:
    push rbx
    push rcx
    push rsi
    call tensor_guard
    call usb_persist_save       ; v3.7: 1=ok USB, 0=MSC presente pero fallo, 2=sin MSC
    cmp al, 2
    jne .done
    call persist_verify_iaos_disk
    jc .blocked
    mov rax, [r15 + 0x30]
    add rax, 511
    shr rax, 9
    cmp rax, PERSIST_MAX_SEC
    ja .blocked
    mov rbx, rax
    xor rcx, rcx
.w_loop:
    mov eax, PERSIST_LBA
    add eax, ecx
    mov rsi, rcx
    shl rsi, 9
    add rsi, r15
    call ata_write1
    jc .blocked
    inc rcx
    cmp rcx, rbx
    jb .w_loop
    mov al, 1
    jmp .done
.blocked:
    xor al, al
.done:
    pop rsi
    pop rcx
    pop rbx
    ret

; Carga dinámicamente desde LBA 2048+ y recalcula punteros relativos a R15
persist_load:
    push rbx
    push rcx
    push rdi
    call tensor_guard
    call usb_persist_load       ; v3.7: idem
    cmp al, 2
    jne .done
    call persist_verify_iaos_disk
    jc .fail
    mov eax, PERSIST_LBA
    mov rdi, sector_tmp
    call ata_read1
    jc .fail
    mov rbx, ARENA_MAGIC
    cmp [sector_tmp], rbx
    jne .fail
    mov rax, [sector_tmp + 0x30]
    cmp rax, [ia_arena_bytes]
    ja .fail
    add rax, 511
    shr rax, 9
    cmp rax, PERSIST_MAX_SEC
    ja .fail
    mov rbx, rax
    xor rcx, rcx
.r_loop:
    mov eax, PERSIST_LBA
    add eax, ecx
    mov rdi, rcx
    shl rdi, 9
    add rdi, r15
    call ata_read1
    jc .fail
    inc rcx
    cmp rcx, rbx
    jb .r_loop
    call arena_recalc_ptrs
    mov al, 1
    jmp .done
.fail:
    xor al, al
.done:
    pop rdi
    pop rcx
    pop rbx
    ret
