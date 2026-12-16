#!/usr/bin/env python3
# v3.8: teclado ES (defecto) / EN en HID xHCI y PS/2.
# UEFI USB-only: ensenar con = de Shift+0, n~ (tecla ; US), AltGr+2=@,
# /kbd en con / de Shift+7, ensenar EN con tecla =, /save con tecla /,
# reinicio -> /load (Shift+7, defecto ES) -> layout EN restaurado (/kbd
# con tecla /) y chat 3/3. Legacy: PS/2 ES->EN + save/load ATA.
import os, re, shutil, socket, subprocess, sys, time
from pathlib import Path
ROOT = Path(__file__).resolve().parent
WORK = ROOT / "iaos-work.img"; MONITOR = ROOT / "qemu-monitor.sock"
VARS = ROOT / "OVMF_VARS-work.fd"
KEYMAP = {' ': 'spc', '=': 'equal', '/': 'slash', '.': 'dot', '-': 'minus'}

def ppm_to_png(ppm):
    from PIL import Image
    png = ppm.with_suffix(".png"); Image.open(ppm).save(png); ppm.unlink(missing_ok=True)
    print(f"captura: {png.name}")

def boot(tag, actions, uefi=False, extra=None, fresh=True):
    if fresh: shutil.copyfile(ROOT / "iaos.img", WORK)
    MONITOR.unlink(missing_ok=True)
    log = ROOT / f"qemu-{tag}.log"
    args = ["qemu-system-x86_64","-m","512M","-smp","4","-cpu","max",
            "-display","none","-monitor",f"unix:{MONITOR},server,nowait",
            "-no-reboot","-d","int,cpu_reset","-D",str(log)]
    if extra: args += extra
    if uefi:
        shutil.copyfile("/usr/share/OVMF/OVMF_VARS_4M.fd", VARS)
        args += ["-drive","if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd",
                 "-drive",f"if=pflash,format=raw,file={VARS}"]
    print(" ".join(args))
    proc = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(100):
            if MONITOR.exists() or proc.poll() is not None: break
            time.sleep(0.05)
        time.sleep(11 if uefi else 4)
        if proc.poll() is not None:
            print(f"QEMU SALIO rc={proc.returncode}"); return
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.connect(str(MONITOR)); sock.settimeout(3)
            try: sock.recv(65536)
            except socket.timeout: pass
            def cmd(text, delay=0.2):
                sock.sendall((text+"\n").encode()); time.sleep(delay)
            def sendkeys(keys, wait=1.5):
                for k in keys: cmd(f"sendkey {k} 250", 0.55)
                cmd("sendkey ret 250", wait)
            def type_line(text, wait=1.5):
                sendkeys([KEYMAP.get(ch, ch) for ch in text], wait)
            for kind, arg in actions:
                if proc.poll() is not None:
                    print(f"QEMU SALIO en {kind} {arg} rc={proc.returncode}"); break
                if kind == "shot":
                    ppm = ROOT/arg; cmd(f"screendump {ppm}", 0.7)
                    if ppm.exists(): ppm_to_png(ppm)
                    else: print(f"sin captura {arg}")
                elif kind == "key": cmd(f"sendkey {arg} 120", 1.2)
                elif kind == "type": type_line(arg)
                elif kind == "teach": type_line(arg, wait=3.5)
                elif kind == "keys": sendkeys(arg)
                elif kind == "teachkeys": sendkeys(arg, wait=3.5)
                elif kind == "wait": time.sleep(arg)
            if proc.poll() is None: cmd("quit", 0.3)
        proc.wait(timeout=5); print(f"QEMU fin rc={proc.returncode}")
    finally:
        if proc.poll() is None: proc.kill(); proc.wait(timeout=5)
    if log.exists():
        txt = log.read_text(errors="replace")
        exc = [l for l in txt.splitlines() if re.search(r'\bv=(0[0-9a-f]|1[0-9a-f])\b', l) and 'check_exception' in l]
        print(f"log {log.name}: {len(txt.splitlines())} lineas, check_exception: {len(exc)}")
        for l in exc[:20]: print("  ", l.strip())
        if "Triple fault" in txt: print("  TRIPLE FAULT")

def teach_es(resp):   # "= resp" con = de Shift+0 (ES)
    return ("teachkeys", ["shift-0", "spc"] + [KEYMAP.get(c, c) for c in resp])
def cmd_es(text):     # "/text" con / de Shift+7 (ES)
    return ("keys", ["shift-7"] + [KEYMAP.get(c, c) for c in text])

def persist_info():
    d = WORK.read_bytes(); off = 2048*512
    print("persist magic:", d[off:off+8],
          "arena_used:", int.from_bytes(d[off+0x30:off+0x38], 'little'),
          "kbd byte +0xAB0:", d[off+0xAB0:off+0xAB1])

if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "usb"
    if mode == "usb":
        X = ["-machine","pc,i8042=off","-device","qemu-xhci","-device","usb-kbd",
             "-drive",f"if=none,id=pendrive,format=raw,file={WORK}",
             "-device","usb-storage,drive=pendrive,removable=on"]
        acts = [("shot","pantalla-v38b-arranque.ppm"),("key","ret"),("wait",1),
                ("type","hola"), teach_es("hola quique"),
                ("type","adios"), teach_es("adios quique"),
                ("type","gracias"), teach_es("de nada"),
                ("type","hola"), teach_es("hola quique"),
                ("type","hola"),("type","adios"),("type","gracias"),
                # nino con la tecla n~ (semicolon US -> n plegado)
                ("keys",["n","i","semicolon","o"]), teach_es("bien"),
                ("keys",["n","i","semicolon","o"]),
                # AltGr+2 = @
                ("keys",["a","alt_r-2","b"]),
                ("shot","pantalla-v38b-es.ppm"),
                cmd_es("kbd en"),
                ("type","sol"),("teach","= sale"),("wait",6),("type","sol"),
                ("type","/save"),("wait",4),
                ("shot","pantalla-v38b-save.ppm")]
        boot("usb1", acts, uefi=True, extra=X, fresh=True)
        persist_info()
        acts2 = [("wait",4),("key","ret"),("wait",2),("key","ret"),("wait",2),
                 ("shot","pantalla-v38b-preload.ppm"),cmd_es("load"),("wait",4),("shot","pantalla-v38b-postload.ppm"),
                 ("type","hola"),("type","adios"),("type","gracias"),
                 ("type","/kbd"),   # / de tecla US: solo funciona si EN restaurado
                 ("shot","pantalla-v38b-load.ppm")]
        boot("usb2", acts2, uefi=True, extra=X, fresh=False)
        persist_info()
    elif mode == "legacy":
        X = ["-drive", f"format=raw,file={WORK}"]
        acts = [("key","ret"),("wait",1),
                ("type","hola"), teach_es("hola quique"), ("type","hola"),
                ("keys",["n","i","semicolon","o"]),
                cmd_es("kbd en"),
                ("type","/kbd"),
                ("type","/save"),("wait",4),("type","/load"),("wait",2),
                ("type","hola"),
                ("shot","pantalla-v38b-legacy.ppm")]
        boot("legacy", acts, extra=X, fresh=True)
        persist_info()
