; drivers/usb_msc.asm - iaOS v3.7: USB Mass Storage BOT sobre xHCI (overlay)
; Segundo dispositivo: pendrive de arranque. Coexiste con teclado HID
; (multi-slot; eventos HID distinguidos por slot en el kernel).
; /save /load a la particion tipo 0xDA del USB (persist en
; part_start+2048; v4.0 part_start=32768, persist LBA 34816), guarda
; MBR + tipo 0xDA verificada antes de cada escritura. Nunca toca el
; disco interno: sin MSC se devuelve 2 y el kernel cae a ATA verificado;
; con MSC presente pero sin 0xDA se devuelve 0 (bloqueado).
; DMA en xh_mem: +0xB000 ring bulk OUT, +0xC000 ring bulk IN,
; +0xD000 bounce (CBW/CSW/datos cortos), +0xE000 device context MSC,
; +0xF000 ring EP0 MSC (el del teclado es +0x6000 y no se comparte).
; Offsets del estado xHCI relativos a xh_base (drivers/xhci.asm),
; r12 = &xh_base en todo este fichero:
;   op=+8 mem=+0x20 ctxsz=+0x2C maxports=+0x30 slot=+0x34 port=+0x38
;   speed=+0x3C ready=+0x50 cmd_slot=+0x6D xf_done=+0x6E xf_code=+0x6F
;   setup=+0xA2 ctrl_buf=+0xAA ctrl_len=+0xB2 ctrl_dir=+0xB6
; Nunca toca r15 (Arena). Preserva rbx/r12-r14 en las entradas.

usb_present: db 0               ; MSC BOT identificado
usb_ready:   db 0
usb_quiet:   db 0               ; 1=sin diag (autoload discreto)               ; MSC + particion 0xDA verificada
usb_done:    db 0               ; enumeracion ya intentada
usb_slot:    dd 0
usb_port:    dd 0
usb_speed:   dd 0
usb_iface:   dd 0
usb_cfgval:  dd 1
usb_ep_in:   dd 0               ; numero endpoint bulk IN
usb_ep_out:  dd 0
usb_mps_in:  dd 0
usb_mps_out: dd 0
usb_maxlun:  db 0
usb_tag:     dd 0x69613037      ; "ia07"
usb_capacity: dq 0              ; bloques de 512
usb_part_lba: dq 0
usb_part_sec: dq 0
usb_persist_lba: dq 0
usb_max_sec: dq 0
usb_save_slot: dd 0
usb_save_port: dd 0
usb_save_speed: dd 0
usb_ep0_st:  db 0, 1
usb_bout_st: db 0, 1
usb_bin_st:  db 0, 1
usb_cdb:     times 16 db 0
usb_bot_buf: dq 0
usb_bot_len: dd 0
usb_bot_dir: db 0
usb_bot_cdb_len: db 0
; Telemetria v3.8b (/save bloqueado en N95 real, OK en QEMU)
usb_dbg_kind: db 0              ; 0=save 1=load
usb_dbg_stage: db 0             ; save 1verify 2guarda 3write 4sync 5ok 9no-ready; load 10verify 11hdr 12read 13ok
usb_dbg_phase: db 0             ; BOT 1=CBW 2=datos 3=CSW 4=CSW-retry
usb_dbg_xf:   db 0              ; completion code xHCI (FF=timeout)
usb_dbg_csw:  db 0xFF           ; bCSWStatus (FF=sin CSW valido)
usb_csw_valid: db 0
usb_csw_resid: dd 0
usb_sense_key: db 0
usb_sense_asc: db 0
usb_sense_ascq: db 0
usb_dbg_sync: db 0              ; 0 sin sync 1 ok 2 fallo (no fatal)
usb_dbg_retry: db 0
usb_in_sense: db 0
usb_dbg_op:   db 0
usb_load_delta: dq 0            ; v3.9: delta conversion (rbx lo pisa usb_bulk)
usb_dbg_lba:  dq 0
usb_dbg_sec:  dd 0
usb_chunk_sec:    dq 8          ; adaptativo 8..64 sectores
usb_chunk_best:   dq 0          ; mejor ciclos/sector
usb_chunk_locked: db 0          ; 1=fijado a 8 tras retry/error
usb_chunk_t0:     dq 0
USB_EPI_HDR_OFF  equ 12287      ; LBA 47103 (tope cerebro ~6.0 MiB)
USB_EPI_DATA_OFF equ 12288      ; LBA 47104..98303 (32768*800 B exactos)

; v8.0: la promocion se re-gana en cada save/load (un
; enclave por retry en un pendrive no envenena el siguiente).
usb_chunk_reset:
    mov qword [usb_chunk_sec], 8
    mov qword [usb_chunk_best], 0
    mov byte [usb_chunk_locked], 0
    ret

; RCX=restantes, RSI=buf -> RCX chunk seguro. Un solo TRB
; Normal no cruza borde de 64 KiB (spec xHCI).
usb_pick_chunk:
    push rax
    push rdx
    cmp rcx, [usb_chunk_sec]
    jbe .len_ok
    mov rcx, [usb_chunk_sec]
.len_ok:
    test rsi, 0x1FF
    jz .aligned
    mov rcx, 1                  ; buf no alineado a sector
    jmp .out
.aligned:
    mov eax, esi
    and eax, 0xFFFF
    mov rdx, 0x10000
    sub rdx, rax
    shr rdx, 9                  ; sectores hasta el borde
    test rdx, rdx
    jnz .cmp_b
    mov rdx, 1
.cmp_b:
    cmp rcx, rdx
    jbe .out
    mov rcx, rdx
.out:
    pop rdx
    pop rax
    ret

; Tras usb_rw10: AL=ok, RCX=sectores, t0=inicio. Preserva
; rax/rcx. Promociona x2 si ciclos/sector mejora >3,1%;
; retry o error enclava a 8 en este pendrive.
usb_tune_chunk:
    push rax
    push rbx
    push rdx
    test al, al
    jz .lock8
    cmp byte [usb_dbg_retry], 0
    jne .lock8
    cmp byte [usb_chunk_locked], 1
    je .out
    cmp rcx, [usb_chunk_sec]
    jne .out                    ; parcial/borde: no juzgar
    cmp qword [usb_chunk_sec], 64
    jae .out
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    sub rdx, [usb_chunk_t0]
    mov rax, rdx
    xor edx, edx
    div rcx                     ; ciclos/sector
    mov rbx, [usb_chunk_best]
    test rbx, rbx
    jz .promote
    push rax
    shl rax, 5
    mov rdx, rbx
    shl rdx, 5
    sub rdx, rbx                ; best*31
    cmp rax, rdx                ; actual*32 < best*31?
    pop rax
    jae .out
.promote:
    mov [usb_chunk_best], rax
    shl qword [usb_chunk_sec], 1
    jmp .out
.lock8:
    mov qword [usb_chunk_sec], 8
    mov qword [usb_chunk_best], 0
    mov byte [usb_chunk_locked], 1
.out:
    pop rdx
    pop rbx
    pop rax
    ret

; Entrada overlay: red primero, luego MSC (la linea USB sale antes que
; la de red en pantalla; el retorno es el de la red).
net_init:
    call net_init_real
    push rax
    call usb_msc_init
    pop rax
    ret

; Intercambia slot/puerto/velocidad globales <-> MSC (r12=&xh_base).
usb_swap_in:
    mov eax, [r12 + 0x34]
    mov [usb_save_slot], eax
    mov eax, [r12 + 0x38]
    mov [usb_save_port], eax
    mov eax, [r12 + 0x3C]
    mov [usb_save_speed], eax
    mov eax, [usb_slot]
    mov [r12 + 0x34], eax
    mov eax, [usb_port]
    mov [r12 + 0x38], eax
    mov eax, [usb_speed]
    mov [r12 + 0x3C], eax
    ret
usb_swap_out:
    mov eax, [usb_save_slot]
    mov [r12 + 0x34], eax
    mov eax, [usb_save_port]
    mov [r12 + 0x38], eax
    mov eax, [usb_save_speed]
    mov [r12 + 0x3C], eax
    ret

; Esperar transferencia procesando eventos (el teclado sigue vivo).
usb_wait_xf:                    ; -> al=1 ok (codigo 1 o 13), 0 fallo
    push rcx
    mov rcx, 60000000
.w:
    call qword [rel imp_xh_events]
    cmp byte [r12 + 0x6E], 1
    je .done
    pause
    dec rcx
    jnz .w
    mov byte [r12 + 0x6F], 0xFF ; timeout distinguible en telemetria
    xor eax, eax
    pop rcx
    ret
.done:
    cmp byte [r12 + 0x6F], 1
    je .ok
    cmp byte [r12 + 0x6F], 13   ; short packet aceptable
    je .ok
    xor eax, eax
    pop rcx
    ret
.ok:
    mov eax, 1
    pop rcx
    ret

; Control EP0 del MSC (ring propio +0xF000). Setup en xh_setup global,
; datos segun ctrl_buf/ctrl_len/ctrl_dir globales.
usb_ctrl:                       ; -> al=1 ok
    push rcx
    push rsi
    push rdi
    mov byte [r12 + 0x6E], 0
    mov rax, [r12 + 0xA2]       ; setup packet
    mov ebx, 8
    mov ecx, (2 << 10) | (1 << 6)
    cmp dword [r12 + 0xB2], 0
    je .setup_enq
    cmp byte [r12 + 0xB6], 1
    je .trt_in
    or ecx, 2 << 16
    jmp .setup_enq
.trt_in:
    or ecx, 3 << 16
.setup_enq:
    mov rsi, 0xF000
    mov rdi, usb_ep0_st
    call qword [rel imp_xh_enq]
    cmp dword [r12 + 0xB2], 0
    je .status_trb
    mov rax, [r12 + 0xAA]
    mov ebx, [r12 + 0xB2]
    mov ecx, 3 << 10
    cmp byte [r12 + 0xB6], 1
    jne .data_enq
    or ecx, 1 << 16
.data_enq:
    mov rsi, 0xF000
    mov rdi, usb_ep0_st
    call qword [rel imp_xh_enq]
.status_trb:
    xor rax, rax
    xor ebx, ebx
    mov ecx, (4 << 10) | (1 << 5)
    cmp dword [r12 + 0xB2], 0
    je .status_in
    cmp byte [r12 + 0xB6], 1
    je .status_enq
.status_in:
    or ecx, 1 << 16
.status_enq:
    mov rsi, 0xF000
    mov rdi, usb_ep0_st
    call qword [rel imp_xh_enq]
    mov eax, [usb_slot]
    mov edx, 1
    call qword [rel imp_xh_doorbell]
    call usb_wait_xf
    pop rdi
    pop rsi
    pop rcx
    ret

; Limpiar halt de un endpoint bulk + Reset Endpoint. eax=ep addr (con
; bit de direccion), edx=DCI.
usb_clear_halt:
    push rax
    push rcx
    push rdx
    mov ecx, edx                ; guardar DCI en pila via rcx
    push rcx
    mov cx, ax                  ; wIndex = ep addr
    mov al, 0x02
    mov ah, 1                   ; CLEAR_FEATURE
    xor bx, bx                  ; ENDPOINT_HALT=0
    xor dx, dx
    call qword [rel imp_xh_mk_setup]
    mov dword [r12 + 0xB2], 0
    mov byte [r12 + 0xB6], 0
    call usb_ctrl
    pop rcx                     ; DCI
    xor rax, rax
    shl ecx, 16
    or ecx, 14 << 10            ; Reset Endpoint
    mov edx, [usb_slot]
    shl edx, 24
    or ecx, edx
    call qword [rel imp_xh_cmd]
    pop rdx
    pop rcx
    pop rax
    ret

; Transferencia bulk: eax=dir (1=IN,0=OUT), rsi=buf, edx=len -> al=1 ok
usb_bulk:
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    mov r13d, eax               ; dir
    mov r14d, edx               ; len
    mov byte [r12 + 0x6E], 0
    mov rax, rsi
    ; v5.1: TD de un solo TRB -> TD Size = 0 (spec xHCI). Antes
    ; ponia paquetes-1 (7 en 4 KiB/MPS512): QEMU perdona, algunos
    ; controladores Intel/ASMedia reales dan error.
    mov ebx, r14d
    mov ecx, (1 << 10) | (1 << 5)
    cmp r13d, 1
    je .in
    mov rsi, 0xB000
    mov rdi, usb_bout_st
    jmp .enq
.in:
    mov rsi, 0xC000
    mov rdi, usb_bin_st
.enq:
    call qword [rel imp_xh_enq]
    mov eax, [usb_slot]
    cmp r13d, 1
    je .dci_in
    mov edx, [usb_ep_out]
    shl edx, 1
    jmp .bell
.dci_in:
    mov edx, [usb_ep_in]
    shl edx, 1
    inc edx
.bell:
    call qword [rel imp_xh_doorbell]
    call usb_wait_xf
    push rax
    mov al, [r12 + 0x6F]        ; guardar antes de que clear-halt lo pise
    mov [usb_dbg_xf], al
    pop rax
    test al, al
    jnz .out
    cmp byte [r12 + 0x6F], 6    ; stall: limpiar para el siguiente intento
    jne .out
    cmp r13d, 1
    je .halt_in
    mov eax, [usb_ep_out]
    mov edx, eax
    shl edx, 1
    jmp .halt
.halt_in:
    mov eax, [usb_ep_in]
    or eax, 0x80
    mov edx, [usb_ep_in]
    shl edx, 1
    inc edx
.halt:
    call usb_clear_halt
    xor eax, eax
.out:
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; REQUEST SENSE tras CSW status=1: guarda key/ASC/ASCQ y restaura el
; comando original para poder reintentarlo (p.ej. Unit Attention).
usb_request_sense:
    push rcx
    push rsi
    push rdi
    push r13
    push qword [usb_cdb]
    push qword [usb_cdb + 8]
    push qword [usb_bot_buf]
    mov eax, [usb_bot_len]
    push rax
    movzx eax, byte [usb_bot_dir]
    push rax
    movzx eax, byte [usb_bot_cdb_len]
    push rax
    mov byte [usb_in_sense], 1
    mov r13, [r12 + 0x20]
    lea r13, [r13 + 0xD080]
    call usb_cdb_zero
    mov byte [usb_cdb], 0x03
    mov byte [usb_cdb + 4], 18
    mov byte [usb_bot_cdb_len], 6
    mov [usb_bot_buf], r13
    mov dword [usb_bot_len], 18
    mov byte [usb_bot_dir], 1
    call usb_bot
    test al, al
    jz .restore
    mov al, [r13 + 2]
    and al, 0x0F
    mov [usb_sense_key], al
    mov al, [r13 + 12]
    mov [usb_sense_asc], al
    mov al, [r13 + 13]
    mov [usb_sense_ascq], al
.restore:
    pop rax
    mov [usb_bot_cdb_len], al
    pop rax
    mov [usb_bot_dir], al
    pop rax
    mov [usb_bot_len], eax
    pop qword [usb_bot_buf]
    pop qword [usb_cdb + 8]
    pop qword [usb_cdb]
    mov byte [usb_in_sense], 0
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; BOT reset recovery: Mass Storage Reset + clear halt en ambos bulk.
usb_bot_reset:
    push rax
    push rcx
    push rdx
    mov al, 0x21
    mov ah, 0xFF                ; Mass Storage Reset
    xor bx, bx
    mov ecx, [usb_iface]
    xor dx, dx
    call qword [rel imp_xh_mk_setup]
    mov dword [r12 + 0xB2], 0
    mov byte [r12 + 0xB6], 0
    call usb_ctrl
    mov eax, [usb_ep_out]
    mov edx, eax
    shl edx, 1
    call usb_clear_halt
    mov eax, [usb_ep_in]
    or eax, 0x80
    mov edx, [usb_ep_in]
    shl edx, 1
    inc edx
    call usb_clear_halt
    pop rdx
    pop rcx
    pop rax
    ret

; BOT: CDB en usb_cdb (usb_bot_cdb_len), datos usb_bot_buf/len/dir.
; -> al=1 si CSW firma/tag ok y status=0. Un reintento tras sense
; (status=1) o BOT reset (status=2 / CSW invalido / stall sin CSW);
; nunca tras timeout (reintentarlo solo duplicaria la espera).
usb_bot:
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    mov r13, [r12 + 0x20]
    lea r13, [r13 + 0xD000]     ; bounce: CBW+0, CSW+64, datos cortos+128
    xor r14, r14                ; reintentos hechos
.attempt:
    mov byte [usb_csw_valid], 0
    mov byte [usb_dbg_csw], 0xFF
    mov dword [usb_csw_resid], 0
    inc dword [usb_tag]
    mov dword [r13], 0x43425355 ; "USBC"
    mov eax, [usb_tag]
    mov [r13 + 4], eax
    mov eax, [usb_bot_len]
    mov [r13 + 8], eax
    mov al, [usb_bot_dir]
    shl al, 7
    mov [r13 + 12], al
    mov byte [r13 + 13], 0      ; LUN 0
    mov al, [usb_bot_cdb_len]
    mov [r13 + 14], al
    mov rax, [usb_cdb]
    mov [r13 + 15], rax
    mov rax, [usb_cdb + 8]
    mov [r13 + 23], rax
    mov byte [usb_dbg_phase], 1
    xor eax, eax
    mov rsi, r13
    mov edx, 31
    call usb_bulk
    test al, al
    jz .fail
    cmp dword [usb_bot_len], 0
    je .csw
    mov byte [usb_dbg_phase], 2
    movzx eax, byte [usb_bot_dir]
    mov rsi, [usb_bot_buf]
    mov edx, [usb_bot_len]
    call usb_bulk
    test al, al
    jz .csw_try                 ; fallo de datos: aun asi recoger CSW
.csw:
    mov byte [usb_dbg_phase], 3
    mov eax, 1
    lea rsi, [r13 + 64]
    mov edx, 13
    call usb_bulk
    test al, al
    jnz .check_csw
.csw_try:                       ; un reintento de CSW (tras clear-halt)
    mov byte [usb_dbg_phase], 4
    mov eax, 1
    lea rsi, [r13 + 64]
    mov edx, 13
    call usb_bulk
    test al, al
    jz .fail
.check_csw:
    cmp dword [r13 + 64], 0x53425355 ; "USBS"
    jne .fail
    mov eax, [usb_tag]
    cmp [r13 + 68], eax
    jne .fail
    mov byte [usb_csw_valid], 1
    mov eax, [r13 + 72]
    mov [usb_csw_resid], eax
    mov al, [r13 + 76]
    mov [usb_dbg_csw], al
    test al, al
    jnz .fail
    mov eax, 1
    jmp .out
.fail:
    cmp byte [usb_in_sense], 1
    je .give_up
    cmp r14, 1
    jae .give_up
    cmp byte [usb_dbg_xf], 0xFF ; timeout: no reintentar
    je .give_up
    inc r14
    mov [usb_dbg_retry], r14b
    cmp byte [usb_csw_valid], 1
    jne .reset_retry
    cmp byte [usb_dbg_csw], 1
    jne .reset_retry
    call usb_request_sense      ; check condition: sense + reintento
    jmp .attempt
.reset_retry:
    call usb_bot_reset          ; phase error / CSW invalido / stall
    jmp .attempt
.give_up:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

usb_cdb_zero:
    mov qword [usb_cdb], 0
    mov qword [usb_cdb + 8], 0
    ret

; READ/WRITE(10): al=opcode (0x28/0x2A), rsi=buf, rdx=LBA, ecx=bloques
usb_rw10:
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    mov r13, rsi                ; buf
    mov r14d, ecx               ; bloques
    mov [usb_dbg_op], al
    mov [usb_dbg_lba], rdx
    mov [usb_dbg_sec], ecx
    call usb_cdb_zero
    mov [usb_cdb], al
    mov eax, edx                ; LBA big-endian en cdb+2
    bswap eax
    mov [usb_cdb + 2], eax
    mov eax, r14d               ; bloques BE16 en cdb+7
    xchg al, ah
    mov [usb_cdb + 7], ax
    mov byte [usb_bot_cdb_len], 10
    mov [usb_bot_buf], r13
    mov eax, r14d
    shl eax, 9
    mov [usb_bot_len], eax
    cmp byte [usb_cdb], 0x28
    je .in
    mov byte [usb_bot_dir], 0
    jmp .go
.in:
    mov byte [usb_bot_dir], 1
.go:
    call usb_bot
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; Guarda MBR: firma AA55 + particion 0xDA. -> al=1 ok, fija persist_lba.
usb_verify_mbr:
    push rcx
    push rsi
    push rdi
    push r13
    mov r13, [r12 + 0x20]
    lea r13, [r13 + 0xD200]     ; sector MBR en bounce+0x200
    mov al, 0x28
    mov rsi, r13
    xor edx, edx
    mov ecx, 1
    call usb_rw10
    test al, al
    jz .fail
    cmp word [r13 + 510], 0xAA55
    jne .fail
    xor rcx, rcx                ; indice particion 0..3
.part:
    cmp rcx, 4
    jae .fail
    mov rax, rcx
    shl rax, 4
    lea rsi, [r13 + rax + 446]
    cmp byte [rsi + 4], 0xDA
    je .found
    inc rcx
    jmp .part
.found:
    mov eax, [rsi + 8]          ; LBA inicio
    mov [usb_part_lba], rax
    mov eax, [rsi + 12]         ; sectores
    mov [usb_part_sec], rax
    cmp qword [usb_part_lba], 1
    jb .fail
    cmp qword [usb_part_sec], 2048
    jbe .fail                   ; debe caber persist tras +2048 reserva
    ; v4.4: sin auto-expansion. La particion cerebro es fija (32 MiB)
    ; y tras ella vive la particion de datos FAT; expandir 0xDA hasta
    ; la capacidad del pendrive la pisaria en la tabla MBR.
.no_expand:
    mov rax, [usb_part_lba]
    add rax, 2048
    mov [usb_persist_lba], rax
    mov rax, [usb_part_sec]
    sub rax, 2048
    mov [usb_max_sec], rax
    ; recortar a la capacidad real del dispositivo por seguridad
    mov rax, [usb_capacity]
    cmp rax, [usb_persist_lba]
    jbe .fail                   ; persist fuera del dispositivo
    sub rax, [usb_persist_lba]
    cmp rax, [usb_max_sec]
    jae .cap_ok
    mov [usb_max_sec], rax
.cap_ok:
    mov eax, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; SCSI inicial: INQUIRY, TUR (con REQUEST SENSE), READ CAPACITY.
usb_scsi_init:                  ; -> al=1 ok
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    mov r13, [r12 + 0x20]
    lea r13, [r13 + 0xD080]     ; datos cortos bounce+128
    call usb_cdb_zero
    mov byte [usb_cdb], 0x12    ; INQUIRY
    mov byte [usb_cdb + 4], 36
    mov byte [usb_bot_cdb_len], 6
    mov [usb_bot_buf], r13
    mov dword [usb_bot_len], 36
    mov byte [usb_bot_dir], 1
    call usb_bot
    test al, al
    jz .fail
    mov r14, 10                 ; intentos TUR
.tur:
    call usb_cdb_zero
    mov byte [usb_cdb], 0x00    ; TEST UNIT READY
    mov byte [usb_bot_cdb_len], 6
    mov dword [usb_bot_len], 0
    mov byte [usb_bot_dir], 0
    call usb_bot
    test al, al
    jnz .capacity
    call usb_cdb_zero
    mov byte [usb_cdb], 0x03    ; REQUEST SENSE
    mov byte [usb_cdb + 4], 18
    mov [usb_bot_buf], r13
    mov dword [usb_bot_len], 18
    mov byte [usb_bot_dir], 1
    call usb_bot
    mov eax, 100
    call qword [rel imp_xh_delay_ms]
    dec r14
    jnz .tur
    jmp .fail
.capacity:
    call usb_cdb_zero
    mov byte [usb_cdb], 0x25    ; READ CAPACITY(10)
    mov byte [usb_bot_cdb_len], 10
    mov [usb_bot_buf], r13
    mov dword [usb_bot_len], 8
    mov byte [usb_bot_dir], 1
    call usb_bot
    test al, al
    jz .fail
    mov eax, [r13 + 4]          ; tamano bloque BE
    bswap eax
    cmp eax, 512
    jne .fail
    mov eax, [r13]              ; ultimo LBA BE
    bswap eax
    inc rax
    mov [usb_capacity], rax
    mov eax, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; Deshabilitar slot MSC (limpieza tras fallo de enumeracion)
usb_disable_slot:
    xor rax, rax
    mov ecx, 10 << 10
    mov edx, [usb_slot]
    shl edx, 24
    or ecx, edx
    call qword [rel imp_xh_cmd]
    ret

; Enumerar puertos buscando MSC BOT (saltando el del teclado).
usb_msc_init:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    cmp byte [usb_done], 1
    je .out
    mov byte [usb_done], 1
    mov r12, [rel imp_xh_base]
    cmp qword [r12 + 0x20], 0   ; xh_mem
    je .print_none
    cmp qword [r12 + 8], 0      ; xh_op
    je .print_none
    mov rax, [r12 + 8]
    test dword [rax + 4], 1     ; HCH: controlador parado
    jnz .print_none
    call usb_swap_in            ; guardar globales teclado (slot aun 0)
    mov r13d, 1                 ; puerto
.port_loop:
    cmp r13d, [r12 + 0x30]      ; maxports
    ja .none
    cmp byte [r12 + 0x50], 1    ; teclado listo?
    jne .chk_port
    cmp r13d, [usb_save_port]
    je .next_port               ; no tocar el puerto del teclado
.chk_port:
    mov rax, [r12 + 8]
    mov edx, r13d
    dec edx
    shl edx, 4
    lea r14, [rax + rdx + 0x400] ; PORTSC
    test dword [r14], 1         ; CCS
    jz .next_port
    push r13
    push r14
    mov r13, r14                ; xh_port_reset espera r13=&PORTSC
    mov eax, 4                  ; PR
    call qword [rel imp_xh_port_reset]
    test al, al
    jnz .enabled
    mov eax, 31                 ; WPR
    call qword [rel imp_xh_port_reset]
.enabled:
    pop r14
    pop r13
    test al, al
    jz .next_port
    mov eax, [r14]
    shr eax, 10
    and eax, 0xF
    mov [usb_speed], eax
    mov [usb_port], r13d
    call usb_try_device
    test al, al
    jnz .found
    cmp byte [usb_present], 1
    je .present_bad             ; MSC identificado pero no usable
.next_port:
    inc r13d
    jmp .port_loop
.none:
    call usb_swap_out
.print_none:
    mov al, 0x0E
    call net_attr
    mov rsi, str_usb_none
    call qword [rel imp_vga_print]
    jmp .out
.present_bad:
    call usb_swap_out
    mov al, 0x0C
    call net_attr
    mov rsi, str_usb_bad
    call qword [rel imp_vga_print]
    jmp .out
.found:
    call usb_swap_out
    mov al, 0x0A
    call net_attr
    mov rsi, str_usb_ok
    call qword [rel imp_vga_print]
    mov eax, [usb_port]
    call qword [rel imp_vga_print_dec]
    mov rsi, str_usb_slot
    call qword [rel imp_vga_print]
    mov eax, [usb_slot]
    call qword [rel imp_vga_print_dec]
    mov rsi, str_usb_part
    call qword [rel imp_vga_print]
    mov rax, [usb_persist_lba]
    call qword [rel imp_vga_print_dec]
    mov al, 10
    call qword [rel imp_vga_putchar]
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Intentar dispositivo en usb_port/usb_speed. -> al=1 MSC listo.
; Si identifica MSC pero falla despues, usb_present=1 y al=0.
usb_try_device:
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    ; Enable Slot
    xor rax, rax
    mov ecx, 9 << 10
    call qword [rel imp_xh_cmd]
    test al, al
    jz .fail_clean
    movzx eax, byte [r12 + 0x6D]
    mov [usb_slot], eax
    ; globales = MSC para build_input_ep0 (sin pisar usb_save_* teclado)
    mov [r12 + 0x34], eax
    mov eax, [usb_port]
    mov [r12 + 0x38], eax
    mov eax, [usb_speed]
    mov [r12 + 0x3C], eax
    ; DCBAA[slot] = device context +0xE000 (a cero), rings a cero
    mov rdi, [r12 + 0x20]
    lea rdi, [rdi + 0xB000]
    xor rax, rax
    mov rcx, 0x800              ; 0xB000..0xEFFF (rings+bounce+devctx)
    cld
    rep stosq
    mov rdi, [r12 + 0x20]
    lea rdi, [rdi + 0xF000]
    mov rcx, 0x200
    rep stosq
    mov word [usb_ep0_st], 0x0100
    mov word [usb_bout_st], 0x0100
    mov word [usb_bin_st], 0x0100
    mov rdx, [r12 + 0x20]
    lea rcx, [rdx + 0xE000]
    mov eax, [usb_slot]
    mov [rdx + rax*8], rcx
    ; Address Device
    call usb_build_input        ; eax=entradas(1) en usb_build_input
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0x4000]
    mov ecx, 11 << 10
    mov edx, [usb_slot]
    shl edx, 24
    or ecx, edx
    call qword [rel imp_xh_cmd]
    test al, al
    jz .fail_slot
    ; GET_DESCRIPTOR device
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0100
    xor cx, cx
    mov dx, 18
    call qword [rel imp_xh_mk_setup]
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0x8000]
    mov [r12 + 0xAA], rax
    mov dword [r12 + 0xB2], 18
    mov byte [r12 + 0xB6], 1
    call usb_ctrl
    test al, al
    jz .fail_slot
    ; GET_DESCRIPTOR config 9 + total
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0200
    xor cx, cx
    mov dx, 9
    call qword [rel imp_xh_mk_setup]
    mov dword [r12 + 0xB2], 9
    call usb_ctrl
    test al, al
    jz .fail_slot
    mov rsi, [r12 + 0xAA]
    movzx edx, word [rsi + 2]
    cmp edx, 512
    jbe .cfg_ok
    mov edx, 512
.cfg_ok:
    push rdx
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0200
    xor cx, cx
    call qword [rel imp_xh_mk_setup]
    pop rdx
    mov [r12 + 0xB2], edx
    call usb_ctrl
    test al, al
    jz .fail_slot
    ; Parsear: interfaz 08/06/50 + bulk IN/OUT
    mov rsi, [r12 + 0xAA]
    movzx r14, word [rsi + 2]
    cmp r14, 512
    jbe .parse_ok
    mov r14, 512
.parse_ok:
    add r14, rsi
    movzx eax, byte [rsi + 5]
    mov [usb_cfgval], eax
    xor r13, r13                ; interfaz actual es MSC BOT
    mov dword [usb_ep_in], 0
    mov dword [usb_ep_out], 0
.parse_loop:
    cmp rsi, r14
    jae .parse_done
    cmp byte [rsi], 0
    je .parse_done
    cmp byte [rsi + 1], 4
    je .p_iface
    cmp byte [rsi + 1], 5
    je .p_ep
    jmp .p_next
.p_iface:
    xor r13, r13
    cmp byte [rsi + 5], 8       ; Mass Storage
    jne .p_next
    cmp byte [rsi + 6], 6       ; SCSI transparent
    jne .p_next
    cmp byte [rsi + 7], 0x50    ; BOT
    jne .p_next
    mov r13, 1
    movzx eax, byte [rsi + 2]
    mov [usb_iface], eax
    jmp .p_next
.p_ep:
    test r13, r13
    jz .p_next
    mov al, [rsi + 3]
    and al, 3
    cmp al, 2                   ; bulk
    jne .p_next
    movzx eax, word [rsi + 4]
    and eax, 0x7FF
    test byte [rsi + 2], 0x80
    jz .p_out
    mov [usb_mps_in], eax
    movzx eax, byte [rsi + 2]
    and eax, 0xF
    mov [usb_ep_in], eax
    jmp .p_next
.p_out:
    mov [usb_mps_out], eax
    movzx eax, byte [rsi + 2]
    and eax, 0xF
    mov [usb_ep_out], eax
.p_next:
    movzx eax, byte [rsi]
    add rsi, rax
    jmp .parse_loop
.parse_done:
    cmp dword [usb_ep_in], 0
    je .fail_slot
    cmp dword [usb_ep_out], 0
    je .fail_slot
    mov byte [usb_present], 1   ; desde aqui, fallo = bloqueado
    ; SET_CONFIGURATION
    xor al, al
    mov ah, 9
    mov ebx, [usb_cfgval]
    xor cx, cx
    xor dx, dx
    call qword [rel imp_xh_mk_setup]
    mov dword [r12 + 0xB2], 0
    mov byte [r12 + 0xB6], 0
    call usb_ctrl
    test al, al
    jz .fail_present
    ; GET MAX LUN (opcional; se usa LUN 0)
    mov al, 0xA1
    mov ah, 0xFE
    xor bx, bx
    mov ecx, [usb_iface]
    mov dx, 1
    call qword [rel imp_xh_mk_setup]
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0xD080]
    mov [r12 + 0xAA], rax
    mov dword [r12 + 0xB2], 1
    mov byte [r12 + 0xB6], 1
    call usb_ctrl
    test al, al
    jz .maxlun_done
    mov rax, [r12 + 0xAA]
    mov al, [rax]
    mov [usb_maxlun], al
.maxlun_done:
    ; Configure Endpoint bulk IN/OUT
    call usb_configure_bulk
    test al, al
    jz .fail_present
    call usb_scsi_init
    test al, al
    jz .fail_present
    call usb_verify_mbr
    test al, al
    jz .fail_present
    mov byte [usb_ready], 1
    mov eax, 1
    jmp .out
.fail_present:
    xor eax, eax
    jmp .out
.fail_slot:
    call usb_disable_slot
.fail_clean:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; Input context slot+EP0 con ring EP0 MSC (parchea el de teclado).
usb_build_input:                ; entradas=1
    push rcx
    push rdi
    mov edx, 8
    cmp dword [usb_speed], 3
    jb .mps_ok
    mov edx, 64
    cmp dword [usb_speed], 4
    jb .mps_ok
    mov edx, 512
.mps_ok:
    mov eax, 1
    call qword [rel imp_xh_build_ep0]
    ; EP0 ctx en input + 2*ctxsz; ring ptr en +8
    mov rdi, [r12 + 0x20]
    lea rdi, [rdi + 0x4000]
    mov ecx, [r12 + 0x2C]
    lea rdi, [rdi + rcx*2]
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0xF001]
    mov [rdi + 8], rax
    pop rdi
    pop rcx
    ret

; Configure Endpoint con bulk OUT/IN. -> al=1 ok
usb_configure_bulk:
    push rcx
    push rsi
    push rdi
    push r13
    push r14
    call usb_build_input
    ; entradas = max(DCI) en slot ctx; add flags A0|dci_out|dci_in
    mov eax, [usb_ep_out]
    shl eax, 1                  ; DCI out
    mov r13d, eax
    mov eax, [usb_ep_in]
    shl eax, 1
    inc eax                     ; DCI in
    mov r14d, eax
    mov rdi, [r12 + 0x20]
    lea rdi, [rdi + 0x4000]
    mov ecx, 1                  ; A0
    mov edx, r13d
    bts ecx, edx
    mov edx, r14d
    bts ecx, edx
    mov [rdi + 4], ecx
    mov ecx, [r12 + 0x2C]
    lea rsi, [rdi + rcx]        ; slot ctx
    mov eax, r14d
    cmp eax, r13d
    jae .entries
    mov eax, r13d
.entries:
    ; v5.1: Context Entries del Slot Context = max DCI (el +1 es
    ; del Input Context, no de este campo)
    shl eax, 27
    mov edx, [rsi]
    and edx, 0x07FFFFFF
    or eax, edx
    mov [rsi], eax
    ; EP bulk OUT: ctx indice DCI+1, tipo 2, ring +0xB000
    mov eax, r13d
    inc eax
    imul eax, [r12 + 0x2C]
    lea rdi, [rdi + rax]
    mov dword [rdi], 0
    mov eax, [usb_mps_out]
    shl eax, 16
    or eax, (2 << 3) | (3 << 1)
    mov [rdi + 4], eax
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0xB001]
    mov [rdi + 8], rax
    mov eax, [usb_mps_out]
    mov [rdi + 16], eax
    ; EP bulk IN: tipo 6, ring +0xC000
    mov rdi, [r12 + 0x20]
    lea rdi, [rdi + 0x4000]
    mov eax, r14d
    inc eax
    imul eax, [r12 + 0x2C]
    lea rdi, [rdi + rax]
    mov dword [rdi], 0
    mov eax, [usb_mps_in]
    shl eax, 16
    or eax, (6 << 3) | (3 << 1)
    mov [rdi + 4], eax
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0xC001]
    mov [rdi + 8], rax
    mov eax, [usb_mps_in]
    mov [rdi + 16], eax
    mov rax, [r12 + 0x20]
    lea rax, [rax + 0x4000]
    mov ecx, 12 << 10
    mov edx, [usb_slot]
    shl edx, 24
    or ecx, edx
    call qword [rel imp_xh_cmd]
    pop r14
    pop r13
    pop rdi
    pop rsi
    pop rcx
    ret

; --- Persistencia USB: al=1 ok, 0 MSC presente pero fallo, 2 sin MSC ---
usb_persist_save:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov byte [usb_dbg_kind], 0
    mov byte [usb_dbg_stage], 0
    mov byte [usb_dbg_sync], 0
    mov byte [usb_dbg_retry], 0
    call usb_chunk_reset
    mov byte [usb_sense_key], 0
    mov byte [usb_sense_asc], 0
    mov byte [usb_sense_ascq], 0
    cmp byte [usb_present], 1
    jne .absent
    cmp byte [usb_ready], 1
    jne .not_ready
    mov r12, [rel imp_xh_base]
    call usb_swap_in
    mov byte [usb_dbg_stage], 1
    call usb_verify_mbr         ; guarda antes de escribir
    test al, al
    jz .fail_out
    mov byte [usb_dbg_stage], 2
    mov rax, [r15 + 0x30]       ; arena_used
    add rax, 511
    shr rax, 9
    cmp rax, USB_EPI_HDR_OFF    ; cerebro no pisa zona episodica
    ja .fail_out
    cmp rax, [usb_max_sec]
    ja .fail_out
    mov byte [usb_dbg_stage], 3
    mov r13, rax                ; sectores totales
    xor r14, r14                ; sector offset
.w_loop:
    cmp r14, r13
    jae .sync
    mov rcx, r13
    sub rcx, r14
    mov rsi, r14
    shl rsi, 9
    add rsi, r15
    call usb_pick_chunk         ; adaptativo, sin cruzar 64K
    mov rdx, [usb_persist_lba]
    add rdx, r14
    push rcx
    push rax
    push rdx
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov [usb_chunk_t0], rdx
    pop rdx
    pop rax
    mov al, 0x2A                ; WRITE(10)
    call usb_rw10
    pop rcx
    push rax
    call usb_tune_chunk
    pop rax
    test al, al
    jz .fail_out
    add r14, rcx
    jmp .w_loop
.sync:
    mov byte [usb_dbg_stage], 4
    call usb_cdb_zero
    mov byte [usb_cdb], 0x35    ; SYNCHRONIZE CACHE(10)
    mov byte [usb_dbg_op], 0x35
    mov eax, [usb_persist_lba]  ; LBA+count explicitos (algunos
    bswap eax                   ; pendrives rechazan count=0)
    mov [usb_cdb + 2], eax
    mov eax, r13d
    xchg al, ah
    mov [usb_cdb + 7], ax
    mov byte [usb_bot_cdb_len], 10
    mov dword [usb_bot_len], 0
    mov byte [usb_bot_dir], 0
    call usb_bot
    mov byte [usb_dbg_sync], 1
    test al, al
    jnz .sync_ok
    mov byte [usb_dbg_sync], 2  ; sync rechazado NO invalida los WRITE
.sync_ok:                       ; ya confirmados por CSW (QEMU lo acepta,
    mov byte [usb_dbg_stage], 5 ; flash real a menudo 05/20/00)
    call usb_print_diag         ; diag cerebro limpio (no pisa r12)
    call usb_epi_save           ; Stage 1B, aun con swap_in (slot MSC)
    call usb_swap_out
    mov eax, 1
    jmp .out
.fail_out:
    call usb_swap_out
    call usb_print_diag
    xor eax, eax
    jmp .out
.not_ready:
    mov byte [usb_dbg_stage], 9
    call usb_print_diag
    xor eax, eax
    jmp .out
.absent:
    mov eax, 2
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

usb_persist_load:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov byte [usb_dbg_kind], 1
    mov byte [usb_dbg_stage], 10
    mov byte [usb_dbg_sync], 0
    mov byte [usb_dbg_retry], 0
    call usb_chunk_reset
    mov byte [usb_sense_key], 0
    mov byte [usb_sense_asc], 0
    mov byte [usb_sense_ascq], 0
    cmp byte [usb_present], 1
    jne .absent
    cmp byte [usb_ready], 1
    jne .not_ready
    mov r12, [rel imp_xh_base]
    call usb_swap_in
    call usb_verify_mbr
    test al, al
    jz .fail_out
    mov byte [usb_dbg_stage], 11
    mov r13, [r12 + 0x20]
    lea r13, [r13 + 0xD200]
    mov al, 0x28
    mov rsi, r13
    mov rdx, [usb_persist_lba]
    mov ecx, 1
    call usb_rw10
    test al, al
    jz .fail_out
    mov qword [usb_load_delta], 0 ; delta (0 V70, 10000 V40, 1F200 V39, 23400 V31)
    mov rax, 0x00303756534F4149 ; "IAOSV70"
    cmp [r13], rax
    je .magic_ok
    mov rax, 0x303456534F414900 ; "IAOSV40"
    cmp [r13], rax
    je .magic_v40
    mov rax, 0x393356534F414900 ; "IAOSV39" (v3.9/v3.9b)
    cmp [r13], rax
    je .magic_v39
    mov rax, 0x313356534F414900 ; ARENA_MAGIC_OLD "IAOSV31" (v3.1-v3.8b)
    cmp [r13], rax
    jne .fail_out
    mov qword [usb_load_delta], 0x23400
    jmp .magic_ok
.magic_v40:
    mov qword [usb_load_delta], 0x10000
    jmp .magic_ok
.magic_v39:
    mov qword [usb_load_delta], 0x1F200
.magic_ok:
    mov rax, [r13 + 0x30]       ; arena_used guardado
    mov rcx, 0x26800            ; minimo segun magic (V70 0x26800,
    sub rcx, [usb_load_delta]   ; V40 0x16800, V39 0x7600, V31 0x3400)
    cmp rax, rcx
    jb .fail_out
    add rax, [usb_load_delta]
    mov rcx, [rel imp_arena_bytes]
    mov rcx, [rcx]
    sub rcx, 0x430000           ; usable: no pisar DMA al cargar
    mov rax, [rel imp_arena_bytes]
    cmp qword [rax], 96 * 1024 * 1024
    jb .t2_load_ok
    sub rcx, 32 * 1024 * 1024   ; v7: ni la reserva Tier2
.t2_load_ok:
    mov rax, [r13 + 0x30]
    add rax, [usb_load_delta]
    cmp rax, rcx
    ja .fail_out
    sub rax, [usb_load_delta]
    add rax, 511
    shr rax, 9
    cmp rax, [usb_max_sec]
    ja .fail_out
    mov byte [usb_dbg_stage], 12
    mov r13, rax
    xor r14, r14
.r_loop:
    cmp r14, r13
    jae .recalc
    mov rcx, r13
    sub rcx, r14
    mov rsi, r14
    shl rsi, 9
    add rsi, r15
    add rsi, [usb_load_delta]   ; delta conversion IAOSV31
    call usb_pick_chunk
    mov rdx, [usb_persist_lba]
    add rdx, r14
    push rcx
    push rax
    push rdx
    lfence
    rdtsc
    shl rdx, 32
    or rdx, rax
    mov [usb_chunk_t0], rdx
    pop rdx
    pop rax
    mov al, 0x28                ; READ(10)
    call usb_rw10
    pop rcx
    push rax
    call usb_tune_chunk
    pop rax
    test al, al
    jz .fail_out
    add r14, rcx
    jmp .r_loop
.recalc:
    cmp qword [usb_load_delta], 0
    jne .convert
    call qword [rel imp_arena_recalc]
    jmp .diag_ok
.convert:
    call qword [rel imp_arena_convert]
.diag_ok:
    mov byte [usb_dbg_stage], 13
    call usb_print_diag         ; diag cerebro limpio (no pisa r12)
    call usb_epi_load           ; Stage 1B (si falla, t2_rebuild usa replay 128)
    call usb_swap_out
    mov eax, 1
    jmp .out
.fail_out:
    call usb_swap_out
    call usb_print_diag
    xor eax, eax
    jmp .out
.not_ready:
    mov byte [usb_dbg_stage], 9
    call usb_print_diag
    xor eax, eax
    jmp .out
.absent:
    mov eax, 2
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret


; --- Stage 1B: puente a overlay2 (v8.0-rc1e) ---
; Los helpers usb_epi_rw/save/load del solomillo no caben en
; overlay1 (desborda 327 B sobre 33 libres): la logica vive en
; overlay2 t2_epi_usb_sync (vector 0x1000E0, 1 MiB libre) y
; aqui solo se pasan usb_rw10/usb_pick_chunk/persist/max.
; Sin chequeo de magic ov2: el kernel ya hizo fatal_overlay si
; IAOV2V61 no casa, antes de cualquier persist. CF=1 save/0 load.
; Ojo: usb_bulk pisa rbx, el op no puede vivir en bl entre chunks.
usb_epi_save:
    stc
    jmp usb_epi_go
usb_epi_load:
    clc
usb_epi_go:
    lea ebx, [rel usb_rw10]
    lea esi, [rel usb_pick_chunk]
    mov rdx, [rel usb_persist_lba]
    mov rdi, [rel usb_max_sec]
    jmp qword [0x1000E0]        ; t2_epi_usb_sync

str_usb_none: db "USB MSC: no detectado", 10, 0
str_usb_bad:  db "USB MSC: sin 0xDA", 10, 0
str_usb_ok:   db "USB MSC: OK puerto=", 0
str_usb_slot: db " slot=", 0
str_usb_part: db " persistLBA=", 0

; --- Telemetria v3.8b: una linea tras cada /save o /load por USB ---
usb_print_hex8:                 ; al = byte
    push rax
    push rcx
    push rdx
    movzx ecx, al
    shr eax, 4
    mov rdx, [rel imp_hex_chars]
    mov al, [rdx + rax]
    call qword [rel imp_vga_putchar]
    mov eax, ecx
    and eax, 15
    mov rdx, [rel imp_hex_chars]
    mov al, [rdx + rax]
    call qword [rel imp_vga_putchar]
    pop rdx
    pop rcx
    pop rax
    ret
usb_print_dec8:                 ; al = byte
    movzx eax, al
    call qword [rel imp_vga_print_dec]
    ret
usb_print_diag:
    cmp byte [usb_quiet], 1
    je .quiet
    push rax
    push rcx
    push rsi
    mov al, 0x0E
    call net_attr
    mov rsi, str_diag_save
    cmp byte [usb_dbg_kind], 1
    jne .kind_ok
    mov rsi, str_diag_load
.kind_ok:
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_stage]
    call usb_print_dec8
    mov rsi, str_diag_fase
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_phase]
    call usb_print_dec8
    mov rsi, str_diag_op
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_op]
    call usb_print_hex8
    mov rsi, str_diag_xf
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_xf]
    call usb_print_hex8
    mov rsi, str_diag_csw
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_csw]
    call usb_print_hex8
    mov rsi, str_diag_resid
    call qword [rel imp_vga_print]
    mov eax, [usb_csw_resid]
    call qword [rel imp_vga_print_dec]
    mov rsi, str_diag_sense
    call qword [rel imp_vga_print]
    mov al, [usb_sense_key]
    call usb_print_hex8
    mov al, '/'
    call qword [rel imp_vga_putchar]
    mov al, [usb_sense_asc]
    call usb_print_hex8
    mov al, '/'
    call qword [rel imp_vga_putchar]
    mov al, [usb_sense_ascq]
    call usb_print_hex8
    mov rsi, str_diag_lba
    call qword [rel imp_vga_print]
    mov rax, [usb_dbg_lba]
    call qword [rel imp_vga_print_dec]
    mov rsi, str_diag_sec
    call qword [rel imp_vga_print]
    mov eax, [usb_dbg_sec]
    call qword [rel imp_vga_print_dec]
    mov rsi, str_diag_retry
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_retry]
    call usb_print_dec8
    mov rsi, str_diag_sync
    call qword [rel imp_vga_print]
    mov al, [usb_dbg_sync]
    call usb_print_dec8
    lea rsi, [rel str_diag_chk]     ; lea+dec8: overlay1 justo
    call qword [rel imp_vga_print]
    mov al, [usb_chunk_sec]         ; chk <= 64, cabe en byte
    call usb_print_dec8
    mov al, 10
    call qword [rel imp_vga_putchar]
    pop rsi
    pop rcx
    pop rax
.quiet:
    ret
str_diag_save: db "USB diag save etapa=", 0
str_diag_load: db "USB diag load etapa=", 0
str_diag_fase: db " fase=", 0
str_diag_op:   db " op=", 0
str_diag_xf:   db " xf=", 0
str_diag_csw:  db " csw=", 0
str_diag_resid: db " resid=", 0
str_diag_sense: db " sense=", 0
str_diag_lba:  db " lba=", 0
str_diag_sec:  db " sec=", 0
str_diag_retry: db " retry=", 0
str_diag_sync: db " sync=", 0
str_diag_chk:  db " chk=", 0
