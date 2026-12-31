# The selection must not move to another disk that has a group of the same name,
# when step P closes a disk and the guided layout is cancelled.
. /repo/tests/integration/common.sh

mark() { mkdir -p /work/mnt; mount "$1" /work/mnt && echo "$2" > /work/mnt/marker && umount /work/mnt || t_fail "harness: mark $1"; }
markof() { mkdir -p /work/mnt; mount -o ro "$1" /work/mnt 2> /dev/null && { cat /work/mnt/marker; umount /work/mnt; }; }

# step P on DISK: guided layout, Yes to the question, Cancel
cancel_p() # DISK [MESSAGE]
{
  STEP=7
  block_devices init
  t_expect menu --title 'Disk Selection Menu' --answer "$1"
  t_expect menu --title 'Partitioning Menu' --answer express_mkpart
  t_expect yesno --text 'They will be closed first.' --answer yes
  t_expect menu --title "$(t_LAYOUT_TITLE "$1")" --answer cancel
  [ -z "$2" ] || t_expect msgbox --text "$2"
  partition_discs
  t_dialogs_done
  t_new_dialogs
}

D=$(t_mkdisk 600); t_mkparts "$D" 300
E=$(t_mkdisk 600); t_mkparts "$E" 300

echo "== LUKS"
t_luks_fixture "${E}p1" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
# active once unlocked: its root can't be while the name is D's
t_lv_fixture lunar data 32M
t_ext4_fixture /dev/lunar/root; mark /dev/lunar/root on-E
UE=$(lvm_group_of /dev/mapper/crypt0)
vgchange -qq -an lunar && cryptsetup close crypt0 || t_fail "harness: closing E"
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
t_ext4_fixture /dev/lunar/root; mark /dev/lunar/root on-D

# E is unlocked in Y
block_devices init
t_e_y "${E}p1"
t_expect menu --title "${E}p1" --answer Unlock
t_expect password --text "Passphrase for ${E}p1:" --answer "$FIXPASS"
t_expect msgbox --text "${E}p1 is open as /dev/mapper/crypt1."
t_e_y cancel
luks_setup
t_dialogs_done
t_new_dialogs

i_e_assign /dev/lunar/root ext4 /
i_run_m
t_eq "selected before" on-D "$(markof "$ROOT")"
t_eq "format" yes "${PARTITIONS[0]##*:}"

cancel_p "$D" "Closed and no longer selected in step M: /dev/lunar/root."
t_eq "selection" "" "${PARTITIONS[*]}"
t_eq "ROOT" "" "$ROOT"
t_eq "what /dev/lunar/root is now" "" "$(markof /dev/lunar/root)"
t_check "E's other volume was deactivated" t_dm_exists lunar-data
timeout 20 vgchange -qq -ay -S "vg_uuid=$UE" || t_fail "E's group can't be activated"
t_eq "the marker on E" on-E "$(markof /dev/lunar/root)"
timeout 20 vgchange -qq -an -S "vg_uuid=$UE"
cryptsetup close crypt1 || t_fail "harness: closing E"

echo "== two unencrypted groups"
wipefs -qa "${D}p1" "${E}p1" || t_fail "harness: wipefs"
t_vg_fixture lunar "${E}p1"; t_lv_fixture lunar root 64M
# active once unlocked: its root can't be while the name is D's
t_lv_fixture lunar data 32M
t_ext4_fixture /dev/lunar/root; mark /dev/lunar/root on-E
UE=$(lvm_group_of "${E}p1")
vgchange -qq -an lunar
vgcreate -qq -y --devices "${D}p1" lunar "${D}p1" && lvcreate -qq -y --devices "${D}p1" -L 64M -n root lunar ||
  t_fail "harness: second group"
t_ext4_fixture /dev/lunar/root; mark /dev/lunar/root on-D
UD=$(lvm_group_of "${D}p1")
[ -n "$UD" ] && [ -n "$UE" ] && [ "$UD" != "$UE" ] || t_fail "harness: groups"

for turn in "$D $UD on-D" "$E $UE on-E"; do
  IFS=' ' read -r disk uuid mark <<< "$turn"
  vgchange -qq -an -S "vg_uuid=$UD"; vgchange -qq -an -S "vg_uuid=$UE"
  timeout 20 lvchange -qq -ay -S "vg_uuid=$uuid && lv_name=root" || t_fail "harness: activating $mark"
  PARTITIONS=()
  partition_update_targets
  block_devices rescan
  i_e_assign /dev/lunar/root ext4 /
  i_run_m
  t_eq "$mark: selected before" "$mark" "$(markof "$ROOT")"
  record=${PARTITIONS[*]}
  cancel_p "$disk"
  t_eq "$mark: selection" "$record" "${PARTITIONS[*]}"
  t_eq "$mark: the selected device is still this one" "$mark" "$(markof "$ROOT")"
done
vgchange -qq -an -S "vg_uuid=$UE"
t_pass
