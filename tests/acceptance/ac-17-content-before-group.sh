# AC-17: content is named before joining a group
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

W_NAME='Name of the new volume group:'
W_TITLE='Disks for volume group lunar'
t_question() { echo "$1 contains an ext4 filesystem. Adding it to a volume group erases everything on it. Continue?"; }

# ---- a new group
D=$(t_mkdisk 600)
t_mkparts "$D" 300
P=${D}p1
t_ext4_fixture "$P"
t_mark_fs "$P"

t_new_group()
{ # ANSWER
  block_devices init
  t_e_g 'New group'
  t_expect input --text "$W_NAME"
  t_expect checklist --title "$W_TITLE" --pick "$P"
  t_expect yesno --text "$(t_question "$P")" --answer "$1"
}

# No is the default, also with confirmations off
for CONFIRM in on off; do
  t_new_group default
  t_expect checklist --title "$W_TITLE" --answer cancel --optional
  t_expect input --text "$W_NAME" --answer cancel --optional
  t_e_group lunar cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_eq "question" "$(t_question "$P")" "$(t_dlog get ntext yesno 'Adding it to a volume group')"
  t_defaultno "$(t_question "$P")"
  t_eq "content of $P" ext4 "$(t_content "$P")"
  t_check "the file on $P is gone" t_has_mark "$P"
  ! t_vg_exists lunar || t_fail "[CONFIRM=$CONFIRM] group lunar was created although the answer was No"
  t_new_dialogs
done
CONFIRM=on

t_new_group yes
t_e_any
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "disks of group lunar" "$P " "$(t_pvs_of lunar)"
t_new_dialogs

# ---- an existing group
t_teardown
D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
BASE=${D}p1 P=${D}p2
t_vg_fixture lunar "$BASE"
t_ext4_fixture "$P"
t_mark_fs "$P"

t_add_disk()
{ # ANSWER
  block_devices init
  t_e_g lunar
  t_e_group lunar 'Add disk'
  t_expect select --title "$W_TITLE" --answer "$P" --pick "$P"
  t_expect yesno --text "$(t_question "$P")" --answer "$1"
}

# No is the default, also with confirmations off
for CONFIRM in on off; do
  t_add_disk default
  t_expect select --title "$W_TITLE" --answer cancel --optional
  t_e_group lunar cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_eq "question" "$(t_question "$P")" "$(t_dlog get ntext yesno 'Adding it to a volume group')"
  t_defaultno "$(t_question "$P")"
  t_eq "[CONFIRM=$CONFIRM] disks of group lunar" "$BASE " "$(t_pvs_of lunar)"
  t_check "the file on $P is gone" t_has_mark "$P"
  t_new_dialogs
done
CONFIRM=on

t_add_disk yes
t_e_any
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "disks of group lunar" "$BASE $P " "$(t_pvs_of lunar)"
t_pass
