# AC-36: RAID below LUKS or LVM
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/storage-config.sh"
t_need storage_write_config

# The array is md100 (the container VM has an md0 of its own, which the
# tests hide); the installer sees only md100, in /proc/mdstat and mdadm
t_array()
{
  t_teardown
  D=$(t_mkdisk 600)
  t_mkparts "$D" 200 200
  timeout 30 /usr/sbin/mdadm --create /dev/md100 --run --assume-clean --metadata=1.2 \
    --level=1 --raid-devices=2 "${D}p1" "${D}p2" > /dev/null 2>&1 || t_fail "harness: mdadm --create"
  [ -b /dev/md100 ] || t_fail "harness: no /dev/md100"
  printf 'Personalities : [raid1]\nmd100 : active raid1 %sp2[1] %sp1[0]\n      203776 blocks super 1.2 [2/2] [UU]\n\nunused devices: <none>\n' \
    "${D##*/}" "${D##*/}" > "$ACC_T/mdstat"
  W_UUID=$(/usr/sbin/mdadm --detail --brief /dev/md100 | grep -o 'UUID=[0-9a-f:]*' | cut -d= -f2)
  [ -n "$W_UUID" ] || t_fail "harness: no array UUID"
}
cat > "$ACC_T/bin/mdadm" << 'FAKE'
#!/bin/bash
for a in "$@"; do
  case $a in
    --create | --stop | --assemble | -C | -S | -A*) exit 1 ;;
    /dev/*) exec /usr/sbin/mdadm "$@" ;;
  esac
done
# a scan (--scan, -Ds, ...) finds this array only
case " $* " in
  *" --scan "* | *" -"*s*) exec /usr/sbin/mdadm --detail --brief /dev/md100 ;;
esac
exit 1
FAKE
chmod +x "$ACC_T/bin/mdadm"
t_faked mdadm

t_raid_config() # WHAT
{
  local raid=$TARGET/etc/dracut.conf.d/02-raid.conf
  grep -qs "^ARRAY .*$W_UUID" "$TARGET/etc/mdadm.conf" || t_fail "$1: mdadm.conf is missing the array"
  [ -f "$raid" ] || t_fail "$1: no 02-raid.conf"
  conf=$(grep -v '^[[:space:]]*#' "$raid")
  t_contains "$1: 02-raid.conf" "$conf" "rd.md.uuid=$W_UUID"
  t_contains "$1: 02-raid.conf" "$conf" 'mdadmconf="yes"'
  t_contains "$1: 02-raid.conf" "$conf" 'force_drivers+=" md_mod "'
}

t_array
t_luks_fixture /dev/md100 "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 64M
t_ext4_fixture /dev/lunar/root
t_select_ /dev/lunar/root /
t_write_config
t_raid_config "/ on lunar/root on crypt0 on md"
[[ $conf != *rd.auto=1* ]] || t_fail "rd.auto=1 with LUKS on the array"

t_array
t_ext4_fixture /dev/md100
t_select_ /dev/md100 /
t_write_config
t_raid_config "/ on md"
t_contains "/ directly on md: 02-raid.conf" "$conf" 'rd.auto=1'
t_pass
