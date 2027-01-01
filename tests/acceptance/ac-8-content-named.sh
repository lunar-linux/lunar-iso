# AC-8: content is named before it is erased
. "${TESTLIB:?}/lib.sh"
t_need luks_setup
OLD='Old data is not overwritten: parts of it can stay readable until new data replaces it.'

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
P=${D}p1 L=${D}p2
t_ext4_fixture "$P"
t_luks_fixture "$L"
before_p=$(t_checksum "$P")
before_l=$(t_checksum "$L")

Q1="$P contains an ext4 filesystem. Encrypting erases everything on it. Continue?"
Q2="$L is encrypted. Encrypting it again erases everything on it. Continue?"
for confirmations in on off; do
  CONFIRM=$confirmations
  block_devices init
  t_e_y "$P"
  t_expect yesno --text "$Q1" --answer default
  t_e_y "$L"
  t_expect menu --has Unlock --has Encrypt --answer Encrypt
  t_expect yesno --text "$Q2" --answer default
  t_e_y cancel
  luks_setup
  t_dialogs_done
  t_eq "[CONFIRM=$CONFIRM] question for ext4" "$Q1 $OLD $SENT" "$(t_dlog get ntext yesno "$Q1")"
  t_eq "[CONFIRM=$CONFIRM] question for LUKS" "$Q2 $OLD $SENT" "$(t_dlog get ntext yesno "$Q2")"
  t_defaultno "$Q1"
  t_defaultno "$Q2"
  t_eq "[CONFIRM=$CONFIRM] $P changed" "$before_p" "$(t_checksum "$P")"
  t_eq "[CONFIRM=$CONFIRM] $L changed" "$before_l" "$(t_checksum "$L")"
  t_no_crypt || t_fail "[CONFIRM=$CONFIRM] a device was opened"
  t_new_dialogs
done
t_pass
