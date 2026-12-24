; kernel/idt.asm - IDT 64-bit completa (Excepciones CPU 0..31 + Remapeo PIC)
[BITS 64]

align 16
idt_table: times 256 * 16 db 0

idt_ptr:
    dw (256 * 16) - 1
    dq idt_table

%macro SET_IDT_GATE 2
    mov rax, %2
    mov rdi, idt_table + (%1 * 16)
    mov [rdi + 0], ax
    mov word [rdi + 2], 0x18    ; Selector de código 64-bit
    mov byte [rdi + 4], 0       ; IST = 0
    mov byte [rdi + 5], 0x8E    ; Presente, Ring 0, Interrupt Gate
    shr rax, 16
    mov [rdi + 6], ax
    shr rax, 16
    mov [rdi + 8], eax
    mov dword [rdi + 12], 0
%endmacro

%macro ISR_NOERR 1
isr_%1:
    push qword 0
    push qword %1
    jmp isr_exception_common
%endmacro

%macro ISR_ERR 1
isr_%1:
    push qword %1
    jmp isr_exception_common
%endmacro

ISR_NOERR 0
ISR_NOERR 1
ISR_NOERR 2
ISR_NOERR 3
ISR_NOERR 4
ISR_NOERR 5
ISR_NOERR 6
ISR_NOERR 7
ISR_ERR   8
ISR_NOERR 9
ISR_ERR   10
ISR_ERR   11
ISR_ERR   12
ISR_ERR   13
ISR_ERR   14
ISR_NOERR 15
ISR_NOERR 16
ISR_ERR   17
ISR_NOERR 18
ISR_NOERR 19
ISR_NOERR 20
ISR_ERR   21
ISR_NOERR 22
ISR_NOERR 23
ISR_NOERR 24
ISR_NOERR 25
ISR_NOERR 26
ISR_NOERR 27
ISR_NOERR 28
ISR_NOERR 29
ISR_NOERR 30
ISR_NOERR 31

isr_irq_spurious:
    iretq

idt_init:
    push rax
    push rcx                    ; v5.1: el relleno lo pisa
    push rdx
    push rdi

    ; Remapear PIC 8259 a vectores 0x20..0x2F y enmascarar IRQs
    ; v5.1: io_wait (0x80) entre escrituras al PIC 8259: en
    ; hardware real el 8259 necesita ~1 us entre comandos.
    mov al, 0x11
    out 0x20, al
    out 0x80, al
    out 0xA0, al
    out 0x80, al
    mov al, 0x20
    out 0x21, al
    out 0x80, al
    mov al, 0x28
    out 0xA1, al
    out 0x80, al
    mov al, 0x04
    out 0x21, al
    out 0x80, al
    mov al, 0x02
    out 0xA1, al
    out 0x80, al
    mov al, 0x01
    out 0x21, al
    out 0x80, al
    out 0xA1, al
    out 0x80, al
    mov al, 0xFF
    out 0x21, al
    out 0x80, al
    out 0xA1, al
    out 0x80, al

    ; Rellenar las 256 entradas por defecto con handler espurio
    mov rcx, 0
.fill_default:
    mov rax, isr_irq_spurious
    mov rdi, rcx
    shl rdi, 4
    add rdi, idt_table
    mov [rdi + 0], ax
    mov word [rdi + 2], 0x18
    mov byte [rdi + 4], 0
    mov byte [rdi + 5], 0x8E
    shr rax, 16
    mov [rdi + 6], ax
    shr rax, 16
    mov [rdi + 8], eax
    mov dword [rdi + 12], 0
    inc rcx
    cmp rcx, 256
    jb .fill_default

    SET_IDT_GATE 0,  isr_0
    SET_IDT_GATE 1,  isr_1
    SET_IDT_GATE 2,  isr_2
    SET_IDT_GATE 3,  isr_3
    SET_IDT_GATE 4,  isr_4
    SET_IDT_GATE 5,  isr_5
    SET_IDT_GATE 6,  isr_6
    SET_IDT_GATE 7,  isr_7
    SET_IDT_GATE 8,  isr_8
    SET_IDT_GATE 9,  isr_9
    SET_IDT_GATE 10, isr_10
    SET_IDT_GATE 11, isr_11
    SET_IDT_GATE 12, isr_12
    SET_IDT_GATE 13, isr_13
    SET_IDT_GATE 14, isr_14
    SET_IDT_GATE 15, isr_15
    SET_IDT_GATE 16, isr_16
    SET_IDT_GATE 17, isr_17
    SET_IDT_GATE 18, isr_18
    SET_IDT_GATE 19, isr_19
    SET_IDT_GATE 20, isr_20
    SET_IDT_GATE 21, isr_21
    SET_IDT_GATE 22, isr_22
    SET_IDT_GATE 23, isr_23
    SET_IDT_GATE 24, isr_24
    SET_IDT_GATE 25, isr_25
    SET_IDT_GATE 26, isr_26
    SET_IDT_GATE 27, isr_27
    SET_IDT_GATE 28, isr_28
    SET_IDT_GATE 29, isr_29
    SET_IDT_GATE 30, isr_30
    SET_IDT_GATE 31, isr_31

    lidt [idt_ptr]

    pop rdi
    pop rdx
    pop rcx
    pop rax
    ret

isr_exception_common:
    cli
    cld                         ; v5.1: DF pudo venir puesto
    call vga_clear
    mov byte [vga_attr], 0x4F
    mov rsi, str_exc_hdr
    call vga_print

    mov byte [vga_attr], 0x0E
    mov rsi, str_exc_vec
    call vga_print
    mov rax, [rsp + 0]
    call vga_print_dec

    mov rsi, str_exc_err
    call vga_print
    mov rax, [rsp + 8]
    call vga_print_hex64

    mov rsi, str_exc_rip
    call vga_print
    mov rax, [rsp + 16]
    call vga_print_hex64

    mov rsi, str_exc_cr2
    call vga_print
    mov rax, cr2
    call vga_print_hex64

    mov rsi, str_exc_rsp
    call vga_print
    mov rax, [rsp + 40]
    call vga_print_hex64

.halt:
    hlt
    jmp .halt

str_exc_hdr: db "[EXCEPCION CPU]", 10, 10, 0
str_exc_vec: db "Vector: ", 0
str_exc_err: db "  |  ErrorCode: ", 0
str_exc_rip: db 10, "RIP:    ", 0
str_exc_cr2: db 10, "CR2:    ", 0
str_exc_rsp: db 10, "RSP:    ", 0
