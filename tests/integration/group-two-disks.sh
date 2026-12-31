# An encrypted group over two disks, / and /home only on crypt0: crypttab lists
# both disks, and / can be activated as the initramfs has it, with crypt0 only.
. /repo/tests/integration/common.sh

A=$(t_mkdisk 3400)
B=$(t_mkdisk 200)
t_mkparts "$A" rest
t_mkparts "$B" rest

i_y_encrypt "${A}p1" "${B}p1"
t_eq "below crypt0" "${A}p1" "$(t_crypt_dev crypt0)"
t_eq "below crypt1" "${B}p1" "$(t_crypt_dev crypt1)"

i_e_new_group lunar /dev/mapper/crypt0 /dev/mapper/crypt1
t_e_g lunar
i_e_new_volume lunar root 1
i_e_new_volume lunar home 1
t_e_group lunar cancel
i_run_g
t_eq "disks of lunar" "/dev/mapper/crypt0 /dev/mapper/crypt1 " "$(t_pvs_of lunar)"
t_eq "disks with volumes on them" "/dev/mapper/crypt0 " \
  "$(lvs --noheadings -o devices lunar | sed 's/^ *//; s/([0-9]*) *$//' | sort -u | tr '\n' ' ')"

i_e_assign /dev/lunar/root ext4 /
i_e_assign /dev/lunar/home ext4 /home
i_run_m

BOOTLOADER=none
i_step_t

U0=$(i_luks_uuid crypt0) U1=$(i_luks_uuid crypt1)
[ "$U0" != "$U1" ] || t_fail "harness: one UUID for both"
i_crypttab_is "crypt0 UUID=$U0 none luks,discard,x-initrd.attach" "crypt1 UUID=$U1 none luks,discard"
i_fstab_is \
  "$(i_fstab_line /dev/lunar/root / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line /dev/lunar/home /home ext4 defaults,noatime,discard 2)"
i_dracut_is 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' 'kernel_cmdline+=" rd.lvm.lv=lunar/root "'
i_umount_target

# at boot the initramfs opens only what has x-initrd.attach
t_mark_fs /dev/lunar/root
vgchange -qq -an lunar && cryptsetup close crypt0 && cryptsetup close crypt1 || t_fail "harness: closing"
t_luks_fixture_open "${A}p1" crypt0
timeout 20 lvchange -qq -ay lunar/root || t_fail "lunar/root can't be activated with crypt0 only"
t_check "the data of / with crypt0 only" t_has_mark /dev/lunar/root
t_pass
