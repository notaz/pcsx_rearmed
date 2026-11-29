#!/bin/sh
# Compares psx_gpu_rand output of two builds, for example:
#   make && mv psx_gpu_rand psx_gpu_rand_ref && make clean
#   make NEON=1 CROSS_COMPILE=aarch64-linux-gnu- ...
#   ./psx_rand_check.sh ./psx_gpu_rand_ref "qemu-aarch64 ./psx_gpu_rand"
# Extra psx_gpu_rand options can be passed in $RAND_OPTS.

if test -z "$2"; then
  echo "usage: $0 <ref_cmd> <test_cmd> [seeds] [batches] [modes] [first_seed]"
  echo "  modes: list of enhanced resolution modes (0-3), default \"0 1 2 3\""
  exit 1
fi

ref=$1
tst=$2
seeds=${3:-20}
batches=${4:-300}
modes=${5:-"0 1 2 3"}
seed=${6:-1}
last=$((seed + seeds))
failed=0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

while [ $seed -lt $last ]; do
  for mode in $modes; do
    $ref -e $mode $RAND_OPTS $seed $batches > "$tmp/ref" 2>/dev/null
    ret_ref=$?
    $tst -e $mode $RAND_OPTS $seed $batches > "$tmp/tst" 2>/dev/null
    ret_tst=$?
    if [ $ret_ref -ne 0 -o $ret_tst -ne 0 -o ! -s "$tmp/ref" ]; then
      echo "failed to run: seed $seed mode $mode: exit codes $ret_ref $ret_tst"
      failed=$((failed + 1))
    elif ! cmp -s "$tmp/ref" "$tmp/tst"; then
      echo "mismatch: seed $seed mode $mode:" \
        $(diff "$tmp/ref" "$tmp/tst" | head -3 | tail -2)
      failed=$((failed + 1))
    fi
  done
  seed=$((seed + 1))
done

if [ $failed -ne 0 ]; then
  echo "$failed run(s) mismatched"
  exit 1
fi
echo "all runs matched"
