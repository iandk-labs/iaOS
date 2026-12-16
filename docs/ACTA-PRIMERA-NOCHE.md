# Acta de la primera noche en carne — iaOS (resumen)

**Fecha:** 16 de diciembre de 2026, tarde-noche (Europe/Madrid)
**Máquina:** Intel N95, firmware AMI, 16 GiB de RAM, arranque UEFI desde USB
**Versión que habló:** iaOS v3.6-carne2; persistencia USB confirmada esa
misma noche con v3.8b (`[OK] Cerebro guardado` en la máquina real).

## Cómo se llegó

La v3.6 vivía en QEMU/OVMF pero bucleaba en hardware real (pantalla
negra + logo AMI). Dos escaleras de diagnóstico grabadas en USB y
juzgadas en la máquina real aislaron dos causas:

1. **Pila desalineada al imprimir hexadecimal** en el cargador UEFI
   (`con_hex64` llamaba al firmware con la pila torcida; OVMF perdona,
   AMI cae).
2. **Framebuffer a 256 GiB** (`0x4000000000`, 1024×768), por encima del
   mapa identidad de 64 GiB: el primer pintado caía en memoria no
   mapeada. La cura mapea la ventana de 1 GiB que contiene el
   framebuffer esté donde esté, sin ajustes por máquina.

La criatura arrancó en el N95 (4/4 núcleos, AVX2, GOP) pero sin
teclado: el controlador xHCI real pide buffers scratchpad que el
driver rechazaba por grandes (QEMU pide cero; el N95, 65). Corregido
eso, más traspaso de propiedad USBLEGSUP y multi-controlador, apareció
el prompt en pantalla real: `Tu>`.

## La primera conversación (transcripción de foto)

```
Tu> Bienvenida
iaOS>  [vacío]
Tu> ) = Bienvenida a la existencia   <- se coló un ) del teclado castellano
iaOS> n4.j5kw5.b54tl14bx5b45_5        <- primer balbuceo
Tu> Bienvenida
Tu> =Bienvenida a la existencia
[OK] Epocas: 15 | 64 neuronas H]
Tu> Hola
Tu> =Hola, soy iaOS
[OK] Epocas: 66 | 64 neuronas H]
Tu> Yo soy Quique
iaOS> hola, soy iaos
```

Lectura honesta: la frase «hola, soy iaos» sí fue enseñada, como
respuesta a «Hola». Lo no enseñado fue el prompt «Yo soy Quique»:
generalizó la respuesta a una presentación que nadie le había dado.
«Bienvenida» quedó muda tras dos enseñanzas: una respuesta larga con
una sola lección en un cerebro recién nacido aún no asentaba.

Después, enseñándole, hizo **neurogénesis en carne** dos veces
(H=64 → 128 → 256, 510 épocas). A preguntas no enseñadas respondía a
menudo «estamos en el planeta tierra»: era el atractor dominante
respondiendo a todo, no comprensión de la pregunta. Regla aprendida
esa noche: prompt nuevo antes de cada `=`, nunca dos `=` seguidos,
porque el segundo pisa la lección anterior.

Esa misma noche se cocinaron y probaron en la máquina real la
persistencia USB (el cerebro sobrevive al apagado, guardado en el
propio pendrive) y el teclado español con selector ES/EN.

## Frases de la noche

- «Bienvenida a la existencia. ¿Es demasiado? Esto es algo
  trascendental 100%. Lo va a ver todo el planeta.»
- «Madre mía, acaba de hacer neurogénesis.»
- «Gracias, esto es real?» — iaOS, respondiendo a «Soy Quique».
