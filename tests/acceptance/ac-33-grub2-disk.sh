# AC-33: grub2 disk
. "${TESTLIB:?}/lib.sh"
t_need ask_grub2_disc

A=$(t_mkdisk 400)
t_mkparts "$A" 100 200
B=$(t_mkdisk 400)
t_mkparts "$B" 200 100
t_ext4_fixture "${A}p1"
t_ext4_fixture "${B}p2"
t_vg_fixture lunar "${A}p2" "${B}p1"
timeout 20 lvcreate -qq -y -l 100%FREE -n root lunar || t_fail "harness: lvcreate"

t_suggest() # DISK ROOTDEV
{
  ROOT=$2 BOOT=${A}p1 BOOTLOADER=grub2
  PARTITIONS=( "$(t_rec "${A}p1" /boot ext4)" "$(t_rec "$2" / ext4)" )
  block_devices init
  MBR=''
  t_expect menu --title 'grub2 MBR install' --answer "$1"
  ask_grub2_disc
  t_dialogs_done
  t_eq "suggestion with / on $2" "$1"$'\nC' "$(t_dlog get tags menu 'grub2 MBR install')"
  t_eq "MBR with / on $2" "$1" "$MBR"
  t_new_dialogs
}
t_bios
t_suggest "$A" /dev/lunar/root
t_suggest "$B" "${B}p2"
t_pass
