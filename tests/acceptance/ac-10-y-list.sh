# AC-10: what Y lists
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 1500)
t_mkparts "$D" 1 200 200 300 200 300
TINY=${D}p1 EMPTY=${D}p2 ASSIGNED=${D}p3 PV=${D}p4 LOCKED=${D}p5 OPEN=${D}p6
t_ext4_fixture "$ASSIGNED"
t_vg_fixture lunar "$PV"
t_lv_fixture lunar v1 64M
t_luks_fixture "$LOCKED"
t_luks_fixture "$OPEN" "$FIXPASS" crypt0
t_vg_fixture data /dev/mapper/crypt0
t_lv_fixture data d1 64M

PARTITIONS=( "$(t_rec "$ASSIGNED" /srv ext4)" )
block_devices init
block_devices use "$ASSIGNED"
t_e_y cancel
luks_setup
t_dialogs_done
t_done_label "$YTITLE"
# the open device may be named by its partition or by its mapper name
got=$(t_items_of "$YTITLE" | sed "s|^/dev/mapper/crypt0\t|$OPEN\t|" | sort)
want=$(printf '%s\t%s\n' \
  "$EMPTY" "$(t_size_of "$EMPTY"), not encrypted: encrypt it" \
  "$LOCKED" "$(t_size_of "$LOCKED"), encrypted, locked: unlock it" \
  "$OPEN" "$(t_size_of "$OPEN"), encrypted, open (crypt0)" \
  /dev/lunar/v1 "64 MB, not encrypted: encrypt it" | sort)
t_eq "entries of Y" "$want" "$got"
t_new_dialogs

# an open device stays listed when it is assigned in step M
t_luks_fixture "$EMPTY" "$FIXPASS" crypt1
PARTITIONS+=( "$(t_rec /dev/mapper/crypt1 /home ext4)" )
block_devices init
block_devices use /dev/mapper/crypt1
t_e_y cancel
luks_setup
t_dialogs_done
got=$(t_items_of "$YTITLE" | sed -e "s|^/dev/mapper/crypt0\t|$OPEN\t|" -e "s|^/dev/mapper/crypt1\t|$EMPTY\t|" | sort)
t_contains "assigned open device" "$got" "$EMPTY"$'\t'"$(t_size_of "$EMPTY"), encrypted, open (crypt1)"
t_contains "open device used by a group" "$got" "$OPEN"$'\t'"$(t_size_of "$OPEN"), encrypted, open (crypt0)"
t_new_dialogs

# nothing to list
t_teardown
D=$(t_mkdisk 100)
t_mkparts "$D" 1
PARTITIONS=()
block_devices init
t_expect msg --text 'There is nothing to encrypt. Create a partition first (step P).'
t_expect menu --title "$YTITLE" --answer cancel --optional
luks_setup
t_pass
