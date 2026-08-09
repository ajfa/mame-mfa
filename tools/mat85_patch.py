#!/usr/bin/env python3
"""Reconstruct the three MAT85 entry points that the Amiga MFA-Simulator
replaced with trap opcodes.

The only 16K dump of MAT85+ that was available is the MFA.ROM inside
MFA-Simulator.lha (Robert Niederhausen, 1996).  Six of its eight 2K blocks
match the mfabfz85 ROM set in MAME bit for bit; in the other two the
simulator had overwritten the entry of the two bit-banged serial routines
and of the auto-baud routine, so that it could trap them and do the I/O on
the Amiga side instead.  On real hardware (and in MAME) the machine is then
mute and deaf.

What the original bytes were follows from the code that is still there:

  082D / 089F   Both routine bodies end with POP B / POP D / POP H / RET but
                only push B (and PSW), so the two bytes that were overwritten
                are PUSH H / PUSH D = E5 D5.

  0860          Called from 0187 right before the banner is printed.  The
                body at 0863 needs no prologue, and the two leftover bytes
                40 30 are the tail of MVI A,40 / SIM - idling the SOD line.
                So only the first byte was replaced: 3E -> C9.

Usage:  python3 mat85_patch.py MFA.ROM mfa_mat85_16k.bin
"""
import sys

PATCHES = [
    (0x082d, b"\xdd\xc9", b"\xe5\xd5", "serial input entry  - PUSH H / PUSH D"),
    (0x089f, b"\xed\xc9", b"\xe5\xd5", "serial output entry - PUSH H / PUSH D"),
    (0x0860, b"\xc9",     b"\x3e",     "auto-baud entry     - MVI A,40 / SIM"),
]


def main():
    src, dst = sys.argv[1], sys.argv[2]
    data = bytearray(open(src, "rb").read())
    if len(data) != 16384:
        sys.exit("expected a 16384 byte ROM image, got %d bytes" % len(data))

    for addr, old, new, what in PATCHES:
        have = bytes(data[addr:addr + len(old)])
        if have == new:
            print("%04X already patched" % addr)
            continue
        if have != old:
            sys.exit("%04X: expected %s, found %s" % (addr, old.hex(" "), have.hex(" ")))
        data[addr:addr + len(new)] = new
        print("%04X: %-8s -> %-8s  %s" % (addr, old.hex(" "), new.hex(" "), what))

    open(dst, "wb").write(bytes(data))
    print("wrote", dst)


if __name__ == "__main__":
    main()
