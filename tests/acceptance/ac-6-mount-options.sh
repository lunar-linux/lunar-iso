# AC-6: mount options follow the disk below
. "${TESTLIB:?}/lib.sh"

t_stack()
{ # TRIM
  D=$(t_mkdisk 600 "$1")
  t_mkparts "$D" 400
  t_luks_fixture "${D}p1" "$FIXPASS" crypt0
  t_vg_fixture lunar /dev/mapper/crypt0
  t_lv_fixture lunar root 200M
  t_ext4_fixture /dev/lunar/root
}

t_stack 1
block_devices init
t_eq "with TRIM" 'defaults,noatime,discard' "$(determine_mount_opts /dev/lunar/root ext4)"
t_teardown
t_stack 0
block_devices init
t_eq "without TRIM" 'defaults' "$(determine_mount_opts /dev/lunar/root ext4)"
t_pass
