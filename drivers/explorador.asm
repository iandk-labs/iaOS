; drivers/explorador.asm - iaOS v4.4: explorador FAT16 + corpus + exactos
; Particion de datos tipo 0x0C tras cerebro 0xDA y ESP: /ls lista la
; raiz, /cat muestra un .txt y /corpus lo incorpora como dialogos.
; Solo lectura, nombres 8.3, raiz (sin subdirectorios todavia).
; Lee por USB MSC si esta presente; si no, ATA PIO legacy. Antes de
; tocar nada exige MBR con 0xDA en LBA 32768 (disco iaOS, no interno).
; Comandos exactos: validador cmd_fold de v4.3b (ls/cat/corpus
; anadidos a su tabla); /salie o /savex dan [?] cmd y no ejecutan.
imp_ata_read:   dq 0
imp_chat_train: dq 0
imp_chat_reply: dq 0

FS_SEC   equ 0x70800            ; sector datos/dir (512)
FS_FAT   equ 0x70a00            ; sector FAT cacheado (512)
FS_Q     equ 0x70c00            ; prompt corpus (256)
FS_A     equ 0x70d00            ; respuesta corpus (512) v7
FS_REPLY equ 0x70f00            ; verificacion corpus (512) v7
FS_NAME  equ 0x71100            ; nombre 8.3 normalizado (11)
FS_LINE  equ 0x71200            ; linea de corpus (512)
FS_QLIST equ 0x71400            ; prompts del lote 8x64
FS_ALIST equ 0x71600            ; respuestas lote 8x512 (v7 aire)
FS_BATCH equ 0x71110            ; flag kernel: solo upsert

fs_part:      dq 0
fs_part_sec:  dq 0
fs_fat_lba:   dq 0
fs_root_lba:  dq 0
fs_data_lba:  dq 0
fs_fat_cur:   dq -1
fs_spc:       dd 0
fs_root_secs: dd 0
fs_arg:       dq 0
fs_word_len:  dq 0
fs_cb:        dq 0
fs_found:     db 0
fs_file_cl:   dd 0
fs_file_size: dd 0
fs_cl:        dd 0
fs_next_cl:   dd 0
fs_left:      dd 0
fs_cur_lba:   dq 0
fs_sec_left:  dd 0
fs_pos:       dd 0
fs_sec_bytes: dd 0
fs_bom:       db 0
fs_cnt_ok:    dd 0
fs_cnt_exact: dd 0
fs_cnt_skip:  dd 0

fs_print:                       ; rsi -> pantalla
    jmp qword [rel imp_vga_print]
fs_putc:                        ; al -> pantalla
    jmp qword [rel imp_vga_putchar]
fs_dec:                         ; rax -> pantalla
    jmp qword [rel imp_vga_print_dec]
fs_nl:
    push rax
    mov al, 10
    call fs_putc
    pop rax
    ret

; rdx=LBA, rsi=buf512 -> al=1 ok
fs_read_sector:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    cmp byte [usb_present], 1
    jne .ata
    cmp byte [usb_ready], 1
    jne .ata
    mov r12, [rel imp_xh_base]
    call usb_swap_in
    mov al, 0x28                ; READ(10)
    mov ecx, 1
    call usb_rw10
    push rax
    call usb_swap_out
    pop rax
    jmp .out
.ata:
    mov eax, edx
    mov rdi, rsi
    call qword [rel imp_ata_read]
    jc .fail
    mov eax, 1
    jmp .out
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

; Monta la particion de datos. -> al=1 ok
fs_mount:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov qword [fs_part], 0
    xor edx, edx
    mov rsi, FS_SEC
    call fs_read_sector
    test al, al
    jz .fail
    cmp word [FS_SEC + 510], 0xAA55
    jne .fail
    xor ebx, ebx                ; hay cerebro 0xDA@32768?
    xor ecx, ecx
.part:
    cmp ecx, 4
    jae .parts_done
    mov eax, ecx
    shl eax, 4
    lea rsi, [FS_SEC + rax + 446]
    cmp byte [rsi + 4], 0xDA
    jne .chk_fat
    cmp dword [rsi + 8], 32768
    jne .chk_fat
    mov ebx, 1
    jmp .next
.chk_fat:
    cmp byte [rsi + 4], 0x0C
    je .fat
    cmp byte [rsi + 4], 0x06
    je .fat
    cmp byte [rsi + 4], 0x0E
    jne .next
.fat:
    cmp qword [fs_part], 0
    jne .next
    mov eax, [rsi + 8]
    mov [fs_part], rax
    mov eax, [rsi + 12]
    mov [fs_part_sec], rax
.next:
    inc ecx
    jmp .part
.parts_done:
    test ebx, ebx
    jz .fail
    cmp qword [fs_part], 98304
    jb .fail                    ; datos tras cerebro, nunca encima
    cmp qword [fs_part_sec], 2048
    jb .fail
    mov rdx, [fs_part]
    mov rsi, FS_SEC
    call fs_read_sector
    test al, al
    jz .fail
    cmp word [FS_SEC + 510], 0xAA55
    jne .fail
    cmp word [FS_SEC + 11], 512 ; bytes/sector
    jne .fail
    movzx eax, byte [FS_SEC + 13] ; sectores/cluster
    test eax, eax
    jz .fail
    cmp eax, 128
    ja .fail
    mov ecx, eax
    dec ecx
    and ecx, eax
    jnz .fail                   ; potencia de dos
    mov [fs_spc], eax
    movzx eax, word [FS_SEC + 14] ; reservados
    test eax, eax
    jz .fail
    add rax, [fs_part]
    mov [fs_fat_lba], rax
    movzx ecx, byte [FS_SEC + 16] ; FATs
    test ecx, ecx
    jz .fail
    cmp ecx, 2
    ja .fail
    movzx eax, word [FS_SEC + 22] ; sectores/FAT (FAT16)
    test eax, eax
    jz .fail
    imul rax, rcx
    add rax, [fs_fat_lba]
    mov [fs_root_lba], rax
    movzx eax, word [FS_SEC + 17] ; entradas raiz
    test eax, eax
    jz .fail
    shl eax, 5
    shr eax, 9
    mov [fs_root_secs], eax
    add rax, [fs_root_lba]
    mov [fs_data_lba], rax
    sub rax, [fs_part]
    cmp rax, [fs_part_sec]
    jae .fail
    mov qword [fs_fat_cur], -1
    mov eax, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; eax=cluster -> eax=siguiente (0 = fin/error)
fs_next_cluster:
    push rbx
    push rcx
    push rdx
    push rsi
    mov ebx, eax
    shl eax, 1
    mov ecx, eax
    shr eax, 9
    add rax, [fs_fat_lba]
    cmp rax, [fs_fat_cur]
    je .cached
    mov [fs_fat_cur], rax
    mov rdx, rax
    mov rsi, FS_FAT
    call fs_read_sector
    test al, al
    jz .zero
.cached:
    and ecx, 511
    movzx eax, word [FS_FAT + rcx]
    cmp eax, 0xFFF8
    jae .zero
    cmp eax, 2
    jb .zero
    jmp .out
.zero:
    xor eax, eax
.out:
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Recorre la raiz llamando [fs_cb] con rsi=entrada; cb al=1 para.
fs_root_each:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    mov byte [fs_found], 0
    xor r12d, r12d              ; sector raiz
.sec:
    cmp r12d, [fs_root_secs]
    jae .done
    mov rdx, [fs_root_lba]
    add rdx, r12
    mov rsi, FS_SEC
    call fs_read_sector
    test al, al
    jz .done
    xor r13d, r13d              ; entrada
.ent:
    cmp r13d, 16
    jae .next_sec
    mov eax, r13d
    shl eax, 5
    lea rsi, [FS_SEC + rax]
    cmp byte [rsi], 0
    je .done                    ; fin del directorio
    cmp byte [rsi], 0xE5
    je .next_ent
    cmp byte [rsi + 11], 0x0F   ; LFN: se salta (8.3 manda)
    je .next_ent
    test byte [rsi + 11], 0x08  ; etiqueta volumen
    jnz .next_ent
    call qword [fs_cb]
    test al, al
    jnz .found
.next_ent:
    inc r13d
    jmp .ent
.next_sec:
    inc r12d
    jmp .sec
.found:
    mov byte [fs_found], 1
.done:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

fs_print_name:                  ; rsi=entrada 8.3
    push rax
    push rcx
    push rsi
    mov rcx, 8
.base:
    mov al, [rsi]
    cmp al, ' '
    je .dot
    call fs_putc
    inc rsi
    dec rcx
    jnz .base
.dot:
    pop rsi
    push rsi
    cmp byte [rsi + 8], ' '
    je .done
    mov al, '.'
    call fs_putc
    lea rsi, [rsi + 8]
    mov rcx, 3
.ext:
    mov al, [rsi]
    cmp al, ' '
    je .done
    call fs_putc
    inc rsi
    dec rcx
    jnz .ext
.done:
    pop rsi
    pop rcx
    pop rax
    ret

fs_cb_ls:                       ; rsi=entrada -> al=0 seguir
    push rsi
    call fs_print_name
    test byte [rsi + 11], 0x10
    jz .file
    mov rsi, fs_str_dir
    call fs_print
    jmp .nl
.file:
    mov al, ' '
    call fs_putc
    mov eax, [rsi + 28]
    call fs_dec
.nl:
    call fs_nl
    pop rsi
    xor eax, eax
    ret

fs_cb_find:                     ; rsi=entrada -> al=1 si es el buscado
    push rcx
    push rsi
    push rdi
    test byte [rsi + 11], 0x10
    jnz .no
    mov rdi, FS_NAME
    mov rcx, 11
    cld
    repe cmpsb
    jne .no
    pop rdi
    pop rsi
    movzx eax, word [rsi + 26]
    mov [fs_file_cl], eax
    mov eax, [rsi + 28]
    mov [fs_file_size], eax
    push rsi
    push rdi
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    ret

; Normaliza [fs_arg] a 8.3 en FS_NAME. Sin extension -> .TXT
fs_normalize:
    push rax
    push rcx
    push rsi
    push rdi
    mov rdi, FS_NAME
    mov rcx, 11
    mov al, ' '
    cld
    rep stosb
    mov rsi, [fs_arg]
    mov rdi, FS_NAME
    xor ecx, ecx
.base:
    mov al, [rsi]
    test al, al
    jz .no_ext
    cmp al, '.'
    je .ext_start
    cmp ecx, 8
    jae .fail
    call fs_name_char
    jc .fail
    mov [rdi + rcx], al
    inc rsi
    inc ecx
    jmp .base
.no_ext:
    test ecx, ecx
    jz .fail
    mov byte [FS_NAME + 8], 'T'
    mov word [FS_NAME + 9], 'XT'
    jmp .ok
.ext_start:
    test ecx, ecx
    jz .fail
    inc rsi
    xor ecx, ecx
.ext:
    mov al, [rsi]
    test al, al
    jz .ext_done
    cmp ecx, 3
    jae .fail
    call fs_name_char
    jc .fail
    mov [FS_NAME + 8 + rcx], al
    inc rsi
    inc ecx
    jmp .ext
.ext_done:
    test ecx, ecx
    jz .fail
.ok:
    mov eax, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret
fs_name_char:                   ; al -> al mayuscula valida o carry
    cmp al, 'a'
    jb .chk
    cmp al, 'z'
    ja .chk
    sub al, 32
.chk:
    cmp al, 'A'
    jb .num
    cmp al, 'Z'
    jbe .ok
.num:
    cmp al, '0'
    jb .punct
    cmp al, '9'
    jbe .ok
.punct:
    cmp al, '_'
    je .ok
    cmp al, '-'
    je .ok
    stc
    ret
.ok:
    clc
    ret

; Abre [fs_arg] para lectura en flujo. -> al=1 ok (monta incluido)
fs_open:
    push rcx
    push rsi
    call fs_mount
    test al, al
    jz .fail
    call fs_normalize
    test al, al
    jz .fail
    mov qword [fs_cb], fs_cb_find
    call fs_root_each
    cmp byte [fs_found], 1
    jne .fail
    mov eax, [fs_file_cl]
    mov [fs_cl], eax
    mov eax, [fs_file_size]
    mov [fs_left], eax
    mov dword [fs_sec_left], 0
    mov dword [fs_pos], 512
    mov dword [fs_sec_bytes], 0
    mov byte [fs_bom], 0
    mov eax, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rsi
    pop rcx
    ret

; -> al=byte, carry=EOF
fs_getc_raw:
    push rbx
    push rcx
    push rdx
    push rsi
    cmp dword [fs_left], 0
    je .eof
    mov eax, [fs_pos]
    cmp eax, [fs_sec_bytes]
    jb .have
    cmp dword [fs_sec_left], 0
    jne .load_sec
    cmp dword [fs_cl], 2
    jb .eof
    mov eax, [fs_cl]
    call fs_next_cluster
    mov [fs_next_cl], eax
    mov eax, [fs_cl]
    sub eax, 2
    imul eax, [fs_spc]
    add rax, [fs_data_lba]
    mov [fs_cur_lba], rax
    mov eax, [fs_spc]
    mov [fs_sec_left], eax
.load_sec:
    mov rdx, [fs_cur_lba]
    inc qword [fs_cur_lba]
    mov rsi, FS_SEC
    call fs_read_sector
    test al, al
    jz .eof
    dec dword [fs_sec_left]
    jnz .sec_ok
    mov eax, [fs_next_cl]
    mov [fs_cl], eax
.sec_ok:
    mov eax, [fs_left]
    cmp eax, 512
    jbe .bytes_ok
    mov eax, 512
.bytes_ok:
    mov [fs_sec_bytes], eax
    mov dword [fs_pos], 0
.have:
    mov eax, [fs_pos]
    movzx eax, byte [FS_SEC + rax]
    inc dword [fs_pos]
    dec dword [fs_left]
    clc
    jmp .out
.eof:
    stc
.out:
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; -> al=caracter Latin-1/ASCII, carry=EOF. UTF-8 -> Latin-1, BOM fuera.
fs_getc_text:
    push rbx
.again:
    call fs_getc_raw
    jc .out
    cmp byte [fs_bom], 0
    jne .no_bom
    mov byte [fs_bom], 1
    cmp al, 0xEF
    jne .no_bom
    call fs_getc_raw
    jc .out
    call fs_getc_raw
    jc .out
    jmp .again
.no_bom:
    cmp al, 13
    je .again
    cmp al, 9
    jne .not_tab
    mov al, ' '
    jmp .ok
.not_tab:
    cmp al, 0xC3
    je .utf_c3
    cmp al, 0xC2
    je .utf_c2
    cmp al, 0xC0
    jae .utf_skip
    cmp al, 10
    je .ok
    cmp al, ' '
    jae .ok
    mov al, ' '
    jmp .ok
.utf_c3:
    call fs_getc_raw
    jc .out
    cmp al, 0x80                ; v5.1: continuacion invalida =
    jb .no_bom                  ; siguiente caracter, no basura
    cmp al, 0xC0
    jae .no_bom
    add al, 0x40                ; C3 xx -> Latin-1 C0..FF
    jmp .ok
.utf_c2:
    call fs_getc_raw
    jc .out
    cmp al, 0x80
    jb .no_bom
    cmp al, 0xC0
    jae .no_bom
    cmp al, 0xA0
    jae .ok                     ; A1=¡ BF=¿ etc tal cual
    mov al, ' '
    jmp .ok
.utf_skip:
    call fs_getc_raw
    jc .out
    cmp al, 0x80
    jb .no_bom                  ; v5.1: byte inicial del siguiente
    cmp al, 0xC0                ; caracter: procesarlo, no tragarlo
    jb .utf_skip
    jmp .no_bom
.ok:
    clc
.out:
    pop rbx
    ret

fs_do_ls:
    call fs_mount
    test al, al
    jz .fail
    mov al, 0x0B
    call net_attr
    mov rsi, fs_str_ls
    call fs_print
    mov qword [fs_cb], fs_cb_ls
    call fs_root_each
    ret
.fail:
    mov rsi, fs_str_nofs
    jmp fs_print

fs_do_cat:
    push rbx
    call fs_open
    test al, al
    jz .fail
    mov ebx, 8192
.loop:
    call fs_getc_text
    jc .done
    call fs_putc
    dec ebx
    jnz .loop
    mov rsi, fs_str_more
    call fs_print
.done:
    call fs_nl
    pop rbx
    ret
.fail:
    mov rsi, fs_str_nofile
    call fs_print
    pop rbx
    ret

; Lee una linea en FS_LINE (max 511). -> rax=len, carry=EOF sin datos
fs_read_line:
    push rbx
    push rcx
    push rdi
    mov rdi, FS_LINE
    xor ebx, ebx
.loop:
    call fs_getc_text
    jc .eof
    cmp al, 10
    je .done
    cmp ebx, 511
    jae .loop                   ; linea larga: se descarta el exceso
    mov [rdi + rbx], al
    inc ebx
    jmp .loop
.eof:
    test ebx, ebx
    jz .eof_empty
.done:
    mov byte [rdi + rbx], 0
    mov eax, ebx
    clc
    jmp .out
.eof_empty:
    stc
.out:
    pop rdi
    pop rcx
    pop rbx
    ret

; rsi=origen -> rsi tras espacios
fs_skip_spaces:
    cmp byte [rsi], ' '
    jne .done
    inc rsi
    jmp fs_skip_spaces
.done:
    ret

; rsi=texto, rdi=destino, rcx=max-1: copia recortando espacios finales
fs_copy_trim:
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    xor ebx, ebx
.cp:
    mov al, [rsi + rbx]
    test al, al
    jz .trim
    cmp rbx, rcx
    jae .trim
    mov [rdi + rbx], al
    inc rbx
    jmp .cp
.trim:
    test rbx, rbx
    jz .end
    cmp byte [rdi + rbx - 1], ' '
    jne .end
    dec rbx
    jmp .trim
.end:
    mov byte [rdi + rbx], 0
    mov rax, rbx
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

; Tribunal de corpus: no pisar un prompt ya sabido con otra respuesta,
; no repetir el mismo dialogo. -> al=1 entrenar, 0 omitir
fs_tribunal:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rcx, [r15 + 0x70]       ; dialogos en replay
    xor ebx, ebx
.slot:
    cmp rbx, rcx
    jae .train
    mov rdx, rbx
    shl rdx, 10
    lea rsi, [r15 + rdx + 0x6800]
    mov rdi, FS_Q
.cmp_q:
    mov al, [rsi]
    cmp al, [rdi]
    jne .next
    test al, al
    jz .same_q
    inc rsi
    inc rdi
    jmp .cmp_q
.same_q:
    xor eax, eax                ; ya existe: duplicado o conflicto
    jmp .out
.next:
    inc rbx
    jmp .slot
.train:
    mov eax, 1
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Recoge FS_Q -> FS_A en el lote: tribunal + upsert sin entrenar aun.
; El entrenamiento va una vez al final (fs_corpus_finish): entrenar
; dialogo a dialogo repite el replay triangular y en QEMU eran ~10 s
; por dialogo; por lotes el conjunto se asienta junto.
fs_train_dialogue:
    push rax
    push rcx
    push rsi
    push rdi
    cmp byte [FS_Q], 0
    je .skip
    cmp byte [FS_A], 0
    je .skip
    cmp dword [fs_cnt_ok], 8    ; v7.0b: FS_QLIST/FS_ALIST son 8;
    jae .skip                   ; ningun llamador puede pasar de ahi
    call fs_tribunal
    test al, al
    jz .skip
    mov al, '.'
    call fs_putc                ; progreso: un punto por dialogo
    mov eax, [fs_cnt_ok]
    shl eax, 6
    lea rdi, [FS_QLIST + rax]
    mov rsi, FS_Q
    mov rcx, 63
    call fs_copy_trim
    mov eax, [fs_cnt_ok]
    shl eax, 9
    lea rdi, [FS_ALIST + rax]
    mov rsi, FS_A
    mov rcx, 511
    call fs_copy_trim
    mov byte [FS_BATCH], 1
    mov rsi, FS_Q
    mov rdi, FS_A
    call qword [rel imp_chat_train] ; solo upsert (flag en kernel)
    mov byte [FS_BATCH], 0
    inc dword [fs_cnt_ok]
    jmp .done
.skip:
    inc dword [fs_cnt_skip]
.done:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

; Entrena el lote junto y verifica cada dialogo; v5.0: el que no
; asiente exacto se reentrena con el regimen completo de "="
; (chat_train_pair: epocas + replay entrelazado de todo + crecer)
; hasta 3 ciclos de verificacion. Lo comido, fuerza de "=".
; Tribunal/guardia protegen despues.
fs_corpus_finish:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    cmp dword [fs_cnt_ok], 0
    je .done
    ; inicial de cada dialogo (sin replay triangular), si cabia en lista
    xor ebx, ebx
.init:
    cmp ebx, [fs_cnt_ok]
    jae .scan_init
    mov eax, ebx
    shl eax, 6
    lea rsi, [FS_QLIST + rax]
    cmp byte [rsi + 62], 0
    jne .init_next
    mov eax, ebx
    shl eax, 9
    lea rdi, [FS_ALIST + rax]
    cmp byte [rdi + 510], 0
    jne .init_next
    mov byte [FS_BATCH], 2
    call qword [rel imp_chat_train]
    mov byte [FS_BATCH], 0
.init_next:
    inc ebx
    jmp .init
.scan_init:
    ; dialogo con respuesta mas larga del replay como disparador:
    ; entrenarlo ejecuta el replay entrelazado de todo el conjunto.
    xor ebx, ebx                ; slot
    xor ecx, ecx                ; mejor longitud
    xor edx, edx                ; mejor slot
.scan:
    cmp rbx, [r15 + 0x70]
    jae .train_batch
    mov rax, rbx
    shl rax, 10
    lea rsi, [r15 + rax + 0x6800 + 256]
    xor eax, eax
.len:
    cmp byte [rsi + rax], 0
    je .len_done
    inc rax
    cmp rax, 511
    jb .len
.len_done:
    cmp rax, rcx
    jbe .next
    mov rcx, rax
    mov rdx, rbx
.next:
    inc rbx
    jmp .scan
.train_batch:
    mov rax, rdx
    shl rax, 10
    lea rsi, [r15 + rax + 0x6800]
    lea rdi, [rsi + 256]
    call qword [rel imp_chat_train]
    ; verificacion dialogo a dialogo, ciclos de consolidacion
    xor r12d, r12d              ; ciclo
.verify_cycle:
    mov dword [fs_cnt_exact], 0 ; exactos del ciclo final
    xor ebx, ebx
.verify:
    cmp ebx, [fs_cnt_ok]
    jae .verify_done
    mov eax, ebx
    shl eax, 6
    lea rsi, [FS_QLIST + rax]
    mov rdi, FS_REPLY
    call qword [rel imp_chat_reply]
    mov eax, ebx
    shl eax, 9
    lea rdi, [FS_ALIST + rax]
    mov rsi, FS_REPLY
.cmp:
    mov al, [rsi]
    cmp al, [rdi]
    jne .retrain
    test al, al
    jz .exact
    inc rsi
    inc rdi
    jmp .cmp
.exact:
    inc dword [fs_cnt_exact]
    jmp .next_v
.retrain:
    ; solo si Q/A cabian en la lista (sin truncar)
    mov eax, ebx
    shl eax, 6
    lea rsi, [FS_QLIST + rax]
    cmp byte [rsi + 62], 0
    jne .next_v
    mov eax, ebx
    shl eax, 9
    lea rdi, [FS_ALIST + rax]
    cmp byte [rdi + 510], 0
    jne .next_v
    call qword [rel imp_chat_train]
    mov eax, ebx
    shl eax, 6
    lea rsi, [FS_QLIST + rax]
    mov rdi, FS_REPLY
    call qword [rel imp_chat_reply]
    mov eax, ebx
    shl eax, 9
    lea rdi, [FS_ALIST + rax]
    mov rsi, FS_REPLY
.cmp2:
    mov al, [rsi]
    cmp al, [rdi]
    jne .next_v
    test al, al
    jz .exact
    inc rsi
    inc rdi
    jmp .cmp2
.next_v:
    inc ebx
    jmp .verify
.verify_done:
    mov eax, [fs_cnt_exact]
    cmp eax, [fs_cnt_ok]
    jae .done                   ; todo exacto: consolidado
    inc r12d
    cmp r12d, 3
    jb .verify_cycle            ; otro ciclo fuerza "=" a los flojos
.done:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Prompt desde las primeras palabras de FS_A -> FS_Q
fs_prompt_from_a:
    push rax
    push rbx
    push rcx
    xor ebx, ebx
    xor ecx, ecx                ; espacios vistos
.cp:
    cmp ebx, 60
    jae .end
    mov al, [FS_A + rbx]
    test al, al
    jz .end
    mov [FS_Q + rbx], al
    inc rbx
    cmp al, ' '
    jne .cp
    inc ecx
    cmp ecx, 6
    jb .cp
    dec rbx                     ; fuera el espacio final
.end:
    test rbx, rbx
    jz .zero
    mov al, [FS_Q + rbx - 1]
    cmp al, ' '
    je .cut
    cmp al, '.'
    je .cut
    cmp al, ','
    je .cut
    cmp al, ':'
    je .cut
    cmp al, ';'
    jne .zero
.cut:
    dec rbx
    jmp .end
.zero:
    mov byte [FS_Q + rbx], 0
    pop rcx
    pop rbx
    pop rax
    ret

; Texto suelto: trocea la linea en dialogos de <=250 chars,
; cortando en fin de frase si cae cerca (v4.9 aire).
fs_corpus_plain:                ; rsi=linea
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
.chunk:
    call fs_skip_spaces
    cmp byte [rsi], 0
    je .done
    cmp dword [fs_cnt_ok], 8
    jae .done
    ; longitud del trozo: hasta 250 o fin; frase cerrada si puede
    xor ebx, ebx
.len:
    cmp byte [rsi + rbx], 0
    je .have_len
    inc rbx
    cmp rbx, 500
    jb .len
    ; buscar ". " hacia atras (frase cerrada, >=150)
    mov rcx, rbx
.cut_frase:
    dec rcx
    cmp rcx, 300
    jb .cut_espacio
    cmp byte [rsi + rcx], '.'
    jne .cut_frase
    cmp byte [rsi + rcx + 1], ' '
    jne .cut_frase
    lea rbx, [rcx + 1]          ; incluye el punto
    jmp .have_len
.cut_espacio:
    mov rcx, rbx
.cut:
    dec rcx
    jz .have_len
    cmp byte [rsi + rcx], ' '
    jne .cut
    mov rbx, rcx
.have_len:
    cmp rbx, 3
    jb .done
    mov rdi, FS_A
    xor ecx, ecx
.cp:
    cmp rcx, rbx
    jae .cp_done
    mov al, [rsi + rcx]
    mov [rdi + rcx], al
    inc rcx
    jmp .cp
.cp_done:
    mov byte [rdi + rcx], 0
    push rsi
    push rbx
    call fs_prompt_from_a
    call fs_train_dialogue
    pop rbx
    pop rsi
    add rsi, rbx
    jmp .chunk
.done:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

fs_do_corpus:
    push rbx
    push rsi
    push rdi
    call fs_open
    test al, al
    jz .fail
    mov dword [fs_cnt_ok], 0
    mov dword [fs_cnt_exact], 0
    mov dword [fs_cnt_skip], 0
.line:
    cmp dword [fs_cnt_ok], 8
    jae .report
    call fs_read_line
    jc .report
    mov rsi, FS_LINE
    call fs_skip_spaces
    cmp byte [rsi], 0
    je .line
    cmp byte [rsi], '#'
    je .line
    ; buscar "=>"
    mov rbx, rsi
.find:
    cmp byte [rbx], 0
    je .plain
    cmp word [rbx], '=>'
    je .dialogue
    inc rbx
    jmp .find
.dialogue:
    mov byte [rbx], 0           ; Q = antes, A = despues
    mov rdi, FS_Q
    mov rcx, 255
    call fs_copy_trim           ; rsi=Q crudo
    lea rsi, [rbx + 2]
    call fs_skip_spaces
    mov rdi, FS_A
    mov rcx, 511
    call fs_copy_trim
    call fs_train_dialogue
    jmp .line
.plain:
    call fs_corpus_plain        ; rsi=linea
    jmp .line
.report:
    call fs_corpus_finish
    mov al, 0x0A
    call net_attr
    mov rsi, fs_str_corpus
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
    jmp .out
.fail:
    mov rsi, fs_str_nofile
    call fs_print
.out:
    pop rdi
    pop rsi
    pop rbx
    ret

; --- Comandos exactos + explorador ---
; Entrada: buf_in con /comando ya plegado a minusculas (cmd_fold).
; -> al=0 comando conocido (sigue el kernel), 1 hecho aqui, 2 malo.
fs_word_eq:                     ; rsi=palabra esperada -> al=1 si casa
    push rcx
    push rsi
    push rdi
    mov rdi, 0x70001
    xor ecx, ecx
.loop:
    mov al, [rsi + rcx]
    test al, al
    jz .end_word
    cmp al, [rdi + rcx]
    jne .no
    inc rcx
    jmp .loop
.end_word:
    cmp rcx, [fs_word_len]
    jne .no
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    ret

fs_cmd:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    ; palabra = buf_in+1 hasta espacio o fin; arg = resto sin espacios
    mov rsi, 0x70001
    xor ecx, ecx
.wlen:
    mov al, [rsi + rcx]
    test al, al
    jz .wlen_done
    cmp al, ' '
    je .wlen_done
    inc rcx
    cmp rcx, 32
    jb .wlen
.wlen_done:
    mov [fs_word_len], rcx
    lea rsi, [rsi + rcx]
    call fs_skip_spaces
    mov [fs_arg], rsi
    ; ¿arg con espacios dentro? (para comandos de un solo arg)
    xor r12d, r12d              ; 1 si hay espacio en el arg
    mov rdi, rsi
.argscan:
    mov al, [rdi]
    test al, al
    jz .argdone
    cmp al, ' '
    jne .argnext
    mov r12d, 1
.argnext:
    inc rdi
    jmp .argscan
.argdone:
    ; explorador (exactos ya validados por cmd_fold v4.3b)
    mov rsi, fs_w_help
    call fs_word_eq
    test al, al
    jnz .cmd_help
    mov rsi, fs_w_ls
    call fs_word_eq
    test al, al
    jnz .cmd_ls
    mov rsi, fs_w_cat
    call fs_word_eq
    test al, al
    jnz .cmd_cat
    mov rsi, fs_w_corpus
    call fs_word_eq
    test al, al
    jnz .cmd_corpus
    mov rsi, fs_w_web
    call fs_word_eq
    test al, al
    jnz .cmd_web
    mov rsi, fs_w_webcorpus
    call fs_word_eq
    test al, al
    jnz .cmd_webcorpus
    mov rsi, fs_w_webs
    call fs_word_eq
    test al, al
    jnz .cmd_webs
    mov rsi, fs_w_webscorpus
    call fs_word_eq
    test al, al
    jnz .cmd_webscorpus
    mov rsi, fs_w_tlsdiag
    call fs_word_eq
    test al, al
    jnz .cmd_tlsdiag
    mov rsi, fs_w_busca
    call fs_word_eq
    test al, al
    jnz .cmd_busca
    mov rsi, fs_w_crece
    call fs_word_eq
    test al, al
    jnz .cmd_crece
    mov rsi, fs_w_fuente
    call fs_word_eq
    test al, al
    jnz .cmd_fuente
    mov rsi, fs_w_guardia
    call fs_word_eq
    test al, al
    jnz .cmd_guardia
    mov rsi, fs_w_ingesta
    call fs_word_eq
    test al, al
    jnz .cmd_ingesta
    mov rsi, fs_w_tier2
    call fs_word_eq
    test al, al
    jnz .cmd_tier2
    mov rsi, fs_w_tier3
    call fs_word_eq
    test al, al
    jnz .cmd_tier3
    mov rsi, fs_w_net
    call fs_word_eq
    test al, al
    jz .known
    mov rsi, [fs_arg]
    cmp dword [rsi], 'diag'
    jne .known
    cmp byte [rsi + 4], 0
    jne .bad
    call net_diag
    mov eax, 1
    jmp .out
.known:
    xor eax, eax                ; comando conocido: sigue el kernel
    jmp .out
.cmd_help:
    mov al, 0x0B
    call net_attr
    mov rsi, fs_str_help
    call fs_print
    mov eax, 1
    jmp .out
.cmd_web:
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .bad
    xor eax, eax
    call web_cmd
    mov eax, 1
    jmp .out
.cmd_webcorpus:
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .bad
    mov al, 1
    call web_cmd
    mov eax, 1
    jmp .out
.cmd_webs:
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .bad
    mov al, 2
    call web_cmd
    mov eax, 1
    jmp .out
.cmd_webscorpus:
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .bad
    mov al, 3
    call web_cmd
    mov eax, 1
    jmp .out
.cmd_tlsdiag:
    call tls_diag
    mov eax, 1
    jmp .out
.cmd_busca:
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .bad
    call busca_cmd_busca
    mov eax, 1
    jmp .out
.cmd_crece:
    mov rsi, [fs_arg]
    call busca_cmd_crece
    mov eax, 1
    jmp .out
.cmd_fuente:
    mov rsi, [fs_arg]
    call busca_cmd_fuente
    mov eax, 1
    jmp .out
.cmd_guardia:
    call busca_cmd_guardia
    mov eax, 1
    jmp .out
.cmd_ingesta:
    mov rsi, [fs_arg]
    call busca_cmd_ingesta
    mov eax, 1
    jmp .out
.cmd_tier2:
    call t2_cmd
    mov eax, 1
    jmp .out
.cmd_tier3:
    call qword [0x1000A8]       ; v8 Tier3 tribunal+telemetria
    mov eax, 1
    jmp .out
.cmd_ls:
    call fs_do_ls
    mov eax, 1
    jmp .out
.cmd_cat:
    call fs_arg_file_ok
    test al, al
    jz .bad
    call fs_do_cat
    mov eax, 1
    jmp .out
.cmd_corpus:
    call fs_arg_file_ok
    test al, al
    jz .bad
    call fs_do_corpus
    mov eax, 1
    jmp .out
.bad:
    mov eax, 2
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

fs_arg_file_ok:                 ; arg 8.3 de un solo token -> al=1
    push rcx
    push rsi
    mov rsi, [fs_arg]
    cmp byte [rsi], 0
    je .no
    xor ecx, ecx
.loop:
    mov al, [rsi + rcx]
    test al, al
    jz .done
    cmp al, ' '
    je .no
    cmp al, '/'
    je .no
    cmp al, '\'
    je .no
    inc rcx
    cmp rcx, 13
    jae .no
    jmp .loop
.done:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rsi
    pop rcx
    ret

fs_w_help:   db "help", 0
fs_str_help:
    db "[AYUDA] = respuesta (ensena)", 10
    db "/help /save(/sabe) /load /reset /salir /apagar /quit", 10
    db "/mut /mst /grow /tier2 /tier3 /kbd /ls /cat f /corpus f", 10
    db "/net [diag] /ping h /dns h /tlsdiag", 10
    db "/web u /webs u /webcorpus u /webscorpus u", 10
    db "/busca q /crece [tema] /guardia", 10
    db "/ingesta [come|rel|sor|red N|defecto]", 10
    db "/fuente [wiki|diccionario|libros|textos|citas|", 10
    db "universidad|ddg|api URL|URL|ninguna] (*=q)", 10, 0
fs_w_ls:     db "ls", 0
fs_w_cat:    db "cat", 0
fs_w_corpus: db "corpus", 0
fs_w_web:    db "web", 0
fs_w_webcorpus: db "webcorpus", 0
fs_w_webs:    db "webs", 0
fs_w_webscorpus: db "webscorpus", 0
fs_w_tlsdiag: db "tlsdiag", 0
fs_w_net:    db "net", 0
fs_w_busca:  db "busca", 0
fs_w_crece:  db "crece", 0
fs_w_fuente: db "fuente", 0
fs_w_guardia: db "guardia", 0
fs_w_ingesta: db "ingesta", 0
fs_w_tier2:   db "tier2", 0
fs_w_tier3:   db "tier3", 0
fs_str_ls:     db "[DATOS FAT16]", 10, 0
fs_str_dir:    db " <DIR>", 0
fs_str_nofs:   db "[?] sin datos FAT", 10, 0
fs_str_nofile: db "[?] archivo no", 10, 0
fs_str_more:   db 10, "[...]", 0
fs_str_corpus: db "[CORPUS] dialogos=", 0
fs_str_exact:  db " exactos=", 0
fs_str_skip:   db " omitidos=", 0
fs_str_savehint: db " (/save guarda)", 10, 0
