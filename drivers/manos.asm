; drivers/manos.asm - v4.0 en overlay: composicion teclado + apagado ACPI
; Centinelas del driver crudo: 2=CapsLock, 3=agudo, 4=dieresis,
; 5=grave, 6=circunflejo. kbd_compose(AL crudo) -> AL listo (0=nada).
; Caps invierte mayusculas (Shift ya aplicado en el mapa: Caps+Shift
; = minuscula, como manda el teclado de verdad).
kbd_caps:   db 0
kbd_dead:   db 0
kbd_qout:   db 0
kbd_qraw:   db 0

kbd_compose_inner:
    cmp byte [kbd_qout], 0
    je .no_qout
    test al, al
    jnz .stash
    mov al, [kbd_qout]
    mov byte [kbd_qout], 0
    ret
.stash:
    mov [kbd_qraw], al
    mov al, [kbd_qout]
    mov byte [kbd_qout], 0
    ret
.no_qout:
    test al, al
    jnz .process
    cmp byte [kbd_qraw], 0
    je .none
    mov al, [kbd_qraw]
    mov byte [kbd_qraw], 0
.process:
    cmp al, 2
    je .caps
    cmp al, 0x11                ; v4.2 flechas/Home/End/Supr
    jb .not_nav
    cmp al, 0x15
    ja .not_nav
    mov byte [kbd_dead], 0
    ret
.not_nav:
    cmp al, 3
    jb .normal
    cmp al, 6
    ja .normal
    mov [kbd_dead], al
    xor al, al
    ret
.caps:
    xor byte [kbd_caps], 1
    call kbd_led_sync           ; v4.0c: LED Caps = estado real
    xor al, al
    ret
.none:
    xor al, al
    ret
.normal:
    cmp byte [kbd_dead], 0
    jne .dead
    jmp .caps_apply
.dead:
    push rbx
    push rcx
    push r8
    movzx r8, byte [kbd_dead]   ; acento 3..6
    mov byte [kbd_dead], 0
    cmp al, ' '
    je .standalone
    mov rcx, r8
    sub rcx, 3
    shl rcx, 4                  ; 16 bytes por acento
    lea rcx, [kbd_comp_tbl + rcx]
    xor rbx, rbx
.find_v:
    cmp rbx, 10
    jae .no_comp
    cmp al, [kbd_vowels + rbx]
    je .comp_hit
    inc rbx
    jmp .find_v
.comp_hit:
    mov al, [rcx + rbx]
    pop r8
    pop rcx
    pop rbx
    jmp .caps_apply             ; v5.1: Caps tambien en compuestas
.no_comp:
    mov [kbd_qout], al          ; sale acento solo y luego la tecla
.standalone:
    mov al, [kbd_dead_alone + r8 - 3]
    pop r8
    pop rcx
    pop rbx
    ret
.caps_apply:
    cmp byte [kbd_caps], 0
    je .out
    cmp al, 'a'
    jb .chk_upper
    cmp al, 'z'
    ja .chk_latin_lo
    sub al, 32
    ret
.chk_latin_lo:                  ; v5.1: n~/acentos/cedilla Latin-1
    cmp al, 0xE0
    jb .chk_upper
    cmp al, 0xFE
    ja .out
    cmp al, 0xF7                ; division, no letra
    je .out
    sub al, 32
    ret
.chk_upper:
    cmp al, 'A'
    jb .chk_latin_hi
    cmp al, 'Z'
    ja .chk_latin_hi
    add al, 32
    ret
.chk_latin_hi:
    cmp al, 0xC0
    jb .out
    cmp al, 0xDE
    ja .out
    cmp al, 0xD7
    je .out
    add al, 32
.out:
    ret

kbd_vowels: db 'aeiouAEIOU'
; Por acento: a e i o u A E I O U + 6 relleno
kbd_comp_tbl:
    db 0xE1,0xE9,0xED,0xF3,0xFA, 0xC1,0xC9,0xCD,0xD3,0xDA, 0,0,0,0,0,0 ; agudo
    db 0xE4,0xEB,0xEF,0xF6,0xFC, 0xC4,0xCB,0xCF,0xD6,0xDC, 0,0,0,0,0,0 ; dieresis
    db 0xE0,0xE8,0xEC,0xF2,0xF9, 0xC0,0xC8,0xCC,0xD2,0xD9, 0,0,0,0,0,0 ; grave
    db 0xE2,0xEA,0xEE,0xF4,0xFB, 0xC2,0xCA,0xCE,0xD4,0xDB, 0,0,0,0,0,0 ; circunflejo
kbd_dead_alone: db 0xB4, 0xA8, '`', '^'

; --- Apagado ACPI (S5) ---
; Busca RSDP ([0x0518] UEFI o EBDA/ROM legacy), XSDT/RSDT -> FACP,
; parsea _S5_ en DSDT, habilita ACPI si hace falta y escribe
; SLP_TYPa/b | SLP_EN en PM1a/PM1b_CNT. Fallback puertos QEMU/Bochs.
; No vuelve si apaga; si todo falla, vuelve con AL=0.
acpi_pm1a:  dd 0
acpi_pm1b:  dd 0
acpi_smi:   dd 0
acpi_en:    db 0
acpi_typa:  db 0
acpi_typb:  db 0

acpi_shutdown:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    mov rax, [0x0518]
    test rax, rax
    jnz .have_rsdp
    movzx rsi, word [0x040E]
    shl rsi, 4
    cmp rsi, 0x80000
    jb .rom
    cmp rsi, 0xA0000
    jae .rom
    mov rcx, 1024
    call .find_rsdp
    test rax, rax
    jnz .have_rsdp
.rom:
    mov rsi, 0xE0000
    mov rcx, 0x20000
    call .find_rsdp
    test rax, rax
    jz .fallback
.have_rsdp:
    mov rbx, rax
    cmp byte [rbx + 15], 2
    jb .rsdt
    mov rsi, [rbx + 24]         ; XSDT
    test rsi, rsi
    jz .rsdt
    mov r8, 0x1000000000
    cmp rsi, r8
    jae .rsdt
    mov eax, [rsi + 4]
    cmp eax, 36
    jb .fallback
    sub eax, 36
    shr eax, 3
    mov rcx, rax
    add rsi, 36
.xloop:
    test rcx, rcx
    jz .fallback
    mov rdi, [rsi]
    test rdi, rdi
    jz .xnext
    cmp rdi, r8
    jae .xnext
    cmp dword [rdi], 0x50434146 ; "FACP"
    je .fadt
.xnext:
    add rsi, 8
    dec rcx
    jmp .xloop
.rsdt:
    mov esi, [rbx + 16]
    test esi, esi
    jz .fallback
    mov eax, [rsi + 4]
    cmp eax, 36
    jb .fallback
    sub eax, 36
    shr eax, 2
    mov rcx, rax
    add rsi, 36
.rloop:
    test rcx, rcx
    jz .fallback
    mov edi, [rsi]
    test edi, edi
    jz .rnext
    cmp dword [rdi], 0x50434146
    je .fadt
.rnext:
    add rsi, 4
    dec rcx
    jmp .rloop
.fadt:
    cmp dword [rdi + 4], 76     ; v5.1: FADT corto no se lee a ciegas
    jb .fallback
    mov eax, [rdi + 48]
    mov [acpi_smi], eax
    mov al, [rdi + 52]
    mov [acpi_en], al
    mov eax, [rdi + 64]
    mov [acpi_pm1a], eax
    mov eax, [rdi + 68]
    mov [acpi_pm1b], eax
    cmp dword [acpi_pm1a], 0
    je .fallback
    cmp dword [rdi + 4], 148    ; FADT corto (legacy): sin X_DSDT
    jb .dsdt32
    mov rsi, [rdi + 140]        ; X_DSDT (ACPI 2+)
    test rsi, rsi
    jz .dsdt32
    mov rax, 0x1000000000
    cmp rsi, rax
    jae .dsdt32
    jmp .dsdt
.dsdt32:
    mov esi, [rdi + 40]         ; DSDT 32-bit
    test esi, esi
    jz .fallback
.dsdt:
    cmp dword [rsi], 0x54445344 ; "DSDT"
    jne .fallback
    mov ecx, [rsi + 4]          ; longitud
    cmp ecx, 36
    jb .fallback
    lea rdx, [rsi + rcx]        ; fin
    add rsi, 36
.s5_scan:
    lea rax, [rsi + 4]
    cmp rax, rdx
    jae .fallback
    cmp dword [rsi], 0x5F35535F ; "_S5_"
    je .s5_found
    inc rsi
    jmp .s5_scan
.s5_found:
    cmp byte [rsi - 1], 0x08    ; v5.1: NameOp antes; si no es el
    jne .s5_resume              ; _S5_ de verdad, seguir escaneando
    add rsi, 4
    cmp rsi, rdx
    jae .fallback
    cmp byte [rsi], 0x12        ; PackageOp
    jne .s5_scan                ; no era: seguir desde aqui
    inc rsi
    cmp rsi, rdx
    jae .fallback
    ; PkgLength: bits 7-6 = bytes extra
    movzx eax, byte [rsi]
    inc rsi
    shr eax, 6
    add rsi, rax
    cmp rsi, rdx
    jae .fallback
    inc rsi                     ; NumElements
    jmp .s5_pkg
.s5_resume:
    inc rsi
    jmp .s5_scan
.s5_pkg:
    call .aml_int
    jc .fallback
    mov [acpi_typa], al
    call .aml_int
    jc .fallback
    mov [acpi_typb], al
    ; Habilitar ACPI si SCI_EN (bit0 PM1a) no esta puesto
    mov edx, [acpi_pm1a]
    in ax, dx
    test ax, 1
    jnz .do_off
    cmp dword [acpi_smi], 0
    je .do_off
    mov edx, [acpi_smi]
    mov al, [acpi_en]
    out dx, al
    mov rcx, 1000000
.wait_sci:
    mov edx, [acpi_pm1a]
    in ax, dx
    test ax, 1
    jnz .do_off
    dec rcx
    jnz .wait_sci
.do_off:
    cli
    movzx eax, byte [acpi_typa]
    shl eax, 10
    or eax, 1 << 13             ; SLP_EN
    mov edx, [acpi_pm1a]
    out dx, ax
    cmp dword [acpi_pm1b], 0
    je .halt
    movzx eax, byte [acpi_typb]
    shl eax, 10
    or eax, 1 << 13
    mov edx, [acpi_pm1b]
    out dx, ax
.halt:
    hlt
    jmp .halt
.fallback:
    ; QEMU i440fx/q35 y Bochs: SLP_EN con tipo 5 (o valor directo)
    cli
    mov dx, 0xB004
    mov ax, 0x2000
    out dx, ax
    mov dx, 0x604
    mov ax, 0x2000
    out dx, ax
    mov dx, 0x4004
    mov ax, 0x3400
    out dx, ax
    sti
    xor eax, eax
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
.find_rsdp:                     ; rsi=inicio rcx=len -> rax o 0
    push rbx
    push rcx
    push rsi
    mov rbx, 0x2052545020445352 ; "RSD PTR "
.fr_loop:
    cmp qword [rsi], rbx
    je .fr_found
    add rsi, 16
    sub rcx, 16
    ja .fr_loop
    xor rax, rax
    jmp .fr_out
.fr_found:
    mov rax, rsi
.fr_out:
    pop rsi
    pop rcx
    pop rbx
    ret
.aml_int:                       ; rsi -> al valor, rsi avanza, CF error
    cmp rsi, rdx                ; v5.1: dentro del DSDT (rdx=fin)
    jae .ai_err
    movzx eax, byte [rsi]
    cmp al, 0x00                ; ZeroOp
    je .ai_zero
    cmp al, 0x01                ; OneOp
    je .ai_one
    cmp al, 0x0A                ; BytePrefix
    je .ai_byte
    cmp al, 0x0B                ; WordPrefix
    je .ai_word
    cmp al, 0x0C                ; DWordPrefix
    je .ai_dword
    stc
    ret
.ai_zero:
    inc rsi
    xor eax, eax
    clc
    ret
.ai_one:
    inc rsi
    mov eax, 1
    clc
    ret
.ai_byte:
    lea rax, [rsi + 2]
    cmp rax, rdx
    ja .ai_err
    mov al, [rsi + 1]
    add rsi, 2
    clc
    ret
.ai_word:
    lea rax, [rsi + 3]
    cmp rax, rdx
    ja .ai_err
    mov al, [rsi + 1]
    add rsi, 3
    clc
    ret
.ai_dword:
    lea rax, [rsi + 5]
    cmp rax, rdx
    ja .ai_err
    mov al, [rsi + 1]
    add rsi, 5
    clc
    ret
.ai_err:
    stc
    ret

; --- Latin-1 -> consola (v4.0) ---
; Entrada AL=byte interno >=0xA1. Legacy: AL=CP437. GOP: AL=letra base
; y acento en [0x600F8], o AL=0 y RSI=glifo custom (inv ! ? agudo dieresis).
vga_ext:
    cmp byte [0x0509], 1
    je .gop
    push rcx
    xor rcx, rcx
.cp_loop:
    cmp byte [font_cp437_tbl + rcx], 0
    je .cp_done
    cmp al, [font_cp437_tbl + rcx]
    je .cp_hit
    add rcx, 2
    jmp .cp_loop
.cp_hit:
    mov al, [font_cp437_tbl + rcx + 1]
.cp_done:
    pop rcx
    ret
.gop:
    mov byte [0x600F8], 0
    cmp al, 0xA1
    je .custom0
    cmp al, 0xBF
    je .custom1
    cmp al, 0xB4
    je .custom2
    cmp al, 0xA8
    je .custom3
    push rcx
    xor rcx, rcx
.ext_loop:
    cmp byte [font_ext_tbl + rcx], 0
    je .ext_miss
    cmp al, [font_ext_tbl + rcx]
    je .ext_hit
    add rcx, 3
    jmp .ext_loop
.ext_hit:
    mov al, [font_ext_tbl + rcx + 2]
    mov [0x600F8], al
    mov al, [font_ext_tbl + rcx + 1]
    pop rcx
    ret
.ext_miss:
    pop rcx
    mov al, ' '
    ret
.custom0:
    lea rsi, [font_custom_tbl]
    xor al, al
    ret
.custom1:
    lea rsi, [font_custom_tbl + 8]
    xor al, al
    ret
.custom2:
    lea rsi, [font_custom_tbl + 16]
    xor al, al
    ret
.custom3:
    lea rsi, [font_custom_tbl + 24]
    xor al, al
    ret

; v4.0: Latin-1 interno -> consola. GOP: letra base + acento encima
; (1 agudo 2 dieresis 3 grave 4 circunflejo 5 tilde 6 cedilla).
; Legacy VGA texto: traduccion a CP437. Pares/triples terminados en 0.
font_ext_tbl:
    db 0xE1,'a',1, 0xE9,'e',1, 0xED,'i',1, 0xF3,'o',1, 0xFA,'u',1, 0xC1,'A',1
    db 0xC9,'E',1, 0xCD,'I',1, 0xD3,'O',1, 0xDA,'U',1, 0xE4,'a',2, 0xEB,'e',2
    db 0xEF,'i',2, 0xF6,'o',2, 0xFC,'u',2, 0xC4,'A',2, 0xCB,'E',2, 0xCF,'I',2
    db 0xD6,'O',2, 0xDC,'U',2, 0xE0,'a',3, 0xE8,'e',3, 0xEC,'i',3, 0xF2,'o',3
    db 0xF9,'u',3, 0xC0,'A',3, 0xC8,'E',3, 0xCC,'I',3, 0xD2,'O',3, 0xD9,'U',3
    db 0xE2,'a',4, 0xEA,'e',4, 0xEE,'i',4, 0xF4,'o',4, 0xFB,'u',4, 0xC2,'A',4
    db 0xCA,'E',4, 0xCE,'I',4, 0xD4,'O',4, 0xDB,'U',4, 0xF1,'n',5, 0xD1,'N',5
    db 0xE7,'c',6, 0xC7,'C',6
    db 0
font_cp437_tbl:
    db 0xA1,0xAD, 0xA8,0xF9, 0xB4,0xF4, 0xBF,0xA8, 0xC0,0xB7, 0xC1,0xB5, 0xC2,0xB6, 0xC4,0x8E
    db 0xC7,0x80, 0xC8,0xD4, 0xC9,0x90, 0xCA,0xD2, 0xCB,0xD3, 0xCC,0xDE, 0xCD,0xD6, 0xCE,0xD7
    db 0xCF,0xD8, 0xD1,0xA5, 0xD2,0xE3, 0xD3,0xE0, 0xD4,0xE2, 0xD6,0x99, 0xD9,0xEB, 0xDA,0xE9
    db 0xDB,0xEA, 0xDC,0x9A, 0xE0,0x85, 0xE1,0xA0, 0xE2,0x83, 0xE4,0x84, 0xE7,0x87, 0xE8,0x8A
    db 0xE9,0x82, 0xEA,0x88, 0xEB,0x89, 0xEC,0x8D, 0xED,0xA1, 0xEE,0x8C, 0xEF,0x8B, 0xF1,0xA4
    db 0xF2,0x95, 0xF3,0xA2, 0xF4,0x93, 0xF6,0x94, 0xF9,0x97, 0xFA,0xA3, 0xFB,0x96, 0xFC,0x81
    db 0
; v5.1: font_accent_r0/r1 duplicadas aqui sin uso fuera (las
; vivas son accent_r0_tbl/r1_tbl de vga_text.asm).
font_custom_tbl: ; 0xA1 0xBF 0xB4 0xA8
    db 0x18,0x00,0x18,0x18,0x18,0x3C,0x3C,0x00 ; inv ! espejo vertical de !
    db 0x00,0x0C,0x00,0x0C,0x06,0x03,0x33,0x1E ; inv ? rotado 180 de ?
    db 0x0C,0x18,0x30,0x00,0x00,0x00,0x00,0x00 ; agudo solo
    db 0x24,0x00,0x00,0x00,0x00,0x00,0x00,0x00 ; dieresis sola

; Pliega A-Z a minusculas en el comando (buf_in 0x70000, bytes 1..15):
; /SAVE con CapsLock funciona igual que /save. v4.3b: ademas valida
; el comando EXACTO (AL=1 ok, AL=0 -> [?] cmd en el kernel). Antes el
; despacho era por primera letra (l/r/m/g/n/p/d/k/q) y save/sabe/
; salir/apagar no miraban el terminador: /savex guardaba, /salirx y
; /apagarx apagaban, /loax cargaba, /resetx borraba, /quitx
; reiniciaba. Espacios finales se recortan (/save␣ guarda, como
; antes); /ping y /dns admiten argumento, /kbd solo es/en.
cmd_fold:
    cld
    mov rcx, 1
.fold:
    cmp rcx, 16
    jae .trim_init
    mov al, [0x70000 + rcx]
    test al, al
    jz .trim_init
    cmp al, 'A'
    jb .fold_next
    cmp al, 'Z'
    ja .fold_next
    add al, 32
    mov [0x70000 + rcx], al
.fold_next:
    inc rcx
    jmp .fold
.trim_init:
    mov rsi, 0x70001
.find0:
    cmp byte [rsi], 0
    je .trim
    inc rsi
    cmp rsi, 0x70100
    jb .find0
.trim:
    cmp rsi, 0x70001
    jb .table
    dec rsi
    cmp byte [rsi], ' '
    jne .table
    mov byte [rsi], 0
    jmp .trim
.table:
    lea rsi, [rel cmd_tbl]
.entry:
    movzx rcx, byte [rsi]       ; longitud, 0 = fin de tabla
    test rcx, rcx
    jz .bad
    inc rsi                     ; rsi = nombre
    mov r8, rsi
    mov r9, rcx
    mov rdi, 0x70001
    repe cmpsb
    jne .next
    mov al, [r8 + r9]           ; tipo: 0 exacto, 1 argumento, 2 kbd
    test al, al
    jz .exact_end
    cmp al, 1
    je .arg_end
    cmp byte [rdi], 0           ; /kbd, /kbd es, /kbd en; nada mas
    je .ok
    cmp dword [rdi], ' es'
    je .ok
    cmp dword [rdi], ' en'
    je .ok
    jmp .next
.exact_end:
    cmp byte [rdi], 0
    je .ok
    jmp .next
.arg_end:
    cmp byte [rdi], 0
    je .ok
    cmp byte [rdi], ' '
    je .ok
.next:
    lea rsi, [r8 + r9 + 1]
    jmp .entry
.ok:
    mov al, 1
    ret
.bad:
    xor eax, eax
    ret
cmd_tbl:
    db 4, 'save', 0
    db 4, 'sabe', 0             ; guino adoptado: /sabe = /save
    db 5, 'salir', 0
    db 6, 'apagar', 0
    db 4, 'load', 0
    db 5, 'reset', 0
    db 3, 'mut', 0
    db 3, 'mst', 0
    db 4, 'grow', 0
    db 3, 'net', 1
    db 3, 'web', 1
    db 4, 'webs', 1
    db 10, 'webscorpus', 1
    db 7, 'tlsdiag', 0
    db 9, 'webcorpus', 1
    db 4, 'ping', 1
    db 3, 'dns', 1
    db 3, 'kbd', 2
    db 4, 'quit', 0
    db 2, 'ls', 0               ; v4.4 explorador
    db 3, 'cat', 1
    db 6, 'corpus', 1
    db 5, 'busca', 1            ; v4.7 buscar/crecer/guardia
    db 5, 'crece', 1
    db 6, 'fuente', 1
    db 7, 'guardia', 0
    db 4, 'help', 0             ; v4.8 lista de comandos
    db 7, 'ingesta', 1          ; v4.9 atencion de ingesta
    db 5, 'tier2', 0            ; v7 LSH/INT8/Pareto
    db 5, 'tier3', 0            ; v8 sistema vivo
    db 0

; --- Autoload al arrancar (v4.0): si hay cerebro valido en el pendrive
; se restaura solo, aviso discreto de una linea. Sin cerebro: virgen
; en silencio. Nunca sobrescribe el disco: guardar sigue siendo /save.
imp_persist_load: dq 0
imp_kbd_sync:     dq 0
imp_idle_state:   dq 0
imp_str_loaded:   dq 0
autoload:
    mov byte [kbd_caps], 0      ; arranque siempre minusculas
    mov byte [kbd_dead], 0
    mov byte [kbd_qout], 0
    mov byte [kbd_qraw], 0
    call kbd_led_sync           ; v4.0c: LED Caps apagado, NumLock on
    ; Drenar cola HID y prev_rep: un Caps centinela heredado del
    ; firmware (o informe inicial con 0x39) no debe togglear despues
    ; del reset. Offsets xHCI: q_head +0x13F, q_tail +0x140,
    ; prev_rep +0xB7 (relativos a &xh_base).
    push rax
    push r12
    mov r12, [rel imp_xh_base]
    mov al, [r12 + 0x140]
    mov [r12 + 0x13F], al
    mov qword [r12 + 0xB7], 0
    pop r12
    pop rax
    mov byte [usb_quiet], 1
    call qword [rel imp_persist_load]
    mov byte [usb_quiet], 0
    test al, al
    jz .virgen
    call qword [rel imp_kbd_sync]
    mov rax, [rel imp_idle_state]
    mov byte [rax], 1           ; idle_settled: sin consolidar tras load
    mov byte [rax + 1], 0       ; idle_budget
    mov byte [r15 + 0xAB1], 0
    call qword [0x100048]       ; v7 Tier2: indice desde replay
    mov al, 0x0A
    call net_attr
    mov rsi, [rel imp_str_loaded]
    call qword [rel imp_vga_print]
    ret                         ; no caer a .virgen: 2o rebuild
.virgen:
    call qword [0x100048]       ; v7 Tier2: indice vacio limpio
    ret

; --- v4.0c: sincronia LED HID + diagnostico /kbd ---
; Carne N95 v4.0/v4.0b: mayusculas siempre, Caps invertia. Sospechosos:
; estado Caps/LED heredado del firmware y teclado que manda Report ID
; (byte0=2 leido como Shift; heuristica en xh_handle_report). Aqui:
; SET_REPORT Output (LEDs) al arrancar (Caps off, NumLock on) y en
; cada toggle de Caps, para que LED y estado interno nunca diverjan.
; Offsets xHCI rel &xh_base: mem +0x20 slot +0x34 iface +0x48
; ready +0x50 ep0_st +0x57 xf_done +0x6E xf_code +0x6F setup +0xA2
; ctrl_buf +0xAA ctrl_len +0xB2 ctrl_dir +0xB6 prev_rep +0xB7
; proto +0x141. EP0 del teclado: anillo +0x6000 en xh_mem.
kbd_led_res: db 0xEE            ; EE sin USB, FF timeout, otro xf_code
kbd_led_sync:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov r12, [rel imp_xh_base]
    cmp byte [r12 + 0x50], 1    ; xh_ready: sin teclado USB no hay LED HID
    jne .out
    mov al, [kbd_caps]
    shl al, 1                   ; bit1 Caps, bit0 NumLock siempre on
    or al, 1
    mov rdx, [r12 + 0x20]       ; xh_mem
    mov [rdx + 0x8000], al      ; buffer descriptor, libre ahora
    lea rax, [rdx + 0x8000]
    mov [r12 + 0xAA], rax       ; ctrl_buf
    mov dword [r12 + 0xB2], 1   ; ctrl_len
    mov byte [r12 + 0xB6], 0    ; ctrl_dir OUT
    mov al, 0x21                ; host->device, class, interface
    mov ah, 9                   ; SET_REPORT
    mov bx, 0x0200              ; Output report, ID 0
    mov ecx, [r12 + 0x48]       ; wIndex = interfaz HID
    mov dx, 1                   ; wLength = 1
    call qword [rel imp_xh_mk_setup]
    mov byte [r12 + 0x6E], 0    ; xf_done
    mov rax, [r12 + 0xA2]       ; setup packet
    mov ebx, 8
    mov ecx, (2 << 10) | (1 << 6) | (2 << 16) ; Setup+IDT+TRT OUT
    mov rsi, 0x6000
    lea rdi, [r12 + 0x57]       ; xh_ep0_st
    call qword [rel imp_xh_enq]
    mov rax, [r12 + 0xAA]
    mov ebx, 1
    mov ecx, 3 << 10            ; Data OUT
    mov rsi, 0x6000
    lea rdi, [r12 + 0x57]
    call qword [rel imp_xh_enq]
    xor rax, rax
    xor ebx, ebx
    mov ecx, (4 << 10) | (1 << 5) | (1 << 16) ; Status IN + IOC
    mov rsi, 0x6000
    lea rdi, [r12 + 0x57]
    call qword [rel imp_xh_enq]
    mov eax, [r12 + 0x34]       ; slot teclado
    mov edx, 1                  ; DCI EP0
    call qword [rel imp_xh_doorbell]
    mov rcx, 20000000
.wait:
    call qword [rel imp_xh_events]
    cmp byte [r12 + 0x6E], 1
    je .done
    pause
    dec rcx
    jnz .wait
    mov byte [kbd_led_res], 0xFF
    jmp .out
.done:
    mov al, [r12 + 0x6F]        ; xf_code: 1 = LED aceptado
    mov [kbd_led_res], al
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Diag /kbd: caps interno, byte modificador y ultimo informe crudo
; (prev_rep, ya sin Report ID si lo habia), SET_PROTOCOL ok?, LED xf.
kbd_diag:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push r12
    mov r12, [rel imp_xh_base]
    mov rsi, kbd_str_caps
    call qword [rel imp_vga_print]
    movzx eax, byte [kbd_caps]
    call qword [rel imp_vga_print_dec]
    mov rsi, kbd_str_mod
    call qword [rel imp_vga_print]
    mov al, [r12 + 0xB7]
    call kbd_hex2
    mov rsi, kbd_str_rep
    call qword [rel imp_vga_print]
    xor rbx, rbx
.rep_loop:
    mov al, [r12 + rbx + 0xB7]
    call kbd_hex2
    inc rbx
    cmp rbx, 8
    jb .rep_loop
    mov rsi, kbd_str_proto
    call qword [rel imp_vga_print]
    movzx eax, byte [r12 + 0x141]
    call qword [rel imp_vga_print_dec]
    mov rsi, kbd_str_led
    call qword [rel imp_vga_print]
    mov al, [kbd_led_res]
    call kbd_hex2
    mov rsi, kbd_str_rdy
    call qword [rel imp_vga_print]
    movzx eax, byte [r12 + 0x50]
    call qword [rel imp_vga_print_dec]
    mov al, 10
    call qword [rel imp_vga_putchar]
    pop r12
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret
kbd_hex2:                       ; AL -> dos digitos hex
    push rax
    push rcx
    push rdx
    movzx ecx, al
    shr eax, 4
    and eax, 15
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
kbd_str_caps:  db " caps=", 0
kbd_str_mod:   db " mod=", 0
kbd_str_rep:   db " rep=", 0
kbd_str_proto: db " proto=", 0
kbd_str_led:   db " led=", 0
kbd_str_rdy:   db " rdy=", 0

; --- v4.2d: SIN autorepeticion + editor con cursor ---
; Carne v4.2c: Backspace/flechas repetian sin parar pese a tope duro
; y sin catch-up (prev_rep rancio en el N95: la suelta nunca se veia
; y cada pulsacion rearmaba 200 mas). Autorepeat DESACTIVADO del todo:
; una pulsacion = una tecla, pulsacion a pulsacion. El editor con
; cursor (flechas/Home/End/Supr/insertar) queda intacto.
kbd_compose:
    test al, al
    jnz .tecla
    push rax
    call busca_idle_tick        ; v4.7: crecer por si misma en idle
    pop rax
    jmp kbd_compose_inner
.tecla:
    push rax
    call busca_activity
    pop rax
    jmp kbd_compose_inner

; Editor: AL=0 reset (captura fila/col tras "Tu> "), AL=tecla edita,
; devuelve AL=10 y RBX=len solo con Enter; resto AL=0. Cursor visible
; invertido (attr 0x70) sobre el caracter o el espacio final. Redibuja
; la linea entera (<=255) en cada tecla: simple y sin deriva al
; envolver filas; scroll si la linea empuja contra el fondo.
imp_vga_row: dq 0
imp_vga_col: dq 0
imp_vga_scroll: dq 0
imp_vga_write_cell: dq 0
ed_len: dq 0
ed_cur: dq 0
ed_row: db 0
ed_col: db 0
ed_plain: db 0
line_editor:
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    test al, al
    jnz .key
    mov qword [ed_len], 0
    mov qword [ed_cur], 0
    mov byte [ed_plain], 0
    mov rax, [rel imp_vga_row]
    mov al, [rax]
    mov [ed_row], al
    mov rax, [rel imp_vga_col]
    mov al, [rax]
    mov [ed_col], al
    call ed_draw
    jmp .out0
.key:
    cmp al, 10
    je .enter
    cmp al, 8
    je .bs
    cmp al, 0x11
    je .left
    cmp al, 0x12
    je .right
    cmp al, 0x13
    je .home
    cmp al, 0x14
    je .end
    cmp al, 0x15
    je .del
    cmp al, 32
    jb .out0
    cmp qword [ed_len], 255
    jae .out0
    movzx r8, al                ; insertar en cursor
    mov rcx, [ed_len]
    sub rcx, [ed_cur]
    jz .ins_put
    mov rsi, 0x70000
    add rsi, [ed_len]
    dec rsi
    lea rdi, [rsi + 1]
    std
    rep movsb
    cld
.ins_put:
    mov rax, [ed_cur]
    mov [0x70000 + rax], r8b
    inc qword [ed_len]
    inc qword [ed_cur]
    jmp .redraw
.bs:
    cmp qword [ed_cur], 0
    je .out0
    dec qword [ed_cur]
    jmp .del_at_cur
.del:
    mov rax, [ed_cur]
    cmp rax, [ed_len]
    jae .out0
.del_at_cur:
    mov rcx, [ed_len]
    sub rcx, [ed_cur]
    dec rcx
    jz .del_done
    mov rsi, 0x70000
    add rsi, [ed_cur]
    lea rdi, [rsi]
    inc rsi
    cld
    rep movsb
.del_done:
    dec qword [ed_len]
    jmp .redraw
.left:
    cmp qword [ed_cur], 0
    je .out0
    dec qword [ed_cur]
    jmp .redraw
.right:
    mov rax, [ed_cur]
    cmp rax, [ed_len]
    jae .out0
    inc qword [ed_cur]
    jmp .redraw
.home:
    mov qword [ed_cur], 0
    jmp .redraw
.end:
    mov rax, [ed_len]
    mov [ed_cur], rax
.redraw:
    call ed_draw
.out0:
    xor eax, eax
    jmp .out
.enter:
    mov byte [ed_plain], 1
    call ed_draw
    mov byte [ed_plain], 0
    mov r8, [ed_len]
    call ed_pos                 ; RBX=row RCX=col del fin
    mov rax, [rel imp_vga_row]
    mov [rax], bl
    mov rax, [rel imp_vga_col]
    mov [rax], cl
    mov rbx, [ed_len]
    mov al, 10
.out:
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; Posicion de pantalla del indice R8 -> RBX=row, RCX=col
ed_pos:
    movzx rax, byte [ed_col]
    add rax, r8
    xor rdx, rdx
    mov rcx, 80
    div rcx                     ; rax=filas, rdx=col
    movzx rbx, byte [ed_row]
    add rbx, rax
    mov rcx, rdx
    ret

ed_draw:
    push rbx
    push rcx
    push rdx
    push r8
    push r9
    push r10
.scroll_chk:                    ; la linea (cursor incluido) cabe?
    mov r8, [ed_len]
    inc r8
    call ed_pos
    cmp rbx, 25
    jb .fits
    call qword [rel imp_vga_scroll]
    dec byte [ed_row]
    jmp .scroll_chk
.fits:
    xor r8, r8                  ; i = 0..len+1 (borra resto al acortar)
.loop:
    mov rax, [ed_len]
    inc rax
    cmp r8, rax
    ja .done
    mov al, ' '
    cmp r8, [ed_len]
    jae .have_ch
    mov al, [0x70000 + r8]
.have_ch:
    mov rdx, [rel imp_vga_attr]
    mov ah, [rdx]
    cmp byte [ed_plain], 1
    je .attr_ok
    cmp r8, [ed_cur]
    jne .attr_ok
    mov ah, 0x70                ; cursor invertido
.attr_ok:
    mov r9, rax
    call ed_pos
    mov rax, r9
    call qword [rel imp_vga_write_cell]
    inc r8
    jmp .loop
.done:
    cmp byte [ed_plain], 1
    je .out
    mov r8, [ed_cur]
    call ed_pos
    mov rax, [rel imp_vga_row]
    mov [rax], bl
    mov rax, [rel imp_vga_col]
    mov [rax], cl
.out:
    pop r10
    pop r9
    pop r8
    pop rdx
    pop rcx
    pop rbx
    ret
