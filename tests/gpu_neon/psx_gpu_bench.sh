#!/bin/sh
# psx_gpu_bench.sh [min_sec] [dump_dir]
# runs psx_gpu_bench over all dumps, prints "<dump> <iqm_us> <mismatches>"
# (env WARM, ENH, WARMTC are passed through, see psx_gpu_bench.c;
#  use taskset to pin it to a core on multicore systems)
T=${1:-1}
D=${2:-gpu_dumps_all}
B=${BENCH:-./psx_gpu_bench}
for p in $D/gpu_dumps_*; do
  [ -f $p/dump3.dump -a -f $p/list.dump ] || continue
  pre=$p/dump3.dump
  [ -f $p/dump1.dump ] && pre=$p/dump1.dump
  echo "${p##*/gpu_dumps_} $($QEMU $B $pre $p/list.dump $p/dump3.dump $T | awk '{print $12, $10}')"
done
