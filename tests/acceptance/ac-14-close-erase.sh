# AC-14: closing and erasing
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
P=${D}p1 G=${D}p2
t_open_p() { t_luks_fixture_open "$P" crypt0; }
t_pick() { t_e_y "$1|/dev/mapper/crypt0"; t_expect menu --has Close --has Erase --answer "$2"; }
EQ="Erasing removes the encryption and all data on $P. Continue?"

t_luks_fixture "$P" "$FIXPASS" crypt0
t_ext4_fixture /dev/mapper/crypt0
t_mark_fs /dev/mapper/crypt0

# Close
block_devices init
t_pick "$P" Close
t_e_any
t_e_y cancel
luks_setup
t_dialogs_done
! t_dm_exists crypt0 || t_fail "Close: crypt0 is still open"
t_check "Close: $P is no longer LUKS2" t_is_luks2 "$P"
t_open_p
t_check "Close: the data is gone" t_has_mark /dev/mapper/crypt0
t_new_dialogs

# Erase, default answer: also asked, and nothing changes, with confirmations off
for CONFIRM in on off; do
  W="Erase, No [CONFIRM=$CONFIRM]"
  block_devices init
  t_pick "$P" Erase
  t_expect yesno --text "$EQ" --answer default
  t_e_any
  t_e_y cancel
  luks_setup
  t_dialogs_done
  t_defaultno "$EQ"
  t_dm_exists crypt0 || t_fail "$W: crypt0 was closed"
  t_check "$W: $P is no longer LUKS2" t_is_luks2 "$P"
  t_check "$W: the data is gone" t_has_mark /dev/mapper/crypt0
  t_new_dialogs
done
CONFIRM=on

# Erase, Yes
block_devices init
t_pick "$P" Erase
t_expect yesno --text "$EQ" --answer yes
t_e_any
t_e_y cancel
luks_setup
t_dialogs_done
t_no_crypt || t_fail "Erase, Yes: a device is still open"
t_check_not "Erase, Yes: $P still has a LUKS header" cryptsetup isLuks "$P"
t_eq "Erase, Yes: content of $P" "" "$(t_content "$P")"
t_contains "Erase, Yes: entries of Y" "$(t_items_of "$YTITLE")" \
  "$P"$'\t'"$(t_size_of "$P"), not encrypted: encrypt it"
t_new_dialogs

# refused: REASON
t_refused()
{
  block_devices init
  [ -z "${PARTITIONS[*]}" ] || block_devices use /dev/mapper/crypt0
  t_pick "$G" Close
  t_expect msg --text "$1"
  t_pick "$G" Erase
  t_expect yesno --text 'Erasing removes the encryption' --answer yes --optional
  t_expect msg --text "$1"
  t_e_y cancel
  luks_setup
  t_dialogs_done
  t_dm_exists crypt0 || t_fail "refused, yet crypt0 was closed ($1)"
  t_check "refused, yet $G is no longer LUKS2" t_is_luks2 "$G"
  t_new_dialogs
}

t_luks_fixture "$G" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_refused 'crypt0 is used by volume group lunar. Remove it there first.'
t_vg_exists lunar || t_fail "group lunar is gone"

timeout 20 vgremove -qq -y lunar && timeout 20 pvremove -qq -y /dev/mapper/crypt0 || t_fail "harness: vgremove"
t_ext4_fixture /dev/mapper/crypt0
t_mark_fs /dev/mapper/crypt0
PARTITIONS=( "$(t_rec /dev/mapper/crypt0 /home ext4)" )
t_refused 'crypt0 is selected in step M (/home). Unassign it there first.'
t_check "the data of the assigned device is gone" t_has_mark /dev/mapper/crypt0
t_pass
