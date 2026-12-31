# AC-35: dracut configuration
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/storage-config.sh"
t_need storage_write_config

t_disk()
{
  t_teardown
  D=$(t_mkdisk 600)
  t_mkparts "$D" 250 200
}
t_crypt() { t_luks_fixture "$1" "$FIXPASS" crypt0; }

# expect_lines ROW [LINE...] - no LINE: the file does not exist
t_expect_lines()
{
  local row=$1 f=$TARGET/etc/dracut.conf.d/02-storage.conf
  shift
  t_write_config
  if [ $# -eq 0 ]; then
    [ ! -e "$f" ] || t_fail "$row: 02-storage.conf exists: $(cat "$f")"
    return
  fi
  [ -f "$f" ] || t_fail "$row: no 02-storage.conf"
  t_eq "$row" "$(printf '%s\n' "$@" | sort)" \
    "$(grep -vE '^[[:space:]]*(#|$)' "$f" | sort)"
}
FIRST=( 'add_dracutmodules+=" crypt systemd-cryptsetup lvm "' 'kernel_cmdline+=" rd.lvm.lv=lunar/root "' )
CRYPT='add_dracutmodules+=" crypt systemd-cryptsetup "'
LVM='add_dracutmodules+=" lvm "'

t_disk
t_crypt "${D}p1"
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
t_select_ /dev/lunar/root /
t_expect_lines "/ on lunar/root on crypt0" "${FIRST[@]}"

t_disk
t_crypt "${D}p1"
t_select_ /dev/mapper/crypt0 /
t_expect_lines "/ on crypt0" "$CRYPT"

t_disk
t_vg_fixture lunar "${D}p1"
t_lv_fixture lunar root 100M
t_crypt /dev/lunar/root
t_select_ /dev/mapper/crypt0 /
t_expect_lines "/ on crypt0 on lunar/root" "${FIRST[@]}"

t_disk
t_vg_fixture lunar "${D}p1"
t_lv_fixture lunar root 64M
t_lv_fixture lunar usr 64M
t_select_ /dev/lunar/root / /dev/lunar/usr /usr
t_expect_lines "/ and /usr on LVM" "$LVM" 'kernel_cmdline+=" rd.lvm.lv=lunar/root rd.lvm.lv=lunar/usr "'

t_disk
t_vg_fixture lunar "${D}p2"
t_lv_fixture lunar home 64M
t_select_ "${D}p1" / /dev/lunar/home /home
t_expect_lines "/ plain, /home on lunar/home" "$LVM"

t_disk
t_crypt "${D}p2"
t_select_ "${D}p1" / /dev/mapper/crypt0 /home
t_expect_lines "/ plain, /home on crypt0" "$CRYPT"

t_disk
t_select_ "${D}p1" / "${D}p2" /home
t_expect_lines "no LVM or LUKS"
t_pass
