%ifdef UEFI_MODE
[BITS 64]
[ORG 0x8000]
    jmp iaos_main
%else
%include "boot/stage2_longmode.asm"
%endif
%include "drivers/vga_text.asm"
%include "drivers/kbd_ps2.asm"
%include "drivers/xhci.asm"
%include "kernel/idt.asm"
%include "kernel/e820.asm"
%include "kernel/smp.asm"
%include "kernel/hw_probe.asm"
%include "kernel/chat_core.asm"
%include "kernel/mutacion.asm"
%include "drivers/net_stub.asm"
%include "drivers/disk_pio.asm"

[BITS 64]
buf_in:      times 64 db 0
buf_last_q:  times 64 db 0
buf_reply:   times 64 db 0
line_len:    dq 0

iaos_main:
    call idt_init
    call vga_clear
    mov byte [vga_attr], 0x0A
    mov rsi, str_banner
    call vga_print

    call hw_probe_all
    cmp byte [ia_probe_ok], 1
    jne .fatal_hw

    call xhci_init
    mov byte [vga_attr], 0x0B
    test al, al
    jz .xhci_no
    mov rsi, str_xhci_ok
    call vga_print
    jmp .xhci_done
.xhci_no:
    mov rsi, str_xhci_no
    call vga_print
    mov al, 10
    call vga_putchar
.xhci_done:
    call xh_telemetry
    call net_init
    mov byte [vga_attr], 0x0B
    test al, al
    jz .net_no
    mov rsi, str_net_ok
    call vga_print
    call net_print_mac
    mov al, 10
    call vga_putchar
    jmp .net_done
.net_no:
    mov rsi, str_net_no
    call vga_print
.net_done:
    mov byte [vga_attr], 0x0F
    mov rsi, str_confirm
    call vga_print
    call kbd_wait_confirm

    call tensor_init
    call kbd_flush
    call draw_chat_header

.chat_loop:
    call tensor_guard
    mov byte [vga_attr], 0x0E
    mov rsi, str_you
    call vga_print
    mov byte [vga_attr], 0x0F
    mov qword [line_len], 0

.input_idle_loop:
    call kbd_poll_ascii
    test al, al
    jnz .got_key

    ; Tiempo ocioso -> consolidación autónoma si aún hay error residual
    cmp byte [idle_settled], 1
    je .idle_sleep
    cmp qword [r15 + 0x70], 0
    je .idle_sleep
    call chat_idle_step
    cmp al, 1
    je .badge_ok
    cmp al, 2
    je .badge_grow
    mov rsi, str_bg_work
    mov ah, 0x0E
    call draw_badge
    jmp .input_idle_loop
.badge_ok:
    mov rsi, str_bg_ok
    mov ah, 0x0A
    call draw_badge
    jmp .input_idle_loop
.badge_grow:
    mov rsi, str_bg_grow
    mov ah, 0x0D
    call draw_badge
    jmp .input_idle_loop
.idle_sleep:
    call mut_idle_tick
    pause
    jmp .input_idle_loop

.got_key:
    cmp al, 10
    je .line_done
    cmp al, 8
    je .do_bs
    cmp al, 32
    jb .input_idle_loop
    mov rbx, [line_len]
    cmp rbx, 59
    jae .input_idle_loop
    mov [buf_in + rbx], al
    inc qword [line_len]
    call vga_putchar
    jmp .input_idle_loop

.do_bs:
    cmp qword [line_len], 0
    je .input_idle_loop
    dec qword [line_len]
    cmp byte [vga_col], 0
    je .input_idle_loop
    dec byte [vga_col]
    mov al, ' '
    call vga_putchar
    dec byte [vga_col]
    jmp .input_idle_loop

.line_done:
    mov rbx, [line_len]
    mov byte [buf_in + rbx], 0
    mov al, 10
    call vga_putchar
    test rbx, rbx
    jz .chat_loop

    cmp byte [buf_in], '='
    je .do_teach
    cmp byte [buf_in], '/'
    je .do_cmd

    mov rsi, buf_in
    mov rdi, buf_last_q
    mov rcx, 64
    cld
    rep movsb

    mov rsi, buf_last_q
    mov rdi, buf_reply
    call chat_reply

    mov byte [vga_attr], 0x0A
    mov rsi, str_ia
    call vga_print
    mov byte [vga_attr], 0x0F
    mov rsi, buf_reply
    call vga_print

    mov byte [vga_attr], 0x08
    mov rsi, str_meta1
    call vga_print
    mov rax, [r15 + 0x18]
    call vga_print_dec
    mov rsi, str_meta2
    call vga_print
    mov rax, [r15 + 0x10]
    call vga_print_dec
    mov rsi, str_meta3
    call vga_print
    jmp .chat_loop

.do_teach:
    cmp byte [buf_last_q], 0
    je .chat_loop
    mov rsi, buf_in + 1
.skip_sp:
    cmp byte [rsi], ' '
    jne .teach_go
    inc rsi
    jmp .skip_sp
.teach_go:
    mov rdi, rsi
    mov rsi, buf_last_q
    call chat_train_pair

    cmp byte [grow_flag], 1
    jne .no_grow_msg
    mov byte [vga_attr], 0x0D
    mov rsi, str_grown
    call vga_print
    mov rax, [r15 + 0x20]
    call vga_print_dec
    mov rsi, str_grown2
    call vga_print
    mov rax, [r15 + 0x30]
    shr rax, 10
    call vga_print_dec
    mov rsi, str_grown3
    call vga_print
.no_grow_msg:
    mov byte [vga_attr], 0x0A
    mov rsi, str_taught
    call vga_print
    mov rax, [r15 + 0x08]
    call vga_print_dec
    mov rsi, str_meta2
    call vga_print
    mov rax, [r15 + 0x20]
    call vga_print_dec
    mov rsi, str_meta_h
    call vga_print

    cmp byte [idle_settled], 1
    je .t_ok
    mov rsi, str_bg_work
    mov ah, 0x0E
    call draw_badge
    jmp .chat_loop
.t_ok:
    mov rsi, str_bg_ok
    mov ah, 0x0A
    call draw_badge
    jmp .chat_loop

.do_cmd:
    mov al, [buf_in + 1]
    cmp al, 's'
    je .cmd_save
    cmp al, 'l'
    je .cmd_load
    cmp al, 'r'
    je .cmd_reset
    cmp al, 'm'
    je .cmd_mut
    cmp al, 'g'
    je .cmd_grow
    cmp al, 'n'
    je .cmd_net
    cmp al, 'p'
    je .cmd_ping
    cmp al, 'd'
    je .cmd_dns
    cmp al, 'k'
    je .cmd_kbd
    cmp al, 'q'
    je .cmd_reboot
    mov byte [vga_attr], 0x0C
    mov rsi, str_badcmd
    call vga_print
    jmp .chat_loop

.cmd_kbd:
    cmp byte [buf_in + 5], 'e'
    jne .kbd_show
    cmp byte [buf_in + 6], 's'
    je .kbd_es
    cmp byte [buf_in + 6], 'n'
    jne .kbd_show
    mov byte [kbd_layout], 1
    jmp .kbd_store
.kbd_es:
    mov byte [kbd_layout], 0
.kbd_store:
    call kbd_store_arena
.kbd_show:
    mov byte [vga_attr], 0x0A
    mov rsi, str_kbd_es
    cmp byte [kbd_layout], 0
    je .kbd_print
    mov rsi, str_kbd_en
.kbd_print:
    call vga_print
    jmp .chat_loop

.cmd_net:
    call net_cmd_net
    jmp .chat_loop
.cmd_ping:
    mov rsi, buf_in + 5
    call net_skip_arg
    call net_cmd_ping
    jmp .chat_loop
.cmd_dns:
    mov rsi, buf_in + 4
    call net_skip_arg
    call net_cmd_dns
    jmp .chat_loop
.cmd_mut:
    cmp byte [buf_in + 2], 's'
    je .cmd_mut_status
    mov rcx, 8
    call mut_run_cycles
    jmp .chat_loop
.cmd_mut_status:
    call mut_print_status
    jmp .chat_loop

.cmd_grow:
    call neurogenesis_grow
    test al, al
    jz .grow_max
    mov byte [vga_attr], 0x0D
    mov rsi, str_grown
    call vga_print
    mov rax, [r15 + 0x20]
    call vga_print_dec
    mov rsi, str_grown2
    call vga_print
    mov rax, [r15 + 0x30]
    shr rax, 10
    call vga_print_dec
    mov rsi, str_grown3
    call vga_print
    jmp .chat_loop
.grow_max:
    mov byte [vga_attr], 0x0C
    mov rsi, str_maxram
    call vga_print
    jmp .chat_loop

.cmd_save:
    call persist_save
    test al, al
    jz .io_err
    mov byte [vga_attr], 0x0A
    mov rsi, str_saved
    call vga_print
    jmp .chat_loop
.cmd_load:
    call persist_load
    test al, al
    jz .io_err
    call kbd_sync_arena
    mov byte [idle_settled], 0
    mov byte [idle_budget], IDLE_MAX_ROUNDS
    mov byte [vga_attr], 0x0A
    mov rsi, str_loaded
    call vga_print
    jmp .chat_loop
.io_err:
    mov byte [vga_attr], 0x0C
    mov rsi, str_ioerr
    call vga_print
    jmp .chat_loop
.cmd_reset:
    mov al, [kbd_layout]
    push rax
    call tensor_reset
    pop rax
    mov [kbd_layout], al
    call kbd_store_arena
    call draw_chat_header
    jmp .chat_loop
.cmd_reboot:
    mov al, 0xFE
    out 0x64, al
    hlt

.fatal_hw:
    mov byte [vga_attr], 0x0C
    mov rsi, str_fatal
    call vga_print
    cli
.halt_loop:
    hlt
    jmp .halt_loop

; Dibuja insignia de 18 chars en fila 0 col 62 sin mover cursor de escritura
draw_badge:
    push rax
    push rbx
    push rcx
    push rsi
    xor rbx, rbx
    mov rcx, 62
.b_loop:
    lodsb
    call vga_write_cell
    inc rcx
    cmp rcx, 80
    jb .b_loop
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

draw_chat_header:
    call vga_clear
    mov byte [vga_attr], 0x0A
    mov rsi, str_chat_hdr
    call vga_print
    mov byte [vga_attr], 0x0B
    mov rsi, str_arena
    call vga_print
    mov byte [vga_attr], 0x0F
    mov rax, [tensor_arena]
    call vga_print_hex64
    mov byte [vga_attr], 0x07
    mov rsi, str_help
    call vga_print
    mov rsi, str_bg_ok
    mov ah, 0x0A
    call draw_badge
    ret

str_banner:   db "=== iaOS v3.8b [ES/EN + USB + RED + MUT + SMP] ===", 10, 10, 0
str_xhci_ok:  db "Teclado USB xHCI: OK", 10, 0
str_xhci_no:  db "Teclado USB xHCI: no (PS/2 activo)", 0
str_net_ok:   db "Red e1000: OK MAC ", 0
str_net_no:   db "Red e1000: no detectada", 10, 0
str_confirm:  db 10, "[ENTER] Levantar iaOS | [ESC] Reiniciar", 10, 0
str_fatal:    db 10, "Sin Arena RAM segura.", 10, 0
str_chat_hdr: db "=== iaOS v3.8b [SILICIO AUTONOMO - AVX2/SSE2] ===", 10, 0
str_arena:    db "Arena: ", 0
str_help:     db " | '= resp' /kbd es|en /net /ping /dns /mut /save /load", 10, 10, 0
str_bg_ok:    db "[IA: ESTABLE     ]", 0
str_bg_work:  db "[IA: CONSOLIDANDO]", 0
str_bg_grow:  db "[IA: IDLE PAUSADO]", 0
str_you:      db "Tu> ", 0
str_ia:       db "iaOS> ", 0
str_meta1:    db "  [", 0
str_meta2:    db " | ", 0
str_meta3:    db " ticks]", 10, 0
str_meta_h:   db " neuronas H]", 10, 0
str_taught:   db "[OK] Epocas: ", 0
str_grown:    db "[NEUROGENESIS] H=", 0
str_grown2:   db " (", 0
str_grown3:   db " KiB activos)", 10, 0
str_maxram:   db "[TOPE] Sin RAM para H.", 10, 0
str_saved:    db "[OK] Cerebro guardado.", 10, 0
str_loaded:   db "[OK] Cerebro restaurado.", 10, 0
str_ioerr:    db "[BLOQUEADO] Disco/E/S.", 10, 0
str_badcmd:   db "[?] Usa: /kbd es|en /net /ping /dns /mut /grow /save /load", 10, 0
str_kbd_es:   db "[OK] Teclado ES (= Shift+0, / Shift+7). /kbd en", 10, 0
str_kbd_en:   db "[OK] Keyboard EN. /kbd es", 10, 0

times 32768 - ($ - $$) db 0
