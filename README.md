# iaOS — IA bare-metal / bare-metal AI
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25308487.svg)](https://doi.org/10.5281/zenodo.25308487)

**[Español](#español) · [English](#english)**

---

## Español

iaOS es una IA que corre directamente sobre el silicio x86-64: sin
Windows, macOS ni Linux debajo. Todo el sistema —arranque UEFI y legacy,
consola GOP/VGA, SMP, teclado y almacenamiento USB xHCI, red e1000,
red neuronal, aprendizaje, neurogénesis y mutación estructural— está
escrito en ensamblador NASM (~10.000 líneas), con un pequeño script
Python para construir la imagen ESP.

No es un modelo de lenguaje general ni un Transformer. Es una criatura
pequeña y honesta: aprende diálogos que se le enseñan, generaliza ante
palabras añadidas y errores cercanos, hace crecer su cerebro cuando lo
aprendido no cabe y, en reposo, genera mutaciones de su propia
topología que solo se incorporan si pasan un tribunal doble
(**desecho <> incorporo**), guardando memoria negativa de lo que falla.

### En carne

El 16 de diciembre de 2026 iaOS arrancó y conversó en hardware real:
Intel N95, firmware AMI, 16 GiB de RAM, arranque UEFI desde USB,
4/4 núcleos, teclado USB xHCI y persistencia del cerebro en el propio
pendrive (`/save` confirmado en la máquina real). El acta resumida de
esa primera noche está en [`docs/ACTA-PRIMERA-NOCHE.md`](docs/ACTA-PRIMERA-NOCHE.md).

### Qué lleva dentro

- Imagen híbrida de 16 MiB: **UEFI** (`BOOTX64.EFI` en NASM puro,
  consola GOP) y **legacy BIOS** (MBR + VGA texto), mismo kernel y
  mismo cerebro en ambos mundos.
- **Red neuronal entera** con neurogénesis (Twin-Split Net2Wider),
  replay entrelazado y consolidación en reposo acotada.
- **Atención Hopfield–Tanimoto + sparsemax** sobre palabras, sin
  gradiente de atención; skip-bigramas y limpieza de typos.
- **Mutación estructural con tribunal** (`kernel/mutacion.asm`):
  snapshot/respawn exacto, doble criterio (no bajar la generación
  exacta del replay y mejorar estrictamente el fitness) y memoria
  negativa heredada y persistida.
- **SMP**: descubrimiento ACPI MADT, arranque de APs INIT-SIPI-SIPI,
  paralelización de las capas de la red.
- **xHCI por polling**: teclado HID boot y USB Mass Storage BOT;
  `/save`/`/load` persisten el cerebro en la partición tipo `0xDA`
  del pendrive de arranque, con guarda de firma: sin partición iaOS
  bloquea y no toca el disco interno.
- **Teclado ES/EN** (`/kbd es`, `/kbd en`), elección persistida.
- **Red e1000 por polling** con ARP/IPv4/ICMP/UDP/DHCP/DNS en
  ensamblador: `/net`, `/ping`, `/dns`.

### Compilar

Requiere NASM, Python 3 y (para probar) QEMU con OVMF:

```sh
make clean && make     # stage1, kernel, BOOTX64.EFI, iaos.img (16 MiB)
make run               # legacy BIOS en QEMU
make run-uefi          # UEFI/OVMF en QEMU
make run-net           # legacy + e1000 + red de usuario de QEMU
```

### Grabar en USB y arrancar en hardware real

> ⚠️ Grabar la imagen **borra el pendrive entero**. Usa uno dedicado.

- **Windows:** Rufus, selecciona `iaos.img` y graba en **modo DD**
  (no ISO).
- **Linux/macOS:** `sudo dd if=iaos.img of=/dev/sdX bs=4M status=progress`
  sustituyendo `/dev/sdX` por tu pendrive (compruébalo dos veces).
- Desactiva **Secure Boot** en el firmware (el EFI no está firmado),
  arranca desde la entrada UEFI del USB y pulsa ENTER.
- Si Windows pide formatear el pendrive tras grabarlo, di **no**:
  es la señal de que la grabación es correcta.

Enseñar: pregunta primero y luego `= respuesta`.

```
Tu> hola
Tu> = hola, soy iaos
Tu> hola
iaOS> hola, soy iaos
```

Regla de oro: prompt nuevo antes de cada `=`, nunca dos `=` seguidos.
Comandos: `/save`, `/load`, `/reset`, `/grow`, `/mut`, `/mst`,
`/kbd es|en`, `/net`, `/ping [ip]`, `/dns <nombre>`, `/quit`.

### Límites honestos

- Verificado en QEMU/OVMF y en **una** máquina real (Intel N95, AMI).
  Otro hardware puede fallar: Secure Boot no soportado, ESP MBR/FAT16
  de 14 MiB (algunos firmwares exigen GPT/FAT32), sin hubs USB
  (solo puertos raíz, mismo controlador que el teclado, LUN 0,
  bloques de 512 B, persistencia máx. 1 MiB en la imagen actual).
- Red solo con **e1000 8086:100E** (la de QEMU); la NIC del N95 no
  se detecta. Sin TCP/HTTP todavía. DNS: query verificada, respuesta
  no verificada de extremo a extremo en el entorno de prueba.
- Input pequeño: línea de 59 caracteres, respuesta de 48, replay de
  32 diálogos, `MAX_H = 1024`. Teclado ES sin teclas muertas:
  acentos no componen, ñ entra como n.
- Memoriza diálogos y generaliza cerca de lo enseñado; frases largas
  y parecidas seguidas se pisan. No comprende como un humano y no
  pretende hacerlo: es un organismo mínimo que aprende en el silicio.

### Licencia

AGPL-3.0. Ver [`LICENSE`](LICENSE). Quien lo use o lo modifique,
que comparta el código.

---

## English

iaOS is an AI that runs directly on x86-64 silicon: no Windows, macOS
or Linux underneath. The whole system —UEFI and legacy boot, GOP/VGA
console, SMP, xHCI USB keyboard and storage, e1000 networking, neural
net, learning, neurogenesis and structural mutation— is written in
NASM assembly (~10,000 lines), plus a small Python script that builds
the ESP image.

It is not a general language model and not a Transformer. It is a small,
honest creature: it learns dialogues it is taught, generalizes to added
words and near typos, grows its brain when what it learned no longer
fits, and while idle generates mutations of its own topology that are
only incorporated if they pass a double tribunal
(**discard <> incorporate**), keeping negative memory of what fails.

### On real hardware ("en carne")

On 16 December 2026 iaOS booted and conversed on real hardware: Intel
N95, AMI firmware, 16 GiB RAM, UEFI boot from USB, 4/4 cores, xHCI USB
keyboard, and brain persistence on the boot stick itself (`/save`
confirmed on the real machine). A summary of that first night is in
[`docs/ACTA-PRIMERA-NOCHE.md`](docs/ACTA-PRIMERA-NOCHE.md) (Spanish).

### What's inside

- 16 MiB hybrid image: **UEFI** (`BOOTX64.EFI` in pure NASM, GOP
  console) and **legacy BIOS** (MBR + VGA text), same kernel and same
  brain in both worlds.
- **Integer neural net** with neurogenesis (Twin-Split Net2Wider),
  interleaved replay and bounded idle consolidation.
- **Hopfield–Tanimoto attention + sparsemax** over words, no attention
  gradient; skip-bigrams and typo cleanup.
- **Structural mutation with tribunal** (`kernel/mutacion.asm`): exact
  snapshot/respawn, double criterion (exact replay generation must not
  drop and fitness must strictly improve), inherited negative memory.
- **SMP**: ACPI MADT discovery, INIT-SIPI-SIPI AP startup, parallel
  network layers.
- **Polling xHCI**: HID boot keyboard and USB Mass Storage BOT;
  `/save`/`/load` persist the brain on the boot stick's type-`0xDA`
  partition, signature-guarded: without an iaOS partition it blocks
  and never touches the internal disk.
- **ES/EN keyboard** (`/kbd es`, `/kbd en`), choice persisted.
- **Polling e1000 networking** with ARP/IPv4/ICMP/UDP/DHCP/DNS in
  assembly: `/net`, `/ping`, `/dns`.

### Build

Requires NASM, Python 3 and (to test) QEMU with OVMF:

```sh
make clean && make     # stage1, kernel, BOOTX64.EFI, iaos.img (16 MiB)
make run               # legacy BIOS in QEMU
make run-uefi          # UEFI/OVMF in QEMU
make run-net           # legacy + e1000 + QEMU user networking
```

### Flash to USB and boot on real hardware

> ⚠️ Flashing **erases the whole stick**. Use a dedicated one.

- **Windows:** Rufus, select `iaos.img`, write in **DD mode** (not ISO).
- **Linux/macOS:** `sudo dd if=iaos.img of=/dev/sdX bs=4M status=progress`
  with `/dev/sdX` replaced by your stick (check twice).
- Disable **Secure Boot** (the EFI binary is unsigned), boot the USB's
  UEFI entry, press ENTER.
- If Windows asks to format the stick after flashing, say **no**:
  that prompt means the flash is correct.

Teach it: ask first, then `= answer`. Golden rule: a new prompt before
every `=`, never two `=` in a row. Commands: `/save`, `/load`,
`/reset`, `/grow`, `/mut`, `/mst`, `/kbd es|en`, `/net`, `/ping [ip]`,
`/dns <name>`, `/quit`.

### Honest limits

- Verified in QEMU/OVMF and on **one** real machine (Intel N95, AMI).
  Other hardware may fail: no Secure Boot, 14 MiB MBR/FAT16 ESP (some
  firmware wants GPT/FAT32), no USB hubs (root ports only, same
  controller as the keyboard, LUN 0, 512 B blocks, 1 MiB persistence
  cap in the current image).
- Networking only on **e1000 8086:100E** (QEMU's); the N95's NIC is
  not detected. No TCP/HTTP yet. DNS query verified; response parsing
  not verified end-to-end in the test environment.
- Small input: 59-char line, 48-char replies, 32-dialogue replay,
  `MAX_H = 1024`. Spanish layout without dead keys: accents don't
  compose, ñ folds to n.
- It memorizes dialogues and generalizes near what it was taught; long
  similar phrases in a row overwrite each other. It does not understand
  like a human and does not claim to: it is a minimal organism learning
  on the silicon.

### License

AGPL-3.0. See [`LICENSE`](LICENSE).
