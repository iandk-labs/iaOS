; drivers/net_stub.asm - puente al overlay en 0x60000 (24 KiB)
[BITS 64]
net_imp_table:
    dq xh_pci_read, xh_pci_write, xh_bdf, ia_arena_base, ia_arena_bytes
    dq vga_print, vga_putchar, vga_print_dec, vga_attr, hex_chars
    dq xh_enq, xh_cmd, xh_doorbell, xh_port_reset, xh_delay_ms
    dq xh_build_input_ep0, xh_mk_setup, xh_base, arena_recalc_ptrs, xh_process_events
    dq arena_convert_old
net_imp_table2:
    dq persist_load, kbd_sync_arena, idle_settled, str_loaded
    dq ata_read1, chat_train_pair, chat_reply   ; v4.4 explorador
net_imp_table3:
    dq vga_row, vga_col, vga_scroll, vga_write_cell
net_imp_table4:                 ; v6 nigromante overlay
    dq smp_dispatch, smp_exec_slice, smp_online_cpus, smp_total_cpus
    dq smp_min_h, smp_force_par, smp_force_ser
    dq mut_stage, mut_dyn_size, piel_sealed, ia_nx_active, smp_tramp_len
    dq tensor_guard, mut_ensure, mut_eval, mut_gen_candidate
    dq mut_snapshot, mut_apply, mut_restore, mut_neg_add, vga_print_i64
    dq mut_exact, mut_fit, mut_base_exact, mut_base_fit
    dq mut_tool, mut_hash, mut_last_delta, mut_last_fit
    dq mut_base_cyc, mut_base_nnz, mut_nnz, mut_cyc
net_fill_imports:
    push rcx
    push rsi
    push rdi
    mov rsi, net_imp_table
    mov rdi, 0x60028
    mov rcx, 21
    cld
    rep movsq
    mov rsi, net_imp_table2
    mov rcx, 7
.fill2:
    mov rdi, [0x60118 + rcx*8 - 8]  ; cabecera apunta a la variable
    mov rax, [rsi + rcx*8 - 8]
    mov [rdi], rax
    dec rcx
    jnz .fill2
    mov rsi, net_imp_table3
    mov rcx, 4
.fill3:
    mov rdi, [0x60160 + rcx*8 - 8]
    mov rax, [rsi + rcx*8 - 8]
    mov [rdi], rax
    dec rcx
    jnz .fill3
    mov rsi, net_imp_table4
    mov rcx, 33
.fill4:
    mov rdi, [0x601D8 + rcx*8 - 8]
    mov rax, [rsi + rcx*8 - 8]
    mov [rdi], rax
    dec rcx
    jnz .fill4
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
    jmp qword [0x600D0]
usb_persist_load:
    jmp qword [0x600D8]
kbd_poll_ascii:                 ; crudo (PS/2+HID) -> composicion overlay
    call kbd_poll_raw
    jmp qword [0x600E0]
acpi_shutdown:
    jmp qword [0x600E8]
arena_convert_old:
    jmp qword [0x60100]
