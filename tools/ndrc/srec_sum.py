#!/usr/bin/env python3
# srec_sum.py <dir> : summarize stub_rec dumps; counts per emulated frame
import sys, os, glob, collections
R = ['ram', 'scr', 'io', 'bios', 'oth']
def assumed(m):
    if m == 32: return 'lr-ram', 'swlr'
    if m < 0: return 'noguess', 'n/a'
    t = m & 7; sp = 'strong' if m & 8 else 'weak' if m & 16 else 'none'
    return ('scr' if t == 4 else 'ram'), sp
tot_cat = collections.Counter()
print('%-30s %6s | %8s %8s %8s %8s %8s | %s' % ('state', 'frames', 'io', 'ram>scr', 'scr>ram', 'swlr', 'mirror', 'mispred by spec (none/weak/strong)'))
for rec in sorted(glob.glob(os.path.join(sys.argv[1], '*.rec'))):
    n = os.path.basename(rec)[:-4]
    out = open(rec[:-4] + '.out', errors='replace').read().splitlines()
    vs = [float(l.split()[1]) for l in out if l.startswith('vsps')]
    frames = sum(vs) or 1
    c = collections.Counter(); bysp = collections.Counter(); top = collections.Counter()
    for l in open(rec):
        p = l.split(); blk, pc, m = p[0], p[1], int(p[2]); cnt = list(map(int, p[3:]))
        a, sp = assumed(m)
        io = cnt[2] + cnt[3] + cnt[4]
        c['io'] += io
        if a == 'lr-ram':
            c['swlr'] += cnt[1]; mis = cnt[1]; c['mirror'] += cnt[0]; mis += cnt[0]
        elif a == 'ram':
            c['ram>scr'] += cnt[1]; c['mirror'] += cnt[0]; mis = cnt[0] + cnt[1]
        elif a == 'scr':
            c['scr>ram'] += cnt[0]; mis = cnt[0]
        else:
            mis = 0; c['io'] += cnt[0] + cnt[1]
        bysp[sp] += mis
        if mis: top[(blk, pc, m)] += mis
    f = lambda k: c[k] / frames
    print('%-30s %6d | %8.0f %8.0f %8.0f %8.0f %8.0f | %.0f/%.0f/%.0f   top: %s' % (n[:30], frames,
        f('io'), f('ram>scr'), f('scr>ram'), f('swlr'), f('mirror'),
        bysp['none']/frames, bysp['weak']/frames, bysp['strong']/frames,
        ' '.join('%s(%d):%.0f' % (pc, m, v/frames) for (b, pc, m), v in top.most_common(3))))
