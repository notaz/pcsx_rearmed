if test -z "$1"; then
  echo "$0 <logfile>"
  exit 1
fi

truncate --size 0 $1
failed=0
for dump in gpu_dumps_all/*
do
  if [ -f $dump/dump3.dump -a -f $dump/list.dump ]; then
    dump_pre=$dump/dump3.dump
    if [ -f $dump/dump1.dump ]; then
      dump_pre=$dump/dump1.dump
    fi
    $QEMU ./psx_gpu $dump_pre $dump/list.dump $dump/dump3.dump -n >> $1
    ret=$?
    echo "Mismatches in $dump: $ret"
    if [ $ret -ne 0 ]; then
      failed=$((failed + 1))
    fi
  fi
done

if [ $failed -ne 0 ]; then
  echo "$failed test(s) failed"
  exit 1
fi
