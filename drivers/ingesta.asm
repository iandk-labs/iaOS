; drivers/ingesta.asm - iaOS v5.1 (base v5.0): atencion de ingesta (32 cand.)
; Diseno hablado con Quique: tragar se fundamenta en el contexto y
; en el mecanismo de atencion. Nada de fuente ni vocabulario
; editorial hardcodeado: la pagina se segmenta en candidatos y
; cada candidato se puntua por relevancia a la consulta (TF con
; IDF entre candidatos), sorpresa util (palabras que ella aun no
; sabe, contra su replay), coherencia de frase, y se penaliza lo
; repetido: redundancia con lo ya elegido (MMR) y boilerplate
; aprendido entre documentos (palabras que aparecen en muchas
; paginas pierden valor; lo que la guardia respawnea penaliza
; mas: memoria negativa del seleccionador). Come poco y bueno:
; respuesta = mejor candidato; cultura = siguientes elegidos,
; no las primeras lineas. Tribunal y guardia anti-suicidio de
; siempre deciden la incorporacion; sin snapshot no se come.
; Pesos por comando /ingesta (ver /help), persistentes en los
; bytes libres de la config de fuente (arena SRC+9..13).

ING_MAXC equ 32
ing_cand_ptr:   times ING_MAXC dq 0
ing_cand_len:   times ING_MAXC dd 0
ing_cand_score: times ING_MAXC dd 0
ing_cand_words: times ING_MAXC dd 0
ing_cand_sel:   times ING_MAXC db 0
ing_order:      times ING_MAXC db 0
ing_tf:         times ING_MAXC*8 db 0
ing_cand_cnt:   dd 0
ing_qterm:      times 8*24 db 0
ing_qterm_hash: times 8 dd 0
ing_qterm_df:   times 8 db 0
ing_qterm_n:    dd 0
ing_phrase:     times 64 db 0
; v5.1: tablas grandes en RAM baja libre 0x1A800..0x1C400 (tras
; E820 norm/resv 0x19800..0x1A800, antes de los PD 0x20000):
; ocupaban 7168 B del overlay de 64 KiB. known/docset/docdf se
; limpian antes de cada uso; boilerplate se ceroa una vez por
; arranque (ing_bp_init) y aprende entre documentos.
ing_known       equ 0x1A800     ; 256 dd hashes de palabras sabidas
ing_docset      equ 0x1AC00     ; 256 dd palabras distintas del doc
ing_bp_hash     equ 0x1B000     ; 512 dd boilerplate entre documentos
ing_bp_df       equ 0x1B800     ; 512 db
ing_docdf_hash  equ 0x1BA00     ; 512 dd DF de palabras en el doc
ing_docdf_cnt   equ 0x1C200     ; 512 db
ing_bp_init:    db 0
ing_tmp_coh:    dd 0
ing_docs:       dd 0
ing_last_cand:  dd 0
ing_scan_ptr:   dq 0
ing_scan_end:   dq 0
ing_defaults:   db 3, 10, 3, 5      ; come rel sor red

; al=9..12 -> rax valor (config persistente o defecto)
ing_param:
    push rcx
    push rdx
    movzx ecx, al
    cmp byte [r15 + SRC_OFF + 13], 'I'
    jne .def
    movzx eax, byte [r15 + rcx + SRC_OFF]
    test eax, eax
    jz .def
    cmp ecx, 9
    je .come
    cmp eax, 20
    jbe .out
    jmp .def
.come:
    cmp eax, 6
    jbe .out
.def:
    lea rdx, [rel ing_defaults]
    movzx eax, byte [rdx + rcx - 9]
.out:
    pop rdx
    pop rcx
    ret

; al=9..12 dl=valor: guarda con magic, materializa defectos
ing_set_param:
    push rax
    push rcx
    push rdx
    cmp byte [r15 + SRC_OFF + 13], 'I'
    je .have
    mov byte [r15 + SRC_OFF + 9], 3
    mov byte [r15 + SRC_OFF + 10], 10
    mov byte [r15 + SRC_OFF + 11], 3
    mov byte [r15 + SRC_OFF + 12], 5
    mov byte [r15 + SRC_OFF + 13], 'I'
.have:
    movzx ecx, al
    mov [r15 + rcx + SRC_OFF], dl
    pop rdx
    pop rcx
    pop rax
    ret

; al -> al=1 si es caracter de palabra
ing_is_word:
    cmp al, 'a'
    jb .upper
    cmp al, 'z'
    jbe .yes
.upper:
    cmp al, 'A'
    jb .digit
    cmp al, 'Z'
    jbe .yes
.digit:
    cmp al, '0'
    jb .latin
    cmp al, '9'
    jbe .yes
.latin:
    cmp al, 0xC0
    jae .yes
    xor eax, eax
    ret
.yes:
    mov al, 1
    ret

; Siguiente palabra del escaneo global -> rsi, rcx=len, al=1/0
ing_next_word:
    push rbx
    push rdx
    mov rbx, [ing_scan_ptr]
    mov rdx, [ing_scan_end]
.skip:
    cmp rbx, rdx
    jae .none
    mov al, [rbx]
    call ing_is_word
    test al, al
    jnz .word
    inc rbx
    jmp .skip
.word:
    mov rsi, rbx
.wloop:
    cmp rbx, rdx
    jae .done
    mov al, [rbx]
    call ing_is_word
    test al, al
    jz .done
    inc rbx
    jmp .wloop
.done:
    mov [ing_scan_ptr], rbx
    mov rcx, rbx
    sub rcx, rsi
    mov al, 1
    jmp .out
.none:
    mov [ing_scan_ptr], rbx
    mov rsi, rbx
    xor ecx, ecx
    xor eax, eax
.out:
    pop rdx
    pop rbx
    ret

; rsi=palabra rcx=len -> eax hash (FNV, minusculas ASCII)
ing_hash_word:
    push rcx
    push rdx
    push rsi
    mov eax, 2166136261
.l:
    test rcx, rcx
    jz .done
    movzx edx, byte [rsi]
    cmp dl, 'A'
    jb .mix
    cmp dl, 'Z'
    ja .mix
    add dl, 32
.mix:
    xor eax, edx
    imul eax, eax, 16777619
    inc rsi
    dec rcx
    jmp .l
.done:
    or eax, 1                   ; 0 = hueco vacio en tablas
    pop rsi
    pop rdx
    pop rcx
    ret

; Inserta eax en tabla hash rdi (256 dd) si no esta
ing_set_insert:
    push rax
    push rcx
    push rdx
    mov edx, eax
    shr edx, 8
    and edx, 255
    mov ecx, 256
.probe:
    cmp dword [rdi + rdx*4], 0
    je .store
    cmp [rdi + rdx*4], eax
    je .out
    inc edx
    and edx, 255
    dec ecx
    jnz .probe
    jmp .out
.store:
    mov [rdi + rdx*4], eax
.out:
    pop rdx
    pop rcx
    pop rax
    ret

; eax en tabla rdi (256 dd) -> al
ing_set_has:
    push rcx
    push rdx
    mov edx, eax
    shr edx, 8
    and edx, 255
    mov ecx, 256
.probe:
    cmp dword [rdi + rdx*4], 0
    je .no
    cmp [rdi + rdx*4], eax
    je .yes
    inc edx
    and edx, 255
    dec ecx
    jnz .probe
.no:
    xor eax, eax
    jmp .out
.yes:
    mov al, 1
.out:
    pop rdx
    pop rcx
    ret

; Palabras que ella ya sabe: replay entero (contexto propio)
ing_build_known:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    lea rdi, [ing_known]
    xor eax, eax
    mov ecx, 256
    cld
    rep stosd
    xor r12d, r12d              ; slot
.slot:
    cmp r12, [r15 + 0x70]
    jae .done
    mov rax, r12
    shl rax, 10
    lea rax, [r15 + rax + 0x6800]
    mov [ing_scan_ptr], rax
    add rax, 768
    mov [ing_scan_end], rax
.word:
    call ing_next_word
    test al, al
    jz .next
    cmp rcx, 4
    jb .word
    call ing_hash_word          ; rsi,rcx -> eax
    lea rdi, [ing_known]
    call ing_set_insert
    jmp .word
.next:
    inc r12
    jmp .slot
.done:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Terminos de la consulta (>3 letras, max 8) + frase
ing_build_qterms:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov dword [ing_qterm_n], 0
    lea rdi, [rel ing_qterm_df]
    xor eax, eax
    mov ecx, 8
    cld
    rep stosb
    ; frase = consulta sin ? final
    lea rsi, [rel busca_query]
    lea rdi, [rel ing_phrase]
    mov rcx, 63
    call b_copy
    lea rsi, [rel ing_phrase]
    call b_strlen
.trim:
    test rax, rax
    jz .trim_done
    dec rax
    cmp byte [ing_phrase + rax], '?'
    je .cut
    cmp byte [ing_phrase + rax], ' '
    jne .trim_done
.cut:
    mov byte [ing_phrase + rax], 0
    jmp .trim
.trim_done:
    lea rax, [rel busca_query]
    mov [ing_scan_ptr], rax
    lea rsi, [rel busca_query]
    call b_strlen
    add rax, [ing_scan_ptr]
    mov [ing_scan_end], rax
.word:
    cmp dword [ing_qterm_n], 8
    jae .done
    call ing_next_word
    test al, al
    jz .done
    cmp rcx, 4
    jb .word
    call ing_hash_word
    mov ebx, eax                ; hash
    xor edx, edx                ; dedup
.dedup:
    cmp edx, [ing_qterm_n]
    jae .add
    cmp [ing_qterm_hash + rdx*4], ebx
    je .word
    inc edx
    jmp .dedup
.add:
    mov edx, [ing_qterm_n]
    mov [ing_qterm_hash + rdx*4], ebx
    imul rdi, rdx, 24
    lea rdi, [ing_qterm + rdi]
    xor ebx, ebx
.copy:
    cmp rbx, rcx
    jae .copied
    cmp rbx, 23
    jae .copied
    mov al, [rsi + rbx]
    call b_lower
    mov [rdi + rbx], al
    inc rbx
    jmp .copy
.copied:
    mov byte [rdi + rbx], 0
    inc dword [ing_qterm_n]
    jmp .word
.done:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; rsi=palabra rcx=len rdi=termino -> al=1 si uno es prefijo del
; otro (planeta/planetas), diferencia <=3
ing_word_match_term:
    push rbx
    push rcx
    push rdx
    push rsi
    push r8
    mov r8, rsi                 ; palabra
    mov rbx, rcx                ; len palabra
    mov rsi, rdi
    call b_strlen               ; rax len termino
    mov rdx, rax
    cmp rdx, 4
    jb .no
    mov rcx, rbx
    cmp rcx, rdx
    jbe .min_ok
    mov rcx, rdx
.min_ok:                        ; rcx = min
    mov rax, rbx
    sub rax, rdx
    jns .diff_ok
    neg rax
.diff_ok:
    cmp rax, 3
    ja .no
    xor edx, edx
.cmp:
    cmp rdx, rcx
    jae .yes
    mov al, [r8 + rdx]
    call b_lower
    cmp al, [rdi + rdx]
    jne .no
    inc rdx
    jmp .cmp
.yes:
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r8
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; TF del termino edi en texto rsi len rdx -> rax
ing_term_tf:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    mov r12d, edi
    mov [ing_scan_ptr], rsi
    add rdx, rsi
    mov [ing_scan_end], rdx
    xor r13d, r13d
.word:
    call ing_next_word
    test al, al
    jz .done
    cmp rcx, 4
    jb .word
    imul rdi, r12, 24
    lea rdi, [ing_qterm + rdi]
    call ing_word_match_term    ; rsi,rcx,rdi
    test al, al
    jz .word
    inc r13d
    jmp .word
.done:
    mov eax, r13d
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; eax=hash en texto rsi len rdx -> al
ing_hash_in_text:
    push rbx
    push rcx
    push rsi
    push rdi
    mov ebx, eax
    mov [ing_scan_ptr], rsi
    add rdx, rsi
    mov [ing_scan_end], rdx
.word:
    call ing_next_word
    test al, al
    jz .no
    cmp rcx, 4
    jb .word
    call ing_hash_word
    cmp eax, ebx
    jne .word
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

; Solape de palabras (len>=4) entre candidatos eax y edx -> rax
ing_overlap:
    push rbx
    push rcx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 256                ; v5.1: hashes ya contados (64)
    mov r12d, eax
    mov r13d, edx
    mov rax, [ing_cand_ptr + r12*8]
    mov [ing_scan_ptr], rax
    mov edx, [ing_cand_len + r12*4]
    add rax, rdx
    mov [ing_scan_end], rax
    xor r14d, r14d
    xor ebx, ebx                ; distintos vistos
.word:
    call ing_next_word
    test al, al
    jz .done
    cmp rcx, 4
    jb .word
    call ing_hash_word
    xor ecx, ecx                ; v5.1: repetida en A cuenta 1 vez
.seen:
    cmp ecx, ebx
    jae .new_word
    cmp eax, [rsp + rcx*4]
    je .word
    inc ecx
    jmp .seen
.new_word:
    cmp ebx, 64
    jae .count_it
    mov [rsp + rbx*4], eax
    inc ebx
.count_it:
    push qword [ing_scan_ptr]   ; escaneo de A: hash_in_text lo pisa
    push qword [ing_scan_end]
    mov rsi, [ing_cand_ptr + r13*8]
    mov edx, [ing_cand_len + r13*4]
    call ing_hash_in_text
    pop qword [ing_scan_end]
    pop qword [ing_scan_ptr]
    test al, al
    jz .word
    inc r14d
    jmp .word
.done:
    mov eax, r14d
    add rsp, 256
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; Candidato eax contiene aguja rdi -> al (NUL temporal)
ing_cand_contains:
    push rbx
    push rcx
    push rsi
    push rdi
    mov ecx, eax
    mov rsi, [ing_cand_ptr + rcx*8]
    mov edx, [ing_cand_len + rcx*4]
    mov bl, [rsi + rdx]
    mov byte [rsi + rdx], 0
    push rbx
    push rsi
    push rdx
    call b_contains             ; rsi,rdi
    pop rdx
    pop rsi
    pop rbx
    mov [rsi + rdx], bl
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; DF boilerplate de hash eax -> rax
ing_bp_lookup:
    push rcx
    push rdx
    mov edx, eax
    shr edx, 8
    and edx, 511
    mov ecx, 512
.probe:
    cmp dword [ing_bp_hash + rdx*4], 0
    je .no
    cmp [ing_bp_hash + rdx*4], eax
    je .yes
    inc edx
    and edx, 511
    dec ecx
    jnz .probe
.no:
    xor eax, eax
    jmp .out
.yes:
    movzx eax, byte [ing_bp_df + rdx]
.out:
    pop rdx
    pop rcx
    ret

; Suma dl al DF de hash eax
ing_bp_add:
    push rax
    push rcx
    push rdx
    push r8
    mov r8d, eax
    mov edx, eax
    shr edx, 8
    and edx, 511
    mov ecx, 512
.probe:
    cmp dword [ing_bp_hash + rdx*4], 0
    je .store
    cmp [ing_bp_hash + rdx*4], r8d
    je .bump
    inc edx
    and edx, 511
    dec ecx
    jnz .probe
    jmp .out
.store:
    mov [ing_bp_hash + rdx*4], r8d
    mov byte [ing_bp_df + rdx], 0
.bump:
    movzx eax, byte [ing_bp_df + rdx]
    movzx ecx, byte [rsp + 8]   ; dl guardado (push r8,rdx,rcx,rax)
    add eax, ecx
    cmp eax, 250
    jbe .cap_ok
    mov eax, 250
.cap_ok:
    mov [ing_bp_df + rdx], al
.out:
    pop r8
    pop rdx
    pop rcx
    pop rax
    ret

; Anade candidato [rsi,rdx) si pasa filtro de forma
ing_add_candidate:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    cmp dword [ing_cand_cnt], ING_MAXC
    jae .out
.trim_l:
    cmp rsi, rdx
    jae .out
    mov al, [rsi]
    cmp al, ' '
    je .tl_next
    cmp al, 10
    je .tl_next
    cmp al, 9
    jne .trim_r
.tl_next:
    inc rsi
    jmp .trim_l
.trim_r:
    cmp rdx, rsi
    jbe .out
    mov al, [rdx - 1]
    cmp al, ' '
    je .tr_next
    cmp al, 10
    je .tr_next
    cmp al, 9
    jne .len
.tr_next:
    dec rdx
    jmp .trim_r
.len:
    mov r12, rsi                ; inicio
    mov r13, rdx
    sub r13, rsi                ; longitud
    cmp r13, 45
    jb .out
    cmp r13, 420
    ja .out
    xor ebx, ebx                ; letras
    xor ecx, ecx                ; espacios
    xor edx, edx
.count:
    cmp rdx, r13
    jae .counted
    movzx eax, byte [r12 + rdx]
    cmp al, ' '
    je .is_space
    cmp al, 10
    je .is_space
    cmp al, 'a'
    jb .chk_upper
    cmp al, 'z'
    jbe .is_letter
.chk_upper:
    cmp al, 'A'
    jb .chk_latin
    cmp al, 'Z'
    jbe .is_letter
.chk_latin:
    cmp al, 0xC0
    jae .is_letter
    jmp .next_c
.is_space:
    inc ecx
    jmp .next_c
.is_letter:
    inc ebx
.next_c:
    inc rdx
    jmp .count
.counted:
    cmp ecx, 7
    jb .out
    mov rax, rbx
    imul rax, 100
    xor edx, edx
    div r13
    cmp rax, 55
    jb .out
    ; vetos de basura conocidos (no se amplia la lista: el
    ; boilerplate aprendido hace el trabajo general)
    mov bl, [r12 + r13]
    mov byte [r12 + r13], 0
    lea rdi, [rel b_bad1]
    mov rsi, r12
    call b_contains
    test al, al
    jnz .veto
    lea rdi, [rel b_bad2]
    mov rsi, r12
    call b_contains
    test al, al
    jnz .veto
    lea rdi, [rel b_bad3]
    mov rsi, r12
    call b_contains
    test al, al
    jnz .veto
    lea rdi, [rel b_bad4]
    mov rsi, r12
    call b_contains
    test al, al
    jnz .veto
    lea rdi, [rel b_bad5]
    mov rsi, r12
    call b_contains
    test al, al
    jnz .veto
    mov [r12 + r13], bl
    mov ecx, [ing_cand_cnt]
    mov [ing_cand_ptr + rcx*8], r12
    mov [ing_cand_len + rcx*4], r13d
    inc dword [ing_cand_cnt]
    jmp .out
.veto:
    mov [r12 + r13], bl
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; DF de palabras entre candidatos del documento (coherencia
; global: lo que el documento repite es el tema; lo unico de un
; candidato suele ser envoltorio editorial)
ing_build_docdf:
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    lea rdi, [ing_docdf_hash]
    xor eax, eax
    mov ecx, 512
    cld
    rep stosd
    lea rdi, [ing_docdf_cnt]
    mov ecx, 512
    rep stosb
    xor r12d, r12d
.cand:
    cmp r12d, [ing_cand_cnt]
    jae .done
    lea rdi, [ing_docset]
    xor eax, eax
    mov ecx, 256
    rep stosd
    mov rax, [ing_cand_ptr + r12*8]
    mov [ing_scan_ptr], rax
    mov edx, [ing_cand_len + r12*4]
    add rax, rdx
    mov [ing_scan_end], rax
.word:
    call ing_next_word
    test al, al
    jz .merge
    cmp rcx, 4
    jb .word
    call ing_hash_word
    lea rdi, [ing_docset]
    call ing_set_insert
    jmp .word
.merge:
    xor r13d, r13d
.slot:
    cmp r13d, 256
    jae .next
    mov eax, [ing_docset + r13*4]
    test eax, eax
    jz .slot_next
    mov edx, eax
    shr edx, 8
    and edx, 511
    mov ecx, 512
.probe:
    cmp dword [ing_docdf_hash + rdx*4], 0
    je .store
    cmp [ing_docdf_hash + rdx*4], eax
    je .bump
    inc edx
    and edx, 511
    dec ecx
    jnz .probe
    jmp .slot_next
.store:
    mov [ing_docdf_hash + rdx*4], eax
.bump:
    inc byte [ing_docdf_cnt + rdx]
.slot_next:
    inc r13d
    jmp .slot
.next:
    inc r12d
    jmp .cand
.done:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; DF en el documento de hash eax -> rax
ing_docdf_lookup:
    push rcx
    push rdx
    mov edx, eax
    shr edx, 8
    and edx, 511
    mov ecx, 512
.probe:
    cmp dword [ing_docdf_hash + rdx*4], 0
    je .no
    cmp [ing_docdf_hash + rdx*4], eax
    je .yes
    inc edx
    and edx, 511
    dec ecx
    jnz .probe
.no:
    xor eax, eax
    jmp .out
.yes:
    movzx eax, byte [ing_docdf_cnt + rdx]
.out:
    pop rdx
    pop rcx
    ret

; Puntua todos los candidatos (atencion)
ing_score_all:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    call ing_build_docdf
    ; TF y DF por termino
    xor r12d, r12d              ; candidato
.tf_cand:
    cmp r12d, [ing_cand_cnt]
    jae .tf_done
    xor r13d, r13d              ; termino
.tf_term:
    cmp r13d, [ing_qterm_n]
    jae .tf_next
    mov rsi, [ing_cand_ptr + r12*8]
    mov edx, [ing_cand_len + r12*4]
    mov edi, r13d
    call ing_term_tf
    mov rcx, r12
    shl rcx, 3
    add rcx, r13
    cmp rax, 255
    jbe .tf_store
    mov eax, 255
.tf_store:
    mov [ing_tf + rcx], al
    test rax, rax
    jz .tf_no
    inc byte [ing_qterm_df + r13]
.tf_no:
    inc r13d
    jmp .tf_term
.tf_next:
    inc r12d
    jmp .tf_cand
.tf_done:
    xor r12d, r12d
.score_cand:
    cmp r12d, [ing_cand_cnt]
    jae .done
    mov eax, [ing_cand_len + r12*4]
    cmp eax, 400
    jbe .base
    mov eax, 400
.base:
    shr eax, 3                  ; base longitud, rendimiento decreciente
    mov r14d, eax               ; score
    ; relevancia TF-IDF
    xor r13d, r13d
    xor ebx, ebx                ; suma relevancia cruda
.rel_term:
    cmp r13d, [ing_qterm_n]
    jae .rel_done
    mov rcx, r12
    shl rcx, 3
    add rcx, r13
    movzx eax, byte [ing_tf + rcx]
    test eax, eax
    jz .rel_next
    cmp eax, 3
    jbe .tf_cap
    mov eax, 3
.tf_cap:
    push rax                    ; tf
    movzx eax, byte [ing_qterm_df + r13]
    imul eax, 12
    xor edx, edx
    div dword [ing_cand_cnt]    ; df*12/cnt
    mov ecx, 12
    sub ecx, eax                ; idf 0..12
    imul ecx, 3
    add ecx, 20                 ; 20..56 por aparicion
    pop rax
    imul eax, ecx
    add ebx, eax
.rel_next:
    inc r13d
    jmp .rel_term
.rel_done:
    mov al, 10                  ; peso rel
    call ing_param
    imul ebx, eax
    mov eax, ebx
    mov ecx, 10
    xor edx, edx
    div ecx
    add r14d, eax
    ; frase completa de la consulta (si tiene espacio)
    lea rsi, [rel ing_phrase]
    lea rdi, [rel ing_space]
    call b_contains
    test al, al
    jz .no_phrase
    mov eax, r12d
    lea rdi, [rel ing_phrase]
    call ing_cand_contains
    test al, al
    jz .no_phrase
    mov al, 10
    call ing_param
    imul eax, 3                 ; +30 con peso defecto
    add r14d, eax
.no_phrase:
    ; definicion: copula generica, no vocabulario de fuente
    mov eax, r12d
    lea rdi, [rel b_def1]
    call ing_cand_contains
    test al, al
    jnz .def_yes
    mov eax, r12d
    lea rdi, [rel b_def2]
    call ing_cand_contains
    test al, al
    jnz .def_yes
    mov eax, r12d
    lea rdi, [rel b_def3]
    call ing_cand_contains
    test al, al
    jnz .def_yes
    mov eax, r12d
    lea rdi, [rel b_def4]
    call ing_cand_contains
    test al, al
    jz .no_def
.def_yes:
    add r14d, 35
.no_def:
    cmp r12d, 0
    jne .pos1
    add r14d, 8                 ; entradilla, debil a proposito
.pos1:
    cmp r12d, 1
    jne .novelty
    add r14d, 4
.novelty:
    ; termino de la consulta entre las 3 primeras palabras: el
    ; candidato habla del tema desde el principio
    mov rax, [ing_cand_ptr + r12*8]
    mov [ing_scan_ptr], rax
    mov edx, [ing_cand_len + r12*4]
    add rax, rdx
    mov [ing_scan_end], rax
    xor ebx, ebx                ; palabras vistas
.early_word:
    cmp ebx, 3
    jae .early_done
    call ing_next_word
    test al, al
    jz .early_done
    inc ebx
    cmp rcx, 4
    jb .early_word
    xor r13d, r13d
.early_term:
    cmp r13d, [ing_qterm_n]
    jae .early_word
    push rbx
    push rcx
    push rsi
    imul rdi, r13, 24
    lea rdi, [ing_qterm + rdi]
    call ing_word_match_term
    pop rsi
    pop rcx
    pop rbx
    test al, al
    jnz .early_yes
    inc r13d
    jmp .early_term
.early_yes:
    add r14d, 15
.early_done:
    ; sorpresa util + boilerplate + coherencia en una pasada
    mov dword [ing_tmp_coh], 0
    mov rax, [ing_cand_ptr + r12*8]
    mov [ing_scan_ptr], rax
    mov edx, [ing_cand_len + r12*4]
    add rax, rdx
    mov [ing_scan_end], rax
    xor ebx, ebx                ; palabras >=4
    xor r13d, r13d              ; desconocidas
    xor r15d, r15d              ; penalizacion boilerplate
.word:
    call ing_next_word
    test al, al
    jz .words_done
    cmp rcx, 4
    jb .word
    inc ebx
    call ing_hash_word          ; eax hash, rsi/rcx palabra
    push rax
    lea rdi, [ing_known]
    call ing_set_has
    test al, al
    jnz .known
    inc r13d
.known:
    pop rax
    push rax
    call ing_docdf_lookup       ; coherencia con el documento
    cmp rax, 2
    jb .coh_done
    inc dword [ing_tmp_coh]
.coh_done:
    mov rax, [rsp]
    call ing_bp_lookup          ; df entre documentos
    cmp rax, 2
    jb .bp_done
    ; exento si es termino de la consulta
    pop rax
    push rax
    xor ecx, ecx
.qchk:
    cmp ecx, [ing_qterm_n]
    jae .bp_pen
    cmp [ing_qterm_hash + rcx*4], eax
    je .bp_done
    inc ecx
    jmp .qchk
.bp_pen:
    ; (df-1)*2 cap 10 por palabra, total cap 80
    mov rax, [rsp]              ; hash (no df): recalcular df
    call ing_bp_lookup
    dec rax
    shl rax, 1
    cmp rax, 10
    jbe .bp_add
    mov eax, 10
.bp_add:
    add r15d, eax
.bp_done:
    pop rax
    jmp .word
.words_done:
    mov [ing_cand_words + r12*4], ebx
    test ebx, ebx
    jz .bp_apply
    mov eax, r13d
    imul eax, 100
    xor edx, edx
    div ebx                     ; % desconocido
    push rax
    mov al, 11                  ; peso sorpresa
    call ing_param
    pop rcx
    imul eax, ecx
    mov ecx, 10
    xor edx, edx
    div ecx
    add r14d, eax
.bp_apply:
    mov eax, [ing_tmp_coh]
    imul eax, 6                 ; +6 por palabra del tema comun
    cmp eax, 72
    jbe .coh_cap
    mov eax, 72
.coh_cap:
    add r14d, eax
    cmp r15d, 80
    jbe .bp_cap
    mov r15d, 80
.bp_cap:
    sub r14d, r15d
    mov [ing_cand_score + r12*4], r14d
    inc r12d
    jmp .score_cand
.done:
    pop r15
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

ing_space: db " ", 0

; Orden MMR: elegido a elegido, penaliza solape con los previos
ing_order_build:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    lea rdi, [rel ing_cand_sel]
    xor eax, eax
    mov ecx, ING_MAXC
    cld
    rep stosb
    xor r12d, r12d              ; posicion
.pos:
    cmp r12d, [ing_cand_cnt]
    jae .done
    mov r14d, -1000000          ; mejor efectivo
    mov r15d, -1                ; mejor idx
    xor r13d, r13d              ; candidato
.cand:
    cmp r13d, [ing_cand_cnt]
    jae .pick
    cmp byte [ing_cand_sel + r13], 0
    jne .next
    mov ebx, [ing_cand_score + r13*4]
    test r12d, r12d
    jz .eff_done
    xor ecx, ecx                ; previos
.prev:
    cmp ecx, r12d
    jae .eff_done
    push rcx
    push rbx
    movzx edx, byte [ing_order + rcx]
    push rdx                    ; previo
    mov eax, r13d
    call ing_overlap            ; rax = palabras compartidas
    pop rdx
    ; Jaccard: solape / union; penalizar solape crudo castiga
    ; justo al candidato coherente con el tema
    mov ecx, [ing_cand_words + r13*4]
    add ecx, [ing_cand_words + rdx*4]
    sub ecx, eax
    jbe .no_pen
    imul eax, 100
    xor edx, edx
    div ecx                     ; eax = Jaccard %
    push rax
    mov al, 12                  ; peso redundancia
    call ing_param
    pop rcx
    imul eax, ecx
    mov ecx, 10
    xor edx, edx
    div ecx
    jmp .pen_done
.no_pen:
    xor eax, eax
.pen_done:
    pop rbx
    pop rcx
    sub ebx, eax
    inc ecx
    jmp .prev
.eff_done:
    cmp ebx, r14d
    jle .next
    mov r14d, ebx
    mov r15d, r13d
.next:
    inc r13d
    jmp .cand
.pick:
    cmp r15d, 0
    jl .done
    mov [ing_order + r12], r15b
    mov byte [ing_cand_sel + r15], 1
    inc r12d
    jmp .pos
.done:
    mov eax, [ing_cand_cnt]
    mov [ing_last_cand], eax
    pop r15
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

; Copia candidato eax a rdi (256): 250, frase cerrada, sin saltos
ing_copy_candidate:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov r12d, eax
    mov rsi, [ing_cand_ptr + r12*8]
    mov edx, [ing_cand_len + r12*4]
    cmp edx, 500
    jbe .len_ok
    mov edx, 500
.len_ok:
    xor ecx, ecx
.copy:
    cmp rcx, rdx
    jae .copied
    mov al, [rsi + rcx]
    cmp al, 10
    je .space
    cmp al, 9
    jne .store
.space:
    mov al, ' '
.store:
    mov [rdi + rcx], al
    inc rcx
    jmp .copy
.copied:
    mov byte [rdi + rcx], 0
    cmp dword [ing_cand_len + r12*4], 500
    jbe .out
    ; truncado: frase cerrada si cae cerca, si no espacio
    mov rcx, 500
.trim_frase:
    cmp rcx, 300
    jbe .trim_espacio
    dec rcx
    cmp byte [rdi + rcx], '.'
    jne .trim_frase
    cmp byte [rdi + rcx + 1], ' '
    jne .trim_frase
    mov byte [rdi + rcx + 1], 0
    jmp .out
.trim_espacio:
    mov rcx, 500
.trim:
    test rcx, rcx
    jz .out
    dec rcx
    cmp byte [rdi + rcx], ' '
    jne .trim
    mov byte [rdi + rcx], 0
.out:
    call qword [0x100070]       ; v7 t2_trim: frase completa o nada
.ret_out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; Extrae respuesta atendiendo: segmenta, puntua, ordena MMR.
; -> al=1 si hay respuesta en busca_answer
ing_extract_answer:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov byte [busca_answer], 0
    mov qword [busca_best_score], 0
    mov dword [ing_cand_cnt], 0
    cmp byte [ing_bp_init], 0   ; v5.1: boilerplate a cero 1 vez
    jne .bp_ready
    mov byte [ing_bp_init], 1
    lea rdi, [ing_bp_hash]
    xor eax, eax
    mov ecx, 512
    cld
    rep stosd
    lea rdi, [ing_bp_df]
    mov ecx, 512
    rep stosb
.bp_ready:
    call ing_build_qterms
    call ing_build_known
    mov r12, [net_mem]
    add r12, 0xC000             ; texto limpio
    mov r13, r12
    add r13, [web_len]          ; fin
    mov rbx, r12                ; inicio segmento
    mov rsi, r12                ; cursor
.scan:
    cmp rsi, r13
    jae .last
    mov al, [rsi]
    cmp al, 10
    je .nl
    cmp al, '.'
    je .dot
    mov rax, rsi
    sub rax, rbx
    cmp rax, 640
    jae .force
    inc rsi
    jmp .scan
.nl:
    mov rax, rsi
    sub rax, rbx
    cmp rax, 90
    jb .nl_keep                 ; linea corta: contexto, sigue
    mov rdx, rsi
    push rsi
    mov rsi, rbx
    call ing_add_candidate
    pop rsi
    lea rbx, [rsi + 1]
    inc rsi
    jmp .scan
.nl_keep:
    inc rsi
    jmp .scan
.dot:
    lea rax, [rsi + 1]
    cmp rax, r13
    jae .dot_next
    cmp byte [rsi + 1], ' '
    je .sent
    cmp byte [rsi + 1], 10
    je .sent
.dot_next:
    inc rsi
    jmp .scan
.sent:
    lea rax, [rsi + 1]
    sub rax, rbx
    cmp rax, 90
    jb .dot_next                ; frase corta: acumula contexto
    lea rdx, [rsi + 1]
    push rsi
    mov rsi, rbx
    call ing_add_candidate
    pop rsi
    lea rbx, [rsi + 2]
    lea rsi, [rsi + 2]
    jmp .scan
.force:
    mov rdx, rsi
    push rsi
    mov rsi, rbx
    call ing_add_candidate
    pop rsi
    mov rbx, rsi
    jmp .scan
.last:
    mov rdx, r13
    mov rsi, rbx
    call ing_add_candidate
    cmp dword [ing_cand_cnt], 0
    je .none
    call ing_score_all
    call ing_order_build
    movzx eax, byte [ing_order]
    mov edx, [ing_cand_score + rax*4]
    mov [busca_best_score], rdx
    lea rdi, [rel busca_answer]
    call ing_copy_candidate
    cmp byte [busca_answer], 0
    setne al
    jmp .out
.none:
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

; Aprende boilerplate del documento. al=0 incorporado (DF+1 a
; todos los candidatos), al=1 respawn (DF+3 a lo elegido:
; memoria negativa del seleccionador)
ing_learn_doc:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    cmp dword [ing_cand_cnt], 0
    je .out
    mov r14d, eax               ; modo
    lea rdi, [ing_docset]
    xor eax, eax
    mov ecx, 256
    cld
    rep stosd
    xor r12d, r12d              ; posicion/candidato
.cand:
    cmp r14d, 1
    je .sel_only
    cmp r12d, [ing_cand_cnt]
    jae .merge
    mov r13d, r12d
    jmp .words
.sel_only:
    mov al, 9
    call ing_param              ; come
    cmp r12, rax
    jae .merge
    cmp r12d, [ing_cand_cnt]
    jae .merge
    movzx r13d, byte [ing_order + r12]
.words:
    mov rax, [ing_cand_ptr + r13*8]
    mov [ing_scan_ptr], rax
    mov edx, [ing_cand_len + r13*4]
    add rax, rdx
    mov [ing_scan_end], rax
.word:
    call ing_next_word
    test al, al
    jz .next
    cmp rcx, 4
    jb .word
    call ing_hash_word
    lea rdi, [ing_docset]
    call ing_set_insert
    jmp .word
.next:
    inc r12d
    jmp .cand
.merge:
    xor r12d, r12d
.slot:
    cmp r12d, 256
    jae .done
    mov eax, [ing_docset + r12*4]
    test eax, eax
    jz .slot_next
    mov dl, 1
    cmp r14d, 1
    jne .add
    mov dl, 3
.add:
    call ing_bp_add             ; eax hash, dl incremento
.slot_next:
    inc r12d
    jmp .slot
.done:
    cmp r14d, 0
    jne .out
    inc dword [ing_docs]
.out:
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

; Cultura: siguientes elegidos por atencion (no primeras lineas)
; hasta completar /ingesta come dialogos en el lote
ing_eat_culture:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov al, 9
    call ing_param
    mov r13d, eax               ; objetivo dialogos
    mov r12d, 1                 ; posicion en orden
    xor r14d, r14d              ; intentos
.loop:
    cmp [fs_cnt_ok], r13d
    jae .done
    cmp r12d, [ing_cand_cnt]
    jae .done
    cmp r14d, 6
    jae .done
    movzx eax, byte [ing_order + r12]
    inc r12d
    inc r14d
    mov rdi, FS_A
    call ing_copy_candidate
    cmp byte [FS_A], 0
    je .loop
    call fs_prompt_from_a       ; FS_A -> FS_Q
    cmp byte [FS_Q], 0
    je .loop
    ; prompt igual a la consulta: pisaria el dialogo principal
    mov rsi, FS_Q
    call b_strlen
    mov rcx, rax
    lea rsi, [rel busca_query]
    mov rdi, FS_Q
    xor edx, edx
.dup_cmp:
    cmp rdx, rcx
    jae .loop                   ; prefijo exacto: duplicado
    mov al, [rsi + rdx]
    call b_lower
    mov bl, al
    mov al, [rdi + rdx]
    call b_lower
    cmp al, bl
    jne .train
    inc rdx
    jmp .dup_cmp
.train:
    call fs_train_dialogue
    jmp .loop
.done:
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

; ---------- comando /ingesta ----------
ing_show:
    push rax
    push rsi
    mov al, 0x0B
    call net_attr
    lea rsi, [rel ing_str_hdr]
    call fs_print
    mov al, 9
    call ing_param
    call fs_dec
    lea rsi, [rel ing_str_rel]
    call fs_print
    mov al, 10
    call ing_param
    call fs_dec
    lea rsi, [rel ing_str_sor]
    call fs_print
    mov al, 11
    call ing_param
    call fs_dec
    lea rsi, [rel ing_str_red]
    call fs_print
    mov al, 12
    call ing_param
    call fs_dec
    lea rsi, [rel ing_str_docs]
    call fs_print
    mov eax, [ing_docs]
    call fs_dec
    lea rsi, [rel ing_str_cand]
    call fs_print
    mov eax, [ing_last_cand]
    call fs_dec
    call fs_nl
    lea rsi, [rel ing_str_uso]
    call fs_print
    pop rsi
    pop rax
    ret

ing_str_hdr:  db "[INGESTA] come=", 0
ing_str_rel:  db " rel=", 0
ing_str_sor:  db " sor=", 0
ing_str_red:  db " red=", 0
ing_str_docs: db " docs=", 0
ing_str_cand: db " cand=", 0
ing_str_uso:  db "uso: /ingesta come|rel|sor|red N | defecto", 10, 0
ing_w_defecto: db "defecto", 0
ing_w_come: db "come", 0
ing_w_rel:  db "rel", 0
ing_w_sor:  db "sor", 0
ing_w_red:  db "red", 0

; rsi=arg -> al=1 si casa palabra rdi seguida de espacio/fin,
; rdx=tras la palabra
ing_arg_word:
    push rcx
    push rsi
    push rdi
    xor ecx, ecx
.l:
    mov al, [rdi + rcx]
    test al, al
    jz .end_word
    cmp al, [rsi + rcx]
    jne .no
    inc rcx
    jmp .l
.end_word:
    cmp byte [rsi + rcx], 0
    je .yes
    cmp byte [rsi + rcx], ' '
    jne .no
.yes:
    lea rdx, [rsi + rcx]
    mov al, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rsi
    pop rcx
    ret

; rsi=arg: vacio muestra; defecto; come|rel|sor|red N
busca_cmd_ingesta:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    cmp byte [rsi], 0
    je .show
    lea rdi, [rel ing_w_defecto]
    call ing_arg_word
    test al, al
    jz .param
    cmp byte [rdx], 0
    jne .bad
    mov byte [r15 + SRC_OFF + 13], 0
    jmp .changed
.param:
    mov ebx, 9
    lea rdi, [rel ing_w_come]
    call ing_arg_word
    test al, al
    jnz .have_param
    mov ebx, 10
    lea rdi, [rel ing_w_rel]
    call ing_arg_word
    test al, al
    jnz .have_param
    mov ebx, 11
    lea rdi, [rel ing_w_sor]
    call ing_arg_word
    test al, al
    jnz .have_param
    mov ebx, 12
    lea rdi, [rel ing_w_red]
    call ing_arg_word
    test al, al
    jz .bad
.have_param:                    ; rdx = resto, ebx = offset
    mov rsi, rdx
.skip_sp:
    cmp byte [rsi], ' '
    jne .num
    inc rsi
    jmp .skip_sp
.num:
    xor ecx, ecx                ; valor
    xor edx, edx                ; digitos
.digit:
    movzx eax, byte [rsi]
    cmp al, '0'
    jb .num_done
    cmp al, '9'
    ja .num_done
    imul ecx, 10
    sub eax, '0'
    add ecx, eax
    inc rsi
    inc edx
    cmp ecx, 99
    ja .bad
    jmp .digit
.num_done:
    test edx, edx
    jz .bad
    cmp byte [rsi], 0
    jne .bad
    cmp ebx, 9
    je .chk_come
    cmp ecx, 20
    ja .bad
    jmp .set
.chk_come:
    cmp ecx, 1
    jb .bad
    cmp ecx, 6
    ja .bad
.set:
    mov eax, ebx
    mov edx, ecx
    call ing_set_param          ; al offset, dl valor
.changed:
    call ing_show
    lea rsi, [rel fs_str_savehint]
    call fs_print
    jmp .out
.show:
    call ing_show
    jmp .out
.bad:
    mov al, 0x0C
    call net_attr
    lea rsi, [rel ing_str_uso]
    call fs_print
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret
