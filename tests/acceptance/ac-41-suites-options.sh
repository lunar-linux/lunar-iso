# AC-41: test suites and options
# lunar-test: parallel
. "${TESTLIB:?}/lib.sh"
export IFS=$' \t\n'

full=$(timeout 20 "$REPO/scripts/run-tests" -l full) || t_fail "run-tests -l full failed"
pr=$(timeout 20 "$REPO/scripts/run-tests" -l pr) || t_fail "run-tests -l pr failed"
t_eq "number of tests in full" 24 "$(grep -c . <<< "$full")"
t_eq "number of tests in pr" 14 "$(grep -c . <<< "$pr")"

t_line() { printf '%s\t%s' "$1" "$2"; }
for t in "lvm-bios|-L lvm|full" \
         "crypt-uefi|-u -L encrypted|full" \
         "crypt-lvm-bios|-L encrypted-lvm|pr,full" \
         "crypt-lvm-uefi|-u -L encrypted-lvm|pr,full" \
         "crypt-home-bios|-M home|full" \
         "raid1-crypt-lvm-bios|-r 2 -M raid|full" \
         "crypt-keep-home|-M keep|full"; do
  IFS='|' read -r name opts suites <<< "$t"
  want=$(t_line "$name" "$opts")
  grep -qxF -- "$want" <<< "$full" || t_fail "full does not list '$name' with options '$opts'"
  if [[ $suites == pr,* ]]; then
    grep -qxF -- "$want" <<< "$pr" || t_fail "pr does not list '$name' with options '$opts'"
  else
    ! grep -q "^$name"$'\t' <<< "$pr" || t_fail "pr lists '$name', which is only in full"
  fi
done

# test-install with fake Proxmox tools: the first thing that would create a
# VM is "qm create"
cat > "$ACC_T/bin/qm" << 'QM'
#!/bin/sh
echo "qm $*" >> "$ACC_T/qm.log"
[ "$1" = create ] && exit 1
exit 2
QM
cat > "$ACC_T/bin/pvesm" << 'PV'
#!/bin/sh
echo "pvesm $*" >> "$ACC_T/qm.log"
[ "$1" = path ] && { echo "$ACC_T/test.iso"; exit 0; }
exit 1
PV
cat > "$ACC_T/bin/pvesh" << 'SH'
#!/bin/sh
echo "pvesh $*" >> "$ACC_T/qm.log"
echo 100
SH
chmod +x "$ACC_T/bin/qm" "$ACC_T/bin/pvesm" "$ACC_T/bin/pvesh"
t_faked qm
t_faked pvesm
t_faked pvesh
: > "$ACC_T/test.iso"

t_run_ti()
{ # OPTIONS... ; sets OUT and RC
  : > "$ACC_T/qm.log"
  # into a file: the script's watchdog may outlive it and would hold a pipe
  (cd "$ACC_T" && timeout 20 "$REPO/scripts/test-install" -H proxmox -o "$ACC_T/serial.log" "$@" local:iso/test.iso) > "$ACC_T/ti.out" 2>&1
  RC=$?
  OUT=$(cat "$ACC_T/ti.out")
}

for opts in '-L foo' '-M foo' '-L lvm -M home' '-M raid'; do
  IFS=' ' read -r -a args <<< "$opts"
  t_run_ti "${args[@]}"
  t_eq "exit status of test-install $opts" 1 "$RC"
  [ -n "$OUT" ] || t_fail "test-install $opts printed no error"
  ! grep -q '^qm create' "$ACC_T/qm.log" || t_fail "test-install $opts went on to create a VM"
done

# the options of conf/tests are accepted: they get as far as creating the VM
for opts in '-L lvm' '-u -L encrypted' '-L encrypted-lvm' '-u -L encrypted-lvm' \
            '-M home' '-r 2 -M raid' '-M keep'; do
  IFS=' ' read -r -a args <<< "$opts"
  t_run_ti "${args[@]}"
  grep -q '^qm create' "$ACC_T/qm.log" ||
    t_fail "test-install rejects '$opts' (no VM would be created): $(tail -n 3 <<< "$OUT")"
done
t_pass
