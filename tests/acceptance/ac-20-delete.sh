# AC-20: deleting
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup luks_setup

D=$(t_mkdisk 1500)
t_mkparts "$D" 1200
P=${D}p1
t_vg_fixture lunar "$P"
t_lv_fixture lunar home 300M
t_lv_fixture lunar root 300M

QV="Delete volume home ($(t_size_of /dev/lunar/home)) and everything on it?"
QG='Delete volume group lunar with its volumes home, root and everything on them?'

# pick ENTRY in group lunar and give ANSWER to QUESTION
t_ask()
{ # ENTRY QUESTION ANSWER
  block_devices init
  t_e_g lunar
  t_e_group lunar "$1"
  t_expect yesno --text "$2" --answer "$3"
  t_e_any
  t_e_group lunar cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
}

# No is the default, also with confirmations off
for CONFIRM in on off; do
  t_ask home "$QV" default
  t_eq "question for a volume" "$QV" "$(t_dlog get ntext yesno 'Delete volume home')"
  t_defaultno "$QV"
  t_eq "volumes after No" "home root " "$(t_lvs_of lunar)"
  t_new_dialogs
  t_ask 'Delete group' "$QG" default
  t_eq "question for the group" "$QG" "$(t_dlog get ntext yesno 'Delete volume group')"
  t_defaultno "$QG"
  t_eq "volumes after No" "home root " "$(t_lvs_of lunar)"
  t_new_dialogs
done
CONFIRM=on

# refused: MESSAGE
t_refused()
{
  t_e_g lunar
  t_e_group lunar home
  t_expect yesno --text 'Delete volume home' --answer yes --optional
  t_expect msg --text "$1"
  t_e_g lunar --optional
  t_e_group lunar 'Delete group'
  t_expect yesno --text 'Delete volume group' --answer yes --optional
  t_expect msg --text "$1"
  t_e_group lunar cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_eq "volumes after the refusal ($1)" "home root " "$(t_lvs_of lunar)"
  t_new_dialogs
}

PARTITIONS=( "$(t_rec /dev/lunar/home /home ext4)" )
block_devices init
block_devices use /dev/lunar/home
t_refused 'Volume home is selected in step M (/home). Unassign it there first.'
PARTITIONS=()

t_luks_fixture /dev/lunar/home "$FIXPASS" crypt1
block_devices init
t_refused 'Volume home is open as crypt1. Close it first (step Y).'
t_dm_exists crypt1 || t_fail "crypt1 was closed"
cryptsetup close crypt1 || t_fail "harness: close crypt1"

block_devices init
t_e_g lunar
t_e_group lunar "$P"
t_expect msg --text 'To take a disk out of a group, use the shell (vgreduce).'
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "disks after picking a disk" "$P " "$(t_pvs_of lunar)"
t_new_dialogs

t_ask home "$QV" yes
t_eq "volumes after deleting home" "root " "$(t_lvs_of lunar)"
t_new_dialogs

t_lv_fixture lunar home 300M
t_ask 'Delete group' "$QG" yes
! t_vg_exists lunar || t_fail "group lunar still exists"
t_new_dialogs

# the partition is offered again in Y, G and M
block_devices init
t_e_y cancel
luks_setup
t_dialogs_done
t_contains "Y after deleting the group" "$(t_items_of "$YTITLE")" "$P"$'\t'"$(t_size_of "$P"), not encrypted: encrypt it"
t_new_dialogs
block_devices init
t_e_g 'New group'
t_expect input --text 'Name of the new volume group:'
t_expect checklist --title 'Disks for volume group lunar' --answer cancel
t_expect input --text 'Name of the new volume group:' --answer cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_contains "G after deleting the group" "$(t_dlog get tags checklist 'Disks for volume group lunar')" "$P"
t_contains "M after deleting the group" "$(t_targets)" "$P"$'\t'"unassigned"
t_new_dialogs

# a group without volumes
t_vg_fixture lunar "$P"
QE='Delete volume group lunar?'
for CONFIRM in on off; do
  t_ask 'Delete group' "$QE" default
  t_eq "[CONFIRM=$CONFIRM] question for an empty group" "$QE" "$(t_dlog get ntext yesno 'Delete volume group')"
  t_defaultno "$QE"
  t_vg_exists lunar || t_fail "[CONFIRM=$CONFIRM] the empty group is gone after No"
  t_new_dialogs
done
CONFIRM=on
t_ask 'Delete group' "$QE" yes
! t_vg_exists lunar || t_fail "the empty group still exists after Yes"
t_pass
