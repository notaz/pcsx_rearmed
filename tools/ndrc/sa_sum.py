#!/usr/bin/env python3
# sa_sum.py <dir>: STUBALL stub_rec dumps -> per-frame access counts by region and prediction
import sys, os, glob, collections
print('%-24s %5s | %7s %7s %6s | %6s %6s %6s %6s | %6s %6s' % ('state','frames','all','ram','io',
  'scr', 'scr_ok', 'scr_mp', 'scr_lr', 'ram>sp', 'scr%'))
T = collections.Counter()
for rec in sorted(glob.glob(os.path.join(sys.argv[1], '*.rec'))):
    n = os.path.basename(rec)[:-4]
    out = open(rec[:-4] + '.out', errors='replace').read().splitlines()
    vs = [float(l.split()[1]) for l in out if l.startswith('vsps')]
    fr = sum(vs) or 1
    c = collections.Counter()
    for l in open(rec):
        p = l.split(); m = int(p[2]); cnt = list(map(int, p[3:]))
        ram = cnt[0] + cnt[5] + cnt[6] + cnt[7]; scr = cnt[1]; io = cnt[2] + cnt[3] + cnt[4]
        c['all'] += ram + scr + io; c['ram'] += ram; c['io'] += io; c['scr'] += scr
        if m == 32: c['scr_lr'] += scr
        elif m >= 0 and (m & 7) == 4: c['scr_ok'] += scr; c['ram>sp'] += ram
        else: c['scr_mp'] += scr
    f = lambda k: c[k] / fr / 1000
    print('%-24s %5d | %6.1fk %6.1fk %5.1fk | %5.1fk %5.1fk %5.1fk %5.1fk | %5.2fk %5.1f%%' % (n[:24], fr,
        f('all'), f('ram'), f('io'), f('scr'), f('scr_ok'), f('scr_mp'), f('scr_lr'), f('ram>sp'),
        100.0 * c['scr'] / max(c['all'], 1)))
