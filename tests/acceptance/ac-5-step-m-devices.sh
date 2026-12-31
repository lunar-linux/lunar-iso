# AC-5: step M lists volumes and opened devices
. "${TESTLIB:?}/lib.sh"

D=$(t_mkdisk 1100)
t_mkparts "$D" 200 300 200 200
t_ext4_fixture "${D}p1"
t_luks_fixture "${D}p2" "$FIXPASS" crypt0
t_vg_fixture lunar /dev/mapper/crypt0
t_lv_fixture lunar root 200M
t_ext4_fixture /dev/lunar/root
t_luks_fixture "${D}p3" "$FIXPASS" crypt1
t_luks_fixture "${D}p4"

got=$(t_targets)
want=$(printf '%s\t%s\n' \
  "${D}p1" "unassigned, size $(t_size_of "${D}p1"), (ext4)" \
  /dev/lunar/root "unassigned, size $(t_size_of /dev/lunar/root), (ext4)" \
  /dev/mapper/crypt1 "unassigned, size $(t_size_of /dev/mapper/crypt1), (unknown)" | sort)
t_eq "entries of step M" "$want" "$got"
t_pass
