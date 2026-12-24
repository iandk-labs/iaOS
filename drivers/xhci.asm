; drivers/xhci.asm - iaOS Fase C2: xHCI minimo por polling + teclado USB HID boot
; Sin interrupciones: command/event rings sondeados desde kbd_poll_ascii.
; Buffers DMA en la cola de la Arena (reserva 4,125 MiB: scratchpad
; hasta 1023 paginas, carne2), identidad 64 GiB.
[BITS 64]

; Layout DMA relativo a xh_mem (alineado 4096):
;  +0x0000 DCBAA        +0x1000 command ring (64 TRB)
;  +0x2000 event ring (256 TRB)   +0x3000 ERST
;  +0x4000 input context          +0x5000 device context
;  +0x6000 EP0 ring (64)          +0x7000 EP1-IN ring (64)
;  +0x8000 descriptor buffer      +0xA000 report buffers (62 x 64)
;  +0x9000 scratchpad array       +0x10000 scratchpad pages (max 1023)

xh_base:    dq 0
xh_op:      dq 0
xh_rt:      dq 0
xh_db:      dq 0
xh_mem:     dq 0
xh_bdf:     dd 0
xh_ctxsz:   dd 32
xh_maxports: dd 0
xh_slot:    dd 0
xh_port:    dd 0
xh_speed:   dd 0
xh_ep_mps:  dd 8
xh_ep_int:  dd 10
xh_iface:   dd 0
xh_cfgval:  dd 1
xh_ready:   db 0
xh_dbg:     db 0
xh_ep1_on:  db 0
xh_cmd_st:  db 0, 1
xh_evt_st:  db 0, 1
xh_ep0_st:  db 0, 1
xh_ep1_st:  db 0, 1
xh_ev_p:    dq 0
xh_ev_stat: dd 0
xh_ev_ctrl: dd 0
xh_cmd_done: db 0
xh_cmd_code: db 0
xh_cmd_slot: db 0
xh_xf_done: db 0
xh_xf_code: db 0
; Telemetria carne2 (visible en pantalla, ok o no)
xh_scratch: dd 0
xh_hcs1:    dd 0
xh_hcs2:    dd 0
xh_hcc1:    dd 0
xh_usbsts:  dd 0
xh_portsc:  dd 0
xh_devinfo: dd 0                ; VID:PID del ultimo dispositivo leido
xh_devcls:  dd 0                ; clase/sub/protocolo + bMaxPacket0
xh_ctrls:   db 0                ; controladores xHCI intentados
xh_own:     db 0                ; 0 sin USBLEGSUP, 1 OS owned, 2 timeout BIOS
xh_scan:    dd 0, 0, 0          ; bus/dev/func del controlador en curso
xh_kbd_slot: dd 0               ; slot del teclado (v3.7: distinguir eventos MSC)
xh_setup:   dq 0
xh_ctrl_buf: dq 0
xh_ctrl_len: dd 0
xh_ctrl_dir: db 0
xh_prev_rep: times 8 db 0
xh_q:       times 128 db 0
xh_q_head:  db 0
xh_q_tail:  db 0
xh_proto:   db 0                ; +0x141: SET_PROTOCOL boot ok (diag /kbd)
xh_last_usage: db 0             ; +0x142 v4.2 autorepeticion
xh_last_char:  db 0             ; +0x143

; HID usage 0x04..0x38 -> ASCII (sin/con shift)
xh_map_low:
    db 'abcdefghijklmnopqrstuvwxyz1234567890', 10, 27, 8, 9, ' ', '-', '=', '[', ']', '\', 0, ';', 39, '`', ',', '.', '/'
xh_map_hi:
    db 'ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()', 10, 27, 8, 9, ' ', '_', '+', '{', '}', '|', 0, ':', '"', '~', '<', '>', '?'
xh_numpad: db '/*-+',10,'1234567890.','<' ; 0x54..0x64

; Delta ES HID: db usage, sin_shift, con_shift ... 0 (v3.8)
xh_es_hid:
    db 0x35, 0,   0        ; º ª
    db 0x1F, '2', '"'      ; 2 "
    db 0x20, '3', 0        ; 3 ·
    db 0x24, '7', '/'      ; 7 /
    db 0x25, '8', '('      ; 8 (
    db 0x26, '9', ')'      ; 9 )
    db 0x27, '0', '='      ; 0 =
    db 0x2D, 39,  '?'      ; ' ?
    db 0x2E, 0xA1, 0xBF    ; v4.2c tecla ¡/¿: sin Shift ¡, con Shift ¿
    db 0x2F, 5, 6          ; ` ^ muertas
    db 0x30, '+', '*'      ; + *
    db 0x33, 0xF1, 0xD1    ; ñ Ñ Latin-1
    db 0x34, 3, 4          ; ´ ¨ muertas
    db 0x31, 0xE7, 0xC7    ; ç Ç Latin-1
    db 0x36, ',', ';'      ; , ;
    db 0x37, '.', ':'      ; . :
    db 0x38, '-', '_'      ; - _
    db 0x64, '<', '>'      ; < > ISO
    db 0
; AltGr ES HID: db usage, char ... 0
xh_altgr_hid:
    db 0x1E, '|'
    db 0x1F, '@'
    db 0x20, '#'
    db 0x21, '~'
    db 0x35, '\'
    db 0x2F, '['
    db 0x30, ']'
    db 0x31, '}'
    db 0

; --- PCI config (xh_bdf = bus<<16 | dev<<11 | func<<8) ---
xh_pci_read:                    ; ecx=offset -> eax
    push rdx
    mov eax, 0x80000000
    or eax, [xh_bdf]
    and ecx, 0xFC
    or eax, ecx
    mov dx, 0xCF8
    out dx, eax
    mov dx, 0xCFC
    in eax, dx
    pop rdx
    ret
xh_pci_write:                   ; ecx=offset, eax=value
    push rdx
    push rax
    mov eax, 0x80000000
    or eax, [xh_bdf]
    and ecx, 0xFC
    or eax, ecx
    mov dx, 0xCF8
    out dx, eax
    pop rax
    mov dx, 0xCFC
    out dx, eax
    pop rdx
    ret

; --- Encolar TRB: rsi=offset anillo, rdi=&estado(idx,cyc), rax=param,
;     ebx=status, ecx=control sin bit de ciclo. Preserva rax/rbx/rcx. ---
xh_enq:
    push rax
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push r10
    mov r8, [xh_mem]
    add r8, rsi                 ; base anillo
    movzx r9, byte [rdi]        ; idx
    mov r10, r9
    shl r10, 4
    add r10, r8                 ; &TRB
    mov [r10], rax
    mov [r10 + 8], ebx
    movzx edx, byte [rdi + 1]
    or ecx, edx
    mov [r10 + 12], ecx
    inc r9
    cmp r9, 63
    jb .store_idx
    ; Link TRB en la entrada 63, con el ciclo actual, y vuelta a 0
    lea r10, [r8 + 63*16]
    mov [r10], r8
    mov dword [r10 + 8], 0
    mov ecx, (6 << 10) | 2      ; tipo Link + Toggle Cycle
    movzx edx, byte [rdi + 1]
    or ecx, edx
    mov [r10 + 12], ecx
    xor r9, r9
    xor byte [rdi + 1], 1
.store_idx:
    mov [rdi], r9b
    mfence
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

xh_doorbell:                    ; eax=slot, edx=DCI
    push rcx
    mov rcx, [xh_db]
    mov [rcx + rax*4], edx
    mfence
    pop rcx
    ret

; --- Procesar eventos pendientes (no bloqueante) ---
xh_process_events:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    cmp qword [xh_mem], 0
    je .done
.ev_loop:
    mov r8, [xh_mem]
    lea r8, [r8 + 0x2000]
    movzx r9, byte [xh_evt_st]
    mov r10, r9
    shl r10, 4
    add r10, r8                 ; &evento
    mov ecx, [r10 + 12]
    movzx edx, byte [xh_evt_st + 1]
    xor ecx, edx
    test ecx, 1
    jnz .done                   ; ciclo no coincide: no hay evento
    mov rax, [r10]
    mov [xh_ev_p], rax
    mov eax, [r10 + 8]
    mov [xh_ev_stat], eax
    mov eax, [r10 + 12]
    mov [xh_ev_ctrl], eax
    inc r9
    cmp r9, 256
    jb .idx_ok
    xor r9, r9
    xor byte [xh_evt_st + 1], 1
.idx_ok:
    mov [xh_evt_st], r9b
    ; ERDP = siguiente posicion + EHB, limpiar IP
    mov rax, r9
    shl rax, 4
    add rax, r8
    or rax, 8
    mov rdx, [xh_rt]
    mov [rdx + 0x20 + 0x18], rax
    mov dword [rdx + 0x20], 1
    mfence
    mov ecx, [xh_ev_ctrl]
    shr ecx, 10
    and ecx, 0x3F               ; tipo TRB
    cmp ecx, 33
    je .cmd_done
    cmp ecx, 32
    je .xfer
    jmp .ev_loop                ; port status change etc: ignorar
.cmd_done:
    mov eax, [xh_ev_stat]
    shr eax, 24
    mov [xh_cmd_code], al
    mov eax, [xh_ev_ctrl]
    shr eax, 24
    mov [xh_cmd_slot], al
    mov byte [xh_cmd_done], 1
    jmp .ev_loop
.xfer:
    mov ecx, [xh_ev_ctrl]
    shr ecx, 24                 ; slot del evento
    cmp ecx, [xh_kbd_slot]
    jne .xf_store               ; v3.7: transferencia MSC, no informe HID
    mov ecx, [xh_ev_ctrl]
    shr ecx, 16
    and ecx, 0x1F               ; DCI
    cmp ecx, 3
    jne .xf_store
    cmp byte [xh_ep1_on], 1
    je .report
.xf_store:
    mov eax, [xh_ev_stat]
    shr eax, 24
    mov [xh_xf_code], al
    mov byte [xh_xf_done], 1
    jmp .ev_loop
.report:
    call xh_handle_report
    jmp .ev_loop
.done:
    pop r11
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

; Informe HID boot en el buffer del TRB completado: encolar ASCII nuevos
; y reencolar el TRB normal. Usa r8-r11 (ya salvados por el llamador).
xh_handle_report:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rax, [xh_ev_p]
    mov rdx, [xh_mem]
    lea rdx, [rdx + 0x7000]
    sub rax, rdx
    shr rax, 4                  ; indice TRB en anillo EP1
    imul rax, rax, 64
    mov rsi, [xh_mem]
    lea rsi, [rsi + rax + 0xA000] ; buffer del informe
    ; v4.0d: sin heuristica Report ID. El diag en carne (rep=000028..)
    ; probo informe boot normal; la heuristica v4.0c podia comer el
    ; Shift en el hueco al soltar 1 de 2 teclas. Boot protocol manda:
    ; byte0=modificadores (Shift 0x02/0x20), byte2..7=usages.
    xor rcx, rcx                ; posicion tecla 2..7
.key_loop:
    cmp rcx, 6
    jae .copy_prev
    movzx eax, byte [rsi + rcx + 2]
    test al, al
    jz .next_key
    ; ¿ya estaba en el informe anterior?
    xor rdx, rdx
.chk_prev:
    cmp rdx, 6
    jae .is_new
    cmp al, [xh_prev_rep + rdx + 2]
    je .next_key
    inc rdx
    jmp .chk_prev
.is_new:
    mov [xh_last_usage], al
    cmp al, 0x39                ; CapsLock -> centinela 2
    je .caps_key
    cmp al, 0x53                ; NumLock: digitos siempre (sin LED sync)
    je .next_key
    cmp al, 0x50                ; v4.2 editor: flechas/Home/End/Supr
    je .nav_left
    cmp al, 0x4F
    je .nav_right
    cmp al, 0x4A
    je .nav_home
    cmp al, 0x4D
    je .nav_end
    cmp al, 0x4C
    je .nav_del
    cmp al, 0x64                ; v5.1: tecla ISO <> a la principal
    je .main_key                ; (el rango numpad la capturaba y
    cmp al, 0x54                ; con Shift ES nunca salia '>')
    jb .main_key
    cmp al, 0x63
    ja .next_key
    movzx rbx, al
    mov al, [xh_numpad + rbx - 0x54]
    jmp .queue
.main_key:
    cmp al, 0x04
    jb .next_key
    cmp al, 0x64
    ja .next_key
    movzx rbx, al               ; rbx = usage HID
    test byte [rsi], 0x40       ; AltGr (Alt derecho)
    jz .no_altgr
    cmp byte [kbd_layout], 0
    jne .next_key               ; AltGr solo en ES
    push rsi
    mov al, bl
    mov rsi, xh_altgr_hid
    call kbd_altgr_lookup
    pop rsi
    jmp .queue
.no_altgr:
    cmp byte [kbd_layout], 0
    jne .en
    push rsi
    mov al, bl
    xor ah, ah
    test byte [rsi], 0x22       ; shift izq/der
    jz .es_shift_ok
    mov ah, 1
.es_shift_ok:
    mov rsi, xh_es_hid
    call kbd_es_lookup
    pop rsi
    jnc .queue
.en:
    cmp rbx, 0x38
    ja .next_key                ; 0x64 en EN: sin mapa
    sub rbx, 4
    test byte [rsi], 0x22
    jnz .hi
    mov al, [xh_map_low + rbx]
    jmp .queue
.hi:
    mov al, [xh_map_hi + rbx]
    jmp .queue                  ; v4.0d: sin esto caia en .caps_key:
                                ; Shift+letra tragaba la letra y
                                ; togglear Caps (mayusculas siempre)
.nav_left:
    mov al, 0x11
    jmp .queue
.nav_right:
    mov al, 0x12
    jmp .queue
.nav_home:
    mov al, 0x13
    jmp .queue
.nav_end:
    mov al, 0x14
    jmp .queue
.nav_del:
    mov al, 0x15
    jmp .queue
.caps_key:
    mov al, 2
.queue:
    mov [xh_last_char], al
    test al, al
    jz .next_key
    movzx rdx, byte [xh_q_tail]
    mov [xh_q + rdx], al
    inc rdx
    and rdx, 127
    mov [xh_q_tail], dl
.next_key:
    inc rcx
    jmp .key_loop
.copy_prev:
    mov rax, [rsi]
    mov [xh_prev_rep], rax
    ; Reencolar TRB normal sobre el mismo buffer y tocar timbre DCI 3
    mov rax, rsi
    mov ebx, 8
    mov ecx, (1 << 10) | (1 << 5) ; Normal + IOC
    mov rsi, 0x7000
    mov rdi, xh_ep1_st
    call xh_enq
    mov eax, [xh_slot]
    mov edx, 3
    call xh_doorbell
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Sondeo ASCII no bloqueante: AL = tecla o 0. Preserva el resto.
xh_poll_ascii:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    cmp byte [xh_ready], 1
    jne .none
    call xh_process_events
    movzx rax, byte [xh_q_head]
    cmp al, [xh_q_tail]
    je .none
    movzx rbx, byte [xh_q_head]
    mov al, [xh_q + rbx]
    inc rbx
    and rbx, 127
    mov [xh_q_head], bl
    jmp .out
.none:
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

; Esperar flag (rsi=&flag) con timeout. AL=1 ok, 0 timeout.
xh_wait_flag:
    push rcx
    mov rcx, 20000000
.w:
    call xh_process_events
    cmp byte [rsi], 1
    je .ok
    pause
    dec rcx
    jnz .w
    xor eax, eax
    pop rcx
    ret
.ok:
    mov eax, 1
    pop rcx
    ret

; Comando xHCI: rax=param, ecx=control sin ciclo. AL=1 si codigo=1 (exito).
xh_cmd:
    push rbx
    push rsi
    push rdi
    mov byte [xh_cmd_done], 0
    xor ebx, ebx
    mov rsi, 0x1000
    mov rdi, xh_cmd_st
    call xh_enq
    xor eax, eax
    xor edx, edx
    call xh_doorbell
    mov rsi, xh_cmd_done
    call xh_wait_flag
    test al, al
    jz .out
    cmp byte [xh_cmd_code], 1
    je .ok
    xor eax, eax
    jmp .out
.ok:
    mov eax, 1
.out:
    pop rdi
    pop rsi
    pop rbx
    ret

; Transferencia de control EP0 segun xh_setup/xh_ctrl_buf/xh_ctrl_len/xh_ctrl_dir
xh_ctrl:
    push rbx
    push rcx
    push rsi
    push rdi
    mov byte [xh_xf_done], 0
    mov rax, [xh_setup]
    mov ebx, 8
    mov ecx, (2 << 10) | (1 << 6) ; Setup + IDT
    cmp dword [xh_ctrl_len], 0
    je .setup_enq
    cmp byte [xh_ctrl_dir], 1
    je .trt_in
    or ecx, 2 << 16             ; TRT OUT
    jmp .setup_enq
.trt_in:
    or ecx, 3 << 16             ; TRT IN
.setup_enq:
    mov rsi, 0x6000
    mov rdi, xh_ep0_st
    call xh_enq
    cmp dword [xh_ctrl_len], 0
    je .status_trb
    mov rax, [xh_ctrl_buf]
    mov ebx, [xh_ctrl_len]
    mov ecx, 3 << 10            ; Data
    cmp byte [xh_ctrl_dir], 1
    jne .data_enq
    or ecx, 1 << 16             ; DIR IN
.data_enq:
    mov rsi, 0x6000
    mov rdi, xh_ep0_st
    call xh_enq
.status_trb:
    xor rax, rax
    xor ebx, ebx
    mov ecx, (4 << 10) | (1 << 5) ; Status + IOC
    cmp dword [xh_ctrl_len], 0
    je .status_in
    cmp byte [xh_ctrl_dir], 1
    je .status_enq              ; datos IN -> status OUT (DIR=0)
.status_in:
    or ecx, 1 << 16             ; status IN
.status_enq:
    mov rsi, 0x6000
    mov rdi, xh_ep0_st
    call xh_enq
    mov eax, [xh_slot]
    mov edx, 1
    call xh_doorbell
    mov rsi, xh_xf_done
    call xh_wait_flag
    test al, al
    jz .out
    cmp byte [xh_xf_code], 1
    je .ok
    cmp byte [xh_xf_code], 13   ; short packet aceptable
    je .ok
    xor eax, eax
    jmp .out
.ok:
    mov eax, 1
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; Construir setup packet: al=bmReq, ah=bReq, bx=wValue, cx=wIndex, dx=wLength
xh_mk_setup:
    mov [xh_setup], al
    mov [xh_setup + 1], ah
    mov [xh_setup + 2], bx
    mov [xh_setup + 4], cx
    mov [xh_setup + 6], dx
    ret

; Limpiar contexto de entrada y rellenar slot+EP0 (eax=entradas, edx=mps EP0)
xh_build_input_ep0:
    push rcx
    push rdi
    push r8
    push r9
    mov r8d, eax                ; entradas
    mov r9d, edx                ; mps EP0
    mov rdi, [xh_mem]
    lea rdi, [rdi + 0x4000]
    push rdi
    xor rax, rax
    mov rcx, 128
    cld
    rep stosq
    pop rdi
    mov dword [rdi + 4], 3      ; Add flags A0|A1
    mov ecx, [xh_ctxsz]
    lea rdi, [rdi + rcx]        ; slot context
    mov eax, r8d
    shl eax, 27
    mov ecx, [xh_speed]
    shl ecx, 20
    or eax, ecx
    mov [rdi], eax
    mov eax, [xh_port]
    shl eax, 16
    mov [rdi + 4], eax
    mov ecx, [xh_ctxsz]
    lea rdi, [rdi + rcx]        ; EP0 context
    mov eax, r9d
    shl eax, 16
    or eax, (4 << 3) | (3 << 1) ; control, CErr=3
    mov [rdi + 4], eax
    mov rax, [xh_mem]
    lea rax, [rax + 0x6001]     ; anillo EP0 | DCS
    mov [rdi + 8], rax
    mov dword [rdi + 16], 8     ; avg TRB len
    pop r9
    pop r8
    pop rdi
    pop rcx
    ret

; Retardo aproximado: eax=ms (TSC, ~3 GHz; basta para USB)
xh_delay_ms:
    push rax
    push rcx
    push rdx
    push r8
    push r9
    mov r9d, eax
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov r8, r9
    imul r8, r8, 3000000
    add r8, rax                 ; limite TSC
.w:
    pause
    rdtsc
    shl rdx, 32
    or rax, rdx
    cmp rax, r8
    jb .w
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rax
    ret

; Ownership handoff USBLEGSUP (xECP id=1): pedir OS owned, esperar a
; que BIOS suelte, apagar SMI de legacy support. r15=base cap.
xh_ownership:
    push rax
    push rcx
    push rdx
    push rsi
    mov byte [xh_own], 0
    mov eax, [r15 + 0x10]       ; HCCPARAMS1
    shr eax, 16                 ; xECP offset (dwords)
    test eax, eax
    jz .done
    shl eax, 2
    lea rsi, [r15 + rax]
    mov rcx, 64
.walk:
    mov eax, [rsi]
    mov edx, eax
    and edx, 0xFF
    cmp edx, 1                  ; USB Legacy Support
    je .legsup
    shr eax, 8
    and eax, 0xFF               ; next offset (dwords)
    test eax, eax
    jz .done
    shl eax, 2
    add rsi, rax
    dec rcx
    jnz .walk
    jmp .done
.legsup:
    or dword [rsi], 1 << 24     ; HC OS Owned Semaphore
    mov rcx, 10000000
.wait_bios:
    test dword [rsi], 1 << 16   ; HC BIOS Owned Semaphore
    jz .owned
    pause
    dec rcx
    jnz .wait_bios
    mov byte [xh_own], 2
    jmp .ctl
.owned:
    mov byte [xh_own], 1
.ctl:
    mov dword [rsi + 4], 0      ; USBLEGCTLSTS: sin SMI
.done:
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; Reset de puerto: r13=&PORTSC, eax=bit (4=PR, 31=WPR). AL=1 si PED.
; Ojo: PED es RW1S (escribir 1 deshabilita): nunca devolverlo a 1.
xh_port_reset:
    push rcx
    push rdx
    push r8
    mov ecx, eax
    mov eax, [r13]
    and eax, ~0xFE0012          ; sin cambios, sin PED, sin PR
    bts eax, ecx
    mov [r13], eax
    rdtsc
    shl rdx, 32
    or rax, rdx
    lea r8, [rax + 1500000000]  ; ~500 ms
.w:
    test dword [r13], (1 << 21) | (1 << 19) ; PRC o WRC
    jnz .done_wait
    pause
    rdtsc
    shl rdx, 32
    or rax, rdx
    cmp rax, r8
    jb .w
.done_wait:
    mov eax, [r13]
    and eax, ~0xFE0012
    or eax, 0xFE0000            ; limpiar bits de cambio (RW1C)
    mov [r13], eax
    mov eax, 20
    call xh_delay_ms            ; recuperacion tras reset
    xor eax, eax
    test dword [r13], 2         ; PED
    jz .out
    mov eax, 1
.out:
    pop r8
    pop rdx
    pop rcx
    ret

; Inicializar xHCI y buscar teclado HID boot. AL=1 si listo.
xhci_init:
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
    push r15
    mov byte [xh_ctrls], 0

    ; --- Descubrimiento PCI clase 0C0330 ---
    xor r12, r12                ; bus
.scan_bus:
    xor r13, r13                ; dev
.scan_dev:
    xor r14, r14                ; func
.scan_func:
    mov eax, r12d
    shl eax, 16
    mov edx, r13d
    shl edx, 11
    or eax, edx
    mov edx, r14d
    shl edx, 8
    or eax, edx
    mov [xh_bdf], eax
    xor ecx, ecx
    call xh_pci_read
    cmp ax, 0xFFFF
    je .next_func
    mov ecx, 8
    call xh_pci_read
    shr eax, 8
    cmp eax, 0x0C0330
    je .found
.next_func:
    inc r14
    cmp r14, 8
    jb .scan_func
    inc r13
    cmp r13, 32
    jb .scan_dev
    inc r12
    cmp r12, 256
    jb .scan_bus
    jmp .fail_all

.found:
    mov [xh_scan], r12d
    mov [xh_scan + 4], r13d
    mov [xh_scan + 8], r14d
    inc byte [xh_ctrls]
    mov byte [xh_ready], 0
    mov byte [xh_ep1_on], 0
    mov byte [xh_cmd_code], 0
    mov byte [xh_xf_code], 0
    mov dword [xh_slot], 0
    mov dword [xh_port], 0
    mov dword [xh_speed], 0
    mov dword [xh_portsc], 0
    mov dword [xh_devinfo], 0
    mov dword [xh_devcls], 0
    mov qword [xh_op], 0
    mov word [xh_cmd_st], 0x0100
    mov word [xh_evt_st], 0x0100
    mov word [xh_ep0_st], 0x0100
    mov word [xh_ep1_st], 0x0100
    mov byte [xh_q_head], 0
    mov byte [xh_q_tail], 0
    mov qword [xh_prev_rep], 0
    mov byte [xh_dbg], 1
    mov ecx, 0x10
    call xh_pci_read
    mov r15d, eax
    and r15, ~0xF
    test eax, 4                 ; BAR 64-bit?
    jz .bar_ok
    mov ecx, 0x14
    call xh_pci_read
    mov eax, eax
    shl rax, 32
    or r15, rax
.bar_ok:
    mov byte [xh_dbg], 11
    test r15, r15
    jz .ctrl_fail
    mov [xh_base], r15
    mov ecx, 4
    call xh_pci_read
    or eax, 6                   ; Memory Space + Bus Master
    mov ecx, 4
    call xh_pci_write
    mov byte [xh_dbg], 19
    ; Pagina MMIO sin cache (PWT|PCD). OVMF puede asignar el BAR 64-bit
    ; por encima de la identidad 64 GiB (visto: 768 GiB): en ese caso se
    ; mapea la ventana de 1 GiB que lo contiene con PDPT/PD en 0x12000/0x13000.
    mov rax, r15
    shr rax, 21
    cmp rax, 32768
    jae .map_high_bar
    or qword [0x20000 + rax*8], 0x18
    jmp .bar_mapped
.map_high_bar:
    push rdi
    push rcx
    ; v3.6-carne: no pisar un PDPT ya instalado (identidad 0x11000 si
    ; BAR en 64..512 GiB, o el del FB GOP alto): reutilizarlo.
    mov rax, r15
    shr rax, 39                 ; indice PML4
    mov rcx, [0x10000 + rax*8]
    test rcx, rcx
    jnz .have_pdpt
    push rax
    mov rdi, 0x12000
    xor rax, rax
    mov rcx, 512
    cld
    rep stosq
    pop rax
    mov qword [0x10000 + rax*8], 0x12003
    mov rcx, 0x12003
.have_pdpt:
    cld
    and rcx, ~0xFFF             ; base PDPT existente
    mov rax, r15
    shr rax, 30
    and rax, 511                ; indice PDPT
    mov qword [rcx + rax*8], 0x13003
    mov rax, r15
    and rax, ~0x3FFFFFFF        ; base ventana 1 GiB
    or rax, 0x83 | 0x18
    mov rdi, 0x13000
    mov rcx, 512
.map_pd:
    mov [rdi], rax
    add rax, 0x200000
    add rdi, 8
    dec rcx
    jnz .map_pd
    pop rcx
    pop rdi
.bar_mapped:
    mov rax, cr3
    mov cr3, rax
    mov byte [xh_dbg], 20
    movzx eax, byte [r15]       ; CAPLENGTH
    lea rax, [r15 + rax]
    mov [xh_op], rax
    mov byte [xh_dbg], 17
    mov eax, [r15 + 4]          ; HCSPARAMS1
    mov [xh_hcs1], eax
    mov eax, [r15 + 8]          ; HCSPARAMS2
    mov [xh_hcs2], eax
    mov eax, [r15 + 4]
    mov edx, eax
    shr edx, 24
    mov [xh_maxports], edx
    mov eax, [r15 + 0x10]       ; HCCPARAMS1
    mov [xh_hcc1], eax
    test eax, 4                 ; CSZ
    jz .ctx32
    mov dword [xh_ctxsz], 64
.ctx32:
    mov eax, [r15 + 0x14]       ; DBOFF
    and eax, ~3
    lea rax, [r15 + rax]
    mov [xh_db], rax
    mov eax, [r15 + 0x18]       ; RTSOFF
    and eax, ~0x1F
    lea rax, [r15 + rax]
    mov [xh_rt], rax
    call xh_ownership

    ; --- Buffers DMA: cola de la Arena, 4,0625 MiB ---
    mov rax, [ia_arena_base]
    add rax, [ia_arena_bytes]
    sub rax, 0x410000
    and rax, ~0xFFF
    mov [xh_mem], rax
    mov rdi, rax
    xor rax, rax
    mov rcx, 0x82000
    cld
    rep stosq

    mov byte [xh_dbg], 18
    mov rsi, [xh_op]
    ; Esperar CNR=0
    mov rcx, 10000000
.wait_cnr:
    test dword [rsi + 4], 1 << 11
    jz .cnr_ok
    pause
    dec rcx
    jnz .wait_cnr
    jmp .ctrl_fail
.cnr_ok:
    mov byte [xh_dbg], 12
    ; Halt si esta corriendo
    and dword [rsi], ~1
    mov rcx, 10000000
.wait_hch:
    test dword [rsi + 4], 1
    jnz .halted
    pause
    dec rcx
    jnz .wait_hch
    jmp .ctrl_fail
.halted:
    mov byte [xh_dbg], 13
    or dword [rsi], 2           ; HCRST
    mov rcx, 10000000
.wait_rst:
    test dword [rsi], 2
    jz .rst_done
    pause
    dec rcx
    jnz .wait_rst
    jmp .ctrl_fail
.rst_done:
    mov byte [xh_dbg], 14
    mov rcx, 10000000
.wait_cnr2:
    test dword [rsi + 4], 1 << 11
    jz .cnr2_ok
    pause
    dec rcx
    jnz .wait_cnr2
    jmp .ctrl_fail
.cnr2_ok:
    mov byte [xh_dbg], 15
    ; CONFIG: MaxSlotsEn = min(maxslots, 8)
    mov eax, [r15 + 4]
    and eax, 0xFF
    cmp eax, 8
    jbe .slots_ok
    mov eax, 8
.slots_ok:
    mov [rsi + 0x38], eax
    ; Scratchpad si el controlador lo pide (max 16 paginas en la reserva)
    mov eax, [r15 + 8]          ; HCSPARAMS2
    mov edx, eax
    shr edx, 21
    and edx, 0x1F
    shr eax, 27
    and eax, 0x1F
    shl eax, 5
    or eax, edx                 ; total scratchpad buffers
    mov [xh_scratch], eax
    cmp eax, 1023
    ja .ctrl_fail
    test eax, eax
    jz .no_scratch
    mov rcx, rax
    mov rdi, [xh_mem]
    lea rdx, [rdi + 0x9000]     ; array
    lea rax, [rdi + 0x10000]    ; paginas
    mov [rdi], rdx              ; DCBAA[0]
.scratch_loop:
    mov [rdx], rax
    add rdx, 8
    add rax, 0x1000
    dec rcx
    jnz .scratch_loop
.no_scratch:
    mov rax, [xh_mem]
    mov [rsi + 0x30], rax       ; DCBAAP
    lea rax, [rax + 0x1001]
    mov [rsi + 0x18], rax       ; CRCR | RCS
    mov rax, [xh_mem]
    lea rdx, [rax + 0x3000]
    lea rax, [rax + 0x2000]
    mov [rdx], rax              ; ERST[0].base
    mov dword [rdx + 8], 256    ; ERST[0].size
    mov rdi, [xh_rt]
    mov dword [rdi + 0x20 + 8], 1 ; ERSTSZ
    mov rax, [xh_mem]
    lea rax, [rax + 0x2008]
    mov [rdi + 0x20 + 0x18], rax ; ERDP | EHB
    mov rax, [xh_mem]
    lea rax, [rax + 0x3000]
    mov [rdi + 0x20 + 0x10], rax ; ERSTBA
    mov dword [rdi + 0x20], 0   ; IMAN: interrupciones apagadas (polling)
    mov dword [rsi + 0x14], 0xFFFF ; DNCTRL
    mov byte [xh_dbg], 16
    or dword [rsi], 1           ; RS=1
    mov rcx, 10000000
.wait_run:
    test dword [rsi + 4], 1
    jz .running
    pause
    dec rcx
    jnz .wait_run
    jmp .ctrl_fail
.running:
    mov byte [xh_dbg], 2

    ; --- Enumerar puertos raiz buscando teclado HID boot ---
    ; Alimentar todos los puertos primero (CCS puede no verse sin PP)
    mov r12d, 1
.pp_loop:
    cmp r12d, [xh_maxports]
    ja .pp_done
    mov rsi, [xh_op]
    mov eax, r12d
    dec eax
    shl eax, 4
    lea r13, [rsi + rax + 0x400]
    test dword [r13], 1 << 9    ; PP
    jnz .pp_next
    mov eax, [r13]
    and eax, ~0xFE0012
    or eax, 1 << 9
    mov [r13], eax
.pp_next:
    inc r12d
    jmp .pp_loop
.pp_done:
    mov eax, 100
    call xh_delay_ms            ; estabilizacion VBUS/dispositivos
    mov r12d, 1                 ; puerto
.port_loop:
    cmp r12d, [xh_maxports]
    ja .ctrl_fail
    mov rsi, [xh_op]
    mov eax, r12d
    dec eax
    shl eax, 4
    lea r13, [rsi + rax + 0x400] ; PORTSC
    test dword [r13], 1         ; CCS
    jz .next_port
    mov eax, [r13]
    mov [xh_portsc], eax
    mov eax, 4                  ; PR (USB2 y USB3)
    call xh_port_reset
    test al, al
    jnz .port_enabled
    mov eax, 31                 ; WPR: warm reset (USB3 atascado)
    call xh_port_reset
    test al, al
    jz .next_port
.port_enabled:
    mov eax, [r13]
    mov [xh_portsc], eax
    shr eax, 10
    and eax, 0xF
    mov [xh_speed], eax
    mov [xh_port], r12d

    mov byte [xh_dbg], 3
    ; Enable Slot
    xor rax, rax
    mov ecx, 9 << 10
    call xh_cmd
    test al, al
    jz .next_port
    movzx eax, byte [xh_cmd_slot]
    mov [xh_slot], eax
    ; DCBAA[slot] = device context
    mov rdx, [xh_mem]
    lea rcx, [rdx + 0x5000]
    mov [rdx + rax*8], rcx
    ; Address Device (mps EP0 segun velocidad)
    mov edx, 8
    cmp dword [xh_speed], 3
    jb .mps_ok
    mov edx, 64
    cmp dword [xh_speed], 4
    jb .mps_ok
    mov edx, 512
.mps_ok:
    mov eax, 1
    call xh_build_input_ep0
    mov rax, [xh_mem]
    lea rax, [rax + 0x4000]
    mov ecx, 11 << 10
    mov edx, [xh_slot]
    shl edx, 24
    or ecx, edx
    call xh_cmd
    test al, al
    jz .disable_slot

    mov byte [xh_dbg], 4
    ; GET_DESCRIPTOR device (18 B)
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0100
    xor cx, cx
    mov dx, 18
    call xh_mk_setup
    mov rax, [xh_mem]
    lea rax, [rax + 0x8000]
    mov [xh_ctrl_buf], rax
    mov dword [xh_ctrl_len], 18
    mov byte [xh_ctrl_dir], 1
    call xh_ctrl
    test al, al
    jz .disable_slot
    mov rsi, [xh_ctrl_buf]
    mov eax, [rsi + 8]          ; VID:PID
    mov [xh_devinfo], eax
    mov eax, [rsi + 4]          ; clase/sub/proto/bMaxPacket0
    mov [xh_devcls], eax
    mov byte [xh_dbg], 41
    ; GET_DESCRIPTOR config (9 B, luego total)
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0200
    xor cx, cx
    mov dx, 9
    call xh_mk_setup
    mov dword [xh_ctrl_len], 9
    call xh_ctrl
    test al, al
    jz .disable_slot
    mov byte [xh_dbg], 42
    mov rsi, [xh_ctrl_buf]
    movzx edx, word [rsi + 2]   ; wTotalLength
    cmp edx, 512
    jbe .cfg_len_ok
    mov edx, 512
.cfg_len_ok:
    push rdx
    mov al, 0x80
    mov ah, 6
    mov bx, 0x0200
    xor cx, cx
    call xh_mk_setup            ; dx ya es wLength
    pop rdx
    mov [xh_ctrl_len], edx
    call xh_ctrl
    test al, al
    jz .disable_slot

    mov byte [xh_dbg], 5
    ; Parsear config: interfaz HID boot teclado + endpoint interrupt IN
    mov rsi, [xh_ctrl_buf]
    movzx r14, word [rsi + 2]
    cmp r14, 512
    jbe .parse_len_ok
    mov r14, 512
.parse_len_ok:
    add r14, rsi                ; fin
    movzx eax, byte [rsi + 5]
    mov [xh_cfgval], eax
    xor r15, r15                ; flag: interfaz actual es teclado
    mov dword [xh_ep_mps], 0
.parse_loop:
    cmp rsi, r14
    jae .parse_done
    movzx eax, byte [rsi]       ; bLength
    test eax, eax
    jz .parse_done
    cmp byte [rsi + 1], 4       ; interface
    je .p_iface
    cmp byte [rsi + 1], 5       ; endpoint
    je .p_ep
    jmp .p_next
.p_iface:
    xor r15, r15
    cmp byte [rsi + 5], 3       ; HID
    jne .p_next
    cmp byte [rsi + 6], 1       ; boot
    jne .p_next
    cmp byte [rsi + 7], 1       ; teclado
    jne .p_next
    mov r15, 1
    movzx eax, byte [rsi + 2]
    mov [xh_iface], eax
    jmp .p_next
.p_ep:
    test r15, r15
    jz .p_next
    test byte [rsi + 2], 0x80   ; IN
    jz .p_next
    mov al, [rsi + 3]
    and al, 3
    cmp al, 3                   ; interrupt
    jne .p_next
    movzx eax, word [rsi + 4]
    and eax, 0x7FF
    mov [xh_ep_mps], eax
    movzx eax, byte [rsi + 6]
    mov [xh_ep_int], eax
.p_next:
    movzx eax, byte [rsi]
    add rsi, rax
    jmp .parse_loop
.parse_done:
    cmp dword [xh_ep_mps], 0
    je .disable_slot

    mov byte [xh_dbg], 6
    ; SET_CONFIGURATION
    xor al, al
    mov ah, 9
    mov ebx, [xh_cfgval]
    xor cx, cx
    xor dx, dx
    call xh_mk_setup
    mov dword [xh_ctrl_len], 0
    mov byte [xh_ctrl_dir], 0
    call xh_ctrl
    test al, al
    jz .disable_slot
    ; SET_PROTOCOL boot (opcional, ignorar fallo)
    mov al, 0x21
    mov ah, 0x0B
    xor bx, bx
    mov ecx, [xh_iface]
    xor dx, dx
    call xh_mk_setup
    call xh_ctrl
    mov byte [rel xh_proto], al ; v4.0c: diag /kbd (boot aceptado?)
    ; SET_IDLE 0: informar solo cuando cambia (opcional)
    mov al, 0x21
    mov ah, 0x0A
    xor bx, bx
    mov ecx, [xh_iface]
    xor dx, dx
    call xh_mk_setup
    call xh_ctrl

    mov byte [xh_dbg], 7
    ; Configure Endpoint: input ctx con slot(entradas=3) + EP1-IN (DCI 3)
    mov edx, 8
    cmp dword [xh_speed], 3
    jb .mps2_ok
    mov edx, 64
    cmp dword [xh_speed], 4
    jb .mps2_ok
    mov edx, 512
.mps2_ok:
    mov eax, 3
    call xh_build_input_ep0
    mov rdi, [xh_mem]
    lea rdi, [rdi + 0x4000]
    mov dword [rdi + 4], 9      ; Add flags A0|A3
    mov ecx, [xh_ctxsz]
    lea rdi, [rdi + rcx]        ; slot
    lea rdi, [rdi + rcx*2]
    lea rdi, [rdi + rcx]        ; EP1-IN context: indice DCI+1=4 en input ctx
    ; Intervalo xHCI: HS/SS bInterval es exponente; FS/LS es ms
    mov eax, [xh_ep_int]
    cmp dword [xh_speed], 3
    jae .int_hs
    xor edx, edx                ; log2(ms)
.int_log:
    cmp eax, 1
    jbe .int_fs
    shr eax, 1
    inc edx
    jmp .int_log
.int_fs:
    lea eax, [rdx + 3]
    jmp .int_ok
.int_hs:
    dec eax
    jns .int_ok
    xor eax, eax
.int_ok:
    cmp eax, 15
    jbe .int_cap
    mov eax, 15
.int_cap:
    shl eax, 16
    mov [rdi], eax
    mov eax, [xh_ep_mps]
    shl eax, 16
    or eax, (7 << 3) | (3 << 1) ; interrupt IN, CErr=3
    mov [rdi + 4], eax
    mov rax, [xh_mem]
    lea rax, [rax + 0x7001]     ; anillo EP1 | DCS
    mov [rdi + 8], rax
    mov eax, [xh_ep_mps]
    shl eax, 16
    or eax, 8
    mov [rdi + 16], eax
    mov rax, [xh_mem]
    lea rax, [rax + 0x4000]
    mov ecx, 12 << 10
    mov edx, [xh_slot]
    shl edx, 24
    or ecx, edx
    call xh_cmd
    test al, al
    jz .disable_slot

    mov byte [xh_dbg], 8
    ; Encolar 62 TRB normales de informe y activar
    mov byte [xh_ep1_on], 1
    xor r14, r14
.queue_rep:
    mov rax, [xh_mem]
    lea rax, [rax + 0xA000]
    mov rdx, r14
    shl rdx, 6
    add rax, rdx
    mov ebx, 8
    mov ecx, (1 << 10) | (1 << 5)
    mov rsi, 0x7000
    mov rdi, xh_ep1_st
    call xh_enq
    inc r14
    cmp r14, 62
    jb .queue_rep
    mov eax, [xh_slot]
    mov edx, 3
    call xh_doorbell
    mov rax, [xh_op]
    mov eax, [rax + 4]
    mov [xh_usbsts], eax
    mov eax, [xh_slot]
    mov [xh_kbd_slot], eax
    mov byte [xh_ready], 1
    mov eax, 1
    jmp .out

.disable_slot:
    xor rax, rax
    mov ecx, 10 << 10
    mov edx, [xh_slot]
    shl edx, 24
    or ecx, edx
    call xh_cmd
.next_port:
    inc r12d
    jmp .port_loop
.ctrl_fail:
    cmp qword [xh_op], 0
    je .next_ctrl
    mov rax, [xh_op]
    mov eax, [rax + 4]
    mov [xh_usbsts], eax
.next_ctrl:
    mov r12d, [xh_scan]
    mov r13d, [xh_scan + 4]
    mov r14d, [xh_scan + 8]
    inc r14
    cmp r14, 8
    jb .scan_func
    inc r13
    cmp r13, 32
    jb .scan_dev
    inc r12
    cmp r12, 256
    jb .scan_bus
.fail_all:
    xor eax, eax
.out:
    pop r15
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

; --- Telemetria en pantalla (siempre, haya teclado o no) ---
xh_t_dec:                       ; rsi=etiqueta, eax=valor
    push rax
    call vga_print
    pop rax
    mov eax, eax
    call vga_print_dec
    ret
xh_t_hex:                       ; rsi=etiqueta, eax=valor 32 bits
    push rax
    push rbx
    push rcx
    push rax
    call vga_print
    pop rax
    mov rcx, 8
.l:
    rol eax, 4
    mov ebx, eax
    and ebx, 0xF
    push rax
    mov al, [hex_chars + rbx]
    call vga_putchar
    pop rax
    dec rcx
    jnz .l
    pop rcx
    pop rbx
    pop rax
    ret
xh_telemetry:
    push rax
    push rsi
    mov byte [vga_attr], 0x0E
    mov rsi, xh_str_diag
    movzx eax, byte [xh_ctrls]
    call xh_t_dec
    mov rsi, xh_str_etapa
    movzx eax, byte [xh_dbg]
    call xh_t_dec
    mov rsi, xh_str_cmd
    movzx eax, byte [xh_cmd_code]
    call xh_t_dec
    mov rsi, xh_str_xf
    movzx eax, byte [xh_xf_code]
    call xh_t_dec
    mov rsi, xh_str_scr
    mov eax, [xh_scratch]
    call xh_t_dec
    mov rsi, xh_str_ports
    mov eax, [xh_maxports]
    call xh_t_dec
    mov rsi, xh_str_slot
    mov eax, [xh_slot]
    call xh_t_dec
    mov rsi, xh_str_port
    mov eax, [xh_port]
    call xh_t_dec
    mov rsi, xh_str_spd
    mov eax, [xh_speed]
    call xh_t_dec
    mov rsi, xh_str_own
    movzx eax, byte [xh_own]
    call xh_t_dec
    mov al, 10
    call vga_putchar
    mov rsi, xh_str_bar
    call vga_print
    mov rax, [xh_base]
    call vga_print_hex64
    mov rsi, xh_str_hcs1
    mov eax, [xh_hcs1]
    call xh_t_hex
    mov rsi, xh_str_hcs2
    mov eax, [xh_hcs2]
    call xh_t_hex
    mov rsi, xh_str_hcc1
    mov eax, [xh_hcc1]
    call xh_t_hex
    mov al, 10
    call vga_putchar
    mov rsi, xh_str_sts
    mov eax, [xh_usbsts]
    call xh_t_hex
    mov rsi, xh_str_psc
    mov eax, [xh_portsc]
    call xh_t_hex
    mov rsi, xh_str_dev
    mov eax, [xh_devinfo]
    call xh_t_hex
    mov rsi, xh_str_cls
    mov eax, [xh_devcls]
    call xh_t_hex
    mov al, 10
    call vga_putchar
    pop rsi
    pop rax
    ret
xh_str_diag:  db " xHCI ctrl=", 0
xh_str_etapa: db " et=", 0
xh_str_cmd:   db " cmd=", 0
xh_str_xf:    db " xf=", 0
xh_str_scr:   db " scr=", 0
xh_str_ports: db " prt=", 0
xh_str_slot:  db " slot=", 0
xh_str_port:  db " por=", 0
xh_str_spd:   db " spd=", 0
xh_str_own:   db " own=", 0
xh_str_bar:   db " bar=", 0
xh_str_hcs1:  db " h1=", 0
xh_str_hcs2:  db " h2=", 0
xh_str_hcc1:  db " hc=", 0
xh_str_sts:   db " sts=", 0
xh_str_psc:   db " psc=", 0
xh_str_dev:   db " vp=", 0
xh_str_cls:   db " cls=", 0
