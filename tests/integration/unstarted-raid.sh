# RAID arrays that were set up in step W but not started: P, M, W and G know
# their members, and "start" refuses one that is used for something else. The
# arrays are only records, and mdadm is a recorder: nothing is created.
. /repo/tests/integration/common.sh

printf '#!/bin/bash\necho "mdadm $*" >> "$ACC_T/mdadm.log"\n[ "$1" != --create ] || echo "md100 : active raid1" >> "$ACC_T/mdstat"\n' \
  > "$ACC_T/bin/mdadm"
chmod +x "$ACC_T/bin/mdadm"
t_faked mdadm
modprobe() { :; }
sleep() { [ "$1" != 2 ] && [ "$1" != 5 ] || return 0; command sleep "$@"; }
created() { cat "$ACC_T/mdadm.log" 2> /dev/null; }

D=$(t_mkdisk 1200)
E=$(t_mkdisk 400)
t_bios
t_mkparts "$D" 100 100 100 rest
t_mkparts "$E" 100 100 rest

arrays() { RAIDARRAYS=( "$@" ); block_devices rescan; }
records() { local IFS=' '; echo "${RAIDARRAYS[*]}"; }
finish() { t_dialogs_done; t_new_dialogs; }
e_w() { t_expect menu --text 'Select an option' --answer "$1"; }
e_add() # DEV, or a name typed by hand
{
  e_w "Add disc"
  if [ -n "$2" ]; then
    t_expect menu --title 'Device Selection Menu' --answer New
    t_expect input --text 'Enter special device node' --answer "$2"
  else
    t_expect menu --title 'Device Selection Menu' --answer "$1"
  fi
}
run_w() { e_w cancel; e_w cancel; raid_setup; finish; }

# ------------------------------------------------------------ partitioning
e_p() # DISK PROGRAM
{
  STEP=3
  t_expect menu --title 'Disk Selection Menu' --answer "$1"
  t_expect menu --title 'Partitioning Menu' --answer "$2"
}
e_gone() { t_expect msgbox --text "After partitioning $1, these are no longer in a RAID array: $2. Add them again in step W if you still want them there."; }

echo "== cfdisk: the same paths exist again"
arrays "md100:1:${D}p1,${E}p1:${D}p2" "md101:1:${D}p3,${E}p2:${E}p3"
e_p "$D" cfdisk
t_expect yesno --text 'Are you certain' --answer yes
e_gone "$D" "${D}p1 (md100), ${D}p2 (md100) and ${D}p3 (md101)"
partition_discs
finish
t_eq "records" "md100:1:${E}p1: md101:1:${E}p2:${E}p3" "$(records)"
t_check "the path is still there" test -b "${D}p1"
t_contains "unused again" " $(block_devices list part | tr '\n' ' ')" " ${D}p1 ${D}p2 ${D}p3 "

echo "== cfdisk: a whole disk, a started array"
arrays "md100:1:$D,${E}p1:" "md101:1:${D}p3:"
printf 'md101 : active raid1\n' >> "$ACC_T/mdstat"
e_p "$D" cfdisk
t_expect yesno --text 'Are you certain' --answer yes
e_gone "$D" "$D (md100)"
partition_discs
finish
: > "$ACC_T/mdstat"
t_eq "records" "md100:1:${E}p1: md101:1:${D}p3:" "$(records)"

echo "== a guided layout: cancel, refused, failed, done"
arrays "md100:1:${D}p1,${E}p1:${D}p2"
before=$(records)
e_p "$D" express_mkpart
t_e_layout "$D" cancel
partition_discs
finish
t_eq "cancel at the layout" "$before" "$(records)"
e_p "$D" express_mkpart
t_e_layout "$D" standard
t_e_summary "$D" no
partition_discs
finish
t_eq "cancel at the summary" "$before" "$(records)"

t_ext4_fixture "${D}p4"
mkdir -p /work/held
mount "${D}p4" /work/held || t_fail "harness: mount"
e_p "$D" express_mkpart
t_expect msgbox --text "$D can't be erased: ${D}p4 is mounted on /work/held. Unmount it first."
partition_discs
finish
umount /work/held
t_eq "refused" "$before" "$(records)"

printf '#!/bin/sh\necho "parted: simulated failure" >&2\nexit 1\n' > "$ACC_T/bin/parted"
chmod +x "$ACC_T/bin/parted"
t_faked parted
e_p "$D" express_mkpart
t_e_layout "$D" standard
t_e_summary "$D" yes
t_expect msgbox --text "Partitioning $D failed"
e_gone "$D" "${D}p1 (md100) and ${D}p2 (md100)"
partition_discs
finish
rm "$ACC_T/bin/parted"; hash -r
t_eq "failed" "md100:1:${E}p1:" "$(records)"

arrays "$before"
e_p "$D" express_mkpart
t_e_layout "$D" standard
t_e_summary "$D" yes
e_gone "$D" "${D}p1 (md100) and ${D}p2 (md100)"
partition_discs
finish
t_eq "done" "md100:1:${E}p1:" "$(records)"
t_check "the path exists again" test -b "${D}p1"
t_eq "the selection of the layout" "$D" "$(part_disk "$ROOT")"

# ------------------------------------------------------------- M, W and G
echo "== M doesn't take a member"
t_mkparts "$D" 100 100 100 rest
PARTITIONS=()
partition_update_targets
arrays "md100:1:${D}p1,${E}p1:${D}p2"
ln -s "${D}p2" "$ACC_T/spare"
mknod "$ACC_T/node" b $(stat -Lc '%Hr %Lr' "${D}p1" | tr ' ' '\n') || t_fail "harness: mknod"
for typed in "${D}p1" "$ACC_T/node" "$ACC_T/spare"; do
  name=${D}p1
  [ "$typed" != "$ACC_T/spare" ] || name=${D}p2
  t_expect menu --title 'Partition Selection Menu' --answer New
  t_expect input --text 'Enter special device node' --answer "$typed"
  t_expect msgbox --text "$name is used by RAID array md100. Remove it there first."
done
t_expect menu --title 'Partition Selection Menu' --answer cancel
DONE_PARTITIONING=1
select_partitions
t_dialogs_done
listed=$(t_dlog get items menu 'Partition Selection Menu' | cut -f1 | sort -u | tr '\n' ' ')
t_eq "listed in M" "${D}p3 ${D}p4 ${E}p2 ${E}p3 New " "$(tr ' ' '\n' <<< "$listed" | grep -v '^/dev/md' | grep . | tr '\n' ' ')"
t_eq "nothing selected" 0 "${#PARTITIONS[@]}"
t_new_dialogs

# one that is selected all the same is listed, to unassign it
PARTITIONS=( "${D}p2:/srv:ext4:defaults:2::-F:yes" )
t_contains "a selected member" "$(menu_list_targets)" "${D}p2"
PARTITIONS=()

echo "== removed in W: M takes it, and W no longer"
e_w md100
e_w "${D}p1"
t_expect msgbox --text "Deleted ${D}p1 from this RAID array."
run_w
i_e_assign "${D}p1" ext4 /srv
i_run_m
for typed in "${D}p1" "$ACC_T/node" "$D"; do
  e_w md100
  e_add - "$typed"
  name=$typed
  [ "$typed" != "$ACC_T/node" ] || name=${D}p1
  t_expect msgbox --text "Device $name is already in use!"
  e_w cancel
done
e_w cancel
raid_setup
t_dialogs_done
t_eq "offered in W" "" "$(t_dlog get items menu 'Device Selection Menu' | cut -f1 | grep -xE "$D|${D}p1|${D}p2|$E|${E}p1")"
t_contains "offered in W" "$(t_dlog get items menu 'Device Selection Menu')" "${D}p3"
t_new_dialogs
t_eq "the array" "md100:1:${E}p1:${D}p2" "$(records)"

echo "== G doesn't offer a partition on a member"
PARTITIONS=()
partition_update_targets
arrays "md100:1:$E:"
t_eq "candidates" "${D}p1 ${D}p2 ${D}p3 ${D}p4 " "$(lvm_candidates | cut -d: -f1 | tr '\n' ' ')"

# --------------------------------------------------------------- contents
echo "== W refuses LUKS and LVM"
t_luks_fixture "${D}p1"
t_vg_fixture lunar "${D}p2"
timeout 20 pvcreate -qq -y "${E}p2" || t_fail "harness: pvcreate"
mdadm_real() { timeout 30 /usr/sbin/mdadm "$@" > /dev/null 2>&1; }
sums() { for p in "${D}p1" "${D}p2" "${E}p2"; do t_checksum "$p"; done; }
sum=$(sums)
LUKS="${D}p1 is encrypted (LUKS). Erase it in step Y first: unlock it, or encrypt it again if you don't have the passphrase, then choose Erase."
LVM="${D}p2 is a disk of volume group lunar. Delete the group in step G first, which erases all its volumes."
ORPHAN="${E}p2 holds LVM data. Erase it in a shell first (wipefs -a ${E}p2)."
arrays "md100:1::"
e_w md100
e_add - "${D}p1"; t_expect msgbox --text "$LUKS"
e_add - "${D}p2"; t_expect msgbox --text "$LVM"
e_add - "${E}p2"; t_expect msgbox --text "$ORPHAN"
# a whole disk is in the list
e_add "$E"; t_expect msgbox --text "$E can't be used: $ORPHAN"
run_w
t_eq "no members" "md100:1::" "$(records)"

echo "== old RAID metadata: typed, it is accepted"
mdadm_real --create /dev/md100 --run --assume-clean --metadata=1.2 --level=1 --raid-devices=2 "${D}p3" missing ||
  t_fail "harness: mdadm --create"
mdadm_real --stop /dev/md100 || t_fail "harness: mdadm --stop"
t_eq "harness: content" linux_raid_member "$(t_content "${D}p3")"
e_w md100
e_add - "${D}p3"
run_w
t_eq "accepted" "md100:1:${D}p3:" "$(records)"

# ------------------------------------------------------------------ start
refused() # DESCRIPTION MESSAGE
{
  e_w md100
  e_w start
  t_expect menu --title 'Choose metadata version'
  t_expect msgbox --text "RAID array md100 was not started: $2"
  run_w
  t_eq "$1: mdadm" "" "$(created)"
}
echo "== start refuses"
arrays "md100:1:${D}p3,${D}p9:"
refused "gone" "${D}p9 no longer exists. Remove it from the array."
arrays "md100:1:${D}p3,${D}p1:"
refused LUKS "${D}p1 is encrypted (LUKS). Remove ${D}p1 from the array first. Then erase ${D}p1 in step Y: unlock it, or encrypt it again if you don't have the passphrase, then choose Erase."
arrays "md100:1:${D}p3:${D}p2"
refused "LVM on a spare" "$LVM"
t_eq "the data" "$sum" "$(sums)"
t_ext4_fixture "${E}p3"
mount "${E}p3" /work/held || t_fail "harness: mount"
arrays "md100:1:${D}p3,${E}p3:"
refused mounted "${E}p3 is mounted on /work/held. Unmount it first."
umount /work/held
PARTITIONS=( "${E}p3:/srv:ext4:defaults:2::-F:yes" )
refused selected "${E}p3 is selected in step M (/srv). Unassign it there first."
PARTITIONS=()
lsblk() { command lsblk "$@" | if [[ $* == *MOUNTPOINTS* ]]; then sed "s|^${E}p3 .*|& [SWAP]|"; else cat; fi; }
refused swap "${E}p3 is used as swap. Turn it off first (swapoff ${E}p3)."
unset -f lsblk

echo "== and starts what is unused"
e_w md100
e_w start
t_expect menu --title 'Choose metadata version'
t_expect msgbox --text 'Initialization of md100 succeeded'
e_w cancel
raid_setup
finish
t_eq "mdadm" "mdadm --create --run --bitmap=internal --metadata=1.2 --level 1 -n 2 -x 0 /dev/md100 ${D}p3 ${E}p3" "$(created)"
t_pass
