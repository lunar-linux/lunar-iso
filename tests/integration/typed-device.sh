# A device typed by hand in step M (/dev/dm-N, or a link) is stored under the
# installer's own name, and Y and G refuse to close, erase or delete it.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 2500)
t_mkparts "$D" 100 100 100 rest

t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_vg_fixture lunar "${D}p4"
t_lv_fixture lunar home 64M
t_ext4_fixture /dev/mapper/crypt0; t_mark_fs /dev/mapper/crypt0
t_ext4_fixture /dev/lunar/home; t_mark_fs /dev/lunar/home
block_devices init

dm_node() { echo "/dev/dm-$(( $(stat -Lc %Lr "$1") ))"; }
link_to() { ln -sfn "$1" "$ACC_T/$2"; echo "$ACC_T/$2"; }

for how in node link; do
  if [ "$how" == node ]; then
    typed_root=$(dm_node /dev/mapper/crypt0)
    typed_home=$(link_to /dev/lunar/home home)
    typed_srv=$(link_to "${D}p2" srv)
  else
    typed_root=$(link_to /dev/mapper/crypt0 root)
    typed_home=$(dm_node /dev/lunar/home)
    typed_srv=$(link_to "${D}p2" srv)
  fi
  PARTITIONS=()
  partition_update_targets
  block_devices rescan
  i_e_assign - ext4 / "$typed_root"
  i_e_assign - ext4 /home "$typed_home"
  i_e_assign - ext4 /srv "$typed_srv"
  i_run_m
  t_eq "$how: stored names" "/dev/mapper/crypt0 /dev/lunar/home ${D}p2 " \
    "$(for r in "${PARTITIONS[@]}"; do printf '%s ' "${r%%:*}"; done)"

  # the checklist of G does not offer what is selected; p4 is a disk of lunar,
  # and picking it is refused (occupied-disks.sh)
  t_e_g "New group"
  t_expect input --text 'Name of the new volume group:'
  t_expect checklist --title 'Disks for volume group lunar1' --answer cancel
  t_e_g cancel
  block_devices init
  lvm_setup
  t_dialogs_done
  offered=$(t_dlog get items checklist 'Disks for volume group lunar1' | cut -f1 | tr '\n' ' ')
  t_eq "$how: disks offered to a new group" "${D}p3 ${D}p4 " "$offered"
  t_new_dialogs

  for choice in Close Erase; do
    t_e_y "${D}p1"
    t_expect menu --title "${D}p1" --answer "$choice"
    t_expect msgbox --text 'crypt0 is selected in step M (/). Unassign it there first.'
  done
  t_e_y cancel
  block_devices init
  luks_setup
  t_dialogs_done
  t_new_dialogs

  t_e_g lunar
  t_e_group lunar home
  t_expect msgbox --text 'Volume home is selected in step M (/home). Unassign it there first.'
  t_e_group lunar "Delete group"
  t_expect msgbox --text 'Volume home is selected in step M (/home). Unassign it there first.'
  t_e_group lunar cancel
  i_run_g

  t_check "$how: crypt0 was closed" t_dm_exists crypt0
  t_check "$how: the data on crypt0" t_has_mark /dev/mapper/crypt0
  t_eq "$how: volumes" "home " "$(t_lvs_of lunar)"
  t_check "$how: the data on home" t_has_mark /dev/lunar/home
done
t_pass
