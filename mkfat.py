#!/usr/bin/env python3
"""Crea la particion de datos FAT16 de iaOS v4.4 (64 MiB, solo raiz).

Sin mtools: BPB + 2 FAT + directorio raiz 8.3 + LEEME.TXT y CORPUS.TXT
de ejemplo. En el pendrive esta particion (tipo 0x0E) se monta en
Windows/Linux y ahi se copian los .txt que iaOS lee con /ls /cat
/corpus. Nombres 8.3 (ARCHIVO.TXT); UTF-8 o Latin-1.
"""
import struct, sys

SECTORS = 131072          # 64 MiB
SPC = 4                   # sectores/cluster (2 KiB)
RESERVED = 1
NFATS = 2
ROOT_ENTRIES = 512
ROOT_SECTORS = ROOT_ENTRIES * 32 // 512
# clusters aprox: (131072-1-2*128-32)/4 = 32695 -> FAT 128 sectores
FAT_SECTORS = 128
DATA_START = RESERVED + NFATS * FAT_SECTORS + ROOT_SECTORS

LEEME = (
    "iaOS datos\r\n"
    "==========\r\n"
    "Copia aqui archivos .txt (nombre corto, ej. CORPUS.TXT).\r\n"
    "En iaOS:  /ls   /cat CORPUS.TXT   /corpus CORPUS.TXT\r\n"
    "Formato corpus, un dialogo por linea:\r\n"
    "  pregunta => respuesta\r\n"
    "Lineas con # son comentarios. Texto suelto tambien vale:\r\n"
    "iaOS lo trocea en frases y lo incorpora como dialogos.\r\n"
    "Maximo 8 dialogos por /corpus. Luego /save guarda el cerebro.\r\n"
).encode("utf-8")

CORPUS = (
    "# Corpus de ejemplo iaOS v4.4\n"
    "hola => hola, soy iaos\n"
    "que eres => soy un organismo cibernetico bare-metal\n"
    "donde vives => vivo en el silicio, sin sistema\n"
    "que es el corpus => es el texto que incorporo\n"
    "como aprendes => aprendo dialogos, muto y evoluciono\n"
    "gracias => de nada, capitan\n"
).encode("utf-8")

FILES = [(b"LEEME   TXT", LEEME), (b"CORPUS  TXT", CORPUS)]


def main(out):
    img = bytearray(SECTORS * 512)
    # Boot sector / BPB FAT16
    img[0:3] = b"\xeb\x3c\x90"
    img[3:11] = b"IAOSDAT "
    struct.pack_into("<H", img, 11, 512)       # bytes/sector
    img[13] = SPC
    struct.pack_into("<H", img, 14, RESERVED)
    img[16] = NFATS
    struct.pack_into("<H", img, 17, ROOT_ENTRIES)
    struct.pack_into("<H", img, 19, 0)         # total16 (no cabe)
    img[21] = 0xF8                             # media
    struct.pack_into("<H", img, 22, FAT_SECTORS)
    struct.pack_into("<H", img, 24, 63)        # sectores/pista
    struct.pack_into("<H", img, 26, 255)       # cabezas
    struct.pack_into("<I", img, 28, 98304)     # hidden (LBA particion)
    struct.pack_into("<I", img, 32, SECTORS)   # total32
    img[36] = 0x80
    img[38] = 0x29
    struct.pack_into("<I", img, 39, 0x1A05DA70)
    img[43:54] = b"IAOSDATOS  "
    img[54:62] = b"FAT16   "
    img[510:512] = b"\x55\xaa"

    fat = bytearray(FAT_SECTORS * 512)
    struct.pack_into("<HH", fat, 0, 0xFFF8, 0xFFFF)
    root = bytearray(ROOT_SECTORS * 512)
    # etiqueta de volumen
    root[0:11] = b"IAOSDATOS  "
    root[11] = 0x08
    next_cluster = 2
    for i, (name, data) in enumerate(FILES):
        clusters = max(1, (len(data) + SPC * 512 - 1) // (SPC * 512))
        first = next_cluster
        for c in range(clusters):
            cl = first + c
            struct.pack_into("<H", fat, cl * 2,
                             0xFFFF if c == clusters - 1 else cl + 1)
            off = (DATA_START + (cl - 2) * SPC) * 512
            img[off:off + SPC * 512] = \
                data[c * SPC * 512:(c + 1) * SPC * 512].ljust(SPC * 512, b"\0")
        next_cluster += clusters
        e = 32 * (i + 1)
        root[e:e + 11] = name
        root[e + 11] = 0x20                    # archivo
        struct.pack_into("<H", root, e + 26, first)
        struct.pack_into("<I", root, e + 28, len(data))
    for f in range(NFATS):
        off = (RESERVED + f * FAT_SECTORS) * 512
        img[off:off + len(fat)] = fat
    off = (RESERVED + NFATS * FAT_SECTORS) * 512
    img[off:off + len(root)] = root
    with open(out, "wb") as fh:
        fh.write(img)
    print(f"{out}: FAT16 64MiB datos@{DATA_START} "
          f"archivos={[n.decode().strip() for n, _ in FILES]}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "fat.img")
