#!/usr/bin/env python3
# Crea ESP FAT16 de 14 MiB con EFI/BOOT/BOOTX64.EFI sin mtools.
import struct, sys
efi = open(sys.argv[1], 'rb').read()
img = bytearray(14 * 1024 * 1024)
# BPB
img[0:3] = b'\xeb\x3c\x90'; img[3:11] = b'IAOS    '
struct.pack_into('<H', img, 11, 512)      # bytes/sector
img[13] = 4                               # sectores/cluster
struct.pack_into('<H', img, 14, 1)        # reservados
img[16] = 2                               # FATs
struct.pack_into('<H', img, 17, 512)      # entradas raiz
struct.pack_into('<H', img, 19, 28672)    # sectores totales
img[21] = 0xF8
struct.pack_into('<H', img, 22, 32)       # sectores/FAT
struct.pack_into('<H', img, 24, 63)
struct.pack_into('<H', img, 26, 255)
struct.pack_into('<I', img, 28, 4096)     # hidden (LBA particion)
img[38] = 0x29; img[43:54] = b'IAOS ESP   '; img[54:62] = b'FAT16   '
img[510:512] = b'\x55\xaa'
FAT = 512; FATSZ = 32 * 512; ROOT = FAT + 2 * FATSZ; DATA = ROOT + 512 * 32
def clus_off(c): return DATA + (c - 2) * 2048
nclus = (len(efi) + 2047) // 2048
fat = bytearray(FATSZ)
struct.pack_into('<H', fat, 0, 0xFFF8); struct.pack_into('<H', fat, 2, 0xFFFF)
for c in range(2, 4 + nclus):
    struct.pack_into('<H', fat, c * 2, 0xFFFF if c in (2, 3, 3 + nclus) else c + 1)
img[FAT:FAT+FATSZ] = fat; img[FAT+FATSZ:FAT+2*FATSZ] = fat
def entry(name, attr, clus, size=0):
    e = bytearray(32); e[0:11] = name; e[11] = attr
    struct.pack_into('<H', e, 26, clus); struct.pack_into('<I', e, 28, size)
    return e
img[ROOT:ROOT+32] = entry(b'EFI        ', 0x10, 2)
d = clus_off(2)
img[d:d+32] = entry(b'.          ', 0x10, 2)
img[d+32:d+64] = entry(b'..         ', 0x10, 0)
img[d+64:d+96] = entry(b'BOOT       ', 0x10, 3)
d = clus_off(3)
img[d:d+32] = entry(b'.          ', 0x10, 3)
img[d+32:d+64] = entry(b'..         ', 0x10, 2)
img[d+64:d+96] = entry(b'BOOTX64 EFI', 0x20, 4, len(efi))
img[clus_off(4):clus_off(4)+len(efi)] = efi
open(sys.argv[2], 'wb').write(img)
print(f'esp.img FAT16 {len(img)} bytes, BOOTX64.EFI {len(efi)} bytes, {nclus} clusters')
