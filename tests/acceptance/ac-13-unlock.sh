# AC-13: unlocking
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 200 100 100
A=${D}p1 B=${D}p2 C=${D}p3
t_luks_fixture "$A" lunar123 crypt0
t_ext4_fixture /dev/mapper/crypt0
t_mark_fs /dev/mapper/crypt0
cryptsetup close crypt0 || t_fail "harness: close"
t_luks_fixture "$B" lunar123
t_luks_fixture "$C" otherpass9

t_unlock() { t_e_y "$1"; t_expect menu --has Unlock --has Encrypt --answer Unlock; }

block_devices init
t_unlock "$A"
t_expect password --text "Passphrase for $A:" --answer cancel
t_e_y cancel
luks_setup
t_dialogs_done
t_no_crypt || t_fail "Cancel did not leave the device locked"
t_new_dialogs

block_devices init
t_unlock "$A"
t_expect password --text "Passphrase for $A:" --answer wrongpass1
t_expect msg --text 'Wrong passphrase, try again.'
t_expect password --text "Passphrase for $A:" --answer lunar123
t_expect msgbox --text "$A is open as /dev/mapper/crypt0."
t_unlock "$B"
t_expect msgbox --text "$B is open as /dev/mapper/crypt1."
t_unlock "$C"
t_expect password --text "Passphrase for $C:" --answer otherpass9
t_expect msgbox --text "$C is open as /dev/mapper/crypt2."
t_e_y cancel
luks_setup
t_dialogs_done
t_insecure_passwords
t_eq "times 'Wrong passphrase, try again.' appeared" 1 "$(t_dlog count 'Wrong passphrase, try again.')"
t_eq "device of crypt0" "$A" "$(t_crypt_dev crypt0)"
t_eq "device of crypt1" "$B" "$(t_crypt_dev crypt1)"
t_eq "device of crypt2" "$C" "$(t_crypt_dev crypt2)"
t_check "the file on the unlocked device is gone" t_has_mark /dev/mapper/crypt0
t_pass
