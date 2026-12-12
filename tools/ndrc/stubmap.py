#!/usr/bin/env python3
# stubmap.py <code.bin> <perf.map> <block_hex> <samples: "count ip" lines on stdin>
import sys, os, re, subprocess
out = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'hostdis.py')] + sys.argv[1:4], capture_output=True, text=True).stdout
cur = None; tgt = {}; instr = {}
for l in out.splitlines():
    if l.startswith('-- '): cur = l[3:]; continue
    m = re.match(r'\s+([0-9a-f]+): (\S+)\s*(.*)', l)
    a = int(m.group(1), 16); instr[a] = (cur, m.group(2) + ' ' + m.group(3))
    if cur != 's':
        mm = re.match(r'b\w*\s+0x([0-9a-f]+)', m.group(2) + ' ' + m.group(3))
        if mm: tgt.setdefault(int(mm.group(1), 16), []).append((cur, m.group(2) + ' ' + m.group(3)))
ents = sorted(t for t in tgt if instr.get(t, ('',))[0] == 's')
import bisect, collections
agg = collections.Counter()
for l in sys.stdin:
    c, ip = l.split()[:2]; ip = int(ip, 16)
    k = bisect.bisect_right(ents, ip) - 1
    if k < 0: continue
    e = ents[k]
    agg[(e, tgt[e][0][0], tgt[e][0][1])] += int(c)
for (e, m, ins), c in agg.most_common(12):
    print('%5d stub %x  from mips %s  (%s)' % (c, e, m, ins))
