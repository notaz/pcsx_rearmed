#!/usr/bin/env python3
# hostdis.py <code.bin> <perf.map> <block_hex> [from_mips_hex to_mips_hex]  -> arm disasm with mips labels
import sys, struct, subprocess, tempfile, re
blk = int(sys.argv[3], 16)
data = open(sys.argv[1], 'rb').read()
p = 0; found = None
while p + 12 <= len(data):
    s, h, l = struct.unpack_from('<III', data, p)
    if s == blk: found = (h, data[p+12:p+12+l])
    p += 12 + l
h, code = found
labels = {}
for l in open(sys.argv[2]):
    a, sz, n = l.split()
    a = int(a, 16)
    if h <= a < h + len(code):
        m = re.match(r'ndrc_(\w)_([0-9a-f]+)(?:_([0-9a-f]+))?', n)
        if m.group(1) == 'i':
            labels[a] = int(m.group(3), 16)
        else:
            labels[a] = m.group(1)
lo, hi = h, h + len(code)
if len(sys.argv) > 5:
    f, t = int(sys.argv[4], 16), int(sys.argv[5], 16)
    ks = sorted(k for k, v in labels.items() if isinstance(v, int) and f <= v <= t)
    lo = ks[0]; nxt = [k for k in sorted(labels) if k > ks[-1]]
    hi = nxt[0] if nxt else h + len(code)
tf = tempfile.NamedTemporaryFile(suffix='.bin'); tf.write(code); tf.flush()
out = subprocess.run(['arm-linux-gnueabihf-objdump', '-D', '-b', 'binary', '-marm',
    '--adjust-vma=0x%x' % h, tf.name], capture_output=True, text=True).stdout
for line in out.splitlines():
    m = re.match(r'\s*([0-9a-f]+):\s+([0-9a-f]{8})\s+(.*)', line)
    if not m: continue
    a = int(m.group(1), 16)
    if not lo <= a < hi: continue
    if a in labels:
        v = labels[a]
        print('-- %s' % ('%08x' % v if isinstance(v, int) else v))
    print('  %x: %s' % (a, m.group(3)))
