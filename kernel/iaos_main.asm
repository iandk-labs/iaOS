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
; Scratch RAM 0x70000..0x727FF (10 KiB tras el overlay 64 KiB
; 0x60000..0x6FFFF y antes de las pilas AP en 0x72800): buffers
; grandes fuera del kernel de 32 KiB. Cero entero al arrancar
; (bug4). Mapa v7: buf_in 0x70000/256, buf_last_q 0x70100/256,
; buf_reply 0x70200/512, sector_tmp 0x70400/512, mut_buf
; 0x70600/512, explorador 0x70800.. (FS_QLIST 0x71400 8x64,
; FS_ALIST 0x71600 8x512), mut_probe 0x72600/512. Sin solapes:
; FS_ALIST acaba en 0x72600, mut_probe en 0x72800 = stacks AP.
buf_in          equ 0x70000
buf_last_q      equ 0x70100
buf_reply       equ 0x70200
line_len:    dq 0
salir_force: db 0

iaos_main:
    cld
    ; v5.1: sin overlay cargado los punteros 0x60108..0x60188
    ; saltarian a basura: comprobar que la cabecera apunta dentro
    ; del overlay (0x60000..0x70000) antes de usarla.
    cmp qword [0x60000], 0x60000
    jb .fatal_overlay
    cmp qword [0x60000], 0x70000
    jae .fatal_overlay
    cmp qword [0x60188], 0x60000
    jb .fatal_overlay
    cmp qword [0x60188], 0x70000
    jae .fatal_overlay
    cmp qword [0x601D0], 0x60000 ; v6.0b auditoria 4: ultimo vector
    ; nigromante (mut_print_status), no 0x601C0
    jb .fatal_overlay
    cmp qword [0x601D0], 0x70000
    jae .fatal_overlay
    mov rax, 0x31365632564F4149 ; v6.1a overlay2 "IAOV2V61"
    cmp [0x100000], rax
    jne .fatal_overlay
    mov rdi, 0x70000            ; cero scratch entero (10 KiB, bug4)
    xor eax, eax
    mov rcx, 1280
    rep stosq
    call idt_init
    call vga_clear
    mov byte [vga_attr], 0x0A
    mov rsi, str_banner
    call vga_print

    call piel_detect_nx         ; v6: NXE BSP antes de APs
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
    call qword [0x60198]        ; piel_lock_pages (imports llenos;
                                ; APs ya con NXE de hw_probe)
    call qword [0x601A0]        ; piel_boot_seal
    mov byte [vga_attr], 0x0F
    mov rsi, str_confirm
    call vga_print
    call kbd_wait_confirm

    call tensor_init
    call kbd_flush
    call draw_chat_header
    call qword [0x60110]        ; autoload discreto si hay cerebro
    call qword [0x601B0]        ; smp_calibrate con H real

.chat_loop:
    call tensor_guard
    call qword [0x601A8]        ; piel_guard integridad
    mov byte [vga_attr], 0x0E
    mov rsi, str_you
    call vga_print
    mov byte [vga_attr], 0x0F
    xor eax, eax
    call qword [0x60158]        ; editor: reset + cursor visible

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
    call qword [0x60158]        ; editor overlay: AL=10 y RBX=len al Enter
    cmp al, 10
    je .line_done
    jmp .input_idle_loop

.line_done:
    cmp rbx, 255                ; clamp defensivo (bug5)
    jbe .len_ok
    mov ebx, 255
.len_ok:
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
    mov rcx, 256
    cld
    rep movsb

    mov rsi, buf_last_q
    mov rdi, buf_reply
    call qword [0x1000C0]       ; Stage 1A: LSH -> red -> busca_hook (-5 B)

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
    cmp byte [rsi], 0           ; v5.1: "=" sin respuesta no entrena
    je .chat_loop               ; "" -> BOS -> EOS
    mov rdi, rsi
    mov rsi, buf_last_q
    call chat_train_pair

    cmp byte [grow_flag], 1
    jne .no_grow_msg
    call print_grown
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
    call qword [0x60108]        ; overlay cmd_fold v4.3b: exacto o [?]
    test al, al
    jz .bad_cmd
    call qword [0x60180]        ; v4.4 explorador+exactos: 1 hecho 2 malo
    cmp al, 1
    je .chat_loop
    cmp al, 2
    je .bad_cmd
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
    cmp al, 'a'
    je .cmd_apagar_chk
    cmp al, 'q'
    je .cmd_reboot
    jmp .bad_cmd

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
    call qword [0x60150]        ; overlay: diag teclado v4.0c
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
    call qword [0x601D0]
    jmp .chat_loop

.cmd_grow:
    call neurogenesis_grow
    test al, al
    jz .grow_max
    call print_grown
    jmp .chat_loop
.grow_max:
    mov byte [vga_attr], 0x0C
    mov rsi, str_maxram
    call vga_print
    jmp .chat_loop

.cmd_apagar_chk:
    cmp dword [buf_in + 1], 'apag'
    jne .bad_cmd
    cmp word [buf_in + 5], 'ar'
    jne .bad_cmd
    cmp byte [buf_in + 7], 0    ; v5.1: terminador, no confiar solo
    jne .bad_cmd                ; en cmd_fold
    jmp .cmd_salir
.bad_cmd:
    mov byte [vga_attr], 0x0C
    mov rsi, str_badcmd
    call vga_print
    jmp .chat_loop
.cmd_save:
    cmp dword [buf_in + 1], 'sali'
    jne .save_chk
    cmp byte [buf_in + 5], 'r'
    jne .bad_cmd
    cmp byte [buf_in + 6], 0
    je .cmd_salir
    jmp .bad_cmd
.save_chk:
    cmp byte [buf_in + 5], 0    ; v5.1: terminador exacto
    jne .bad_cmd
    cmp dword [buf_in + 1], 'save'
    je .save_go
    cmp dword [buf_in + 1], 'sabe' ; guino: /sabe = /save
    jne .bad_cmd
.save_go:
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
    call qword [0x100048]       ; v7 Tier2: indice desde replay cargado
    call kbd_sync_arena
    mov byte [r15 + 0xAB1], 0
    mov byte [idle_settled], 1  ; sin consolidar tras load: deriva cero
    mov byte [idle_budget], 0
    mov byte [vga_attr], 0x0A
    mov rsi, str_loaded
    call vga_print
    mov rsi, str_bg_ok          ; v5.1: badge a ESTABLE tras load
    mov ah, 0x0A
    call draw_badge
    jmp .chat_loop
.io_err:
    mov byte [vga_attr], 0x0C
    mov rsi, str_ioerr
    call vga_print
    jmp .chat_loop
.cmd_reset:
    mov byte [buf_last_q], 0    ; v5.1: no ensenar sobre la pregunta
    mov byte [salir_force], 0   ; vieja ni heredar el salir forzado
    mov al, [kbd_layout]
    push rax
    call tensor_reset
    call qword [0x100048]       ; v7 Tier2: indice desde replay (vacio)
    pop rax
    mov [kbd_layout], al
    call kbd_store_arena
    call draw_chat_header
    jmp .chat_loop
.cmd_salir:
    call persist_save
    test al, al
    jz .salir_sin_guardar
    mov byte [vga_attr], 0x0A
    mov rsi, str_saved
    call vga_print
    jmp .salir_off
.salir_sin_guardar:
    cmp byte [salir_force], 1
    je .salir_off
    mov byte [salir_force], 1
    mov byte [vga_attr], 0x0C
    mov rsi, str_salir_warn
    call vga_print
    jmp .chat_loop
.salir_off:
    mov byte [vga_attr], 0x0B
    mov rsi, str_apagando
    call vga_print
    call acpi_shutdown
    mov byte [vga_attr], 0x0C
    mov rsi, str_no_apaga
    call vga_print
    jmp .chat_loop
.cmd_reboot:
    mov al, 0xFE
    out 0x64, al
    hlt

.fatal_overlay:
    call idt_init
    call vga_clear
    mov byte [vga_attr], 0x0C
    mov rsi, str_no_overlay
    call vga_print
    cli
    jmp .halt_loop
.fatal_hw:
    mov byte [vga_attr], 0x0C
    mov rsi, str_fatal
    call vga_print
    cli
.halt_loop:
    hlt
    jmp .halt_loop

print_grown:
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
    jmp vga_print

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
    mov rsi, str_banner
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

str_banner:   db "== iaOS v8.0-rc3 ==", 10, 10, 0
str_xhci_ok:  db "USB OK", 10, 0
str_xhci_no:  db "USB no", 0
str_net_ok:   db "NIC MAC ", 0
str_net_no:   db "red no", 10, 0
str_confirm:  db 10, ">", 10, 0
str_fatal:    db 10, "Sin Arena.", 10, 0
str_no_overlay: db "Sin overlay.", 10, 0
str_arena:    db "Arena ", 0
str_help:     db " /help", 10, 10, 0
str_bg_ok:    db "[IA: ESTABLE     ]", 0
str_bg_work:  db "[IA: CONSOLIDANDO]", 0
str_bg_grow:  db "[IA: IDLE PAUSADO]", 0
str_you:      db "Tu> ", 0
str_ia:       db "iaOS> ", 0
str_meta1:    db "  [", 0
str_meta2:    db " | ", 0
str_meta3:    db "]", 10, 0
str_meta_h:   db " H]", 10, 0
str_taught:   db "Ep ", 0
str_grown:    db "H=", 0
str_grown2:   db " (", 0
str_grown3:   db "K)", 10, 0
str_maxram:   db "[TOPE] H", 10, 0
str_saved:    db "Guardado", 10, 0
str_apagando: db "Apaga", 10, 0
str_salir_warn: db "Repite", 10, 0
str_no_apaga: db "ACPI no", 10, 0
str_loaded:   db "Restaurado", 10, 0
str_ioerr:    db "[BLOQ] E/S", 10, 0
str_badcmd:   db "[?] cmd", 10, 0
str_kbd_es:   db "ES", 10, 0
str_kbd_en:   db "EN", 10, 0

times 32768 - ($ - $$) db 0
