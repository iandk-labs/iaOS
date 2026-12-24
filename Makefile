DEPS = boot/stage2_longmode.asm drivers/vga_text.asm drivers/font8x8.asm drivers/kbd_ps2.asm drivers/xhci.asm drivers/disk_pio.asm kernel/idt.asm kernel/e820.asm kernel/smp.asm kernel/hw_probe.asm kernel/chat_core.asm kernel/mutacion.asm drivers/net_stub.asm

all: iaos.img

stage1.bin: boot/stage1_mbr.asm
	nasm -f bin boot/stage1_mbr.asm -o stage1.bin

kernel64.bin: kernel/iaos_main.asm $(DEPS)
	nasm -f bin kernel/iaos_main.asm -o kernel64.bin

kernel64_uefi.bin: kernel/iaos_main.asm $(DEPS)
	nasm -f bin -DUEFI_MODE kernel/iaos_main.asm -o kernel64_uefi.bin

BOOTX64.EFI: boot/uefi_boot.asm kernel64_uefi.bin net.bin ov2.bin
	nasm -f bin boot/uefi_boot.asm -o BOOTX64.EFI

ov2.bin: drivers/ov2.asm drivers/p256.asm drivers/sha384.asm drivers/p384.asm drivers/rsa.asm drivers/x509.asm drivers/x509_roots.inc drivers/tier2.asm drivers/tier3.asm
	nasm -f bin drivers/ov2.asm -o ov2.bin

net.bin: drivers/net.asm drivers/nigromante.asm drivers/usb_msc.asm drivers/manos.asm drivers/convert.asm drivers/explorador.asm drivers/web.asm drivers/busca.asm drivers/ingesta.asm drivers/crypto.asm drivers/x25519.asm drivers/tls.asm
	nasm -f bin drivers/net.asm -o net.bin

esp.img: BOOTX64.EFI mkesp.py
	python3 mkesp.py BOOTX64.EFI esp.img

fat.img: mkfat.py
	python3 mkfat.py fat.img

iaos.img: stage1.bin kernel64.bin net.bin ov2.bin esp.img fat.img
	dd if=/dev/zero of=iaos.img bs=1M count=112 status=none
	dd if=stage1.bin of=iaos.img conv=notrunc status=none
	dd if=kernel64.bin of=iaos.img seek=1 conv=notrunc status=none
	dd if=net.bin of=iaos.img seek=65 conv=notrunc status=none
	dd if=ov2.bin of=iaos.img seek=193 conv=notrunc status=none
	dd if=esp.img of=iaos.img seek=4096 conv=notrunc status=none
	dd if=fat.img of=iaos.img bs=512 seek=98304 conv=notrunc status=none

run: iaos.img
	qemu-system-x86_64 -m 512M -drive format=raw,file=iaos.img

run-net: iaos.img
	qemu-system-x86_64 -m 512M -cpu max -smp 4 -device e1000,netdev=net0,romfile= -netdev user,id=net0 -drive format=raw,file=iaos.img

run-smp: iaos.img
	qemu-system-x86_64 -m 8G -cpu max -smp 4 -drive format=raw,file=iaos.img

run-uefi: iaos.img
	@OVMF_CODE=$$(ls /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd 2>/dev/null | head -n1); \
	test -n "$$OVMF_CODE" || { echo "Instala ovmf: sudo apt install -y ovmf"; exit 1; }; \
	qemu-system-x86_64 -m 8G -cpu max -smp 4 -drive if=pflash,format=raw,readonly=on,file="$$OVMF_CODE" -drive format=raw,file=iaos.img

clean:
	rm -f stage1.bin kernel64.bin kernel64_uefi.bin BOOTX64.EFI net.bin ov2.bin esp.img fat.img iaos.img
