# AC-18: mixed encryption in a group
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

W_NAME='Name of the new volume group:'
t_question() { echo "Part of volume group $1 would not be encrypted. Continue?"; }

D=$(t_mkdisk 900)
t_mkparts "$D" 200 200 200 200
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
PLAIN=${D}p2
t_vg_fixture data "${D}p3"
t_luks_fixture "${D}p4" "$FIXPASS" crypt1

t_add()
{ # VG DEVICE
  block_devices init
  t_e_g "$1"
  t_e_group "$1" 'Add disk'
  t_expect select --title "Disks for volume group $1" --answer "$2" --pick "$2"
  t_expect yesno --text "$(t_question "$1")" --answer default
  t_expect select --title "Disks for volume group $1" --answer cancel --optional
  t_e_group "$1" cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_eq "question" "$(t_question "$1")" "$(t_dlog get ntext yesno 'would not be encrypted')"
  t_defaultno "$(t_question "$1")"
  t_new_dialogs
}

# No is the default, also with confirmations off
for CONFIRM in on off; do
  t_add lunar "$PLAIN"
  t_eq "disks of group lunar" "/dev/mapper/crypt0 " "$(t_pvs_of lunar)"
  t_add data /dev/mapper/crypt1
  t_eq "disks of group data" "${D}p3 " "$(t_pvs_of data)"

  # a new group with one of each
  block_devices init
  t_e_g 'New group'
  t_expect input --text "$W_NAME"
  t_expect checklist --title 'Disks for volume group lunar1' --pick "$PLAIN" --pick /dev/mapper/crypt1
  t_expect yesno --text "$(t_question lunar1)" --answer default
  t_expect checklist --title 'Disks for volume group lunar1' --answer cancel --optional
  t_expect input --text "$W_NAME" --answer cancel --optional
  t_e_group lunar1 cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_defaultno "$(t_question lunar1)"
  ! t_vg_exists lunar1 || t_fail "group lunar1 was created although the answer was No"
  t_eq "content of $PLAIN" "" "$(t_content "$PLAIN")"
  t_eq "content of crypt1" "" "$(t_content /dev/mapper/crypt1)"
done
t_pass
