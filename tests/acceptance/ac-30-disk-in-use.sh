# AC-30: partitioning a disk in use
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need partition_discs luks_setup express_mkpart

D=$(t_mkdisk 600)
t_mkparts "$D" 300
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
t_lv_fixture lunar home 64M
t_ext4_fixture /dev/lunar/root
t_mark_fs /dev/lunar/root

W_CLOSED='They will be closed first.'
W_QD="$D holds volume group lunar (home, root) and encrypted device crypt0. $W_CLOSED Continue?"

# step P: run TOOL on DISK, ANSWER to the in-use question (none: not asked)
t_step_p() # TOOL DISK [ANSWER]
{
  STEP=3
  block_devices init
  rm -f "$ACC_T/cfdisk.log"
  t_expect menu --title 'Disk Selection Menu' --answer "$2"
  t_expect menu --title 'Partitioning Menu' --answer "$1"
  t_expect yesno --text 'Are you certain that you want to run' --answer yes --optional --group p
  [ -z "$3" ] || t_expect yesno --text "$W_CLOSED" --answer "$3" --group p
}
t_run_p() { partition_discs; t_dialogs_done; }
t_all_open()
{
  t_dm_exists crypt0 || t_fail "$1: crypt0 was closed"
  t_dm_exists lunar-root && t_dm_exists lunar-home || t_fail "$1: group lunar was deactivated"
}

# No: nothing is closed and the tool does not start; asked also with
# confirmations off
for CONFIRM in on off; do
  t_step_p cfdisk "$D" default
  t_run_p
  t_eq "question" "$W_QD" "$(t_dlog get ntext yesno "$W_CLOSED")"
  t_defaultno "$W_CLOSED"
  [ ! -e "$ACC_T/cfdisk.log" ] || t_fail "No, yet cfdisk was started"
  t_all_open "No (cfdisk)"
  t_new_dialogs

  t_step_p express_mkpart "$D" default
  t_run_p
  t_eq "question before the guided layout" "$W_QD" "$(t_dlog get ntext yesno "$W_CLOSED")"
  t_all_open "No (guided)"
  t_new_dialogs
done
CONFIRM=on

# Yes: closed before the tool runs
t_step_p cfdisk "$D" yes
t_run_p
[ -e "$ACC_T/cfdisk.log" ] || t_fail "Yes, yet cfdisk was not started"
t_eq "devices open on $D when cfdisk started" "" \
  "$(sed -n 's/^holders: *//p' "$ACC_T/cfdisk.log" | tr -d ' ')"
! grep -Eq '^dm:.* (crypt0|lunar-)' "$ACC_T/cfdisk.log" ||
  t_fail "still open when cfdisk started: $(grep '^dm:' "$ACC_T/cfdisk.log")"
t_new_dialogs
# cfdisk changed nothing: locked, with its data
block_devices init
t_e_y cancel
luks_setup
t_dialogs_done
t_contains "entries of Y" "$(t_items_of "$YTITLE")" "${D}p1"$'\t'"$(t_size_of "${D}p1"), encrypted, locked: unlock it"
t_new_dialogs
t_luks_fixture_open "${D}p1" crypt0
timeout 20 vgchange -qq -ay lunar || t_fail "harness: vgchange"
t_check "the data is gone" t_has_mark /dev/lunar/root

t_step_p express_mkpart "$D" yes
t_expect menu --title "$(t_LAYOUT_TITLE "$D")" --answer cancel
t_run_p
open=$(t_dlog get dm menu "$(t_LAYOUT_TITLE "$D")")
! grep -Eq '^(crypt0|lunar-)' <<< "$open" || t_fail "still open when the guided layout started: $open"
t_new_dialogs

# a group on an unencrypted partition is active again after cfdisk
E=$(t_mkdisk 600)
t_mkparts "$E" 200 200
t_vg_fixture data "${E}p1"
t_lv_fixture data d1 64M
t_step_p cfdisk "$E" yes
t_run_p
q=$(t_dlog get ntext yesno "$W_CLOSED")
[[ $q == "$E holds volume group data (d1). "* && $q == *"Continue?" ]] || t_fail "question for a plain group: $q"
[ -e "$ACC_T/cfdisk.log" ] || t_fail "cfdisk was not started on $E"
! grep -q '^dm:.* data-d1' "$ACC_T/cfdisk.log" || t_fail "data was still active when cfdisk started"
t_dm_exists data-d1 || t_fail "group data was not activated again after cfdisk"
t_new_dialogs

# a group that also has a disk elsewhere
t_dm_exists crypt0 || t_luks_fixture_open "${D}p1" crypt0
timeout 20 vgchange -qq -ay lunar || t_fail "harness: vgchange"
timeout 20 vgextend -qq -y lunar "${E}p2" > /dev/null || t_fail "harness: vgextend"
t_step_p cfdisk "$D" default
t_run_p
t_eq "question with a second disk" \
  "$D holds volume group lunar (home, root) and encrypted device crypt0. $W_CLOSED Volume group lunar also uses ${E}p2: erasing $D can destroy all its volumes. Continue?" \
  "$(t_dlog get ntext yesno "$W_CLOSED")"
[ ! -e "$ACC_T/cfdisk.log" ] || t_fail "No, yet cfdisk was started"
t_all_open "No (second disk)"
t_new_dialogs

# nothing in use: no such question
F=$(t_mkdisk 200)
t_mkparts "$F" 100
t_ext4_fixture "${F}p1"
t_step_p cfdisk "$F"
t_run_p
[ -e "$ACC_T/cfdisk.log" ] || t_fail "cfdisk was not started on a disk with nothing in use"
t_pass
