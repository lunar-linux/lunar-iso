# AC-16: creating a group
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

W_NAME='Name of the new volume group:'
W_NONE='There are no unused partitions. Create one first (step P).'
t_disks() { t_expect checklist --title "Disks for volume group $1" "${@:2}"; }

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
P=${D}p1 S=${D}p2

block_devices init
t_e_g 'New group'
t_expect input --text "$W_NAME"
t_disks lunar
t_expect msg --text 'Select at least one.'
t_disks lunar --pick "$P"
t_e_any
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_done_label "$GTITLE"
t_eq "prefilled name" lunar "$(t_dlog get init input "$W_NAME" 0)"
t_eq "partitions offered" "$P"$'\n'"$S" "$(t_dlog get tags checklist 'Disks for volume group lunar' 0 | sort)"
t_eq "disks of group lunar" "$P " "$(t_pvs_of lunar)"
t_new_dialogs

block_devices init
t_e_g 'New group'
t_expect input --text "$W_NAME" --answer lunar
t_expect msg --text 'There is already a volume group called lunar.'
t_expect input --text "$W_NAME" --answer lunar1
t_disks lunar1 --pick "$S"
t_e_any
t_e_group lunar1 cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "prefilled name when lunar exists" lunar1 "$(t_dlog get init input "$W_NAME" 0)"
t_eq "disks of group lunar1" "$S " "$(t_pvs_of lunar1)"
t_eq "disks of group lunar" "$P " "$(t_pvs_of lunar)"
t_new_dialogs

# what is used by groups can be given up, so only a disk without partitions
# of its own has none to offer
t_teardown
t_mkdisk 100 > /dev/null
PARTITIONS=()
block_devices init
t_e_g 'New group'
t_expect input --text "$W_NAME" --optional
t_expect msg --text "$W_NONE"
t_e_g cancel
lvm_setup
t_pass
