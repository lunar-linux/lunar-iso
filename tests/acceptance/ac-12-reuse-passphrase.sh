# AC-12: reusing the passphrase
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200
P=${D}p1 S=${D}p2
block_devices init

t_e_y "$P"
t_expect yesno --text "Encrypting erases everything on $P. Continue?" --answer yes
t_e_pw lunar123
t_e_pw2 lunar123
t_expect msgbox --text "$P is encrypted and open as /dev/mapper/crypt0."
t_e_y "$S"
t_expect yesno --text "Encrypting erases everything on $S. Continue?" --answer yes
t_expect menu --has Same --has New
t_expect msgbox --text "$S is encrypted and open as /dev/mapper/crypt1."
t_e_y cancel
luks_setup
t_dialogs_done

t_eq "entries of the reuse menu" \
  $'Same\tUse the same passphrase as before\nNew\tEnter a new passphrase' "$(t_dlog withtag Same items)"
default=$(t_dlog withtag Same default_item)
[ -z "$default" ] || t_eq "default of the reuse menu" Same "$default"
t_check "lunar123 does not open the second device" t_opens_with "$S" lunar123
t_dm_exists crypt1 || t_fail "the second device is not open"
t_pass
