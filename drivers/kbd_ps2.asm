[BITS 64]

; v3.8: selector de teclado ES/EN (HID xHCI + PS/2 comparten layout).
; kbd_layout: 0 = ES (defecto, teclado ES de Quique), 1 = EN.
; Persistencia: byte en Arena+0xAB0 (hueco libre tras estado mutacion
; 0x0980+304=0xAB0, antes de K_mem 0xAC0): 's'=ES, 'e'=EN, 0=ES (cerebros
; anteriores a v3.8, sin romper formato ni magic).
; v4.0 manos: n~/N~ c,/C, !inv ?inv salen en Latin-1 interno (tokens
; propios 50..58 en chat_core); acentos son teclas muertas (centinelas
; 3 agudo 4 dieresis 5 grave 6 circunflejo) y CapsLock centinela 2:
; compone el overlay (drivers/manos.asm via kbd_compose). AltGr ES.
kbd_layout: db 0
kbd_shift:  db 0
kbd_altgr:  db 0
kbd_e0:     db 0

; Tablas Set 1 EN (0x00..0x39)
kbd_map_low:
    db 0, 27, '1','2','3','4','5','6','7','8','9','0','-','=', 8, 0
    db 'q','w','e','r','t','y','u','i','o','p','[',']', 10, 0
    db 'a','s','d','f','g','h','j','k','l',';',39,'`', 0, '\'
    db 'z','x','c','v','b','n','m',',','.','/', 0, '*', 0, ' '

kbd_map_hi:
    db 0, 27, '!','@','#','$','%','^','&','*','(',')','_','+', 8, 0
    db 'Q','W','E','R','T','Y','U','I','O','P','{','}', 10, 0
    db 'A','S','D','F','G','H','J','K','L',':','"', '~', 0, '|'
    db 'Z','X','C','V','B','N','M','<','>','?', 0, '*', 0, ' '

kbd_numpad: db '789-456+1230.' ; 0x47..0x53, NumLock ignorado
; Delta ES PS/2: db scancode, sin_shift, con_shift ... 0
kbd_es_ps2:
    db 0x29, 0,   0        ; º ª (sin ASCII)
    db 0x03, '2', '"'      ; 2 "
    db 0x04, '3', 0        ; 3 ·
    db 0x08, '7', '/'      ; 7 /
    db 0x09, '8', '('      ; 8 (
    db 0x0A, '9', ')'      ; 9 )
    db 0x0B, '0', '='      ; 0 =
    db 0x0C, 39,  '?'      ; ' ?
    db 0x0D, 0xA1, 0xBF    ; v4.2c tecla ¡/¿: sin Shift ¡, con Shift ¿
    db 0x1A, 5, 6          ; ` ^ teclas muertas
    db 0x1B, '+', '*'      ; + *
    db 0x27, 0xF1, 0xD1    ; ñ Ñ Latin-1
    db 0x28, 3, 4          ; ´ ¨ teclas muertas
    db 0x2B, 0xE7, 0xC7    ; ç Ç Latin-1
    db 0x33, ',', ';'      ; , ;
    db 0x34, '.', ':'      ; . :
    db 0x35, '-', '_'      ; - _
    db 0x56, '<', '>'      ; < > (tecla extra ISO)
    db 0
; AltGr ES PS/2: db scancode, char ... 0
kbd_altgr_ps2:
    db 0x02, '|'           ; AltGr+1
    db 0x03, '@'           ; AltGr+2
    db 0x04, '#'           ; AltGr+3
    db 0x05, '~'           ; AltGr+4
    db 0x29, '\'           ; AltGr+º
    db 0x1A, '['           ; AltGr+`
    db 0x1B, ']'           ; AltGr++
    db 0x2B, '}'           ; AltGr+ç
    db 0

; Busca delta ES: AL=tecla, AH=shift(0/1), RSI=tabla(3B/entrada).
; -> AL=char (puede ser 0), CF=1 si no hay delta. Preserva rbx/rcx.
kbd_es_lookup:
    push rbx
    push rcx
    mov bl, al
    mov bh, ah
.loop:
    mov cl, [rsi]
    test cl, cl
    jz .miss
    cmp cl, bl
    je .hit
    add rsi, 3
    jmp .loop
.hit:
    mov al, [rsi + 1]
    test bh, bh
    jz .out
    mov al, [rsi + 2]
.out:
    clc
    pop rcx
    pop rbx
    ret
.miss:
    stc
    pop rcx
    pop rbx
    ret

; Busca AltGr: AL=tecla, RSI=tabla(2B/entrada) -> AL=char o 0. Preserva rbx.
kbd_altgr_lookup:
    push rbx
    mov bl, al
.loop:
    cmp byte [rsi], 0
    je .miss
    cmp [rsi], bl
    je .hit
    add rsi, 2
    jmp .loop
.hit:
    mov al, [rsi + 1]
    pop rbx
    ret
.miss:
    xor al, al
    pop rbx
    ret

; Guarda layout en Arena+0xAB0 ('s'/'e'). Requiere r15=Arena.
kbd_store_arena:
    push rax
    mov al, 's'
    cmp byte [kbd_layout], 0
    je .wr
    mov al, 'e'
.wr:
    mov [r15 + 0xAB0], al
    pop rax
    ret

; Lee layout de Arena+0xAB0 tras /load: 'e'=EN, resto=ES.
kbd_sync_arena:
    mov byte [kbd_layout], 0
    cmp byte [r15 + 0xAB0], 'e'
    jne .done
    mov byte [kbd_layout], 1
.done:
    ret

kbd_flush:
    push rax
.loop:
    in al, 0x64
    cmp al, 0xFF                ; sin i8042 (USB-only) el puerto lee FF
    je .done
    test al, 1
    jz .done
    in al, 0x60
    jmp .loop
.done:
    pop rax
    ret

kbd_wait_confirm:
    push rax
    call kbd_flush
.loop:
    call kbd_poll_ascii
    cmp al, 10
    je .ok
    cmp al, 27
    je .reboot
    pause
    jmp .loop
.reboot:
    mov al, 0xFE
    out 0x64, al
    hlt
.ok:
    pop rax
    ret

; Sondeo no bloqueante: devuelve AL = ASCII si hay tecla pulsada, 0 si no hay nada
kbd_poll_raw:
    call xh_poll_ascii
    test al, al
    jnz .xh_ret
    cmp byte [xh_ready], 1
    je .xh_ret                  ; USB manda: PS/2 legacy duplicaria Caps/Shift
    push rbx
    push rsi
.chk:
    in al, 0x64
    cmp al, 0xFF
    je .none
    test al, 1
    jz .none
    in al, 0x60
    cmp byte [kbd_e0], 1
    je .e0_code
    cmp al, 0xE0
    je .e0_set
    cmp al, 0x2A
    je .sh1
    cmp al, 0x36
    je .sh1
    cmp al, 0x3A
    je .caps
    cmp al, 0xAA
    je .sh0
    cmp al, 0xB6
    je .sh0
    test al, 0x80
    jnz .chk
    cmp al, 0x56
    je .map                     ; tecla ISO < > (fuera de tabla EN)
    cmp al, 0x47
    jb .chk39
    cmp al, 0x53
    ja .chk
    movzx rbx, al
    mov al, [kbd_numpad + rbx - 0x47]
    jmp .ret
.chk39:
    cmp al, 0x39
    ja .chk
.map:
    movzx rbx, al               ; rbx = scancode
    cmp byte [kbd_altgr], 1
    jne .no_altgr
    cmp byte [kbd_layout], 0
    jne .none                   ; AltGr solo en ES; en EN se ignora la tecla
    mov al, bl
    mov rsi, kbd_altgr_ps2
    call kbd_altgr_lookup
    jmp .ret
.no_altgr:
    cmp byte [kbd_layout], 0
    jne .en
    mov al, bl
    mov ah, [kbd_shift]
    mov rsi, kbd_es_ps2
    call kbd_es_lookup
    jnc .ret
.en:
    cmp rbx, 0x39
    ja .none                    ; 0x56 en EN: sin mapa
    cmp byte [kbd_shift], 1
    je .hi
    mov al, [kbd_map_low + rbx]
    jmp .ret
.hi:
    mov al, [kbd_map_hi + rbx]
.ret:
    pop rsi
    pop rbx
    ret
.e0_set:
    mov byte [kbd_e0], 1
    jmp .chk
.e0_code:
    mov byte [kbd_e0], 0
    cmp al, 0x1C                ; Enter numpad
    je .np_enter
    cmp al, 0x35                ; / numpad
    je .np_slash
    cmp al, 0x4B                ; v4.2 editor flechas/Home/End/Supr
    je .nav_left
    cmp al, 0x4D
    je .nav_right
    cmp al, 0x47
    je .nav_home
    cmp al, 0x4F
    je .nav_end
    cmp al, 0x53
    je .nav_del
    cmp al, 0x38                ; AltGr make
    je .ag1
    cmp al, 0xB8                ; AltGr break
    je .ag0
    jmp .chk                    ; resto E0 (flechas, Ctrl der): ignorar
.nav_left:
    mov al, 0x11
    jmp .ret
.nav_right:
    mov al, 0x12
    jmp .ret
.nav_home:
    mov al, 0x13
    jmp .ret
.nav_end:
    mov al, 0x14
    jmp .ret
.nav_del:
    mov al, 0x15
    jmp .ret
.np_enter:
    mov al, 10
    jmp .ret
.np_slash:
    mov al, '/'
    jmp .ret
.ag1:
    mov byte [kbd_altgr], 1
    jmp .chk
.ag0:
    mov byte [kbd_altgr], 0
    jmp .chk
.caps:
    mov al, 2
    jmp .ret
.sh1:
    mov byte [kbd_shift], 1
    jmp .chk
.sh0:
    mov byte [kbd_shift], 0
    jmp .chk
.none:
    xor al, al
    pop rsi
    pop rbx
.xh_ret:
    ret
