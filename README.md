# iaOS v8.0-rc3
[![DOI](https://img.shields.io/badge/DOI-10.5281%2Fzenodo.25308486-blue.svg)](https://doi.org/10.5281/zenodo.25308486)

iaOS is a bare-metal artificial intelligence for x86-64, written in
assembly. It is the operating system: there is no Windows, Linux or
macOS underneath. It boots from a USB stick, talks through its own
console, learns from what it is taught and from what it reads, mutates
under a tribunal that keeps only what does not regress, and persists
its brain on the stick.

![iaOS booting on an Intel N95](docs/images/iaos-n95-boot.jpg)

*Booting on real hardware: Intel N95, UEFI-GOP, SMP 4/4, USB mass
storage and network detected.*

## What it does

- **Boots on real hardware.** Legacy BIOS and UEFI boot paths, SMP
  across all cores, USB xHCI keyboard and mass storage, and a data
  partition (`IAOSDATOS`, FAT16) that Windows can read and write, so
  text corpora can be dropped in from another machine.
- **Learns by being taught.** Type a prompt, then `=` and the answer.
  It also ingests `.txt` corpora from the data partition with
  `/corpus`, keeping a dialogue only if it does not break what it
  already knows.
- **Goes out to read.** Its own network stack (DHCP, DNS, TCP, HTTP)
  and its own TLS 1.3 implementation in assembly: X25519, AES-128-GCM,
  SHA-256/384, HKDF, and real X.509 chain verification (ECDSA P-256
  and P-384, RSA PKCS#1 and PSS) against a minimal built-in root
  store. It has verified Wikipedia's real certificate chain on
  hardware and learned from the article it fetched. The source it
  searches is chosen with `/fuente`; none is hardcoded by default.
  When left alone with a source chosen, it keeps growing on its own:
  after about three minutes of silence it reads again, with no cap
  on how many times per boot.
- **Remembers associatively.** An LSH/SimHash64 episodic memory of
  32,768 episodes recalls answers despite typos and rephrasing,
  without searching again, and persists on the stick across reboots.
  Replies can run to 511 characters. Short follow-ups are answered
  in context: a brief "and then?" is retried composed with the
  previous turns instead of being treated as a new question.
- **Composes answers.** When no single memory covers a question, it
  combines up to three episodes that together cover the concepts
  asked about, under a hard coverage gate: a partial cover is
  rejected cleanly rather than padded with noise.
- **Improves itself.** A bandit scheduler learns which mutation
  tools actually pay off on this brain: the legacy structural tools
  and macro-mutations (batch pruning of both weight matrices with a
  thermostat, group scaling, micro-perturbation). It mines its own
  hard examples incrementally, screens candidates against exact
  anchor dialogues, and every candidate still faces the same
  tribunal: incorporated only if exact recall and fitness do not
  regress and it wins on speed or size. Failures are kept in
  negative memory so they are not retried blindly.
- **Judges its own body.** INT8 AVX2 inference, skip-zero blocks,
  cache warming and the SMP dispatch threshold are adopted or
  rejected per session by measurement on the machine it is running
  on, using real telemetry: CPU caches, invariant TSC, and on Intel
  parts the DTS temperature sensor and APERF/MPERF performance
  counters. When the CPU runs hot, idle mutation cycles are throttled
  instead of blocking the user. If a candidate does not win, it is
  rejected, and the report says so.

![iaOS answering, and its Tier 2 and Tier 3 reports, on an Intel N95](docs/images/iaos-n95-tier2-tier3.jpg)

*On the N95: a learned answer about inference, `/tier2` and `/tier3`
reports (82 °C, perf 143%, exact recall 7/7), and `/mst` showing 768
mutation attempts, 208 incorporated, 560 rejected.*

## Talking to it

Plain text is conversation. A line starting with `=` teaches the
answer to the previous prompt. `/help` lists the commands, among
them:

```
/help /save /load /reset /salir /apagar
/mut /mst /grow /tier2 /tier3 /kbd
/ls /cat <file> /corpus <file>
/net [diag] /ping <host> /dns <host> /tlsdiag
/web <url> /webs <url> /webcorpus <url> /webscorpus <url>
/busca <query> /crece [topic] /guardia
/fuente [wiki|diccionario|libros|textos|citas|universidad|ddg|api <url>|<url>|ninguna]
```

`/tier2` reports episodic memory, INT8 adoption, cycles, exact recall
and fitness. `/tier3` reports the machine senses, the tribunal's
verdicts, composition coverage and the self-improvement bandit.
`/mst` reports mutation attempts, incorporations and rejections.
`/save` persists the brain; eating and idle growth do not save by
themselves. `/fuente ninguna` leaves it with keyboard input only: no
searching, no idle growth.

## Building and running

Requirements: NASM, Python 3, and QEMU for emulation.

```
make            # builds iaos.img (112 MiB)
make run-net    # QEMU, 4 cores, e1000 networking
make run-uefi   # QEMU with OVMF
```

Flashing `iaos.img` to a USB stick erases the whole stick, including
any brain and the `IAOSDATOS` partition already on it. Rescue the
brain first if it matters. The brain format is IAOSV70.

## Limits

- TLS 1.3 only: no TLS 1.2, HelloRetryRequest or KeyUpdate, no
  cookies, no gzip. The root store is minimal (8 roots); other sites
  fail closed.
- No serious TCP retransmission; a silent DNS or RST can leave it
  waiting a minute or more.
- Search engines that answer with a CAPTCHA return no data; learning
  sources with real content are the intended food.
- Temperature and performance senses need Intel DTS/APERF; without
  them they report `na`, never an invented number.
- Composition scans the 512 newest episodes and matches exact folded
  words; synonyms do not match.
- The self-improvement bandit's statistics live in RAM and restart
  each boot.

## License

AGPL-3.0-or-later. Copyright (C) 2026 iandk-labs.
