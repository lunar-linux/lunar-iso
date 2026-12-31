# AC-15: cryptsetup fails
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 400
P=${D}p1
cat > "$ACC_T/bin/cryptsetup" << 'FAKE'
#!/bin/bash
for a in "$@"; do
  if [ "$a" = luksFormat ]; then
    cat > /dev/null
    for n in 01 02 03 04 05 06 07 08 09 10 11; do echo "format-output-$n" >&2; done
    echo "SIMULATED-ERROR-4711: cannot format device" >&2
    exit 1
  fi
done
exec /usr/sbin/cryptsetup "$@"
FAKE
chmod +x "$ACC_T/bin/cryptsetup"
t_faked cryptsetup

block_devices init
t_e_y "$P"
t_expect yesno --text "Encrypting erases everything on $P. Continue?" --answer yes
t_e_pw lunar123
t_e_pw2 lunar123
t_expect msgbox --text "Encrypting $P failed:"
t_e_y cancel
luks_setup
t_dialogs_done

msg=$(t_dlog get ntext msgbox "Encrypting $P failed:")
[[ $msg == "Encrypting $P failed:"* ]] || t_fail "the message does not begin 'Encrypting $P failed:': $msg"
t_contains "the message" "$msg" 'SIMULATED-ERROR-4711: cannot format device'
# the last 8 lines of the output
t_contains "the message" "$msg" 'format-output-05'
[[ $msg != *format-output-04* ]] || t_fail "more than the last 8 lines of the output are shown"
t_contains "the message" "$msg" "The full output is in $LOG."
grep -q 'format-output-01' "$LOG" || t_fail "the full output is not in the log"
t_no_crypt || t_fail "a cryptN mapping exists"
! grep -q lunar123 "$LOG" || t_fail "the passphrase is in the log"
t_pass
