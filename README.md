# MAME driver for the MFA Mikrocomputer disk systems

A MAME driver that runs the two disk operating systems of the **MFA**
(*Mikrocomputer für Ausbildung*) — the modular 8085 training computer built by
the Berufsförderungszentrum Essen and widely used in German vocational
training in the 1980s.

Both systems boot and are fully interactive:

* **CP/M 2.2** — the open source package for the MFA by Mike Douglas and
  Robert Flossmann (720K disks)
* **BFZ Mini-DOS 1.4** — the original 1985 disk extension of the MAT85+
  monitor (320K disks)

```
MFAMON ver 1.4                      BFZ-MONITOR VERSION 1.8
*B                                  KMD > F
64K CP/M 2.2 v1.0                   BFZ-MINI-DOS V1.4
MFA 720K Disks                      (C) 1985 BY BFZ, ESSEN, W. GERMANY
A>STAT                              MENUE: DIRECTORY ERASE FORMAT LOAD SAVE QUIT
A: R/W, Space: 612k
                                    --- NAME ---  TYP  START  STOP  BLOECKE
                                    TESTFILE      MAT   8000  80FF     1
```

Verified end to end: CP/M boots from the floppy and answers `DIR` and `STAT`;
Mini-DOS reads its directory, formats a disk (all 40 tracks, written and
verified, persisted to the image file) and saves a file that is still listed
after a restart.

## Why a new driver

MAME already has `src/mame/skeleton/mfabfz.cpp`, but that is the plain
cassette machine: ROM fixed at 0000-7FFF, no RAM at address 0 and no floppy
controller — neither disk operating system can run on it. This driver adds
the floppy module and the two disk configurations as `mfacpm` and `mfamdos`.

## The hardware

Taken from the deramp CP/M sources (`BOOT.ASM`, `BIOS.ASM`, `MFAMON.ASM`) and
from the Mini-DOS source, which agree on every detail.

Common — the WD1793 floppy card:

| port | function |
|---|---|
| `0C0h` | command / status |
| `0C1h` | track |
| `0C2h` | sector |
| `0C3h` | data |
| `0C4h` | drive select: d0 drive A, d1 drive B, d2 density (0 = double), d3 side |
| `0C8h` | **wait port** — a write stalls the CPU until the 1793 raises DRQ or finishes the command (INTRQ) |

INTRQ of the 1793 is wired to the 8085's RST5.5 input. The wait port is the
characteristic part: the card holds the CPU in wait states instead of using
DMA or polling. In the driver it is modelled with `spin_until_trigger()`,
released from both the DRQ and the INTRQ callbacks.

`mfacpm` — the CP/M configuration:

* 8085 CPU card, 4 MHz crystal (2 MHz CPU clock)
* 64K RAM card with a bankable 2K boot EPROM at address 0; the EPROM is
  switched out by **reading address 0FF00h**
* 8251 serial cards at `0A0h` (console, 9600 8N1), `090h` and `0F0h`
* 8255 printer card at `0E0h`
* 720K disks: 80 tracks, 9 sectors of 512 bytes, 2 sides

`mfamdos` — MAT85+ with the Mini-DOS extension:

* MAT85+ 16K EPROM at 0000-3FFF, Mini-DOS 1.4 at 4000-4FFF. MAT85, the PLC
  package and BASIC each test for a `JMP` at 4000h/4003h/4006h to find the
  extension.
* 32K RAM card at 8000-FFFF
* console bit-banged over the 8085 SID/SOD pins, 7N2
* 320K disks: 40 tracks, 8 sectors of 512 bytes, 2 sides

## Building

```bash
git clone --depth 1 https://github.com/mamedev/mame.git
cp src/mfacpm.cpp mame/src/mame/skeleton/
# register the two systems in the driver list
sed -i 's|@source:skeleton/mfabfz.cpp|@source:skeleton/mfacpm.cpp\nmfacpm\nmfamdos\n\n&|' \
    mame/src/mame/mame.lst
cd mame
make SUBTARGET=mfa SOURCES=src/mame/skeleton/mfacpm.cpp NOWERROR=1 -j4
```

`luaengine.cpp` needs about 4 GB on its own, so keep the job count modest on a
machine with little RAM.

## ROMs and disk images

Not included here — get them from the original sources:

* **CP/M** — <http://deramp.com/downloads/mfa_computer/>: `MFAMON.BIN` (the 2K
  boot monitor, pad it to 2048 bytes as `mfamon14.bin`) and `MCPM720.DD`
  (the 720K disk image; rename to `.img` so MAME identifies it as a raw PC
  format image). The BIOS, boot loader and monitor sources are there too.
* **MAT85+** — the 16K monitor. See the note below.
* **Mini-DOS 1.4** — no binary has been published; the commented source is on
  <https://www.mfa-8085.de/mfa-software/mfa-7-7-bfz-mini-dos/>. Assemble it
  with the included assembler:

  ```bash
  python3 tools/asm8085.py 7-7_BFZ-MINI-DOS_1-4.asm minidos14.bin 0x4000 0x1000
  ```

  It lands at 4000-4FEB, exactly inside the original 4K EPROM.
  `tools/asm8085.py` is a small two-pass 8080/8085 assembler that understands
  the `.org/.equ/.byte/.word/.text/.textz` directives that source uses.

Running, once the images are in place:

```bash
./mfa mfacpm  -rompath ./roms -flop1 mcpm720.img    # then press B
./mfa mfamdos -rompath ./roms -flop1 mfados.img -fdc:0 525dd
```

`scripts/run-cpm.sh` and `scripts/run-minidos.sh` wrap that up: one script per
system, each with a `--check` mode that boots the machine headless, drives it
through the Lua capture scripts and greps the console for the expected output.
They expect `bin/mfa`, `roms/` and `disks/` next to them.

## Notes for anyone picking this up

**MAME's 8085 divides its clock by two.** `i8085a_cpu_device` expects the
*crystal* frequency, not the CPU clock — `execute_clocks_to_cycles()` halves
it. Configuring the MFA as `4_MHz_XTAL / 2` runs the machine at 1 MHz, the
sector transfer loop then takes 43 µs per byte against the 32 µs the drive
needs to deliver the next one, and the 1793 aborts with *Lost Data* after four
bytes. The correct value is `4_MHz_XTAL`. (`mfabfz.cpp` upstream has the same
mistake, but it is flagged `MACHINE_NOT_WORKING` so nothing depends on it.)

**MAT85 has no baud rate generator — press SPACE after reset.** It measures
the terminal speed from the first character it receives, and the routine
counts six bit times, which is exactly the low period of a `SPACE`: the start
bit plus five zero data bits, LSB first. Any other character produces a wrong
constant and everything typed afterwards arrives corrupted. Until that SPACE
arrives the monitor prints *nothing at all* — the screen just sits there with
a cursor. `scripts/minidos-auto.lua` sends it (and the `F` that enters the
DOS) so nothing has to be typed by hand. Inside Mini-DOS every menu letter has
to be terminated with `<CR>` — `GETCHR` reads the letter, echoes it and then
loops until it sees a carriage return.

**The MAT85 console frame is 7 data bits, not 8.** Decoded off the SOD pin:
start bit, seven data bits LSB first, then stop bits, 422 µs per bit at the
2400 baud the terminal uses. Configure the terminal for 8 data bits and every
character arrives with bit 7 set — `0x8D` instead of `0x0D` — which the
terminal does not draw: a black screen with a cursor, even though the guest is
running perfectly. That failure is invisible to a Lua tap that reads the
character out of the CPU, which is why the `--check` modes also assert on how
many pixels are lit on the terminal's own screen.

**The only available MAT85+ dump needs repairing.** The 16K `MFA.ROM` inside
`MFA-Simulator.lha` (Robert Niederhausen's Amiga simulator, 1996, on Aminet)
matches the `mfabfz85` ROM set in MAME bit for bit in six of its eight 2K
blocks. In the other two the simulator had replaced three entry points with
trap opcodes so that it could do the I/O on the host side; on real hardware
the machine is then mute and deaf. `tools/mat85_patch.py` reconstructs them:

| address | in the simulator ROM | original |
|---|---|---|
| `082D` | `DD C9` | `E5 D5` — serial input entry, `PUSH H / PUSH D` |
| `089F` | `ED C9` | `E5 D5` — serial output entry, `PUSH H / PUSH D` |
| `0860` | `C9` | `3E` — auto-baud entry, `MVI A,40 / SIM` |

The first two follow from the stack balance: both routine bodies end with
`POP B / POP D / POP H / RET` while only pushing `B` (and `PSW`). The third
follows from the leftover bytes `40 30` sitting behind the `RET`. If the
genuine dump ever surfaces (`mat85_1_1of8.bin` CRC `73b588ea` and
`mat85_2_2of8.bin` CRC `c97acc82`) it should be used instead.

**Capturing the console in automated tests.** `scripts/cap.lua` taps I/O
writes to `0A0h` for `mfacpm`. `mfamdos` has no console port at all — the
console is bit-banged over SID/SOD — so `scripts/mdoscap.lua` puts a read tap
on the *opcode fetch* at `089F`, the MAT85 character output routine, and reads
the character out of register `A`. Keep taps and frame notifiers in Lua
globals: if they are garbage collected MAME unsubscribes them without a word.

## Credits

* CP/M 2.2 for the MFA, the MFAMON monitor, BIOS and utilities:
  Mike Douglas and Robert Flossmann — <http://deramp.com/downloads/mfa_computer/>
* MAT85, MAT85+ and BFZ Mini-DOS: Berufsförderungszentrum Essen, 1985.
  Documentation and the commented Mini-DOS source: Thilo Buhl,
  <https://www.mfa-8085.de/>
* MFA-Simulator for the Amiga (source of the MAT85+ dump):
  Robert Niederhausen, 1996
* MAME: MAMEdev

## Where to look

Two practical notes on the software for this machine, both of which cost time to
find out.

The MAT85 monitor ROM has a genuine dump in circulation, split across eight
files (`mat85_1_1of8.bin` and friends); the driver's ROM definitions name them.

**Mini-DOS 1.4 has no public binary at all.** It exists as assembler source, and
the way to a working system is to assemble it. That is why the build here runs an
assembler rather than loading an image.

## Licence

The driver and the tools in this repository are BSD-3-Clause, the same licence
MAME uses. See [LICENSE](LICENSE).

## AI assistance

Written with the help of Claude (Anthropic).
