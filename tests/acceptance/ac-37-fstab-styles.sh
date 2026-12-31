# AC-37: fstab styles
. "${TESTLIB:?}/lib.sh"
t_need fstab_style

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
t_vg_fixture lunar "${D}p1"
t_lv_fixture lunar root 100M
t_ext4_fixture /dev/lunar/root
t_luks_fixture "${D}p2" "$FIXPASS" crypt0
t_ext4_fixture /dev/mapper/crypt0
luks_uuid=$(cryptsetup luksUUID "${D}p2")

for p in "/dev/lunar/root /" "/dev/mapper/crypt0 /home"; do
  IFS=' ' read -r dev mnt <<< "$p"
  uuid=$(blkid -p -s UUID -o value "$dev")
  [ -n "$uuid" ] && [ "$uuid" != "$luks_uuid" ] || t_fail "harness: no filesystem UUID"
  FSTAB_STYLE=DEV
  t_eq "DEV style of $dev" "$dev" "$(fstab_style "$dev" ext4 "$mnt")"
  FSTAB_STYLE=UUID
  t_eq "UUID style of $dev" "UUID=$uuid" "$(fstab_style "$dev" ext4 "$mnt")"
  FSTAB_STYLE=LABEL
  t_eq "LABEL style of $dev" "LABEL=$mnt" "$(fstab_style "$dev" ext4 "$mnt")"
  t_eq "label of the filesystem on $dev" "$mnt" "$(blkid -p -s LABEL -o value "$dev")"
done
t_pass
