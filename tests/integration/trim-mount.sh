# Step T mounts with the options fstab gets: noatime,discard on a disk with
# TRIM, and neither on one without.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 900 1)
NOTRIM=$(t_mkdisk 300 0)
t_mkparts "$D" 100 500 200
t_mkparts "$NOTRIM" 200
BOOTLOADER=none

i_e_assign "${D}p1" vfat /boot
i_e_assign "${D}p2" ext4 /
i_e_assign "${NOTRIM}p1" ext4 /home
i_e_assign "${D}p3" ext4 /srv
i_run_m
i_step_t

opts() { findmnt -rno OPTIONS "$1" | tr ',' '\n'; }
for dir in "$TARGET" "$TARGET/srv"; do
  t_check "$dir: mounted without noatime" grep -qx noatime <<< "$(opts "$dir")"
  t_check "$dir: mounted without discard" grep -qx discard <<< "$(opts "$dir")"
done
t_check "/boot: mounted without noatime" grep -qx noatime <<< "$(opts "$TARGET/boot")"
t_check_not "/boot (vfat): mounted with discard" grep -qx discard <<< "$(opts "$TARGET/boot")"
t_check_not "/home (no TRIM): mounted with discard" grep -qx discard <<< "$(opts "$TARGET/home")"
t_check_not "/home (no TRIM): mounted with noatime" grep -qx noatime <<< "$(opts "$TARGET/home")"

i_fstab_is \
  "$(i_fstab_line "${D}p2" / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line "${D}p1" /boot vfat defaults,noatime 2)" \
  "$(i_fstab_line "${NOTRIM}p1" /home ext4 defaults 2)" \
  "$(i_fstab_line "${D}p3" /srv ext4 defaults,noatime,discard 2)"
t_check_not "a crypttab without LUKS" test -e "$TARGET/etc/crypttab"
t_check_not "dracut settings without LVM or LUKS" test -e "$TARGET/etc/dracut.conf.d/02-storage.conf"
i_umount_target
t_pass
