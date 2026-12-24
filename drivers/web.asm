; drivers/web.asm - iaOS v4.5: NIC Realtek + /net diag + TCP/HTTP + corpus web
; TCP cliente polling, HTTP/1.1 GET; /webs = TLS 1.3 (drivers/tls.asm).
; /web[s] host[:puerto][/ruta] muestra texto; /web[s]corpus lo incorpora con
; el mismo tribunal que /corpus (prompt conocido no se pisa).

rtl_rx_off:  dw 0
rtl_tx_idx:  db 0
rtl_rx_ready: db 0
rtl_rx_len:  dw 0
rtl_stage:   db 0               ; v4.5b telemetria init RTL816x
rtl_link:    db 0
rtl_bmcr:    dw 0
rtl_aldps:   dw 0               ; v4.5c a43/10 antes de limpiar ALDPS
rtl_tx_ok:   dw 0
rtl_tx_to:   dw 0
rtl_rx_cnt:  dw 0
web_mode:    db 0               ; 0=/web 1=/webcorpus 2=/webs 3=/webscorpus
web_tls:     db 0
web_err_shown: db 0
web_redir:   db 0
web_redir_buf: times 768 db 0
tcp_raw_mode: db 0
web_host     equ 0x71400        ; scratch FS_QLIST (libre fuera de corpus)
web_path     equ 0x71480
; v4.5g dump ultimo RX + contadores por tipo
last_len:    dw 0
last_typ:    dw 0
last_proto:  db 0
last_sp:     dw 0
last_dp:     dw 0
last_src:    times 6 db 0
cnt_arp:     db 0
cnt_ip:      db 0
cnt_u68:     db 0
cnt_oth:     db 0
web_port:    dw 80
web_ip:      dd 0
tcp_seq:     dd 0
tcp_ack:     dd 0
tcp_sport:   dw 49152
web_len:     dq 0
web_status:  dd 0
tcp_rx_len:  dd 0               ; v5.1: longitud trama RX en curso

; ---------- Realtek comun ----------
rtl_pci_io:                         ; -> al ok, net_io puesto
    mov ecx, 0x10
    call qword [rel imp_xh_pci_read]
    test al, 1
    jz .fail
    and eax, ~3
    test eax, eax
    jz .fail
    mov [net_io], ax
    mov ecx, 4
    call qword [rel imp_xh_pci_read]
    or eax, 7                       ; IO + Mem + BusMaster
    mov ecx, 4
    call qword [rel imp_xh_pci_write]
    mov al, 1
    ret
.fail:
    xor eax, eax
    ret

rtl_out8:                           ; ecx=reg, al=valor (preserva todo)
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    out dx, al
    pop rdx
    ret
rtl_out16:
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    out dx, ax
    pop rdx
    ret
rtl_out32:
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    out dx, eax
    pop rdx
    ret
rtl_in8:                            ; ecx=reg -> al
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    in al, dx
    pop rdx
    ret
rtl_in16:
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    in ax, dx
    pop rdx
    ret
rtl_in32:
    push rdx
    movzx edx, word [net_io]
    add edx, ecx
    in eax, dx
    pop rdx
    ret
rtl_mac_read:
    push rcx
    xor ecx, ecx
.loop:
    push rcx
    call rtl_in8
    pop rcx
    mov [net_mac + rcx], al
    inc ecx
    cmp ecx, 6
    jb .loop
    pop rcx
    ret
rtl_reset_wait:                     ; Cmd 0x37 bit4
    push rax
    push rcx
    mov ecx, 100000
.loop:
    push rcx
    mov ecx, 0x37
    call rtl_in8
    pop rcx
    test al, 0x10
    jz .done
    pause
    dec ecx
    jnz .loop
.done:
    pop rcx
    pop rax
    ret
; PHY via PHYAR 0x60: leer reg ecx -> ax; escribir ecx=reg, ax=valor
rtl_phyar_wait:                     ; r9b=bit31 esperado; pisa r8
    mov edx, 100000
.w:
    mov ecx, 0x60
    call rtl_in32
    bt eax, 31
    setc r8b
    cmp r8b, r9b
    je .done
    pause
    dec edx
    jnz .w
.done:
    ret
rtl_phy_read:                       ; cl=reg -> ax
    push rcx
    push rdx
    movzx eax, cl
    shl eax, 16
    mov ecx, 0x60
    call rtl_out32
    mov r9b, 1
    call rtl_phyar_wait
    pop rdx
    pop rcx
    ret
rtl_phy_write:                      ; cl=reg, ax=valor
    push rcx
    push rdx
    movzx edx, ax
    movzx eax, cl
    shl eax, 16
    or eax, edx
    or eax, 0x80000000
    mov ecx, 0x60
    call rtl_out32
    xor r9d, r9d
    call rtl_phyar_wait
    pop rdx
    pop rcx
    ret
rtl_phy_clear_paged:                ; ax=pagina cl=reg edx=mascara que queda -> ax=antes
    push rcx
    push rdx
    mov ecx, 31
    call rtl_phy_write
    pop rdx
    pop rcx
    push rdx
    call rtl_phy_read
    pop rdx
    push rax
    and eax, edx
    call rtl_phy_write
    pop rax
    ret
rtl_phy_or:                         ; cl=reg edx=bits a poner
    call rtl_phy_read
    or eax, edx
    jmp rtl_phy_write
rtl_rete:                           ; Cmd RE|TE
    mov ecx, 0x37
    mov al, 0x0C
    jmp rtl_out8
rtl_isr_clear:                      ; v4.5g: RxOverflow atasca RX si no se limpia
    push rax
    push rcx
    mov ecx, 0x3E
    mov eax, 0xFFFF
    call rtl_out16
    pop rcx
    pop rax
    ret

; v4.5d: la foto v4.5c exculpo ALDPS (a43 bit2 ya a 0) y dejo
; cmd=00: el wake tras RE|TE apago el MAC. Orden nuevo: config
; PHY (ALDPS/PLL fuera, PFM fuera en 0x0A44) y RE|TE despues,
; tambien al redespertar en net_ensure. Sin pareja FLP (p5/p10=0)
; ningun codigo crea enlace: cable/switch/LED mandan.
rtl816x_phy_wake:
    mov ax, 0x0A43
    mov cl, 0x10
    mov edx, 0xFFFFEFF8             ; fuera 10M/ALDPS PLL, ALDPS, XTAL off
    call rtl_phy_clear_paged
    mov [rtl_aldps], ax             ; evidencia pre-limpieza
    mov eax, 20                     ; PLL recien despierto: asentar
    call qword [rel imp_xh_delay_ms]
    mov ecx, 31
    xor eax, eax                    ; pagina 0: registros estandar
    call rtl_phy_write
    mov cl, 4                       ; ANAR: anunciar 10/100 HD/FD
    mov edx, 0x01E1
    call rtl_phy_or
    mov cl, 9                       ; GBCR: anunciar 1000 FD
    mov edx, 0x0200
    call rtl_phy_or
    mov cl, 0                       ; BMCR: autoneg + restart siempre
    mov ax, 0x1200
    call rtl_phy_write
    mov [rtl_bmcr], ax
    ret
rtl816x_link_wait:                  ; eax = intentos de 10 ms
    push rbx
    mov ebx, eax
.loop:
    mov ecx, 0x6C                   ; PHYstatus LinkStatus bit1
    call rtl_in8
    test al, 2
    jnz .up
    mov eax, 10
    call qword [rel imp_xh_delay_ms]
    dec ebx
    jnz .loop
    mov byte [rtl_link], 0
    pop rbx
    ret
.up:
    mov byte [rtl_link], 1
    mov byte [rtl_stage], 7
    pop rbx
    ret

; ---------- RTL8139 ----------
rtl8139_init:
    push rbx
    push rcx
    call rtl_pci_io
    test al, al
    jz .fail
    mov ecx, 0x52
    xor eax, eax
    call rtl_out8                   ; Config1: encender
    mov ecx, 0x37
    mov al, 0x10
    call rtl_out8
    call rtl_reset_wait
    call rtl_mac_read
    mov rax, [net_mem]
    add rax, 0x2000                 ; anillo RX 8 KiB
    mov ecx, 0x30
    call rtl_out32
    mov ecx, 0x3C
    xor eax, eax
    call rtl_out16                  ; IMR=0 sin interrupciones
    mov ecx, 0x44
    mov eax, 0x0000E70F             ; RxConfig: accept + WRAP + MXDMA
    call rtl_out32
    mov ecx, 0x40
    mov eax, 0x03000000             ; TxConfig IFG
    call rtl_out32
    mov word [rtl_rx_off], 0
    mov byte [rtl_tx_idx], 0
    mov byte [rtl_rx_ready], 0
    mov ecx, 0x37
    mov al, 0x0C                    ; RE|TE
    call rtl_out8
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rcx
    pop rbx
    ret

rtl8139_tx:                         ; ecx=len en TX buf (net_mem+0xA000)
    push rax
    push rbx
    push rcx
    push rdx
    mov ebx, ecx
    cmp ebx, 60
    jae .len_ok
    mov ebx, 60
.len_ok:
    movzx edx, byte [rtl_tx_idx]
    mov rax, [net_mem]
    add rax, 0xA000
    lea ecx, [rdx*4 + 0x20]
    call rtl_out32                  ; TSAD
    mov eax, ebx
    or eax, 0x00010000              ; threshold
    lea ecx, [rdx*4 + 0x10]
    call rtl_out32                  ; TSD: arranca
    mov ecx, 2000000
.wait:
    push rcx
    push rdx
    lea ecx, [rdx*4 + 0x10]
    call rtl_in32
    pop rdx
    pop rcx
    test eax, 0x2000                ; OWN=1: transmitido
    jnz .done
    pause
    dec ecx
    jnz .wait
.done:
    inc byte [rtl_tx_idx]
    and byte [rtl_tx_idx], 3
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

rtl8139_rx_poll:                    ; -> rax=ptr o 0, ecx=len
    push rbx
    push rsi
    push rdi
    cmp byte [rtl_rx_ready], 1
    je .ready
    mov ecx, 0x37
    call rtl_in8
    test al, 1                      ; BUFE: vacio
    jnz .none
    mov rsi, [net_mem]
    add rsi, 0x2000
    movzx eax, word [rtl_rx_off]
    add rsi, rax
    movzx ecx, word [rsi + 2]       ; longitud con CRC
    cmp ecx, 4
    jbe .none
    sub ecx, 4
    cmp ecx, 2048
    ja .none
    mov [rtl_rx_len], cx
    lea rsi, [rsi + 4]
    mov rdi, [net_mem]
    add rdi, 0x6000                 ; copia lineal (WRAP puede cruzar)
    push rcx
    cld
    rep movsb
    pop rcx
    mov byte [rtl_rx_ready], 1
.ready:
    mov rax, [net_mem]
    add rax, 0x6000
    movzx ecx, word [rtl_rx_len]
    jmp .out
.none:
    xor eax, eax
    xor ecx, ecx
.out:
    pop rdi
    pop rsi
    pop rbx
    ret

rtl8139_rx_release:
    push rax
    push rcx
    cmp byte [rtl_rx_ready], 1
    jne .out
    mov byte [rtl_rx_ready], 0
    movzx eax, word [rtl_rx_len]
    add eax, 4 + 4                  ; cabecera + CRC
    add eax, 3
    and eax, ~3
    add ax, [rtl_rx_off]
    and eax, 8191
    mov [rtl_rx_off], ax
    sub eax, 16
    mov ecx, 0x38
    call rtl_out16                  ; CAPR
    mov ecx, 0x3E
    mov eax, 1
    call rtl_out16                  ; ISR: limpiar ROK
.out:
    pop rcx
    pop rax
    ret

; ---------- RTL8168/8169/8161 ----------
rtl816x_init:
    push rbx
    push rcx
    push rdi
    mov byte [rtl_stage], 0
    mov byte [rtl_link], 0
    call rtl_pci_io
    test al, al
    jz .fail
    mov byte [rtl_stage], 1     ; BAR0 E/S + PCI IO/Mem/BusMaster
    ; v4.5b: reset PRIMERO; el reset relockea Cfg9346 y la v4.5
    ; desbloqueaba antes, asi que Tx/RxConfig podian ignorarse.
    mov ecx, 0x37
    mov al, 0x10
    call rtl_out8
    call rtl_reset_wait
    mov byte [rtl_stage], 2     ; reset hecho
    mov ecx, 0x50
    mov al, 0xC0
    call rtl_out8               ; desbloqueo config (tras reset)
    call rtl_mac_read
    mov ecx, 0x08
    mov eax, 0xFFFFFFFF
    call rtl_out32              ; MAR0: todo multicast
    mov ecx, 0x0C
    call rtl_out32
    mov byte [rtl_stage], 3     ; MAC + MAR
    ; descriptores RX (8) en net_mem, buffers +0x2000
    mov rdi, [net_mem]
    xor ecx, ecx
.rx_desc:
    mov eax, 2048 | 0x80000000      ; OWN|tam
    cmp ecx, 15
    jne .rx_opts
    or eax, 0x40000000              ; EOR
.rx_opts:
    mov [rdi], eax
    mov dword [rdi + 4], 0
    mov eax, ecx
    shl eax, 11
    lea rax, [rax + 0x2000]
    add rax, [net_mem]
    mov [rdi + 8], rax
    add rdi, 16
    inc ecx
    cmp ecx, 16
    jb .rx_desc
    ; descriptores TX (4) en +0x1000. v4.5b: TODOS al mismo buffer
    ; +0xA000, que es donde net_tx escribe la trama. En v4.5 los
    ; descriptores 1..3 apuntaban a +0xA800.. y transmitian basura:
    ; el DISCOVER salia, el REQUEST de DHCP no.
    mov rdi, [net_mem]
    add rdi, 0x1000
    xor ecx, ecx
.tx_desc:
    mov dword [rdi], 0
    mov dword [rdi + 4], 0
    mov rax, [net_mem]
    add rax, 0xA000
    mov [rdi + 8], rax
    add rdi, 16
    inc ecx
    cmp ecx, 4
    jb .tx_desc
    mov rax, [net_mem]
    add rax, 0x1000
    mov ecx, 0x20
    call rtl_out32                  ; TxDescStartLow
    shr rax, 32
    mov ecx, 0x24
    call rtl_out32
    mov rax, [net_mem]
    mov ecx, 0xE4
    call rtl_out32                  ; RxDescStartLow
    shr rax, 32
    mov ecx, 0xE8
    call rtl_out32
    mov byte [rtl_stage], 4     ; descriptores DMA
    mov ecx, 0xEC
    mov al, 0x3F
    call rtl_out8                   ; EarlyTxThres/MTPS: sin early TX
    mov ecx, 0xDA
    mov eax, 2048
    call rtl_out16                  ; RxMaxSize = buffer RX
    mov ecx, 0x40
    mov eax, 0x03000700
    call rtl_out32                  ; TxConfig IFG|burst
    mov ecx, 0x44
    call rtl_in32
    and eax, 0xFF7E1880             ; preservar bits del chip
    or eax, 0x0000E70F              ; FIFO|burst|accept b/m/my/all
    call rtl_out32                  ; RxConfig
    mov ecx, 0x3C
    xor eax, eax
    call rtl_out16                  ; IMR=0
    mov ecx, 0x3E
    mov eax, 0xFFFF
    call rtl_out16                  ; ISR limpiar
    mov ecx, 0x5C
    call rtl_in16
    and eax, 0xF000
    call rtl_out16                  ; MultiIntr: sin early RX
    mov byte [rtl_stage], 5     ; config
    mov byte [rtl_tx_idx], 0
    mov byte [net_rx_idx], 0
    mov ecx, 0xD0                   ; DLLPR: fuera PFM_EN|TX_10M_PS (8168H)
    call rtl_in8
    and eax, ~0xC0
    call rtl_out8
    mov ecx, 0xE0                   ; CPlusCmd: Normal_mode puesto
    call rtl_in16
    or eax, 0x2000
    call rtl_out16
    call rtl816x_phy_wake       ; PHY primero: wake tras RE|TE lo apaga
    call rtl_rete               ; RE|TE despues del wake (v4.5d)
    mov byte [rtl_stage], 6     ; RX/TX habilitados
    mov ecx, 0x50
    xor eax, eax
    call rtl_out8                   ; bloqueo config
    mov eax, 500                    ; enlace hasta ~5 s tras reset
    call rtl816x_link_wait
.ready:
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rcx
    pop rbx
    ret

rtl816x_tx:
    push rax
    push rbx
    push rcx
    push rdi
    mov ebx, ecx
    cmp ebx, 60
    jae .len_ok
    mov ebx, 60
.len_ok:
    mov rdi, [net_mem]
    add rdi, 0x1000
    movzx eax, byte [rtl_tx_idx]
    shl eax, 4
    add rdi, rax
    mov eax, ebx
    or eax, 0xB0000000              ; OWN|FS|LS
    cmp byte [rtl_tx_idx], 3
    jne .opts
    or eax, 0x40000000              ; EOR
.opts:
    mov [rdi], eax
    mfence
    mov ecx, 0x38
    mov al, 0x40
    call rtl_out8                   ; TxPoll NPQ
    mov ecx, 20000000
.wait:
    test dword [rdi], 0x80000000
    jz .done
    pause
    dec ecx
    jnz .wait
    ; v4.5g: re-poll y segunda espera antes de darlo por muerto
    mov ecx, 0x38
    mov al, 0x40
    call rtl_out8
    mov ecx, 20000000
.wait2:
    test dword [rdi], 0x80000000
    jz .done
    pause
    dec ecx
    jnz .wait2
    inc word [rtl_tx_to]            ; OWN nunca cayo: DMA/enlace
    jmp .next
.done:
    inc word [rtl_tx_ok]
    call rtl_isr_clear
.next:
    inc byte [rtl_tx_idx]
    and byte [rtl_tx_idx], 3
    pop rdi
    pop rcx
    pop rbx
    pop rax
    ret

rtl816x_rx_poll:
    push rbx
    mov rbx, [net_mem]
    movzx eax, byte [net_rx_idx]
    shl eax, 4
    add rbx, rax
    test dword [rbx], 0x80000000    ; OWN: aun de la NIC
    jnz .none
    mov ecx, [rbx]
    mov eax, ecx
    and eax, 0x30000000             ; FS|LS ambos o soltar
    cmp eax, 0x30000000
    jne .drop
    and ecx, 0x3FFF
    cmp ecx, 4
    ja .len_ok
.drop:
    call rtl816x_rx_release         ; v4.5e: no atascar el anillo
    jmp .none
.len_ok:
    sub ecx, 4                      ; fuera CRC
    mov rax, [rbx + 8]
    ; v4.5g dump: ultimo frame visto (tipo/src/proto/puertos)
    mov [last_len], cx
    push rcx
    mov cx, [rax + 12]
    mov [last_typ], cx
    mov ecx, [rax + 6]
    mov [last_src], ecx
    mov cx, [rax + 10]
    mov [last_src + 4], cx
    mov byte [last_proto], 0
    cmp word [rax + 12], 0x0608
    je .c_arp
    cmp word [rax + 12], 0x0008
    jne .c_oth
    inc byte [cnt_ip]
    mov cl, [rax + 23]
    mov [last_proto], cl
    mov cx, [rax + 34]
    mov [last_sp], cx
    mov cx, [rax + 36]
    mov [last_dp], cx
    cmp word [rax + 36], 0x4400
    jne .c_done
    inc byte [cnt_u68]
    jmp .c_done
.c_arp:
    inc byte [cnt_arp]
    jmp .c_done
.c_oth:
    inc byte [cnt_oth]
.c_done:
    pop rcx
    jmp .out
.none:
    xor eax, eax
    xor ecx, ecx
.out:
    pop rbx
    ret

rtl816x_rx_release:
    push rax
    push rbx
    inc word [rtl_rx_cnt]
    mov rbx, [net_mem]
    movzx eax, byte [net_rx_idx]
    shl eax, 4
    add rbx, rax
    mov eax, 2048 | 0x80000000
    cmp byte [net_rx_idx], 15
    jne .opts
    or eax, 0x40000000
.opts:
    mov [rbx], eax
    inc byte [net_rx_idx]
    and byte [net_rx_idx], 15
    call rtl_isr_clear
    pop rbx
    pop rax
    ret

; ---------- /net diag ----------
web_print_hex16:                    ; ax
    push rax
    push rbx
    push rcx
    mov ebx, eax
    mov ecx, 12
    jmp web_hex_loop
web_print_hex8:                     ; al
    push rax
    push rbx
    push rcx
    movzx ebx, al
    mov ecx, 4
web_hex_loop:
    mov eax, ebx
    shr eax, cl
    and eax, 15
    mov rdx, [rel imp_hex_chars]
    mov al, [rdx + rax]
    call qword [rel imp_vga_putchar]
    sub ecx, 4
    jns web_hex_loop
    pop rcx
    pop rbx
    pop rax
    ret
web_print_hex32:                    ; eax
    push rax
    shr eax, 16
    call web_print_hex16
    pop rax
    call web_print_hex16
    ret
net_diag:
    push rax
    push rbx
    push rcx
    push rsi
    push r12
    mov al, 0x0B
    call net_attr
    mov rsi, web_str_diag
    call fs_print
    movzx eax, byte [nic_count]
    call fs_dec
    call fs_nl
    xor r12, r12
.loop:
    movzx eax, byte [nic_count]
    cmp r12, rax
    jae .chosen
    lea rbx, [nic_list + r12*8]
    lea rbx, [rbx + r12*8]          ; entrada 16 B
    mov rsi, web_str_nic
    call fs_print
    mov eax, [rbx]
    call web_print_hex16            ; vendor
    mov al, ':'
    call fs_putc
    mov eax, [rbx]
    shr eax, 16
    call web_print_hex16            ; device
    mov rsi, web_str_bar
    call fs_print
    mov eax, [rbx + 12]
    call web_print_hex32
    call fs_nl
    inc r12
    jmp .loop
.chosen:
    mov rsi, web_str_driver
    call fs_print
    movzx eax, byte [net_type]
    cmp eax, 1
    je .d_e1000
    cmp eax, 2
    je .d_8139
    cmp eax, 3
    je .d_816x
    mov rsi, web_str_none
    jmp .d_print
.d_e1000:
    mov rsi, web_str_e1000
    jmp .d_print
.d_8139:
    mov rsi, web_str_8139
    jmp .d_print
.d_816x:
    mov rsi, web_str_816x
.d_print:
    call fs_print
    call fs_nl
    call net_diag_layers
    call net_diag_rtl
    pop r12
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

; v4.5e capas: cap 1dhcp 2arp 3icmp 4dns 5tcp 6http
diag_b:                             ; rsi=etiqueta al=valor
    push rax
    call fs_print
    pop rax
    movzx eax, al
    jmp fs_dec
net_diag_layers:
    push rax
    push rbx
    push rcx
    push rsi
    mov rsi, web_str_cap
    mov al, [net_stage]
    call diag_b
    mov rsi, web_str_dh
    mov al, [dh_rx]
    call diag_b
    mov rsi, web_str_arp
    mov al, [arp_tx]
    call diag_b
    mov al, '/'
    call fs_putc
    movzx eax, byte [arp_rx]
    call fs_dec
    mov rsi, web_str_icmp
    mov al, [icmp_rx]
    call diag_b
    mov rsi, web_str_dns
    mov al, [dns_rx]
    call diag_b
    mov rsi, web_str_tcp
    mov al, [tcp_rx]
    call diag_b
    mov rsi, web_str_gwmac
    call fs_print
    xor ebx, ebx
.gw:
    mov al, [arp_mac + rbx]
    call web_print_hex8
    inc ebx
    cmp ebx, 6
    jae .done
    mov al, ':'
    call fs_putc
    jmp .gw
.done:
    call fs_nl
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

; v4.5b telemetria RTL: una foto de /net diag dice en que capa muere
rtl_diag_r32:                       ; rsi=etiqueta ecx=reg
    push rcx
    call fs_print
    pop rcx
    call rtl_in32
    jmp web_print_hex32
rtl_diag_r8:
    push rcx
    call fs_print
    pop rcx
    call rtl_in8
    jmp web_print_hex8
net_diag_rtl:
    cmp byte [net_type], 2
    jb .out
    cmp word [net_io], 0
    je .out
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    cmp byte [net_type], 3
    jne .link_done
    mov ecx, 0x6C
    call rtl_in8
    shr al, 1
    and al, 1
    mov [rtl_link], al
.link_done:
    mov rsi, web_str_mac
    call fs_print
    call net_print_mac
    mov rsi, web_str_stage
    call fs_print
    movzx eax, byte [rtl_stage]
    call fs_dec
    mov rsi, web_str_link
    call fs_print
    movzx eax, byte [rtl_link]
    call fs_dec
    mov rsi, web_str_cmd
    mov ecx, 0x37
    call rtl_diag_r8
    mov rsi, web_str_phy
    mov ecx, 0x6C
    call rtl_diag_r8
    call fs_nl
    mov rsi, web_str_txcfg
    mov ecx, 0x40
    call rtl_diag_r32
    mov rsi, web_str_rxcfg
    mov ecx, 0x44
    call rtl_diag_r32
    mov rsi, web_str_txok
    call fs_print
    movzx eax, word [rtl_tx_ok]
    call fs_dec
    mov rsi, web_str_txto
    call fs_print
    movzx eax, word [rtl_tx_to]
    call fs_dec
    mov rsi, web_str_rxc
    call fs_print
    movzx eax, word [rtl_rx_cnt]
    call fs_dec
    call fs_nl
    cmp byte [net_type], 3
    jne .phy_done
    call rtl_dump                   ; v4.5g dump RX/TX
    mov rsi, web_str_phyregs
    call fs_print
    mov rbx, web_phy_regs
.phy_loop:
    movzx ecx, byte [rbx]
    cmp cl, 0xFF
    je .phy_aldps
    mov al, 'p'
    call fs_putc
    mov eax, ecx
    call fs_dec
    mov al, '='
    call fs_putc
    call rtl_phy_read
    call web_print_hex16
    inc rbx
    jmp .phy_loop
.phy_aldps:
    call fs_nl
.phy_done:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
.out:
    ret


; v4.5g dump: anillos + ultimo RX. Foto = capa exacta.
rtl_dump:
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    mov rsi, web_str_rxd
    call fs_print
    movzx eax, byte [net_rx_idx]
    call fs_dec
    mov rsi, web_str_opts
    call fs_print
    mov rbx, [net_mem]
    movzx eax, byte [net_rx_idx]
    shl eax, 4
    mov eax, [rbx + rax]
    call web_print_hex32
    mov rsi, web_str_isr
    mov ecx, 0x3E
    call rtl_diag_r16
    mov rsi, web_str_cp
    mov ecx, 0xE0
    call rtl_diag_r16
    mov rsi, web_str_miss
    mov ecx, 0x4C
    call rtl_diag_r16
    call fs_nl
    mov rsi, web_str_last
    call fs_print
    movzx eax, word [last_len]
    call fs_dec
    mov rsi, web_str_typ
    call fs_print
    mov ax, [last_typ]
    xchg ah, al
    call web_print_hex16
    mov rsi, web_str_src
    call fs_print
    xor ebx, ebx
.src:
    mov al, [last_src + rbx]
    call web_print_hex8
    inc ebx
    cmp ebx, 6
    jae .src_done
    mov al, ':'
    call fs_putc
    jmp .src
.src_done:
    call fs_nl
    mov rsi, web_str_pr
    call fs_print
    movzx eax, byte [last_proto]
    call fs_dec
    mov rsi, web_str_sp
    call fs_print
    mov ax, [last_sp]
    xchg ah, al
    call web_print_hex16
    mov rsi, web_str_dp
    call fs_print
    mov ax, [last_dp]
    xchg ah, al
    call web_print_hex16
    mov rsi, web_str_cnts
    call fs_print
    movzx eax, byte [cnt_arp]
    call fs_dec
    mov al, '/'
    call fs_putc
    movzx eax, byte [cnt_ip]
    call fs_dec
    mov al, '/'
    call fs_putc
    movzx eax, byte [cnt_u68]
    call fs_dec
    mov al, '/'
    call fs_putc
    movzx eax, byte [cnt_oth]
    call fs_dec
    call fs_nl
    mov rsi, web_str_txd
    call fs_print
    mov rbx, [net_mem]
    add rbx, 0x1000
    xor edi, edi
.txd:
    mov eax, [rbx + rdi]
    call web_print_hex32
    mov al, ' '
    call fs_putc
    add edi, 16
    cmp edi, 64
    jb .txd
    mov rsi, web_str_poll
    mov ecx, 0x38
    call rtl_diag_r8
    call fs_nl
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret
rtl_diag_r16:                       ; rsi=etiqueta ecx=reg
    push rcx
    call fs_print
    pop rcx
    call rtl_in16
    jmp web_print_hex16

; ---------- TCP ----------
; Segmento en TX buf: al=flags, ecx=len payload (en +54), seq/ack globales
tcp_send:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    movzx ebx, al                   ; flags
    lea ecx, [rcx + 20]
    mov al, 6
    call net_hdr_ip
    mov rdi, [net_mem]
    add rdi, 0xA022                 ; cabecera TCP en +34
    mov ax, [tcp_sport]
    xchg ah, al
    mov [rdi], ax
    mov ax, [web_port]
    xchg ah, al
    mov [rdi + 2], ax
    mov eax, [tcp_seq]
    bswap eax
    mov [rdi + 4], eax
    mov eax, [tcp_ack]
    bswap eax
    mov [rdi + 8], eax
    mov byte [rdi + 12], 0x50       ; offset 5
    mov eax, ebx
    mov [rdi + 13], al
    mov word [rdi + 14], 0x0040     ; ventana 16384 BE
    mov word [rdi + 16], 0
    mov word [rdi + 18], 0
    ; checksum: pseudo + segmento
    mov rsi, rdi
    mov rcx, [rsp + 24]             ; len payload original
    add rcx, 20
    push rcx
    call net_cksum
    pop rcx
    movzx ebx, ax
    not ebx
    and ebx, 0xFFFF                 ; suma cruda (net_cksum complementa)
    mov eax, [net_ip]
    movzx edx, ax
    add ebx, edx
    shr eax, 16
    add ebx, eax
    mov eax, [net_dst_ip]
    movzx edx, ax
    add ebx, edx
    shr eax, 16
    add ebx, eax
    add ebx, 0x0600                 ; proto 6 BE como palabra
    mov eax, ecx
    xchg ah, al
    movzx eax, ax
    add ebx, eax
    mov eax, ebx
    shr eax, 16
    and ebx, 0xFFFF
    add ebx, eax
    mov eax, ebx
    shr eax, 16
    add ebx, eax
    not ebx
    mov [rdi + 16], bx
    lea ecx, [rcx + 34]
    call net_tx
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Espera segmento TCP de web_ip:web_port. -> al=flags o 0.
; tcp_raw_mode=0: payload a WEB_BUF+web_len (tope 14 KiB).
; tcp_raw_mode=1: payload al stream TLS net_mem+0x10000+tls_raw_tail
; (tope 32 KiB). Secuencia estricta: duplicado se recorta, hueco no
; se ACKea (el servidor retransmite), FIN solo cuenta una vez.
tcp_wait_seg:                       ; ecx=timeout polls
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov r13d, ecx
.loop:
    mov ecx, 90000000
    call net_wait_rx
    test rax, rax
    jz .timeout
    mov [tcp_rx_len], ecx       ; v5.1: no leer fuera de la trama
    cmp ecx, 34                 ; eth + IP minimo
    jb .skip
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 6          ; TCP
    jne .skip
    mov ebx, [web_ip]
    cmp [rax + 26], ebx             ; src ip
    jne .skip
    movzx r12d, byte [rax + 14]
    and r12d, 15
    shl r12d, 2                     ; ihl
    cmp r12d, 20
    jb .skip
    push rax
    lea eax, [r12 + 34]         ; eth + ihl + TCP minimo en trama
    cmp eax, [tcp_rx_len]
    pop rax
    ja .skip
    lea rsi, [rax + 14]
    add rsi, r12                    ; cabecera TCP
    movzx ebx, word [rsi]           ; src port BE
    xchg bh, bl
    cmp bx, [web_port]
    jne .skip
    movzx ebx, word [rsi + 2]       ; dst port
    xchg bh, bl
    cmp bx, [tcp_sport]
    jne .skip
    movzx edx, byte [rsi + 12]
    shr edx, 4
    shl edx, 2                      ; doff
    cmp edx, 20
    jb .skip
    movzx ecx, word [rax + 16]      ; total IP BE
    xchg ch, cl
    cmp ecx, 20
    jb .skip
    push rax                    ; v5.1: total IP <= trama - eth
    mov eax, [tcp_rx_len]
    sub eax, 14
    cmp ecx, eax
    pop rax
    ja .skip
    sub ecx, r12d
    sub ecx, edx                    ; payload
    js .skip
    inc byte [tcp_rx]
    movzx ebx, byte [rsi + 13]      ; flags
    mov eax, [rsi + 4]
    bswap eax                       ; seq remoto
    mov r14d, eax
    test bl, 2                      ; SYN: ack = seq+1
    jz .not_syn
    inc eax
    cmp [tcp_ack], eax
    je .not_syn
    mov [tcp_ack], eax
    inc dword [tcp_seq]             ; SYN consumido antes del ACK
    inc r14d                        ; datos tras SYN empiezan en seq+1
.not_syn:
    test ecx, ecx
    jz .no_data
    mov eax, r14d
    sub eax, [tcp_ack]              ; diff seq-esperado
    jz .seq_ok
    js .overlap
    ; hueco: soltar y ACK duplicado, esperar retransmision
    call net_rx_release
    mov al, 0x10
    xor ecx, ecx
    call tcp_send
    dec r13d
    jnz .loop
    jmp .timeout
.overlap:
    neg eax
    cmp eax, ecx
    jae .dup
    add edx, eax                    ; recortar parte ya recibida
    sub ecx, eax
    jmp .seq_ok
.dup:
    call net_rx_release
    mov al, 0x10
    xor ecx, ecx
    call tcp_send
    dec r13d
    jnz .loop
    jmp .timeout
.seq_ok:
    lea rsi, [rsi + rdx]            ; payload
    cmp byte [tcp_raw_mode], 1
    je .raw
    mov rdi, [net_mem]
    add rdi, 0xC000
    add rdi, [web_len]
    mov rax, 14335              ; v5.1: hueco WEB_BUF menos NUL
    sub rax, [web_len]
    jmp .copy
.raw:
    mov rdi, [net_mem]
    add rdi, 0x10000
    mov eax, [tls_raw_tail]
    add rdi, rax
    mov eax, 32768
    sub eax, [tls_raw_tail]
.copy:
    cmp rcx, rax
    jbe .copy_all
    mov rcx, rax                    ; copiar solo lo que cabe
.copy_all:
    mov r14d, ecx                   ; bytes aceptados
    test ecx, ecx
    jz .copied
    cld
    rep movsb
.copied:
    cmp byte [tcp_raw_mode], 1
    je .raw_len
    mov eax, r14d
    add [web_len], rax
    jmp .ack_data
.raw_len:
    mov eax, r14d
    add [tls_raw_tail], eax
.ack_data:
    add [tcp_ack], r14d
    mov ecx, r14d
.no_data:
    test bl, 1                      ; FIN
    jz .no_fin
    ; FIN valido si su seq+payload == tcp_ack actual
    mov eax, r14d
    add eax, ecx
    cmp eax, [tcp_ack]
    jne .no_fin
    inc dword [tcp_ack]
.no_fin:
    push rbx
    push rcx
    call net_rx_release
    pop rcx
    pop rbx
    test bl, 0x03                   ; SYN/FIN o datos: responder ACK
    jnz .ack
    test ecx, ecx
    jz .ret_flags
.ack:
    push rbx
    mov al, 0x10
    xor ecx, ecx
    call tcp_send
    pop rbx
.ret_flags:
    mov eax, ebx
    jmp .out
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .loop
.timeout:
    xor eax, eax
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

; ---------- HTTP ----------
web_append:                         ; rsi=str, rdi=dest -> rdi fin
    push rax
.loop:
    mov al, [rsi]
    test al, al
    jz .done
    mov [rdi], al
    inc rsi
    inc rdi
    jmp .loop
.done:
    pop rax
    ret
web_append_dec:                     ; eax, rdi -> rdi fin
    push rax
    push rbx
    push rcx
    push rdx
    xor ecx, ecx
    mov ebx, 10
.dig:
    xor edx, edx
    div ebx
    add dl, '0'
    push rdx
    inc ecx
    test eax, eax
    jnz .dig
.out:
    pop rax
    mov [rdi], al
    inc rdi
    dec ecx
    jnz .out
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Parsea [fs_arg]: [http://]host[:puerto][/ruta] -> al ok
web_parse_url:
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    mov byte [web_tls], 0
    cmp byte [web_mode], 2
    jb .scheme
    mov byte [web_tls], 1
.scheme:
    mov rsi, [fs_arg]
    cmp dword [rsi], 'http'
    jne .host
    cmp byte [rsi + 4], 's'
    je .https
    cmp byte [rsi + 4], ':'
    jne .host
    cmp word [rsi + 5], '//'
    jne .host
    mov byte [web_tls], 0
    add rsi, 7
    jmp .host
.https:
    cmp byte [rsi + 5], ':'
    jne .host
    cmp word [rsi + 6], '//'
    jne .host
    mov byte [web_tls], 1
    add rsi, 8
.host:
    mov rdi, web_host
    xor ecx, ecx
.host_loop:
    mov al, [rsi]
    test al, al
    jz .host_done
    cmp al, ':'
    je .host_done
    cmp al, '/'
    je .host_done
    cmp al, ' '
    je .host_done
    cmp ecx, 120
    jae .fail
    mov [rdi], al
    inc rdi
    inc rsi
    inc ecx
    jmp .host_loop
.host_done:
    mov byte [rdi], 0
    test ecx, ecx
    jz .fail
    mov word [web_port], 80
    cmp byte [web_tls], 1
    jne .port_default
    mov word [web_port], 443
.port_default:
    cmp byte [rsi], ':'
    jne .path
    inc rsi
    xor eax, eax
    xor ecx, ecx
.port_loop:
    movzx ebx, byte [rsi]
    cmp bl, '0'
    jb .port_done
    cmp bl, '9'
    ja .port_done
    imul eax, 10
    lea eax, [rax + rbx - '0']
    cmp eax, 65535
    ja .fail
    inc rsi
    inc ecx
    jmp .port_loop
.port_done:
    test ecx, ecx
    jz .fail
    test eax, eax
    jz .fail
    mov [web_port], ax
.path:
    mov rdi, web_path
    cmp byte [rsi], '/'
    je .path_copy
    mov byte [rdi], '/'
    inc rdi
    jmp .path_done
.path_copy:
    xor ecx, ecx
.path_loop:
    mov al, [rsi]
    test al, al
    jz .path_done
    cmp al, ' '
    je .path_done
    cmp ecx, 700
    jae .fail
    mov [rdi], al
    inc rdi
    inc rsi
    inc ecx
    jmp .path_loop
.path_done:
    mov byte [rdi], 0
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

; GET completo -> al ok, cuerpo en WEB_BUF, web_len, web_status
web_fetch:
    mov byte [web_redir], 0
web_fetch_retry:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    call net_ensure
    test al, al
    jz .fail
    call web_parse_url
    test al, al
    jz .fail
    mov rsi, web_host
    call net_parse_ip
    test edx, edx
    jnz .have_ip
    mov rsi, web_host
    call net_dns_resolve
    test eax, eax
    jz .fail
.have_ip:
    mov [web_ip], eax
    call net_route
    test al, al
    jz .fail
    mov qword [web_len], 0
    mov byte [tcp_raw_mode], 0
    mov byte [web_err_shown], 0
    mov dword [tcp_seq], 0x534F6169
    mov dword [tcp_ack], 0
    inc word [tcp_sport]
    cmp word [tcp_sport], 60000
    jb .syn
    mov word [tcp_sport], 49152
.syn:
    mov byte [net_stage], 5
    mov r12d, 4
.syn_retry:
    mov al, 0x02
    xor ecx, ecx
    call tcp_send
    mov ecx, 64
    call tcp_wait_seg
    test al, 0x12
    jnz .connected
    dec r12d
    jnz .syn_retry
    jmp .fail
.connected:
    mov byte [net_stage], 6
    cmp byte [web_tls], 1
    jne .build_req
    call tls_handshake
    test al, al
    jz .fail
.build_req:
    mov rdi, [net_mem]
    add rdi, 0xF800
    mov rsi, web_str_get
    call web_append
    mov rsi, web_path
    call web_append
    mov rsi, web_str_http
    call web_append
    mov rsi, web_host
    call web_append
    cmp byte [web_tls], 1
    je .chk_443
    cmp word [web_port], 80
    je .no_port
    jmp .add_port
.chk_443:
    cmp word [web_port], 443
    je .no_port
.add_port:
    mov byte [rdi], ':'
    inc rdi
    movzx eax, word [web_port]
    call web_append_dec
.no_port:
    mov rsi, web_str_tail
    call web_append
    mov rcx, rdi
    mov rax, [net_mem]
    sub rcx, rax
    sub rcx, 0xF800
    mov r12, rcx
    cmp byte [web_tls], 1
    je .send_tls
    mov rsi, [net_mem]
    add rsi, 0xF800
    mov rdi, [net_mem]
    add rdi, 0xA036
    cld
    rep movsb
    mov rcx, r12
    mov al, 0x18
    call tcp_send
    add [tcp_seq], r12d
    mov r12d, 256
.recv:
    mov ecx, 32
    call tcp_wait_seg
    test al, al
    jz .recv_timeout
    test al, 1
    jnz .got_all
    test al, 4
    jnz .got_all
    dec r12d
    jnz .recv
    jmp .got_all
.recv_timeout:
    cmp qword [web_len], 0
    je .fail
    jmp .got_all
.send_tls:
    mov rsi, [net_mem]
    add rsi, 0xF800
    mov rcx, r12
    call tls_send_app
    test al, al
    jz .fail
    call tls_recv_http
    test al, al
    jz .fail
.got_all:
    cmp byte [web_tls], 1
    je .tls_close
    mov al, 0x11                    ; FIN|ACK
    xor ecx, ecx
    call tcp_send
    jmp .parse_http
.tls_close:
    call tls_close
.parse_http:
    ; estado HTTP y cabeceras
    mov rsi, [net_mem]
    add rsi, 0xC000
    cmp dword [rsi], 'HTTP'
    jne .fail
    xor eax, eax
    movzx ebx, byte [rsi + 9]
    sub bl, '0'
    imul ebx, 100
    add eax, ebx
    movzx ebx, byte [rsi + 10]
    sub bl, '0'
    imul ebx, 10
    add eax, ebx
    movzx ebx, byte [rsi + 11]
    sub bl, '0'
    add eax, ebx
    mov [web_status], eax
    ; v4.7 redirecciones: seguir Location (max 3), relativo o absoluto
    cmp eax, 301
    je .redir
    cmp eax, 302
    je .redir
    cmp eax, 303
    je .redir
    cmp eax, 307
    je .redir
    cmp eax, 308
    jne .no_redir
.redir:
    cmp byte [web_redir], 3
    jae .no_redir
    ; v5.1: Location solo en cabeceras, al principio de linea y
    ; sin caso (antes 'ocat'+'ion:' en cualquier parte del cuerpo
    ; y LOCATION: no casaba). r12 = fin del buffer.
    mov r12, rsi
    add r12, [web_len]
    mov rax, [web_len]
    cmp rax, 4
    jb .no_redir
    sub rax, 4
    xor ecx, ecx
.redir_hdr:
    cmp rcx, rax
    ja .no_redir
    cmp dword [rsi + rcx], 0x0A0D0A0D
    je .redir_hdr_done
    inc rcx
    jmp .redir_hdr
.redir_hdr_done:
    call web_hdr_location       ; rsi=buf rcx=fin cabeceras -> rax
    test rax, rax
    jz .no_redir
    mov rsi, rax
.redir_sp:
    cmp rsi, r12
    jae .no_redir
    cmp byte [rsi], ' '
    jne .redir_val
    inc rsi
    jmp .redir_sp
.redir_val:
    cmp byte [rsi], '/'
    je .redir_rel
    lea rax, [rsi + 4]
    cmp rax, r12
    ja .no_redir
    cmp dword [rsi], 'http'
    jne .no_redir
    mov rdi, web_redir_buf
    xor ecx, ecx
.redir_cp:
    lea rax, [rsi + rcx]
    cmp rax, r12
    jae .redir_done
    mov al, [rsi + rcx]
    cmp al, 13
    je .redir_done
    cmp al, 10
    je .redir_done
    cmp al, ' '
    je .redir_done
    test al, al
    jz .redir_done
    cmp ecx, 760
    jae .redir_done
    mov [rdi + rcx], al
    inc rcx
    jmp .redir_cp
.redir_rel:
    push rsi
    mov rdi, web_redir_buf
    mov rsi, web_str_https
    cmp byte [web_tls], 1
    je .redir_scheme
    mov rsi, web_str_http_s
.redir_scheme:
    call web_append
    mov rsi, web_host
    call web_append
    cmp byte [web_tls], 1
    je .redir_p443
    cmp word [web_port], 80
    je .redir_path
    jmp .redir_port
.redir_p443:
    cmp word [web_port], 443
    je .redir_path
.redir_port:
    mov byte [rdi], ':'
    inc rdi
    movzx eax, word [web_port]
    call web_append_dec
.redir_path:
    pop rsi
    xor ecx, ecx
.redir_cp2:
    lea rax, [rsi + rcx]
    cmp rax, r12
    jae .redir_done2
    mov al, [rsi + rcx]
    cmp al, 13
    je .redir_done2
    cmp al, 10
    je .redir_done2
    cmp al, ' '
    je .redir_done2
    test al, al
    jz .redir_done2
    cmp ecx, 600
    jae .redir_done2
    mov [rdi], al
    inc rdi
    inc rcx
    jmp .redir_cp2
.redir_done2:
    mov byte [rdi], 0
    jmp .redir_go
.redir_done:
    mov byte [rdi + rcx], 0
.redir_go:
    inc byte [web_redir]
    mov qword [fs_arg], web_redir_buf
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    jmp web_fetch_retry
.no_redir:
    mov rsi, [net_mem]
    add rsi, 0xC000
    ; buscar fin de cabeceras (v5.1: sin leer tras web_len; antes
    ; rcx+4 podia pasar el fin y .not_chunked hacia underflow)
    mov rax, [web_len]
    cmp rax, 4
    jb .fail
    sub rax, 4
    xor ecx, ecx
.hdr:
    cmp rcx, rax
    ja .fail
    cmp dword [rsi + rcx], 0x0A0D0A0D
    je .hdr_done
    inc rcx
    jmp .hdr
.hdr_done:
    ; v5.1: chunked solo si Transfer-Encoding lo dice (antes el
    ; substring 'chun' en cualquier cabecera activaba dechunk)
    push rcx
    call web_hdr_chunked        ; rsi=buf rcx=fin cabeceras
    test al, al
    pop rcx
    jz .not_chunked
    mov rdx, [web_len]
    sub rdx, rcx
    sub rdx, 4                  ; bytes tras cabeceras
    lea rsi, [rsi + rcx + 4]
    call web_dechunk
    jmp .body_ready
.not_chunked:
    lea rsi, [rsi + rcx + 4]
    mov rax, [web_len]
    sub rax, rcx
    sub rax, 4
    mov [web_len], rax
    mov rdi, [net_mem]
    add rdi, 0xC000
    mov rcx, rax
    cld
    rep movsb
.body_ready:
    mov rax, [web_len]
    mov rdi, [net_mem]
    mov byte [rdi + rax + 0xC000], 0
    cmp dword [web_status], 200
    jne .fail_status
    mov al, 1
    jmp .out
.fail_status:
    mov al, 0x0C
    call net_attr
    mov rsi, web_str_http_err
    call fs_print
    mov eax, [web_status]
    call fs_dec
    call fs_nl
    mov byte [web_err_shown], 1
.fail:
    xor eax, eax
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; v5.1: helpers de cabecera. rsi=buf rcx=fin cabeceras.
; web_hdr_chunked -> al=1 si Transfer-Encoding contiene chunked.
; web_hdr_location -> rax=ptr tras "Location:" o 0. Insensible a
; caso, solo al principio de linea (no en el cuerpo ni en cookies).
web_hdr_chunked:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    lea r8, [rsi + rcx]         ; fin cabeceras
    mov r9, rsi                 ; inicio de linea
.line:
    cmp r9, r8
    jae .no
    lea rax, [r9 + 18]
    cmp rax, r8
    ja .next_line
    xor edx, edx
.cmp:
    cmp rdx, 18
    jae .value
    mov al, [r9 + rdx]
    cmp al, 'A'                 ; v5.1b: fold solo A-Z (or 0x20
    jb .cmp_f                   ; convertia CR en '-' y 0x1A en ':')
    cmp al, 'Z'
    ja .cmp_f
    or al, 0x20
.cmp_f:
    cmp al, [web_str_te + rdx]
    jne .next_line
    inc rdx
    jmp .cmp
.value:
    lea r9, [r9 + 18]
.vscan:
    lea rax, [r9 + 7]
    cmp rax, r8
    ja .next_line               ; v5.1b: otra linea TE puede traer
    cmp byte [r9], 13           ; chunked; no rendirse en la 1a
    je .next_line
    cmp byte [r9], 10
    je .next_line
    xor edx, edx
.vcmp:
    cmp rdx, 7
    jae .yes
    mov al, [r9 + rdx]
    cmp al, 'A'
    jb .vcmp_f
    cmp al, 'Z'
    ja .vcmp_f
    or al, 0x20
.vcmp_f:
    cmp al, [web_str_chunked + rdx]
    jne .vnext
    inc rdx
    jmp .vcmp
.vnext:
    inc r9
    jmp .vscan
.next_line:
    cmp r9, r8
    jae .no
    mov al, [r9]
    inc r9
    cmp al, 10
    jne .next_line
    jmp .line
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

web_hdr_location:
    push rcx
    push rdx
    push rsi
    push r8
    push r9
    lea r8, [rsi + rcx]
    mov r9, rsi
.line:
    cmp r9, r8
    jae .no
    lea rax, [r9 + 9]
    cmp rax, r8
    ja .next_line
    xor edx, edx
.cmp:
    cmp rdx, 9
    jae .found
    mov al, [r9 + rdx]
    cmp al, 'A'
    jb .cmp_f
    cmp al, 'Z'
    ja .cmp_f
    or al, 0x20
.cmp_f:
    cmp al, [web_str_location + rdx]
    jne .next_line
    inc rdx
    jmp .cmp
.found:
    lea rax, [r9 + 9]
    jmp .out
.next_line:
    cmp r9, r8
    jae .no
    mov al, [r9]
    inc r9
    cmp al, 10
    jne .next_line
    jmp .line
.no:
    xor eax, eax
.out:
    pop r9
    pop r8
    pop rsi
    pop rdx
    pop rcx
    ret

; rsi=chunked rdx=bytes disponibles -> cuerpo al principio
; WEB_BUF, web_len. v5.1 todo acotado: antes .skip buscaba LF sin
; limite, al pasar 14336 guardaba web_len mayor que el buffer (el
; NUL caia fuera) y rep movsb no comprobaba el hueco restante.
web_dechunk:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    lea r12, [rsi + rdx]        ; fin de lo recibido
    mov rdi, [net_mem]
    add rdi, 0xC000
    xor ebx, ebx                ; total
.chunk:
    cmp rsi, r12
    jae .done
    xor ecx, ecx                ; tam chunk hex
    xor edx, edx                ; digitos
.hex:
    cmp rsi, r12
    jae .done
    movzx eax, byte [rsi]
    cmp al, '0'
    jb .hex_done
    cmp al, '9'
    jbe .hex_digit
    or al, 0x20
    cmp al, 'a'
    jb .hex_done
    cmp al, 'f'
    ja .hex_done
    sub al, 'a' - 10
    jmp .hex_add
.hex_digit:
    sub al, '0'
.hex_add:
    cmp edx, 8                  ; tam absurdo: parar, no desbordar
    jae .done
    inc edx
    shl ecx, 4
    movzx eax, al
    add ecx, eax
    inc rsi
    jmp .hex
.hex_done:
    test edx, edx
    jz .done
.skip:
    cmp rsi, r12
    jae .done
    mov al, [rsi]
    inc rsi
    cmp al, 10
    jne .skip
    test ecx, ecx
    jz .done
    mov rax, r12                ; clamp a lo recibido
    sub rax, rsi
    cmp rcx, rax
    jbe .clamp_hueco
    mov rcx, rax
.clamp_hueco:
    mov eax, 14335              ; clamp al hueco (menos NUL)
    sub eax, ebx
    cmp rcx, rax
    jbe .copy
    mov rcx, rax
.copy:
    test rcx, rcx
    jz .done
    add ebx, ecx
    cld
    rep movsb
    lea rax, [rsi + 2]          ; CRLF tras chunk, si cabe
    cmp rax, r12
    ja .done
    add rsi, 2
    jmp .chunk
.done:
    mov [web_len], rbx
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Quita etiquetas HTML y entidades basicas, en el sitio. web_len
; ajustado. v5.1: el contenido de <script>/<style> se descarta
; entero (antes entraba como texto y podia comerse como cultura).
; ebx: 0 texto 1 etiqueta 2 script 3 style 4/5 etiqueta de apertura.
web_strip_html:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    mov rsi, [net_mem]
    add rsi, 0xC000
    mov rdi, rsi
    mov rcx, [web_len]
    xor ebx, ebx
.loop:
    test rcx, rcx
    jz .done
    mov al, [rsi]
    inc rsi
    dec rcx
    cmp ebx, 2
    je .in_script
    cmp ebx, 3
    je .in_style
    test ebx, ebx
    jnz .in_tag
    cmp al, '<'
    je .tag_start
    cmp al, 13
    je .loop
    mov [rdi], al
    inc rdi
    jmp .loop
.tag_start:
    mov byte [rdi], 10
    inc rdi
    mov ebx, 1
    lea rdx, [web_str_script]
    mov r8, 6
    call web_peek_word
    test al, al
    jnz .tag_script
    lea rdx, [web_str_style]
    mov r8, 5
    call web_peek_word
    test al, al
    jnz .tag_style
    jmp .loop
.tag_script:
    mov ebx, 4
    jmp .loop
.tag_style:
    mov ebx, 5
    jmp .loop
.in_tag:
    cmp al, '>'
    jne .loop
    cmp ebx, 4
    je .to_script
    cmp ebx, 5
    je .to_style
    xor ebx, ebx
    jmp .loop
.to_script:
    mov ebx, 2
    jmp .loop
.to_style:
    mov ebx, 3
    jmp .loop
.in_script:
    cmp al, '<'
    jne .loop
    lea rdx, [web_str_escript]
    mov r8, 7
    call web_peek_word
    test al, al
    jz .loop
    mov ebx, 1
    jmp .loop
.in_style:
    cmp al, '<'
    jne .loop
    lea rdx, [web_str_estyle]
    mov r8, 6
    call web_peek_word
    test al, al
    jz .loop
    mov ebx, 1
    jmp .loop
.done:
    mov byte [rdi], 0
    mov rax, rdi
    mov rsi, [net_mem]
    sub rax, rsi
    sub rax, 0xC000
    mov [web_len], rax
    pop r8
    pop rdi
    pop rsi
    pop rcx
    pop rdx
    pop rbx
    pop rax
    ret

; rsi/rcx=texto restante, rdx=palabra minuscula, r8=len -> al=1 si
; casa sin caso y el siguiente no es alfanumerico. Preserva todo
; menos rax.
web_peek_word:
    push rcx
    push rdx
    push r9
    cmp rcx, r8
    jb .no
    xor r9, r9
.l:
    cmp r9, r8
    jae .bound
    mov al, [rsi + r9]
    or al, 0x20
    cmp al, [rdx + r9]
    jne .no
    inc r9
    jmp .l
.bound:
    cmp rcx, r8
    je .yes
    mov al, [rsi + r8]
    cmp al, 'a'
    jb .b_upper
    cmp al, 'z'
    jbe .no
.b_upper:
    cmp al, 'A'
    jb .b_digit
    cmp al, 'Z'
    jbe .no
.b_digit:
    cmp al, '0'
    jb .yes
    cmp al, '9'
    jbe .no
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r9
    pop rdx
    pop rcx
    ret

web_cmd:                            ; al=modo
    mov [web_mode], al
    push rbx
    push rcx
    push rsi
    push rdi
    call web_fetch
    test al, al
    jz .fail
    call web_strip_html
    test byte [web_mode], 1
    jnz .corpus
    mov al, 0x0B
    call net_attr
    mov rsi, web_str_web
    call fs_print
    mov rax, [web_len]
    call fs_dec
    call fs_nl
    mov rsi, [net_mem]
    add rsi, 0xC000
    mov rcx, [web_len]
    cmp rcx, 8192
    jbe .print
    mov rcx, 8192
.print:
    test rcx, rcx
    jz .done
    mov al, [rsi]
    test al, al
    jz .done
    call fs_putc
    inc rsi
    dec rcx
    jmp .print
.corpus:
    mov dword [fs_cnt_ok], 0
    mov dword [fs_cnt_exact], 0
    mov dword [fs_cnt_skip], 0
    mov rsi, [net_mem]
    add rsi, 0xC000
.line:
    cmp dword [fs_cnt_ok], 8    ; v7.0b: lote 8 (FS_ALIST 8x512;
    jae .report                 ; 16 pisaba mut_probe y stacks AP)
    cmp byte [rsi], 0
    je .report
    ; copiar linea a FS_LINE (max 511)
    mov rdi, FS_LINE
    xor ecx, ecx
.copy:
    mov al, [rsi]
    test al, al
    jz .line_done
    cmp al, 10
    je .line_done
    cmp ecx, 511
    jae .skip_ch
    mov [rdi + rcx], al
    inc ecx
.skip_ch:
    inc rsi
    jmp .copy
.line_done:
    mov byte [rdi + rcx], 0
    cmp byte [rsi], 10
    jne .process
    inc rsi
.process:
    push rsi
    mov rsi, FS_LINE
    call fs_skip_spaces
    cmp byte [rsi], 0
    je .next_line
    cmp byte [rsi], '#'
    je .next_line
    mov rbx, rsi
.find:
    cmp byte [rbx], 0
    je .plain
    cmp word [rbx], '=>'
    je .dialogue
    inc rbx
    jmp .find
.dialogue:
    mov byte [rbx], 0
    mov rdi, FS_Q
    mov rcx, 255
    call fs_copy_trim
    lea rsi, [rbx + 2]
    call fs_skip_spaces
    mov rdi, FS_A
    mov rcx, 511                ; v7.0b: aire tambien por webcorpus
    call fs_copy_trim
    call fs_train_dialogue
    jmp .next_line
.plain:
    call fs_corpus_plain
.next_line:
    pop rsi
    jmp .line
.report:
    call fs_corpus_finish
    mov al, 0x0A
    call net_attr
    mov rsi, web_str_webcorpus
    call fs_print
    mov eax, [fs_cnt_ok]
    call fs_dec
    mov rsi, fs_str_exact
    call fs_print
    mov eax, [fs_cnt_exact]
    call fs_dec
    mov rsi, fs_str_skip
    call fs_print
    mov eax, [fs_cnt_skip]
    call fs_dec
    mov rsi, fs_str_savehint
    call fs_print
    jmp .done
.fail:
    cmp byte [web_err_shown], 1
    je .done
    mov al, 0x0C
    call net_attr
    mov rsi, web_str_fail
    call fs_print
.done:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

web_str_diag:   db "NICs: ", 0
web_str_nic:    db " NIC ", 0
web_str_bar:    db " bar=", 0
web_str_driver: db "drv: ", 0
web_str_e1000:  db "e1000", 0
web_str_8139:   db "RTL8139", 0
web_str_816x:   db "RTL816x", 0
web_str_none:   db "-", 0
web_str_mac:    db "mac=", 0
web_str_stage:  db " et=", 0
web_str_link:   db " link=", 0
web_str_cmd:    db " cmd=", 0
web_str_phy:    db " phy=", 0
web_str_txcfg:  db "txc=", 0
web_str_rxcfg:  db " rxc=", 0
web_str_txok:   db " txok=", 0
web_str_txto:   db " txto=", 0
web_str_rxc:    db " rx=", 0
web_str_phyregs: db "phy", 0
web_str_rxd:    db "rxd idx=", 0
web_str_opts:   db " opts=", 0
web_str_isr:    db " isr=", 0
web_str_cp:     db " cp=", 0
web_str_miss:   db " miss=", 0
web_str_last:   db "last len=", 0
web_str_typ:    db " typ=", 0
web_str_src:    db " src=", 0
web_str_pr:     db "pr=", 0
web_str_sp:     db " sp=", 0
web_str_dp:     db " dp=", 0
web_str_cnts:   db " a/ip/u68/o=", 0
web_str_txd:    db "txd ", 0
web_str_poll:   db "poll=", 0
web_str_cap:    db "cap", 0
web_str_dh:     db " dh=", 0
web_str_arp:    db " arp=", 0
web_str_icmp:   db " i=", 0
web_str_dns:    db " d=", 0
web_str_tcp:    db " t=", 0
web_str_gwmac:  db " gw=", 0
web_phy_regs:   db 0,1,4,5,9,10,0xFF
web_str_get:    db "GET ", 0
web_str_te:     db "transfer-encoding:"
web_str_chunked: db "chunked"
web_str_location: db "location:"
web_str_script: db "script"
web_str_style:  db "style"
web_str_escript: db "/script"
web_str_estyle: db "/style"
web_str_https:  db "https://", 0
web_str_http_s: db "http://", 0
web_str_http:   db " HTTP/1.1", 13, 10, "Host: ", 0
web_str_tail:   db 13, 10, "User-Agent: iaOS/8.0-rc3 (bare-metal; +https://github.com/iandk-labs/iaOS)", 13, 10, "Accept: */*", 13, 10, "Accept-Encoding: identity", 13, 10, "Connection: close", 13, 10, 13, 10, 0
web_str_web:    db "[WEB] bytes=", 0
web_str_webcorpus: db "[WEBCORPUS] dialogos=", 0
web_str_http_err: db "[WEB] HTTP ", 0
web_str_fail:   db "[WEB] sin resp", 10, 0
