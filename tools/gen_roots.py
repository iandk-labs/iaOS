#!/usr/bin/env python3
# Uso: python3 tools/gen_roots.py RAIZ.pem ... > drivers/x509_roots.inc
# Sin dependencias (parser DER propio); verifica CA:TRUE, issuer==subject
# y autofirma con `openssl verify` si esta disponible.
# Entrada tipada v6.1c 576 B: sha256(subject DER) + expira64
# YYYYMMDDHHMMSS + keydesc536 (kind 1=P-256, 2=RSA, 3=P-384;
# modbits, exp, clave BE). Acepta P-256, P-384 y RSA 2048..4096.
import base64, hashlib, struct, subprocess, sys

def tlv(b, i):
    tag = b[i]; i += 1; ln = b[i]; i += 1
    if ln & 0x80:
        n = ln & 0x7F
        if n == 0 or n > 4: raise ValueError("longitud DER")
        ln = int.from_bytes(b[i:i+n], "big"); i += n
    if i + ln > len(b): raise ValueError("TLV fuera de rango")
    return tag, i, ln, i + ln

def children(b, s, e):
    out = []; i = s
    while i < e:
        start = i; tag, vs, ln, i = tlv(b, i)
        out.append((start, tag, vs, ln, i))
    if i != e: raise ValueError("hijos DER no cuadran")
    return out

def is_ca(b, fields):
    for start, tag, vs, ln, end in fields:
        if tag != 0xA3: continue
        _, s, _, e = tlv(b, vs)
        for es, et, evs, eln, ee in children(b, s, e):
            ext = children(b, evs, ee)
            oid = b[ext[0][2]:ext[0][2]+ext[0][3]]
            if oid != bytes.fromhex("551d13"): continue
            val = ext[-1]
            _, s2, _, e2 = tlv(b, val[2])
            inner = children(b, s2, e2)
            return bool(inner and inner[0][1] == 0x01 and b[inner[0][2]] != 0)
    return False

def entry(path):
    pem = open(path).read()
    der = base64.b64decode("".join(l for l in pem.splitlines() if "---" not in l))
    _, s, _, e = tlv(der, 0)
    cert = children(der, s, e)
    tbs = children(der, cert[0][2], cert[0][4])
    f = tbs[1:] if tbs[0][1] == 0xA0 else tbs
    issuer = der[f[2][0]:f[2][4]]; subject = der[f[4][0]:f[4][4]]
    if issuer != subject: raise ValueError("no autofirmada (issuer!=subject)")
    if not is_ca(der, f): raise ValueError("sin basicConstraints CA:TRUE")
    try:
        r = subprocess.run(["openssl", "verify", "-CAfile", path, path],
                           capture_output=True, text=True, timeout=20)
        if r.returncode != 0 or ": OK" not in r.stdout:
            raise ValueError("autofirma invalida: " + (r.stdout + r.stderr).strip())
    except FileNotFoundError:
        print(f"; AVISO sin openssl, autofirma no verificada: {path}", file=sys.stderr)
    validity = children(der, f[3][2], f[3][4])
    _, tag, vs, ln, _ = validity[1]
    tt = der[vs:vs+ln].decode()
    expiry = int(("20" + tt[:12]) if tag == 0x17 else tt[:14])
    spki = children(der, f[5][2], f[5][4])
    alg = children(der, spki[0][2], spki[0][4])
    oid = der[alg[0][2]:alg[0][2]+alg[0][3]]
    bs = spki[1]; bits = der[bs[2]:bs[2]+bs[3]]
    if bits[0] != 0: raise ValueError("BIT STRING con bits sin usar")
    if oid == bytes.fromhex("2a8648ce3d0201"):
        curve = der[alg[1][2]:alg[1][2]+alg[1][3]]
        if curve == bytes.fromhex("2a8648ce3d030107"):
            kind, bits_n, klen = 1, 256, 64
        elif curve == bytes.fromhex("2b81040022"):
            kind, bits_n, klen = 3, 384, 96
        else:
            raise ValueError("curva EC no soportada " + curve.hex())
        if bits[1] != 4 or len(bits) != klen + 2:
            raise ValueError("punto EC no sin comprimir del tamano esperado")
        keydesc = struct.pack("<QQQ", kind, bits_n, 0) + bits[2:]
    elif oid in (bytes.fromhex("2a864886f70d010101"), bytes.fromhex("2a864886f70d01010a")):
        _, s2, _, e2 = tlv(bits, 1)
        seq = children(bits, s2, e2)
        mod = bits[seq[0][2]:seq[0][2]+seq[0][3]].lstrip(b"\x00")
        exp = int.from_bytes(bits[seq[1][2]:seq[1][2]+seq[1][3]], "big")
        if not 2048 <= len(mod) * 8 <= 4096 or exp < 3 or exp % 2 == 0:
            raise ValueError("RSA fuera de 2048..4096 / exp invalido")
        keydesc = struct.pack("<QQQ", 2, len(mod) * 8, exp) + mod
    else:
        raise ValueError("clave no soportada " + oid.hex())
    keydesc = keydesc.ljust(536, b"\x00")
    blob = hashlib.sha256(subject).digest() + struct.pack("<Q", expiry) + keydesc
    assert len(blob) == 576
    return blob, hashlib.sha256(der).hexdigest().upper()

entries = []
for path in sys.argv[1:]:
    try:
        blob, fp = entry(path)
    except Exception as ex:
        print(f"; SALTADA: {path}: {ex}", file=sys.stderr); continue
    entries.append((path, blob, fp))
if not entries:
    print("; AVISO: store vacio, TLS quedara fail-closed", file=sys.stderr)
print("; Store raiz tipado v6.1c: entrada 576 B sha256(subject)+expira64")
print("; +keydesc536 (kind 1=P-256, 2=RSA, 3=P-384). Generado con")
print("; tools/gen_roots.py desde PEMs reales del sistema; huellas abajo.")
print(f"x509_root_cnt: dq {len(entries)}")
print("x509_roots:")
for path, blob, fp in entries:
    print(f"    ; {path} sha256={fp}")
    for i in range(0, len(blob), 16):
        print("    db " + ",".join(f"0x{b:02X}" for b in blob[i:i+16]))
