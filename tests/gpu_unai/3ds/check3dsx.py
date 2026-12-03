#!/usr/bin/env python3
"""check3dsx.py file.3dsx...: replay the relocation pass of Luma3DS's 3dsx
loader (sysmodules/loader/source/3dsx.c) and fail if it would reject the file.

The 3dsx format keeps a relocation subtype in the top 4 bits of each patched
word, and the loader rejects absolute relocs with subtype != 0 (relative ones
with subtype > 1). If the compiler emits an address constant with a large
addend (gcc -O3 can produce e.g. "sym - 4 + 0x10000000" in a literal pool),
3dsxtool doesn't notice, and Luma's loader fails and traps (undefined
instruction in the "loader" process) when starting the app.
"""
import struct, sys


def check(fn):
    d = open(fn, 'rb').read()
    magic, hs, rhs, ver, flags, code, ro, data, bss = struct.unpack_from('<IHHIIIIII', d, 0)
    if magic != 0x58534433:
        return [f'{fn}: not a 3dsx file']
    pg = lambda x: (x + 0xfff) & ~0xfff
    nrt = rhs // 4
    off = hs
    rel = [struct.unpack_from('<%dI' % nrt, d, off + i * rhs) for i in range(3)]
    off += 3 * rhs
    segs = [d[off:off + code]]; off += code
    segs.append(d[off:off + ro]); off += ro
    segs.append(d[off:off + data - bss]); off += data - bss
    sizes = [pg(code), pg(ro), pg(data)]
    names = ['code', 'rodata', 'data']
    errs = []
    for i in range(3):
        words = len(segs[i]) // 4
        for j in range(nrt):
            pos, end = 0, sizes[i] // 4
            for k in range(rel[i][j]):
                if off + 4 > len(d):
                    return errs + [f'{fn}: truncated relocation table']
                skip, patch = struct.unpack_from('<HH', d, off)
                off += 4
                if j >= 2:  # tables the loader skips
                    continue
                pos += skip
                for m in range(patch):
                    if pos >= end:
                        break
                    w = struct.unpack_from('<I', segs[i], pos * 4)[0] if pos < words else 0
                    if (j == 0 and w >> 28) or (j == 1 and w >> 28 > 1):
                        errs.append(f'{fn}: {"absolute" if j == 0 else "relative"} reloc in {names[i]}'
                                    f' at +{pos * 4:#x} (vaddr {0x100000 + sum(sizes[:i]) + pos * 4:#x})'
                                    f' has value {w:08x}, Luma\'s loader rejects it')
                    pos += 1
    return errs


if __name__ == '__main__':
    bad = 0
    for fn in sys.argv[1:]:
        for e in check(fn):
            print(e, file=sys.stderr)
            bad = 1
    sys.exit(bad)
