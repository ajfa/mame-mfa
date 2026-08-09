#!/usr/bin/env python3
"""Minimal two-pass 8080/8085 assembler for the BFZ Mini-DOS source.

Supports the directive subset used by 7-7_BFZ-MINI-DOS_1-4.asm:
    .org .equ .byte .word .text .textz
Numbers: $hex, %binary, decimal.  Strings in double quotes.
"""
import re
import sys

R = {'B': 0, 'C': 1, 'D': 2, 'E': 3, 'H': 4, 'L': 5, 'M': 6, 'A': 7}
RP = {'B': 0, 'D': 1, 'H': 2, 'SP': 3}
RP_PSW = {'B': 0, 'D': 1, 'H': 2, 'PSW': 3}

NO_ARG = {
    'NOP': 0x00, 'RLC': 0x07, 'RRC': 0x0F, 'RAL': 0x17, 'RAR': 0x1F,
    'RIM': 0x20, 'DAA': 0x27, 'SIM': 0x30, 'CMA': 0x2F, 'STC': 0x37,
    'CMC': 0x3F, 'HLT': 0x76, 'XCHG': 0xEB, 'XTHL': 0xE3, 'SPHL': 0xF9,
    'PCHL': 0xE9, 'RET': 0xC9, 'EI': 0xFB, 'DI': 0xF3,
    'RNZ': 0xC0, 'RZ': 0xC8, 'RNC': 0xD0, 'RC': 0xD8,
    'RPO': 0xE0, 'RPE': 0xE8, 'RP': 0xF0, 'RM': 0xF8,
}
ARITH_R = {'ADD': 0x80, 'ADC': 0x88, 'SUB': 0x90, 'SBB': 0x98,
           'ANA': 0xA0, 'XRA': 0xA8, 'ORA': 0xB0, 'CMP': 0xB8}
ARITH_I = {'ADI': 0xC6, 'ACI': 0xCE, 'SUI': 0xD6, 'SBI': 0xDE,
           'ANI': 0xE6, 'XRI': 0xEE, 'ORI': 0xF6, 'CPI': 0xFE}
JUMP = {'JMP': 0xC3, 'JNZ': 0xC2, 'JZ': 0xCA, 'JNC': 0xD2, 'JC': 0xDA,
        'JPO': 0xE2, 'JPE': 0xEA, 'JP': 0xF2, 'JM': 0xFA}
CALLS = {'CALL': 0xCD, 'CNZ': 0xC4, 'CZ': 0xCC, 'CNC': 0xD4, 'CC': 0xDC,
         'CPO': 0xE4, 'CPE': 0xEC, 'CP': 0xF4, 'CM': 0xFC}
DIRECT = {'LDA': 0x3A, 'STA': 0x32, 'LHLD': 0x2A, 'SHLD': 0x22}


def strip_comment(line):
    """Remove a ';' comment, honouring double-quoted strings."""
    out, in_str = [], False
    for ch in line:
        if ch == '"':
            in_str = not in_str
        if ch == ';' and not in_str:
            break
        out.append(ch)
    return ''.join(out).rstrip()


def split_operands(text):
    """Split on commas outside of strings."""
    parts, cur, in_str = [], [], False
    for ch in text:
        if ch == '"':
            in_str = not in_str
            cur.append(ch)
        elif ch == ',' and not in_str:
            parts.append(''.join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if ''.join(cur).strip() or parts:
        parts.append(''.join(cur).strip())
    return [p for p in parts if p != '']


class Asm:
    def __init__(self):
        self.sym = {}
        self.pc = 0
        self.out = {}          # address -> byte
        self.errors = []
        self.pass_no = 1

    # ---------------- expressions ----------------
    def value(self, tok, lineno):
        tok = tok.strip()
        if not tok:
            raise ValueError('empty operand')
        # tokenise into numbers/symbols and operators
        toks = re.findall(r'\$[0-9A-Fa-f]+|%[01]+|[0-9]+|[A-Za-z_][A-Za-z0-9_]*|\'.\'|"."|[-+*/()]', tok)
        expr = []
        for t in toks:
            if t in '+-*/()':
                expr.append(t)
            elif t.startswith('$'):
                expr.append(str(int(t[1:], 16)))
            elif t.startswith('%'):
                expr.append(str(int(t[1:], 2)))
            elif t.startswith("'") or t.startswith('"'):
                expr.append(str(ord(t[1])))
            elif t[0].isdigit():
                expr.append(str(int(t, 10)))
            else:
                key = t.upper()
                if key in self.sym:
                    expr.append(str(self.sym[key]))
                elif self.pass_no == 1:
                    expr.append('0')
                else:
                    raise ValueError('undefined symbol %r' % t)
        try:
            return eval(''.join(expr)) & 0xFFFF
        except Exception as e:
            raise ValueError('bad expression %r (%s)' % (tok, e))

    def reg(self, tok):
        t = tok.strip().upper()
        if t not in R:
            raise ValueError('bad register %r' % tok)
        return R[t]

    def emit(self, *bytes_):
        for b in bytes_:
            if self.pass_no == 2:
                self.out[self.pc] = b & 0xFF
            self.pc = (self.pc + 1) & 0xFFFF

    # ---------------- assembly ----------------
    def assemble(self, lines):
        for pass_no in (1, 2):
            self.pass_no = pass_no
            self.pc = 0
            for lineno, raw in enumerate(lines, 1):
                try:
                    self.line(raw, lineno)
                except ValueError as e:
                    if pass_no == 2:
                        self.errors.append('line %d: %s | %s' % (lineno, e, raw.rstrip()))
        return self.out

    def line(self, raw, lineno):
        text = strip_comment(raw.replace('\t', ' '))
        if not text.strip() or text.lstrip().startswith('//'):
            return

        label = None
        if text[0] not in ' \t':
            m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)\s*:?\s*(.*)$', text)
            if not m:
                raise ValueError('cannot parse line')
            label, text = m.group(1), m.group(2)
        text = text.strip()

        parts = text.split(None, 1)
        op = parts[0].upper() if parts else ''
        rest = parts[1].strip() if len(parts) > 1 else ''

        # .equ assigns to the label instead of the current pc
        if op == '.EQU':
            if label is None:
                raise ValueError('.equ without label')
            self.sym[label.upper()] = self.value(rest, lineno)
            return

        if label is not None:
            if self.pass_no == 1:
                if label.upper() in self.sym and self.sym[label.upper()] != self.pc:
                    self.errors.append('line %d: duplicate label %s' % (lineno, label))
                self.sym[label.upper()] = self.pc
        if not op:
            return

        if op == '.ORG':
            self.pc = self.value(rest, lineno)
            return
        if op in ('.BYTE', '.TEXT', '.TEXTZ'):
            for item in split_operands(rest):
                if item.startswith('"'):
                    for ch in item[1:item.rindex('"')]:
                        self.emit(ord(ch))
                else:
                    self.emit(self.value(item, lineno))
            if op == '.TEXTZ':
                self.emit(0)
            return
        if op == '.WORD':
            for item in split_operands(rest):
                v = self.value(item, lineno)
                self.emit(v & 0xFF, (v >> 8) & 0xFF)
            return

        ops = split_operands(rest)

        if op in NO_ARG:
            self.emit(NO_ARG[op])
        elif op == 'MOV':
            self.emit(0x40 | (self.reg(ops[0]) << 3) | self.reg(ops[1]))
        elif op == 'MVI':
            self.emit(0x06 | (self.reg(ops[0]) << 3), self.value(ops[1], lineno) & 0xFF)
        elif op == 'LXI':
            rp = ops[0].strip().upper()
            if rp not in RP:
                raise ValueError('bad register pair %r' % ops[0])
            v = self.value(ops[1], lineno)
            self.emit(0x01 | (RP[rp] << 4), v & 0xFF, (v >> 8) & 0xFF)
        elif op in ('LDAX', 'STAX'):
            rp = ops[0].strip().upper()
            if rp not in ('B', 'D'):
                raise ValueError('bad register pair %r' % ops[0])
            self.emit((0x0A if op == 'LDAX' else 0x02) | (RP[rp] << 4))
        elif op in DIRECT:
            v = self.value(ops[0], lineno)
            self.emit(DIRECT[op], v & 0xFF, (v >> 8) & 0xFF)
        elif op in ARITH_R:
            self.emit(ARITH_R[op] | self.reg(ops[0]))
        elif op in ARITH_I:
            self.emit(ARITH_I[op], self.value(ops[0], lineno) & 0xFF)
        elif op == 'INR':
            self.emit(0x04 | (self.reg(ops[0]) << 3))
        elif op == 'DCR':
            self.emit(0x05 | (self.reg(ops[0]) << 3))
        elif op in ('INX', 'DCX', 'DAD'):
            rp = ops[0].strip().upper()
            if rp not in RP:
                raise ValueError('bad register pair %r' % ops[0])
            base = {'INX': 0x03, 'DCX': 0x0B, 'DAD': 0x09}[op]
            self.emit(base | (RP[rp] << 4))
        elif op in ('PUSH', 'POP'):
            rp = ops[0].strip().upper()
            if rp not in RP_PSW:
                raise ValueError('bad register pair %r' % ops[0])
            self.emit((0xC5 if op == 'PUSH' else 0xC1) | (RP_PSW[rp] << 4))
        elif op in JUMP or op in CALLS:
            code = JUMP.get(op, CALLS.get(op))
            v = self.value(ops[0], lineno)
            self.emit(code, v & 0xFF, (v >> 8) & 0xFF)
        elif op in ('IN', 'OUT'):
            self.emit(0xDB if op == 'IN' else 0xD3, self.value(ops[0], lineno) & 0xFF)
        elif op == 'RST':
            self.emit(0xC7 | ((self.value(ops[0], lineno) & 7) << 3))
        else:
            raise ValueError('unknown mnemonic %r' % op)


def main():
    src, binout = sys.argv[1], sys.argv[2]
    base = int(sys.argv[3], 0) if len(sys.argv) > 3 else None
    size = int(sys.argv[4], 0) if len(sys.argv) > 4 else None

    lines = open(src, encoding='utf-8', errors='replace').read().splitlines()
    a = Asm()
    a.assemble(lines)

    if a.errors:
        for e in a.errors[:40]:
            print('ERROR', e, file=sys.stderr)
        print('%d error(s)' % len(a.errors), file=sys.stderr)
        sys.exit(1)

    lo, hi = min(a.out), max(a.out)
    if base is None:
        base = lo
    if size is None:
        size = hi - base + 1
    print('assembled %04X-%04X (%d bytes), output %04X +%d' % (lo, hi, hi - lo + 1, base, size))

    data = bytearray([0xFF] * size)
    for addr, b in a.out.items():
        if base <= addr < base + size:
            data[addr - base] = b
        else:
            print('warning: byte at %04X outside output range' % addr, file=sys.stderr)
    open(binout, 'wb').write(data)
    print('wrote', binout)


if __name__ == '__main__':
    main()
