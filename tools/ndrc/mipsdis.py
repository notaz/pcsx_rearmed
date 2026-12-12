# minimal R3000A disassembler + savestate RAM reader, for the other scripts
import gzip, struct

RAM_OFS = 32 + 4 + 1 + 128*96*3  # psx RAM in a pcsx savestate

def ram_of(path):
    try:
        d = gzip.open(path).read(RAM_OFS + 0x200000)
    except Exception:
        d = open(path, 'rb').read()
        d = d[d.find(b'STv4 PCSX'):]
    return d[RAM_OFS:RAM_OFS + 0x200000]

def w(ram, a):
    return struct.unpack_from('<I', ram, a & 0x1ffffc)[0]

def op(x): return x >> 26
def rs(x): return (x >> 21) & 31
def rt(x): return (x >> 16) & 31
def rd(x): return (x >> 11) & 31
def sa(x): return (x >> 6) & 31
def fn(x): return x & 0x3f
def imm(x): return x & 0xffff
def simm(x): v = x & 0xffff; return v - 0x10000 if v & 0x8000 else v

R = ['zero', 'at', 'v0', 'v1', 'a0', 'a1', 'a2', 'a3', 't0', 't1', 't2', 't3', 't4', 't5', 't6', 't7',
     's0', 's1', 's2', 's3', 's4', 's5', 's6', 's7', 't8', 't9', 'k0', 'k1', 'gp', 'sp', 'fp', 'ra']

SPECIAL = {0x00: 'sll', 0x02: 'srl', 0x03: 'sra', 0x04: 'sllv', 0x06: 'srlv', 0x07: 'srav',
           0x08: 'jr', 0x09: 'jalr', 0x0c: 'syscall', 0x0d: 'break',
           0x10: 'mfhi', 0x11: 'mthi', 0x12: 'mflo', 0x13: 'mtlo',
           0x18: 'mult', 0x19: 'multu', 0x1a: 'div', 0x1b: 'divu',
           0x20: 'add', 0x21: 'addu', 0x22: 'sub', 0x23: 'subu', 0x24: 'and', 0x25: 'or',
           0x26: 'xor', 0x27: 'nor', 0x2a: 'slt', 0x2b: 'sltu'}
IMMOPS = {0x08: 'addi', 0x09: 'addiu', 0x0a: 'slti', 0x0b: 'sltiu', 0x0c: 'andi', 0x0d: 'ori',
          0x0e: 'xori'}
MEMOPS = {0x20: 'lb', 0x21: 'lh', 0x22: 'lwl', 0x23: 'lw', 0x24: 'lbu', 0x25: 'lhu', 0x26: 'lwr',
          0x28: 'sb', 0x29: 'sh', 0x2a: 'swl', 0x2b: 'sw', 0x2e: 'swr', 0x32: 'lwc2', 0x3a: 'swc2'}
BRANCHES = {4: 'beq', 5: 'bne', 6: 'blez', 7: 'bgtz'}
REGIMM = {0x00: 'bltz', 0x01: 'bgez', 0x10: 'bltzal', 0x11: 'bgezal'}

def is_mem(x): return op(x) in MEMOPS
def is_branch(x):
    return op(x) in (1, 2, 3, 4, 5, 6, 7) or (op(x) == 0 and fn(x) in (8, 9))

def dis(a, x):
    o = op(x)
    if x == 0: return 'nop'
    if o == 0:
        f = fn(x); n = SPECIAL.get(f, 'special_%02x' % f)
        if f in (0, 2, 3): return '%s %s,%s,%d' % (n, R[rd(x)], R[rt(x)], sa(x))
        if f in (4, 6, 7): return '%s %s,%s,%s' % (n, R[rd(x)], R[rt(x)], R[rs(x)])
        if f == 8: return 'jr %s' % R[rs(x)]
        if f == 9: return 'jalr %s,%s' % (R[rd(x)], R[rs(x)])
        if f in (0xc, 0xd): return n
        if f in (0x10, 0x12): return '%s %s' % (n, R[rd(x)])
        if f in (0x11, 0x13): return '%s %s' % (n, R[rs(x)])
        if f in (0x18, 0x19, 0x1a, 0x1b): return '%s %s,%s' % (n, R[rs(x)], R[rt(x)])
        return '%s %s,%s,%s' % (n, R[rd(x)], R[rs(x)], R[rt(x)])
    if o in (2, 3):
        return '%s %08x' % ('j' if o == 2 else 'jal', ((a + 4) & 0xf0000000) | ((x & 0x3ffffff) << 2))
    if o == 1:
        n = REGIMM.get(rt(x), 'regimm_%02x' % rt(x))
        return '%s %s,%08x' % (n, R[rs(x)], (a + 4 + simm(x) * 4) & 0xffffffff)
    if o in BRANCHES:
        if o in (4, 5):
            return '%s %s,%s,%08x' % (BRANCHES[o], R[rs(x)], R[rt(x)], (a + 4 + simm(x) * 4) & 0xffffffff)
        return '%s %s,%08x' % (BRANCHES[o], R[rs(x)], (a + 4 + simm(x) * 4) & 0xffffffff)
    if o in MEMOPS:
        return '%s %s,%d(%s)' % (MEMOPS[o], R[rt(x)] if o < 0x30 else 'gte%d' % rt(x), simm(x), R[rs(x)])
    if o == 0x0f: return 'lui %s,%04x' % (R[rt(x)], imm(x))
    if o in IMMOPS:
        v = imm(x) if o >= 0x0c else simm(x)
        return '%s %s,%s,%s' % (IMMOPS[o], R[rt(x)], R[rs(x)], hex(v) if o >= 0x0c else v)
    if o in (0x10, 0x12):
        c = o >> 1 & 1 and 2 or 0
        if x & (1 << 25): return 'cop%d %07x' % (c, x & 0x1ffffff)
        n = {0: 'mfc', 2: 'cfc', 4: 'mtc', 6: 'ctc'}.get(rs(x), 'cop?')
        return '%s%d %s,%d' % (n, c, R[rt(x)], rd(x))
    return 'op_%02x %08x' % (o, x)
