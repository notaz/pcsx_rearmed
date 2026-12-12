#!/usr/bin/env python3
# vsps_cmp.py <prefix> <a> <b>: compare <prefix>_<a|b>_<state>_<1..3>.out runs (median vsps)
import glob, statistics, re, sys
pre, a, b = sys.argv[1], sys.argv[2], sys.argv[3]
names = sorted(set(re.match(pre + '_' + a + r'_(.*)_\d\.out', f).group(1) for f in glob.glob('%s_%s_*_1.out' % (pre, a))))
def vs(f):
    v = [float(x) for x in re.findall(r'vsps ([\d.]+)', open(f, errors='replace').read())][4:]
    return statistics.median(v) if v else 0
for n in names:
    h = [vs('%s_%s_%s_%d.out' % (pre, a, n, r)) for r in (1, 2, 3)]
    s = [vs('%s_%s_%s_%d.out' % (pre, b, n, r)) for r in (1, 2, 3)]
    print('%-30s %s %s  %s %s  diff %+.1f%%' % (n[:30], a, ' '.join('%6.1f' % x for x in h), b,
        ' '.join('%6.1f' % x for x in s), 100 * (statistics.median(s) / statistics.median(h) - 1)))
