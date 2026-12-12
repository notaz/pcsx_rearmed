#!/usr/bin/env python3
# blkprof.py <state> <symsn> <block_start_hex> [len_bytes]
import sys, os, re, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mipsdis import ram_of, w, dis
ram = ram_of(sys.argv[1])
cnt = collections.Counter(); misc = {}
for l in open(sys.argv[2]):
    m = re.search(r'(\d+)\s+\[\.\]\s+ndrc_(\w)_([0-9a-f]+)(?:_([0-9a-f]+))?', l)
    if not m: continue
    n, k, b, a = int(m.group(1)), m.group(2), m.group(3), m.group(4)
    if k == 'i': cnt[(b, int(a, 16))] += n
    else: misc[(k, b)] = n
blk = sys.argv[3]
start = int(blk, 16)
ln = int(sys.argv[4]) if len(sys.argv) > 4 else max(a for b, a in cnt if b == blk) - start + 8
tot = sum(v for (b, a), v in cnt.items() if b == blk)
print('block %s len %d: insn samples %d, stubs %s, prologue %s' % (blk, ln, tot,
      misc.get(('s', blk)), misc.get(('p', blk))))
for a in range(start, start + ln, 4):
    x = w(ram, a)
    c = cnt.get((blk, a), 0)
    print('%6s %08x: %08x  %s' % (c or '', a, x, dis(a, x)))
