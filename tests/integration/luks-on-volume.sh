# LUKS on LVM: G makes a volume, Y encrypts it, M selects the opened device,
# step T writes the configuration.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 2300)
t_mkparts "$D" 100 rest
BOOTLOADER=grub2

i_e_new_group lunar "${D}p2"
t_e_g lunar
i_e_new_volume lunar root 1
t_e_group lunar cancel
i_run_g

i_y_encrypt /dev/lunar/root

i_e_assign "${D}p1" ext4 /boot
i_e_assign /dev/mapper/crypt0 ext4 /
i_run_m
t_eq "ROOT" /dev/mapper/crypt0 "$ROOT"

i_step_t

t_eq "below crypt0" "$(stat -Lc %t:%T /dev/lunar/root)" "$(stat -Lc %t:%T "$(t_crypt_dev crypt0)")"
i_mounted "$TARGET" /dev/mapper/crypt0
i_crypttab_is "crypt0 UUID=$(timeout 10 cryptsetup luksUUID /dev/lunar/root) none luks,discard,x-initrd.attach"
i_fstab_is \
  "$(i_fstab_line /dev/mapper/crypt0 / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line "${D}p1" /boot ext4 defaults,noatime,discard 2)"
i_dracut_is 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' 'kernel_cmdline+=" rd.lvm.lv=lunar/root "'
i_umount_target
t_pass
