# What step W says about LUKS and LVM can be followed, and the name of a closed
# LUKS device in an array that isn't started isn't given to another one.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 2500)
E=$(t_mkdisk 200)
t_mkparts "$D" 100 100 100
t_mkparts "$E" 100
t_bios
arrays() { RAIDARRAYS=( "$@" ); block_devices rescan; }
records() { local IFS=' '; echo "${RAIDARRAYS[*]}"; }
finish() { t_dialogs_done; t_new_dialogs; }

echo "== LUKS: removed from the array, then erased in Y"
t_luks_fixture "${D}p1"
arrays "md100:1:${D}p1:"
t_contains "start" "$(raid_member_problem "${D}p1")" "Remove ${D}p1 from the array first. Then erase ${D}p1 in step Y"
# Y hides it until then
t_eq "Y" "" "$(luks_list_devices | grep "^${D}p1")"
arrays "md100:1::"
t_e_y "${D}p1"
t_expect menu --title "${D}p1" --answer Unlock
t_expect password --text "Passphrase for ${D}p1:" --answer "$FIXPASS"
t_expect msgbox --text "${D}p1 is open as /dev/mapper/crypt0."
t_e_y "${D}p1"
t_expect menu --title "${D}p1" --answer Erase
t_expect yesno --text 'Erasing removes the encryption' --answer yes
t_e_y cancel
luks_setup
finish
t_eq "after Y" "" "$(raid_member_problem "${D}p1")"

echo "== LVM: G deletes the group of a member"
t_vg_fixture lunar "${D}p1"
t_lv_fixture lunar a 48M
t_luks_fixture /dev/lunar/a "$FIXPASS" crypt0
arrays "md100:1:${D}p1:"
t_eq "start" "${D}p1 is a disk of volume group lunar. Delete the group in step G first, which erases all its volumes." \
  "$(raid_member_problem "${D}p1")"
# G refuses first, and Y lets go of what it names
t_e_g lunar
t_e_group lunar "Delete group"
t_expect msgbox --text 'Volume a is open as crypt0. Close it first (step Y).'
t_e_group lunar cancel
i_run_g
t_e_y /dev/lunar/a
t_expect menu --title /dev/lunar/a --answer Close
t_e_y cancel
luks_setup
finish
t_e_g lunar
t_e_group lunar "Delete group"
t_expect yesno --text 'Delete volume group lunar' --answer yes
i_run_g
t_eq "after G" "" "$(raid_member_problem "${D}p1")"

echo "== a group G can't delete: the commands in the text work"
arrays
for how in exported incomplete active same-name; do
  wipefs -qa "${D}p1"; wipefs -qa "${E}p1"; wipefs -qa "${D}p2"
  t_vg_fixture lunar "${D}p1" "${E}p1"
  t_lv_fixture lunar a 32M
  vgchange -qq -an lunar || t_fail "harness: vgchange"
  if [ $how == exported ]; then
    vgexport -qq lunar || t_fail "harness: vgexport"
  else
    dd if=/dev/zero of="${E}p1" bs=1M count=2 status=none
  fi
  [ $how != active ] || vgchange -qq -ay --activationmode partial lunar || t_fail "harness: vgchange"
  # created where the first one can't be seen
  [ $how != same-name ] || vgcreate -qq -y --devices "${D}p2" lunar "${D}p2" || t_fail "harness: vgcreate"
  text=$(raid_content "${D}p1")
  echo "$text"
  t_contains "$how" "$text" "${D}p1 is a disk of volume group lunar, which step G can't delete."
  commands=${text##*a shell (}
  commands=${commands%).}
  t_check "$how: <$commands>" bash -e -c "${commands/, then /$'\n'}"
  t_eq "$how: erased" "" "$(t_content "${D}p1")"
  [ $how != same-name ] || t_eq "the other group" LVM2_member "$(t_content "${D}p2")"
done
wipefs -qa "${D}p2"

echo "== crypt0 is in a record: another device gets another name"
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_luks_fixture "${D}p2"
block_devices rescan
arrays "md100:1:/dev/mapper/crypt0:"
STEP=3
t_expect menu --title 'Disk Selection Menu' --answer "$D"
t_expect menu --title 'Partitioning Menu' --answer express_mkpart
t_expect yesno --text 'They will be closed first.' --answer yes
t_e_layout "$D" cancel
partition_discs
finish
t_check_not "crypt0 is still open" t_dm_exists crypt0
t_eq "the record" "md100:1:/dev/mapper/crypt0:" "$(records)"
t_eq "the next name" crypt1 "$(printf %s "$FIXPASS" | luks_open "${D}p2" 2> /dev/null)"
t_eq "start" "/dev/mapper/crypt0 no longer exists. Remove it from the array." "$(raid_member_problem /dev/mapper/crypt0)"
luks_close crypt1

echo "== removed from the array, the name is free"
arrays "md100:1::"
t_eq "the name" crypt0 "$(printf %s "$FIXPASS" | luks_open "${D}p2" 2> /dev/null)"

echo "== a guided layout on the disk of crypt0, which is in a record"
arrays "md100:1:/dev/mapper/crypt0:"
t_expect menu --title 'Disk Selection Menu' --answer "$D"
t_expect menu --title 'Partitioning Menu' --answer express_mkpart
t_expect yesno --text 'They will be closed first.' --answer yes
t_e_layout "$D" encrypted
t_expect menu --title Passphrase --answer Same
t_e_summary "$D" yes
t_expect msgbox --text '/dev/mapper/crypt0 (md100)'
partition_discs
finish
t_eq "the record" "md100:1::" "$(records)"
t_eq "ROOT" /dev/mapper/crypt0 "$ROOT"
t_pass
