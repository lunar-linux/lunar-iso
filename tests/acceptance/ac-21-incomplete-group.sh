# AC-21: incomplete groups
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

A=$(t_mkdisk 300)
t_mkparts "$A" 200
B=$(t_mkdisk 300)
t_mkparts "$B" 200
t_vg_fixture data "${A}p1" "${B}p1"
# one volume wholly on the remaining disk, one across both
timeout 20 lvcreate -qq -y -L 64M -n first data "${A}p1" || t_fail "harness: lvcreate first"
timeout 20 lvcreate -qq -y -l 100%FREE -n second data || t_fail "harness: lvcreate second"
timeout 20 vgchange -qq -an data || t_fail "harness: vgchange"

# remove the second disk
f=$(awk -v d="$B" '$1 == d { print $2 }' "$ACC_T/loops")
losetup -d "$B" || t_fail "harness: detach"
rm -f "$f"
grep -v "^$B " "$ACC_T/loops" > "$ACC_T/loops.new"; mv "$ACC_T/loops.new" "$ACC_T/loops"
grep -vx "$B" "$ACC_T/disks" > "$ACC_T/disks.new"; mv "$ACC_T/disks.new" "$ACC_T/disks"
t_lvm_conf

block_devices init
t_e_g data
t_expect msg --text "Volume group data is incomplete, a disk is missing. It can't be changed here."
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "entry of the incomplete group" $'data\tincomplete, a disk is missing' \
  "$(t_dlog withtag data items | grep '^data')"
got=$(t_targets)
[[ $got != */dev/data/* && $got != */dev/mapper/data* ]] || t_fail "step M lists volumes of the incomplete group: $got"
t_pass
