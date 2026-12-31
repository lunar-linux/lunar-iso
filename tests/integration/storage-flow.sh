# Y (encrypt), G (new group and volumes on crypt0), M (/, /home, swap), step T
# with storage_write_config: crypttab, fstab and dracut match the devices.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 4200)
t_mkparts "$D" 100 rest
BOOTLOADER=grub2

i_y_encrypt "${D}p2"

i_e_new_group lunar /dev/mapper/crypt0
t_e_g lunar
i_e_new_volume lunar root 1
i_e_new_volume lunar home 1
i_e_new_volume lunar swap 1
t_e_group lunar cancel
i_run_g

i_e_assign "${D}p1" ext4 /boot
i_e_assign /dev/lunar/root ext4 /
i_e_assign /dev/lunar/home ext4 /home
i_e_assign /dev/lunar/swap swap
i_run_m

i_step_t

t_eq "volumes" "home root swap " "$(t_lvs_of lunar)"
t_eq "disks of lunar" "/dev/mapper/crypt0 " "$(t_pvs_of lunar)"
t_eq "below crypt0" "${D}p2" "$(t_crypt_dev crypt0)"
i_mounted "$TARGET" /dev/lunar/root
i_mounted "$TARGET/home" /dev/lunar/home
i_mounted "$TARGET/boot" "${D}p1"
t_eq "swap content" swap "$(t_content /dev/lunar/swap)"

i_crypttab_is "crypt0 UUID=$(i_luks_uuid crypt0) none luks,discard,x-initrd.attach"
i_fstab_is \
  "$(i_fstab_line /dev/lunar/root / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line "${D}p1" /boot ext4 defaults,noatime,discard 2)" \
  "$(i_fstab_line /dev/lunar/home /home ext4 defaults,noatime,discard 2)" \
  "$(i_fstab_line /dev/lunar/swap swap swap defaults,discard 0)"
i_dracut_is 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' 'kernel_cmdline+=" rd.lvm.lv=lunar/root "'

# storage_write_config again gives the same files
before=$(cat "$TARGET/etc/crypttab" "$TARGET/etc/dracut.conf.d/02-storage.conf")
storage_write_config >> "$LOG" 2>&1 || t_fail "storage_write_config failed the second time"
t_eq "second storage_write_config" "$before" "$(cat "$TARGET/etc/crypttab" "$TARGET/etc/dracut.conf.d/02-storage.conf")"
i_umount_target
! grep -qF "$FIXPASS" "$LOG" || t_fail "the passphrase is in the log"
t_pass
