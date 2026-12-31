# Guided encrypted-lvm twice on the same disk, from step P, with a step T
# between: the second run leaves nothing of the first.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 3000)
t_bios
BOOTLOADER=grub2

i_guided() # first|second
{
  block_devices init
  STEP=3
  t_expect menu --title 'Disk Selection Menu' --answer "$D"
  t_expect menu --title 'Partitioning Menu' --answer express_mkpart
  if [ "$1" == second ]; then
    t_expect yesno --text "$D holds volume group lunar (root, swap) and encrypted device crypt0. They will be closed first. Continue?" --answer yes
  fi
  t_e_layout "$D" encrypted-lvm
  if [ "$1" == second ]; then
    t_expect menu --title Passphrase --answer Same
  else
    t_e_pw "$FIXPASS"
    t_e_pw2 "$FIXPASS"
  fi
  t_expect input --text 'Size in GB (1-' --answer 1
  t_e_summary "$D" default
  t_e_any
  partition_discs
  t_dialogs_done
  t_new_dialogs
}

i_guided first
i_step_t
i_umount_target
t_mark_fs /dev/lunar/root
old_uuid=$(i_luks_uuid crypt0)
old_vg=$(lvm_group_of /dev/mapper/crypt0)

i_guided second

t_eq "ROOT" /dev/lunar/root "$ROOT"
t_eq "records" 3 "${#PARTITIONS[@]}"
t_eq "device-mapper devices" "crypt0 lunar-root lunar-swap " "$(t_dm_names)"
t_eq "groups" lunar "$(vgs --noheadings -o vg_name | tr -d ' ' | tr '\n' ' ' | sed 's/ $//')"
t_eq "disks of lunar" "/dev/mapper/crypt0 " "$(t_pvs_of lunar)"
t_eq "volumes" "root swap " "$(t_lvs_of lunar)"
[ "$(lvm_group_of /dev/mapper/crypt0)" != "$old_vg" ] || t_fail "the old group is still there"
[ "$(i_luks_uuid crypt0)" != "$old_uuid" ] || t_fail "the old LUKS header is still there"
for dev in "${D}p2" /dev/lunar/root /dev/lunar/swap; do
  t_eq "old content of $dev" "" "$(t_content "$dev")"
done

i_step_t
i_mounted "$TARGET" /dev/lunar/root
t_check_not "the marker of the first run is still there" test -e "$TARGET/marker"
i_crypttab_is "crypt0 UUID=$(i_luks_uuid crypt0) none luks,discard,x-initrd.attach"
# without the fsck pass (the last field): see guided-fsck-pass.sh
no_pass() { grep . | sed 's/ [0-9]$//' | sort; }
t_eq "fstab" "$(printf '%s\n' \
  "$(i_fstab_line /dev/lunar/root / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line "${D}p2" /boot ext4 defaults,noatime,discard 2)" \
  "$(i_fstab_line /dev/lunar/swap swap swap defaults,discard 0)" | no_pass)" "$(no_pass < "$TARGET/etc/fstab")"
i_dracut_is 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' 'kernel_cmdline+=" rd.lvm.lv=lunar/root "'
i_umount_target
t_pass
