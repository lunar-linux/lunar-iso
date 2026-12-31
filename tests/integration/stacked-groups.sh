# A group on a LUKS device that lies on a volume of another group: the screens,
# the configuration, and closing the disk in step P.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 3400)
t_mkparts "$D" 100 rest
BOOTLOADER=grub2

i_e_new_group lunar "${D}p2"
t_e_g lunar
i_e_new_volume lunar vol 2
t_e_group lunar cancel
i_run_g
i_y_encrypt /dev/lunar/vol
i_e_new_group lunar1 /dev/mapper/crypt0
t_e_g lunar1
i_e_new_volume lunar1 root 1
t_e_group lunar1 cancel
i_run_g

i_e_assign "${D}p1" ext4 /boot
i_e_assign /dev/lunar1/root ext4 /
i_run_m

i_step_t

i_crypttab_is "crypt0 UUID=$(timeout 10 cryptsetup luksUUID /dev/lunar/vol) none luks,discard,x-initrd.attach"
i_fstab_is \
  "$(i_fstab_line /dev/lunar1/root / ext4 defaults,noatime,discard 1)" \
  "$(i_fstab_line "${D}p1" /boot ext4 defaults,noatime,discard 2)"
i_dracut_is 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' \
  'kernel_cmdline+=" rd.lvm.lv=lunar1/root rd.lvm.lv=lunar/vol "'
i_umount_target
t_mark_fs /dev/lunar1/root

# step P: everything on the disk is closed, top first
block_devices init
STEP=7
t_expect menu --title 'Disk Selection Menu' --answer "$D"
t_expect menu --title 'Partitioning Menu' --answer express_mkpart
t_expect yesno --text "$D holds volume group lunar (vol), volume group lunar1 (root) and encrypted device crypt0. They will be closed first. Continue?" --answer yes
t_expect menu --title "$(t_LAYOUT_TITLE "$D")" --answer cancel
t_expect msgbox --text 'Closed and no longer selected in step M: /dev/lunar1/root.'
partition_discs
t_dialogs_done
t_eq "open when the layout menu appeared" "[]" \
  "$(t_dlog get dm menu "$(t_LAYOUT_TITLE "$D")" | sed 's/^$/[]/')"
t_new_dialogs

t_eq "after Cancel" "lunar-vol " "$(t_dm_names)"
t_eq "selection" "$(t_rec "${D}p1" /boot ext4 | cut -d: -f1,2)" "$(printf '%s\n' "${PARTITIONS[@]}" | cut -d: -f1,2)"
t_eq "ROOT" "" "$ROOT"

# nothing was lost
t_luks_fixture_open /dev/lunar/vol crypt0
timeout 20 vgchange -qq -ay lunar1 || t_fail "lunar1 can't be activated"
t_check "the data on lunar1/root" t_has_mark /dev/lunar1/root
t_pass
