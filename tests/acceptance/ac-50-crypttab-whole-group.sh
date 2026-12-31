# AC-50: crypttab lists every encrypted disk of a used group
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/storage-config.sh"
t_need storage_write_config

# lv_on VG NAME SIZE PV - a volume with its extents on PV only
t_lv_on()
{
  timeout 30 lvcreate -qq -y -L "$3" -n "$2" "$1" "$4" > /dev/null || t_fail "harness: lvcreate $*"
}

# the devices holding the extents of volume VG/LV, without the extent numbers
t_lv_devices()
{
  timeout 20 lvs --noheadings -o devices "$1" 2> /dev/null |
    tr ',' '\n' | sed 's/^ *//; s/([0-9]*)$//' | sort -u | tr '\n' ' '
}

# crypttab is exactly these lines, in this order
t_crypttab_is() # DESCRIPTION LINE...
{
  local what=$1 lines=() i=0 want
  shift
  [ -f "$TARGET/etc/crypttab" ] || t_fail "$what: no crypttab"
  mapfile -t lines < "$TARGET/etc/crypttab"
  t_eq "$what: number of lines ($(cat "$TARGET/etc/crypttab"))" "$#" "${#lines[@]}"
  for want in "$@"; do
    t_eq "$what: line $((i + 1))" "$want" "${lines[i]}"
    i=$((i + 1))
  done
}

# Given
D=$(t_mkdisk 700 1)
t_mkparts "$D" 200 100 100 100
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_luks_fixture "${D}p2" "$FIXPASS" crypt1
t_luks_fixture "${D}p3" "$FIXPASS" crypt2
t_vg_fixture lunar /dev/mapper/crypt0 /dev/mapper/crypt1
t_lv_on lunar root 64M /dev/mapper/crypt0
t_lv_on lunar home 64M /dev/mapper/crypt0
t_ext4_fixture /dev/lunar/root
t_ext4_fixture /dev/lunar/home
t_ext4_fixture "${D}p4"

t_eq "harness: physical volumes of lunar" "/dev/mapper/crypt0 /dev/mapper/crypt1 " "$(t_pvs_of lunar)"
t_eq "harness: volumes of lunar" "home root " "$(t_lvs_of lunar)"
t_eq "harness: devices of lunar/root" "/dev/mapper/crypt0 " "$(t_lv_devices lunar/root)"
t_eq "harness: devices of lunar/home" "/dev/mapper/crypt0 " "$(t_lv_devices lunar/home)"
t_check "harness: crypt2 is not open" timeout 10 cryptsetup status crypt2
t_eq "harness: the device below crypt2" "${D}p3" "$(t_crypt_dev crypt2)"
t_check_not "harness: crypt2 is a physical volume" timeout 20 pvs /dev/mapper/crypt2
for p in p1 p2; do
  [ "$(lsblk -bdno DISC-MAX "$D$p" | tr -d ' ')" != 0 ] || t_fail "harness: no TRIM on $D$p"
done

U0=$(cryptsetup luksUUID "${D}p1") && [ -n "$U0" ] || t_fail "harness: no UUID for crypt0"
U1=$(cryptsetup luksUUID "${D}p2") && [ -n "$U1" ] || t_fail "harness: no UUID for crypt1"

# Then: / and /home on the group
t_select_ /dev/lunar/root / /dev/lunar/home /home
t_write_config
t_crypttab_is "root and home on the group" \
  "crypt0 UUID=$U0 none luks,discard,x-initrd.attach" \
  "crypt1 UUID=$U1 none luks,discard"

# And: a plain / and only lunar/home
t_select_ "${D}p4" / /dev/lunar/home /home
t_write_config
t_crypttab_is "plain root, home on the group" \
  "crypt0 UUID=$U0 none luks,discard" \
  "crypt1 UUID=$U1 none luks,discard"

# And: no volume of the group selected
t_select_ "${D}p4" /
t_write_config
[ ! -e "$TARGET/etc/crypttab" ] ||
  t_fail "a crypttab with no volume of the group selected: $(cat "$TARGET/etc/crypttab")"
t_pass
