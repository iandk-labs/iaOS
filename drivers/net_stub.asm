; drivers/net_stub.asm - puente al overlay de red en 0x60000 (8 KiB)
[BITS 64]
net_imp_table:
    dq xh_pci_read, xh_pci_write, xh_bdf, ia_arena_base, ia_arena_bytes
    dq vga_print, vga_putchar, vga_print_dec, vga_attr, hex_chars
    dq xh_enq, xh_cmd, xh_doorbell, xh_port_reset, xh_delay_ms
    dq xh_build_input_ep0, xh_mk_setup, xh_base, arena_recalc_ptrs, xh_process_events
net_fill_imports:
    push rcx
    push rsi
    push rdi
    mov rsi, net_imp_table
    mov rdi, 0x60028
    mov rcx, 20
    cld
    rep movsq
    pop rdi
    pop rsi
    pop rcx
    ret
net_init:
    call net_fill_imports
    jmp qword [0x60000]
net_cmd_net:
    jmp qword [0x60008]
net_cmd_ping:
    jmp qword [0x60010]
net_cmd_dns:
    jmp qword [0x60018]
net_print_mac:
    jmp qword [0x60020]
net_skip_arg:
    cmp byte [rsi], ' '
    jne .done
    inc rsi
    jmp net_skip_arg
.done:
    ret
usb_persist_save:
    jmp qword [0x600C8]
usb_persist_load:
    jmp qword [0x600D0]
