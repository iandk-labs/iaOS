; drivers/ov2.asm - iaOS v8.0-rc2 overlay2 (1 MiB @ 0x100000)
; Dentro de PDE[0]: piel PT0 da NX=0 pagina a pagina (0x100..0x1FF).
; Suelo Arena sube a 0x200000 (hw_probe). Kernel legacy: 0 B nuevos
; salvo el chequeo de magic.
[BITS 64]
[ORG 0x100000]

ov2_hdr:
    dq 0x31365632564F4149       ; 0x100000 magic "IAOV2V61"
    dq x509_verify_chain        ; 0x100008
    dq p256_verify_ecdsa        ; 0x100010
    dq tls_verify_cv            ; 0x100018
imp_ov2_sha256: dq 0            ; 0x100020 rellenado por net_init
    dq p256_selftest            ; 0x100028
    dq ov2_used_len             ; 0x100030 bytes usados (sello piel)
    dq rsa_selftest             ; 0x100038
    dq p384_selftest            ; 0x100040 v6.1c P-384+SHA384
    dq t2_rebuild               ; 0x100048 v7 Tier2
    dq t2_insert                ; 0x100050
    dq t2_quantize              ; 0x100058
    dq t2_forward               ; 0x100060
    dq t2_recall                ; 0x100068
    dq t2_trim                  ; 0x100070
    dq t2_checkpoint            ; 0x100078
    dq t2_rollback              ; 0x100080
    dq t2_selftest              ; 0x100088
    dq t2_status                ; 0x100090
    dq t2_l1_slice              ; 0x100098 v7.0b INT8 SMP
    dq t2_l2_slice              ; 0x1000A0
    dq t3_cmd                   ; 0x1000A8 v8 Tier3
    dq t3_maybe_warm            ; 0x1000B0
    dq t3_idle_gate             ; 0x1000B8
    dq t2_chat_hook             ; 0x1000C0 Stage 1A fast-path LSH
    dq t2_epi_hdr_build         ; 0x1000C8 Stage 1B persistencia episodica
    dq t2_epi_prep_load         ; 0x1000D0
    dq t2_epi_commit_load       ; 0x1000D8
    dq t2_epi_usb_sync          ; 0x1000E0 puente USB overlay1
    dq 0                        ; 0x1000E8 imp_ov2_kbd_tsc (&busca_last_tsc)
    dq 0                        ; 0x1000F0 imp_ov2_ed_len  (&ed_len)
    dq t2_comp_selftest         ; 0x1000F8 Stage 2 autotest composicion

%include "drivers/p256.asm"
%include "drivers/sha384.asm"
%include "drivers/p384.asm"
%include "drivers/rsa.asm"
%include "drivers/x509.asm"
%include "drivers/x509_roots.inc"
%include "drivers/tier2.asm"
%include "drivers/tier3.asm"

ov2_end:
ov2_used_len equ ov2_end - $$
times 1048576 - ($ - $$) db 0
