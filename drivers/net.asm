; drivers/net.asm - iaOS v3.6: e1000 polling + ARP/IPv4/ICMP/UDP/DHCP/DNS
; Sin interrupciones. DMA en cola de Arena (reserva 192 KiB: xHCI usa los
; ultimos 128 KiB, red los 64 KiB anteriores). Nunca toca r15.
; Layout net_mem: +0 RX desc(16) +0x1000 TX desc(8) +0x2000 RX buf(16x2048)
;                 +0xA000 TX buf(2048)
[BITS 64]
[ORG 0x60000]
; Cabecera overlay: entradas + imports rellenados por el stub del kernel
    dq net_init, net_cmd_net, net_cmd_ping, net_cmd_dns, net_print_mac
imp_xh_pci_read:   dq 0
imp_xh_pci_write:  dq 0
imp_xh_bdf:        dq 0
imp_arena_base:    dq 0
imp_arena_bytes:   dq 0
imp_vga_print:     dq 0
imp_vga_putchar:   dq 0
imp_vga_print_dec: dq 0
imp_vga_attr:      dq 0
imp_hex_chars:     dq 0
imp_xh_enq:        dq 0
imp_xh_cmd:        dq 0
imp_xh_doorbell:   dq 0
imp_xh_port_reset: dq 0
imp_xh_delay_ms:   dq 0
imp_xh_build_ep0:  dq 0
imp_xh_mk_setup:   dq 0
imp_xh_base:       dq 0
imp_arena_recalc:  dq 0
imp_xh_events:     dq 0
imp_arena_convert: dq 0
    dq usb_persist_save, usb_persist_load
    dq kbd_compose, acpi_shutdown, vga_ext
vga_accent_byte: db 0           ; 0x600F8: acento GOP en curso
    times 7 db 0
    dq arena_convert_old        ; 0x60100
    dq cmd_fold                 ; 0x60108
    dq autoload                 ; 0x60110
    dq imp_persist_load, imp_kbd_sync, imp_idle_state, imp_str_loaded
    dq imp_ata_read, imp_chat_train, imp_chat_reply ; 0x60138 v4.4
    dq kbd_diag                 ; 0x60150
    dq line_editor              ; 0x60158 v4.2
    dq imp_vga_row, imp_vga_col, imp_vga_scroll, imp_vga_write_cell
    dq fs_cmd                   ; 0x60180 v4.4 explorador
    dq busca_hook               ; 0x60188 v4.7 no-sabe -> buscar
    dq sha256_hash              ; 0x60190 v6 piel SHA-256
    dq piel_lock_pages          ; 0x60198
    dq piel_boot_seal           ; 0x601A0
    dq piel_guard               ; 0x601A8
    dq smp_calibrate            ; 0x601B0
    dq mut_shrink_half          ; 0x601B8 tool=6
    dq mut_count_nnz            ; 0x601C0
    dq mut_cycle                ; 0x601C8 tribunal Pareto (overlay)
    dq mut_print_status         ; 0x601D0
    dq imp_nig_smp_dispatch     ; 0x601D8 imports nigromante
    dq imp_nig_smp_exec, imp_nig_smp_online, imp_nig_smp_total
    dq imp_nig_smp_min_h, imp_nig_force_par, imp_nig_force_ser
    dq imp_nig_mut_stage, imp_nig_mut_dyn, imp_nig_piel_sealed
    dq imp_nig_ia_nx, imp_nig_tramp_len
    dq imp_nig_tensor_guard, imp_nig_mut_ensure, imp_nig_mut_eval
    dq imp_nig_mut_gen, imp_nig_mut_snapshot, imp_nig_mut_apply
    dq imp_nig_mut_restore, imp_nig_mut_neg_add, imp_nig_vga_i64
    dq imp_mut_exact, imp_mut_fit, imp_mut_base_exact, imp_mut_base_fit
    dq imp_mut_tool, imp_mut_hash, imp_mut_last_delta, imp_mut_last_fit
    dq imp_mut_base_cyc, imp_mut_base_nnz, imp_mut_nnz, imp_mut_cyc
net_attr:
    push rdx
    mov rdx, [rel imp_vga_attr]
    mov [rdx], al
    pop rdx
    ret

t2_self_ok:  db 0
net_base:    dq 0
net_mem:     dq 0
net_mac:     times 6 db 0
net_dst_mac: times 6 db 0
arp_mac:     times 6 db 0
net_ip:      dd 0
net_mask:    dd 0x00FFFFFF
net_gw:      dd 0
net_dns:     dd 0
net_dst_ip:  dd 0
arp_ip:      dd 0
dhcp_srv:    dd 0
dhcp_offer:  dd 0
net_ready:   db 0
net_rx_idx:  db 0
net_tx_idx:  db 0
net_arg:     dq 0
net_type:    db 0               ; 1=e1000 2=rtl8139 3=rtl816x
net_io:      dw 0
nic_count:   db 0
nic_best_pri: db 0
nic_chosen_bdf: dd 0
nic_chosen_id: dd 0
nic_list:    times 8*16 db 0    ; id,class,bdf,bar0 por NIC
dns_result:  dd 0
dns_end:     dq 0               ; v5.1: fin de trama DNS/DHCP
dns_quiet:   db 0
dns_try:     db 0
net_stage:   db 0               ; 1 dhcp 2 arp 3 icmp 4 dns 5 tcp 6 http
arp_tx:      db 0
arp_rx:      db 0
icmp_rx:     db 0
dns_rx:      db 0
tcp_rx:      db 0
dh_rx:       db 0
dhcp_mac:    times 6 db 0

net_delay:
    pause
    dec ecx
    jnz net_delay
    ret

net_cksum:                          ; rsi=ptr rcx=len -> ax
    push rbx
    push rcx
    push rsi
    xor eax, eax
.w:
    cmp rcx, 2
    jb .odd
    movzx ebx, word [rsi]
    add eax, ebx
    add rsi, 2
    sub rcx, 2
    jmp .w
.odd:
    test rcx, rcx
    jz .fold
    movzx ebx, byte [rsi]
    add eax, ebx
.fold:
    mov ebx, eax
    shr ebx, 16
    and eax, 0xFFFF
    add eax, ebx
    mov ebx, eax
    shr ebx, 16
    add eax, ebx
    not eax
    and eax, 0xFFFF
    pop rsi
    pop rcx
    pop rbx
    ret

net_tx:                             ; ecx = longitud en TX buf
    cmp byte [net_type], 2
    je rtl8139_tx
    cmp byte [net_type], 3
    je rtl816x_tx
    push rax
    push rbx
    push rcx
    push rdx
    push rdi
    mov rdi, [net_mem]
    movzx eax, byte [net_tx_idx]
    mov edx, eax
    shl edx, 4
    lea rbx, [rdi + rdx + 0x1000]
    lea rax, [rdi + 0xA000]
    mov [rbx], rax
    mov [rbx + 8], cx
    mov byte [rbx + 10], 0
    mov byte [rbx + 11], 0x0B       ; EOP|IFCS|RS
    mov byte [rbx + 12], 0
    movzx eax, byte [net_tx_idx]
    inc eax
    and eax, 7
    mov [net_tx_idx], al
    mov rdx, [net_base]
    mov [rdx + 0x3818], eax         ; TDT
    mov ecx, 2000000
.wait:
    test byte [rbx + 12], 1
    jnz .done
    pause
    dec ecx
    jnz .wait
.done:
    pop rdi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

net_rx_poll:                        ; -> rax=ptr o 0, ecx=len
    cmp byte [net_type], 2
    je rtl8139_rx_poll
    cmp byte [net_type], 3
    je rtl816x_rx_poll
    push rbx
    push rdx
    mov rbx, [net_mem]
    movzx edx, byte [net_rx_idx]
    shl edx, 4
    test byte [rbx + rdx + 12], 1
    jz .none
    movzx ecx, word [rbx + rdx + 8]
    movzx eax, byte [net_rx_idx]
    shl eax, 11
    lea rax, [rbx + rax + 0x2000]
    pop rdx
    pop rbx
    ret
.none:
    xor eax, eax
    xor ecx, ecx
    pop rdx
    pop rbx
    ret

net_rx_release:
    cmp byte [net_type], 2
    je rtl8139_rx_release
    cmp byte [net_type], 3
    je rtl816x_rx_release
    push rax
    push rbx
    push rdx
    mov rbx, [net_mem]
    movzx eax, byte [net_rx_idx]
    mov edx, eax
    shl edx, 4
    mov byte [rbx + rdx + 12], 0
    mov rdx, [net_base]
    mov [rdx + 0x2818], eax         ; RDT
    inc eax
    and eax, 15
    mov [net_rx_idx], al
    pop rdx
    pop rbx
    pop rax
    ret

net_wait_rx:                        ; ecx=timeout -> rax=ptr o 0, ecx=len
    push rbx
    mov ebx, ecx
.loop:
    call net_rx_poll
    test rax, rax
    jnz .got
    pause
    dec ebx
    jnz .loop
    xor eax, eax
.got:
    pop rbx
    ret

; Eth+IP en TX buf: al=proto, ecx=len payload IP, dst mac/ip en globales.
; Preserva rcx, rdx, r8.
net_hdr_ip:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    movzx r12d, al
    mov r13d, ecx
    mov rdi, [net_mem]
    add rdi, 0xA000
    mov rsi, net_dst_mac
    mov rcx, 6
    cld
    rep movsb
    mov rsi, net_mac
    mov rcx, 6
    rep movsb
    mov word [rdi], 0x0008
    add rdi, 2
    mov byte [rdi], 0x45
    mov byte [rdi + 1], 0
    lea eax, [r13 + 20]
    xchg ah, al
    mov [rdi + 2], ax
    mov word [rdi + 4], 0x3412
    mov word [rdi + 6], 0
    mov byte [rdi + 8], 64
    mov eax, r12d
    mov [rdi + 9], al
    mov word [rdi + 10], 0
    mov eax, [net_ip]
    mov [rdi + 12], eax
    mov eax, [net_dst_ip]
    mov [rdi + 16], eax
    mov rsi, rdi
    mov rcx, 20
    call net_cksum
    mov [rdi + 10], ax
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Eth+IP+UDP: ecx=len payload UDP, dx=srcport, r8w=dstport. Payload en +42.
net_hdr_udp:
    push rax
    push rcx
    push rdx
    push rdi
    lea ecx, [rcx + 8]
    mov al, 17
    call net_hdr_ip
    pop rdi
    push rdi
    mov rdi, [net_mem]
    mov eax, edx
    xchg ah, al
    mov [rdi + 0xA022], ax          ; srcport en +34
    mov eax, r8d
    xchg ah, al
    mov [rdi + 0xA024], ax
    mov eax, [rsp + 16]             ; ecx original
    add eax, 8
    xchg ah, al
    mov [rdi + 0xA026], ax
    mov word [rdi + 0xA028], 0      ; checksum UDP = 0 (valido en IPv4)
    pop rdi
    pop rdx
    pop rcx
    pop rax
    ret

; Si rax=pkt es ARP request para nuestra IP, responde. -> al=1 si tratado.
net_maybe_arp_req:
    push rbx
    push rcx
    push rsi
    push rdi
    cmp word [rax + 12], 0x0608
    jne .no
    cmp word [rax + 20], 0x0100     ; opcode request BE
    jne .no
    mov ebx, [net_ip]
    test ebx, ebx
    jz .no
    cmp [rax + 38], ebx             ; target ip
    jne .no
    mov rsi, rax
    mov rdi, [net_mem]
    add rdi, 0xA000
    push rsi
    push rdi
    lea rsi, [rsi + 22]             ; dst = sender mac
    mov rcx, 6
    cld
    rep movsb
    mov rsi, net_mac
    mov rcx, 6
    rep movsb
    pop rdi
    pop rsi
    mov word [rdi + 12], 0x0608
    mov word [rdi + 14], 0x0100
    mov word [rdi + 16], 0x0008
    mov byte [rdi + 18], 6
    mov byte [rdi + 19], 4
    mov word [rdi + 20], 0x0200     ; opcode reply BE
    push rsi
    push rdi
    lea rdi, [rdi + 22]
    mov rsi, net_mac
    mov rcx, 6
    rep movsb
    mov eax, [net_ip]
    mov [rdi], eax
    add rdi, 4
    pop rax
    pop rsi
    push rax
    lea rsi, [rsi + 22]
    mov rcx, 6
    rep movsb
    mov eax, [rsi]                  ; sender ip (rsi ya en +28)
    mov [rdi], eax
    mov ecx, 42
    call net_tx
    pop rax
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; Trama ARP request en TX buf: SPA=nuestra IP, TPA=r12d
arp_build:
    mov rdi, [net_mem]
    add rdi, 0xA000
    mov rax, 0xFFFFFFFFFFFF
    mov [rdi], rax
    push rdi
    lea rdi, [rdi + 6]
    mov rsi, net_mac
    mov rcx, 6
    cld
    rep movsb
    pop rdi
    mov word [rdi + 12], 0x0608
    mov word [rdi + 14], 0x0100
    mov word [rdi + 16], 0x0008
    mov byte [rdi + 18], 6
    mov byte [rdi + 19], 4
    mov word [rdi + 20], 0x0100
    push rdi
    lea rdi, [rdi + 22]
    mov rsi, net_mac
    mov rcx, 6
    rep movsb
    mov eax, [net_ip]
    mov [rdi], eax
    add rdi, 4
    xor eax, eax
    mov [rdi], eax
    mov word [rdi + 4], ax
    add rdi, 6
    mov [rdi], r12d
    pop rdi
    ret

; Resuelve ARP: eax=ip objetivo -> al=1 ok (arp_mac), 0 fallo
net_arp_resolve:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov r12d, eax
    mov byte [net_stage], 2
    mov r14d, 4
    cmp eax, [arp_ip]
    jne .send
    cmp byte [arp_mac], 0
    jne .ok
.send:
    call arp_build
    mov ecx, 42
    inc byte [arp_tx]
    call net_tx
    mov r13d, 128
.wait:
    mov ecx, 90000000
    call net_wait_rx
    test rax, rax
    jz .retry
    cmp word [rax + 12], 0x0608
    jne .skip
    cmp [rax + 28], r12d           ; reply o request del objetivo: vale
    jne .skip
    lea rsi, [rax + 22]
    mov rdi, arp_mac
    mov rcx, 6
    cld
    rep movsb
    mov [arp_ip], r12d
    inc byte [arp_rx]
    call net_rx_release
.ok:
    mov al, 1
    jmp .out
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
.retry:
    dec r14d
    jnz .send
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

; Siguiente salto: eax=dst -> eax=hop (dst o gateway)
net_next_hop:
    push rbx
    push rcx
    mov ebx, eax
    and ebx, [net_mask]
    mov ecx, [net_ip]
    and ecx, [net_mask]
    cmp ebx, ecx
    je .direct
    cmp dword [net_gw], 0
    je .direct
    mov eax, [net_gw]
.direct:
    pop rcx
    pop rbx
    ret

; Prepara dst mac/ip para eax=dst (ARP). -> al ok
net_route:
    mov [net_dst_ip], eax
    call net_next_hop
    call net_arp_resolve
    test al, al
    jz .out
    push rsi
    push rdi
    push rcx
    mov rsi, arp_mac
    mov rdi, net_dst_mac
    mov rcx, 6
    cld
    rep movsb
    pop rcx
    pop rdi
    pop rsi
    mov al, 1
.out:
    ret

; Anuncio ARP gratuito (SPA=TPA=nuestra IP), x2
net_arp_announce:
    push rcx
    push r12
    mov r12d, eax
    call arp_build
    mov ecx, 42
    inc byte [arp_tx]
    call net_tx
    call net_tx
    pop r12
    pop rcx
    ret

; ---------- DHCP ----------
; -> al=1 si tenemos IP
net_dhcp:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    cmp dword [net_ip], 0
    jne .ok
    mov byte [net_stage], 1
    mov r12d, 1                     ; fase: 1=DISCOVER, 3=REQUEST
.phase:
    mov r14d, 8                     ; reintentos v4.5f
.retry:
    mov rdi, [net_mem]
    lea rdi, [rdi + 0xA02A]         ; payload en +42
    push rdi
    xor eax, eax
    mov rcx, 300
    cld
    rep stosb
    pop rdi
    mov byte [rdi], 1               ; BOOTREQUEST
    mov byte [rdi + 1], 1           ; ethernet
    mov byte [rdi + 2], 6
    mov dword [rdi + 4], 0x78563412 ; xid
    mov word [rdi + 10], 0x0080     ; flags broadcast BE
    push rdi
    lea rdi, [rdi + 28]
    mov rsi, net_mac
    mov rcx, 6
    rep movsb
    pop rdi
    mov dword [rdi + 236], 0x63538263
    lea rdi, [rdi + 240]
    mov byte [rdi], 53
    mov byte [rdi + 1], 1
    mov eax, r12d
    mov [rdi + 2], al
    add rdi, 3
    cmp r12d, 3
    jne .opts
    mov byte [rdi], 50
    mov byte [rdi + 1], 4
    mov eax, [dhcp_offer]
    mov [rdi + 2], eax
    mov byte [rdi + 6], 54
    mov byte [rdi + 7], 4
    mov eax, [dhcp_srv]
    mov [rdi + 8], eax
    add rdi, 12
.opts:
    mov dword [rdi], 0x03010337     ; bytes 55 03 01 03
    mov byte [rdi + 4], 6
    mov byte [rdi + 5], 0xFF
    add rdi, 6
    mov rcx, rdi
    mov rax, [net_mem]
    sub rcx, rax
    sub rcx, 0xA02A                 ; longitud payload DHCP
    mov rax, 0xFFFFFFFFFFFF
    mov [net_dst_mac], rax
    mov dword [net_dst_ip], 0xFFFFFFFF
    mov edx, 68
    mov r8d, 67
    push rcx
    call net_hdr_udp
    pop rcx
    add rcx, 42
    call net_tx
    mov r13d, 128
.wait:
    mov ecx, 90000000
    call net_wait_rx
    test rax, rax
    jz .again
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 17         ; proto UDP
    jne .skip
    cmp word [rax + 36], 0x4400     ; dst port 68 BE
    jne .skip
    cmp ecx, 42 + 240           ; v5.1: BOOTP+cookie minimos en trama
    jb .skip
    lea rdx, [rax + rcx]
    mov [dns_end], rdx          ; fin de trama para las opciones
    lea rsi, [rax + 42]
    cmp byte [rsi], 2               ; BOOTREPLY
    jne .skip
    cmp dword [rsi + 4], 0x78563412
    jne .skip
    inc byte [dh_rx]
    ; escanear opciones
    push rax
    lea rsi, [rsi + 240]
    xor ebx, ebx                    ; tipo mensaje
.opt:
    cmp rsi, [dns_end]          ; v5.1: opciones dentro de la trama
    jae .opt_done
    movzx eax, byte [rsi]
    cmp al, 0xFF
    je .opt_done
    test al, al
    jz .opt_pad
    lea rcx, [rsi + 2]
    cmp rcx, [dns_end]
    ja .opt_done
    movzx ecx, byte [rsi + 1]
    lea rdx, [rsi + rcx + 2]
    cmp rdx, [dns_end]
    ja .opt_done
    cmp al, 53
    je .o53
    cmp al, 1
    je .o1
    cmp al, 3
    je .o3
    cmp al, 6
    je .o6
    cmp al, 54
    je .o54
    jmp .opt_next
.o53:
    cmp ecx, 1
    jb .opt_next
    movzx ebx, byte [rsi + 2]
    jmp .opt_next
.o1:
    cmp ecx, 4
    jb .opt_next
    mov eax, [rsi + 2]
    mov [net_mask], eax
    jmp .opt_next
.o3:
    cmp ecx, 4
    jb .opt_next
    mov eax, [rsi + 2]
    mov [net_gw], eax
    jmp .opt_next
.o6:
    cmp ecx, 4
    jb .opt_next
    mov eax, [rsi + 2]
    mov [net_dns], eax
    jmp .opt_next
.o54:
    cmp ecx, 4
    jb .opt_next
    mov eax, [rsi + 2]
    mov [dhcp_srv], eax
.opt_next:
    lea rsi, [rsi + rcx + 2]
    jmp .opt
.opt_pad:
    inc rsi
    jmp .opt
.opt_done:
    pop rax
    push rax                        ; v4.5e: MAC del servidor DHCP
    lea rsi, [rax + 6]
    mov rdi, dhcp_mac
    mov rcx, 6
    cld
    rep movsb
    pop rax
    mov ecx, [rax + 42 + 16]        ; yiaddr
    mov [dhcp_offer], ecx
    call net_rx_release
    cmp r12d, 1
    je .chk_offer
    cmp ebx, 5                      ; ACK
    jne .again
    mov eax, [dhcp_offer]
    mov [net_ip], eax
    mov eax, [dhcp_srv]             ; si servidor = gateway, su MAC
    cmp eax, [net_gw]               ; ya la tenemos: ARP del GW sobra
    jne .announce
    mov rsi, dhcp_mac
    mov rdi, arp_mac
    mov rcx, 6
    cld
    rep movsb
    mov [arp_ip], eax
    inc byte [arp_rx]
.announce:
    mov eax, [net_ip]               ; anuncio gratuito: que el
    call net_arp_announce           ; repetidor aprenda nuestro MAC
    jmp .ok
.chk_offer:
    cmp ebx, 2                      ; OFFER
    jne .again
    mov r12d, 3
    jmp .phase
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
.again:
    dec r14d
    jnz .retry
    xor eax, eax
    jmp .out
.ok:
    mov al, 1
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

net_ensure:                         ; -> al ok (ready + DHCP)
    cmp byte [net_ready], 1
    jne .no
    cmp byte [net_type], 3
    jne net_dhcp
    mov ecx, 0x6C                   ; v4.5c: enlace caido al usarla
    call rtl_in8                    ; (cable tardio/ALDPS): redespertar
    test al, 2
    jnz net_dhcp
    call rtl816x_phy_wake
    mov eax, 300
    call rtl816x_link_wait
    call rtl_rete                   ; v4.5d: wake apaga RE|TE, reponer
    jmp net_dhcp
.no:
    xor eax, eax
    ret

; ---------- impresion / parseo ----------
net_print_ip:                       ; rsi = 4 bytes
    push rax
    push rbx
    push rsi
    xor ebx, ebx
.loop:
    movzx rax, byte [rsi + rbx]
    call qword [rel imp_vga_print_dec]
    inc rbx
    cmp rbx, 4
    jae .done
    mov al, '.'
    call qword [rel imp_vga_putchar]
    jmp .loop
.done:
    pop rsi
    pop rbx
    pop rax
    ret

net_print_mac:
    push rax
    push rbx
    push rcx
    xor ebx, ebx
.loop:
    movzx eax, byte [net_mac + rbx]
    mov ecx, eax
    shr eax, 4
    mov rdx, [rel imp_hex_chars]
    mov al, [rdx + rax]
    call qword [rel imp_vga_putchar]
    mov eax, ecx
    and eax, 15
    mov rdx, [rel imp_hex_chars]
    mov al, [rdx + rax]
    call qword [rel imp_vga_putchar]
    inc rbx
    cmp rbx, 6
    jae .done
    mov al, ':'
    call qword [rel imp_vga_putchar]
    jmp .loop
.done:
    pop rcx
    pop rbx
    pop rax
    ret

net_parse_ip:                       ; rsi=str -> eax=ip, edx=1 ok
    push rbx
    push rcx
    push rsi
    push rdi
    xor eax, eax
    xor ebx, ebx                    ; octetos
    xor ecx, ecx                    ; valor
    xor edi, edi                    ; digitos
.loop:
    movzx edx, byte [rsi]
    cmp dl, '0'
    jb .sep
    cmp dl, '9'
    ja .sep
    sub dl, '0'
    imul ecx, 10
    movzx edx, dl
    add ecx, edx
    cmp ecx, 255
    ja .fail
    inc edi
    inc rsi
    jmp .loop
.sep:
    test edi, edi
    jz .fail
    mov edx, ebx
    shl edx, 3
    mov r8d, ecx
    push rcx
    mov cl, dl
    shl r8d, cl
    or eax, r8d
    pop rcx
    inc ebx
    xor ecx, ecx
    xor edi, edi
    cmp byte [rsi], '.'
    jne .end
    inc rsi
    cmp ebx, 4
    jb .loop
    jmp .fail
.end:
    cmp ebx, 4
    jne .fail
    mov edx, 1
    jmp .out
.fail:
    xor eax, eax
    xor edx, edx
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; ---------- comandos ----------
net_cmd_net:
    push rsi
    call net_ensure
    test al, al
    jz .fail
    mov al, 0x0B
    call net_attr
    mov rsi, str_net_mac
    call qword [rel imp_vga_print]
    call net_print_mac
    mov rsi, str_net_ip
    call qword [rel imp_vga_print]
    mov rsi, net_ip
    call net_print_ip
    mov rsi, str_net_gw
    call qword [rel imp_vga_print]
    mov rsi, net_gw
    call net_print_ip
    mov rsi, str_net_dns
    call qword [rel imp_vga_print]
    mov rsi, net_dns
    call net_print_ip
    mov al, 10
    call qword [rel imp_vga_putchar]
    jmp .out
.fail:
    mov al, 0x0C
    call net_attr
    mov rsi, str_net_fail
    call qword [rel imp_vga_print]
.out:
    pop rsi
    ret

net_cmd_ping:
    mov [net_arg], rsi
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    call net_ensure
    test al, al
    jz .fail
    mov rsi, [net_arg]
    cmp byte [rsi], 0
    je .use_gw
    call net_parse_ip
    test edx, edx
    jz .fail
    jmp .have
.use_gw:
    mov eax, [net_gw]
.have:
    mov r12d, eax
    push r14
    mov r14d, 3                     ; v4.5e: ping x3
.retry:
    mov eax, r12d
    call net_route
    test al, al
    jz .retry_fail
    mov byte [net_stage], 3
    mov rdi, [net_mem]
    lea rdi, [rdi + 0xA022]         ; payload ICMP en +34
    mov byte [rdi], 8               ; echo request
    mov byte [rdi + 1], 0
    mov word [rdi + 2], 0
    mov word [rdi + 4], 0x4149      ; id "IA"
    mov word [rdi + 6], 0x0100      ; seq 1 BE
    lea rsi, [rdi + 8]
    mov rax, 0x534F6169             ; "iaOS"
    mov [rsi], rax
    mov [rsi + 8], rax
    push rdi
    mov rsi, rdi
    mov rcx, 24
    call net_cksum
    pop rdi
    mov [rdi + 2], ax
    mov ecx, 24
    mov al, 1
    call net_hdr_ip
    mov ecx, 58
    call net_tx
    mov r13d, 128
.wait:
    mov ecx, 90000000
    call net_wait_rx
    test rax, rax
    jz .retry_fail
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 1          ; ICMP
    jne .skip
    cmp byte [rax + 34], 0          ; echo reply
    jne .skip
    cmp word [rax + 38], 0x4149
    jne .skip
    inc byte [icmp_rx]
    call net_rx_release
    pop r14
    mov al, 0x0A
    call net_attr
    mov rsi, str_net_ping_ok
    call qword [rel imp_vga_print]
    push r12
    mov rsi, rsp
    call net_print_ip
    pop r12
    mov al, 10
    call qword [rel imp_vga_putchar]
    jmp .out
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
.retry_fail:
    dec r14d
    jnz .retry
    pop r14
.fail:
    mov al, 0x0C
    call net_attr
    mov rsi, str_net_fail
    call qword [rel imp_vga_print]
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

net_cmd_dns:
    mov byte [dns_quiet], 0
    jmp net_dns_common
net_dns_resolve:                    ; rsi=host -> eax=ip o 0
    mov byte [dns_quiet], 1
net_dns_common:
    mov [net_arg], rsi
    mov dword [dns_result], 0
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    call net_ensure
    test al, al
    jz .fail
    cmp dword [net_dns], 0
    je .fail
    mov byte [dns_try], 3           ; v4.5e: DNS x3
.retry:
    mov eax, [net_dns]
    call net_route
    test al, al
    jz .retry_fail
    mov byte [net_stage], 4
    ; construir query en payload +42
    mov rdi, [net_mem]
    lea rdi, [rdi + 0xA02A]
    push rdi
    xor eax, eax
    mov rcx, 12
    cld
    rep stosb
    pop rdi
    mov word [rdi], 0x4242
    mov word [rdi + 2], 0x0001      ; RD BE (01 00)
    mov word [rdi + 4], 0x0100      ; qdcount 1 BE
    lea rdi, [rdi + 12]
    mov rsi, [net_arg]
.label:
    mov rbx, rdi                    ; hueco longitud
    inc rdi
    xor ecx, ecx
.chars:
    mov al, [rsi]
    test al, al
    jz .label_done
    cmp al, '.'
    je .label_done
    cmp al, ' '
    je .label_done
    cmp al, ':'
    je .label_done
    cmp al, '/'
    je .label_done
    mov [rdi], al
    inc rdi
    inc rsi
    inc ecx
    cmp ecx, 63
    jb .chars
.label_done:
    mov [rbx], cl
    cmp byte [rsi], '.'
    jne .qend
    inc rsi
    jmp .label
.qend:
    mov byte [rdi], 0
    mov word [rdi + 1], 0x0100      ; qtype A BE
    mov word [rdi + 3], 0x0100      ; qclass IN BE
    add rdi, 5
    mov rcx, rdi
    mov rax, [net_mem]
    sub rcx, rax
    sub rcx, 0xA02A
    mov edx, 0x4242
    mov r8d, 53
    push rcx
    call net_hdr_udp
    pop rcx
    add rcx, 42
    call net_tx
    mov r13d, 128
.wait:
    mov ecx, 90000000
    call net_wait_rx
    test rax, rax
    jz .retry_fail
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 17
    jne .skip
    cmp word [rax + 34], 0x3500     ; src port 53 BE
    jne .skip
    cmp ecx, 42 + 12            ; v5.1: cabecera DNS en trama
    jb .skip
    lea rdx, [rax + rcx]
    mov [dns_end], rdx
    lea rsi, [rax + 42]
    cmp word [rsi], 0x4242
    jne .skip
    movzx eax, word [rsi + 6]       ; v5.1: ancount 16-bit BE
    xchg ah, al
    movzx r12d, ax
    test r12d, r12d
    jz .skip
    cmp r12d, 64
    jbe .anc_ok
    mov r12d, 64
.anc_ok:
    add rsi, 12
.qskip:
    cmp rsi, [dns_end]
    jae .skip
    movzx eax, byte [rsi]
    test al, al
    jz .qdone
    cmp al, 0xC0
    jae .qptr
    lea rsi, [rsi + rax + 1]
    cmp rsi, [dns_end]
    ja .skip
    jmp .qskip
.qptr:
    add rsi, 2
    jmp .qfields
.qdone:
    inc rsi
.qfields:
    lea rax, [rsi + 4]
    cmp rax, [dns_end]
    ja .skip
    add rsi, 4
.ans:
    test r12d, r12d
    jz .skip
    dec r12d
    cmp rsi, [dns_end]
    jae .skip
    cmp byte [rsi], 0xC0
    jae .ptr
.name:
    cmp rsi, [dns_end]
    jae .skip
    movzx eax, byte [rsi]
    test al, al
    jz .named
    cmp al, 0xC0
    jae .ptr
    lea rsi, [rsi + rax + 1]
    cmp rsi, [dns_end]
    ja .skip
    jmp .name
.named:
    inc rsi
    jmp .fields
.ptr:
    add rsi, 2
.fields:
    lea rax, [rsi + 10]
    cmp rax, [dns_end]
    ja .skip
    movzx ecx, word [rsi + 8]       ; v5.1: rdlen 16-bit BE (un
    xchg ch, cl                     ; CNAME/TXT >=256 desalineaba)
    lea rax, [rsi + rcx + 10]
    cmp rax, [dns_end]
    ja .skip
    cmp word [rsi], 0x0100          ; tipo A BE
    jne .next_ans
    cmp ecx, 4
    jne .next_ans
    lea rbx, [rsi + 10]
    mov eax, [rbx]
    mov [dns_result], eax
    inc byte [dns_rx]
    push rbx
    call net_rx_release
    cmp byte [dns_quiet], 1
    je .quiet_ok
    mov al, 0x0A
    call net_attr
    mov rsi, str_net_dns_ok
    call qword [rel imp_vga_print]
    pop rsi
    call net_print_ip
    mov al, 10
    call qword [rel imp_vga_putchar]
    jmp .out_ip
.quiet_ok:
    pop rbx
.out_ip:
    mov eax, [dns_result]
    mov [rsp + 56], rax             ; eax de salida (slot push rax)
    jmp .out
.next_ans:
    lea rsi, [rsi + rcx + 10]
    jmp .ans
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
.retry_fail:
    dec byte [dns_try]
    jnz .retry
.fail:
    cmp byte [dns_quiet], 1
    je .out
    mov al, 0x0C
    call net_attr
    mov rsi, str_net_fail
    call qword [rel imp_vga_print]
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; ---------- init NIC ----------
net_init_real:                      ; -> al=1 ok
    ; v6.1a overlay2: rellenar imp SHA-256 y autotest P-256 en frio
    ; (antes de piel_boot_seal, que sella el overlay2 ya relleno)
    mov rax, 0x31365632564F4149
    cmp [0x100000], rax
    jne .no_ov2
    mov eax, sha256_hash        ; rc1f: mov eax,imm ahorra 2B vs lea
    mov [0x100020], rax
    ; rc1f teclado fluido: punteros a busca_last_tsc/ed_len
    ; para el gate idle de ov2 (antes de piel_boot_seal).
    ; mov eax,imm zero-extiende (<0x70000): 22B en ov1.
    mov edx, 0x1000E8
    mov eax, busca_last_tsc
    mov [rdx], rax
    mov eax, ed_len
    mov [rdx + 8], rax
    call qword [0x100028]       ; p256_selftest
    mov [tls_p256_ok], al
    call qword [0x100038]       ; rsa_selftest
    mov [tls_rsa_ok], al
    call qword [0x100040]       ; p384_selftest (v6.1c)
    mov [tls_p384_ok], al
    call qword [0x100088]       ; t2_selftest (v7 Tier2, sin Arena)
    mov [t2_self_ok], al
.no_ov2:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    mov byte [nic_count], 0
    mov byte [nic_best_pri], 0
    mov byte [net_type], 0
    xor r12, r12                    ; bus
.scan_bus:
    xor r13, r13                    ; dev
.scan_dev:
    xor r14, r14                    ; func
.scan_func:
    mov eax, r12d
    shl eax, 16
    mov edx, r13d
    shl edx, 11
    or eax, edx
    mov edx, r14d
    shl edx, 8
    or eax, edx
    mov r15d, eax                   ; bdf
    mov rdx, [rel imp_xh_bdf]
    mov [rdx], eax
    xor ecx, ecx
    call qword [rel imp_xh_pci_read]
    cmp eax, 0xFFFFFFFF
    je .next
    mov ebx, eax                    ; vendor:device
    mov ecx, 8
    call qword [rel imp_xh_pci_read]
    shr eax, 16
    cmp ax, 0x0200                  ; clase red ethernet
    jne .next
    ; registrar para /net diag (max 8)
    movzx eax, byte [nic_count]
    cmp eax, 8
    jae .classify
    shl eax, 4
    lea rdi, [nic_list + rax]
    mov [rdi], ebx
    mov ecx, 8
    call qword [rel imp_xh_pci_read]
    mov [rdi + 4], eax
    mov [rdi + 8], r15d
    mov ecx, 0x10
    call qword [rel imp_xh_pci_read]
    mov [rdi + 12], eax
    inc byte [nic_count]
.classify:
    ; -> al=tipo, ah=prioridad
    xor eax, eax
    cmp ebx, 0x813910EC
    je .t8139
    cmp ebx, 0x816910EC
    je .t816x
    cmp ebx, 0x816810EC
    je .t816x
    cmp ebx, 0x816110EC
    je .t816x
    cmp ebx, 0x816210EC
    je .t816x
    cmp bx, 0x8086
    jne .next
    shr ebx, 16
    mov esi, intel_ids          ; rc1f: ahorra 2B vs lea rsi,[rel]
.id_loop:
    movzx ecx, word [rsi]
    test cx, cx
    jz .next
    cmp bx, cx
    je .te1000
    add rsi, 2
    jmp .id_loop
.t8139:
    mov eax, 0x0102                 ; tipo2 pri1
    jmp .candidate
.t816x:
    mov eax, 0x0203                 ; tipo3 pri2
    jmp .candidate
.te1000:
    mov eax, 0x0301                 ; tipo1 pri3
.candidate:
    cmp ah, [nic_best_pri]
    jbe .next
    mov [nic_best_pri], ah
    mov [net_type], al
    mov [nic_chosen_bdf], r15d
    mov ecx, 0
    mov rdx, [rel imp_xh_bdf]
    mov [rdx], r15d
    call qword [rel imp_xh_pci_read]
    mov [nic_chosen_id], eax
.next:
    inc r14
    cmp r14, 8
    jb .scan_func
    inc r13
    cmp r13, 32
    jb .scan_dev
    inc r12
    cmp r12, 256
    jb .scan_bus
    cmp byte [net_type], 0
    je .fail
    mov eax, [nic_chosen_bdf]
    mov rdx, [rel imp_xh_bdf]
    mov [rdx], eax
    ; DMA comun: cola arena -4,125 MiB (bajo xHCI)
    mov rax, [rel imp_arena_base]
    mov rax, [rax]
    mov rdx, [rel imp_arena_bytes]
    add rax, [rdx]
    sub rax, 0x430000           ; v4.6b: 128 KiB red+TLS bajo xHCI (antes TLS pisaba xh_mem y mataba /save)
    and rax, ~0xFFF
    mov [net_mem], rax
    mov rdi, rax
    xor eax, eax
    mov rcx, 0x2000 / 8
    rep stosq
    cmp byte [net_type], 1
    je .found
    cmp byte [net_type], 2
    je .rtl8139
    call rtl816x_init
    jmp .rtl_done
.rtl8139:
    call rtl8139_init
.rtl_done:
    test al, al
    jz .fail
    mov byte [net_ready], 1
    mov al, 1
    jmp .out
.found:
    mov ecx, 0x10
    call qword [rel imp_xh_pci_read]
    test al, 1                  ; BAR de E/S: no es MMIO e1000
    jnz .fail
    mov ebx, eax
    and rbx, ~0xF
    test eax, 4                 ; v5.1: BAR 64-bit -> leer BAR1
    jz .bar_ok
    mov ecx, 0x14
    call qword [rel imp_xh_pci_read]
    mov rdx, rax
    shl rdx, 32
    or rbx, rdx
.bar_ok:
    test rbx, rbx
    jz .fail
    mov [net_base], rbx
    mov ecx, 4
    call qword [rel imp_xh_pci_read]
    or eax, 6                       ; Memory + Bus Master
    mov ecx, 4
    call qword [rel imp_xh_pci_write]
    ; MMIO sin cache; BAR alto (>=64 GiB) mapea ventana 1 GiB en 0x14000
    mov rax, rbx
    shr rax, 21
    cmp rax, 32768
    jae .map_high
    or qword [0x20000 + rax*8], 0x18
    jmp .mapped
.map_high:
    ; v3.6-carne: reutilizar PDPT existente (identidad/FB/xHCI)
    mov rax, rbx
    shr rax, 39
    mov rcx, [0x10000 + rax*8]
    test rcx, rcx
    jnz .have_pdpt
    push rax
    mov rdi, 0x14000
    xor eax, eax
    mov rcx, 512
    cld
    rep stosq
    pop rax
    mov qword [0x10000 + rax*8], 0x14003
    mov rcx, 0x14003
.have_pdpt:
    cld
    and rcx, ~0xFFF
    mov rax, rbx
    shr rax, 30
    and rax, 511
    mov qword [rcx + rax*8], 0x15003
    mov rax, rbx
    and rax, ~0x3FFFFFFF
    or rax, 0x9B
    mov rdi, 0x15000
    mov rcx, 512
.map_pd:
    mov [rdi], rax
    add rax, 0x200000
    add rdi, 8
    dec rcx
    jnz .map_pd
.mapped:
    mov rax, cr3
    mov cr3, rax
    mov rbx, [net_base]
    mov dword [rbx], 0x04000000     ; CTRL.RST
    mov ecx, 100000
.rst_wait:
    test dword [rbx], 0x04000000
    jz .rst_done
    pause
    dec ecx
    jnz .rst_wait
.rst_done:
    mov dword [rbx + 0x00D8], 0xFFFFFFFF ; IMC: sin interrupciones
    mov eax, [rbx + 0x5400]         ; RAL
    mov [net_mac], eax
    mov eax, [rbx + 0x5404]         ; RAH
    mov [net_mac + 4], ax
    and eax, 0xFFFF
    or eax, 0x80000000
    mov [rbx + 0x5404], eax
    lea rdi, [rbx + 0x5200]         ; MTA a cero
    xor eax, eax
    mov rcx, 128
    cld
    rep stosd
    mov rdi, [net_mem]
    xor ecx, ecx
.rx_desc:
    mov eax, ecx
    shl eax, 11
    lea rax, [rdi + rax + 0x2000]
    mov edx, ecx
    shl edx, 4
    mov [rdi + rdx], rax
    inc ecx
    cmp ecx, 16
    jb .rx_desc
    mov rax, rdi
    mov [rbx + 0x2800], eax         ; RDBAL
    shr rax, 32
    mov [rbx + 0x2804], eax
    mov dword [rbx + 0x2808], 256   ; RDLEN
    mov dword [rbx + 0x2810], 0     ; RDH
    mov dword [rbx + 0x2818], 15    ; RDT
    mov dword [rbx + 0x0100], 0x04008002 ; RCTL EN|BAM|SECRC
    lea rax, [rdi + 0x1000]
    mov [rbx + 0x3800], eax         ; TDBAL
    shr rax, 32
    mov [rbx + 0x3804], eax
    mov dword [rbx + 0x3808], 128   ; TDLEN
    mov dword [rbx + 0x3810], 0
    mov dword [rbx + 0x3818], 0
    mov dword [rbx + 0x0410], 0x0060200A ; TIPG
    mov dword [rbx + 0x0400], 0x0004010A ; TCTL EN|PSP|CT|COLD
    mov dword [rbx], 0x40           ; CTRL.SLU
    mov byte [net_ready], 1
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

str_net_mac:     db "[NET] MAC ", 0
str_net_ip:      db " IP ", 0
str_net_gw:      db " GW ", 0
str_net_dns:     db " DNS ", 0
str_net_ping_ok: db "[NET] ping OK ", 0
str_net_dns_ok:  db "[NET] DNS -> ", 0
str_net_fail:    db "[NET] sin respuesta", 10, 0

%include "drivers/manos.asm"
%include "drivers/convert.asm"
%include "drivers/usb_msc.asm"
%include "drivers/explorador.asm"
%include "drivers/web.asm"
%include "drivers/busca.asm"
%include "drivers/ingesta.asm"
%include "drivers/crypto.asm"
%include "drivers/x25519.asm"
%include "drivers/tls.asm"
%include "drivers/nigromante.asm"
intel_ids: dw 0x100E,0x100F,0x1015,0x101D,0x107C,0x10D3,0x10EA,0x1502,0x1503,0x1533,0x153A,0x15B8,0x15D8,0x0D4E,0x0D55,0x15F2,0x15F3,0

times 65536 - ($ - $$) db 0
