# An old encrypted disk with a group lunar is unlocked after the guided layout
# made another one: Y and step T say how to rename it, and its /home is kept.
. /repo/tests/integration/common.sh

A=$(t_mkdisk 400)
t_mkparts "$A" rest
B=$(t_mkdisk 2600)
t_bios
BOOTLOADER=none

t_luks_fixture "${A}p1" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 32M
t_lv_fixture lunar home 64M
t_ext4_fixture /dev/lunar/home
t_mark_fs /dev/lunar/home
OLD=$(lvm_group_of /dev/mapper/crypt0)
{ timeout 20 vgchange -qq -an lunar && cryptsetup close crypt0; } || t_fail "harness: close"

t_fresh_installer
t_e_layout "$B" encrypted-lvm
t_e_questions encrypted-lvm none
t_expect input --text 'Size in GB (1-' --answer 1 --optional
t_e_summary "$B" default
express_mkpart "$B" || t_fail "express_mkpart failed"
t_dialogs_done
t_new_dialogs
NEW=$(lvm_group_of /dev/mapper/crypt0)
t_eq "new group" lunar "$(lvm_group_of /dev/mapper/crypt0 vg_name)"

TWICE="There is more than one volume group called lunar: one on /dev/mapper/crypt0, another on /dev/mapper/crypt1. At boot LVM may activate only one, and the new system may then not start. To rename the one on /dev/mapper/crypt1, open a shell (\"Settings\", the second button of the main menu) and type this, with a name of your choice for NEWNAME: vgrename $OLD NEWNAME vgchange -ay NEWNAME vgs -o vg_name,vg_uuid,pv_name shows the UUIDs again. Then select its volumes in step M (again)."

echo "== Y"
block_devices init
t_e_y "${A}p1"
t_expect menu --title "${A}p1" --answer Unlock
t_expect msgbox --text "${A}p1 is open as /dev/mapper/crypt1."
t_e_y cancel
luks_setup
t_dialogs_done
# its root can't be activated: the name is taken
t_eq "message" "${A}p1 is open as /dev/mapper/crypt1. Not all volumes of volume group lunar could be activated. $TWICE" \
  "$(t_dlog get ntext msgbox 'is open as')"
t_new_dialogs

select_home() # DEV
{
  t_expect menu --title 'Partition Selection Menu' --answer "$1"
  t_expect menu --title 'Filesystem Selection Menu' --answer ext4
  t_expect menu --title 'Select a mount point' --answer /home
  t_expect yesno --text 'might already be formatted' --answer no
}
select_home /dev/lunar/home
i_run_m

echo "== T"
i_stub_later_steps
STEP=7
t_expect yesno --text 'There is more than one volume group called lunar' --answer default
transfer
t_dialogs_done
t_eq "question" "$TWICE Install anyway?" "$(t_dlog get ntext yesno 'more than one volume group')"
t_defaultno 'more than one volume group'
t_eq "content of /" "" "$(t_content /dev/lunar/root)"
t_new_dialogs

# the shell step, with these commands in the shell
in_shell() # COMMAND...
{
  bash() { command bash -s <<< "$COMMANDS"; }
  COMMANDS=$(printf '%s\n' "$@")
  # shell runs /bin/bash by its path
  eval "$(declare -f shell | sed 's,/bin/bash -ls,bash,')"
  shell
  unset -f bash
  . /repo/lunar-install/lib/shell.lunar
}
state() { echo "${PARTITIONS[*]}|$ROOT|$BOOT|$MBR|$STEP|$S_OK|$L_OK|$T_OK|$P_OK|$SWAP_ENABLED|$SWAPSIZE"; }

echo "== a shell without changes"
STEP=7 MBR=$B S_OK=green L_OK=green T_OK= P_OK=green
before=$(state)
in_shell true
t_eq "state" "$before" "$(state)"
in_shell 'exit 3'
t_eq "state after an error" "$before" "$(state)"
t_dialogs_done
t_new_dialogs

echo "== renamed in the shell"
t_contains "UUIDs in the shell" "$(timeout 20 vgs -o vg_name,vg_uuid,pv_name 2> /dev/null | tr -s ' ')" "lunar $OLD /dev/mapper/crypt1"
timeout 20 vgrename -qq "$OLD" lunar_old || t_fail "vgrename"
timeout 20 vgchange -qq -ay lunar_old || t_fail "vgchange"
t_expect msgbox --text "/dev/lunar/home, selected for /home, is no longer there. Nothing was installed. Select the device again in step M."
transfer
t_dialogs_done
t_eq "content of /" "" "$(t_content /dev/lunar/root)"
t_new_dialogs

t_expect msgbox --text "No longer there, so no longer selected in step M: /dev/lunar/home."
select_home /dev/lunar_old/home
i_run_m
t_eq "selection" "/boot / swap /home " "$(printf '%s\n' "${PARTITIONS[@]}" | cut -d: -f2 | tr '\n' ' ')"
i_step_t
i_mounted "$TARGET" /dev/lunar/root
i_mounted "$TARGET/home" /dev/lunar_old/home
t_check "the data in /home" grep -qx marker-4711 "$TARGET/home/marker"
i_umount_target
t_eq "the group of /" "$NEW" "$(lvm_group_of /dev/mapper/crypt0)"

echo "== the group of / renamed by mistake, and the old one to its name"
MBR=$B T_OK=
t_expect msgbox --text 'Changed or no longer there, so no longer selected in step M: /dev/lunar/root, /dev/lunar/swap and /dev/lunar_old/home.'
in_shell "vgrename -qq $NEW lunar_new" 'vgrename -qq lunar_old lunar' 'vgchange -qq -ay lunar'
t_dialogs_done
t_eq "harness: group of /dev/lunar/root" "$OLD" "$(lvs --noheadings -o vg_uuid /dev/lunar/root | tr -d ' ')"
t_check "harness: /dev/lunar/root is not there" test -b /dev/lunar/root
t_eq "ROOT and MBR" "|" "$ROOT|$MBR"
t_eq "T_OK" '\Z1' "$T_OK"
t_eq "selection" /boot "$(printf '%s\n' "${PARTITIONS[@]}" | cut -d: -f2)"
t_pass
