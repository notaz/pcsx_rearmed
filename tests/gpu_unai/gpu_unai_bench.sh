#!/bin/sh
# gpu_unai_bench.sh [min_sec] [dump_dir]
# runs gpu_unai_bench over all dumps, prints "<dump> <iqm_us> <vram_hash>"
# (use taskset to pin it to a core on multicore systems)
T=${1:-1}
D=${2:-../gpu_neon/gpu_dumps_all}
B=${BENCH:-./gpu_unai_bench}
for p in $D/gpu_dumps_*; do
  [ -f $p/dump3.dump -a -f $p/list.dump ] || continue
  pre=$p/dump3.dump
  [ -f $p/dump1.dump ] && pre=$p/dump1.dump
  echo "${p##*/gpu_dumps_} $($QEMU $B $pre $p/list.dump $p/dump3.dump $T | awk '{print $12, $14}')"
done
