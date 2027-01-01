# grub2 under BIOS must not go to a disk chosen for another / or /boot: step T
# asks again then, before it changes anything, and only then.
. /repo/tests/integration/common.sh

A=$(t_mkdisk 1500)
B=$(t_mkdisk 1500)
t_bios
BOOTLOADER=grub2
MENU='grub2 MBR install'

guided() # DISK
{
  block_devices init
  STEP=3
  t_expect menu --title 'Disk Selection Menu' --answer "$1"
  t_expect menu --title 'Partitioning Menu' --answer express_mkpart
  t_e_layout "$1" standard
  t_e_summary "$1" default
  partition_discs
  t_dialogs_done
  t_new_dialogs
}

t_ready()
{
  t_expect msgbox --text 'You should now be ready to install'
  t_expect yesno --text 'Are you ready to install lunar?' --answer "$1"
}

run_t() # what was expected
{
  STEP=7
  transfer
  t_dialogs_done
  t_new_dialogs
}

i_stub_later_steps
guided "$A"
t_expect menu --title "$MENU" --answer "$A"
ask_grub2_disc
t_dialogs_done
t_new_dialogs
t_eq "step L" "$A" "$MBR"

echo "== nothing changed"
t_ready no
run_t
t_eq "MBR" "$A" "$MBR"

echo "== another disk, cancelled"
guided "$B"
for how in cancel empty; do
  if [ $how == cancel ]; then
    t_expect menu --title "$MENU" --answer cancel
  else
    t_expect menu --title "$MENU" --answer C
    t_expect input --text 'Please enter a device' --answer ''
  fi
  t_expect msgbox --text 'No disk was chosen for grub2, so nothing was installed. Choose step T again, or pick another boot loader in step L.'
  run_t
  t_eq "$how: content of /" "" "$(t_content "$ROOT")"
  t_check_not "$how: something is mounted" findmnt -rn "$TARGET"
done

echo "== another disk"
t_expect menu --title "$MENU" --answer "$B"
t_ready yes
run_t
t_eq "MBR" "$B" "$MBR"
i_mounted "$TARGET" "${B}p3"
i_umount_target
t_ready yes
run_t
i_umount_target

echo "== another /, in step M"
t_expect menu --title 'Partition Selection Menu' --answer "$ROOT"
t_expect msgbox --text 'Unassigned partition'
i_e_assign "${A}p3" ext4 /
i_run_m
t_expect menu --title "$MENU" --answer "$A"
t_ready no
run_t
t_eq "MBR" "$A" "$MBR"

echo "== not asked: UEFI, another boot loader"
MBR=
for BOOTLOADER in none grub2; do
  [ $BOOTLOADER == none ] || t_uefi
  PARTITIONS=( "$(t_rec "${B}p2" /boot vfat)" "$(t_rec "${B}p3" / ext4)" )
  t_ready no
  run_t
done
t_pass
