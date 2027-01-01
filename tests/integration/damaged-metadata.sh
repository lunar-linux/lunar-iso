# LVM prints "Retrying metadata scan." on stdout when the metadata of a group
# is damaged. That must not count as an answer about the other disks, and the
# damaged disk can be erased in step P.
. /repo/tests/integration/common.sh

A=$(t_mkdisk 1500); t_mkparts "$A" 100
B=$(t_mkdisk 1500); t_mkparts "$B" 100
C=$(t_mkdisk 200); t_mkparts "$C" 150
t_vg_fixture good "${C}p1"
GOOD=$(lvm_group_of "${C}p1")
t_vg_fixture data "${A}p1"
t_lv_fixture data home 32M
timeout 20 vgchange -qq -an data || t_fail "harness: vgchange"

python3 - "${A}p1" << 'PY' || t_fail "harness: damaging the metadata"
import struct, sys
f = open(sys.argv[1], 'r+b')
f.seek(4096)
h = f.read(512)
assert h[4:20] == b' LVM2 x[5A%r0N*>'
start = struct.unpack_from('<Q', h, 24)[0]
off = struct.unpack_from('<Q', h, 40)[0]
f.seek(start + off + 100)
f.write(b'#' * 16)
PY
t_contains "harness: stdout of LVM" "$(lvs --noheadings -o lv_path 2> /dev/null)" "Retrying metadata scan."

t_eq "group of a plain partition" "" "$(lvm_group_of "${B}p1")"
t_eq "group of the healthy one" "$GOOD" "$(lvm_group_of "${C}p1")"

echo "== Y and G"
block_devices init
t_contains "Y's list" "$(luks_list_devices | paste - - | cut -f1)" "${B}p1"
t_e_g good
t_e_group good cancel
i_run_g
t_eq "groups offered" $'good\nNew group' "$(lvm_groups | cut -d: -f2; echo 'New group')"

echo "== M, typed by hand"
i_e_assign - ext4 /srv "${B}p1"
i_run_m
t_eq "selected" "${B}p1" "${PARTITIONS[0]%%:*}"

in_p() # DISK PROGRAM
{
  block_devices init
  STEP=3
  t_expect menu --title 'Disk Selection Menu' --answer "$1"
  t_expect menu --title 'Partitioning Menu' --answer "$2"
}
guided() # DISK
{
  in_p "$1" express_mkpart
  t_e_layout "$1" standard
  t_e_summary "$1" default
  partition_discs
  t_dialogs_done
  t_new_dialogs
  t_eq "guided layout on $1: /" "$1" "$(boot_disks "$ROOT")"
}

echo "== P"
for disk in "$B" "$A"; do
  rm -f "$ACC_T/cfdisk.ran"
  cfdisk() { echo "$1" > "$ACC_T/cfdisk.ran"; }
  in_p "$disk" cfdisk
  t_expect yesno --text 'Are you certain that you want to run cfdisk' --answer yes
  # what was selected on the disk before goes without a question
  partition_discs
  t_dialogs_done
  t_new_dialogs
  t_eq "cfdisk ran" "$disk" "$(cat "$ACC_T/cfdisk.ran" 2>&1)"
  guided "$disk"
done
t_eq "LVM after the damaged disk is erased" good "$(vgs --noheadings -o vg_name 2>&1 | tr -d ' ')"
t_pass
