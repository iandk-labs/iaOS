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
    dq usb_persist_save, usb_persist_load
net_attr:
    push rdx
    mov rdx, [rel imp_vga_attr]
    mov [rdx], al
    pop rdx
    ret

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

; Resuelve ARP: eax=ip objetivo -> al=1 ok (arp_mac), 0 fallo
net_arp_resolve:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    mov r12d, eax
    cmp eax, [arp_ip]
    jne .send
    cmp byte [arp_mac], 0
    jne .ok
.send:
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
    mov ecx, 42
    call net_tx
    mov r13d, 128
.wait:
    mov ecx, 3000000
    call net_wait_rx
    test rax, rax
    jz .fail
    cmp word [rax + 12], 0x0608
    jne .skip
    cmp word [rax + 20], 0x0200
    jne .skip
    cmp [rax + 28], r12d
    jne .skip
    lea rsi, [rax + 22]
    mov rdi, arp_mac
    mov rcx, 6
    cld
    rep movsb
    mov [arp_ip], r12d
    call net_rx_release
.ok:
    mov al, 1
    jmp .out
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
.fail:
    xor eax, eax
.out:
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
    mov r12d, 1                     ; fase: 1=DISCOVER, 3=REQUEST
.phase:
    mov r14d, 4                     ; reintentos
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
    mov ecx, 3000000
    call net_wait_rx
    test rax, rax
    jz .again
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 17         ; proto UDP
    jne .skip
    cmp word [rax + 36], 0x4400     ; dst port 68 BE
    jne .skip
    lea rsi, [rax + 42]
    cmp byte [rsi], 2               ; BOOTREPLY
    jne .skip
    cmp dword [rsi + 4], 0x78563412
    jne .skip
    ; escanear opciones
    push rax
    lea rsi, [rsi + 240]
    xor ebx, ebx                    ; tipo mensaje
.opt:
    movzx eax, byte [rsi]
    cmp al, 0xFF
    je .opt_done
    test al, al
    jz .opt_pad
    movzx ecx, byte [rsi + 1]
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
    movzx ebx, byte [rsi + 2]
    jmp .opt_next
.o1:
    mov eax, [rsi + 2]
    mov [net_mask], eax
    jmp .opt_next
.o3:
    mov eax, [rsi + 2]
    mov [net_gw], eax
    jmp .opt_next
.o6:
    mov eax, [rsi + 2]
    mov [net_dns], eax
    jmp .opt_next
.o54:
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
    mov ecx, [rax + 42 + 16]        ; yiaddr
    mov [dhcp_offer], ecx
    call net_rx_release
    cmp r12d, 1
    je .chk_offer
    cmp ebx, 5                      ; ACK
    jne .again
    mov eax, [dhcp_offer]
    mov [net_ip], eax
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
    call net_route
    test al, al
    jz .fail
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
    mov ecx, 3000000
    call net_wait_rx
    test rax, rax
    jz .fail
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 1          ; ICMP
    jne .skip
    cmp byte [rax + 34], 0          ; echo reply
    jne .skip
    cmp word [rax + 38], 0x4149
    jne .skip
    call net_rx_release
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
    mov [net_arg], rsi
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
    mov eax, [net_dns]
    call net_route
    test al, al
    jz .fail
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
    mov ecx, 3000000
    call net_wait_rx
    test rax, rax
    jz .fail
    cmp word [rax + 12], 0x0008
    jne .skip
    cmp byte [rax + 23], 17
    jne .skip
    cmp word [rax + 34], 0x3500     ; src port 53 BE
    jne .skip
    lea rsi, [rax + 42]
    cmp word [rsi], 0x4242
    jne .skip
    movzx r12d, byte [rsi + 7]      ; ancount bajo
    test r12d, r12d
    jz .skip
    add rsi, 12
.qskip:
    movzx eax, byte [rsi]
    test al, al
    jz .qdone
    lea rsi, [rsi + rax + 1]
    jmp .qskip
.qdone:
    add rsi, 5
.ans:
    test r12d, r12d
    jz .skip
    dec r12d
    cmp byte [rsi], 0xC0
    jae .ptr
.name:
    movzx eax, byte [rsi]
    test al, al
    jz .named
    lea rsi, [rsi + rax + 1]
    jmp .name
.named:
    inc rsi
    jmp .fields
.ptr:
    add rsi, 2
.fields:
    movzx ecx, byte [rsi + 9]       ; rdlen bajo
    cmp word [rsi], 0x0100          ; tipo A BE
    jne .next_ans
    cmp ecx, 4
    jne .next_ans
    lea rbx, [rsi + 10]
    push rbx
    call net_rx_release
    mov al, 0x0A
    call net_attr
    mov rsi, str_net_dns_ok
    call qword [rel imp_vga_print]
    pop rsi
    call net_print_ip
    mov al, 10
    call qword [rel imp_vga_putchar]
    jmp .out
.next_ans:
    lea rsi, [rsi + rcx + 10]
    jmp .ans
.skip:
    call net_maybe_arp_req
    call net_rx_release
    dec r13d
    jnz .wait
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
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; ---------- init e1000 ----------
net_init_real:                      ; -> al=1 ok
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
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
    mov rdx, [rel imp_xh_bdf]
    mov [rdx], eax
    xor ecx, ecx
    call qword [rel imp_xh_pci_read]
    cmp eax, 0x100E8086
    je .found
    inc r14
    cmp r14, 8
    jb .scan_func
    inc r13
    cmp r13, 32
    jb .scan_dev
    inc r12
    cmp r12, 256
    jb .scan_bus
    xor eax, eax
    jmp .out
.found:
    mov ecx, 0x10
    call qword [rel imp_xh_pci_read]
    mov ebx, eax
    and rbx, ~0xF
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
    ; DMA: cola arena -4,125 MiB (bajo xHCI carne2)
    mov rax, [rel imp_arena_base]
    mov rax, [rax]
    mov rdx, [rel imp_arena_bytes]
    add rax, [rdx]
    sub rax, 0x420000
    and rax, ~0xFFF
    mov [net_mem], rax
    mov rdi, rax
    xor eax, eax
    mov rcx, 0x2000 / 8
    rep stosq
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
str_net_fail:    db "[NET] sin respuesta / sin red", 10, 0

%include "drivers/usb_msc.asm"

times 16384 - ($ - $$) db 0
