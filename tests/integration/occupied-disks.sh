# Step G offers locked LUKS partitions and disks of other groups, and gives up
# what is on them only after a question. Step Y erases a locked one.
. "${TESTLIB:?}/../integration/common.sh"
t_need lvm_setup luks_setup lvm_occupied

D=$(t_mkdisk 2000)
t_mkparts "$D" 200 200 200 200 200 200 20
L=${D}p1 A=${D}p2 B=${D}p3 FREE=${D}p4 O=${D}p5 C=${D}p6 SMALL=${D}p7
LIST='Disks for volume group lunar9'
pick() # DEV...
{
  local dev picks=()
  for dev in "$@"; do picks+=( --pick "$dev" ); done
  t_e_g 'New group'
  t_expect input --text 'Name of the new volume group:' --answer lunar9
  t_expect checklist --title "$LIST" "${picks[@]}"
}
run() { t_e_g cancel; block_devices init; lvm_setup; t_dialogs_done; }

t_luks_fixture "$L"
t_luks_fixture "$SMALL" "$FIXPASS"
t_vg_fixture lunar8 "$A" "$B"
t_lv_fixture lunar8 home 100M
t_lv_fixture lunar8 root 250M
t_ext4_fixture /dev/lunar8/home
t_mark_fs /dev/lunar8/home
timeout 20 pvcreate -qq -y "$O" > /dev/null || t_fail "harness: pvcreate"
# an open device is offered itself when it holds a group, not the partition
t_luks_fixture "$C" "$FIXPASS" crypt0
t_vg_fixture lunar7 /dev/mapper/crypt0

LUKSQ="$L is encrypted and locked. Using it here removes the encryption and erases everything on it. To keep the data, answer No and unlock it in step Y. Continue?"
OLDQ="$A is a disk of volume group lunar8, which has the volumes home, root. Using it here deletes lunar8 and everything on it, also on $B. To keep the data, answer No and select the volumes in step M. Continue?"
ORPHANQ="$O contains LVM data. Using it here erases everything on it. Continue?"
SUM=$(t_checksum "$L")

# ---- what is listed, and No, the default, also with confirmations off
for CONFIRM in on off; do
  for CASE in "$L|$LUKSQ" "$A|$OLDQ" "$O|$ORPHANQ"; do
    pick "${CASE%%|*}"
    t_expect yesno --text "${CASE#*|}" --answer default
    run
    t_defaultno "${CASE#*|}"
    ! t_vg_exists lunar9 || t_fail "[$CONFIRM] created after No: $CASE"
    t_eq "[$CONFIRM] entries" "$(printf '%s\n' \
      "$L"$'\t'"$(t_size_of "$L"), encrypted, locked" \
      "$A"$'\t'"$(t_size_of "$A"), in volume group lunar8" \
      "$B"$'\t'"$(t_size_of "$B"), in volume group lunar8" \
      "$FREE"$'\t'"$(t_size_of "$FREE")" \
      "$O"$'\t'"$(t_size_of "$O"), LVM data" \
      /dev/mapper/crypt0$'\t'"$(t_size_of /dev/mapper/crypt0), in volume group lunar7" | sort)" \
      "$(t_dlog get items checklist "$LIST" | sort)"
    t_new_dialogs
  done
done
CONFIRM=on
t_eq "the locked partition after No" "$SUM" "$(t_checksum "$L")"
t_eq "volumes after No" "home root " "$(t_lvs_of lunar8)"
t_check "the data after No" t_has_mark /dev/lunar8/home

# No to the second question: nothing of the first is gone either
pick "$L" "$A"
t_expect yesno --text "$LUKSQ" --answer yes
t_expect yesno --text "$OLDQ" --answer no
run
t_eq "yes, then no: the locked partition" "$SUM" "$(t_checksum "$L")"
t_check "yes, then no: the data" t_has_mark /dev/lunar8/home
t_new_dialogs

# ---- refused while it is used
refused() # MESSAGE
{
  pick "$A"
  t_expect msgbox --text "$1"
  run
  t_eq "volumes after: $1" "home root " "$(t_lvs_of lunar8)"
  ! t_vg_exists lunar9 || t_fail "created in spite of: $1"
  t_new_dialogs
}
PARTITIONS=( "$(t_rec /dev/lunar8/home /home ext4)" )
refused "$A is a disk of volume group lunar8. Volume home is selected in step M (/home). Unassign it there first."
PARTITIONS=()
mkdir -p /work/mnt
timeout 20 mount /dev/lunar8/home /work/mnt || t_fail "harness: mount"
refused "/dev/lunar8/home is mounted on /work/mnt. Unmount it first."
timeout 20 umount /work/mnt
t_luks_fixture /dev/lunar8/root "$FIXPASS" crypt1
refused "Volume root is open as crypt1. Close it first (step Y)."
timeout 20 cryptsetup close crypt1
printf '#!/bin/sh\nexec /usr/sbin/mdadm "$@"\n' > "$ACC_T/bin/mdadm"; chmod +x "$ACC_T/bin/mdadm"
timeout 20 mdadm --create /dev/md100 --run --level=1 --metadata=1.2 --raid-devices=2 /dev/lunar8/root missing \
  2> /dev/null || t_fail "harness: mdadm"
refused "Volume root is used by RAID array md100, which is started. Stop it in a shell first (mdadm --stop /dev/md100)."
timeout 20 mdadm --stop /dev/md100 2> /dev/null || t_fail "harness: mdadm --stop"
timeout 20 wipefs -qa /dev/lunar8/root
RAIDARRAYS=( "md100:1:/dev/lunar8/root:" )
t_e_g lunar8
t_e_group lunar8 'Delete group'
t_expect msgbox --text "Volume root is used by RAID array md100. Remove it there first (step W)."
t_e_group lunar8 cancel
run
t_eq "volumes used by an array" "home root " "$(t_lvs_of lunar8)"
t_new_dialogs
RAIDARRAYS=()
# its own disks are not offered to a group
t_e_g lunar8
t_e_group lunar8 'Add disk'
t_expect checklist --title 'Disks for volume group lunar8' --answer cancel
t_e_group lunar8 cancel
run
t_eq "offered to lunar8" "$(printf '%s\n' "$L" "$FREE" "$O" /dev/mapper/crypt0 | sort)" \
  "$(t_dlog get tags checklist 'Disks for volume group lunar8' | sort)"
t_new_dialogs

# ---- an exported group: how to go on in a shell
timeout 20 vgchange -qq -an lunar8 > /dev/null && timeout 20 vgexport -qq lunar8 > /dev/null || t_fail "harness: vgexport"
pick "$A"
t_expect msgbox --text "$A is a disk of volume group lunar8, which step G can't delete."
run
t_new_dialogs
timeout 20 vgimport -qq lunar8 > /dev/null && timeout 20 vgchange -qq -ay lunar8 > /dev/null || t_fail "harness: vgimport"

# ---- Yes: both disks of lunar8 are asked about once
pick "$L" "$A" "$B" "$O"
t_expect yesno --text "$LUKSQ" --answer yes
t_expect yesno --text "$A is a disk of volume group lunar8" --answer yes
t_expect yesno --text "$ORPHANQ" --answer yes
run
! t_vg_exists lunar8 || t_fail "lunar8 still exists"
t_eq "disks of lunar9" "$L $A $B $O " "$(t_pvs_of lunar9)"
t_check_not "LUKS is still on $L" cryptsetup isLuks "$L"
t_vg_exists lunar7 || t_fail "the group that wasn't picked is gone"
t_new_dialogs

# one of two disks: the whole group goes, the other disk becomes free
t_lv_fixture lunar9 data 100M
t_e_g lunar7
t_e_group lunar7 'Add disk'
t_expect checklist --title 'Disks for volume group lunar7' --pick "$A"
t_expect yesno --text 'Part of volume group lunar7 would not be encrypted. Continue?' --answer yes
t_expect yesno --text "deletes lunar9 and everything on it, also on $L, $B and $O." --answer yes
t_e_group lunar7 cancel
run
! t_vg_exists lunar9 || t_fail "lunar9 still exists"
t_eq "disks of lunar7" "$A /dev/mapper/crypt0 " "$(t_pvs_of lunar7)"
t_eq "what is left on $B" "" "$(t_content "$B")"
t_new_dialogs

# ---- a leftover ext4 signature next to LUKS1, and a damaged LUKS2 header
t_ext4_fixture "$L"
dd if="$L" of=/work/ext4 bs=1024 skip=1 count=1 status=none
printf %s "$FIXPASS" | timeout 30 cryptsetup luksFormat --type luks1 --batch-mode \
  --pbkdf-force-iterations 1000 --key-file=- "$L" || t_fail "harness: LUKS1"
dd if=/work/ext4 of="$L" bs=1024 seek=1 conv=notrunc status=none
t_eq "harness: the leftover is there" 1 "$(wipefs -n --noheadings -O TYPE "$L" | grep -c ext4)"
cp /dev/null /work/erased
cryptsetup() { [ "$1" != erase ] || echo "${*: -1}" >> /work/erased; command cryptsetup "$@"; }
t_luks_fixture "$FREE"
dd if=/dev/urandom of="$FREE" bs=1024 seek=4 count=2 conv=notrunc status=none
dd if=/dev/urandom of="$FREE" bs=1024 seek=20 count=2 conv=notrunc status=none
t_eq "harness: blkid still says LUKS" crypto_LUKS "$(t_content "$FREE")"
t_check_not "harness: the header isn't damaged" command cryptsetup isLuks "$FREE"
pick "$L" "$FREE"
t_expect yesno --text "$LUKSQ" --answer yes
t_expect yesno --text "$FREE is encrypted and locked." --answer yes
run
t_eq "disks with the leftovers" "$L $FREE " "$(t_pvs_of lunar9)"
t_eq "keys destroyed" "$L" "$(cat /work/erased)"
t_new_dialogs
timeout 20 vgremove -qq -y lunar9 > /dev/null && timeout 20 pvremove -qq -y "$L" "$FREE" > /dev/null || t_fail "harness: vgremove"

# ---- step Y erases a locked partition without the passphrase
t_luks_fixture "$L"
SUM=$(t_checksum "$L")
EQ="Erasing removes the encryption and all data on $L. Continue?"
for ANSWER in default yes; do
  t_e_y "$L"
  t_expect menu --has Unlock --has Encrypt --answer Erase
  t_expect yesno --text "$EQ" --answer $ANSWER
  t_e_y cancel
  block_devices init
  CONFIRM=off luks_setup
  t_dialogs_done
  t_defaultno "$EQ"
  [ $ANSWER == yes ] || t_eq "Erase, No" "$SUM" "$(t_checksum "$L")"
  t_new_dialogs
done
t_check_not "Erase, Yes: LUKS is still on $L" cryptsetup isLuks "$L"
t_eq "Erase, Yes: content" "" "$(t_content "$L")"
t_pass
