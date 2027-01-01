# Unlocking a disk of a group that lacks another one: Y says why its volumes
# are not there.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 400)
t_mkparts "$D" 150 150
t_luks_fixture "${D}p1" "$FIXPASS" crypt0
t_luks_fixture "${D}p2" "$FIXPASS" crypt1
t_vg_fixture data /dev/mapper/crypt0 /dev/mapper/crypt1
t_lv_fixture data home 32M
{ timeout 20 vgchange -qq -an data && cryptsetup close crypt0 && cryptsetup close crypt1; } || t_fail "harness: close"

block_devices init
t_e_y "${D}p1"
t_expect menu --title "${D}p1" --answer Unlock
t_expect password --text "Passphrase for ${D}p1:" --answer "$FIXPASS"
t_expect msgbox --text "${D}p1 is open as"
t_e_y "${D}p2"
t_expect menu --title "${D}p2" --answer Unlock
t_expect msgbox --text "${D}p2 is open as"
t_e_y cancel
luks_setup
t_dialogs_done
t_eq "first disk" "${D}p1 is open as /dev/mapper/crypt0. Volume group data is incomplete, its volumes were not activated." \
  "$(t_dlog get ntext msgbox "${D}p1 is open as")"
t_eq "second disk" "${D}p2 is open as /dev/mapper/crypt1." "$(t_dlog get ntext msgbox "${D}p2 is open as")"
t_check "home is active" test -b /dev/data/home
t_pass
