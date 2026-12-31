#!/bin/bash
# Runs inside the container (see run.sh): inner.sh locked|parallel FILE
MODE=$1 FILE=$2
export TESTLIB=/repo/tests/acceptance ACC_T=/work/t DM_DISABLE_UDEV=1 PYTHONDONTWRITEBYTECODE=1
export LC_ALL=C.UTF-8 TERM=xterm
mkdir -p "$ACC_T/trim" "$ACC_T/bin"

t_harness() { echo "HARNESS ERROR: $*" >&2; exit 3; }

if [ "$MODE" = locked ]; then
  for m in loop dm_mod dm_crypt raid1; do modprobe "$m" 2> /dev/null; done
  exec 9> /dev/lunar-iso-storage-test.lock
  flock -w 3600 9 || t_harness "no lock after an hour"
  timeout 10 dmsetup ls 2> /dev/null | awk '!/^No devices/ { print $1 }' > "$ACC_T/dm.before"
  if grep -Eq '^(crypt[0-9]+|lunar.*)$' "$ACC_T/dm.before"; then
    t_harness "device-mapper names of the tests exist already: $(grep -E '^(crypt[0-9]+|lunar)' "$ACC_T/dm.before" | tr '\n' ' ')"
  fi
  [ ! -e /sys/class/block/md100 ] || t_harness "/dev/md100 exists already"
  # the md arrays of the container VM must not be seen by the tests
  printf 'Personalities : [raid1]\nunused devices: <none>\n' > "$ACC_T/mdstat"
  mount --bind "$ACC_T/mdstat" /proc/mdstat || t_harness "can't hide /proc/mdstat"
fi

start=$SECONDS
timeout -k 10 60 bash "$FILE" 9>&- < /dev/null 2>&1 | tee "$ACC_T/out"
rc=${PIPESTATUS[0]}
echo "$((SECONDS - start)) s" >&2

if [ "$MODE" = locked ]; then
  . "$TESTLIB/cleanup.sh"
  t_cleanup_devices >&2
fi

if [ "$rc" = 0 ] && [ -f "$ACC_T/passed" ]; then
  exit 0
fi
if ! grep -q '^FAIL: ' "$ACC_T/out"; then
  case $rc in
    124|137) echo "FAIL: the test took more than 60 seconds" ;;
    *) echo "FAIL: the test ended with status $rc without a result" ;;
  esac
fi
exit 1
