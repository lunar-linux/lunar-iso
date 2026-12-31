# AC-34: crypttab
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/storage-config.sh"
t_need storage_write_config

t_fixtures() # TRIM
{
  t_teardown
  D=$(t_mkdisk 700 "$1")
  t_mkparts "$D" 200 100 100 100
  t_luks_fixture "${D}p1" "$FIXPASS" crypt0
  t_vg_fixture lunar /dev/mapper/crypt0
  t_lv_fixture lunar root 64M
  t_ext4_fixture /dev/lunar/root
  t_luks_fixture "${D}p2" "$FIXPASS" crypt1
  t_ext4_fixture /dev/mapper/crypt1
  t_luks_fixture "${D}p3" "$FIXPASS" crypt2
  t_ext4_fixture "${D}p4"
  U0=$(cryptsetup luksUUID "${D}p1")
  U1=$(cryptsetup luksUUID "${D}p2")
}
t_tab() { cat "$TARGET/etc/crypttab" 2> /dev/null || echo "(no crypttab)"; }

t_fixtures 1
[ "$(lsblk -bdno DISC-MAX "${D}p1" | tr -d ' ')" != 0 ] || t_fail "harness: no TRIM on the loop disk"
t_select_ /dev/lunar/root / /dev/mapper/crypt1 /home
t_write_config
t_eq "crypttab" "crypt0 UUID=$U0 none luks,discard,x-initrd.attach"$'\n'"crypt1 UUID=$U1 none luks,discard" "$(t_tab)"

t_select_ "${D}p4" / /dev/mapper/crypt1 /usr
t_write_config
t_eq "crypttab with LUKS below /usr" "crypt1 UUID=$U1 none luks,discard,x-initrd.attach" "$(t_tab)"

t_select_ "${D}p4" /
t_write_config
[ ! -e "$TARGET/etc/crypttab" ] || t_fail "a crypttab without LUKS in use: $(t_tab)"

t_fixtures 0
t_eq "harness: DISC-MAX" 0 "$(lsblk -bdno DISC-MAX "${D}p1" | tr -d ' ')"
t_select_ /dev/lunar/root / /dev/mapper/crypt1 /home
t_write_config
t_eq "crypttab without TRIM" "crypt0 UUID=$U0 none luks,x-initrd.attach"$'\n'"crypt1 UUID=$U1 none luks" "$(t_tab)"
t_pass
