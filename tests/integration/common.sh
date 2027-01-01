# Sourced by the integration tests: they chain the real screens on loop devices
# (run them with tests/acceptance/run.sh) and compare what is written with what
# the devices are. The acceptance helpers are used, not changed.
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"

# ---------------------------------------------------------------- screens
# step Y: encrypt each DEV, one after the other, then Done
i_y_encrypt() # DEV...
{
  local dev
  block_devices init
  for dev in "$@"; do
    t_e_y "$dev"
    t_expect yesno --text "Encrypting erases everything on $dev." --answer yes
    if [ -z "$PASSPHRASE" ] && [ "$dev" == "$1" ]; then
      t_e_pw "$FIXPASS"
      t_e_pw2 "$FIXPASS"
    else
      t_expect menu --title Passphrase --answer Same
    fi
    t_expect msgbox --text "$dev is encrypted and open as /dev/mapper/"
  done
  t_e_y cancel
  luks_setup
  t_dialogs_done
  t_new_dialogs
}

# inside the G screen
i_e_new_group() # NAME DEV...
{
  local name=$1 dev picks=()
  shift
  for dev in "$@"; do picks+=( --pick "$dev" ); done
  t_e_g "New group"
  t_expect input --text 'Name of the new volume group:'
  t_expect checklist --title "Disks for volume group $name" "${picks[@]}"
}

i_e_new_volume() # GROUP NAME GB
{
  t_e_group "$1" "New volume"
  t_expect input --text 'Name of the new volume:' --answer "$2"
  t_expect input --text 'Size in GB (1-' --answer "$3"
}

i_run_g()
{
  t_e_g cancel
  block_devices init
  lvm_setup
  t_dialogs_done
  t_new_dialogs
}

# inside step M: assign DEV (TYPED: entered by hand under "New")
i_e_assign() # DEV FS MNT [TYPED]
{
  if [ -n "$4" ]; then
    t_expect menu --title 'Partition Selection Menu' --answer New
    t_expect input --text 'Enter special device node' --answer "$4"
  else
    t_expect menu --title 'Partition Selection Menu' --answer "$1"
  fi
  t_expect menu --title 'Filesystem Selection Menu' --answer "$2"
  [ "$2" == swap ] || t_expect menu --title 'Select a mount point' --answer "$3"
  t_expect yesno --text 'might already be formatted' --answer yes
  [ "$2" == vfat ] || t_expect yesno --text 'Check for errors?' --answer no
}

i_run_m()
{
  t_expect menu --title 'Partition Selection Menu' --answer cancel
  DONE_PARTITIONING=1
  block_devices init
  select_partitions
  t_dialogs_done
  t_new_dialogs
}

# ---------------------------------------------------------------- step T
# the real transfer: filesystems, mounts, fstab and storage_write_config. Only
# what installs packages and boot loaders is left out.
i_stub_later_steps()
{
  local f
  # no swap on a test disk in the kernel of the container VM
  for f in swapon swapoff; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/swap.log"\n' "$f" "$ACC_T" > "$ACC_T/bin/$f"
    chmod +x "$ACC_T/bin/$f"
    t_faked "$f"
  done
  chroot_run() { :; }
  target_progress() { :; }
  # on the new root filesystem, so only after it is mounted
  target_base_dirs()
  {
    mkdir -p "$TARGET"/etc/dracut.conf.d "$TARGET"/etc/lunar/local "$TARGET"/etc/profile.d \
      "$TARGET"/etc/skel "$TARGET"/root "$TARGET"/var/log
  }
  target_install_packages() { :; }
  target_install_moonbase() { :; }
  make_lilo_conf() { :; }
  make_grub_conf() { :; }
  target_enable_by_use() { :; }
  install_bootloader() { :; }
  install_kernels() { :; }
}

i_step_t()
{
  i_stub_later_steps
  STEP=7
  if [ "$BOOTLOADER" == grub2 ] && ! uefi_boot && [ -z "$MBR" ]; then
    t_expect menu --title 'grub2 MBR install' --answer "$(boot_disks "$BOOT")"
  fi
  t_expect msgbox --text 'You should now be ready to install'
  t_expect yesno --text 'Are you ready to install lunar?' --answer yes
  block_devices init
  transfer || t_fail "transfer failed"
  t_dialogs_done
  t_new_dialogs
}

i_umount_target()
{
  cd /
  ! findmnt -rn "$TARGET" > /dev/null || timeout 20 umount -R "$TARGET" || t_fail "harness: umount"
}

# ---------------------------------------------------------------- the files
i_luks_uuid() # NAME: of the header below the open device
{
  local dev
  dev=$(t_crypt_dev "$1")
  [ -n "$dev" ] || t_fail "$1 is not open"
  timeout 10 cryptsetup luksUUID "$dev"
}

i_crypttab_is() # LINE...
{
  t_eq "crypttab" "$(printf '%s\n' "$@")" "$(cat "$TARGET/etc/crypttab" 2>&1)"
}

# the lines of 02-storage.conf without comments
i_dracut_is() # LINE...
{
  t_eq "02-storage.conf" "$(printf '%s\n' "$@")" \
    "$(grep -v '^#' "$TARGET/etc/dracut.conf.d/02-storage.conf" 2>&1)"
}

# a line of fstab, with the UUID blkid reads from the device now
i_fstab_line() # DEV MNT FS OPTS PASS
{
  local uuid
  uuid=$(timeout 10 blkid -p -s UUID -o value "$1")
  [ -n "$uuid" ] || t_fail "no UUID on $1"
  if [ "$3" == swap ]; then
    printf 'UUID=%s\tswap\tswap\t%s\t\t0 %s' "$uuid" "$4" "$5"
  else
    printf 'UUID=%s\t%s\t%s\t%s\t0 %s' "$uuid" "$2" "$3" "$4" "$5"
  fi
}

# fstab holds exactly these lines, in any order
i_fstab_is() # LINE...
{
  t_eq "fstab" "$(printf '%s\n' "$@" | sort)" "$(grep . "$TARGET/etc/fstab" 2>&1 | sort)"
}

i_source_of() { findmnt -rno SOURCE "$1"; }

# DEV is what is mounted on DIR
i_mounted() # DIR DEV
{
  t_eq "device mounted on $1" "$(stat -Lc %t:%T "$2")" "$(stat -Lc %t:%T "$(i_source_of "$1")" 2>&1)"
}
