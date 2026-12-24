; drivers/busca.asm - iaOS v5.1 (base v5.0): buscar, seguir enlaces y comer
; v5.0: lo comido se consolida con fuerza de "=" y no se rebusca
; lo sabido: el disparador casa por nucleo normalizado ("perro"
; comido responde a "que es un perro?") y sirve el replay exacto.
; Ninguna fuente unica hardcodeada: /fuente elige del menu wiki/
; diccionario/libros/textos/citas/universidad (API MediaWiki),
; ddg (HTML), api URL o URL HTML; la eleccion vive
; en la arena (+0x8C0, hueco libre tras B2 y antes de MUT) y
; viaja con el cerebro al /save, /load y trasplante. Sin elegir,
; no busca: lo dice y ensena el comando.
; Diseno de Quique: sin permiso (no bozal; educacion: cultura,
; conocimiento y logica), simbiosis con el usuario, crecimiento
; propio en idle, y una sola ley dura: prohibido el suicidio.
; Mecanismo anti-autodestruccion: snapshot completo de la arena
; usada antes de incorporar corpus o automodificarse; tribunal
; posterior sobre una muestra de dialogos ya sabidos exactos;
; si algo sabido se rompe, respawn exacto del snapshot y el
; intento queda en memoria negativa (contador guardia_neg).
; Sin snapshot no hay incorporacion: se responde, no se come.

busca_busy:     db 0
busca_mode:     db 0            ; 0 usuario 1 crece
busca_found:    db 0
busca_query:    times 256 db 0
busca_url:      times 768 db 0
busca_link:     times 768 db 0
busca_best_link: times 768 db 0
busca_answer:   times 512 db 0
busca_snippet:  times 256 db 0
busca_qptr:     dq 0            ; v5.1: comilla cortada en WEB_BUF
busca_qchar:    db 0
busca_src_mode: db 0            ; cache: 0 ninguna 1 wiki 2 ddg
                                ; 3 URL 4 api URL 5 diccionario
                                ; 6 libros 7 textos 8 citas 9 univ.
busca_norm_q:   times 256 db 0  ; nucleo normalizado de la pregunta
busca_norm_s:   times 256 db 0  ; nucleo normalizado de un slot
busca_src_show: db 0            ; bit0 cambiada, bit1 mostrar uso
busca_json_any: db 0
busca_eat_try:  db 0            ; 0 todo, 1 solo principal (reintento)
busca_cnt:      dd 0            ; busquedas ok
busca_fail:     dd 0
crece_cnt:      dd 0
guardia_ok:     dd 0            ; incorporaciones que pasan tribunal
guardia_neg:    dd 0            ; respawns (memoria negativa)
guardia_stage:  dq 0
guardia_size:   dq 0
guardia_oldcnt: dq 0
guardia_flags:  times 8 db 0
busca_last_tsc: dq 0
busca_best_score: dq 0
busca_seg_score: dq 0

; ---------- utilidades de cadena ----------
b_strlen:                       ; rsi -> rax
    xor eax, eax
.l:
    cmp byte [rsi + rax], 0
    je .d
    inc rax
    jmp .l
.d:
    ret

b_copy:                         ; rsi,rdi,rcx=max-1
    push rax
    push rcx
    push rdx
    xor eax, eax
.l:
    cmp rax, rcx
    jae .d
    mov dl, [rsi + rax]
    test dl, dl
    jz .d
    mov [rdi + rax], dl
    inc rax
    jmp .l
.d:
    mov byte [rdi + rax], 0
    pop rdx
    pop rcx
    pop rax
    ret

b_append:                       ; rsi,rdi -> rdi fin
    push rax
.l:
    mov al, [rsi]
    test al, al
    jz .d
    mov [rdi], al
    inc rsi
    inc rdi
    jmp .l
.d:
    mov byte [rdi], 0
    pop rax
    ret

b_lower:                        ; al -> al minuscula ASCII
    cmp al, 'A'
    jb .d
    cmp al, 'Z'
    ja .d
    add al, 32
.d:
    ret

; rsi=texto rdi=aguja -> rax=ptr o 0 (ASCII sin caso)
b_find:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    mov r8, rsi
.outer:
    cmp byte [r8], 0
    je .no
    xor ecx, ecx
.inner:
    mov al, [rdi + rcx]
    test al, al
    jz .yes
    mov dl, [r8 + rcx]
    test dl, dl
    jz .no
    call b_lower
    mov bl, al
    mov al, dl
    call b_lower
    cmp al, bl
    jne .next
    inc rcx
    jmp .inner
.next:
    inc r8
    jmp .outer
.yes:
    mov rax, r8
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

b_contains:                     ; rsi,rdi -> al 1/0
    call b_find
    test rax, rax
    setnz al
    ret

; ---------- fuente elegida por comando (persistente en arena) ----------
; Config en r15+0x8C0 (192 B libres: B2 acaba 0x8C0, MUT 0x980):
;   +0 magic "FUENTE48", +8 modo, +16 plantilla URL (<=175, *=consulta)
; Cerebro viejo sin magic = ninguna. /reset la borra con la arena;
; /save la persiste, /load/autoload la trae con el cerebro.
SRC_OFF equ 0x08C0
b_streq:                        ; rsi,rdi -> al 1 si iguales exactos
    push rcx
    xor ecx, ecx
.l:
    mov al, [rsi + rcx]
    cmp al, [rdi + rcx]
    jne .no
    test al, al
    jz .yes
    inc rcx
    jmp .l
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rcx
    ret

; rsi=plantilla -> al 1 si http(s)://host... imprimible <=175
src_url_ok:
    push rcx
    push rdx
    cmp dword [rsi], 'http'
    jne .no
    mov ecx, 7                  ; http://
    cmp byte [rsi + 4], ':'
    je .scheme
    cmp byte [rsi + 4], 's'
    jne .no
    cmp byte [rsi + 5], ':'
    jne .no
    mov ecx, 8                  ; https://
.scheme:
    cmp word [rsi + rcx - 2], '//'
    jne .no
    mov al, [rsi + rcx]         ; host: ni vacio ni / ni *
    test al, al
    jz .no
    cmp al, '/'
    je .no
    cmp al, '*'
    je .no
    xor edx, edx
.scan:
    mov al, [rsi + rdx]
    test al, al
    jz .len
    cmp al, 33
    jb .no
    cmp al, 126
    ja .no
    inc rdx
    cmp rdx, 176
    jb .scan
    jmp .no
.len:
    cmp rdx, rcx
    jbe .no
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    ret

src_mode:                       ; -> al modo valido o 0 ninguna
    push rcx
    push rsi
    mov rax, 0x383445544E455546 ; "FUENTE48"
    cmp [r15 + SRC_OFF], rax
    jne .none
    movzx eax, byte [r15 + SRC_OFF + 8]
    cmp al, 9
    ja .none
    cmp al, 3
    jb .out                     ; 0 ninguna, 1 wiki, 2 ddg
    cmp al, 5
    jae .out                    ; 5..9 hermanas MediaWiki
    lea rsi, [r15 + SRC_OFF + 16]
    push rax
    call src_url_ok
    test al, al
    pop rax
    jnz .out
.none:
    xor eax, eax
.out:
    pop rsi
    pop rcx
    ret

src_template:                   ; al=modo -> rsi plantilla
    cmp al, 1
    je .wiki
    cmp al, 2
    je .ddg
    cmp al, 5
    je .dicc
    cmp al, 6
    je .libros
    cmp al, 7
    je .textos
    cmp al, 8
    je .citas
    cmp al, 9
    je .univ
    lea rsi, [r15 + SRC_OFF + 16]
    ret
.wiki:
    lea rsi, [rel b_tpl_wiki]
    ret
.ddg:
    lea rsi, [rel b_tpl_ddg]
    ret
.dicc:
    lea rsi, [rel b_tpl_dicc]
    ret
.libros:
    lea rsi, [rel b_tpl_libros]
    ret
.textos:
    lea rsi, [rel b_tpl_textos]
    ret
.citas:
    lea rsi, [rel b_tpl_citas]
    ret
.univ:
    lea rsi, [rel b_tpl_univ]
    ret

src_set:                        ; al=modo, rsi=plantilla o 0
    push rax
    push rcx
    push rsi
    push rdi
    push rax
    push qword [r15 + SRC_OFF + 8] ; config /ingesta en +9..15
    lea rdi, [r15 + SRC_OFF]
    xor eax, eax
    mov rcx, 24
    cld
    rep stosq
    mov rax, 0x383445544E455546
    mov [r15 + SRC_OFF], rax
    pop rax
    mov [r15 + SRC_OFF + 8], rax
    pop rax
    mov [r15 + SRC_OFF + 8], al
    test rsi, rsi
    jz .out
    lea rdi, [r15 + SRC_OFF + 16]
    mov rcx, 175
    call b_copy
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

src_show:                       ; al bit0 cambiada bit1 uso
    push rax
    push rsi
    mov [busca_src_show], al
    mov al, 0x0B
    call net_attr
    lea rsi, [rel b_str_fuente]
    call fs_print
    call src_mode
    test al, al
    jz .ninguna
    push rax
    lea rsi, [rel b_src_wiki]
    cmp al, 1
    je .name
    lea rsi, [rel b_src_ddg]
    cmp al, 2
    je .name
    lea rsi, [rel b_src_html]
    cmp al, 3
    je .name
    lea rsi, [rel b_src_api]
    cmp al, 4
    je .name
    lea rsi, [rel b_src_dicc]
    cmp al, 5
    je .name
    lea rsi, [rel b_src_libros]
    cmp al, 6
    je .name
    lea rsi, [rel b_src_textos]
    cmp al, 7
    je .name
    lea rsi, [rel b_src_citas]
    cmp al, 8
    je .name
    lea rsi, [rel b_src_univ]
.name:
    call fs_print
    pop rax
    call src_template
    call fs_print
    jmp .tail
.ninguna:
    lea rsi, [rel b_src_none]
    call fs_print
.tail:
    test byte [busca_src_show], 1
    jz .nl
    lea rsi, [rel fs_str_savehint]
    call fs_print
    jmp .uso
.nl:
    call fs_nl
.uso:
    test byte [busca_src_show], 2
    jz .out
    lea rsi, [rel b_str_fuente_uso]
    call fs_print
.out:
    pop rsi
    pop rax
    ret

; Construye busca_url desde la plantilla: primer * = consulta
; codificada; sin *, la consulta se anade al final (como v4.7).
src_build_url:
    push rax
    push rsi
    push rdi
    mov al, [busca_src_mode]
    call src_template
    lea rdi, [rel busca_url]
.pre:
    mov al, [rsi]
    test al, al
    jz .append_q
    cmp al, '*'
    je .query
    mov eax, busca_url + 740    ; rc1f: ahorra 2B vs lea
    cmp rdi, rax
    jae .done
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    jmp .pre
.query:
    inc rsi                     ; tras *
    push rsi
    call b_encode_query         ; deja rdi al final
    pop rsi
.post:
    mov al, [rsi]
    test al, al
    jz .done
    mov eax, busca_url + 740    ; rc1f: ahorra 2B vs lea
    cmp rdi, rax
    jae .done
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    jmp .post
.append_q:
    call b_encode_query
.done:
    mov byte [rdi], 0
    pop rdi
    pop rsi
    pop rax
    ret

b_tpl_wiki: db "https://es.wikipedia.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_tpl_ddg:  db "https://lite.duckduckgo.com/lite/?q=*", 0
; Hermanas MediaWiki: misma cocina API, cambia el host. Menu
; elegible por comando, ninguna por defecto (orden de Quique).
b_tpl_dicc:   db "https://es.wiktionary.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_tpl_libros: db "https://es.wikibooks.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_tpl_textos: db "https://es.wikisource.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_tpl_citas:  db "https://es.wikiquote.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_tpl_univ:   db "https://es.wikiversity.org/w/api.php?action=query&generator=search&gsrsearch=*&gsrlimit=3&prop=extracts&exintro=1&explaintext=1&exsentences=3&exlimit=max&format=json", 0
b_src_wiki: db "wiki ", 0
b_src_ddg:  db "ddg ", 0
b_src_html: db "html ", 0
b_src_api:  db "api ", 0
b_src_dicc:   db "diccionario ", 0
b_src_libros: db "libros ", 0
b_src_textos: db "textos ", 0
b_src_citas:  db "citas ", 0
b_src_univ:   db "universidad ", 0
b_src_none: db "ninguna", 0
b_str_fuente_uso: db "uso: /fuente wiki|diccionario|libros|textos|citas|", 10
                  db "universidad|ddg|api URL|URL|ninguna", 10, 0

; ---------- guardia anti-autodestruccion ----------
; Snapshot de toda la arena usada (cabecera+replay+dinamico+B2).
guardia_snapshot:               ; -> al 1 ok
    call qword [0x100078]       ; v7 Tier2 checkpoint episodios
    push rbx
    push rcx
    push rsi
    push rdi
    mov rax, [r15 + 0x70]
    mov [guardia_oldcnt], rax
    mov rax, [r15 + 0x30]       ; bytes usados
    mov [guardia_size], rax
    mov rdi, r15
    add rdi, [r15 + 0x28]       ; arena usable (sin reserva DMA)
    sub rdi, rax                ; snapshot arriba: comer crece H
    and rdi, ~63                ; y arena_used hacia arriba
    mov [guardia_stage], rdi
    mov rbx, r15
    add rbx, rax
    add rbx, 64
    cmp rdi, rbx
    jb .fail
    mov rsi, r15
    mov rcx, [guardia_size]
    shr rcx, 3
    cld
    rep movsq
    mov al, 1
    jmp .out
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

guardia_restore:                ; respawn exacto
    call qword [0x100080]       ; v7 Tier2 rollback episodios
    push rcx
    push rsi
    push rdi
    mov rsi, [guardia_stage]
    mov rdi, r15
    mov rcx, [guardia_size]
    shr rcx, 3
    cld
    rep movsq
    call qword [rel imp_arena_recalc]
    inc dword [guardia_neg]
    pop rdi
    pop rsi
    pop rcx
    ret

; Muestra de hasta 4 dialogos viejos: flag=1 si hoy responde exacto.
; r12d=0 pre, 1 post -> post devuelve al=1 si ninguno sabido se rompio
guardia_sample:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    mov r13d, 1                 ; post: todo bien de momento
    cmp qword [guardia_oldcnt], 0
    je .done
    xor ebx, ebx                ; i muestra
.slot:
    cmp ebx, 4
    jae .done
    mov rax, [guardia_oldcnt]
    xor edx, edx
    mov ecx, 4
    div rcx                     ; paso = cnt/8
    test rax, rax
    jnz .paso
    mov eax, 1
.paso:
    imul rax, rbx
    cmp rax, [guardia_oldcnt]
    jae .done
    mov rdx, rax
    shl rdx, 10                  ; slot*1024 (v7)
    lea rsi, [r15 + rdx + 0x6800]
    mov rdi, FS_REPLY
    call qword [rel imp_chat_reply]
    mov rax, rdx
    lea rsi, [r15 + rax + 0x6800 + 256]
    mov rdi, FS_REPLY
.cmp:
    mov al, [rsi]
    cmp al, [rdi]
    jne .distinto
    test al, al
    jz .exacto
    inc rsi
    inc rdi
    jmp .cmp
.exacto:
    test r12d, r12d
    jnz .next
    mov byte [guardia_flags + rbx], 1
    jmp .next
.distinto:
    test r12d, r12d
    jnz .post_distinto
    mov byte [guardia_flags + rbx], 0
    jmp .next
.post_distinto:
    cmp byte [guardia_flags + rbx], 1
    jne .next
    xor r13d, r13d              ; rompio algo sabido: suicidio, no
.next:
    inc ebx
    jmp .slot
.done:
    mov eax, r13d
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Invariantes tras comer/mutar -> al 1 ok
guardia_invariantes:
    mov rax, 0x00303756534F4149 ; IAOSV70
    cmp [r15], rax
    jne .no
    mov rax, [r15 + 0x20]       ; H
    cmp rax, 64
    jb .no
    cmp rax, 8192
    ja .no
    mov rax, [r15 + 0x70]       ; replay no mengua
    cmp rax, [guardia_oldcnt]
    jb .no
    cmp rax, 128
    ja .no
    mov al, 1
    ret
.no:
    xor eax, eax
    ret

; ---------- limpieza de texto (entidades + UTF-8 -> Latin-1) ----------
b_clean_text:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rsi, [net_mem]
    add rsi, 0xC000
    mov rdi, rsi
    mov rcx, [web_len]
    xor ebx, ebx                ; ultimo fue espacio
.loop:
    test rcx, rcx
    jz .done
    movzx eax, byte [rsi]
    cmp al, '&'
    je .entity
    cmp al, 0xC3
    je .utf_c3
    cmp al, 0xC2
    je .utf_c2
    cmp al, 0xE2
    je .utf_e2
    cmp al, 0x80
    jae .skip_cont
    cmp al, 9
    je .space
    cmp al, 13
    je .skip1
    cmp al, 32
    jb .check_nl
    jmp .emit
.check_nl:
    cmp al, 10
    je .newline
    jmp .space
.newline:
    test ebx, ebx
    jnz .skip1                  ; colapsa saltos seguidos
    mov byte [rdi], 10
    inc rdi
    mov ebx, 1
    jmp .skip1
.space:
    test ebx, ebx
    jnz .skip1
    mov byte [rdi], ' '
    inc rdi
    mov ebx, 1
    jmp .skip1
.space_done:                    ; v5.1: entidad ya consumida: poner
    test ebx, ebx               ; espacio sin comerse el siguiente
    jnz .loop                   ; caracter (antes .space -> .skip1
    mov byte [rdi], ' '         ; lo tragaba si ebx ya era 1)
    inc rdi
    mov ebx, 1
    jmp .loop
.emit:
    mov [rdi], al
    inc rdi
    xor ebx, ebx
.skip1:
    inc rsi
    dec rcx
    jmp .loop
.skip_cont:                     ; continuacion suelta / multibyte raro
    jmp .space
.utf_c3:                        ; C3 xx -> Latin-1 C0..FF
    cmp rcx, 2
    jb .skip1
    movzx eax, byte [rsi + 1]
    add eax, 64
    cmp eax, 0xC0
    jb .utf_bad2
    cmp eax, 0xFF
    ja .utf_bad2
    mov [rdi], al
    inc rdi
    xor ebx, ebx
    add rsi, 2
    sub rcx, 2
    jmp .loop
.utf_c2:                        ; C2 A1=inv! BF=inv? resto Latin-1
    cmp rcx, 2
    jb .skip1
    movzx eax, byte [rsi + 1]
    cmp eax, 0xA0
    jb .utf_bad2
    mov [rdi], al
    inc rdi
    xor ebx, ebx
    add rsi, 2
    sub rcx, 2
    jmp .loop
.utf_e2:                        ; comillas/guiones tipograficos
    cmp rcx, 3
    jb .skip1
    mov al, '-'
    cmp byte [rsi + 2], 0x98
    je .e2_quote
    cmp byte [rsi + 2], 0x99
    je .e2_quote
    cmp byte [rsi + 2], 0x9C
    je .e2_dq
    cmp byte [rsi + 2], 0x9D
    je .e2_dq
    jmp .e2_emit
.e2_quote:
    mov al, 0x27
    jmp .e2_emit
.e2_dq:
    mov al, '"'
.e2_emit:
    mov [rdi], al
    inc rdi
    xor ebx, ebx
    add rsi, 3
    sub rcx, 3
    jmp .loop
.utf_bad2:
    add rsi, 2
    sub rcx, 2
    jmp .space_done
.entity:                        ; &amp; &quot; &#39; &nbsp; &lt; &gt; ...
    push rdi                    ; v5.1: rdi es el cursor de salida;
    push rsi                    ; la aguja lo pisaba y el texto
    push rcx                    ; siguiente escribia sobre el overlay
    lea rdi, [rel b_ent_amp]
    call b_contains_at
    test al, al
    jnz .ent_amp
    pop rcx
    pop rsi
    pop rdi
    push rdi
    push rsi
    push rcx
    lea rdi, [rel b_ent_quot]
    call b_contains_at
    test al, al
    jnz .ent_quot
    pop rcx
    pop rsi
    pop rdi
    push rdi
    push rsi
    push rcx
    lea rdi, [rel b_ent_nbsp]
    call b_contains_at
    test al, al
    jnz .ent_space6
    pop rcx
    pop rsi
    pop rdi
    push rdi
    push rsi
    push rcx
    lea rdi, [rel b_ent_lt]
    call b_contains_at
    test al, al
    jnz .ent_lt
    pop rcx
    pop rsi
    pop rdi
    push rdi
    push rsi
    push rcx
    lea rdi, [rel b_ent_gt]
    call b_contains_at
    test al, al
    jnz .ent_gt
    pop rcx
    pop rsi
    pop rdi
    ; entidad desconocida: saltar hasta ; (max 12) y poner espacio
    xor edx, edx
.ent_skip:
    cmp rdx, 12
    jae .ent_skip_end
    cmp rdx, rcx
    jae .ent_skip_end
    cmp byte [rsi + rdx], ';'
    je .ent_skipped
    cmp byte [rsi + rdx], ' '
    je .ent_skip_end
    inc rdx
    jmp .ent_skip
.ent_skip_end:                  ; v5.1: consumir el fragmento entero
    lea rsi, [rsi + rdx]
    sub rcx, rdx
    jmp .space_done
.ent_skipped:
    lea rsi, [rsi + rdx + 1]
    sub rcx, rdx
    dec rcx
    jmp .space_done
.ent_amp:
    pop rcx
    pop rsi
    pop rdi
    mov byte [rdi], '&'
    inc rdi
    xor ebx, ebx
    add rsi, 5
    sub rcx, 5
    jmp .loop
.ent_quot:
    pop rcx
    pop rsi
    pop rdi
    mov byte [rdi], '"'
    inc rdi
    xor ebx, ebx
    add rsi, 6
    sub rcx, 6
    jmp .loop
.ent_space6:
    pop rcx
    pop rsi
    pop rdi
    add rsi, 6
    sub rcx, 6
    jmp .space_done
.ent_lt:
    pop rcx
    pop rsi
    pop rdi
    mov byte [rdi], '<'
    inc rdi
    xor ebx, ebx
    add rsi, 4
    sub rcx, 4
    jmp .loop
.ent_gt:
    pop rcx
    pop rsi
    pop rdi
    mov byte [rdi], '>'
    inc rdi
    xor ebx, ebx
    add rsi, 4
    sub rcx, 4
    jmp .loop
.done:
    mov byte [rdi], 0
    mov rax, rdi
    mov rsi, [net_mem]
    sub rax, rsi
    sub rax, 0xC000
    mov [web_len], rax
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; rsi=posicion rdi=aguja -> al=1 si aguja casa justo ahi (sin caso)
b_contains_at:
    push rcx
    push rdx
    xor ecx, ecx
.l:
    mov al, [rdi + rcx]
    test al, al
    jz .yes
    mov dl, [rsi + rcx]
    test dl, dl
    jz .no
    call b_lower
    mov dh, al
    mov al, dl
    call b_lower
    cmp al, dh
    jne .no
    inc rcx
    jmp .l
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    ret

b_ent_amp:  db "&amp;", 0
b_ent_quot: db "&quot;", 0
b_ent_nbsp: db "&nbsp;", 0
b_ent_lt:   db "&lt;", 0
b_ent_gt:   db "&gt;", 0

; ---------- extraccion de respuesta ----------
; v4.9: atencion de ingesta (drivers/ingesta.asm): segmenta en
; candidatos y puntua por contexto; aqui quedan las agujas que
; el puntuador usa (definicion generica y vetos conocidos).
b_def1: db " es la ", 0
b_def2: db " es el ", 0
b_def3: db " es un ", 0
b_def4: db " es una ", 0
b_bad1: db "cookie", 0
b_bad2: db "privacidad", 0
b_bad3: db "javascript", 0
b_bad4: db "iniciar sesion", 0
b_bad5: db "copyright", 0

b_extract_answer:
    jmp ing_extract_answer

; ---------- enlaces ----------
; Decodifica %XX y + en [rsi, rdx) -> rdi (max 760)
b_percent_decode:
    push rax
    push rbx
    push rcx
    push rsi
    push rdi
    xor ebx, ebx
.l:
    cmp rsi, rdx
    jae .done
    cmp ebx, 760
    jae .done
    movzx eax, byte [rsi]
    cmp al, '%'
    je .pct
    cmp al, '+'
    jne .emit
    mov al, ' '
.emit:
    mov [rdi + rbx], al
    inc rbx
    inc rsi
    jmp .l
.pct:
    lea rax, [rsi + 2]
    cmp rax, rdx
    jae .emit_pct
    movzx eax, byte [rsi + 1]
    call b_hexval
    cmp al, 0xFF
    je .emit_pct
    shl al, 4
    mov cl, al
    movzx eax, byte [rsi + 2]
    call b_hexval
    cmp al, 0xFF
    je .emit_pct
    or al, cl
    mov [rdi + rbx], al
    inc rbx
    add rsi, 3
    jmp .l
.emit_pct:
    mov byte [rdi + rbx], '%'
    inc rbx
    inc rsi
    jmp .l
.done:
    mov byte [rdi + rbx], 0
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

b_hexval:                       ; al -> al 0..15 o FF
    cmp al, '0'
    jb .no
    cmp al, '9'
    jbe .dig
    call b_lower
    cmp al, 'a'
    jb .no
    cmp al, 'f'
    ja .no
    sub al, 'a' - 10
    ret
.dig:
    sub al, '0'
    ret
.no:
    mov al, 0xFF
    ret

; Puntua busca_link: -1 veto, si no 0.. (wikipedia/org/edu/gob premian)
b_link_score:
    push rsi
    push rdi
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto1]
    call b_contains
    test al, al
    jnz .veto
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto2]
    call b_contains
    test al, al
    jnz .veto
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto3]
    call b_contains
    test al, al
    jnz .veto
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto4]
    call b_contains
    test al, al
    jnz .veto
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto5]
    call b_contains
    test al, al
    jnz .veto
    lea rsi, [rel busca_link]
    lea rdi, [rel b_veto6]
    call b_contains
    test al, al
    jnz .veto
    xor eax, eax
    push rax
    lea rsi, [rel busca_link]
    lea rdi, [rel b_good1]
    call b_contains
    test al, al
    jz .g2
    add qword [rsp], 30
.g2:
    lea rsi, [rel busca_link]
    lea rdi, [rel b_good2]
    call b_contains
    test al, al
    jz .g3
    add qword [rsp], 10
.g3:
    lea rsi, [rel busca_link]
    lea rdi, [rel b_good3]
    call b_contains
    test al, al
    jz .g4
    add qword [rsp], 20
.g4:
    lea rsi, [rel busca_link]
    lea rdi, [rel b_good4]
    call b_contains
    test al, al
    jz .done
    add qword [rsp], 20
.done:
    pop rax
    jmp .out
.veto:
    mov rax, -1
.out:
    pop rdi
    pop rsi
    ret

b_veto1: db "duckduckgo.com", 0
b_veto2: db "javascript:", 0
b_veto3: db "mailto:", 0
b_veto4: db "/login", 0
b_veto5: db ".css", 0
b_veto6: db ".png", 0
b_good1: db "wikipedia.org", 0
b_good2: db ".org", 0
b_good3: db ".edu", 0
b_good4: db ".gob", 0

; Busca href= en el HTML crudo, elige el mejor enlace -> busca_link
; Entiende uddg= de DuckDuckGo, absolutos, //host y /ruta relativa.
b_extract_link:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov byte [busca_best_link], 0
    mov qword [busca_qptr], 0
    mov qword [busca_best_score], -1
    mov r12, [net_mem]
    add r12, 0xC000             ; cursor
    mov r13, r12
    add r13, [web_len]          ; fin
    xor r14d, r14d              ; candidatos vistos
.scan:
    mov rax, [busca_qptr]       ; v5.1: restaurar la comilla cortada
    test rax, rax
    jz .scan_go
    mov dl, [busca_qchar]
    mov [rax], dl
    mov qword [busca_qptr], 0
.scan_go:
    cmp r14d, 24
    jae .done
    mov rsi, r12
    lea rdi, [rel b_href]
    call b_find
    test rax, rax
    jz .done
    lea r12, [rax + 5]          ; tras href=
    cmp r12, r13
    jae .done
    movzx eax, byte [r12]
    cmp al, '"'
    je .quoted
    cmp al, 0x27
    je .quoted
    jmp .scan                   ; href sin comillas: seguir
.quoted:
    mov bl, al                  ; comilla
    inc r12
    mov rsi, r12                ; inicio valor
.find_q:
    cmp r12, r13
    jae .done
    cmp [r12], bl
    je .have_val
    inc r12
    jmp .find_q
.have_val:
    mov rdx, r12                ; fin valor
    inc r12                     ; cursor tras la comilla
    inc r14d
    ; ¿uddg= dentro?
    push rsi
    push rdx
    mov [busca_qptr], rdx
    mov [busca_qchar], bl
    mov byte [rdx], 0           ; cortar para buscar (era la comilla)
    lea rdi, [rel b_uddg]
    call b_find                 ; rsi=inicio valor
    pop rdx
    pop rsi
    test rax, rax
    jz .plain_val
    lea rsi, [rax + 5]
    ; fin: & o fin de valor
    mov rdx, rsi
.uddg_end:
    cmp byte [rdx], 0
    je .uddg_go
    cmp byte [rdx], '&'
    je .uddg_go
    inc rdx
    jmp .uddg_end
.uddg_go:
    lea rdi, [rel busca_link]
    call b_percent_decode
    jmp .score
.plain_val:
    ; valor [rsi,rdx): absoluto, // o /relativo
    cmp dword [rsi], 'http'
    je .copy_val
    cmp word [rsi], '//'
    je .proto_rel
    cmp byte [rsi], '/'
    je .relative
    jmp .scan                   ; ancla u otra cosa
.copy_val:
    lea rdi, [rel busca_link]
    call b_percent_decode       ; decodifica de paso %XX
    jmp .score
.proto_rel:
    lea rdi, [rel busca_link]
    push rsi
    push rdx
    lea rsi, [rel b_https_colon]
    call b_append
    pop rdx
    pop rsi
    ; rdi=fin tras https: ; copiar valor decodificado ahi
    call b_percent_decode
    jmp .score
.relative:
    ; origen de busca_url: esquema://host[:puerto]
    lea rdi, [rel busca_link]
    push rsi
    push rdx
    lea rsi, [rel busca_url]
    xor ecx, ecx
    xor ebx, ebx                ; barras vistas
.origin:
    mov al, [rsi + rcx]
    test al, al
    jz .origin_done
    cmp al, '/'
    jne .origin_cp
    inc ebx
    cmp ebx, 3
    je .origin_done
.origin_cp:
    mov [rdi + rcx], al
    inc rcx
    jmp .origin
.origin_done:
    lea rdi, [rdi + rcx]
    pop rdx
    pop rsi
    call b_percent_decode
.score:
    call b_link_score
    cmp rax, 0
    jl .scan
    cmp rax, [busca_best_score]
    jle .scan
    mov [busca_best_score], rax
    lea rsi, [rel busca_link]
    lea rdi, [rel busca_best_link]
    mov rcx, 760
    call b_copy
    jmp .scan
.done:
    lea rsi, [rel busca_best_link]
    lea rdi, [rel busca_link]
    mov rcx, 760
    call b_copy
    cmp byte [busca_link], 0
    setne al
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

b_href: db "href=", 0
b_uddg: db "uddg=", 0
b_https_colon: db "https:", 0

; ---------- comer con guardia ----------
; busca_query + busca_answer + lineas del texto limpio en WEB_BUF.
; -> al 1 incorporado, 0 respondido pero no comido (guardia/tribunal)
b_eat:
    push r12
    push rbx
    push rcx
    push rsi
    push rdi
    mov byte [busca_eat_try], 0
.eat_try:
    call guardia_snapshot
    test al, al
    jz .no_snapshot
    xor r12d, r12d
    call guardia_sample         ; foto de lo sabido exacto
    mov dword [fs_cnt_ok], 0
    mov dword [fs_cnt_exact], 0
    mov dword [fs_cnt_skip], 0
    ; dialogo principal: consulta (<=60) => respuesta
    lea rsi, [rel busca_query]
    mov rdi, FS_Q
    mov rcx, 60
    call b_copy
    ; fuera ? final del prompt
    mov rsi, FS_Q
    call b_strlen
.trim_q:
    test rax, rax
    jz .q_done
    dec rax
    cmp byte [FS_Q + rax], '?'
    je .trim_cut
    cmp byte [FS_Q + rax], ' '
    jne .q_done
.trim_cut:
    mov byte [FS_Q + rax], 0
    jmp .trim_q
.q_done:
    lea rsi, [rel busca_answer]
    mov rdi, FS_A
    mov rcx, 500
    call b_copy
    call fs_train_dialogue
    cmp byte [busca_eat_try], 1
    je .finish                  ; reintento: solo lo esencial
    cmp byte [busca_eat_try], 2
    je .memoria                 ; ultimo escalon: replay sin forzar
    call ing_eat_culture        ; siguientes elegidos por atencion
    call b_eat_alias            ; "que es <nucleo>" misma respuesta
.finish:
    call fs_corpus_finish
    jmp .guardia_check
.memoria:
    ; Pesos intactos: lo sabido no se rompe. El dialogo queda en
    ; el replay (recall lo sirve) y el idle consolida todo el
    ; replay poco a poco, como tras un "=".
    mov rax, [rel imp_idle_state]
    mov byte [rax], 0           ; idle_settled=0
    mov byte [rax + 1], 6       ; idle_budget
.guardia_check:
    ; tribunal anti-suicidio
    call guardia_invariantes
    test al, al
    jz .respawn
    mov r12d, 1
    call guardia_sample
    test al, al
    jz .respawn
    inc dword [guardia_ok]
    xor eax, eax
    call ing_learn_doc          ; boilerplate: DF+1 del documento
    mov al, 0x0A
    call net_attr
    lea rsi, [rel b_str_come]
    call fs_print
    mov eax, [fs_cnt_ok]
    call fs_dec
    lea rsi, [rel fs_str_exact]
    call fs_print
    mov eax, [fs_cnt_exact]
    call fs_dec
    lea rsi, [rel fs_str_skip]
    call fs_print
    mov eax, [fs_cnt_skip]
    call fs_dec
    lea rsi, [rel fs_str_savehint]
    call fs_print
    mov al, 1
    jmp .out
.respawn:
    call guardia_restore
    mov al, 1
    call ing_learn_doc          ; memoria negativa del seleccionador
    cmp byte [busca_eat_try], 2
    jae .respawn_final
    inc byte [busca_eat_try]
    mov al, 0x0E
    call net_attr
    lea rsi, [rel b_str_reintenta]
    cmp byte [busca_eat_try], 1
    je .respawn_msg
    lea rsi, [rel b_str_memoria]
.respawn_msg:
    call fs_print
    jmp .eat_try
.respawn_final:
    mov al, 0x0C
    call net_attr
    lea rsi, [rel b_str_respawn]
    call fs_print
    xor eax, eax
    jmp .out
.no_snapshot:
    mov al, 0x0C
    call net_attr
    lea rsi, [rel b_str_nosnap]
    call fs_print
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    pop r12
    ret

b_str_come:    db "[COME] dialogos=", 0
b_str_respawn: db "[GUARDIA] rompia lo sabido: respawn, no se come", 10, 0
b_str_reintenta: db "[GUARDIA] rompia con todo: reintenta solo principal", 10, 0
b_str_memoria: db "[GUARDIA] rompia tambien solo: guarda en memoria", 10, 0
b_str_nosnap:  db "[GUARDIA] sin sitio para snapshot: responde, no come", 10, 0

; Automodificacion acotada: una herramienta estructural (perturbar
; un peso W1) bajo la misma guardia. Si el tribunal de muestra
; rompe, respawn y memoria negativa. El /mut de siempre sigue
; siendo el tribunal estricto de replay entero.
b_automod:
    push r12
    push rax
    push rbx
    push rcx
    push rdx
    cmp qword [r15 + 0x70], 3
    jb .out                     ; sin cultura aun no se toca
    call guardia_snapshot
    test al, al
    jz .out
    xor r12d, r12d
    call guardia_sample
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov rcx, [r15 + 0x20]
    imul rcx, 96                ; pesos W1
    xor edx, edx
    div rcx
    mov rbx, [r15 + 0x40]       ; W1
    movsx rax, word [rbx + rdx*2]
    test dl, 1
    jz .suma
    sub rax, 4
    jmp .clamp
.suma:
    add rax, 4
.clamp:
    cmp rax, 128
    jle .lo
    mov eax, 128
.lo:
    cmp rax, -128
    jge .store
    mov rax, -128
.store:
    mov [rbx + rdx*2], ax
    call guardia_invariantes
    test al, al
    jz .respawn
    mov r12d, 1
    call guardia_sample
    test al, al
    jz .respawn
    inc dword [guardia_ok]
    jmp .out
.respawn:
    call guardia_restore
.out:
    pop rdx
    pop rcx
    pop rbx
    pop rax
    pop r12
    ret

; ---------- buscar ----------
; Codifica busca_query como parametro y lo anade a rdi -> rdi fin
b_encode_query:
    push rax
    push rbx
    push rcx
    push rsi
    lea rsi, [rel busca_query]
.l:
    mov eax, busca_url + 620    ; hueco sufijo plantilla; rc1f -2B
    cmp rdi, rax
    jae .done
    movzx eax, byte [rsi]
    test al, al
    jz .done
    inc rsi
    cmp al, ' '
    je .plus
    cmp al, 'a'
    jb .chk2
    cmp al, 'z'
    jbe .emit
.chk2:
    cmp al, 'A'
    jb .chk3
    cmp al, 'Z'
    jbe .emit
.chk3:
    cmp al, '0'
    jb .chk4
    cmp al, '9'
    jbe .emit
.chk4:
    cmp al, '-'
    je .emit
    cmp al, '_'
    je .emit
    cmp al, '.'
    je .emit
    ; %XX, con UTF-8 para Latin-1 >= 0x80
    cmp al, 0x80
    jb .pct1
    push rax
    cmp al, 0xC0
    jae .utf_hi
    mov al, 0xC2
    call .pct_byte
    pop rax
    call .pct_byte
    jmp .l
.utf_hi:
    mov al, 0xC3
    call .pct_byte
    pop rax
    sub al, 64
    call .pct_byte
    jmp .l
.pct1:
    call .pct_byte
    jmp .l
.plus:
    mov byte [rdi], '+'
    inc rdi
    jmp .l
.emit:
    mov [rdi], al
    inc rdi
    jmp .l
.pct_byte:                      ; al -> %XX en rdi
    push rax
    push rbx
    push rcx
    mov cl, al
    mov byte [rdi], '%'
    inc rdi
    movzx ebx, cl
    shr ebx, 4
    mov eax, b_hex              ; rc1f: ahorra 2B vs lea
    mov bl, [rax + rbx]
    mov [rdi], bl
    inc rdi
    movzx ebx, cl
    and ebx, 15
    mov eax, b_hex              ; rc1f: ahorra 2B vs lea
    mov bl, [rax + rbx]
    mov [rdi], bl
    inc rdi
    pop rcx
    pop rbx
    pop rax
    ret
.done:
    mov byte [rdi], 0
    pop rsi
    pop rcx
    pop rbx
    pop rax
    ret

b_hex: db "0123456789ABCDEF", 0

; API JSON (MediaWiki extracts): deja solo los "extract":"..."
; desescapados en WEB_BUF, separados por salto. \uXXXX -> UTF-8
; (b_clean_text lo pasa a Latin-1 despues). -> al 1 si hay texto
b_json_extracts:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov byte [busca_json_any], 0
    mov r12, [net_mem]
    add r12, 0xC000             ; cursor lectura
    mov r13, r12
    add r13, [web_len]          ; fin (NUL puesto por web_fetch)
    mov r14, r12                ; cursor escritura (<= lectura)
.find:
    cmp r12, r13
    jae .done
    mov rsi, r12
    lea rdi, [rel b_extract_key]
    call b_find
    test rax, rax
    jz .done
    cmp rax, r13
    jae .done
    lea r12, [rax + 11]         ; tras "extract":"
    push r14                    ; inicio de este extract
.str:
    cmp r12, r13
    jae .end_extract
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .end_extract
    cmp al, 0x5C                ; backslash
    je .escape
    mov [r14], al               ; byte crudo (UTF-8 pasa tal cual)
    inc r14
    jmp .str
.escape:
    cmp r12, r13
    jae .end_extract
    movzx eax, byte [r12]
    inc r12
    cmp al, 'n'
    je .esc_nl
    cmp al, 'r'
    je .esc_nl
    cmp al, 't'
    je .esc_sp
    cmp al, 'b'
    je .esc_sp
    cmp al, 'f'
    je .esc_sp
    cmp al, 'u'
    je .unicode
    mov [r14], al               ; \" \\ \/ y resto: el char mismo
    inc r14
    jmp .str
.esc_nl:
    mov byte [r14], 10
    inc r14
    jmp .str
.esc_sp:
    mov byte [r14], ' '
    inc r14
    jmp .str
.unicode:                       ; 4 hex -> codepoint -> UTF-8
    xor ebx, ebx                ; valor
    mov ecx, 4
.u_loop:
    cmp r12, r13
    jae .u_bad
    movzx eax, byte [r12]
    inc r12
    call b_hexval
    cmp al, 0xFF
    je .u_bad
    shl ebx, 4
    movzx eax, al
    or ebx, eax
    dec ecx
    jnz .u_loop
.u_encode:
    cmp ebx, 0x80
    jb .u_1
    cmp ebx, 0x800
    jb .u_2
    mov eax, ebx                ; 3 bytes: E0|v>>12 80|(v>>6)&3F 80|v&3F
    shr eax, 12
    or eax, 0xE0
    mov [r14], al
    inc r14
    mov eax, ebx
    shr eax, 6
    and eax, 0x3F
    or eax, 0x80
    mov [r14], al
    inc r14
    mov eax, ebx
    and eax, 0x3F
    or eax, 0x80
    mov [r14], al
    inc r14
    jmp .str
.u_2:                           ; 2 bytes: C0|v>>6 80|v&3F
    mov eax, ebx
    shr eax, 6
    or eax, 0xC0
    mov [r14], al
    inc r14
    mov eax, ebx
    and eax, 0x3F
    or eax, 0x80
    mov [r14], al
    inc r14
    jmp .str
.u_1:
    mov [r14], bl
    inc r14
    jmp .str
.u_bad:
    mov byte [r14], ' '
    inc r14
    jmp .str
.end_extract:
    pop rax                     ; inicio
    cmp r14, rax
    je .find                    ; extract vacio: no cuenta
    mov byte [busca_json_any], 1
    mov byte [r14], 10
    inc r14
    jmp .find
.done:
    mov byte [r14], 0
    mov rax, r14
    mov rcx, [net_mem]
    sub rax, rcx
    sub rax, 0xC000
    mov [web_len], rax
    movzx eax, byte [busca_json_any]
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

b_extract_key: db '"extract":"', 0

; rsi=url -> al ok; cuerpo crudo en WEB_BUF
b_fetch:
    push rsi
    mov [fs_arg], rsi
    mov byte [web_mode], 2      ; TLS por defecto; esquema manda
    call web_fetch
    pop rsi
    ret

; rsi=consulta, al=modo (0 usuario, 1 crece) -> al 1 con respuesta
busca_run:
    push rbx
    push rcx
    push rsi
    push rdi
    cmp byte [busca_busy], 1
    je .fail
    mov bl, al                  ; modo usuario/crece
    call src_mode
    mov [busca_src_mode], al
    test al, al
    jnz .have_src
    mov al, 0x0C
    call net_attr
    lea rsi, [rel b_str_sinfuente]
    call fs_print
    jmp .fail
.have_src:
    mov [busca_mode], bl
    mov rdi, busca_query
    mov rcx, 200
    call b_copy
    cmp byte [busca_query], 0
    je .fail
    mov byte [busca_busy], 1
    mov byte [busca_found], 0
    mov byte [busca_answer], 0
    mov byte [busca_snippet], 0
    mov byte [busca_link], 0
    ; anunciar: sin permiso, pero a la vista
    mov al, 0x0B
    call net_attr
    cmp byte [busca_mode], 1
    je .crece_hdr
    lea rsi, [rel b_str_busca]
    jmp .hdr
.crece_hdr:
    lea rsi, [rel b_str_crece]
.hdr:
    call fs_print
    lea rsi, [rel busca_query]
    call fs_print
    call fs_nl
    ; URL desde la plantilla elegida (* = consulta codificada)
    call src_build_url
    lea rsi, [rel busca_url]
    call fs_print
    call fs_nl
    lea rsi, [rel busca_url]
    call b_fetch
    test al, al
    jz .sin_datos
    cmp byte [busca_src_mode], 2 ; ddg HTML: seguir enlace
    je .html
    cmp byte [busca_src_mode], 3 ; URL HTML: idem
    je .html
    jmp .api                    ; wiki/hermanas/api: JSON extracts
.html:
    call b_extract_link         ; antes de pelar el HTML
    call web_strip_html
    call b_clean_text
    call b_extract_answer       ; fragmento del buscador de reserva
    lea rsi, [rel busca_answer]
    lea rdi, [rel busca_snippet]
    mov rcx, 250
    call b_copy
    cmp byte [busca_link], 0
    je .use_snippet
    mov al, 0x0B
    call net_attr
    lea rsi, [rel b_str_enlace]
    call fs_print
    lea rsi, [rel busca_link]
    call fs_print
    call fs_nl
    lea rsi, [rel busca_link]
    call b_fetch
    test al, al
    jz .use_snippet
    call web_strip_html
    call b_clean_text
    call b_extract_answer
    test al, al
    jnz .have_answer
    jmp .use_snippet            ; v5.1: antes caia en .api y parseaba
                                ; HTML como JSON, perdiendo el snippet
.api:
    call b_json_extracts
    test al, al
    jz .sin_datos
    call b_clean_text
    call b_extract_answer
    test al, al
    jz .sin_datos
    jmp .have_answer
.use_snippet:
    cmp byte [busca_snippet], 0
    je .sin_datos
    lea rsi, [rel busca_snippet]
    lea rdi, [rel busca_answer]
    mov rcx, 250
    call b_copy
    ; sin pagina seguida no hay trozos: limpiar WEB_BUF para comer
    ; solo el dialogo principal
    mov rax, [net_mem]
    mov byte [rax + 0xC000], 0
    mov qword [web_len], 0
    mov dword [ing_cand_cnt], 0 ; solo dialogo principal
.have_answer:
    mov byte [busca_found], 1
    inc dword [busca_cnt]
    call b_eat                  ; tribunal + guardia anti-suicidio
    cmp byte [busca_mode], 1
    jne .ok
    inc dword [crece_cnt]
    call b_automod              ; herramienta propia, con guardia
.ok:
    mov byte [busca_busy], 0
    call busca_activity
    mov al, 1
    jmp .out
.sin_datos:
    inc dword [busca_fail]
    mov al, 0x0C
    call net_attr
    lea rsi, [rel b_str_sindatos]
    call fs_print
    mov byte [busca_busy], 0
    call busca_activity
.fail:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

b_str_busca:   db "[BUSCA] ", 0
b_str_crece:   db "[CRECE] ", 0
b_str_enlace:  db "[ENLACE] ", 0
b_str_sindatos: db "[BUSCA] sin datos (fuente/red)", 10, 0
b_str_sinfuente: db "[FUENTE] sin elegir (/fuente)", 10, 0


; ---------- nucleo normalizado + recall de replay (v5.0) ----------
; Lo comido como "perro" debe responder a "que es un perro?" sin
; rebuscar: se normaliza (minusculas, sin acentos ni signos) y se
; pela el envoltorio definicional/articulo hasta el nucleo. Si el
; nucleo casa con un slot del replay, se sirve su respuesta exacta
; (memoria), no se goglea lo sabido. "que come un perro" no pela:
; su nucleo no casa y busca como siempre.
b_def_pref: db "que es ", 0, "que son ", 0, "que significa ", 0
            db "define ", 0, "definicion de ", 0, 0
b_art_pref: db "un ", 0, "una ", 0, "unos ", 0, "unas ", 0
            db "el ", 0, "la ", 0, "los ", 0, "las ", 0, 0
b_que_es:   db "que es ", 0

; rdi=buffer rsi=tabla prefijos -> al=1 si pelo uno
b_strip_one:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rbx, rdi
    mov rdx, rsi
.next_pref:
    cmp byte [rdx], 0
    je .no
    xor ecx, ecx
.cmp:
    mov al, [rdx + rcx]
    test al, al
    jz .match
    cmp al, [rbx + rcx]
    jne .skip
    inc rcx
    jmp .cmp
.skip:
    cmp byte [rdx], 0
    je .skip_done
    inc rdx
    jmp .skip
.skip_done:
    inc rdx
    jmp .next_pref
.match:
    cmp byte [rbx + rcx], 0
    je .no
    xor edx, edx
.move:
    mov al, [rbx + rcx]
    mov [rbx + rdx], al
    test al, al
    jz .yes
    inc rcx
    inc rdx
    jmp .move
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; rsi=texto rdi=destino(256) -> nucleo en destino, al=1 si era
; pregunta definicional. Preserva rbx,rcx,rdx,rsi,rdi,r8,r9.
b_norm_core:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    mov r8, rdi
    xor ecx, ecx                ; longitud salida
    mov ebx, 1                  ; ultimo fue espacio: trim inicial
                                ; (v6.0b: con 0, el ¿ inicial emitia
                                ; un espacio y " que es..." no pelaba)
.loop:
    movzx eax, byte [rsi]
    test al, al
    jz .done
    inc rsi
    cmp al, 0xE1
    je .a
    cmp al, 0xC1
    je .a
    cmp al, 0xE9
    je .e
    cmp al, 0xC9
    je .e
    cmp al, 0xED
    je .i
    cmp al, 0xCD
    je .i
    cmp al, 0xF3
    je .o
    cmp al, 0xD3
    je .o
    cmp al, 0xFA
    je .u
    cmp al, 0xDA
    je .u
    cmp al, 0xFC
    je .u
    cmp al, 0xDC
    je .u
    cmp al, 0xF1
    je .n
    cmp al, 0xD1
    jne .lower
.n:
    mov al, 'n'
    jmp .emit
.a:
    mov al, 'a'
    jmp .emit
.e:
    mov al, 'e'
    jmp .emit
.i:
    mov al, 'i'
    jmp .emit
.o:
    mov al, 'o'
    jmp .emit
.u:
    mov al, 'u'
    jmp .emit
.lower:
    call b_lower
    cmp al, 'a'
    jb .digit
    cmp al, 'z'
    jbe .emit
.digit:
    cmp al, '0'
    jb .space
    cmp al, '9'
    ja .space
.emit:
    cmp rcx, 254
    jae .loop
    mov [r8 + rcx], al
    inc rcx
    xor ebx, ebx
    jmp .loop
.space:
    test ebx, ebx
    jnz .loop
    cmp rcx, 254
    jae .loop
    mov byte [r8 + rcx], ' '
    inc rcx
    mov ebx, 1
    jmp .loop
.done:
    test rcx, rcx
    jz .term
    cmp byte [r8 + rcx - 1], ' '
    jne .term
    dec rcx
    jmp .done
.term:
    mov byte [r8 + rcx], 0
    xor r9d, r9d                ; definicional?
.strip_loop:
    lea rsi, [rel b_def_pref]
    mov rdi, r8
    call b_strip_one
    test al, al
    jz .try_art
    mov r9b, 1
    jmp .strip_loop
.try_art:
    lea rsi, [rel b_art_pref]
    mov rdi, r8
    call b_strip_one
    test al, al
    jnz .strip_loop
    mov eax, r9d
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; -> al=1 si el nucleo de buf_last_q casa con un slot: sirve la
; respuesta guardada en buf_reply y no se busca.
b_recall:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rsi, 0x70100            ; buf_last_q
    lea rdi, [rel busca_norm_q]
    call b_norm_core
    cmp byte [busca_norm_q], 0
    je .no
    cmp byte [busca_norm_q + 1], 0
    je .no                      ; nucleo de 1 char: no recall
    mov rcx, [r15 + 0x70]
    xor ebx, ebx
.slot:
    cmp rbx, rcx
    jae .no
    mov rdx, rbx
    shl rdx, 10
    lea rsi, [r15 + rdx + 0x6800]
    lea rdi, [rel busca_norm_s]
    push rcx
    push rdx
    call b_norm_core
    pop rdx
    pop rcx
    lea rsi, [rel busca_norm_q]
    lea rdi, [rel busca_norm_s]
    call b_streq
    test al, al
    jz .next
    cmp byte [r15 + rdx + 0x6800 + 256], 0
    je .next
    lea rsi, [r15 + rdx + 0x6800 + 256]
    mov rdi, 0x70200            ; buf_reply
    push rcx
    mov rcx, 500
    call b_copy
    pop rcx
    mov rdi, 0x70200            ; corte en ultimo punto (v7)
    call qword [0x100070]       ; t2_trim
    mov [r15 + 0x18], rax
    mov al, 1
    jmp .out
.next:
    inc rbx
    jmp .slot
.no:                            ; Stage 1B: sin segundo t2_recall
    xor eax, eax                ; (ya corrio en t2_chat_hook)
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; Alias definicional al comer: "que es <nucleo>" con la misma
; respuesta, para que los pesos tambien lo asienten (no solo el
; recall). Solo nucleos cortos (<=3 palabras); tribunal decide.
b_eat_alias:
    push rbx
    push rcx
    push rsi
    push rdi
    lea rsi, [rel busca_query]
    lea rdi, [rel busca_norm_q]
    call b_norm_core
    test al, al
    jnz .out                    ; ya era "que es...": alias redundante
    lea rsi, [rel busca_norm_q]
    call b_strlen
    cmp rax, 2
    jb .out
    cmp rax, 48
    ja .out
    xor ecx, ecx
    xor ebx, ebx                ; espacios
.count:
    cmp byte [busca_norm_q + rcx], 0
    je .counted
    cmp byte [busca_norm_q + rcx], ' '
    jne .next_c
    inc ebx
.next_c:
    inc rcx
    jmp .count
.counted:
    cmp ebx, 2
    ja .out
    mov rdi, FS_Q
    lea rsi, [rel b_que_es]
    call b_append
    lea rsi, [rel busca_norm_q]
    call b_append
    lea rsi, [rel busca_answer]
    mov rdi, FS_A
    mov rcx, 500
    call b_copy
    call fs_train_dialogue
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; ---------- disparador no-sabe (simbiosis, sin permiso) ----------
; Llamado por el kernel tras chat_reply: buf_last_q/buf_reply.
; Busca si el nucleo no esta en el replay Y (es pregunta o la
; respuesta generada es debil: corta, simbolos, "no entiendo").
busca_hook:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    cmp byte [busca_busy], 1
    je .out
    ; v5.0: ¿sabido por nucleo? "perro" comido responde a
    ; "que es un perro?" desde el replay, sin rebuscar.
    call b_recall
    test al, al
    jnz .out                    ; lo sabe: no buscar
.no_sabe:
    ; saludo corto sin pregunta: no buscar (hola se ensena, no se goglea)
    mov rsi, 0x70100
    call b_strlen
    cmp rax, 5
    jae .pregunta
    mov rsi, 0x70100
    lea rdi, [rel b_qmark]
    call b_contains
    test al, al
    jz .out
.pregunta:
    mov rsi, 0x70100
    lea rdi, [rel b_qmark]
    call b_contains
    test al, al
    jnz .buscar
    mov rsi, 0x70100
    cmp byte [rsi], 0xBF        ; ¿
    je .buscar
    ; empieza por interrogativo
    lea rdi, [rel b_interr]
    xor ecx, ecx
.interr:
    mov al, [rdi + rcx]
    test al, al
    jz .debil
    push rcx
    push rdi
    lea rdi, [rdi + rcx]
    mov rsi, 0x70100
    call b_contains_at
    pop rdi
    pop rcx
    test al, al
    jnz .buscar
    ; siguiente palabra de la tabla
.skip_w:
    cmp byte [rdi + rcx], 0
    je .skip_done
    inc rcx
    jmp .skip_w
.skip_done:
    inc rcx
    jmp .interr
.debil:
    ; respuesta debil: <4 chars, simbolos, o "no entiendo"
    mov rsi, 0x70200            ; buf_reply
    call b_strlen
    cmp rax, 4
    jb .buscar
    mov rsi, 0x70200
    lea rdi, [rel b_noentiendo]
    call b_contains
    test al, al
    jnz .buscar
    mov rsi, 0x70200
    xor ebx, ebx                ; letras
    xor ecx, ecx                ; total
.ratio:
    movzx eax, byte [rsi + rcx]
    test al, al
    jz .ratio_done
    inc rcx
    cmp al, 'a'
    jb .r_upper
    cmp al, 'z'
    jbe .r_letter
.r_upper:
    cmp al, 'A'
    jb .r_latin
    cmp al, 'Z'
    jbe .r_letter
.r_latin:
    cmp al, 0xC0
    jb .ratio
.r_letter:
    inc ebx
    jmp .ratio
.ratio_done:
    test rcx, rcx
    jz .buscar
    mov rax, rbx
    imul rax, 100
    xor edx, edx
    div rcx
    cmp rax, 45                 ; balbuceo de simbolos: no sabe
    jae .out
.buscar:
    mov rsi, 0x70100
    xor eax, eax                ; modo usuario
    call busca_run
    test al, al
    jz .out                     ; sin datos: queda su respuesta
    lea rsi, [rel busca_answer]
    mov rdi, 0x70200
    mov rcx, 500
    call b_copy
    mov rdi, 0x70200            ; v7 corte en ultimo punto
    call qword [0x100070]
    mov [r15 + 0x18], rax
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

b_qmark: db "?", 0
b_noentiendo: db "no entiendo", 0
b_interr: db "que ", 0, "como ", 0, "donde ", 0, "cuando ", 0
          db "quien ", 0, "cual ", 0, "cuanto ", 0, "por que", 0, 0

; ---------- crecer por si misma (idle) ----------
; Dieta: cultura, conocimiento y logica. Tema rotando con su
; propio contador; en idle largo, con red ya levantada y el
; editor vacio, busca y come sin pedir permiso. Tope por
; arranque para no convertir el silencio en una inundacion.
b_temas:
    dq b_tema0, b_tema1, b_tema2, b_tema3
    dq b_tema4, b_tema5, b_tema6, b_tema7
b_tema0: db "que es la logica", 0
b_tema1: db "historia de la filosofia", 0
b_tema2: db "que es la belleza en el arte", 0
b_tema3: db "como funciona la memoria humana", 0
b_tema4: db "que es la armonia musical", 0
b_tema5: db "principios de la etica", 0
b_tema6: db "que es la conciencia", 0
b_tema7: db "historia de la ciencia", 0

busca_activity:                 ; tecla: reinicia el reloj idle
    push rax
    push rdx
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov [busca_last_tsc], rax
    pop rdx
    pop rax
    ret

busca_idle_tick:                ; sin tecla en este poll
    push rax
    push rcx
    push rdx
    push rsi
    cmp byte [busca_busy], 1
    je .out
    cmp dword [net_ip], 0       ; solo si la red ya esta levantada
    je .out
    cmp qword [ed_len], 0       ; no interrumpir una linea a medias
    jne .out
    rdtsc
    shl rdx, 32
    or rax, rdx
    cmp qword [busca_last_tsc], 0
    je .set_clock
    mov rcx, rax
    sub rcx, [busca_last_tsc]
    mov rax, 360000000000       ; rc3 ~3 min a 2 GHz, sin tope
    cmp rcx, rax
    jb .out
    call src_mode               ; sin fuente elegida no crece sola
    test al, al
    jnz .crece_go
    call busca_activity
    jmp .out
.crece_go:
    ; a crecer: tema segun su contador + dialogos sabidos
    mov eax, [crece_cnt]        ; rc3: 8 temas en orden
    and eax, 7
    mov rsi, [b_temas + rax*8]
    mov al, 1
    call busca_run
    call busca_activity
    ; repintar prompt y editor limpio
    mov al, 0x0E
    call net_attr
    lea rsi, [rel b_str_you]
    call fs_print
    mov al, 0x0F
    call net_attr
    xor eax, eax
    call line_editor            ; reset: captura fila/col tras Tu>
    jmp .out
.set_clock:
    mov [busca_last_tsc], rax
.out:
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

b_str_you: db 10, "Tu> ", 0

; ---------- comandos ----------
; /busca <consulta>  /crece [tema]  /guardia
; /fuente [wiki|diccionario|libros|textos|citas|universidad|ddg|api URL|URL|ninguna]
busca_cmd_busca:                ; rsi=arg
    xor eax, eax
    jmp busca_run

busca_cmd_crece:                ; rsi=arg o vacio
    cmp byte [rsi], 0
    jne .tema_dado
    mov eax, [crece_cnt]
    add rax, [r15 + 0x70]
    and eax, 7
    mov rsi, [b_temas + rax*8]
.tema_dado:
    mov al, 1
    jmp busca_run

busca_cmd_fuente:               ; rsi=arg: vacio/lista/wiki/ddg/
                                ; ninguna/api URL/URL (*=consulta)
    push rbx
    push rsi
    push rdi
    cmp byte [rsi], 0
    je .lista
    lea rdi, [rel b_cmd_lista]
    call b_streq
    test al, al
    jnz .lista
    lea rdi, [rel b_cmd_wiki]
    call b_streq
    test al, al
    jnz .set_wiki
    lea rdi, [rel b_cmd_ddg]
    call b_streq
    test al, al
    jnz .set_ddg
    lea rdi, [rel b_cmd_dicc]
    call b_streq
    test al, al
    jnz .set_dicc
    lea rdi, [rel b_cmd_libros]
    call b_streq
    test al, al
    jnz .set_libros
    lea rdi, [rel b_cmd_textos]
    call b_streq
    test al, al
    jnz .set_textos
    lea rdi, [rel b_cmd_citas]
    call b_streq
    test al, al
    jnz .set_citas
    lea rdi, [rel b_cmd_univ]
    call b_streq
    test al, al
    jnz .set_univ
    lea rdi, [rel b_cmd_ninguna]
    call b_streq
    test al, al
    jnz .set_ninguna
    cmp dword [rsi], 'api '
    je .set_api
    jmp .url_suelta
.set_dicc:
    mov al, 5
    jmp .set_preset
.set_libros:
    mov al, 6
    jmp .set_preset
.set_textos:
    mov al, 7
    jmp .set_preset
.set_citas:
    mov al, 8
    jmp .set_preset
.set_univ:
    mov al, 9
.set_preset:
    xor esi, esi
    call src_set
    jmp .changed
.url_suelta:
    ; URL suelta: fuente HTML personalizada
    call src_url_ok
    test al, al
    jz .bad
    mov al, 3
    call src_set                ; rsi=plantilla
    jmp .changed
.set_api:
    add rsi, 4
    call src_url_ok
    test al, al
    jz .bad
    mov al, 4
    call src_set
    jmp .changed
.set_wiki:
    mov al, 1
    xor esi, esi
    call src_set
    jmp .changed
.set_ddg:
    mov al, 2
    xor esi, esi
    call src_set
    jmp .changed
.set_ninguna:
    xor eax, eax
    xor esi, esi
    call src_set
.changed:
    call busca_activity         ; idle cuenta desde la eleccion
    mov al, 1                   ; cambiada: ensena + (/save guarda)
    call src_show
    jmp .out
.lista:
    mov al, 2                   ; actual + uso
    call src_show
    jmp .out
.bad:
    mov al, 0x0C
    call net_attr
    lea rsi, [rel b_str_fuente_bad]
    call fs_print
    mov al, 2
    call src_show
.out:
    pop rdi
    pop rsi
    pop rbx
    ret

b_str_fuente: db "[FUENTE] ", 0
b_str_fuente_bad: db "[FUENTE] no valida", 10, 0
b_cmd_lista:   db "lista", 0
b_cmd_wiki:    db "wiki", 0
b_cmd_ddg:     db "ddg", 0
b_cmd_dicc:    db "diccionario", 0
b_cmd_libros:  db "libros", 0
b_cmd_textos:  db "textos", 0
b_cmd_citas:   db "citas", 0
b_cmd_univ:    db "universidad", 0
b_cmd_ninguna: db "ninguna", 0

busca_cmd_guardia:
    push rsi
    mov al, 0x0D
    call net_attr
    lea rsi, [rel b_str_guardia]
    call fs_print
    mov eax, [busca_cnt]
    call fs_dec
    lea rsi, [rel b_str_g_ok]
    call fs_print
    mov eax, [guardia_ok]
    call fs_dec
    lea rsi, [rel b_str_g_neg]
    call fs_print
    mov eax, [guardia_neg]
    call fs_dec
    lea rsi, [rel b_str_g_crece]
    call fs_print
    mov eax, [crece_cnt]
    call fs_dec
    call fs_nl
    pop rsi
    ret

b_str_guardia: db "[GUARDIA] busquedas=", 0
b_str_g_ok:    db " incorp=", 0
b_str_g_neg:   db " respawn=", 0
b_str_g_crece: db " crece=", 0
