# AC-7: encrypting a partition
. "${TESTLIB:?}/lib.sh"
t_need luks_setup block_devices
OLD='Old data is not overwritten: parts of it can stay readable until new data replaces it.'

D=$(t_mkdisk 600)
t_mkparts "$D" 400
P=${D}p1
t_no_crypt || t_fail "harness: a cryptN mapping exists"
block_devices init

Q="Encrypting erases everything on $P. Continue?"
t_e_y "$P"
t_expect yesno --text "$Q" --answer yes
t_e_pw lunar123
t_e_pw2 lunar123
t_expect msgbox --text "$P is encrypted and open as /dev/mapper/crypt0. Select it in step M, or add it to a volume group in step G."
t_e_y cancel

# record the arguments of every process the Y screen starts
strace -f -qq -e trace=execve -s 65536 -o "$ACC_T/execve" -p $$ 2> "$ACC_T/strace.err" &
tracer=$!
for _i in $(seq 100); do
  grep -q '^TracerPid:[[:space:]]*[1-9]' /proc/$$/status && break
  sleep 0.1
done
grep -q '^TracerPid:[[:space:]]*[1-9]' /proc/$$/status || t_fail "harness: strace did not attach"
luks_setup
kill -INT "$tracer"
wait "$tracer"

t_dialogs_done
t_eq "question" "$Q $OLD $SENT" "$(t_dlog get ntext yesno "$Q")"
t_defaultno "$Q"
t_insecure_passwords
t_done_label "$YTITLE"
t_check "$P is not LUKS2" t_is_luks2 "$P"
t_dm_exists crypt0 || t_fail "crypt0 is not open"
t_eq "device below crypt0" "$P" "$(t_crypt_dev crypt0)"
t_check "lunar123 does not open $P" t_opens_with "$P" lunar123
got=$(t_targets)
t_contains "step M" "$got" "/dev/mapper/crypt0"
! grep -q "^$P"$'\t' <<< "$got" || t_fail "step M still offers $P"
grep -q 'execve(.*cryptsetup' "$ACC_T/execve" || t_fail "harness: no cryptsetup in the process trace"
! grep -q 'lunar123' "$ACC_T/execve" || t_fail "the passphrase is in a process argument: $(grep -m1 lunar123 "$ACC_T/execve" | cut -c1-300)"
! grep -q 'lunar123' "$LOG" || t_fail "the passphrase is in the log"
t_pass
