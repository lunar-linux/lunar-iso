# AC-32: /boot checks
. "${TESTLIB:?}/lib.sh"
t_need boot_fs_problem

D=$(t_mkdisk 900)
t_mkparts "$D" 200 200 100 100 100
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_ext4_fixture /dev/mapper/crypt0
t_vg_fixture lunar "${D}p2"
t_lv_fixture lunar root 64M
t_lv_fixture lunar boot 64M
t_ext4_fixture "${D}p3"
t_ext4_fixture "${D}p4"
timeout 20 mkfs.vfat "${D}p5" > /dev/null || t_fail "harness: mkfs.vfat"

W_FIX='Use a partition for /boot that isn'\''t encrypted or on LVM.'
W_ADD='Add a separate /boot partition that isn'\''t encrypted or on LVM.'
W_BOOT_LUKS="/boot is encrypted, so the boot loader can't read the kernels in it. $W_FIX"
W_BOOT_LVM="/boot is on LVM, where the boot loader may not find the kernels. $W_FIX"
W_ROOT_LUKS="/ is encrypted, so the boot loader can't read the kernels in /boot. $W_ADD"
W_ROOT_LVM="/ is on LVM, where the boot loader may not find the kernels. $W_ADD"
W_OLD="can't start a system with / on LVM or encrypted. Pick another boot loader (step L): grub2 and systemd-boot can."
W_LILO="lilo $W_OLD"
W_GRUB="grub $W_OLD"

# select_ LOADER bios|uefi ROOTDEV [BOOTDEV BOOTFS]
t_select_()
{
  BOOTLOADER=$1
  t_$2
  ROOT=$3 BOOT=${4:-$3}
  PARTITIONS=( "$(t_rec "$3" / ext4)" )
  [ -z "$4" ] || PARTITIONS+=( "$(t_rec "$4" /boot "$5")" )
  block_devices init
}
t_problem() # WHAT TEXT
{
  t_eq "$1" "$2" "$(t_norm "$(boot_fs_problem)")"
}

t_select_ grub2 bios /dev/mapper/crypt0
t_problem "/ on crypt0, no /boot" "$W_ROOT_LUKS"
t_select_ grub2 bios /dev/lunar/root
t_problem "/ on lunar/root, no /boot" "$W_ROOT_LVM"
t_select_ grub2 bios "${D}p3" /dev/mapper/crypt0 ext4
t_problem "/boot on crypt0" "$W_BOOT_LUKS"
t_select_ systemd uefi "${D}p3" /dev/lunar/boot vfat
t_problem "/boot on lunar/boot" "$W_BOOT_LVM"
t_select_ lilo bios /dev/lunar/root "${D}p4" ext4
t_problem "lilo with / on LVM" "$W_LILO"
t_select_ grub bios /dev/lunar/root "${D}p4" ext4
t_problem "grub with / on LVM" "$W_GRUB"
t_select_ grub bios /dev/mapper/crypt0 "${D}p4" ext4
t_problem "grub with / on LUKS" "$W_GRUB"
t_select_ lilo bios /dev/mapper/crypt0 "${D}p4" ext4
t_problem "lilo with / on LUKS" "$W_LILO"
t_select_ systemd uefi /dev/mapper/crypt0 "${D}p5" vfat
t_problem "/ on crypt0, vfat /boot, systemd-boot" ""
t_select_ none bios /dev/mapper/crypt0
t_problem "no boot loader" ""

# step T
t_step_t() # TEXT
{
  local before
  before=$(t_checksum "$D")
  t_fake_failing_mkfs
  # asked, and No by default, also with confirmations off
  for CONFIRM in on off; do
    t_expect msg --text "$1"
    t_expect yesno --text 'Install anyway?' --answer default
    transfer
    t_dialogs_done
    t_defaultno 'Install anyway?'
    t_eq "[CONFIRM=$CONFIRM] the disk after No" "$before" "$(t_checksum "$D")"
    [ ! -e "$ACC_T/mkfs.log" ] || t_fail "[CONFIRM=$CONFIRM] No, yet a filesystem was made"
    t_new_dialogs
  done
  CONFIRM=on
}
t_select_ grub2 bios /dev/mapper/crypt0
t_step_t "$W_ROOT_LUKS"
t_select_ grub2 bios "${D}p3" /dev/mapper/crypt0 ext4
t_step_t "$W_BOOT_LUKS"

# / on lunar/root on crypt0, plain /boot
cryptsetup close crypt0 || t_fail "harness: close"
timeout 20 vgremove -qq -y lunar && timeout 20 pvremove -qq -y "${D}p2" || t_fail "harness: vgremove"
t_luks_fixture "${D}p2" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
t_select_ grub2 bios /dev/lunar/root "${D}p4" ext4
t_problem "/ on lunar/root on crypt0, plain /boot" ""
t_pass
